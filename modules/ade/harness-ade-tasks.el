;;; harness-ade-tasks.el --- Explicit agent task board -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Assignment is local.  A separate confirmation sends the task title
;; to one idle chat.  The human decides whether a reply completes the work.
;;; Code:

(require 'harness-ade-state)
(require 'harness-task)
(require 'harness-review)
(require 'harness-graph)

(declare-function harness-ade-spaces-switch "harness-ade-spaces" (name))

(defvar harness-ade-tasks--owner nil "Owner of task rows and review entries.")
(defvar harness-ade-tasks--view nil "Visible task table.")

(defun harness-ade-tasks--item (id)
  "Resolve ID in the current workspace."
  (or (harness-task-find (harness-ade--field :tasks) id) (user-error "Task no longer available")))

(defun harness-ade-tasks--label (task &optional index)
  "Return a human-readable state for TASK using optional INDEX."
  (if (and (eq 'open (plist-get task :state))
           (harness-task-blocked-p (harness-ade--field :tasks) task index))
      "Blocked"
    (capitalize (symbol-name (plist-get task :state)))))

(defun harness-ade-tasks--plan (task)
  "Return progress only for the assigned live turn of TASK."
  (when-let* (((eq (plist-get task :state) 'running))
              (buf (harness-ade--live (plist-get task :owner)))
              ((equal (harness-chat-id buf) (plist-get task :session))))
    (harness-chat-plan buf)))

(defun harness-ade-tasks--plan-update ()
  "Coalesce progress events without saving private agent plans."
  (harness-ui-refresh-view harness-ade-tasks--view #'harness-table-refresh 'harness-table-mode))

(defun harness-ade-tasks-preview (id)
  "Show prerequisites and the current agent plan of ID."
  (let* ((task (harness-ade-tasks--item id)) (plan (harness-ade-tasks--plan task)))
    (harness-ui-preview
     "Task progress"
     (concat (harness-ade-tasks--label task) " · " (plist-get task :title) "\n"
             (mapconcat (lambda (key)
                          (let ((item (harness-ade-tasks--item key)))
                            (format "\n[%s] %s" (harness-ade-tasks--label item) (plist-get item :title))))
                        (plist-get task :needs) "")
             (when plan
               (concat "\n\nAgent plan\n"
                       (mapconcat (lambda (step)
                                    (format "[%s] %s" (plist-get step :status) (plist-get step :content)))
                                  plan "\n")))))))

(defun harness-ade-tasks--rows ()
  "Describe current tasks without opening their sources."
  (cl-loop with index = (harness-task-index (harness-ade--field :tasks))
           with owners = (let ((table (make-hash-table :test #'equal)))
                           (dolist (entry (harness-ade--field :chats) table)
                             (puthash (car entry) (cdr entry) table)))
           for task in (harness-ade--field :tasks)
           for owner = (gethash (plist-get task :owner) owners)
           when (or (null (harness-ade--field :space)) (equal (plist-get task :space) (harness-ade--field :space)))
           collect (list (plist-get task :id)
                         (vector (if-let* ((plan (harness-ade-tasks--plan task)))
                                     (format "▶ %d/%d"
                                             (cl-count "completed" plan :test #'equal
                                                       :key (lambda (step) (plist-get step :status)))
                                             (length plan))
                                   (harness-ade-tasks--label task index))
                                 (or (plist-get owner :alias) (plist-get owner :name) "—")
                                 (let ((needs (plist-get task :needs)))
                                   (if needs
                                       (format "%d/%d"
                                               (cl-count-if
                                                (lambda (id) (eq (plist-get (gethash id index) :state) 'done))
                                                needs)
                                               (length needs))
                                     "—"))
                                 (replace-regexp-in-string "[\n\r\t]+" " " (plist-get task :title))))))

(defun harness-ade-tasks--locate (id)
  "Select ID on its board, including when visited from global review."
  (let ((space (plist-get (harness-ade-tasks--item id) :space)))
    (when (and (harness-ade--field :space) (not (equal space (harness-ade--field :space))))
      (harness-ade-spaces-switch (or space :all))))
  (harness-ade-tasks)
  (harness-table-locate id))

(defun harness-ade-tasks-graph (id)
  "Explore prerequisites and dependents starting at ID."
  (harness-graph-open
   "Dependencies" id
   (lambda (key)
     (let ((task (harness-task-find (harness-ade--field :tasks) key)))
       (if task (format "[%s] %s" (harness-ade-tasks--label task) (plist-get task :title))
         "[Removed]")))
   (lambda (key reverse)
     (if reverse
         (cl-loop for task in (harness-ade--field :tasks)
                  when (member key (plist-get task :needs)) collect (plist-get task :id))
       (plist-get (harness-task-find (harness-ade--field :tasks) key) :needs)))
   '("Needs" "Needed by")
   #'harness-ade-tasks--locate
   (lambda ()
     (cl-loop for task in (harness-ade--field :tasks) for key = (plist-get task :id)
              when (or (null (harness-ade--field :space)) (equal (plist-get task :space) (harness-ade--field :space)))
              collect (cons (format "%s [%s]" (plist-get task :title) (substring key 0 8)) key)))))

(defun harness-ade-tasks--changed ()
  "Persist the board and notify visible consumers."
  (harness-ade--save)
  (when (buffer-live-p harness-ade-tasks--owner)
    (with-current-buffer harness-ade-tasks--owner
      (harness-table-update "Tasks")
      (when (harness-table-visible-p "Dependencies")
        (harness-table-update "Dependencies"))))
  (harness-review-changed))

(defun harness-ade-tasks-create (title &optional source)
  "Create a local task with TITLE and optional SOURCE."
  (interactive "sTask: ")
  (harness-ade--load)
  (if (consp harness-ade--loaded)
      (push (lambda () (harness-ade-tasks-create title source)) harness-ade--after-load)
    (harness-ade--ready)
    (let ((task (harness-task title source)))
      (setq task (plist-put task :space (harness-ade--field :space)))
      (push task (harness-ade--field :tasks))
      (harness-ade-tasks--changed)
      (message "Task added locally")
      task)))

(defun harness-ade-tasks-new (_)
  "Prompt for a new task."
  (call-interactively #'harness-ade-tasks-create))

(defun harness-ade-tasks-assign (id)
  "Assign ID to an existing managed chat."
  (let* ((task (harness-ade-tasks--item id))
         (owner (harness-ade--pick-chat)))
    (when (and (harness-ade--field :space) (not (member owner (harness-ade--members))))
      (user-error "Add this chat to the workspace first"))
    (unless (eq (plist-get task :state) 'open) (user-error "Reopen before assigning"))
    (plist-put task :owner owner)
    (plist-put task :session (plist-get (cdr (assoc owner (harness-ade--field :chats))) :session))
    (harness-ade-tasks--changed)))

(defun harness-ade-tasks-dependency (id)
  "Add or remove a prerequisite of ID."
  (let* ((task (harness-ade-tasks--item id))
         (items (cl-loop for entry in (harness-ade--field :tasks)
                         when (and (not (eq task entry))
                                   (equal (plist-get task :space) (plist-get entry :space)))
                         collect (cons (format "%s %s [%s]"
                                               (if (member (plist-get entry :id) (plist-get task :needs))
                                                   "Remove" "Add")
                                               (plist-get entry :title)
                                               (substring (plist-get entry :id) 0 7))
                                       entry))))
    (unless items (user-error "Create another task first"))
    (harness-task-depends
     (harness-ade--field :tasks) task (cdr (assoc (completing-read "Prerequisite: " items nil t) items)))
    (harness-ade-tasks--changed)))

(defun harness-ade-tasks-transition (id state)
  "Move ID to STATE and save."
  (harness-task-transition (harness-ade--field :tasks) (harness-ade-tasks--item id) state)
  (harness-ade-tasks--changed))

(defun harness-ade-tasks-send (id)
  "Send ID once after checking prerequisites, destination and confirmation."
  (let* ((task (harness-ade-tasks--item id))
         (title (plist-get task :title))
         (chat (harness-ade--live (plist-get task :owner)))
         (file harness-ade-state-file))
    (unless (eq (plist-get task :state) 'open) (user-error "Only open tasks can be sent"))
    (when (harness-task-blocked-p (harness-ade--field :tasks) task) (user-error "Task is blocked"))
    (unless (memq chat (harness-ade--visible))
      (user-error "Assign an open managed chat in this workspace first"))
    (let ((target (harness-ade--recipient chat)))
      (unless (and (cadr target) (equal (cadr target) (plist-get task :session)))
        (user-error "Session changed.  Assign the task again"))
      (when (yes-or-no-p (format "Send only “%s” to %s? " title (harness-ade-display-name chat)))
        (unless (and (eq chat (harness-ade--live (plist-get task :owner)))
                     (equal target (harness-ade--recipient chat))
                     (eq task (harness-ade-tasks--item id)))
          (user-error "Task or destination changed"))
        (harness-ade-tasks-transition id 'running)
        (let ((receipt (condition-case err
                           (harness-chat-submit-isolated chat title title)
                         (error (harness-delivery-finish
                                 (harness-delivery-create) 'failed (error-message-string err))))))
          (with-current-buffer chat
            (add-hook 'harness-chat-plan-hook #'harness-ade-tasks--plan-update nil t))
          (harness-delivery-watch
           receipt
           (lambda (result)
             (when (buffer-live-p chat)
               (with-current-buffer chat
                 (remove-hook 'harness-chat-plan-hook #'harness-ade-tasks--plan-update t)))
             (when (and (equal file harness-ade-state-file)
                        (eq task (harness-task-find (harness-ade--field :tasks) id))
                        (eq (plist-get task :state) 'running))
               (let ((outcome (harness-delivery-state result)))
                 (harness-ade-tasks-transition id (if (eq outcome 'done) 'review outcome)))))))))))

(defun harness-ade-tasks-visit (id)
  "Visit the chat attached to ID, or its source when unassigned."
  (let* ((task (harness-ade-tasks--item id))
         (owner (plist-get task :owner)) (buf (harness-ade--live owner)))
    (cond ((not owner) (harness-task-visit task))
          ((not buf) (user-error "Reopen the assigned chat with R in the sidebar"))
          ((not (equal (plist-get task :session) (harness-chat-id buf)))
           (user-error "The assigned conversation changed"))
          (t (pop-to-buffer-same-window buf)))))

(defun harness-ade-tasks-remove (id)
  "Delete ID only if no task still references it."
  (let ((task (harness-ade-tasks--item id)))
    (when (eq 'running (plist-get task :state)) (user-error "Task is running"))
    (when (cl-some (lambda (other) (member id (plist-get other :needs))) (harness-ade--field :tasks))
      (user-error "Remove dependent links first"))
    (when (yes-or-no-p (format "Delete local task “%s”? " (plist-get task :title)))
      (setf (harness-ade--field :tasks) (delq task (harness-ade--field :tasks)))
      (harness-ade-tasks--changed))))

(defun harness-ade-tasks--reviews ()
  "List tasks needing human verification."
  (cl-loop for task in (harness-ade--field :tasks)
           when (memq (plist-get task :state) '(review failed cancelled unknown))
           collect (let ((id (plist-get task :id)))
                     (harness-review-item
                      :id (list id (plist-get task :state)) :kind 'task
                      :title (plist-get task :title) :detail (harness-ade-tasks--label task)
                      :visit (lambda () (harness-ade-tasks--locate id))))))

(defun harness-ade-tasks-register ()
  "Connect a local task source without opening an agent."
  (unless (buffer-live-p harness-ade-tasks--owner)
    (setq harness-ade-tasks--owner (generate-new-buffer " *ADE task owner*"))
    (with-current-buffer harness-ade-tasks--owner
      (harness-review-register #'harness-ade-tasks--reviews))))

(defun harness-ade-tasks ()
  "Open the workspace task board."
  (interactive)
  (harness-ade--load)
  (if (consp harness-ade--loaded)
      (let ((window (selected-window)) (origin (window-buffer)))
        (push (lambda ()
                (when (and (eq window (selected-window)) (eq origin (window-buffer))
                           (not (active-minibuffer-window)))
                  (harness-ade-tasks)))
              harness-ade--after-load))
    (harness-ade--ready)
    (harness-ade-tasks-register)
    (select-window (harness-ui-main-window))
    (with-current-buffer harness-ade-tasks--owner
      (setq harness-ade-tasks--view
            (harness-table-open
             "Tasks" [("State" 10 t) ("Owner" 18 t) ("Ready" 7 t) ("Task" 0 t)]
             #'harness-ade-tasks--rows
             (list '("N" "New" harness-ade-tasks-new always)
                   '("RET" "Visit" harness-ade-tasks-visit)
                   '("SPC" "Progress" harness-ade-tasks-preview)
                   '("a" "Assign" harness-ade-tasks-assign)
                   '("G" "Dependencies" harness-ade-tasks-graph)
                   '("b" "Prerequisite" harness-ade-tasks-dependency)
                   '("s" "Send" harness-ade-tasks-send)
                   '("D" "Delete" harness-ade-tasks-remove)
                   (list "o" "Source" (lambda (id) (harness-task-visit (harness-ade-tasks--item id))))
                   (list "d" "Done" (lambda (id) (harness-ade-tasks-transition id 'done)))
                   (list "u" "Reopen" (lambda (id) (harness-ade-tasks-transition id 'open))))
             t)))
    (set-buffer (window-buffer))))

(provide 'harness-ade-tasks)
;;; harness-ade-tasks.el ends here
