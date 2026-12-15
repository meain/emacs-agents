;;; agents-dashboard.el --- Live dashboard for agent-shell sessions -*- lexical-binding: t -*-

;;; Commentary:
;; `M-x agents-dashboard' lists every open agent-shell, most urgent first
;; (blocked on you, failed, busy, ready), with project, state, cost and
;; context use.  State comes from `agent-shell-status'; the buffer refreshes
;; once a second while Emacs is idle and notifies when an agent becomes
;; blocked or finishes while its buffer is out of sight.
;;
;; Keys (see `agents-dashboard-mode-map'):
;;   RET open (jumps to the pending prompt)   N next blocked     g refresh
;;   m mark / unmark   w show marked side by side (grid)   c new agent
;;   f fork   i interrupt   r rename   k kill   s past sessions   q quit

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

;;;; Reading shell state

(defun agents--live-shells ()
  (seq-filter #'buffer-live-p (agent-shell-buffers)))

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

(defun agents-dashboard--row (buf)
  (let* ((status (agents--status buf))
         (info (alist-get status agents--status-info))
         (face (nth 2 info)))
    (list buf
          (vector (if (memq buf agents-dashboard--marked) "*" " ")
                  (propertize (nth 0 info) 'face face)
                  (propertize (agents--title buf) 'face (if (eq status 'blocked) 'bold 'default))
                  (agents--project buf)
                  (agents--agent-name buf)
                  (propertize (nth 1 info) 'face face)
                  (agents--cost buf)
                  (agents--ctx buf)
                  (agents--age (gethash buf agents-dashboard--since (current-time)))))))

(defun agents-dashboard--entries ()
  (let ((shells (sort (agents--live-shells)
                      (lambda (a b)
                        (let ((ra (agents--rank (agents--status a)))
                              (rb (agents--rank (agents--status b))))
                          (if (= ra rb)
                              (string< (agents--project a) (agents--project b))
                            (< ra rb)))))))
    (mapcar #'agents-dashboard--row shells)))

(defun agents-dashboard--header ()
  (let ((counts (make-hash-table)))
    (dolist (b (agents--live-shells))
      (cl-incf (gethash (agents--status b) counts 0)))
    (format " %s   today's agents: %d"
            (mapconcat (lambda (info)
                         (let ((n (gethash (car info) counts 0)))
                           (propertize (format "%s %d %s" (nth 1 info) n (nth 2 info))
                                       'face (if (> n 0) (nth 4 info) 'shadow))))
                       agents--status-info "   ")
            (length (agents--live-shells)))))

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
  "s"   #'agents-sessions
  "q"   #'quit-window)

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

(defun agents-dashboard-refresh ()
  "Redraw the dashboard, keeping point on the same agent."
  (interactive)
  (when-let* ((buf (get-buffer "*agents*")))
    (with-current-buffer buf
      (let ((id (tabulated-list-get-id)))
        (tabulated-list-print t)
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
      (tabulated-list-print t))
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
          (when (and old (not (get-buffer-window buf 'visible)))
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

(defun agents-dashboard-open ()
  "Open the agent at point; if it is waiting on you, land on the prompt."
  (interactive)
  (let ((buf (agents-dashboard--current)))
    (pop-to-buffer-same-window buf)
    (when (and (eq (agents--status buf) 'blocked)
               (fboundp 'agent-shell--jump-to-latest-pending-prompt))
      (with-current-buffer buf
        (ignore-errors (agent-shell--jump-to-latest-pending-prompt))))))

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
