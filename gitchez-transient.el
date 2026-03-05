;;; gitchez-transient.el --- Transient menu for gitchez views and filters  -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Provides a transient menu (bound to `v' in `gitchez-mode') for toggling
;; column visibility, setting active filters, and saving/loading named views.
;; Named views (column visibility + active filters) are persisted to disk and
;; can be switched between via `completing-read'.

;;; Code:

(require 'transient)
(require 'gitchez-ui)

;;; Named-view persistence (10.2)

(defcustom gitchez-views-file
  (expand-file-name "gitchez/views.el"
                    (or (getenv "XDG_CONFIG_HOME") "~/.config"))
  "File where named gitchez views (column visibility + filters) are persisted."
  :type 'file
  :group 'gitchez)

(defun gitchez-transient--load-views ()
  "Return the saved views alist from `gitchez-views-file', or nil."
  (when (file-readable-p gitchez-views-file)
    (with-temp-buffer
      (insert-file-contents gitchez-views-file)
      (ignore-errors (read (current-buffer))))))

(defun gitchez-transient--save-views (views)
  "Write VIEWS alist to `gitchez-views-file'."
  (make-directory (file-name-directory gitchez-views-file) t)
  (with-temp-file gitchez-views-file
    (prin1 views (current-buffer))
    (insert "\n")))

;;; Gitchez-buffer reference

;; Suffix descriptions run in the transient display buffer, not the gitchez
;; buffer, so buffer-local state is accessed via this global reference.
(defvar gitchez-transient--gitchez-buffer nil
  "The gitchez list buffer that invoked the current transient instance.")

;;; Column toggle helpers

(defun gitchez-transient--col-on-p (col)
  "Return non-nil when column COL is visible in the gitchez list buffer."
  (with-current-buffer (or gitchez-transient--gitchez-buffer (current-buffer))
    (alist-get col gitchez-ui--column-visibility)))

(defun gitchez-transient--col-indicator (col)
  "Return \"[x]\" or \"[ ]\" for column COL."
  (if (gitchez-transient--col-on-p col) "[x]" "[ ]"))

(defun gitchez-transient--toggle-col (col)
  "Toggle visibility of COL in the gitchez list buffer and re-render."
  (with-current-buffer (or gitchez-transient--gitchez-buffer (current-buffer))
    (let ((pair (assq col gitchez-ui--column-visibility)))
      (if pair
          (setcdr pair (not (cdr pair)))
        (push (cons col t) gitchez-ui--column-visibility)))
    (gitchez-ui--rerender)))

;;; Column toggle suffixes (10.1)

(transient-define-suffix gitchez-transient--toggle-number ()
  :description (lambda () (format "%s #" (gitchez-transient--col-indicator 'number)))
  :transient t
  (interactive)
  (gitchez-transient--toggle-col 'number))

(transient-define-suffix gitchez-transient--toggle-title ()
  :description (lambda () (format "%s Title" (gitchez-transient--col-indicator 'title)))
  :transient t
  (interactive)
  (gitchez-transient--toggle-col 'title))

(transient-define-suffix gitchez-transient--toggle-author ()
  :description (lambda () (format "%s Author" (gitchez-transient--col-indicator 'author)))
  :transient t
  (interactive)
  (gitchez-transient--toggle-col 'author))

(transient-define-suffix gitchez-transient--toggle-assignee ()
  :description (lambda () (format "%s Assignee" (gitchez-transient--col-indicator 'assignee)))
  :transient t
  (interactive)
  (gitchez-transient--toggle-col 'assignee))

(transient-define-suffix gitchez-transient--toggle-milestone ()
  :description (lambda () (format "%s Milestone" (gitchez-transient--col-indicator 'milestone)))
  :transient t
  (interactive)
  (gitchez-transient--toggle-col 'milestone))

(transient-define-suffix gitchez-transient--toggle-labels ()
  :description (lambda () (format "%s Labels" (gitchez-transient--col-indicator 'labels)))
  :transient t
  (interactive)
  (gitchez-transient--toggle-col 'labels))

(transient-define-suffix gitchez-transient--toggle-updated ()
  :description (lambda () (format "%s Updated" (gitchez-transient--col-indicator 'updated)))
  :transient t
  (interactive)
  (gitchez-transient--toggle-col 'updated))

(transient-define-suffix gitchez-transient--toggle-sprint ()
  :description (lambda () (format "%s Sprint" (gitchez-transient--col-indicator 'sprint)))
  :transient t
  (interactive)
  (gitchez-transient--toggle-col 'sprint))

;;; Filter suffixes (10.1)

(defun gitchez-transient--get-filter (key)
  "Return the active filter value for KEY from the gitchez list buffer."
  (with-current-buffer (or gitchez-transient--gitchez-buffer (current-buffer))
    (plist-get gitchez-ui--filters key)))

(defun gitchez-transient--set-filter (key value)
  "Set filter KEY to VALUE (nil to clear) in the gitchez list buffer."
  (with-current-buffer (or gitchez-transient--gitchez-buffer (current-buffer))
    (setq gitchez-ui--filters
          (plist-put gitchez-ui--filters key value))
    (gitchez-ui--rerender)))

(transient-define-suffix gitchez-transient--filter-assignee ()
  :description (lambda ()
    (let ((f (gitchez-transient--get-filter :assignee)))
      (if f (format "Assignee: %s" f) "Filter by assignee")))
  :transient t
  (interactive)
  (let* ((cur (gitchez-transient--get-filter :assignee))
         (val (read-string "Filter by assignee (empty to clear): " cur)))
    (gitchez-transient--set-filter :assignee (if (string-empty-p val) nil val))))

(transient-define-suffix gitchez-transient--filter-milestone ()
  :description (lambda ()
    (let ((f (gitchez-transient--get-filter :milestone)))
      (if f (format "Milestone: %s" f) "Filter by milestone")))
  :transient t
  (interactive)
  (let* ((cur (gitchez-transient--get-filter :milestone))
         (val (read-string "Filter by milestone (empty to clear): " cur)))
    (gitchez-transient--set-filter :milestone (if (string-empty-p val) nil val))))

(transient-define-suffix gitchez-transient--filter-label ()
  :description (lambda ()
    (let ((f (gitchez-transient--get-filter :label)))
      (if f (format "Label: %s" f) "Filter by label")))
  :transient t
  (interactive)
  (let* ((cur (gitchez-transient--get-filter :label))
         (val (read-string "Filter by label (empty to clear): " cur)))
    (gitchez-transient--set-filter :label (if (string-empty-p val) nil val))))

(transient-define-suffix gitchez-transient--filter-sprint ()
  :description (lambda ()
    (let ((f (gitchez-transient--get-filter :sprint)))
      (if f (format "Sprint: %s" f) "Filter by sprint")))
  :transient t
  (interactive)
  (let* ((cur (gitchez-transient--get-filter :sprint))
         (val (read-string "Filter by sprint (empty to clear): " cur)))
    (gitchez-transient--set-filter :sprint (if (string-empty-p val) nil val))))

(transient-define-suffix gitchez-transient--clear-filters ()
  :description "Clear all filters"
  :transient t
  (interactive)
  (with-current-buffer (or gitchez-transient--gitchez-buffer (current-buffer))
    (setq gitchez-ui--filters nil)
    (gitchez-ui--rerender)))

;;; View save/load suffixes (10.2)

(transient-define-suffix gitchez-transient--save-view ()
  :description "Save current view"
  (interactive)
  (let ((name (read-string "Save view as: ")))
    (when (string-empty-p name)
      (user-error "View name must not be empty"))
    (with-current-buffer (or gitchez-transient--gitchez-buffer (current-buffer))
      (let* ((entry   (cons name (list :columns gitchez-ui--column-visibility
                                       :filters gitchez-ui--filters)))
             (updated (cons entry
                            (cl-remove-if (lambda (v) (equal (car v) name))
                                          (gitchez-transient--load-views)))))
        (gitchez-transient--save-views updated)
        (message "gitchez: view %S saved" name)))))

(transient-define-suffix gitchez-transient--load-view ()
  :description "Load a saved view"
  (interactive)
  (let ((views (gitchez-transient--load-views)))
    (if (null views)
        (message "gitchez: no saved views")
      (let* ((name (completing-read "Load view: " (mapcar #'car views) nil t))
             (view (cdr (assoc name views))))
        (with-current-buffer (or gitchez-transient--gitchez-buffer (current-buffer))
          (setq gitchez-ui--column-visibility (plist-get view :columns))
          (setq gitchez-ui--filters           (plist-get view :filters))
          (gitchez-ui--rerender))
        (message "gitchez: loaded view %S" name)))))

;;; Transient prefix (10.1)

(transient-define-prefix gitchez-transient ()
  "Gitchez: toggle columns, set filters, and manage named views."
  ["Columns"
   ("cn" gitchez-transient--toggle-number)
   ("ct" gitchez-transient--toggle-title)
   ("ca" gitchez-transient--toggle-author)
   ("cs" gitchez-transient--toggle-assignee)
   ("cm" gitchez-transient--toggle-milestone)
   ("cl" gitchez-transient--toggle-labels)
   ("cu" gitchez-transient--toggle-updated)
   ("ci" gitchez-transient--toggle-sprint)]
  ["Filters"
   ("fa" gitchez-transient--filter-assignee)
   ("fm" gitchez-transient--filter-milestone)
   ("fl" gitchez-transient--filter-label)
   ("fs" gitchez-transient--filter-sprint)
   ("fx" gitchez-transient--clear-filters)]
  ["Views"
   ("vs" gitchez-transient--save-view)
   ("vl" gitchez-transient--load-view)])

;;;###autoload
(defun gitchez-view ()
  "Open the Gitchez column/filter/view transient menu."
  (interactive)
  (setq gitchez-transient--gitchez-buffer (current-buffer))
  (gitchez-transient))

(provide 'gitchez-transient)
;;; gitchez-transient.el ends here
