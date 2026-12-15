;;; harness-task.el --- Local task dependencies and source links -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Keep the dependency graph plain and serializable.  Opening a source
;; uses a locally registered handler, never code from a saved task.
;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defvar harness-task-create-function nil
  "Optional function accepting a title and plain source descriptor.")
(defvar harness-task-sources nil
  "Alist mapping a source kind to its local navigation function.")

(defun harness-task (title &optional source)
  "Make an unassigned task with TITLE and optional SOURCE."
  (when (string-blank-p title) (user-error "Enter a task"))
  (list :id (secure-hash 'sha256 (format "%s/%s" (current-time) (random)))
        :title (substring-no-properties title) :source source
        :state 'open :needs nil :owner nil :session nil))

(defun harness-task-find (tasks id)
  "Find a task in TASKS by ID."
  (cl-find id tasks :key (lambda (item) (plist-get item :id)) :test #'equal))

(defun harness-task-depends (tasks task prerequisite)
  "Toggle PREREQUISITE for TASK in TASKS, rejecting cycles."
  (unless (eq (plist-get task :state) 'open) (user-error "Reopen the task before editing dependencies"))
  (let ((id (plist-get prerequisite :id)) (needs (plist-get task :needs)))
    (unless (and (memq task tasks) (memq prerequisite tasks)) (user-error "Unknown task"))
    (if (member id needs)
        (plist-put task :needs (remove id needs))
      (let ((todo (list id)) seen)
        (while todo
          (let ((next (pop todo)))
            (when (equal next (plist-get task :id)) (user-error "Dependency cycle"))
            (unless (member next seen)
              (push next seen)
              (setq todo (append (plist-get (harness-task-find tasks next) :needs) todo))))))
      (plist-put task :needs (cons id needs)))))

(defun harness-task-index (tasks)
  "Index TASKS by ID for a single rendering pass."
  (let ((index (make-hash-table :test #'equal)))
    (dolist (task tasks index)
      (puthash (plist-get task :id) task index))))

(defun harness-task-blocked-p (tasks task &optional index)
  "Return non-nil if any prerequisite of TASK in TASKS is unfinished or missing.
Use optional INDEX for repeated checks against the same snapshot."
  (cl-some (lambda (id)
             (let ((item (if index (gethash id index) (harness-task-find tasks id))))
               (not (eq (plist-get item :state) 'done))))
           (plist-get task :needs)))

(defun harness-task-transition (tasks task state)
  "Check the transition of TASK in TASKS to STATE."
  (unless (memq task tasks) (user-error "Task no longer available"))
  (let ((old (plist-get task :state)))
    (unless (memq state (pcase old
                          ('open '(running done))
                          ('running '(review failed unknown cancelled))
                          ('done '(open))
                          ((or 'review 'failed 'unknown 'cancelled) '(open done))))
      (user-error "Cannot move from %s to %s" old state))
    (when (and (memq state '(done running)) (harness-task-blocked-p tasks task))
      (user-error "Complete prerequisites first"))
    (when (and (eq old 'done)
               (cl-some (lambda (other)
                          (and (memq (plist-get other :state) '(done running review))
                               (member (plist-get task :id) (plist-get other :needs))))
                        tasks))
      (user-error "A running or completed task still depends on this one"))
    (plist-put task :state state)))

(defun harness-task-visit (task)
  "Visit the registered source of TASK."
  (let* ((source (plist-get task :source))
         (fn (cdr (assq (car source) harness-task-sources))))
    (unless fn (user-error "No source provider available"))
    (funcall fn (cdr source))))

(provide 'harness-task)
;;; harness-task.el ends here
