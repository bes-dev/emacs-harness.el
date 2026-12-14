;;; emacs-ade-spaces.el --- Named workspace views -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Keep sessions and delivery observers alive across view changes.
;; Membership is independent from broadcast recipients.
;;; Code:

(require 'emacs-ade-tasks)
(declare-function emacs-ade-restore-workspace "emacs-ade" ())
(declare-function emacs-ade-refresh "emacs-ade" ())

(defvar emacs-ade-spaces--owner nil "Persistent workspace table owner.")

(defun emacs-ade-spaces--rows ()
  "Describe all saved workspaces."
  (cons (list :all (vector (if (emacs-ade--field :space) "" "*") "All"
                           (number-to-string (length (emacs-ade--field :chats)))
                           (number-to-string (length (emacs-ade--field :tasks))) "All saved chats"))
        (cl-loop for (name . ids) in (emacs-ade--field :spaces)
                 collect (list name (vector (if (equal name (emacs-ade--field :space)) "*" "")
                                            name (number-to-string (length ids))
                                            (number-to-string
                                             (cl-count name (emacs-ade--field :tasks) :test #'equal
                                                       :key (lambda (task) (plist-get task :space))))
                                            (mapconcat
                                             (lambda (id)
                                               (let ((entry (cdr (assoc id (emacs-ade--field :chats)))))
                                                 (or (plist-get entry :alias)
                                                     (plist-get entry :name) "Missing")))
                                             ids ", "))))))

(defun emacs-ade-spaces--name (name)
  "Check a new workspace NAME."
  (when (or (string-blank-p name) (string-match-p "[\n\r\t]" name)
            (equal name "All") (assoc name (emacs-ade--field :spaces)))
    (user-error "Choose a unique workspace name")))

(defun emacs-ade-spaces--entry (name)
  "Resolve an editable workspace NAME."
  (emacs-ade--ready)
  (when emacs-ade--restoring (user-error "Wait for restore to finish"))
  (or (assoc name (emacs-ade--field :spaces)) (user-error "Select a named workspace")))

(defun emacs-ade-spaces--changed ()
  "Refresh workspace views without starting agents."
  (when-let* ((side (get-buffer emacs-ade--name)))
    (with-current-buffer side
      (setq emacs-ade--marks nil emacs-ade--group nil)
      (when (get-buffer-window side) (emacs-ade-refresh))))
  (emacs-ade-tasks--changed)
  (when (buffer-live-p emacs-ade-spaces--owner)
    (with-current-buffer emacs-ade-spaces--owner (emacs-harness-table-update "Workspaces"))))

(defun emacs-ade-spaces-switch (name)
  "Select NAME or :all without opening or closing any process."
  (emacs-ade--ready)
  (when emacs-ade--restoring (user-error "Wait for restore to finish"))
  (unless (eq name :all) (emacs-ade-spaces--entry name))
  (setf (emacs-ade--field :space) (unless (eq name :all) name))
  (emacs-ade-spaces--changed)
  (message "Workspace: %s" (or (emacs-ade--field :space) "All")))

(defun emacs-ade-spaces-create (name)
  "Create NAME from marked chats, or start empty."
  (interactive "sWorkspace: ")
  (emacs-ade--ready)
  (when emacs-ade--restoring (user-error "Wait for restore to finish"))
  (emacs-ade-spaces--name name)
  (let* ((side (get-buffer emacs-ade--name))
         (marks (and side (buffer-local-value 'emacs-ade--marks side))))
    (unless (cl-every (lambda (buf)
                        (and (buffer-live-p buf) (buffer-local-value 'emacs-ade--id buf)))
                      marks)
      (user-error "Mark only managed ADE chats"))
    (push (cons name (mapcar (lambda (buf) (buffer-local-value 'emacs-ade--id buf)) marks))
          (emacs-ade--field :spaces)))
  (emacs-ade-spaces-switch name))

(defun emacs-ade-spaces-member (name)
  "Toggle one saved chat in NAME."
  (let* ((entry (emacs-ade-spaces--entry name))
         (id (emacs-ade--pick-chat)))
    (if (member id (cdr entry))
        (setcdr entry (remove id (cdr entry)))
      (push id (cdr entry)))
    (emacs-ade-spaces--changed)))

(defun emacs-ade-spaces-rename (name)
  "Rename NAME and retain its tasks."
  (let ((entry (emacs-ade-spaces--entry name)) (new (read-string "Rename to: " name)))
    (emacs-ade-spaces--name new)
    (when-let* ((layout (assoc name (emacs-ade--field :layouts))))
      (setcar layout new)
      (setcdr layout (plist-put (cdr layout) :space new)))
    (setcar entry new)
    (when (equal name (emacs-ade--field :space)) (setf (emacs-ade--field :space) new))
    (dolist (task (emacs-ade--field :tasks))
      (when (equal name (plist-get task :space)) (plist-put task :space new)))
    (emacs-ade-spaces--changed)))

(defun emacs-ade-spaces-delete (name)
  "Remove NAME while retaining all tasks and conversations."
  (let ((entry (emacs-ade-spaces--entry name)))
    (when (yes-or-no-p (format "Remove workspace %s and keep its chats and tasks in All? " name))
      (setf (emacs-ade--field :layouts) (assoc-delete-all name (emacs-ade--field :layouts))
            (emacs-ade--field :spaces) (delq entry (emacs-ade--field :spaces)))
      (when (equal name (emacs-ade--field :space)) (setf (emacs-ade--field :space) nil))
      (dolist (task (emacs-ade--field :tasks))
        (when (equal name (plist-get task :space)) (plist-put task :space nil)))
      (emacs-ade-spaces--changed))))

(defun emacs-ade-spaces ()
  "Manage local workspaces and chat membership."
  (interactive)
  (emacs-ade--load)
  (unless (buffer-live-p emacs-ade-spaces--owner)
    (setq emacs-ade-spaces--owner (generate-new-buffer " *ADE spaces*")))
  (when (consp emacs-ade--loaded)
    (push (lambda ()
            (when (buffer-live-p emacs-ade-spaces--owner)
              (with-current-buffer emacs-ade-spaces--owner
                (emacs-harness-table-update "Workspaces"))))
          emacs-ade--after-load))
  (select-window (emacs-harness-ui-main-window))
  (with-current-buffer emacs-ade-spaces--owner
    (emacs-harness-table-open
     "Workspaces" [("" 2 nil) ("Workspace" 20 t) ("Chats" 6 nil) ("Tasks" 6 nil) ("Members" 0 nil)]
     #'emacs-ade-spaces--rows
     (list '("RET" "Switch" emacs-ade-spaces-switch)
           (list "N" "New from marks" (lambda (_) (call-interactively #'emacs-ade-spaces-create)) t)
           (list "r" "Switch and restore"
                 (lambda (name) (emacs-ade-spaces-switch name) (emacs-ade-restore-workspace)))
           '("m" "Toggle chat" emacs-ade-spaces-member)
           '("R" "Rename" emacs-ade-spaces-rename)
           '("D" "Delete" emacs-ade-spaces-delete))
     t))
  (set-buffer (window-buffer)))

(provide 'emacs-ade-spaces)
;;; emacs-ade-spaces.el ends here
