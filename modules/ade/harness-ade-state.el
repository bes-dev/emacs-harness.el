;;; harness-ade-state.el --- Local workspace and named chat groups -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Store durable identities and optional drafts.  Saved groups refer
;; to stable chat IDs across buffer renames.

;;; Code:

(require 'harness)
(require 'harness-chat)
(defvar harness-ade-managed-hook nil "Run in a newly managed chat.")
(defvar harness-ade--feed nil "Recent bounded message excerpts.")
(defvar harness-ade--restoring nil "Token identifying the current restore.")

(defgroup harness-ade nil "Agent development environment." :group 'tools)
(defcustom harness-ade-state-file (locate-user-emacs-file "emacs-ade/workspace.eld")
  "Local metadata file, or nil to use an ephemeral workspace."
  :type '(choice file (const nil)) :group 'harness-ade)

;; Use the on-disk v1 schema in memory.  Seed it once on a live upgrade.
(defvar harness-ade--workspace
  (list :version 1
        :chats (bound-and-true-p harness-ade--catalog)
        :space (bound-and-true-p harness-ade--space)
        :spaces (bound-and-true-p harness-ade--spaces)
        :tasks (bound-and-true-p harness-ade--tasks)
        :groups (bound-and-true-p harness-ade--groups)
        :trees (bound-and-true-p harness-ade--trees)
        :preferences (bound-and-true-p harness-ade--preferences)
        :layouts (bound-and-true-p harness-ade--layouts)
        :snapshot (bound-and-true-p harness-ade--snapshot)
        :selected (bound-and-true-p harness-ade--active-group))
  "Durable workspace data.  Processes, views and callbacks stay outside.")

(defmacro harness-ade--field (key)
  "Access durable KEY in the workspace, including as a setf place."
  `(plist-get harness-ade--workspace ,key))

(defvar harness-ade--loaded nil "Loaded file, loading token or nil.")
(defvar harness-ade--state-error nil "Last persistence failure.")
(defvar-local harness-ade--id nil "Stable ID of a managed chat.")
(defvar-local harness-ade--marks nil "Marked buffers in this sidebar.")
(defvar-local harness-ade--group nil "Show the marked conversations together.")
(defvar harness-ade--buffers nil "Live views in creation order.")
(defconst harness-ade--name "*Harness workspace*")
(defvar harness-ade-state-change-hook nil "Observers of workspace metadata.")
(declare-function harness-ade "harness-ade" ())
(declare-function harness-ade-refresh "harness-ade" ())

(defun harness-ade--members ()
  "Return the current workspace chat IDs."
  (cdr (assoc (harness-ade--field :space) (harness-ade--field :spaces))))

(defun harness-ade--visible ()
  "Return registered buffers in the current workspace."
  (if (not (harness-ade--field :space)) harness-ade--buffers
    (let ((ids (harness-ade--members)))
      (cl-loop for buf in harness-ade--buffers
               when (and (buffer-live-p buf) (member (buffer-local-value 'harness-ade--id buf) ids))
               collect buf))))

(defun harness-ade--live (id)
  "Return the current buffer for ID, if any."
  (when id
    (cl-find-if (lambda (buf)
                  (and (buffer-live-p buf) (equal (buffer-local-value 'harness-ade--id buf) id)))
                harness-ade--buffers)))

(defcustom harness-ade-save-drafts nil
  "Include unsent chat text in local workspace snapshots.
This writes plain text.  Attachments and pending tool calls are excluded."
  :type 'boolean :group 'harness-ade)

(defvar-local harness-ade--archived nil "Whether this live chat is archived.")
(defvar-local harness-ade--alias nil "Optional workspace label for this chat.")

(defun harness-ade-display-name (buffer)
  "Prefer the user alias and module label when displaying BUFFER."
  (if (buffer-live-p buffer)
      (or (buffer-local-value 'harness-ade--alias buffer) (harness-chat-name buffer))
    "closed"))


(defvar harness-ade--pending-drafts
  (unless (bound-and-true-p harness-ade-checkpoint--recovered)
    (plist-get (harness-ade--field :snapshot) :compositions))
  "Group drafts read from disk and awaiting explicit recovery.")
(defvar harness-ade--after-load nil "Commands to run after the first metadata read.")

(defun harness-ade--install (data)
  "Adopt a copy of validated DATA without resuming any work."
  (let ((next (or (copy-tree data) (list :version 1))))
    (dolist (task (plist-get next :tasks))
      (when (eq (plist-get task :state) 'running)
        (plist-put task :state 'unknown)))
    (unless (assoc (plist-get next :space) (plist-get next :spaces))
      (setq next (plist-put next :space nil)))
    (setq harness-ade--pending-drafts
          (cl-remove-duplicates (plist-get (plist-get next :snapshot) :compositions)
                                :key (lambda (item) (plist-get item :key))
                                :from-end t :test #'equal)
          harness-ade--workspace next)))

(defun harness-ade--load ()
  "Load local metadata without starting an agent."
  (when (and harness-ade-state-file (not harness-ade--loaded)
             (not (file-exists-p harness-ade-state-file))
             (not (harness-store-pending-p harness-ade-state-file)))
    (setq harness-ade--loaded harness-ade-state-file))
  (when (and harness-ade-state-file (not harness-ade--loaded))
    (let ((file harness-ade-state-file) (token (list 'loading)))
      (setq harness-ade--loaded token)
      (harness-store-read
       file
       (lambda (data why)
         (when (eq token harness-ade--loaded)
           (if (or why (and data (not (equal (plist-get data :version) 1))))
               (setq harness-ade--state-error (or why "Unknown workspace format")
                     harness-ade--loaded 'failed)
             (harness-ade--install data)
             (setq harness-ade--loaded file harness-ade--state-error nil))
           (run-hooks 'harness-ade-state-change-hook)
           (let ((pending harness-ade--after-load))
             (setq harness-ade--after-load nil)
             (dolist (fn pending)
               (condition-case err (funcall fn)
                 (error (message "Restore failed: %s" (error-message-string err))))))))))))

(defun harness-ade--ready ()
  "Protect pending or unreadable state from being overwritten."
  (harness-ade--load)
  (when (and harness-ade-state-file (not (equal harness-ade--loaded harness-ade-state-file)))
    (user-error "%s" (or harness-ade--state-error "Loading workspace, retry in a moment"))))

(defun harness-ade--save ()
  "Persist workspace metadata without blocking input."
  (harness-ade--ready)
  (when harness-ade-state-file
    (harness-store-write
     harness-ade-state-file
     (plist-put (copy-tree harness-ade--workspace) :version 1)
     (lambda (_ok why)
       (setq harness-ade--state-error why)
       (run-hooks 'harness-ade-state-change-hook))))
  (run-hooks 'harness-ade-state-change-hook))

(defun harness-ade--record ()
  "Save the current managed chat's durable ACP ID when available."
  (when-let* ((id harness-ade--id)
              (entry (assoc id (harness-ade--field :chats)))
              (session (harness-chat-id)))
    (unless (equal session (plist-get (cdr entry) :session))
      (setcdr entry (plist-put (cdr entry) :session session))
      (harness-ade--save))))

(defun harness-ade--manage (buffer &optional id)
  "Manage BUFFER as the saved chat ID or register a new chat."
  (harness-ade--ready)
  (with-current-buffer buffer
    (unless harness-ade--id
      (setq harness-ade--id (or id (secure-hash 'sha256
                                              (format "%s/%s/%s" (buffer-name)
                                                      (float-time) (random)))))
      (unless id
        (push (list harness-ade--id :directory default-directory
                    :name (buffer-name) :alias harness-ade--alias :archived harness-ade--archived
                    :session (harness-chat-id))
              (harness-ade--field :chats))
        (when-let* ((space (assoc (harness-ade--field :space) (harness-ade--field :spaces))))
          (push harness-ade--id (cdr space)))
        (harness-ade--save))
      (run-hooks 'harness-ade-managed-hook)
      (add-hook 'harness-chat-ready-hook #'harness-ade--record nil t))
    harness-ade--id))

(defun harness-ade--reopen (id)
  "Reopen ID once from its trusted local chat descriptor."
  (or (harness-ade--live id)
      (let* ((entry (cdr (assoc id (harness-ade--field :chats))))
             (dir (plist-get entry :directory))
             (session (plist-get entry :session)))
        (unless (and (stringp dir) (file-name-absolute-p dir)
                     (not (file-remote-p dir)) (file-directory-p dir))
          (user-error "Project is unavailable: %s" dir))
        (let ((buf (harness-chat-open
                    dir :name (generate-new-buffer-name (plist-get entry :name))
                    :resume session :app 'ade)))
          (harness-ade--manage buf id)
          (with-current-buffer buf
            (setq harness-ade--alias (plist-get entry :alias)
                  harness-ade--archived (plist-get entry :archived)))
          (when-let* ((text (and harness-ade-save-drafts
                                 (or (not (assoc id (plist-get (harness-ade--field :snapshot) :sessions)))
                                     (equal session (cdr (assoc id (plist-get (harness-ade--field :snapshot) :sessions)))))
                                 (cdr (assoc id (plist-get (harness-ade--field :snapshot) :drafts))))))
            (harness-chat-draft buf text))
          buf))))

(defun harness-ade--pick-chat ()
  "Choose a saved chat by project and name."
  (harness-ade--ready)
  (unless (harness-ade--field :chats) (user-error "No saved chats"))
  (let ((items (cl-loop for (id . data) in (harness-ade--field :chats)
                        collect (cons (format "%s  %s  [%s]" (plist-get data :name)
                                              (plist-get data :directory) (substring id 0 7))
                                      id))))
    (or (cdr (assoc (completing-read "Saved chat: " items nil t) items))
        (user-error "Choose a chat"))))

(defun harness-ade-restore (id)
  "Resume saved chat ID without submitting any work."
  (interactive (list (harness-ade--pick-chat)))
  (pop-to-buffer (harness-ade--reopen id))
  (harness-chat-focus))

(defun harness-ade-forget-chat (id)
  "Remove ID from the local catalog and groups without deleting ACP data."
  (interactive (list (harness-ade--pick-chat)))
  (harness-ade--ready)
  (when (yes-or-no-p "Remove this shortcut from all groups and the catalog? ")
    (when-let* ((buf (harness-ade--live id)))
      (with-current-buffer buf (setq harness-ade--id nil)))
    (when (harness-ade--field :snapshot)
      (setf (plist-get (harness-ade--field :snapshot) :open)
            (remove id (plist-get (harness-ade--field :snapshot) :open))
            (plist-get (harness-ade--field :snapshot) :sessions)
            (assoc-delete-all id (plist-get (harness-ade--field :snapshot) :sessions))
            (plist-get (harness-ade--field :snapshot) :drafts)
            (assoc-delete-all id (plist-get (harness-ade--field :snapshot) :drafts))))
    (dolist (entry (harness-ade--field :spaces))
      (setcdr entry (remove id (cdr entry))))
    (setf (harness-ade--field :chats) (assoc-delete-all id (harness-ade--field :chats))
          (harness-ade--field :groups)
          (delq nil (mapcar (lambda (pair)
                              (when-let* ((ids (remove id (cdr pair))))
                                (cons (car pair) ids)))
                            (harness-ade--field :groups))))
    (harness-ade--save)))

(defun harness-ade-save-group (name)
  "Save the selection under NAME, confirming replacement."
  (interactive (list (read-string "Save group: ")))
  (harness-ade--ready)
  (when (or (string-blank-p name) (not harness-ade--marks))
    (user-error "Mark chats with m and give the group a name"))
  (unless (cl-every (lambda (buf)
                      (and (buffer-live-p buf)
                           (with-current-buffer buf
                             (and (derived-mode-p 'harness-chat-mode)
                                  (or harness-ade--id (harness-chat-standard-p))))))
                    harness-ade--marks)
    (user-error "Only standard project chats can be saved"))
  (when (or (not (assoc name (harness-ade--field :groups)))
            (yes-or-no-p (format "Replace members of %s? " name)))
    (setf (alist-get name (harness-ade--field :groups) nil nil #'equal)
          (mapcar #'harness-ade--manage harness-ade--marks))
    (setf (harness-ade--field :selected) name)
    (harness-ade--save)))

(defun harness-ade--choose-group ()
  "Select an existing named group."
  (harness-ade--ready)
  (unless (harness-ade--field :groups) (user-error "No saved groups"))
  (completing-read "Group: " (harness-ade--field :groups) nil t nil nil
                   (car (assoc (harness-ade--field :selected) (harness-ade--field :groups)))))

(defun harness-ade-load-group (name)
  "Resume the members of NAME and show their shared local feed."
  (interactive (list (harness-ade--choose-group)))
  (unless (derived-mode-p 'harness-ade-sidebar-mode) (harness-ade))
  (harness-ade--ready)
  (let ((ids (cdr (assoc name (harness-ade--field :groups)))) members missing)
    (unless ids (user-error "Unknown group"))
    (when (and (harness-ade--field :space) (cl-set-difference ids (harness-ade--members) :test #'equal))
      (user-error "Switch to All before opening a group outside this workspace"))
    (dolist (id ids)
      (condition-case err (push (harness-ade--reopen id) members)
        (error (push (error-message-string err) missing))))
    (setf harness-ade--marks (nreverse members) harness-ade--group t
          (harness-ade--field :selected) name)
    (harness-ade--save)
    (when (derived-mode-p 'harness-ade-sidebar-mode) (harness-ade-refresh))
    (when missing (message "Unavailable members: %s" (string-join missing ", ")))))

(defun harness-ade-delete-group (name)
  "Delete group NAME, retaining chats and their histories."
  (interactive (list (harness-ade--choose-group)))
  (harness-ade--ready)
  (when (yes-or-no-p (format "Delete group %s? " name))
    (setf (harness-ade--field :groups) (assoc-delete-all name (harness-ade--field :groups)))
    (when (equal name (harness-ade--field :selected)) (setf (harness-ade--field :selected) nil))
    (harness-ade--save)))

(defun harness-ade--recipient (buf)
  "Return an exact, currently idle recipient for BUF."
  (unless (and (buffer-live-p buf) (memq buf harness-ade--buffers)
               (with-current-buffer buf
                 (and (derived-mode-p 'harness-chat-mode)
                      (or harness-ade--id (harness-chat-standard-p))
                      (harness-chat-available-p))))
    (user-error "%s unavailable, busy or has attachments" (or (buffer-name buf) "Chat")))
  (list buf (harness-chat-id buf)))

(provide 'harness-ade-state)
;;; harness-ade-state.el ends here
