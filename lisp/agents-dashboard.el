;;; agents-dashboard.el --- Live dashboard for agent-shell sessions -*- lexical-binding: t -*-

;;; Commentary:
;; `M-x agents-dashboard' lists every open agent-shell, most urgent first
;; (blocked on you, failed, busy, ready), with project, state, cost and
;; context use.  State comes from `agent-shell-status'; the buffer refreshes
;; once a second while Emacs is idle and notifies when an agent becomes
;; blocked or finishes while its buffer is out of sight.
;;
;; Keys (see `agents-dashboard-mode-map'; the dashboard lists them at the
;; bottom too):
;;   RET open (jumps to the pending prompt)   N next blocked     g refresh
;;   m mark / unmark   w show marked side by side (grid)   c new agent
;;   f fork   i interrupt   r rename   k kill   s past sessions   q quit
;;   x archive   u unarchive   A show / hide archived agents
;;
;; From anywhere: `agents-switch' (pick an agent by name, most urgent first),
;; `agents-next' / `agents-previous' (cycle), `agents-archive' (archive the
;; current agent).  An archived agent keeps running but leaves the dashboard,
;; the switcher and notifications; it comes back by itself if it ends up
;; blocked on you.

;;; Code:

(require 'agent-shell)
(require 'cl-lib)
(require 'map)
(require 'seq)
(require 'subr-x)
(require 'tabulated-list)

(defgroup agents nil "Agent dashboard." :group 'tools)

(defcustom agents-notify-function #'agents--notify-macos
  "Function called with TITLE and MESSAGE to notify the user."
  :type 'function)

(defvar agents-dashboard--timer nil)
(defvar agents-dashboard--status-seen (make-hash-table :test 'eq)
  "Shell buffer -> last seen status, for spotting transitions.")
(defvar agents-dashboard--since (make-hash-table :test 'eq)
  "Shell buffer -> time of its last status change.")
(defvar-local agents-dashboard--marked nil)

(defvar agents--archived (make-hash-table :test 'eq :weakness 'key)
  "Shell buffer -> t when archived (hidden from dashboard, switcher, alerts).")
(defvar agents--show-archived nil
  "Non-nil while the dashboard also lists archived agents.")
(defvar agents--born (make-hash-table :test 'eq :weakness 'key)
  "Shell buffer -> sequence number, a stable order for cycling.
`agent-shell-buffers' is ordered by recent use, which would make
`agents-next' bounce between two agents.")
(defvar agents--born-counter 0)

;;;; Reading shell state

(defun agents--live-shells ()
  (seq-filter #'buffer-live-p (agent-shell-buffers)))

(defun agents--archived-p (buf)
  (gethash buf agents--archived))

(defun agents--active-shells ()
  "Live shells that are not archived."
  (seq-remove #'agents--archived-p (agents--live-shells)))

(defun agents--visible-shells ()
  "The shells the dashboard lists."
  (if agents--show-archived (agents--live-shells) (agents--active-shells)))

(defun agents--seq (buf)
  (or (gethash buf agents--born)
      (puthash buf (cl-incf agents--born-counter) agents--born)))

(defun agents--stable-order (shells)
  "SHELLS in the order they were first seen."
  (sort (copy-sequence shells)
        (lambda (a b) (< (agents--seq a) (agents--seq b)))))

(defun agents--status (buf)
  (or (ignore-errors (agent-shell-status :shell-buffer buf)) 'ready))

(defun agents--title (buf)
  (or (ignore-errors (agent-shell-session-title :shell-buffer buf))
      (buffer-name buf)))

(defun agents--dir (buf)
  (buffer-local-value 'default-directory buf))

(defun agents--project (buf)
  "Last two path components of BUF's directory."
  (let* ((parts (split-string (directory-file-name (agents--dir buf)) "/" t)))
    (mapconcat #'identity (last parts 2) "/")))

(defun agents--usage (buf)
  (ignore-errors (map-elt (buffer-local-value 'agent-shell--state buf) :usage)))

(defun agents--cost (buf)
  (if-let* ((usage (agents--usage buf))
            (amount (map-elt usage :cost-amount))
            ((> amount 0)))
      (format "$%.2f" amount)
    ""))

(defun agents--ctx (buf)
  (if-let* ((usage (agents--usage buf))
            (used (map-elt usage :context-used))
            (size (map-elt usage :context-size))
            ((> size 0)))
      (format "%d%%" (round (* 100.0 (/ used (float size)))))
    ""))

(defun agents--agent-name (buf)
  (or (ignore-errors
        (map-nested-elt (buffer-local-value 'agent-shell--state buf)
                        '(:agent-config :mode-line-name)))
      ""))

(defun agents--age (since)
  (let ((s (float-time (time-since since))))
    (cond ((< s 60) "now")
          ((< s 3600) (format "%dm" (/ s 60)))
          ((< s 86400) (format "%dh" (/ s 3600)))
          (t (format "%dd" (/ s 86400))))))

;;;; Rendering

(defconst agents--status-info
  '((blocked "◆" "needs you" warning)
    (failed  "✗" "failed"    error)
    (busy    "●" "working"   success)
    (ready   "○" "ready"     shadow)))

(defun agents--rank (status)
  (or (cl-position status (mapcar #'car agents--status-info)) 9))

(defun agents--sorted (shells)
  "SHELLS most urgent first; archived ones last."
  (sort (copy-sequence shells)
        (lambda (a b)
          (let ((arch-a (and (agents--archived-p a) t))
                (arch-b (and (agents--archived-p b) t)))
            (if (not (eq arch-a arch-b))
                arch-b
              (let ((ra (agents--rank (agents--status a)))
                    (rb (agents--rank (agents--status b))))
                (if (= ra rb)
                    (string< (agents--project a) (agents--project b))
                  (< ra rb))))))))

(defun agents-dashboard--row (buf)
  (let* ((archived (agents--archived-p buf))
         (status (agents--status buf))
         (info (alist-get status agents--status-info))
         (face (if archived 'shadow (nth 2 info))))
    (list buf
          (vector (if (memq buf agents-dashboard--marked) "*" " ")
                  (propertize (if archived "–" (nth 0 info)) 'face face)
                  (propertize (agents--title buf)
                              'face (cond (archived 'shadow)
                                          ((eq status 'blocked) 'bold)
                                          (t 'default)))
                  (agents--project buf)
                  (agents--agent-name buf)
                  (propertize (if archived "archived" (nth 1 info)) 'face face)
                  (agents--cost buf)
                  (agents--ctx buf)
                  (agents--age (gethash buf agents-dashboard--since (current-time)))))))

(defun agents-dashboard--entries ()
  (mapcar #'agents-dashboard--row (agents--sorted (agents--visible-shells))))

(defun agents-dashboard--header ()
  (let ((counts (make-hash-table))
        (active (agents--active-shells)))
    (dolist (b active)
      (cl-incf (gethash (agents--status b) counts 0)))
    (format " %s   today's agents: %d%s"
            (mapconcat (lambda (info)
                         (let ((n (gethash (car info) counts 0)))
                           (propertize (format "%s %d %s" (nth 1 info) n (nth 2 info))
                                       'face (if (> n 0) (nth 4 info) 'shadow))))
                       agents--status-info "   ")
            (length active)
            (let ((n (- (length (agents--live-shells)) (length active))))
              (if (> n 0)
                  (propertize (format "   %d archived%s" n
                                      (if agents--show-archived " (shown)" ""))
                              'face 'shadow)
                "")))))

;;;; Mode

(defvar-keymap agents-dashboard-mode-map
  :doc "Keys for the agent dashboard."
  "RET" #'agents-dashboard-open
  "o"   #'agents-dashboard-open
  "N"   #'agents-dashboard-next-blocked
  "n"   #'next-line
  "p"   #'previous-line
  "g"   #'agents-dashboard-refresh
  "m"   #'agents-dashboard-mark
  "w"   #'agents-dashboard-show-marked
  "c"   #'agents-dashboard-new
  "f"   #'agents-dashboard-fork
  "i"   #'agents-dashboard-interrupt
  "r"   #'agents-dashboard-rename
  "k"   #'agents-dashboard-kill
  "x"   #'agents-dashboard-archive
  "u"   #'agents-dashboard-unarchive
  "A"   #'agents-dashboard-toggle-archived
  "s"   #'agents-sessions
  "q"   #'quit-window)

(defconst agents-dashboard--help
  '(("RET" "open") ("a" "new") ("x" "archive") ("u" "unarchive") ("gA" "show archived")
    ("m" "mark") ("gw" "grid") ("gb" "next blocked") ("gx" "interrupt") ("gF" "fork")
    ("r" "rename") ("d" "kill") ("s" "sessions") ("gr" "refresh") ("q" "quit"))
  "Keys shown at the bottom of the dashboard (vim bindings).")

(defconst agents-dashboard--global-help
  '(("C-c j" "switch agent") ("C-c n / C-c p" "next / previous agent")
    ("C-c x" "archive this agent") ("C-c a" "dashboard") ("C-c s" "past sessions")
    ("M-h/j/k/l" "windows") ("M-v / M-b" "split"))
  "Global keys shown under the dashboard keys.")

;; Vim only: j/k move, / n N search (left to evil); everything else is a
;; mnemonic that does not shadow a motion.
(with-eval-after-load 'evil
  (evil-define-key 'normal agents-dashboard-mode-map
    (kbd "RET") #'agents-dashboard-open
    "o" #'agents-dashboard-open
    "a" #'agents-dashboard-new
    "x" #'agents-dashboard-archive
    "u" #'agents-dashboard-unarchive
    "gA" #'agents-dashboard-toggle-archived
    "m" #'agents-dashboard-mark
    "gw" #'agents-dashboard-show-marked
    "gb" #'agents-dashboard-next-blocked
    "gx" #'agents-dashboard-interrupt
    "gF" #'agents-dashboard-fork
    "r" #'agents-dashboard-rename
    "d" #'agents-dashboard-kill
    "s" #'agents-sessions
    "gr" #'agents-dashboard-refresh
    "q" #'quit-window))

(define-derived-mode agents-dashboard-mode tabulated-list-mode "Agents"
  "Major mode for the agent dashboard."
  (setq tabulated-list-format
        [("" 1 nil) ("" 1 nil) ("Title" 44 nil) ("Project" 30 nil)
         ("Agent" 8 nil) ("State" 10 nil) ("Cost" 7 nil) ("Ctx" 5 nil)
         ("Since" 5 nil)]
        tabulated-list-padding 1
        tabulated-list-sort-key nil
        tabulated-list-entries #'agents-dashboard--entries
        header-line-format '(:eval (agents-dashboard--header)))
  (tabulated-list-init-header)
  (hl-line-mode 1))

(defun agents--wrap-help (items width)
  "ITEMS ((KEY DESC) ...) as propertized lines no wider than WIDTH."
  (let (lines (line "") (len 0))
    (dolist (item items)
      (let* ((text (concat (propertize (car item) 'face 'bold) " "
                           (propertize (cadr item) 'face 'shadow)))
             (w (+ (length (car item)) 1 (length (cadr item)))))
        (if (and (> len 0) (> (+ len 3 w) width))
            (progn (push line lines) (setq line text len w))
          (setq line (if (> len 0) (concat line "   " text) text)
                len (+ len (if (> len 0) 3 0) w)))))
    (when (> len 0) (push line lines))
    (nreverse lines)))

(defun agents-dashboard--print ()
  "Print the agent rows, then the key hints pushed to the window bottom."
  (tabulated-list-print t)
  (let* ((inhibit-read-only t)
         (win (get-buffer-window (current-buffer) t))
         (width (max 40 (- (if win (window-body-width win) 100) 3)))
         (lines (append (agents--wrap-help agents-dashboard--help width)
                        (list "")
                        (agents--wrap-help agents-dashboard--global-help width)))
         (used (count-lines (point-min) (point-max)))
         (pad (max 1 (- (if win (window-body-height win) 20) used (length lines)))))
    (save-excursion
      (goto-char (point-max))
      (insert (make-string pad ?\n))
      (dolist (l lines) (insert " " l "\n")))))

(defun agents-dashboard-refresh ()
  "Redraw the dashboard, keeping point on the same agent."
  (interactive)
  (when-let* ((buf (get-buffer "*agents*")))
    (with-current-buffer buf
      (let ((id (tabulated-list-get-id)))
        (agents-dashboard--print)
        (when (and id (buffer-live-p id))
          (goto-char (point-min))
          (while (and (not (eobp)) (not (eq (tabulated-list-get-id) id)))
            (forward-line 1))
          (when (eobp) (goto-char (point-min))))))))

;;;###autoload
(defun agents-dashboard ()
  "Show the agent dashboard."
  (interactive)
  (let ((buf (get-buffer-create "*agents*")))
    (with-current-buffer buf
      (unless (derived-mode-p 'agents-dashboard-mode)
        (agents-dashboard-mode))
      (agents-dashboard--tick)
      (agents-dashboard--print))
    (agents-dashboard--ensure-timer)
    (pop-to-buffer-same-window buf)))

;;;; Live updates and notifications

(defun agents-dashboard--ensure-timer ()
  (unless (timerp agents-dashboard--timer)
    (setq agents-dashboard--timer
          (run-with-timer 1 1 #'agents-dashboard--tick))))

(defun agents--notify-macos (title message)
  (start-process "agents-notify" nil "osascript" "-e"
                 (format "display notification %S with title %S" message title)))

(defun agents-dashboard--tick ()
  "Detect status changes, notify, and redraw if the dashboard is visible."
  (let ((changed nil))
    (dolist (buf (agents--live-shells))
      (let ((new (agents--status buf))
            (old (gethash buf agents-dashboard--status-seen)))
        (unless (eq new old)
          (setq changed t)
          (puthash buf new agents-dashboard--status-seen)
          (puthash buf (current-time) agents-dashboard--since)
          ;; An archived agent that ends up waiting on you comes back.
          (when (and (eq new 'blocked) (agents--archived-p buf))
            (remhash buf agents--archived))
          (when (and old
                     (not (agents--archived-p buf))
                     (not (get-buffer-window buf 'visible)))
            (cond ((eq new 'blocked)
                   (funcall agents-notify-function "Agent needs you" (agents--title buf)))
                  ((and (eq old 'busy) (eq new 'ready))
                   (funcall agents-notify-function "Agent finished" (agents--title buf)))
                  ((eq new 'failed)
                   (funcall agents-notify-function "Agent failed" (agents--title buf))))))))
    (when-let* ((win (get-buffer-window "*agents*" 'visible)))
      (when (or changed (window-live-p win))
        (agents-dashboard-refresh)))))

;;;; Commands

(defun agents-dashboard--current ()
  (or (tabulated-list-get-id) (user-error "No agent on this line")))

(defun agents--open (buf)
  "Show agent BUF in the selected window; if it is waiting on you, land on the prompt."
  (pop-to-buffer-same-window buf)
  (when (and (eq (agents--status buf) 'blocked)
             (fboundp 'agent-shell--jump-to-latest-pending-prompt))
    (with-current-buffer buf
      (ignore-errors (agent-shell--jump-to-latest-pending-prompt)))))

(defun agents-dashboard-open ()
  "Open the agent at point; if it is waiting on you, land on the prompt."
  (interactive)
  (agents--open (agents-dashboard--current)))

;;;; Switching and archiving

(defun agents--candidates ()
  "Alist of (LABEL . BUFFER) for the active agents, most urgent first."
  (let ((seen (make-hash-table :test 'equal)) cands)
    (dolist (buf (agents--sorted (agents--active-shells)))
      (let* ((info (alist-get (agents--status buf) agents--status-info))
             (label (format "%s  %s  ·  %s  ·  %s"
                            (nth 0 info) (agents--title buf)
                            (agents--project buf) (nth 1 info)))
             (n (puthash label (1+ (gethash label seen 0)) seen)))
        (push (cons (if (> n 1) (format "%s #%d" label n) label) buf) cands)))
    (nreverse cands)))

;;;###autoload
(defun agents-switch ()
  "Pick an agent by name and go to it.  Blocked agents are listed first."
  (interactive)
  (let ((cands (agents--candidates)))
    (unless cands (user-error "No agents running"))
    (let* ((table (lambda (string pred action)
                    (if (eq action 'metadata)
                        '(metadata (display-sort-function . identity)
                                   (cycle-sort-function . identity))
                      (complete-with-action action cands string pred))))
           (choice (completing-read "Agent: " table nil t)))
      (agents--open (cdr (assoc choice cands))))))

(defun agents--cycle (step)
  "Go STEP agents along in a stable order, wrapping around."
  (let* ((shells (agents--stable-order (agents--active-shells)))
         (n (length shells)))
    (when (zerop n) (user-error "No agents running"))
    (let* ((pos (cl-position (current-buffer) shells))
           (target (nth (mod (+ (or pos (if (> step 0) -1 0)) step) n) shells)))
      (agents--open target))))

;;;###autoload
(defun agents-next ()
  "Go to the next agent."
  (interactive)
  (agents--cycle 1))

;;;###autoload
(defun agents-previous ()
  "Go to the previous agent."
  (interactive)
  (agents--cycle -1))

(defun agents--archive-buffer (buf)
  (puthash buf t agents--archived)
  (agents-dashboard-refresh))

;;;###autoload
(defun agents-archive ()
  "Archive the current agent and move on to the next one (or the dashboard)."
  (interactive)
  (unless (derived-mode-p 'agent-shell-mode)
    (user-error "Not in an agent buffer"))
  (let ((buf (current-buffer))
        (others (remq (current-buffer) (agents--active-shells))))
    (agents--archive-buffer buf)
    (message "Archived %s" (agents--title buf))
    (if others
        (agents--open (car (agents--sorted others)))
      (agents-dashboard))))

(defun agents-dashboard-archive ()
  "Archive the agent at point: it leaves the list but keeps running."
  (interactive)
  (let ((buf (agents-dashboard--current)))
    (agents--archive-buffer buf)
    (message "Archived %s" (agents--title buf))))

(defun agents-dashboard-unarchive ()
  "Bring the archived agent at point back."
  (interactive)
  (let ((buf (agents-dashboard--current)))
    (remhash buf agents--archived)
    (agents-dashboard-refresh)))

(defun agents-dashboard-toggle-archived ()
  "Show or hide archived agents in the dashboard."
  (interactive)
  (setq agents--show-archived (not agents--show-archived))
  (agents-dashboard-refresh))

(defun agents-dashboard-next-blocked ()
  "Move to the next agent that is blocked on you, wrapping around."
  (interactive)
  (let ((start (point)) found)
    (save-excursion
      (dotimes (_ 2)
        (while (and (not found) (not (eobp)))
          (forward-line 1)
          (when-let* ((id (tabulated-list-get-id)))
            (when (eq (agents--status id) 'blocked)
              (setq found (point)))))
        (unless found (goto-char (point-min)))))
    (if found (goto-char found)
      (goto-char start)
      (message "Nothing is waiting on you"))))

(defun agents-dashboard-mark ()
  "Toggle the mark on the agent at point."
  (interactive)
  (let ((buf (agents-dashboard--current)))
    (setq agents-dashboard--marked
          (if (memq buf agents-dashboard--marked)
              (delq buf agents-dashboard--marked)
            (cons buf agents-dashboard--marked)))
    (agents-dashboard-refresh)
    (forward-line 1)))

(defun agents--grid (buffers)
  "Show BUFFERS in a balanced grid of windows in the current frame."
  (let* ((n (length buffers))
         (cols (ceiling (sqrt n)))
         (rows (ceiling (/ n (float cols))))
         (col-wins (list (progn (delete-other-windows) (selected-window))))
         (i 0))
    (dotimes (_ (1- cols))
      (push (split-window (car col-wins) nil 'right) col-wins))
    (dolist (cw (nreverse col-wins))
      (let ((w cw))
        (dotimes (r rows)
          (when (< i n)
            (when (> r 0) (setq w (split-window w nil 'below)))
            (set-window-buffer w (nth i buffers))
            (cl-incf i)))))
    (balance-windows)))

(defun agents-dashboard-show-marked ()
  "Show the marked agents (or the one at point) side by side."
  (interactive)
  (let ((bufs (or (seq-filter #'buffer-live-p agents-dashboard--marked)
                  (list (agents-dashboard--current)))))
    (agents--grid bufs)))

(defun agents-dashboard-new ()
  "Start a new agent in a project you pick."
  (interactive)
  (let ((default-directory (project-prompt-project-dir)))
    (agent-shell '(4))))

(defun agents-dashboard-fork ()
  "Fork the agent at point (conversation up to now)."
  (interactive)
  (with-current-buffer (agents-dashboard--current)
    (agent-shell-fork)))

(defun agents-dashboard-interrupt ()
  "Interrupt the agent at point."
  (interactive)
  (with-current-buffer (agents-dashboard--current)
    (agent-shell-interrupt)))

(defun agents-dashboard-rename ()
  "Rename the session of the agent at point."
  (interactive)
  (with-current-buffer (agents-dashboard--current)
    (agent-shell-rename-session))
  (agents-dashboard-refresh))

(defun agents-dashboard-kill ()
  "Kill the agent at point after confirming."
  (interactive)
  (let ((buf (agents-dashboard--current)))
    (when (y-or-n-p (format "Kill %s? " (agents--title buf)))
      (kill-buffer buf)
      (agents-dashboard-refresh))))

(provide 'agents-dashboard)
;;; agents-dashboard.el ends here
