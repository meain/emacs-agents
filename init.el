;;; init.el --- Emacs Agents: an Emacs for driving many AI agents -*- lexical-binding: t -*-

;;; Commentary:
;; Layout:
;;   early-init.el          package.el off, UI, keeps caches under var/
;;   init.el                this file: elpaca bootstrap, packages, wiring
;;   lisp/agents-dashboard.el   the live agent dashboard (M-x agents-dashboard)
;;   lisp/agents-sessions.el    browser for past agent sessions
;;
;; Everything installs itself on first launch (needs network).

;;; Code:

;;;; Package manager: elpaca (same bootstrap as the main config)

(defvar elpaca-installer-version 0.12)
(defvar elpaca-directory (expand-file-name "elpaca/" user-emacs-directory))
(defvar elpaca-builds-directory (expand-file-name "builds/" elpaca-directory))
(defvar elpaca-sources-directory (expand-file-name "sources/" elpaca-directory))
(defvar elpaca-order '(elpaca :repo "https://github.com/progfolio/elpaca.git"
                              :ref nil :depth 1 :inherit ignore
                              :files (:defaults "elpaca-test.el" (:exclude "extensions"))
                              :build (:not elpaca-activate)))
(let* ((repo  (expand-file-name "elpaca/" elpaca-sources-directory))
       (build (expand-file-name "elpaca/" elpaca-builds-directory))
       (order (cdr elpaca-order))
       (default-directory repo))
  (add-to-list 'load-path (if (file-exists-p build) build repo))
  (unless (file-exists-p repo)
    (make-directory repo t)
    (when (<= emacs-major-version 28) (require 'subr-x))
    (condition-case-unless-debug err
        (if-let* ((buffer (pop-to-buffer-same-window "*elpaca-bootstrap*"))
                  ((zerop (apply #'call-process `("git" nil ,buffer t "clone"
                                                  ,@(when-let* ((depth (plist-get order :depth)))
                                                      (list (format "--depth=%d" depth) "--no-single-branch"))
                                                  ,(plist-get order :repo) ,repo))))
                  ((zerop (call-process "git" nil buffer t "checkout"
                                        (or (plist-get order :ref) "--"))))
                  (emacs (concat invocation-directory invocation-name))
                  ((zerop (call-process emacs nil buffer nil "-Q" "-L" "." "--batch"
                                        "--eval" "(byte-recompile-directory \".\" 0 'force)")))
                  ((require 'elpaca))
                  ((elpaca-generate-autoloads "elpaca" repo)))
            (progn (message "%s" (buffer-string)) (kill-buffer buffer))
          (error "%s" (with-current-buffer buffer (buffer-string))))
      ((error) (warn "%s" err) (delete-directory repo 'recursive))))
  (unless (require 'elpaca-autoloads nil t)
    (require 'elpaca)
    (elpaca-generate-autoloads "elpaca" repo)
    (let ((load-source-file-function nil)) (load "./elpaca-autoloads"))))
(add-hook 'after-init-hook #'elpaca-process-queues)
(elpaca `(,@elpaca-order))

;; use-package with :ensure routed through elpaca.
(elpaca elpaca-use-package
  (elpaca-use-package-mode)
  (setq use-package-always-ensure t))
(elpaca-wait)

;; Shared dependency of vertico, marginalia, orderless and more.  Installing
;; it in its own queue avoids elpaca racing several packages to clone it.
(use-package compat :demand t)
(elpaca-wait)

;;;; Basics

(use-package emacs
  :ensure nil
  :custom
  (ring-bell-function #'ignore)
  (use-short-answers t)
  (make-backup-files nil)
  (create-lockfiles nil)
  (global-auto-revert-non-file-buffers t)
  :config
  (load-theme 'modus-operandi t)
  (global-auto-revert-mode 1)
  (save-place-mode 1)
  (recentf-mode 1)
  (which-key-mode 1)
  (set-face-attribute 'default nil :family "Victor Mono" :height 140)
  (when (file-exists-p custom-file) (load custom-file)))

;;;; Modern feel

(use-package emacs
  :ensure nil
  :custom
  ;; Smooth, trackpad-friendly scrolling.
  (pixel-scroll-precision-use-momentum t)
  (scroll-conservatively 101)
  (scroll-margin 2)
  ;; Tidier completion and minibuffer.
  (completion-ignore-case t)
  (read-extended-command-predicate #'command-completion-default-include-p)
  (enable-recursive-minibuffers t)
  (tab-always-indent 'complete)
  (confirm-kill-emacs nil)
  (modus-themes-mixed-fonts t)
  (modus-themes-italic-constructs t)
  (modus-themes-bold-constructs t)
  :config
  (pixel-scroll-precision-mode 1)
  (context-menu-mode 1)       ; right-click menus
  (savehist-mode 1)           ; remember minibuffer history
  (delete-selection-mode 1)
  (electric-pair-mode 1)
  (repeat-mode 1)
  (column-number-mode 1)
  ;; Highlight the current line everywhere except agent buffers, where it
  ;; paints the prompt line with a background.
  (setopt global-hl-line-buffers '(not (derived-mode . agent-shell-mode)))
  (global-hl-line-mode 1)
  ;; Soft cursor, no blinking.
  (blink-cursor-mode -1)
  (setq-default cursor-type 'bar)
  ;; Simple mode line, no extra colors.  Everything that changes (agent
  ;; model, mode, context, and the busy indicator, which comes last) is
  ;; left-aligned so its changing width shifts nothing; only the static
  ;; line:column is right-aligned.
  (setq mode-line-right-align-edge 'right-margin)
  (setq-default
   mode-line-format
   '(" " (:eval (if (bound-and-true-p evil-local-mode)
                    (concat (upcase (substring (symbol-name evil-state) 0 1)) " ")
                  ""))
     (:eval (if (derived-mode-p 'agent-shell-mode) "" "%b"))
     (:eval (if (and buffer-file-name (buffer-modified-p)) " •" ""))
     (:eval (let ((info (if (derived-mode-p 'agent-shell-mode)
                            (agents--mode-info)
                          (string-trim
                           (substring-no-properties
                            (format-mode-line mode-line-misc-info))))))
              (if (string-empty-p info)
                  ""
                (concat "   " (replace-regexp-in-string "%" "%%" info)))))
     mode-line-format-right-align
     "%l:%c ")))

;; Soft pastel header and mode lines, flat (no boxes).  `custom-set-faces'
;; survives theme reloads.
(custom-set-faces
 '(header-line ((t (:background "#e9f0fb" :foreground "#3d4b66" :inherit unspecified))))
 '(mode-line ((t (:background "#efe9f8" :foreground "#4b4464" :overline nil :underline nil))))
 '(mode-line-inactive ((t (:background "#f5f3f8" :foreground "#9a95a8" :overline nil :underline nil))))
 '(mode-line-buffer-id ((t (:weight semibold :foreground unspecified))))
 ;; Chat labels: user and agent told apart by a soft pastel pill each
 ;; (blue for you, lavender for the agent), flat instead of the default
 ;; inverse, boxed badge.
 '(agent-shell-chat-me-label
   ((t (:inherit bold :inverse-video nil :box nil :background "#dce8fb" :foreground "#2f4468"))))
 '(agent-shell-chat-agent-label
   ((t (:inherit bold :inverse-video nil :box nil :background "#eadff7" :foreground "#4a3668")))))

;; Prot's spacious-padding: breathing room around windows and padding
;; inside the mode and header lines.  It pads the lines with a face box
;; matching their background, so those faces must not set `:box'.
(use-package spacious-padding
  :demand t
  :custom
  (spacious-padding-widths
   '(:internal-border-width 12
     :header-line-width 4
     :mode-line-width 4
     :tab-width 4
     :right-divider-width 12
     :scroll-bar-width 0
     :fringe-width 8))
  ;; nil keeps the pastel backgrounds of the mode and header lines.
  (spacious-padding-subtle-frame-lines nil)
  :config
  (spacious-padding-mode 1))

;; Syntax highlighting for .md files (the cheatsheet and the like).
(use-package markdown-mode
  :mode ("\\.md\\'" . markdown-mode)
  :custom
  (markdown-fontify-code-blocks-natively t)
  (markdown-hide-markup nil))

;;;; Tree-sitter

;; Emacs ships the tree-sitter support; the grammars are separate shared
;; libraries, compiled on demand into tree-sitter/ here (needs git and a C
;; compiler; the directory is git-ignored).  `treesit-auto' swaps the classic major modes for their
;; -ts-mode versions and offers to install a missing grammar the first time
;; you open that kind of file.
(setq treesit-font-lock-level 4)

(use-package treesit-auto
  :demand t
  :custom
  (treesit-auto-install 'prompt)
  :config
  (treesit-auto-add-to-auto-mode-alist 'all)
  (global-treesit-auto-mode 1))

(defvar agents-treesit-languages
  '(go gomod json yaml bash python typescript tsx javascript rust css toml dockerfile)
  "Grammars `agents-treesit-install-grammars' installs.")

(defun agents-treesit-install-grammars ()
  "Install the grammars in `agents-treesit-languages' that are missing."
  (interactive)
  (setq treesit-language-source-alist (treesit-auto--build-treesit-source-alist))
  (dolist (lang agents-treesit-languages)
    (unless (treesit-language-available-p lang)
      (message "Installing tree-sitter grammar: %s" lang)
      (condition-case err
          (treesit-install-language-grammar lang)
        (error (message "Could not install %s: %s" lang (error-message-string err))))))
  (message "Tree-sitter grammars: %s"
           (mapconcat (lambda (l) (format "%s %s" l (if (treesit-language-available-p l) "ok" "missing")))
                      agents-treesit-languages ", ")))

;;;; LSP

;; Eglot ships with Emacs.  It starts only when a server for the file's
;; language is on PATH (`eglot--guess-contact' finds out, quietly), so
;; opening a file with no server installed does nothing and says nothing.
(defun agents--eglot-maybe ()
  "Start Eglot in this buffer if a language server for it is installed."
  (when (and buffer-file-name
             (ignore-errors (eglot--guess-contact)))
    (eglot-ensure)))

(use-package eglot
  :ensure nil
  :commands (eglot eglot-ensure)
  :hook ((go-ts-mode go-mod-ts-mode python-ts-mode typescript-ts-mode tsx-ts-mode
          js-ts-mode rust-ts-mode bash-ts-mode yaml-ts-mode json-ts-mode
          css-ts-mode dockerfile-ts-mode)
         . agents--eglot-maybe)
  :custom
  (eglot-autoshutdown t)                    ; stop the server with its last buffer
  (eglot-events-buffer-config '(:size 0))   ; no growing protocol log
  (eglot-send-changes-idle-time 0.3)
  :config
  ;; Vim keys in buffers Eglot manages.  gd (definition), gD (other window)
  ;; and the rest of evil's xref bindings already work through Eglot.
  (with-eval-after-load 'evil
    (evil-define-key 'normal eglot-mode-map
      "gr" #'xref-find-references
      "ga" #'eglot-code-actions
      "K"  #'eldoc-doc-buffer))
  (define-key eglot-mode-map (kbd "C-c l r") #'eglot-rename)
  (define-key eglot-mode-map (kbd "C-c l a") #'eglot-code-actions)
  (define-key eglot-mode-map (kbd "C-c l f") #'eglot-format)
  (define-key eglot-mode-map (kbd "C-c l d") #'eldoc-doc-buffer))

;; Inline completion for the prompt and elisp buffers.
(use-package corfu
  :demand t
  :custom
  (corfu-auto t)
  (corfu-auto-delay 0.15)
  (corfu-auto-prefix 2)
  (corfu-cycle t)
  :config
  (global-corfu-mode 1)
  (corfu-popupinfo-mode 1))

(with-eval-after-load 'vertico
  (setq vertico-cycle t
        vertico-count 12))

;; Separate server, so `emacsclient -s agents' reaches this instance and
;; never the main Emacs.
(use-package server
  :ensure nil
  :config
  (setq server-name "agents")
  (unless (server-running-p) (server-start)))

;;;; Editing feel

(use-package evil
  :demand t
  :custom
  (evil-want-keybinding nil)
  (evil-want-C-u-scroll t)
  (evil-want-Y-yank-to-eol t)
  (evil-undo-system 'undo-redo)
  ;; The state shows in the mode line (a single letter), so no echo-area
  ;; "-- INSERT --" chatter.
  (evil-echo-state nil)
  ;; Our own mode line carries the state letter; evil's built-in tag would
  ;; copy the format into every buffer as a local value.
  (evil-mode-line-format nil)
  (evil-split-window-below t)
  (evil-vsplit-window-right t)
  :config
  (evil-mode 1)
  ;; Agent buffers open ready to type (insert); ESC drops to normal for
  ;; moving through the transcript with j/k, C-d/C-u, gg/G, / and so on,
  ;; and i/a/A/o gets you back to the prompt.  evil-collection adds the
  ;; agent-shell keys: y/n/! answer a permission prompt, RET toggles a
  ;; fold or submits, gs cycles the session mode, gx interrupts, go jumps
  ;; to the other agent, gc composes in a separate buffer.
  (evil-set-initial-state 'agent-shell-mode 'insert)
  ;; Vim only: our own list buffers use normal state too, with their own
  ;; keys defined in lisp/ (j/k and the other motions stay evil's).
  (dolist (mode '(agents-dashboard-mode agents-sessions-mode))
    (evil-set-initial-state mode 'normal)))

(use-package evil-collection
  :after evil
  :config (evil-collection-init))

;;;; Windows

;; M-h/j/k/l move between splits, M-v splits to the right, M-b splits
;; below (the new window takes focus, like vim).  Bound globally; evil's
;; states leave these keys alone.
(setq windmove-wrap-around t)
(defun agents-split-right () "Split to the right and focus the new window."
       (interactive) (select-window (split-window-right)))
(defun agents-split-below () "Split below and focus the new window."
       (interactive) (select-window (split-window-below)))
(global-set-key (kbd "M-h") #'windmove-left)
(global-set-key (kbd "M-j") #'windmove-down)
(global-set-key (kbd "M-k") #'windmove-up)
(global-set-key (kbd "M-l") #'windmove-right)
(global-set-key (kbd "M-v") #'agents-split-right)
(global-set-key (kbd "M-b") #'agents-split-below)
;; M-i: jump to a heading or definition in the buffer (vertico completes it).
(global-set-key (kbd "M-i") #'imenu)

(use-package vertico :demand t :config (vertico-mode 1))
(use-package orderless
  :demand t
  :custom (completion-styles '(orderless basic)))
(use-package marginalia :demand t :config (marginalia-mode 1))

;; Used for git/jj project pickers.
(use-package project :ensure nil)

;;;; agent-shell

;; agent-shell pulls in acp.el and shell-maker as dependencies.
(use-package agent-shell
  :demand t
  :custom
  ;; Run the Claude ACP adapter through npx so nothing has to be
  ;; installed globally; npx caches it after the first run.
  (agent-shell-anthropic-claude-acp-command
   '("npx" "-y" "@agentclientprotocol/claude-agent-acp"))
  (agent-shell-show-cost-indicator t)
  (agent-shell-show-context-usage-indicator 'detailed)
  ;; Type while the agent is busy: RET queues, M-RET steers.
  (agent-shell-persistent-prompt-enabled t)
  ;; Use less vertical space: no header line (model, mode and context
  ;; usage live in the mode line instead), no welcome banner, no usage
  ;; block at turn end, and no "Notices" (stderr and error chatter).
  (agent-shell-header-style nil)
  (agent-shell-show-welcome-message nil)
  (agent-shell-show-usage-at-turn-end nil)
  (agent-shell-notice-filter-function #'ignore)
  ;; Actions the agent performs stay folded to their one-line header,
  ;; always, so only the conversation is in view.
  (agent-shell-activity-group-expand-by-default nil)
  (agent-shell-tool-use-expand-by-default nil)
  (agent-shell-thought-process-expand-by-default nil)
  :hook (agent-shell-mode . agents--compact-buffer)
  :config
  ;; Vim only: in insert state evil makes RET insert a newline, so bind it
  ;; to submit (queues while the agent is busy).  S-RET and C-j add a
  ;; newline to the prompt.
  (evil-define-key 'insert agent-shell-mode-map
    (kbd "RET") #'agent-shell-submit
    (kbd "<return>") #'agent-shell-submit
    (kbd "S-<return>") #'newline
    (kbd "C-j") #'newline)
  ;; Mode line info for agent buffers: model, context, the session mode
  ;; only when it is not Auto, and the busy indicator last (it changes
  ;; width, so nothing may follow it).
  (defun agents--mode-info ()
    (let* ((state (ignore-errors (agent-shell--state)))
           (model (ignore-errors (agent-shell-get-model-name state)))
           (mode (ignore-errors (agent-shell-get-mode-name state)))
           (ctx (ignore-errors
                  (replace-regexp-in-string
                   "%%" "%"
                   (string-trim-left
                    (substring-no-properties (or (agent-shell--context-usage-indicator) ""))
                    "[ ➤]+"))))
           (busy (ignore-errors
                   (substring-no-properties (or (agent-shell--busy-indicator-frame) "")))))
      (concat (mapconcat #'identity
                         (delq nil
                               (list (and model (not (string-empty-p model)) model)
                                     (and mode (not (string-match-p "\\`auto\\'" (downcase (string-trim mode))))
                                          mode)
                                     (and ctx (not (string-empty-p ctx)) ctx)))
                         " · ")
              (if (and busy (not (string-empty-p (string-trim busy))))
                  (concat "  " (string-trim busy))
                ""))))
  ;; The header line carries just the session title.  agent-shell resets
  ;; `header-line-format' to nil on every update when its header style is
  ;; nil, so set ours right after it does.
  (defun agents--project-name ()
    (file-name-nondirectory
     (directory-file-name
      (if-let* ((p (project-current))) (project-root p) default-directory))))
  (defun agents--header-title ()
    (let* ((agent (ignore-errors
                    (map-nested-elt (agent-shell--state) '(:agent-config :buffer-name))))
           (title (ignore-errors (agent-shell-session-title)))
           (text (mapconcat #'identity
                            (delq nil (list agent (agents--project-name) title))
                            "  ·  ")))
      (replace-regexp-in-string "%" "%%" text)))
  (defun agents--set-header (&rest _)
    (when (derived-mode-p 'agent-shell-mode)
      (setq header-line-format '(" " (:eval (agents--header-title))))))
  (advice-add 'agent-shell--update-header-and-mode-line :after #'agents--set-header)
  (defun agents--keep-point-visible ()
    "Bring the cursor line back on screen if typing left it out of view.
agent-shell restores the window start for a reader scrolled back when it
rerenders above the prompt, which can leave the prompt below the visible
area (under the mode line).  Runs on typing, not on every command, so
scrolling away with the trackpad still works."
    (let ((win (selected-window)))
      (when (and (eq (window-buffer win) (current-buffer))
                 (not (pos-visible-in-window-p (point) win nil)))
        (recenter -2))))
  (defun agents--compact-buffer ()
    "Trim the spacing around an agent-shell buffer."
    (add-hook 'post-self-insert-hook #'agents--keep-point-visible nil t)
    (add-hook 'evil-insert-state-entry-hook #'agents--keep-point-visible nil t)
    (setq-local line-spacing 0
                left-margin-width 0
                right-margin-width 0
                scroll-margin 0
                fill-column 100)
    (setq-local truncate-lines nil)
    (visual-line-mode 1)
    (display-line-numbers-mode -1)
    (hl-line-mode -1)
    ;; Apply the new fringe/margin widths in every window showing it.
    (dolist (win (get-buffer-window-list (current-buffer) nil t))
      (set-window-buffer win (current-buffer))))
  (setq agent-shell-preferred-agent-config
        (agent-shell-anthropic-make-claude-code-config))
  ;; Pass the environment through so the adapter finds node, claude, etc.
  (setq agent-shell-anthropic-claude-environment
        (agent-shell-make-environment-variables :inherit-env t))
  ;; Use the existing `claude' login (no API key).
  (setq agent-shell-anthropic-authentication
        (agent-shell-anthropic-make-authentication :login t)))

;;;; Our own pieces

(add-to-list 'load-path (expand-file-name "lisp/" user-emacs-directory))
(autoload 'agents-dashboard "agents-dashboard" "Show the agent dashboard." t)
(autoload 'agents-sessions "agents-sessions" "Browse past agent sessions." t)

(autoload 'agents-switch "agents-dashboard" "Pick an agent by name." t)
(autoload 'agents-next "agents-dashboard" "Go to the next agent." t)
(autoload 'agents-previous "agents-dashboard" "Go to the previous agent." t)
(autoload 'agents-archive "agents-dashboard" "Archive the current agent." t)

(global-set-key (kbd "C-c a") #'agents-dashboard)
(global-set-key (kbd "C-c s") #'agents-sessions)
(global-set-key (kbd "C-c j") #'agents-switch)
(global-set-key (kbd "C-c n") #'agents-next)
(global-set-key (kbd "C-c p") #'agents-previous)
(global-set-key (kbd "C-c x") #'agents-archive)

;; Land on the dashboard once everything is installed and loaded.
(add-hook 'elpaca-after-init-hook
          (lambda ()
            (require 'agents-dashboard)
            (agents-dashboard)
            (delete-other-windows)))

;;; init.el ends here
