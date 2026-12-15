;;; early-init.el --- Emacs Agents: early init -*- lexical-binding: t -*-

;;; Commentary:
;; A separate Emacs configuration for working with AI agents through
;; agent-shell.  Launch with `,emacs-agents' (or
;; `emacs --init-directory ~/.dotfiles/emacs-agents/.config/emacs-agents').
;; Packages are managed by elpaca (bootstrapped in init.el), so package.el
;; stays off.

;;; Code:

(setq package-enable-at-startup nil)

;; Native compilation: quiet, async.
(setq native-comp-async-report-warnings-errors 'silent)
;; Advising a primitive (evil does, for `select-window') makes Emacs compile
;; a trampoline, and clang rejects the macOS version this system reports
;; ("-mmacosx-version-min=18.0").  Pin a version it accepts.
(unless (getenv "MACOSX_DEPLOYMENT_TARGET")
  (setenv "MACOSX_DEPLOYMENT_TARGET" "15.0"))

;; Keep everything this config writes out of the repo and out of the
;; regular Emacs config: caches go to `var/' under this directory.
(let ((var (expand-file-name "var/" user-emacs-directory)))
  (make-directory var t)
  (setq custom-file (expand-file-name "custom.el" var)
        auto-save-list-file-prefix (expand-file-name "auto-save-list/" var)
        backup-directory-alist `(("." . ,(expand-file-name "backups/" var)))
        recentf-save-file (expand-file-name "recentf" var)
        eln-cache-dir (expand-file-name "eln-cache/" var))
  (when (boundp 'native-comp-eln-load-path)
    (setcar native-comp-eln-load-path (expand-file-name "eln-cache/" var))))

;; macOS modifiers, same as the main config.
(setq mac-option-modifier 'meta
      mac-command-modifier 'super)

;; Plain, quiet frame.  Light mode.
(setq inhibit-startup-screen t
      frame-title-format "Emacs Agents")
(menu-bar-mode -1)
(tool-bar-mode -1)
(scroll-bar-mode -1)
(add-to-list 'default-frame-alist '(width . 180))
(add-to-list 'default-frame-alist '(height . 52))
;; Modern macOS frame: titlebar blends with the theme, no proxy icon,
;; smooth resizing.  The inner border comes from `spacious-padding' (init.el).
(add-to-list 'default-frame-alist '(ns-transparent-titlebar . t))
(add-to-list 'default-frame-alist '(ns-appearance . light))
(setq ns-use-proxy-icon nil
      frame-resize-pixelwise t
      window-resize-pixelwise t)

(setq gc-cons-threshold (* 64 1024 1024))

;;; early-init.el ends here
