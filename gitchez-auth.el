;;; gitchez-auth.el --- GitHub authentication for gitchez  -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Provides `gitchez-token', a variable the user sets to supply their GitHub
;; Personal Access Token.  Set it in your use-package config, e.g.:
;;
;;   (use-package gitchez
;;     :config
;;     (setq gitchez-token (auth-source-pick-first-password :host "api.github.com")))

;;; Code:

(defcustom gitchez-token nil
  "GitHub Personal Access Token used for API requests.
Set this in your Emacs configuration before using gitchez, e.g.:

  (setq gitchez-token \"ghp_...\")

Or derive it from a secret store:

  (setq gitchez-token (auth-source-pick-first-password :host \"api.github.com\"))"
  :type '(choice (const :tag "Not set" nil)
                 (string :tag "Token"))
  :group 'gitchez)

(defun gitchez-auth-get-token ()
  "Return the GitHub Personal Access Token from `gitchez-token'.
Signals an error if the token is not set."
  (or gitchez-token
      (error "gitchez: no token set — customize `gitchez-token' in your config")))

(provide 'gitchez-auth)
;;; gitchez-auth.el ends here
