;;; gitchez.el --- GitHub PR & Issue manager for Emacs  -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: TODO
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1") (plz "0.9"))
;; Keywords: tools github vc
;; URL: https://github.com/TODO/gitchez

;;; Commentary:

;; Gitchez is an Emacs package for browsing GitHub Pull Requests and Issues for
;; the repository detected from your local .git/config.  It uses HTTP ETags
;; for efficient syncing and caches responses locally in SQLite.
;;
;; Usage: M-x gitchez

;;; Code:

(require 'gitchez-repo)
(require 'gitchez-auth)
(require 'gitchez-cache)
(require 'gitchez-api)
(require 'gitchez-ui)
(require 'gitchez-transient)

(defgroup gitchez nil
  "GitHub PR and Issue manager."
  :group 'tools
  :prefix "gitchez-")

;;;###autoload
(defun gitchez ()
  "Open the gitchez PR/Issue browser for the current git repository.
Signals a user-friendly error when not inside a git repository or when
the remote origin URL cannot be parsed."
  (interactive)
  (condition-case err
      (gitchez-ui-open (gitchez-repo-current) default-directory)
    (error (message "%s" (error-message-string err)))))

(provide 'gitchez)
;;; gitchez.el ends here
