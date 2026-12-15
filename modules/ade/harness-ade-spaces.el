;;; harness-ade-spaces.el --- Named workspace views -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Keep sessions and delivery observers alive across view changes.
;; Membership is independent from broadcast recipients.
;;; Code:

(require 'harness-ade-tasks)
(declare-function harness-ade-restore-workspace "harness-ade" ())
(declare-function harness-ade-refresh "harness-ade" ())

(defvar harness-ade-spaces--owner nil "Persistent workspace table owner.")

(defun harness-ade-spaces--rows ()
  "Describe all saved workspaces."
  (cons (list :all (vector (if (harness-ade--field :space) "" "*") "All"
                           (number-to-string (length (harness-ade--field :chats)))
                           (number-to-string (length (harness-ade--field :tasks))) "All saved chats"))
        (cl-loop for (name . ids) in (harness-ade--field :spaces)
                 collect (list name (vector (if (equal name (harness-ade--field :space)) "*" "")
                                            name (number-to-string (length ids))
                                            (number-to-string
                                             (cl-count name (harness-ade--field :tasks) :test #'equal
                                                       :key (lambda (task) (plist-get task :space))))
                                            (mapconcat
                                             (lambda (id)
                                               (let ((entry (cdr (assoc id (harness-ade--field :chats)))))
                                                 (or (plist-get entry :alias)
                                                     (plist-get entry :name) "Missing")))
                                             ids ", "))))))

(defun harness-ade-spaces--name (name)
  "Check a new workspace NAME."
  (when (or (string-blank-p name) (string-match-p "[\n\r\t]" name)
            (equal name "All") (assoc name (harness-ade--field :spaces)))
    (user-error "Choose a unique workspace name")))

(defun harness-ade-spaces--entry (name)
  "Resolve an editable workspace NAME."
  (harness-ade--ready)
  (when harness-ade--restoring (user-error "Wait for restore to finish"))
  (or (assoc name (harness-ade--field :spaces)) (user-error "Select a named workspace")))

(defun harness-ade-spaces--changed ()
  "Refresh workspace views without starting agents."
  (when-let* ((side (get-buffer harness-ade--name)))
    (with-current-buffer side
      (setq harness-ade--marks nil harness-ade--group nil)
      (when (get-buffer-window side) (harness-ade-refresh))))
  (harness-ade-tasks--changed)
  (when (buffer-live-p harness-ade-spaces--owner)
    (with-current-buffer harness-ade-spaces--owner (harness-table-update "Workspaces"))))

(defun harness-ade-spaces-switch (name)
  "Select NAME or :all without opening or closing any process."
  (harness-ade--ready)
  (when harness-ade--restoring (user-error "Wait for restore to finish"))
  (unless (eq name :all) (harness-ade-spaces--entry name))
  (setf (harness-ade--field :space) (unless (eq name :all) name))
  (harness-ade-spaces--changed)
  (message "Workspace: %s" (or (harness-ade--field :space) "All")))

(defun harness-ade-spaces-create (name)
  "Create NAME from marked chats, or start empty."
  (interactive "sWorkspace: ")
  (harness-ade--ready)
  (when harness-ade--restoring (user-error "Wait for restore to finish"))
  (harness-ade-spaces--name name)
  (let* ((side (get-buffer harness-ade--name))
         (marks (and side (buffer-local-value 'harness-ade--marks side))))
    (unless (cl-every (lambda (buf)
                        (and (buffer-live-p buf) (buffer-local-value 'harness-ade--id buf)))
                      marks)
      (user-error "Mark only managed ADE chats"))
    (push (cons name (mapcar (lambda (buf) (buffer-local-value 'harness-ade--id buf)) marks))
          (harness-ade--field :spaces)))
  (harness-ade-spaces-switch name))

(defun harness-ade-spaces-member (name)
  "Toggle one saved chat in NAME."
  (let* ((entry (harness-ade-spaces--entry name))
         (id (harness-ade--pick-chat)))
    (if (member id (cdr entry))
        (setcdr entry (remove id (cdr entry)))
      (push id (cdr entry)))
    (harness-ade-spaces--changed)))

(defun harness-ade-spaces-rename (name)
  "Rename NAME and retain its tasks."
  (let ((entry (harness-ade-spaces--entry name)) (new (read-string "Rename to: " name)))
    (harness-ade-spaces--name new)
    (when-let* ((layout (assoc name (harness-ade--field :layouts))))
      (setcar layout new)
      (setcdr layout (plist-put (cdr layout) :space new)))
    (setcar entry new)
    (when (equal name (harness-ade--field :space)) (setf (harness-ade--field :space) new))
    (dolist (task (harness-ade--field :tasks))
      (when (equal name (plist-get task :space)) (plist-put task :space new)))
    (harness-ade-spaces--changed)))

(defun harness-ade-spaces-delete (name)
  "Remove NAME while retaining all tasks and conversations."
  (let ((entry (harness-ade-spaces--entry name)))
    (when (yes-or-no-p (format "Remove workspace %s and keep its chats and tasks in All? " name))
      (setf (harness-ade--field :layouts) (assoc-delete-all name (harness-ade--field :layouts))
            (harness-ade--field :spaces) (delq entry (harness-ade--field :spaces)))
      (when (equal name (harness-ade--field :space)) (setf (harness-ade--field :space) nil))
      (dolist (task (harness-ade--field :tasks))
        (when (equal name (plist-get task :space)) (plist-put task :space nil)))
      (harness-ade-spaces--changed))))

(defun harness-ade-spaces ()
  "Manage local workspaces and chat membership."
  (interactive)
  (harness-ade--load)
  (unless (buffer-live-p harness-ade-spaces--owner)
    (setq harness-ade-spaces--owner (generate-new-buffer " *ADE spaces*")))
  (when (consp harness-ade--loaded)
    (push (lambda ()
            (when (buffer-live-p harness-ade-spaces--owner)
              (with-current-buffer harness-ade-spaces--owner
                (harness-table-update "Workspaces"))))
          harness-ade--after-load))
  (select-window (harness-ui-main-window))
  (with-current-buffer harness-ade-spaces--owner
    (harness-table-open
     "Workspaces" [("" 2 nil) ("Workspace" 20 t) ("Chats" 6 nil) ("Tasks" 6 nil) ("Members" 0 nil)]
     #'harness-ade-spaces--rows
     (list '("RET" "Switch" harness-ade-spaces-switch)
           (list "N" "New from marks" (lambda (_) (call-interactively #'harness-ade-spaces-create)) t)
           (list "r" "Switch and restore"
                 (lambda (name) (harness-ade-spaces-switch name) (harness-ade-restore-workspace)))
           '("m" "Toggle chat" harness-ade-spaces-member)
           '("R" "Rename" harness-ade-spaces-rename)
           '("D" "Delete" harness-ade-spaces-delete))
     t))
  (set-buffer (window-buffer)))

(provide 'harness-ade-spaces)
;;; harness-ade-spaces.el ends here
