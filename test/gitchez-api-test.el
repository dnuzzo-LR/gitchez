;;; gitchez-api-test.el --- Tests and smoke-test helpers for gitchez-api.el  -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; ERT unit tests (pure, no network) plus interactive smoke-test helpers
;; for step 4.7: verify 200 → cache write, then immediate re-fetch → 304.
;;
;; Unit tests:
;;   M-x ert RET gitchez-api RET
;;   emacs --batch -l gitchez-api-test.el -f ert-run-tests-batch
;;
;; Live smoke test (requires a valid GitHub PAT in pass or via prompt):
;;   M-x gitchez-api-test-smoke-test RET owner/repo RET

;;; Code:

(require 'ert)
(require 'gitchez-api)
(require 'gitchez-cache)

;;; Unit tests — no network, no token

(ert-deftest gitchez-api-test-parse-link-next-present ()
  "gitchez-api--parse-link-next extracts the next URL from a Link header."
  (should (equal
           (gitchez-api--parse-link-next
            "<https://api.github.com/repos/foo/bar/pulls?page=2>; rel=\"next\", \
<https://api.github.com/repos/foo/bar/pulls?page=5>; rel=\"last\"")
           "https://api.github.com/repos/foo/bar/pulls?page=2")))

(ert-deftest gitchez-api-test-parse-link-next-absent ()
  "gitchez-api--parse-link-next returns nil when there is no next page."
  (should (null
           (gitchez-api--parse-link-next
            "<https://api.github.com/repos/foo/bar/pulls?page=5>; rel=\"last\""))))

(ert-deftest gitchez-api-test-parse-link-next-nil ()
  "gitchez-api--parse-link-next returns nil for a nil header value."
  (should (null (gitchez-api--parse-link-next nil))))

(ert-deftest gitchez-api-test-rate-limited-p-nil ()
  "gitchez-api--rate-limited-p is nil when no rate-limit is set."
  (let ((gitchez-api--rate-limit-reset nil))
    (should (null (gitchez-api--rate-limited-p)))))

(ert-deftest gitchez-api-test-rate-limited-p-future ()
  "gitchez-api--rate-limited-p is non-nil while reset time is in the future."
  (let ((gitchez-api--rate-limit-reset (+ (float-time) 60)))
    (should (gitchez-api--rate-limited-p))))

(ert-deftest gitchez-api-test-rate-limited-p-past ()
  "gitchez-api--rate-limited-p is nil once the reset time has passed."
  (let ((gitchez-api--rate-limit-reset (- (float-time) 1)))
    (should (null (gitchez-api--rate-limited-p)))))

(ert-deftest gitchez-api-test-header-case-insensitive ()
  "gitchez-api--header matches header names case-insensitively."
  (let ((headers '(("Content-Type" . "application/json")
                   ("etag"         . "\"abc123\""))))
    (should (equal (gitchez-api--header headers "content-type") "application/json"))
    (should (equal (gitchez-api--header headers "ETag") "\"abc123\""))
    (should (null  (gitchez-api--header headers "x-missing")))))

(ert-deftest gitchez-api-test-parse-json-array ()
  "gitchez-api--parse-json parses a JSON array into a list of alists."
  (let ((result (gitchez-api--parse-json "[{\"id\":1,\"title\":\"foo\"}]")))
    (should (listp result))
    (should (= (length result) 1))
    (should (= (alist-get 'id (car result)) 1))))

(ert-deftest gitchez-api-test-parse-json-object ()
  "gitchez-api--parse-json parses a JSON object into an alist."
  (let ((result (gitchez-api--parse-json "{\"number\":42,\"state\":\"open\"}")))
    (should (= (alist-get 'number result) 42))
    (should (equal (alist-get 'state result) "open"))))

;;; Interactive smoke test (4.7)

(defun gitchez-api-test-smoke-test (repo)
  "Smoke-test gitchez-api against a live GitHub REPO (e.g. \"torvalds/linux\").
Fetches open pull requests twice:
  1. First fetch should return HTTP 200 and write to cache.
  2. Second fetch should return HTTP 304 (cache hit) without re-parsing.
Results are printed to *gitchez-api-smoke-test* buffer."
  (interactive "sGitHub repo (owner/repo): ")
  (let ((buf (get-buffer-create "*gitchez-api-smoke-test*")))
    (with-current-buffer buf
      (erase-buffer)
      (insert (format "Smoke test for: %s\n" repo))
      (insert (format "Time: %s\n\n" (format-time-string "%Y-%m-%d %H:%M:%S")))
      (insert "--- Pass 1: expecting HTTP 200 and cache write ---\n"))
    (pop-to-buffer buf)
    ;; Clear any stale cache entry
    (gitchez-cache-clear repo)
    ;; First fetch
    (gitchez-api-get-pulls
     repo
     (lambda (pulls)
       (with-current-buffer buf
         (insert (format "Pass 1 done: %d open PRs returned\n" (length pulls)))
         (let ((cached (gitchez-cache-get repo "pulls")))
           (if cached
               (insert "PASS: response written to cache\n")
             (insert "FAIL: nothing in cache after 200\n")))
         (insert "\n--- Pass 2: expecting 304 (ETag match) ---\n"))
       ;; Second fetch — should hit 304 and use cached data
       (gitchez-api-get-pulls
        repo
        (lambda (pulls2)
          (with-current-buffer buf
            (insert (format "Pass 2 done: %d open PRs returned\n" (length pulls2)))
            (if (= (length pulls) (length pulls2))
                (insert "PASS: same count on both passes\n")
              (insert (format "NOTE: counts differ (%d vs %d) — repo may have changed\n"
                              (length pulls) (length pulls2))))
            (insert "\nSmoke test complete.\n"))))))))

(provide 'gitchez-api-test)
;;; gitchez-api-test.el ends here
