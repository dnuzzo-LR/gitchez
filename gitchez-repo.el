;;; gitchez-repo.el --- Repository detection for gitchez  -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Parse .git/config to detect the current repository's GitHub owner/repo
;; from the remote "origin" URL.  Handles both SSH and HTTPS URL formats.

;;; Code:

(defun gitchez-repo--git-root ()
  "Return the root directory of the current git repository, or nil."
  (when-let ((root (locate-dominating-file default-directory ".git")))
    (expand-file-name root)))

(defun gitchez-repo--parse-origin-url (config-file)
  "Parse CONFIG-FILE (.git/config) and return the remote \"origin\" URL.
Returns the URL string or nil if no origin remote is found."
  (with-temp-buffer
    (insert-file-contents config-file)
    (goto-char (point-min))
    (let ((in-origin nil)
          (url nil))
      (while (and (not url) (not (eobp)))
        (let ((line (buffer-substring-no-properties
                     (line-beginning-position)
                     (line-end-position))))
          (cond
           ;; Section header: set flag when entering [remote "origin"]
           ((string-match "^\\[\\(.+\\)\\]" line)
            (setq in-origin
                  (string-equal (string-trim (match-string 1 line))
                                "remote \"origin\"")))
           ;; url = <value> inside the origin section
           ((and in-origin
                 (string-match "^[[:space:]]*url[[:space:]]*=[[:space:]]*\\(.+\\)$" line))
            (setq url (string-trim (match-string 1 line))))))
        (forward-line 1))
      url)))

(defun gitchez-repo--url-to-owner-repo (url)
  "Extract \"owner/repo\" from a GitHub remote URL.
Handles SSH format (git@github.com:owner/repo.git) and
HTTPS format (https://github.com/owner/repo.git)."
  (cond
   ;; SSH: git@github.com:owner/repo.git
   ((string-match "git@[^:]+:\\([^/]+/[^./]+\\)\\.git$" url)
    (match-string 1 url))
   ((string-match "git@[^:]+:\\([^/]+/[^./]+\\)$" url)
    (match-string 1 url))
   ;; HTTPS: https://github.com/owner/repo.git
   ((string-match "https?://[^/]+/\\([^/]+/[^./]+\\)\\.git$" url)
    (match-string 1 url))
   ((string-match "https?://[^/]+/\\([^/]+/[^./]+\\)$" url)
    (match-string 1 url))
   (t nil)))

;;;###autoload
(defun gitchez-repo-current ()
  "Return \"owner/repo\" for the current git repository.
Parses .git/config to extract the remote \"origin\" URL.
Signals an error if not inside a git repository or no origin remote exists."
  (let* ((root (gitchez-repo--git-root))
         (_ (unless root
              (error "gitchez: not inside a git repository")))
         (config-file (expand-file-name ".git/config" root))
         (_ (unless (file-readable-p config-file)
              (error "gitchez: cannot read %s" config-file)))
         (url (gitchez-repo--parse-origin-url config-file))
         (_ (unless url
              (error "gitchez: no remote \"origin\" found in %s" config-file)))
         (owner-repo (gitchez-repo--url-to-owner-repo url)))
    (unless owner-repo
      (error "gitchez: cannot parse owner/repo from URL: %s" url))
    owner-repo))

(provide 'gitchez-repo)
;;; gitchez-repo.el ends here
