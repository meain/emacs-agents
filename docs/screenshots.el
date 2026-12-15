;;; screenshots.el --- Regenerate docs/screenshots/*.svg -*- lexical-binding: t -*-

;; Run inside the Emacs Agents session (so the real faces and theme apply):
;;
;;   emacsclient -s agents --eval '(load "<repo>/docs/screenshots.el" nil t)'
;;
;; The dashboard and the agent view are staged with demo content, so nothing
;; from real sessions ends up in the images.  The code and markdown views are
;; real buffers: a small Go file (needs the go tree-sitter grammar) and
;; docs/demo-sender.go.

;;; Code:

(require 'agents-dashboard)
(require 'agents-svg)

(defvar agents-shots--root
  (file-name-directory (directory-file-name (file-name-directory (or load-file-name buffer-file-name)))))
(defvar agents-shots--out (expand-file-name "docs/screenshots/" agents-shots--root))

(setq agents-svg-redactions '(("/Users/[^/ ]+/dev/src/" . "~/dev/")))

(defun agents-shots--bar (&rest parts)
  "Concatenate PARTS, each a string or (STRING . FACE)."
  (apply #'concat (mapcar (lambda (p) (if (consp p) (propertize (car p) 'face (cdr p)) p)) parts)))

;;;; Dashboard (staged)

(defun agents-shots--dashboard ()
  (let ((buf (get-buffer-create " *agents-shot-dashboard*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t)) (erase-buffer))
      (agents-dashboard-mode)
      (cl-flet ((row (id status title project cost ctx age &optional archived)
                  (let* ((info (alist-get status agents--status-info))
                         (face (if archived 'shadow (nth 2 info))))
                    (list id (vector " "
                                     (propertize (if archived "–" (nth 0 info)) 'face face)
                                     (propertize title 'face (cond (archived 'shadow)
                                                                   ((eq status 'blocked) 'bold)
                                                                   (t 'default)))
                                     project "Claude"
                                     (propertize (if archived "archived" (nth 1 info)) 'face face)
                                     cost ctx age)))))
        (setq tabulated-list-entries
              (list (row 'a 'blocked "Add retries to the webhook sender" "src/billing-api" "$1.84" "37%" "2m")
                    (row 'b 'failed  "Migrate the sessions table" "src/billing-api" "$0.62" "21%" "9m")
                    (row 'c 'busy    "Fix flaky viewport tests" "src/emacs-agents" "$2.10" "58%" "now")
                    (row 'd 'busy    "Review PR 482" "src/control-plane" "$0.97" "44%" "now")
                    (row 'e 'ready   "Write the release notes" "src/docs" "$0.31" "12%" "14m")
                    (row 'f 'ready   "Spike: tree-sitter queries" "src/emacs-agents" "$0.44" "18%" "2h" t))))
      (tabulated-list-init-header)
      (agents-dashboard--print)
      (let* ((counts '((blocked . 1) (failed . 1) (busy . 2) (ready . 1)))
             (header (concat
                      " "
                      (mapconcat (lambda (info)
                                   (let ((n (alist-get (car info) counts 0)))
                                     (propertize (format "%s %d %s" (nth 1 info) n (nth 2 info))
                                                 'face (if (> n 0) (nth 4 info) 'shadow))))
                                 agents--status-info "   ")
                      (format "   today's agents: %d" 5)
                      (propertize "   1 archived (shown)" 'face 'shadow))))
        (agents-svg-export-buffer buf (expand-file-name "dashboard.svg" agents-shots--out)
                                  :cols 126 :header header
                                  :mode-line (agents-shots--bar " N  *agents*"))))
    (kill-buffer buf)))

;;;; Agent buffer (staged)

(defun agents-shots--agent ()
  (let ((buf (get-buffer-create " *agents-shot-agent*"))
        (indent "  "))
    (cl-flet ((body (text &optional face)
                (insert (propertize (concat text "\n") 'line-prefix indent 'wrap-prefix indent
                                    'face face)))
              (label (text face) (insert (propertize (format " %s " text) 'face face) "\n")))
      (with-current-buffer buf
        (let ((inhibit-read-only t)) (erase-buffer))
        (label "Me" 'agent-shell-chat-me-label)
        (body "Add retries with backoff to the webhook sender and cover it with a test.")
        (insert "\n")
        (label "Claude" 'agent-shell-chat-agent-label)
        (body "I'll read how the sender is wired before changing it.")
        (body "▶ ✓ Read internal/webhook/sender.go" 'shadow)
        (body "▶ ✓ Edit internal/webhook/sender.go" 'shadow)
        (body "▶ ✓ Run go test ./internal/webhook/..." 'shadow)
        (insert "\n")
        (body "The sender now retries up to five times with exponential backoff and jitter. A 4xx response (other than 429) counts as permanent and is not retried. I added TestSenderRetries and TestSenderGivesUp; both pass.")
        (insert "\n")
        (label "Me" 'agent-shell-chat-me-label)
        (body "Also log each retry at debug level.")
        (insert "\n")
        (label "Claude" 'agent-shell-chat-agent-label)
        (body "▶ ● Edit internal/webhook/sender.go" 'shadow)
        (body "Logging one line per attempt, with the attempt number and the delay before the next try.")
        (insert "\n" (propertize "❯ " 'line-prefix indent 'face 'shadow)
                (propertize "Now run the whole package suite" 'line-prefix indent))
        (agents-svg-export-buffer
         buf (expand-file-name "agent.svg" agents-shots--out)
         :cols 112
         :header (agents-shots--bar " Claude  ·  billing-api  ·  Add webhook retries")
         :mode-line (agents-shots--bar " I    Sonnet 5.5 · 64k/1m (6%)  ░░")))
      (kill-buffer buf))))

;;;; Real buffers

(defun agents-shots--file (file out mode-string &optional beg-line end-line cols)
  (let ((buf (find-file-noselect file)))
    (with-current-buffer buf
      (font-lock-ensure)
      (let ((beg (save-excursion (goto-char (point-min)) (forward-line (1- (or beg-line 1))) (point)))
            (end (if end-line
                     (save-excursion (goto-char (point-min)) (forward-line end-line) (point))
                   (point-max))))
        (agents-svg-export-buffer buf (expand-file-name out agents-shots--out)
                                  :beg beg :end end :cols (or cols 100)
                                  :mode-line (agents-shots--bar mode-string))))
    (kill-buffer buf)))

(defun agents-shots-all ()
  (interactive)
  (make-directory agents-shots--out t)
  (agents-shots--dashboard)
  (agents-shots--agent)
  (agents-shots--file (expand-file-name "docs/demo-sender.go" agents-shots--root)
                      "code.svg" " N  sender.go   go-ts-mode  ·  tree-sitter" 1 40 100)
  (let ((cheat (expand-file-name ".martifacts/cheatsheet.md" agents-shots--root)))
    (when (file-exists-p cheat)
      (agents-shots--file cheat "markdown.svg" " N  cheatsheet.md" 1 26 100)))
  (message "Screenshots written to %s" agents-shots--out))

(agents-shots-all)

;;; screenshots.el ends here
