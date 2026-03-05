;;; gitchez-ui.el --- UI (list and detail views) for gitchez  -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Implements `gitchez-mode', a major mode derived from `tabulated-list-mode',
;; for browsing GitHub PRs and Issues.  Also provides the Detail View buffer.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'gitchez-api)
(require 'gitchez-cache)

;;; Session-scoped cherry-pick commit list (11.0)

(defvar gitchez--commit-list nil
  "Session-scoped list of commits staged for cherry-picking.
Each element is a list (SHA SHORT-MSG SOURCE-PR) where SHA is the full commit
hash string, SHORT-MSG is the first line of the commit message, and SOURCE-PR
is the PR number (integer) the commit was sourced from.")

;;; Buffer-local state

(defvar-local gitchez-ui--repo nil
  "The \"owner/repo\" string for the current gitchez buffer.")

(defvar-local gitchez-ui--resource "pulls"
  "Either \"pulls\", \"issues\", or \"commits\"; the resource currently displayed.")

(defvar-local gitchez-ui--local-dir nil
  "Local filesystem path of the git repository for the current gitchez buffer.
Used by `gitchez-ui-cherry-pick' to run git commands in the right directory.")

(defvar-local gitchez-ui--pr-count nil
  "Cached count of open PRs, or nil if not yet fetched.")

(defvar-local gitchez-ui--issue-count nil
  "Cached count of open issues, or nil if not yet fetched.")

(defvar-local gitchez-ui--sync-state 'idle
  "Symbol describing sync state: `idle', `checking', or `error'.")

;;; Column visibility and filter state (10.0, 10.1)

(defvar-local gitchez-ui--column-visibility
  '((number . t) (title . t) (author . t)
    (assignee . nil) (milestone . nil) (labels . t) (updated . t) (sprint . nil))
  "Alist of column-symbol -> visible-p controlling the list view columns.")

(defvar-local gitchez-ui--filters nil
  "Plist of active filters: (:assignee STR :milestone STR :label STR :sprint STR).
A nil value for a key means no active filter on that field.")

(defvar-local gitchez-ui--sprint-data nil
  "Hash-table mapping issue/PR number (integer) to sprint alist, or nil.")

(defvar-local gitchez-ui--all-items nil
  "Full unfiltered list of items for the current resource.")

;;; Dynamic column format (10.1)

(defun gitchez-ui--build-format ()
  "Build `tabulated-list-format' from `gitchez-ui--column-visibility'."
  (let ((vis gitchez-ui--column-visibility)
        cols)
    (when (alist-get 'number    vis) (push '("#"         5  t) cols))
    (when (alist-get 'title     vis) (push '("Title"    50  t) cols))
    (when (alist-get 'author    vis) (push '("Author"   16  t) cols))
    (when (alist-get 'assignee  vis) (push '("Assignee" 16  t) cols))
    (when (alist-get 'milestone vis) (push '("Milestone" 16 t) cols))
    (when (alist-get 'labels    vis) (push '("Labels"   24  t) cols))
    (when (alist-get 'updated   vis) (push '("Updated"  12  t) cols))
    (when (alist-get 'sprint    vis) (push '("Sprint"   16  t) cols))
    (apply #'vector (nreverse cols))))

;;; Status display (5.4)

(defun gitchez-ui--status-string ()
  "Return the mode-line status string for the current gitchez buffer."
  (if (equal gitchez-ui--resource "commits")
      (format " Commits  |  %d staged for cherry-pick"
              (length gitchez--commit-list))
    (let ((sync-str (pcase gitchez-ui--sync-state
                      ('checking "Checking for updates\u2026")
                      ('error    "Sync error")
                      (_         "Ready")))
          (pr-str    (if gitchez-ui--pr-count
                         (format "%d open PR%s"
                                 gitchez-ui--pr-count
                                 (if (= gitchez-ui--pr-count 1) "" "s"))
                       "PRs: ?"))
          (issue-str (if gitchez-ui--issue-count
                         (format "%d open Issue%s"
                                 gitchez-ui--issue-count
                                 (if (= gitchez-ui--issue-count 1) "" "s"))
                       "Issues: ?")))
      (format " %s  |  %s  |  %s" sync-str pr-str issue-str))))

;;; Mode definition (5.1)

;;;###autoload
(define-derived-mode gitchez-mode tabulated-list-mode "Gitchez"
  "Major mode for browsing GitHub PRs and Issues."
  (setq tabulated-list-format (gitchez-ui--build-format))
  (setq tabulated-list-sort-key nil)
  (tabulated-list-init-header)
  (setq mode-line-format '((:eval (gitchez-ui--status-string)))))

;;; Key bindings (5.5, 5.6, 5.7, 10.1, 11.1–11.5)

(keymap-set gitchez-mode-map "TAB"           #'gitchez-ui-toggle-resource)
(keymap-set gitchez-mode-map "RET"           #'gitchez-ui-open-detail)
(keymap-set gitchez-mode-map "<down-mouse-1>" #'gitchez-ui--mouse-open-detail)
(keymap-set gitchez-mode-map "g"             #'gitchez-ui-force-sync)
(keymap-set gitchez-mode-map "v"             #'gitchez-view)
(keymap-set gitchez-mode-map "c"             #'gitchez-ui-switch-to-commits) ; 11.1
(keymap-set gitchez-mode-map "a"             #'gitchez-ui-add-pr-commits)   ; 11.2
(keymap-set gitchez-mode-map "d"             #'gitchez-ui-commits-remove)   ; 11.3
(keymap-set gitchez-mode-map "D"             #'gitchez-ui-commits-clear)    ; 11.4
(keymap-set gitchez-mode-map "x"             #'gitchez-ui-cherry-pick)      ; 11.5

;;; Entry rendering (5.3)

(defun gitchez-ui--format-labels (labels)
  "Return a comma-joined string of label names from LABELS alist list."
  (if labels
      (mapconcat (lambda (l) (alist-get 'name l)) labels ", ")
    ""))

(defun gitchez-ui--format-date (iso-str)
  "Return a YYYY-MM-DD string from the ISO-8601 ISO-STR, or \"\" on failure."
  (if (and iso-str (not (string-empty-p iso-str)))
      (format-time-string "%Y-%m-%d" (date-to-time iso-str))
    ""))

(defun gitchez-ui--entry-from-item (item)
  "Convert a GitHub PR/issue ITEM alist to a `tabulated-list-entries' entry.
Respects `gitchez-ui--column-visibility' to include only visible columns."
  (let* ((vis       gitchez-ui--column-visibility)
         (number    (alist-get 'number item))
         (title     (or (alist-get 'title item) ""))
         (author    (or (alist-get 'login (alist-get 'user item)) ""))
         (assignees (mapconcat (lambda (a) (alist-get 'login a))
                               (alist-get 'assignees item) ", "))
         (milestone (or (alist-get 'title (alist-get 'milestone item)) ""))
         (labels    (gitchez-ui--format-labels (alist-get 'labels item)))
         (updated   (gitchez-ui--format-date   (alist-get 'updated_at item)))
         (sprint    (or (alist-get 'title
                                   (when gitchez-ui--sprint-data
                                     (gethash number gitchez-ui--sprint-data)))
                        ""))
         cols)
    (when (alist-get 'number    vis) (push (number-to-string number) cols))
    (when (alist-get 'title     vis) (push title cols))
    (when (alist-get 'author    vis) (push author cols))
    (when (alist-get 'assignee  vis) (push assignees cols))
    (when (alist-get 'milestone vis) (push milestone cols))
    (when (alist-get 'labels    vis) (push labels cols))
    (when (alist-get 'updated   vis) (push updated cols))
    (when (alist-get 'sprint    vis) (push sprint cols))
    (list item (apply #'vector (nreverse cols)))))

(defun gitchez-ui--apply-filters (items)
  "Return ITEMS filtered by `gitchez-ui--filters'."
  (let ((f-assignee  (plist-get gitchez-ui--filters :assignee))
        (f-milestone (plist-get gitchez-ui--filters :milestone))
        (f-label     (plist-get gitchez-ui--filters :label))
        (f-sprint    (plist-get gitchez-ui--filters :sprint)))
    (cl-remove-if-not
     (lambda (item)
       (and (or (null f-assignee)
                (cl-some (lambda (a)
                           (string= (alist-get 'login a) f-assignee))
                         (alist-get 'assignees item)))
            (or (null f-milestone)
                (string= (alist-get 'title (alist-get 'milestone item))
                         f-milestone))
            (or (null f-label)
                (cl-some (lambda (l)
                           (string= (alist-get 'name l) f-label))
                         (alist-get 'labels item)))
            (or (null f-sprint)
                (let* ((num (alist-get 'number item))
                       (sp  (when gitchez-ui--sprint-data
                              (gethash num gitchez-ui--sprint-data))))
                  (and sp (string= (alist-get 'title sp) f-sprint))))))
     items)))

(defun gitchez-ui--render-list (entries)
  "Store ENTRIES and redisplay with current column visibility and filters."
  (message "gitchez-ui: rendering %d entries" (length entries))
  (setq gitchez-ui--all-items entries)
  (gitchez-ui--rerender))

(defun gitchez-ui--render-commits ()
  "Render the session cherry-pick commit list in the current gitchez buffer. (11.1)"
  (setq tabulated-list-format
        (vector '("SHA" 10 t) '("Message" 60 t) '("Source PR" 10 t)))
  (tabulated-list-init-header)
  (setq tabulated-list-entries
        (mapcar (lambda (entry)
                  (let ((sha (car   entry))
                        (msg (cadr  entry))
                        (pr  (caddr entry)))
                    (list entry
                          (vector (substring sha 0 (min 8 (length sha)))
                                  (or msg "")
                                  (if pr (format "#%d" pr) "")))))
                gitchez--commit-list))
  (tabulated-list-print t)
  (force-mode-line-update)
  (when (null gitchez--commit-list)
    (let ((inhibit-read-only t))
      (goto-char (point-max))
      (insert "\n  No commits staged for cherry-pick.  Use 'a' on a PR to add commits.\n"))))

(defun gitchez-ui--rerender ()
  "Re-render the list from `gitchez-ui--all-items' with current visibility/filters."
  (if (equal gitchez-ui--resource "commits")
      (gitchez-ui--render-commits)
    (let* ((items (gitchez-ui--apply-filters (or gitchez-ui--all-items nil)))
           (fmt   (gitchez-ui--build-format)))
      (setq tabulated-list-format fmt)
      (tabulated-list-init-header)
      (setq tabulated-list-entries (mapcar #'gitchez-ui--entry-from-item items))
      (tabulated-list-print t)
      (when (null items)
        (let ((inhibit-read-only t))
          (goto-char (point-max))
          (insert (format "\n  No open %s for this repository%s.\n"
                          (if (equal gitchez-ui--resource "pulls")
                              "pull requests" "issues")
                          (if gitchez-ui--filters
                              " matching the current filters" ""))))))))

;;; Sync (5.5, 5.7)

(defun gitchez-ui--sync (&optional force)
  "Fetch the current resource for `gitchez-ui--repo'.
When FORCE is non-nil, discard the cached data before fetching.
When the current resource is \"commits\", simply re-renders the commit list."
  (if (equal gitchez-ui--resource "commits")
      (gitchez-ui--render-commits)
  (let ((repo     gitchez-ui--repo)
        (resource gitchez-ui--resource)
        (buf      (current-buffer)))
    (when force
      (gitchez-cache-clear repo))
    (setq gitchez-ui--sync-state 'checking)
    (force-mode-line-update)
    (message "gitchez-ui: syncing %s for %s%s" resource repo (if force " (forced)" ""))
    (funcall (if (equal resource "pulls")
                 #'gitchez-api-get-pulls
               #'gitchez-api-get-issues)
             repo
             (lambda (items)
               (message "gitchez-ui: callback received %d %s items for %s"
                        (length items) resource repo)
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (setq gitchez-ui--sync-state 'idle)
                   (if (equal resource "pulls")
                       (setq gitchez-ui--pr-count    (length items))
                     (setq gitchez-ui--issue-count (length items)))
                   (force-mode-line-update)
                   (gitchez-ui--render-list items))
               ;; Fetch sprint data from Projects v2; re-render when it arrives.
               ;; Failure is silent — the sprint column simply stays blank.
               (gitchez-api-get-sprint-data
                repo
                (lambda (sprint-ht)
                  (when (buffer-live-p buf)
                    (with-current-buffer buf
                      (setq gitchez-ui--sprint-data sprint-ht)
                      (gitchez-ui--rerender))))
                (lambda (_err) nil)))
             (lambda (_err)
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (setq gitchez-ui--sync-state 'error)
                   (force-mode-line-update)))))))))

;;; Interactive commands (5.5, 5.6, 5.7, 11.2–11.5)

(defun gitchez-ui-toggle-resource ()
  "Cycle between PRs, Issues, and Commits views. (11.1)"
  (interactive)
  (setq gitchez-ui--resource
        (pcase gitchez-ui--resource
          ("pulls"   "issues")
          ("issues"  "commits")
          ("commits" "pulls")
          (_         "pulls")))
  (gitchez-ui--sync))

(defun gitchez-ui-force-sync ()
  "Force-refresh the current resource, discarding the ETag cache."
  (interactive)
  (gitchez-ui--sync t))

(defun gitchez-ui-open-detail ()
  "Open the Detail View for the item at point."
  (interactive)
  (if (equal gitchez-ui--resource "commits")
      (message "gitchez: RET opens detail for PRs and Issues, not commits")
    (when-let ((item (tabulated-list-get-id)))
      (gitchez-ui-show-detail item gitchez-ui--repo gitchez-ui--resource))))

(defun gitchez-ui--mouse-open-detail (event)
  "Open the Detail View for the row clicked by mouse EVENT."
  (interactive "e")
  (let ((window (posn-window (event-end event)))
        (pos    (posn-point  (event-end event))))
    (when window
      (select-window window)
      (goto-char pos)
      (gitchez-ui-open-detail))))

;;; Cherry-picker commands (11.1–11.5)

(defun gitchez-ui-switch-to-commits ()
  "Switch directly to the Commits view. (11.1)"
  (interactive)
  (setq gitchez-ui--resource "commits")
  (gitchez-ui--sync))



(defun gitchez-ui-add-pr-commits ()
  "Fetch all commits for the PR at point and append them to the cherry-pick list.
Deduplicates by SHA; reports how many were added in the minibuffer. (11.2)"
  (interactive)
  (unless (equal gitchez-ui--resource "pulls")
    (user-error "gitchez: 'a' adds commits from a PR — switch to the PRs view first"))
  (when-let ((item (tabulated-list-get-id)))
    (let* ((number (alist-get 'number item))
           (repo   gitchez-ui--repo)
           (buf    (current-buffer)))
      (gitchez-api-get-pull-commits
       repo number
       (lambda (commits)
         (let ((added 0))
           (dolist (commit commits)
             (let* ((sha       (alist-get 'sha commit))
                    (full-msg  (alist-get 'message (alist-get 'commit commit)))
                    (short-msg (car (split-string (or full-msg "") "\n"))))
               (unless (cl-find sha gitchez--commit-list :key #'car :test #'string=)
                 (setq gitchez--commit-list
                       (append gitchez--commit-list
                               (list (list sha short-msg number))))
                 (cl-incf added))))
           (message "gitchez: added %d commit%s from PR #%d (%d total staged)"
                    added (if (= added 1) "" "s") number
                    (length gitchez--commit-list))
           (when (and (buffer-live-p buf)
                      (equal (buffer-local-value 'gitchez-ui--resource buf)
                             "commits"))
             (with-current-buffer buf
               (gitchez-ui--render-commits)))))))))

(defun gitchez-ui-commits-remove ()
  "Remove the commit at point from the cherry-pick list. (11.3)"
  (interactive)
  (unless (equal gitchez-ui--resource "commits")
    (user-error "gitchez: 'd' removes a commit — switch to the Commits view first"))
  (when-let ((entry (tabulated-list-get-id)))
    (setq gitchez--commit-list
          (cl-remove entry gitchez--commit-list :test #'equal))
    (message "gitchez: removed commit %s" (substring (car entry) 0 8))
    (gitchez-ui--render-commits)))

(defun gitchez-ui-commits-clear ()
  "Clear the entire cherry-pick commit list after confirmation. (11.4)"
  (interactive)
  (unless (equal gitchez-ui--resource "commits")
    (user-error "gitchez: 'D' clears the commit list — switch to the Commits view first"))
  (when (yes-or-no-p (format "Clear all %d staged commit%s? "
                             (length gitchez--commit-list)
                             (if (= (length gitchez--commit-list) 1) "" "s")))
    (setq gitchez--commit-list nil)
    (gitchez-ui--render-commits)
    (message "gitchez: commit list cleared")))

(defun gitchez-ui-cherry-pick ()
  "Run git cherry-pick on all staged commits in order (oldest-first). (11.5)
Output is shown in *gitchez-cherry-pick*.  Conflicts are left for the user to
resolve; the buffer shows the exit status and git output either way."
  (interactive)
  (unless (equal gitchez-ui--resource "commits")
    (user-error "gitchez: 'x' runs cherry-pick — switch to the Commits view first"))
  (when (null gitchez--commit-list)
    (user-error "gitchez: no commits staged — use 'a' on a PR to add commits"))
  (let* ((dir     gitchez-ui--local-dir)
         (shas    (mapcar #'car gitchez--commit-list))
         (out-buf (get-buffer-create "*gitchez-cherry-pick*")))
    (unless (and dir (file-directory-p dir))
      (user-error "gitchez: local repository directory not known; reopen with M-x gitchez"))
    (with-current-buffer out-buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "Running: git cherry-pick %s\n\n"
                        (mapconcat #'identity shas " ")))))
    (display-buffer out-buf)
    (let* ((default-directory dir)
           (proc (apply #'start-process "gitchez-cherry-pick" out-buf
                        "git" "cherry-pick" shas)))
      (set-process-sentinel
       proc
       (lambda (p _event)
         (when (memq (process-status p) '(exit signal))
           (let ((code (process-exit-status p)))
             (with-current-buffer out-buf
               (let ((inhibit-read-only t))
                 (goto-char (point-max))
                 (if (= code 0)
                     (insert "\nCherry-pick completed successfully.\n")
                   (insert (format "\nCherry-pick exited with status %d.\n"
                                   code)))))
             (if (= code 0)
                 (message "gitchez: cherry-pick completed successfully")
               (message
                "gitchez: cherry-pick failed (status %d) — see *gitchez-cherry-pick*"
                code)))))))))

;;; Public entry point

(defun gitchez-ui-open (repo &optional local-dir)
  "Display (or switch to) the gitchez list buffer for REPO and start an initial sync.
LOCAL-DIR, when non-nil, is stored for use by `gitchez-ui-cherry-pick'."
  (let* ((buf-name (format "*gitchez: %s*" repo))
         (buf      (get-buffer-create buf-name)))
    (with-current-buffer buf
      (unless (derived-mode-p 'gitchez-mode)
        (gitchez-mode))
      (setq gitchez-ui--repo      repo
            gitchez-ui--resource  "pulls"
            gitchez-ui--local-dir local-dir)
      (gitchez-ui--sync))
    (pop-to-buffer buf)))

;;; Detail view (6.1–6.6)

;;; Detail mode buffer-locals

(defvar-local gitchez-ui--detail-repo nil
  "The \"owner/repo\" string for the current detail buffer.")

(defvar-local gitchez-ui--detail-type nil
  "Either \"PR\" or \"Issue\" for the current detail buffer.")

(defvar-local gitchez-ui--detail-number nil
  "The issue/PR number for the current detail buffer.")

(defvar-local gitchez-ui--detail-url nil
  "The html_url of the current detail item, used by `gitchez-ui-detail-browse'.")

(defvar-local gitchez-ui--detail-list-buf nil
  "The list buffer to return to when quitting the detail view.")

;;; Detail mode definition (6.1)

(defvar gitchez-detail-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    map)
  "Keymap for `gitchez-detail-mode'.")

(keymap-set gitchez-detail-mode-map "q" #'gitchez-ui-detail-quit)   ; 6.5
(keymap-set gitchez-detail-mode-map "o" #'gitchez-ui-detail-browse) ; 6.6

(define-derived-mode gitchez-detail-mode special-mode "Gitchez-Detail"
  "Major mode for the gitchez Detail View.")

;;; Detail interactive commands (6.5, 6.6)

(defun gitchez-ui-detail-quit ()
  "Kill the detail buffer and switch back to the list view."
  (interactive)
  (let ((list-buf gitchez-ui--detail-list-buf))
    (kill-buffer (current-buffer))
    (when (and list-buf (buffer-live-p list-buf))
      (pop-to-buffer list-buf))))

(defun gitchez-ui-detail-browse ()
  "Open the current item in the browser."
  (interactive)
  (if gitchez-ui--detail-url
      (browse-url gitchez-ui--detail-url)
    (message "gitchez: no URL available for this item")))

;;; Markdown → plain-text conversion (6.3)

(defun gitchez-ui--md-to-text (str)
  "Convert simple GitHub-flavoured markdown STR to readable plain text."
  (with-temp-buffer
    (insert (or str ""))
    ;; ATX headings: strip leading #+ markers
    (goto-char (point-min))
    (while (re-search-forward "^#+[[:space:]]+" nil t)
      (replace-match ""))
    ;; Bold: **text** or __text__
    (goto-char (point-min))
    (while (re-search-forward "\\*\\*\\([^*\n]+\\)\\*\\*\\|__\\([^_\n]+\\)__" nil t)
      (replace-match (or (match-string 1) (match-string 2))))
    ;; Italic: *text* or _text_
    (goto-char (point-min))
    (while (re-search-forward "\\*\\([^*\n]+\\)\\*\\|_\\([^_\n]+\\)_" nil t)
      (replace-match (or (match-string 1) (match-string 2))))
    ;; Strikethrough: ~~text~~
    (goto-char (point-min))
    (while (re-search-forward "~~\\([^~\n]+\\)~~" nil t)
      (replace-match "\\1"))
    ;; Links: [text](url) -> text
    (goto-char (point-min))
    (while (re-search-forward "\\[\\([^]\n]+\\)\\](\\([^)\n]+\\))" nil t)
      (replace-match "\\1"))
    (buffer-string)))

;;; Detail rendering (6.3, 6.4)

(defun gitchez-ui--render-detail (item comments &optional sprint)
  "Render ITEM alist and COMMENTS list into the current detail buffer.
SPRINT, when non-nil, is a sprint alist with at least a `title' key."
  (let* ((inhibit-read-only t)
         (number    (alist-get 'number item))
         (title     (or (alist-get 'title item) ""))
         (body      (or (alist-get 'body  item) ""))
         (author    (or (alist-get 'login (alist-get 'user item)) ""))
         (labels    (mapcar (lambda (l) (alist-get 'name l))
                            (alist-get 'labels item)))
         (assignees (mapcar (lambda (a) (alist-get 'login a))
                            (alist-get 'assignees item)))
         (milestone (alist-get 'title (alist-get 'milestone item)))
         (created   (gitchez-ui--format-date (alist-get 'created_at item)))
         (updated   (gitchez-ui--format-date (alist-get 'updated_at item)))
         (url       (alist-get 'html_url item)))
    (setq gitchez-ui--detail-url url)
    (erase-buffer)
    ;; Header block
    (insert (format "#%s: %s\n" number title))
    (insert (make-string (+ 2 (length (number-to-string number))
                             1 (length title))
                         ?=) "\n\n")
    (insert (format "Author:    %s\n" author))
    (insert (format "Created:   %s    Updated: %s\n" created updated))
    (when labels
      (insert (format "Labels:    %s\n"
                      (mapconcat #'identity labels ", "))))
    (when assignees
      (insert (format "Assignees: %s\n"
                      (mapconcat #'identity assignees ", "))))
    (when milestone
      (insert (format "Milestone: %s\n" milestone)))
    (when sprint
      (insert (format "Sprint:    %s\n" (alist-get 'title sprint))))
    (insert (format "URL:       %s\n" (or url "")))
    (insert "\n")
    ;; Description
    (insert "── Description ──\n\n")
    (insert (gitchez-ui--md-to-text body))
    (unless (string-suffix-p "\n" (gitchez-ui--md-to-text body))
      (insert "\n"))
    (insert "\n")
    ;; Comments
    (if (null comments)
        (insert "── No comments ──\n")
      (insert (format "── %d Comment%s ──\n\n"
                      (length comments)
                      (if (= (length comments) 1) "" "s")))
      (dolist (comment comments)
        (let ((cauth (or (alist-get 'login (alist-get 'user comment)) ""))
              (cdate (gitchez-ui--format-date (alist-get 'created_at comment)))
              (cbody (or (alist-get 'body comment) "")))
          (insert (format "[%s — %s]\n" cauth cdate))
          (insert (gitchez-ui--md-to-text cbody))
          (unless (string-suffix-p "\n" (gitchez-ui--md-to-text cbody))
            (insert "\n"))
          (insert "\n"))))
    (goto-char (point-min))))

;;; Public entry point (6.1, 6.2)

(defun gitchez-ui-show-detail (item repo resource)
  "Open a Detail View buffer for ITEM from REPO; RESOURCE is \"pulls\" or \"issues\"."
  (let* ((number   (alist-get 'number item))
         (type     (if (equal resource "pulls") "PR" "Issue"))
         (buf-name (format "*gitchez: %s #%s*" type number))
         (buf      (get-buffer-create buf-name))
         (list-buf (current-buffer))
         (api-fn   (if (equal resource "pulls")
                       #'gitchez-api-get-pull
                     #'gitchez-api-get-issue))
         ;; Shared state between the two async callbacks
         (sprint   (when-let ((sd (buffer-local-value 'gitchez-ui--sprint-data
                                                       list-buf)))
                     (gethash number sd)))
         (state    (list :detail nil :comments nil
                         :detail-done nil :comments-done nil))
         (render   (lambda ()
                     (when (and (plist-get state :detail-done)
                                (plist-get state :comments-done))
                       (when (buffer-live-p buf)
                         (with-current-buffer buf
                           (gitchez-ui--render-detail
                            (plist-get state :detail)
                            (plist-get state :comments)
                            sprint)))))))
    (with-current-buffer buf
      (unless (derived-mode-p 'gitchez-detail-mode)
        (gitchez-detail-mode))
      (setq gitchez-ui--detail-repo     repo
            gitchez-ui--detail-type     type
            gitchez-ui--detail-number   number
            gitchez-ui--detail-list-buf list-buf))
    (pop-to-buffer buf)
    ;; Kick off both fetches in parallel; render when both complete (6.2)
    (funcall api-fn repo number
             (lambda (d)
               (plist-put state :detail d)
               (plist-put state :detail-done t)
               (funcall render)))
    (gitchez-api-get-comments repo number
                           (lambda (c)
                             (plist-put state :comments c)
                             (plist-put state :comments-done t)
                             (funcall render)))))

(provide 'gitchez-ui)
;;; gitchez-ui.el ends here
