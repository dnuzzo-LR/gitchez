;;; gitchez-cache.el --- SQLite response cache for gitchez  -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Manage a local SQLite cache at ~/.cache/gitchez/cache.db using Emacs's
;; built-in sqlite support (requires Emacs 29+).
;; Stores GitHub API responses keyed by (repo, resource) with ETag and
;; last_synced timestamp for efficient conditional requests.

;;; Code:

(defvar gitchez-cache--db nil
  "Active sqlite database connection, or nil if not yet opened.")

(defcustom gitchez-cache-file
  (expand-file-name "gitchez/cache.db"
                    (or (getenv "XDG_CACHE_HOME")
                        (expand-file-name "~/.cache")))
  "Path to the gitchez SQLite cache database file.
Changing this after gitchez has been loaded requires restarting Emacs or
calling `gitchez-cache-close' to close the existing connection."
  :type 'file
  :group 'gitchez)

(defun gitchez-cache--db ()
  "Return the active database connection, opening it if necessary."
  (unless (and gitchez-cache--db (sqlitep gitchez-cache--db))
    (make-directory (file-name-directory gitchez-cache-file) t)
    (setq gitchez-cache--db (sqlite-open gitchez-cache-file))
    (gitchez-cache--migrate gitchez-cache--db))
  gitchez-cache--db)

(defun gitchez-cache--migrate (db)
  "Run schema migrations on DB."
  (sqlite-execute db "CREATE TABLE IF NOT EXISTS responses (
    repo        TEXT NOT NULL,
    resource    TEXT NOT NULL,
    etag        TEXT,
    data        TEXT NOT NULL,
    last_synced INTEGER NOT NULL,
    PRIMARY KEY (repo, resource))"))

(defun gitchez-cache-get (repo resource)
  "Return (ETAG DATA) cached for REPO and RESOURCE, or nil if not cached."
  (when-let ((rows (sqlite-select (gitchez-cache--db)
                                  "SELECT etag, data FROM responses
                                   WHERE repo = ? AND resource = ?"
                                  (list repo resource))))
    (car rows)))

(defun gitchez-cache-set (repo resource etag data)
  "Upsert a cache row for REPO and RESOURCE with ETAG and DATA.
Updates last_synced to the current unix timestamp."
  (sqlite-execute (gitchez-cache--db)
                  "INSERT OR REPLACE INTO responses
                   (repo, resource, etag, data, last_synced)
                   VALUES (?, ?, ?, ?, ?)"
                  (list repo resource etag data (floor (float-time)))))

(defun gitchez-cache-clear (repo)
  "Delete all cached rows for REPO."
  (sqlite-execute (gitchez-cache--db)
                  "DELETE FROM responses WHERE repo = ?"
                  (list repo)))

(provide 'gitchez-cache)
;;; gitchez-cache.el ends here
