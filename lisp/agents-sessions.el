;;; agents-sessions.el --- Browse and resume past agent sessions -*- lexical-binding: t -*-

;;; Commentary:
;; `M-x agents-sessions' lists past Claude sessions (the ones in
;; ~/.claude/projects, so sessions started from Dashy or the CLI show up too),
;; newest first, with the project and the first prompt.  RET resumes one in a
;; new agent-shell; `v' reads the raw transcript; `/' filters; `g' reloads.

;;; Code:

(require 'agent-shell)
(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'tabulated-list)

(defcustom agents-sessions-dir (expand-file-name "~/.claude/projects/")
  "Where Claude keeps session transcripts (one directory per project)."
  :type 'directory :group 'agents)

(defcustom agents-sessions-limit 300
  "Maximum number of sessions to list."
  :type 'integer :group 'agents)

(defvar agents-sessions--cache (make-hash-table :test 'equal)
  "File -> (MTIME . INFO), so reloads only reread changed files.")
(defvar agents-sessions--filter nil)

(defun agents-sessions--text (content)
  "First text in message CONTENT (a string or a vector of blocks)."
  (cond ((stringp content) content)
        ((vectorp content)
         (seq-some (lambda (block)
                     (and (equal (alist-get 'type block) "text")
                          (alist-get 'text block)))
                   content))))

(defun agents-sessions--read (file)
  "Return (CWD . FIRST-PROMPT) from the head of transcript FILE."
  (with-temp-buffer
    (insert-file-contents file nil 0 98304)
    (goto-char (point-min))
    (let (cwd prompt)
      (while (and (not prompt) (not (eobp)))
        (let ((line (buffer-substring-no-properties
                     (line-beginning-position) (line-end-position))))
          (when (string-prefix-p "{" line)
            (when-let* ((obj (ignore-errors (json-parse-string line :object-type 'alist))))
              (when (and (equal (alist-get 'type obj) "user")
                         (not (eq (alist-get 'isSidechain obj) t))
                         (not (eq (alist-get 'isMeta obj) t)))
                (setq cwd (or cwd (alist-get 'cwd obj)))
                (when-let* ((text (agents-sessions--text
                                   (alist-get 'content (alist-get 'message obj))))
                            (text (string-trim text))
                            ((not (string-empty-p text)))
                            ((not (string-prefix-p "<" text))))
                  (setq prompt (car (split-string text "\n" t))))))))
        (forward-line 1))
      (when prompt (cons cwd prompt)))))

(defun agents-sessions--info (file attrs)
  (let* ((mtime (float-time (file-attribute-modification-time attrs)))
         (hit (gethash file agents-sessions--cache)))
    (if (and hit (= (car hit) mtime))
        (cdr hit)
      (let ((info (agents-sessions--read file)))
        (puthash file (cons mtime info) agents-sessions--cache)
        info))))

(defun agents-sessions--collect ()
  "List of (FILE MTIME CWD PROMPT) newest first."
  (let (files)
    (dolist (dir (directory-files agents-sessions-dir t "\\`[^.]"))
      (when (file-directory-p dir)
        (dolist (f (directory-files-and-attributes dir t "\\.jsonl\\'" t))
          (push (cons (car f) (cdr f)) files))))
    (setq files (sort files (lambda (a b)
                              (time-less-p (file-attribute-modification-time (cdr b))
                                           (file-attribute-modification-time (cdr a))))))
    (let (rows (n 0))
      (while (and files (< n agents-sessions-limit))
        (pcase-let ((`(,file . ,attrs) (pop files)))
          (when-let* ((info (agents-sessions--info file attrs)))
            (push (list file (file-attribute-modification-time attrs)
                        (car info) (cdr info))
                  rows)
            (cl-incf n))))
      (nreverse rows))))

(defun agents-sessions--age (time)
  (let ((s (float-time (time-since time))))
    (cond ((< s 3600) (format "%dm" (/ s 60)))
          ((< s 172800) (format "%dh" (/ s 3600)))
          (t (format "%dd" (/ s 86400))))))

(defun agents-sessions--project (cwd)
  (if cwd
      (mapconcat #'identity (last (split-string (directory-file-name cwd) "/" t) 2) "/")
    "?"))

(defun agents-sessions--entries ()
  (let (out)
    (dolist (row (agents-sessions--collect))
      (pcase-let ((`(,file ,time ,cwd ,prompt) row))
        (let ((project (agents-sessions--project cwd)))
          (when (or (null agents-sessions--filter)
                    (string-match-p agents-sessions--filter (concat project " " prompt)))
            (push (list file
                        (vector (agents-sessions--age time)
                                project
                                (truncate-string-to-width prompt 90 nil nil "…")
                                (substring (file-name-base file) 0 8)))
                  out)))))
    (nreverse out)))

(defvar-keymap agents-sessions-mode-map
  :doc "Keys for the session browser."
  "RET" #'agents-sessions-resume
  "v"   #'agents-sessions-view
  "/"   #'agents-sessions-filter
  "g"   #'agents-sessions-reload
  "n"   #'next-line
  "p"   #'previous-line
  "d"   #'agents-dashboard
  "q"   #'quit-window)

;; Vim only: `g' is evil's prefix, so reload and the rest move under it;
;; `/' is the filter here (the list is short, search adds nothing).
(with-eval-after-load 'evil
  (evil-define-key 'normal agents-sessions-mode-map
    (kbd "RET") #'agents-sessions-resume
    "gt" #'agents-sessions-view
    "/"  #'agents-sessions-filter
    "gr" #'agents-sessions-reload
    "gd" #'agents-dashboard
    "q"  #'quit-window))

(define-derived-mode agents-sessions-mode tabulated-list-mode "Sessions"
  "Major mode for browsing past agent sessions."
  (setq tabulated-list-format
        [("Age" 5 nil) ("Project" 32 nil) ("First prompt" 92 nil) ("Id" 8 nil)]
        tabulated-list-padding 1
        tabulated-list-sort-key nil
        tabulated-list-entries #'agents-sessions--entries
        header-line-format '(:eval (format " Past sessions%s   RET resume · gt transcript · / filter · gr reload · gd dashboard · q close"
                                           (if agents-sessions--filter
                                               (format "  [filter: %s]" agents-sessions--filter)
                                             ""))))
  (tabulated-list-init-header)
  (hl-line-mode 1))

;;;###autoload
(defun agents-sessions ()
  "Browse past agent sessions."
  (interactive)
  (let ((buf (get-buffer-create "*agent-sessions*")))
    (with-current-buffer buf
      (unless (derived-mode-p 'agents-sessions-mode) (agents-sessions-mode))
      (let ((inhibit-message t)) (message "Reading sessions…"))
      (tabulated-list-print t))
    (pop-to-buffer-same-window buf)))

(defun agents-sessions-reload ()
  (interactive)
  (tabulated-list-print t))

(defun agents-sessions-filter (regexp)
  "Only show sessions whose project or prompt matches REGEXP (empty clears)."
  (interactive (list (read-string "Filter: " agents-sessions--filter)))
  (setq agents-sessions--filter (unless (string-empty-p regexp) regexp))
  (tabulated-list-print))

(defun agents-sessions--cwd (file)
  ;; Cache value is (MTIME . (CWD . PROMPT)).
  (car (cdr (gethash file agents-sessions--cache))))

(defun agents-sessions-resume ()
  "Resume the session at point in a new agent shell."
  (interactive)
  (let* ((file (or (tabulated-list-get-id) (user-error "No session here")))
         (cwd (agents-sessions--cwd file))
         (id (file-name-base file)))
    (unless (and cwd (file-directory-p cwd))
      (user-error "Project directory is gone: %s" cwd))
    (let ((default-directory (file-name-as-directory cwd)))
      (agent-shell-resume-session id))))

(defun agents-sessions-view ()
  "Read the raw transcript of the session at point."
  (interactive)
  (find-file-read-only (or (tabulated-list-get-id) (user-error "No session here"))))

(provide 'agents-sessions)
;;; agents-sessions.el ends here
