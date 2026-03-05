;;; gitchez-cache-test.el --- ERT tests for gitchez-cache.el  -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; ERT tests for the gitchez SQLite cache layer.
;; Run with: M-x ert RET t RET  (or: emacs --batch -l gitchez-cache-test.el -f ert-run-tests-batch)

;;; Code:

(require 'ert)
(require 'gitchez-cache)

(defmacro gitchez-cache-test--with-temp-db (&rest body)
  "Execute BODY with a temporary empty database bound to `gitchez-cache--db-path'."
  (declare (indent 0))
  `(let* ((gitchez-cache--db-path (make-temp-file "gitchez-cache-test-" nil ".db"))
          (gitchez-cache--db nil))
     (unwind-protect
         (progn ,@body)
       (when (and gitchez-cache--db (emacsql-live-p gitchez-cache--db))
         (emacsql-close gitchez-cache--db))
       (when (file-exists-p gitchez-cache--db-path)
         (delete-file gitchez-cache--db-path)))))

(ert-deftest gitchez-cache-test-get-miss ()
  "gitchez-cache-get returns nil when no row exists."
  (gitchez-cache-test--with-temp-db
    (should (null (gitchez-cache-get "owner/repo" "pulls")))))

(ert-deftest gitchez-cache-test-round-trip ()
  "gitchez-cache-set followed by gitchez-cache-get returns the stored etag and data."
  (gitchez-cache-test--with-temp-db
    (gitchez-cache-set "owner/repo" "pulls" "abc123" "[{\"id\":1}]")
    (let ((result (gitchez-cache-get "owner/repo" "pulls")))
      (should (consp result))
      (should (equal (car result) "abc123"))
      (should (equal (cadr result) "[{\"id\":1}]")))))

(ert-deftest gitchez-cache-test-last-synced-timestamp ()
  "last_synced is set to the current unix timestamp on gitchez-cache-set."
  (gitchez-cache-test--with-temp-db
    (let ((before (floor (float-time))))
      (gitchez-cache-set "owner/repo" "pulls" "etag1" "data1")
      (let* ((rows (emacsql (gitchez-cache--db)
                            [:select [last_synced] :from responses
                             :where (and (= repo $s1) (= resource $s2))]
                            "owner/repo" "pulls"))
             (ts (caar rows)))
        (should (integerp ts))
        (should (>= ts before))
        (should (<= ts (floor (float-time))))))))

(ert-deftest gitchez-cache-test-upsert-updates-existing-row ()
  "A second gitchez-cache-set for the same key overwrites the previous values."
  (gitchez-cache-test--with-temp-db
    (gitchez-cache-set "owner/repo" "pulls" "etag1" "data1")
    (gitchez-cache-set "owner/repo" "pulls" "etag2" "data2")
    (let ((result (gitchez-cache-get "owner/repo" "pulls")))
      (should (equal (car result) "etag2"))
      (should (equal (cadr result) "data2")))
    ;; Confirm only one row exists (no duplicates)
    (let ((rows (emacsql (gitchez-cache--db)
                         [:select * :from responses
                          :where (and (= repo $s1) (= resource $s2))]
                         "owner/repo" "pulls")))
      (should (= (length rows) 1)))))

(ert-deftest gitchez-cache-test-multiple-resources ()
  "Different resources for the same repo are stored independently."
  (gitchez-cache-test--with-temp-db
    (gitchez-cache-set "owner/repo" "pulls"  "etag-p" "pulls-data")
    (gitchez-cache-set "owner/repo" "issues" "etag-i" "issues-data")
    (should (equal (car (gitchez-cache-get "owner/repo" "pulls"))  "etag-p"))
    (should (equal (car (gitchez-cache-get "owner/repo" "issues")) "etag-i"))))

(ert-deftest gitchez-cache-test-clear-removes-only-target-repo ()
  "gitchez-cache-clear deletes all rows for the given repo and nothing else."
  (gitchez-cache-test--with-temp-db
    (gitchez-cache-set "owner/repo"  "pulls"  "e1" "d1")
    (gitchez-cache-set "owner/repo"  "issues" "e2" "d2")
    (gitchez-cache-set "other/repo"  "pulls"  "e3" "d3")
    (gitchez-cache-clear "owner/repo")
    ;; Both resources of owner/repo are gone
    (should (null (gitchez-cache-get "owner/repo" "pulls")))
    (should (null (gitchez-cache-get "owner/repo" "issues")))
    ;; other/repo is unaffected
    (should (equal (car (gitchez-cache-get "other/repo" "pulls")) "e3"))))

(ert-deftest gitchez-cache-test-nil-etag ()
  "gitchez-cache-set accepts nil as etag (for resources without ETags)."
  (gitchez-cache-test--with-temp-db
    (gitchez-cache-set "owner/repo" "pulls" nil "data1")
    (let ((result (gitchez-cache-get "owner/repo" "pulls")))
      (should (null (car result)))
      (should (equal (cadr result) "data1")))))

(provide 'gitchez-cache-test)
;;; gitchez-cache-test.el ends here
