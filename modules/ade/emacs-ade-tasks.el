;;; emacs-ade-tasks.el --- Explicit agent task board -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Assignment is local.  A separate confirmation sends the task title
;; to one idle chat.  The human decides whether a reply completes the work.
;;; Code:

(require 'emacs-ade-state)
(require 'emacs-harness-task)
(require 'emacs-harness-review)
(require 'emacs-harness-graph)

(declare-function emacs-ade-spaces-switch "emacs-ade-spaces" (name))

(defvar emacs-ade-tasks--owner nil "Owner of task rows and review entries.")
(defvar emacs-ade-tasks--view nil "Visible task table.")

(defun emacs-ade-tasks--item (id)
  "Resolve ID in the current workspace."
  (or (emacs-harness-task-find (emacs-ade--field :tasks) id) (user-error "Task no longer available")))

(defun emacs-ade-tasks--label (task &optional index)
  "Return a human-readable state for TASK using optional INDEX."
  (if (and (eq 'open (plist-get task :state))
           (emacs-harness-task-blocked-p (emacs-ade--field :tasks) task index))
      "Blocked"
    (capitalize (symbol-name (plist-get task :state)))))

(defun emacs-ade-tasks--plan (task)
  "Return progress only for the assigned live turn of TASK."
  (when-let* (((eq (plist-get task :state) 'running))
              (buf (emacs-ade--live (plist-get task :owner)))
              ((equal (emacs-harness-chat-id buf) (plist-get task :session))))
    (emacs-harness-chat-plan buf)))

(defun emacs-ade-tasks--plan-update ()
  "Coalesce progress events without saving private agent plans."
  (emacs-harness-ui-refresh-view emacs-ade-tasks--view #'emacs-harness-table-refresh 'emacs-harness-table-mode))

(defun emacs-ade-tasks-preview (id)
  "Show prerequisites and the current agent plan of ID."
  (let* ((task (emacs-ade-tasks--item id)) (plan (emacs-ade-tasks--plan task)))
    (emacs-harness-ui-preview
     "Task progress"
     (concat (emacs-ade-tasks--label task) " · " (plist-get task :title) "\n"
             (mapconcat (lambda (key)
                          (let ((item (emacs-ade-tasks--item key)))
                            (format "\n[%s] %s" (emacs-ade-tasks--label item) (plist-get item :title))))
                        (plist-get task :needs) "")
             (when plan
               (concat "\n\nAgent plan\n"
                       (mapconcat (lambda (step)
                                    (format "[%s] %s" (plist-get step :status) (plist-get step :content)))
                                  plan "\n")))))))

(defun emacs-ade-tasks--rows ()
  "Describe current tasks without opening their sources."
  (cl-loop with index = (emacs-harness-task-index (emacs-ade--field :tasks))
           with owners = (let ((table (make-hash-table :test #'equal)))
                           (dolist (entry (emacs-ade--field :chats) table)
                             (puthash (car entry) (cdr entry) table)))
           for task in (emacs-ade--field :tasks)
           for owner = (gethash (plist-get task :owner) owners)
           when (or (null (emacs-ade--field :space)) (equal (plist-get task :space) (emacs-ade--field :space)))
           collect (list (plist-get task :id)
                         (vector (if-let* ((plan (emacs-ade-tasks--plan task)))
                                     (format "▶ %d/%d"
                                             (cl-count "completed" plan :test #'equal
                                                       :key (lambda (step) (plist-get step :status)))
                                             (length plan))
                                   (emacs-ade-tasks--label task index))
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

(defun emacs-ade-tasks--locate (id)
  "Select ID on its board, including when visited from global review."
  (let ((space (plist-get (emacs-ade-tasks--item id) :space)))
    (when (and (emacs-ade--field :space) (not (equal space (emacs-ade--field :space))))
      (emacs-ade-spaces-switch (or space :all))))
  (emacs-ade-tasks)
  (emacs-harness-table-locate id))

(defun emacs-ade-tasks-graph (id)
  "Explore prerequisites and dependents starting at ID."
  (emacs-harness-graph-open
   "Dependencies" id
   (lambda (key)
     (let ((task (emacs-harness-task-find (emacs-ade--field :tasks) key)))
       (if task (format "[%s] %s" (emacs-ade-tasks--label task) (plist-get task :title))
         "[Removed]")))
   (lambda (key reverse)
     (if reverse
         (cl-loop for task in (emacs-ade--field :tasks)
                  when (member key (plist-get task :needs)) collect (plist-get task :id))
       (plist-get (emacs-harness-task-find (emacs-ade--field :tasks) key) :needs)))
   '("Needs" "Needed by")
   #'emacs-ade-tasks--locate
   (lambda ()
     (cl-loop for task in (emacs-ade--field :tasks) for key = (plist-get task :id)
              when (or (null (emacs-ade--field :space)) (equal (plist-get task :space) (emacs-ade--field :space)))
              collect (cons (format "%s [%s]" (plist-get task :title) (substring key 0 8)) key)))))

(defun emacs-ade-tasks--changed ()
  "Persist the board and notify visible consumers."
  (emacs-ade--save)
  (when (buffer-live-p emacs-ade-tasks--owner)
    (with-current-buffer emacs-ade-tasks--owner
      (emacs-harness-table-update "Tasks")
      (when (emacs-harness-table-visible-p "Dependencies")
        (emacs-harness-table-update "Dependencies"))))
  (emacs-harness-review-changed))

(defun emacs-ade-tasks-create (title &optional source)
  "Create a local task with TITLE and optional SOURCE."
  (interactive "sTask: ")
  (emacs-ade--load)
  (if (consp emacs-ade--loaded)
      (push (lambda () (emacs-ade-tasks-create title source)) emacs-ade--after-load)
    (emacs-ade--ready)
    (let ((task (emacs-harness-task title source)))
      (setq task (plist-put task :space (emacs-ade--field :space)))
      (push task (emacs-ade--field :tasks))
      (emacs-ade-tasks--changed)
      (message "Task added locally")
      task)))

(defun emacs-ade-tasks-new (_)
  "Prompt for a new task."
  (call-interactively #'emacs-ade-tasks-create))

(defun emacs-ade-tasks-assign (id)
  "Assign ID to an existing managed chat."
  (let* ((task (emacs-ade-tasks--item id))
         (owner (emacs-ade--pick-chat)))
    (when (and (emacs-ade--field :space) (not (member owner (emacs-ade--members))))
      (user-error "Add this chat to the workspace first"))
    (unless (eq (plist-get task :state) 'open) (user-error "Reopen before assigning"))
    (plist-put task :owner owner)
    (plist-put task :session (plist-get (cdr (assoc owner (emacs-ade--field :chats))) :session))
    (emacs-ade-tasks--changed)))

(defun emacs-ade-tasks-dependency (id)
  "Add or remove a prerequisite of ID."
  (let* ((task (emacs-ade-tasks--item id))
         (items (cl-loop for entry in (emacs-ade--field :tasks)
                         when (and (not (eq task entry))
                                   (equal (plist-get task :space) (plist-get entry :space)))
                         collect (cons (format "%s %s [%s]"
                                               (if (member (plist-get entry :id) (plist-get task :needs))
                                                   "Remove" "Add")
                                               (plist-get entry :title)
                                               (substring (plist-get entry :id) 0 7))
                                       entry))))
    (unless items (user-error "Create another task first"))
    (emacs-harness-task-depends
     (emacs-ade--field :tasks) task (cdr (assoc (completing-read "Prerequisite: " items nil t) items)))
    (emacs-ade-tasks--changed)))

(defun emacs-ade-tasks-transition (id state)
  "Move ID to STATE and save."
  (emacs-harness-task-transition (emacs-ade--field :tasks) (emacs-ade-tasks--item id) state)
  (emacs-ade-tasks--changed))

(defun emacs-ade-tasks-send (id)
  "Send ID once after checking prerequisites, destination and confirmation."
  (let* ((task (emacs-ade-tasks--item id))
         (title (plist-get task :title))
         (chat (emacs-ade--live (plist-get task :owner)))
         (file emacs-ade-state-file))
    (unless (eq (plist-get task :state) 'open) (user-error "Only open tasks can be sent"))
    (when (emacs-harness-task-blocked-p (emacs-ade--field :tasks) task) (user-error "Task is blocked"))
    (unless (memq chat (emacs-ade--visible))
      (user-error "Assign an open managed chat in this workspace first"))
    (let ((target (emacs-ade--recipient chat)))
      (unless (and (cadr target) (equal (cadr target) (plist-get task :session)))
        (user-error "Session changed.  Assign the task again"))
      (when (yes-or-no-p (format "Send only “%s” to %s? " title (emacs-ade-display-name chat)))
        (unless (and (eq chat (emacs-ade--live (plist-get task :owner)))
                     (equal target (emacs-ade--recipient chat))
                     (eq task (emacs-ade-tasks--item id)))
          (user-error "Task or destination changed"))
        (emacs-ade-tasks-transition id 'running)
        (let ((receipt (condition-case err
                           (emacs-harness-chat-submit-isolated chat title title)
                         (error (emacs-harness-delivery-finish
                                 (emacs-harness-delivery-create) 'failed (error-message-string err))))))
          (with-current-buffer chat
            (add-hook 'emacs-harness-chat-plan-hook #'emacs-ade-tasks--plan-update nil t))
          (emacs-harness-delivery-watch
           receipt
           (lambda (result)
             (when (buffer-live-p chat)
               (with-current-buffer chat
                 (remove-hook 'emacs-harness-chat-plan-hook #'emacs-ade-tasks--plan-update t)))
             (when (and (equal file emacs-ade-state-file)
                        (eq task (emacs-harness-task-find (emacs-ade--field :tasks) id))
                        (eq (plist-get task :state) 'running))
               (let ((outcome (emacs-harness-delivery-state result)))
                 (emacs-ade-tasks-transition id (if (eq outcome 'done) 'review outcome)))))))))))

(defun emacs-ade-tasks-visit (id)
  "Visit the chat attached to ID, or its source when unassigned."
  (let* ((task (emacs-ade-tasks--item id))
         (owner (plist-get task :owner)) (buf (emacs-ade--live owner)))
    (cond ((not owner) (emacs-harness-task-visit task))
          ((not buf) (user-error "Reopen the assigned chat with R in the sidebar"))
          ((not (equal (plist-get task :session) (emacs-harness-chat-id buf)))
           (user-error "The assigned conversation changed"))
          (t (pop-to-buffer-same-window buf)))))

(defun emacs-ade-tasks-remove (id)
  "Delete ID only if no task still references it."
  (let ((task (emacs-ade-tasks--item id)))
    (when (eq 'running (plist-get task :state)) (user-error "Task is running"))
    (when (cl-some (lambda (other) (member id (plist-get other :needs))) (emacs-ade--field :tasks))
      (user-error "Remove dependent links first"))
    (when (yes-or-no-p (format "Delete local task “%s”? " (plist-get task :title)))
      (setf (emacs-ade--field :tasks) (delq task (emacs-ade--field :tasks)))
      (emacs-ade-tasks--changed))))

(defun emacs-ade-tasks--reviews ()
  "List tasks needing human verification."
  (cl-loop for task in (emacs-ade--field :tasks)
           when (memq (plist-get task :state) '(review failed cancelled unknown))
           collect (let ((id (plist-get task :id)))
                     (emacs-harness-review-item
                      :id (list id (plist-get task :state)) :kind 'task
                      :title (plist-get task :title) :detail (emacs-ade-tasks--label task)
                      :visit (lambda () (emacs-ade-tasks--locate id))))))

(defun emacs-ade-tasks-register ()
  "Connect a local task source without opening an agent."
  (unless (buffer-live-p emacs-ade-tasks--owner)
    (setq emacs-ade-tasks--owner (generate-new-buffer " *ADE task owner*"))
    (with-current-buffer emacs-ade-tasks--owner
      (emacs-harness-review-register #'emacs-ade-tasks--reviews))))

(defun emacs-ade-tasks ()
  "Open the workspace task board."
  (interactive)
  (emacs-ade--load)
  (if (consp emacs-ade--loaded)
      (let ((window (selected-window)) (origin (window-buffer)))
        (push (lambda ()
                (when (and (eq window (selected-window)) (eq origin (window-buffer))
                           (not (active-minibuffer-window)))
                  (emacs-ade-tasks)))
              emacs-ade--after-load))
    (emacs-ade--ready)
    (emacs-ade-tasks-register)
    (select-window (emacs-harness-ui-main-window))
    (with-current-buffer emacs-ade-tasks--owner
      (setq emacs-ade-tasks--view
            (emacs-harness-table-open
             "Tasks" [("State" 10 t) ("Owner" 18 t) ("Ready" 7 t) ("Task" 0 t)]
             #'emacs-ade-tasks--rows
             (list '("N" "New" emacs-ade-tasks-new always)
                   '("RET" "Visit" emacs-ade-tasks-visit)
                   '("SPC" "Progress" emacs-ade-tasks-preview)
                   '("a" "Assign" emacs-ade-tasks-assign)
                   '("G" "Dependencies" emacs-ade-tasks-graph)
                   '("b" "Prerequisite" emacs-ade-tasks-dependency)
                   '("s" "Send" emacs-ade-tasks-send)
                   '("D" "Delete" emacs-ade-tasks-remove)
                   (list "o" "Source" (lambda (id) (emacs-harness-task-visit (emacs-ade-tasks--item id))))
                   (list "d" "Done" (lambda (id) (emacs-ade-tasks-transition id 'done)))
                   (list "u" "Reopen" (lambda (id) (emacs-ade-tasks-transition id 'open))))
             t)))
    (set-buffer (window-buffer))))

(provide 'emacs-ade-tasks)
;;; emacs-ade-tasks.el ends here
