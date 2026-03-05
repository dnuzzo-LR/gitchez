;;; gitchez-api.el --- GitHub API client for gitchez  -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Async HTTP client built on `plz'.  Handles ETags, HTTP 304 cache hits,
;; rate limiting, and pagination via Link headers.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'plz)
(require 'gitchez-auth)
(require 'gitchez-cache)

(defconst gitchez-api--base-url "https://api.github.com"
  "Base URL for the GitHub REST API.")

(defvar gitchez-api--rate-limit-reset nil
  "Unix timestamp at which the current rate-limit window ends, or nil.")

;;; Internal helpers

(defun gitchez-api--rate-limited-p ()
  "Return non-nil if we are currently rate-limited by GitHub."
  (and gitchez-api--rate-limit-reset
       (< (float-time) gitchez-api--rate-limit-reset)))

(defun gitchez-api--build-headers (&optional etag)
  "Return default GitHub API request headers, appending If-None-Match when ETAG."
  (let ((headers `(("Authorization"        . ,(concat "Bearer " (gitchez-auth-get-token)))
                   ("Accept"               . "application/vnd.github+json")
                   ("X-GitHub-Api-Version" . "2022-11-28"))))
    (when etag
      (push (cons "If-None-Match" etag) headers))
    headers))

(defun gitchez-api--header (resp-headers name)
  "Return the value of header NAME (case-insensitive) from RESP-HEADERS."
  (cdr (assoc-string name resp-headers t)))

(defun gitchez-api--parse-json (body)
  "Parse JSON string BODY; return an alist (object) or list (array)."
  (let ((json-object-type 'alist)
        (json-array-type  'list)
        (json-key-type    'symbol))
    (json-read-from-string body)))

(defun gitchez-api--parse-link-next (link-header)
  "Return the rel=\"next\" URL from LINK-HEADER, or nil."
  (when (and link-header
             (string-match "<\\([^>]+\\)>;[[:space:]]*rel=\"next\""
                           link-header))
    (match-string 1 link-header)))

(defun gitchez-api--handle-rate-limit (resp-headers status)
  "Record and announce rate limiting from RESP-HEADERS on STATUS response."
  (let* ((reset-str (gitchez-api--header resp-headers "x-ratelimit-reset"))
         (reset-ts  (when reset-str (string-to-number reset-str))))
    (setq gitchez-api--rate-limit-reset reset-ts)
    (if reset-ts
        (message "gitchez: GitHub rate limit hit; resets at %s"
                 (format-time-string "%H:%M:%S" (seconds-to-time reset-ts)))
      (message "gitchez: GitHub returned HTTP %d" status))))

;;; Base async request (4.1)

(defun gitchez-api--request (url callback &optional etag error-callback)
  "Async GET URL; CALLBACK receives the `plz-response' on success.
Attaches Authorization and If-None-Match (when ETAG) headers.
ERROR-CALLBACK, if non-nil, is called with the plz error on failure;
otherwise a message is emitted.
Returns nil immediately and emits a message when rate-limited."
  (if (gitchez-api--rate-limited-p)
      (message "gitchez: rate-limited until %s"
               (format-time-string "%H:%M:%S"
                                   (seconds-to-time gitchez-api--rate-limit-reset)))
    (message "gitchez: GET %s%s" url (if etag (format " [ETag: %s]" etag) ""))
    (plz 'get url
      :headers (gitchez-api--build-headers etag)
      :as 'response
      :then callback
      :else (or error-callback
                (lambda (err)
                  (message "gitchez: request to %s failed — %s"
                           url (if (plz-error-p err)
                                   (or (plz-error-message err) (format "%S" err))
                                 (format "%S" err))))))))

;;; Paginated list fetch (4.2, 4.3, 4.4, 4.5)

(defun gitchez-api--fetch-list (url repo resource callback
                             &optional accumulated cached-data etag error-callback)
  "Fetch URL for REPO/RESOURCE, following pagination, then call CALLBACK with list.
ACCUMULATED collects parsed items across pages; CACHED-DATA and ETAG handle
conditional requests on the first page.  CALLBACK receives the full list.
ERROR-CALLBACK, if non-nil, is called with the plz error on network failure.
On the first-page error, falls back to CACHED-DATA when available.
Partial results from interrupted pagination are never written to cache."
  (let ((on-error
         (lambda (err)
           (let ((err-msg (if (plz-error-p err)
                              (or (plz-error-message err) (format "%S" err))
                            (format "%S" err))))
             (if (and (null accumulated) cached-data)
                 (progn
                   (message "gitchez: network error for %s/%s — %s; using cached data"
                            repo resource err-msg)
                   (funcall callback (gitchez-api--parse-json cached-data)))
               (message "gitchez: network error for %s/%s — %s" repo resource err-msg)))
           (when error-callback
             (funcall error-callback err)))))
    (gitchez-api--request
     url
     (lambda (response)
       (let ((status       (plz-response-status  response))
             (resp-headers (plz-response-headers response))
             (body         (plz-response-body    response)))
         (cond
          ;; 4.2: 304 Not Modified — return cached data unchanged
          ((= status 304)
           (message "gitchez: 304 Not Modified for %s/%s — using cache" repo resource)
           (funcall callback (gitchez-api--parse-json (or cached-data "[]"))))

          ;; 4.3: 200 OK — parse, accumulate, follow next page or finish
          ((= status 200)
           (let* ((page-data (gitchez-api--parse-json body))
                  (all-data  (append accumulated page-data))
                  (link      (gitchez-api--header resp-headers "link"))
                  (next-url  (gitchez-api--parse-link-next link))
                  (new-etag  (gitchez-api--header resp-headers "etag")))
             (message "gitchez: 200 OK %s/%s — page has %d items, total so far %d%s"
                      repo resource (length page-data) (length all-data)
                      (if next-url " (more pages…)" ""))
             (if next-url
                 ;; 4.5: More pages — recurse without ETag (only sent on page 1)
                 (gitchez-api--fetch-list next-url repo resource callback
                                       all-data cached-data nil error-callback)
               ;; Last page: write complete list to cache, then call callback
               (gitchez-cache-set repo resource new-etag (json-encode all-data))
               (funcall callback all-data))))

          ;; 4.4: Rate limiting
          ((memq status '(403 429))
           (gitchez-api--handle-rate-limit resp-headers status))

          (t
           (message "gitchez: unexpected HTTP %d from %s" status url)))))
     ;; Only send ETag on the very first request (accumulated is nil)
     (when (null accumulated) etag)
     on-error)))

;;; Single-item fetch (4.2, 4.3, 4.4)

(defun gitchez-api--fetch-item (url repo resource callback &optional error-callback)
  "Fetch a single JSON object at URL for REPO/RESOURCE; call CALLBACK with it.
On network failure, falls back to cached data when available; then calls
ERROR-CALLBACK with the plz error if provided."
  (let* ((cached      (gitchez-cache-get repo resource))
         (etag        (when cached (car cached)))
         (cached-data (when cached (cadr cached))))
    (gitchez-api--request
     url
     (lambda (response)
       (let ((status       (plz-response-status  response))
             (resp-headers (plz-response-headers response))
             (body         (plz-response-body    response)))
         (cond
          ;; 4.2: 304 — return parsed cached data
          ((= status 304)
           (when cached-data
             (funcall callback (gitchez-api--parse-json cached-data))))

          ;; 4.3: 200 — store raw JSON body, return parsed object
          ((= status 200)
           (let ((new-etag (gitchez-api--header resp-headers "etag")))
             (gitchez-cache-set repo resource new-etag body)
             (funcall callback (gitchez-api--parse-json body))))

          ;; 4.4: Rate limiting
          ((memq status '(403 429))
           (gitchez-api--handle-rate-limit resp-headers status))

          (t
           (message "gitchez: unexpected HTTP %d from %s" status url)))))
     etag
     (lambda (err)
       (let ((err-msg (if (plz-error-p err)
                          (or (plz-error-message err) (format "%S" err))
                        (format "%S" err))))
         (if cached-data
             (progn
               (message "gitchez: network error for %s/%s — %s; using cached data"
                        repo resource err-msg)
               (funcall callback (gitchez-api--parse-json cached-data)))
           (message "gitchez: network error for %s/%s — %s" repo resource err-msg)))
       (when error-callback
         (funcall error-callback err))))))

;;; GraphQL support (sprint / Projects v2)

(defconst gitchez-api--graphql-sprint-query
  "query($owner: String!, $repo: String!) {
     repository(owner: $owner, name: $repo) {
       projectsV2(first: 20) {
         nodes {
           items(first: 100) {
             nodes {
               content {
                 ... on Issue { number }
                 ... on PullRequest { number }
               }
               fieldValues(first: 20) {
                 nodes {
                   ... on ProjectV2ItemFieldIterationValue {
                     iterationId title startDate duration
                   }
                 }
               }
             }
           }
         }
       }
     }
     organization(login: $owner) {
       projectsV2(first: 20) {
         nodes {
           items(first: 100) {
             nodes {
               content {
                 ... on Issue { number repository { nameWithOwner } }
                 ... on PullRequest { number repository { nameWithOwner } }
               }
               fieldValues(first: 20) {
                 nodes {
                   ... on ProjectV2ItemFieldIterationValue {
                     iterationId title startDate duration
                   }
                 }
               }
             }
           }
         }
       }
     }
   }"
  "GraphQL query to fetch sprint iteration data for all project items in a repo.
Queries both repo-linked projects and org-level projects (filtered by repo).")

(defun gitchez-api--graphql-request (query variables callback &optional error-callback)
  "POST a GraphQL QUERY with VARIABLES to GitHub; call CALLBACK with parsed result.
ERROR-CALLBACK, if non-nil, is called with the plz error on failure."
  (if (gitchez-api--rate-limited-p)
      (message "gitchez: rate-limited until %s"
               (format-time-string "%H:%M:%S"
                                   (seconds-to-time gitchez-api--rate-limit-reset)))
    (let ((body (json-encode `((query . ,query) (variables . ,variables)))))
      (plz 'post (concat gitchez-api--base-url "/graphql")
        :headers (gitchez-api--build-headers)
        :body body
        :as 'response
        :then (lambda (response)
                (let ((status (plz-response-status response))
                      (resp-headers (plz-response-headers response))
                      (resp-body   (plz-response-body   response)))
                  (cond
                   ((= status 200)
                    (funcall callback (gitchez-api--parse-json resp-body)))
                   ((memq status '(403 429))
                    (gitchez-api--handle-rate-limit resp-headers status))
                   (t
                    (message "gitchez: GraphQL error HTTP %d" status)))))
        :else (or error-callback
                  (lambda (err)
                    (message "gitchez: GraphQL request failed — %s"
                             (if (plz-error-p err)
                                 (or (plz-error-message err) (format "%S" err))
                               (format "%S" err)))))))))

(defun gitchez-api--sprint-items-into (sprints items &optional filter-nwo)
  "Populate SPRINTS hash-table from project ITEMS (list of nodes).
When FILTER-NWO is non-nil, only include items whose content repository
nameWithOwner equals FILTER-NWO (used for org-level project items)."
  (dolist (item items)
    (let* ((content (alist-get 'content item))
           (number  (alist-get 'number content))
           (nwo     (alist-get 'nameWithOwner (alist-get 'repository content)))
           (fvs     (alist-get 'nodes (alist-get 'fieldValues item))))
      (when (and number (or (null filter-nwo) (equal nwo filter-nwo)))
        (dolist (fv fvs)
          (when (alist-get 'iterationId fv)
            (puthash number fv sprints)))))))

(defun gitchez-api--sprint-data-from-result (result repo)
  "Extract sprint data from GraphQL RESULT for REPO (\"owner/repo\" string).
Returns a hash-table mapping issue/PR number (integer) to a sprint alist
with keys `title', `startDate', `duration', and `iterationId'.
Merges results from both repo-linked projects and org-level projects."
  (let ((sprints  (make-hash-table :test 'eql))
        (data     (alist-get 'data result)))
    ;; Repo-linked projects: items all belong to this repo, no filtering needed.
    (let ((repo-data (alist-get 'repository data)))
      (dolist (project (alist-get 'nodes (alist-get 'projectsV2 repo-data)))
        (gitchez-api--sprint-items-into
         sprints (alist-get 'nodes (alist-get 'items project)) nil)))
    ;; Org-level projects: filter items to only those from this repo.
    (let ((org-data (alist-get 'organization data)))
      (when org-data
        (dolist (project (alist-get 'nodes (alist-get 'projectsV2 org-data)))
          (gitchez-api--sprint-items-into
           sprints (alist-get 'nodes (alist-get 'items project)) repo))))
    sprints))

(defun gitchez-api-get-sprint-data (repo callback &optional error-callback)
  "Fetch sprint (Projects v2 iteration) data for REPO from GitHub GraphQL API.
CALLBACK receives a hash-table mapping issue/PR number (integer) to a sprint
alist.  On failure, ERROR-CALLBACK is called if provided, or a message emitted."
  (let* ((parts (split-string repo "/"))
         (owner (car  parts))
         (name  (cadr parts)))
    (gitchez-api--graphql-request
     gitchez-api--graphql-sprint-query
     `((owner . ,owner) (repo . ,name))
     (lambda (result)
       (funcall callback (gitchez-api--sprint-data-from-result result repo)))
     error-callback)))

;;; Public endpoint wrappers (4.6)

(defun gitchez-api-get-pulls (repo callback &optional error-callback)
  "Fetch open pull requests for REPO and call CALLBACK with the list.
ERROR-CALLBACK, if non-nil, is called with the plz error on network failure."
  (let* ((cached      (gitchez-cache-get repo "pulls"))
         (etag        (when cached (car cached)))
         (cached-data (when cached (cadr cached))))
    (gitchez-api--fetch-list
     (format "%s/repos/%s/pulls?state=open&per_page=100" gitchez-api--base-url repo)
     repo "pulls" callback nil cached-data etag error-callback)))

(defun gitchez-api-get-issues (repo callback &optional error-callback)
  "Fetch open issues (excluding pull requests) for REPO; call CALLBACK with list.
ERROR-CALLBACK, if non-nil, is called with the plz error on network failure."
  (let* ((cached      (gitchez-cache-get repo "issues"))
         (etag        (when cached (car cached)))
         (cached-data (when cached (cadr cached))))
    (gitchez-api--fetch-list
     (format "%s/repos/%s/issues?state=open&per_page=100" gitchez-api--base-url repo)
     repo "issues"
     ;; Filter out items that are also pull requests (GitHub API includes them)
     (lambda (items)
       (funcall callback
                (cl-remove-if (lambda (item) (alist-get 'pull_request item))
                              items)))
     nil cached-data etag error-callback)))

(defun gitchez-api-get-pull (repo number callback &optional error-callback)
  "Fetch pull request NUMBER for REPO and call CALLBACK with the result.
ERROR-CALLBACK, if non-nil, is called with the plz error on network failure."
  (gitchez-api--fetch-item
   (format "%s/repos/%s/pulls/%s" gitchez-api--base-url repo number)
   repo (format "pulls/%s" number) callback error-callback))

(defun gitchez-api-get-issue (repo number callback &optional error-callback)
  "Fetch issue NUMBER for REPO and call CALLBACK with the result.
ERROR-CALLBACK, if non-nil, is called with the plz error on network failure."
  (gitchez-api--fetch-item
   (format "%s/repos/%s/issues/%s" gitchez-api--base-url repo number)
   repo (format "issues/%s" number) callback error-callback))

(defun gitchez-api-get-comments (repo number callback &optional error-callback)
  "Fetch comments for issue/PR NUMBER in REPO; call CALLBACK with the list.
ERROR-CALLBACK, if non-nil, is called with the plz error on network failure."
  (let* ((resource    (format "comments/%s" number))
         (cached      (gitchez-cache-get repo resource))
         (etag        (when cached (car cached)))
         (cached-data (when cached (cadr cached))))
    (gitchez-api--fetch-list
     (format "%s/repos/%s/issues/%s/comments?per_page=100"
             gitchez-api--base-url repo number)
     repo resource callback nil cached-data etag error-callback)))

(defun gitchez-api-get-pull-commits (repo number callback &optional error-callback)
  "Fetch commits for pull request NUMBER in REPO; call CALLBACK with the list.
Each element is a GitHub commit object alist.  Results are cached with ETags.
ERROR-CALLBACK, if non-nil, is called with the plz error on network failure."
  (let* ((resource    (format "pull-commits/%s" number))
         (cached      (gitchez-cache-get repo resource))
         (etag        (when cached (car cached)))
         (cached-data (when cached (cadr cached))))
    (gitchez-api--fetch-list
     (format "%s/repos/%s/pulls/%s/commits?per_page=100"
             gitchez-api--base-url repo number)
     repo resource callback nil cached-data etag error-callback)))

(provide 'gitchez-api)
;;; gitchez-api.el ends here
