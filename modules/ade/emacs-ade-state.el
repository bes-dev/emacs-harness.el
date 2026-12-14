;;; emacs-ade-state.el --- Local workspace and named chat groups -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Store durable identities and optional drafts.  Saved groups refer
;; to stable chat IDs across buffer renames.

;;; Code:

(require 'emacs-harness)
(require 'emacs-harness-chat)
(defvar emacs-ade-managed-hook nil "Run in a newly managed chat.")
(defvar emacs-ade--feed nil "Recent bounded message excerpts.")
(defvar emacs-ade--restoring nil "Token identifying the current restore.")

(defgroup emacs-ade nil "Agent development environment." :group 'tools)
(defcustom emacs-ade-state-file (locate-user-emacs-file "emacs-ade/workspace.eld")
  "Local metadata file, or nil to use an ephemeral workspace."
  :type '(choice file (const nil)) :group 'emacs-ade)

;; Use the on-disk v1 schema in memory.  Seed it once on a live upgrade.
(defvar emacs-ade--workspace
  (list :version 1
        :chats (bound-and-true-p emacs-ade--catalog)
        :space (bound-and-true-p emacs-ade--space)
        :spaces (bound-and-true-p emacs-ade--spaces)
        :tasks (bound-and-true-p emacs-ade--tasks)
        :groups (bound-and-true-p emacs-ade--groups)
        :trees (bound-and-true-p emacs-ade--trees)
        :preferences (bound-and-true-p emacs-ade--preferences)
        :layouts (bound-and-true-p emacs-ade--layouts)
        :snapshot (bound-and-true-p emacs-ade--snapshot)
        :selected (bound-and-true-p emacs-ade--active-group))
  "Durable workspace data.  Processes, views and callbacks stay outside.")

(defmacro emacs-ade--field (key)
  "Access durable KEY in the workspace, including as a setf place."
  `(plist-get emacs-ade--workspace ,key))

(defvar emacs-ade--loaded nil "Loaded file, loading token or nil.")
(defvar emacs-ade--state-error nil "Last persistence failure.")
(defvar-local emacs-ade--id nil "Stable ID of a managed chat.")
(defvar-local emacs-ade--marks nil "Marked buffers in this sidebar.")
(defvar-local emacs-ade--group nil "Show the marked conversations together.")
(defvar emacs-ade--buffers nil "Live views in creation order.")
(defconst emacs-ade--name "*Harness workspace*")
(defvar emacs-ade-state-change-hook nil "Observers of workspace metadata.")
(declare-function emacs-ade "emacs-ade" ())
(declare-function emacs-ade-refresh "emacs-ade" ())

(defun emacs-ade--members ()
  "Return the current workspace chat IDs."
  (cdr (assoc (emacs-ade--field :space) (emacs-ade--field :spaces))))

(defun emacs-ade--visible ()
  "Return registered buffers in the current workspace."
  (if (not (emacs-ade--field :space)) emacs-ade--buffers
    (let ((ids (emacs-ade--members)))
      (cl-loop for buf in emacs-ade--buffers
               when (and (buffer-live-p buf) (member (buffer-local-value 'emacs-ade--id buf) ids))
               collect buf))))

(defun emacs-ade--live (id)
  "Return the current buffer for ID, if any."
  (when id
    (cl-find-if (lambda (buf)
                  (and (buffer-live-p buf) (equal (buffer-local-value 'emacs-ade--id buf) id)))
                emacs-ade--buffers)))

(defcustom emacs-ade-save-drafts nil
  "Include unsent chat text in local workspace snapshots.
This writes plain text.  Attachments and pending tool calls are excluded."
  :type 'boolean :group 'emacs-ade)

(defvar-local emacs-ade--archived nil "Whether this live chat is archived.")
(defvar-local emacs-ade--alias nil "Optional workspace label for this chat.")

(defun emacs-ade-display-name (buffer)
  "Prefer the user alias and module label when displaying BUFFER."
  (if (buffer-live-p buffer)
      (or (buffer-local-value 'emacs-ade--alias buffer) (emacs-harness-chat-name buffer))
    "closed"))


(defvar emacs-ade--pending-drafts
  (unless (bound-and-true-p emacs-ade-checkpoint--recovered)
    (plist-get (emacs-ade--field :snapshot) :compositions))
  "Group drafts read from disk and awaiting explicit recovery.")
(defvar emacs-ade--after-load nil "Commands to run after the first metadata read.")

(defun emacs-ade--install (data)
  "Adopt a copy of validated DATA without resuming any work."
  (let ((next (or (copy-tree data) (list :version 1))))
    (dolist (task (plist-get next :tasks))
      (when (eq (plist-get task :state) 'running)
        (plist-put task :state 'unknown)))
    (unless (assoc (plist-get next :space) (plist-get next :spaces))
      (setq next (plist-put next :space nil)))
    (setq emacs-ade--pending-drafts
          (cl-remove-duplicates (plist-get (plist-get next :snapshot) :compositions)
                                :key (lambda (item) (plist-get item :key))
                                :from-end t :test #'equal)
          emacs-ade--workspace next)))

(defun emacs-ade--load ()
  "Load local metadata without starting an agent."
  (when (and emacs-ade-state-file (not emacs-ade--loaded)
             (not (file-exists-p emacs-ade-state-file))
             (not (emacs-harness-store-pending-p emacs-ade-state-file)))
    (setq emacs-ade--loaded emacs-ade-state-file))
  (when (and emacs-ade-state-file (not emacs-ade--loaded))
    (let ((file emacs-ade-state-file) (token (list 'loading)))
      (setq emacs-ade--loaded token)
      (emacs-harness-store-read
       file
       (lambda (data why)
         (when (eq token emacs-ade--loaded)
           (if (or why (and data (not (equal (plist-get data :version) 1))))
               (setq emacs-ade--state-error (or why "Unknown workspace format")
                     emacs-ade--loaded 'failed)
             (emacs-ade--install data)
             (setq emacs-ade--loaded file emacs-ade--state-error nil))
           (run-hooks 'emacs-ade-state-change-hook)
           (let ((pending emacs-ade--after-load))
             (setq emacs-ade--after-load nil)
             (dolist (fn pending)
               (condition-case err (funcall fn)
                 (error (message "Restore failed: %s" (error-message-string err))))))))))))

(defun emacs-ade--ready ()
  "Protect pending or unreadable state from being overwritten."
  (emacs-ade--load)
  (when (and emacs-ade-state-file (not (equal emacs-ade--loaded emacs-ade-state-file)))
    (user-error "%s" (or emacs-ade--state-error "Loading workspace, retry in a moment"))))

(defun emacs-ade--save ()
  "Persist workspace metadata without blocking input."
  (emacs-ade--ready)
  (when emacs-ade-state-file
    (emacs-harness-store-write
     emacs-ade-state-file
     (plist-put (copy-tree emacs-ade--workspace) :version 1)
     (lambda (_ok why)
       (setq emacs-ade--state-error why)
       (run-hooks 'emacs-ade-state-change-hook))))
  (run-hooks 'emacs-ade-state-change-hook))

(defun emacs-ade--record ()
  "Save the current managed chat's durable ACP ID when available."
  (when-let* ((id emacs-ade--id)
              (entry (assoc id (emacs-ade--field :chats)))
              (session (emacs-harness-chat-id)))
    (unless (equal session (plist-get (cdr entry) :session))
      (setcdr entry (plist-put (cdr entry) :session session))
      (emacs-ade--save))))

(defun emacs-ade--manage (buffer &optional id)
  "Manage BUFFER as the saved chat ID or register a new chat."
  (emacs-ade--ready)
  (with-current-buffer buffer
    (unless emacs-ade--id
      (setq emacs-ade--id (or id (secure-hash 'sha256
                                              (format "%s/%s/%s" (buffer-name)
                                                      (float-time) (random)))))
      (unless id
        (push (list emacs-ade--id :directory default-directory
                    :name (buffer-name) :alias emacs-ade--alias :archived emacs-ade--archived
                    :session (emacs-harness-chat-id))
              (emacs-ade--field :chats))
        (when-let* ((space (assoc (emacs-ade--field :space) (emacs-ade--field :spaces))))
          (push emacs-ade--id (cdr space)))
        (emacs-ade--save))
      (run-hooks 'emacs-ade-managed-hook)
      (add-hook 'emacs-harness-chat-ready-hook #'emacs-ade--record nil t))
    emacs-ade--id))

(defun emacs-ade--reopen (id)
  "Reopen ID once from its trusted local chat descriptor."
  (or (emacs-ade--live id)
      (let* ((entry (cdr (assoc id (emacs-ade--field :chats))))
             (dir (plist-get entry :directory))
             (session (plist-get entry :session)))
        (unless (and (stringp dir) (file-name-absolute-p dir)
                     (not (file-remote-p dir)) (file-directory-p dir))
          (user-error "Project is unavailable: %s" dir))
        (let ((buf (emacs-harness-chat-open
                    dir :name (generate-new-buffer-name (plist-get entry :name))
                    :resume session)))
          (emacs-ade--manage buf id)
          (with-current-buffer buf
            (setq emacs-ade--alias (plist-get entry :alias)
                  emacs-ade--archived (plist-get entry :archived)))
          (when-let* ((text (and emacs-ade-save-drafts
                                 (or (not (assoc id (plist-get (emacs-ade--field :snapshot) :sessions)))
                                     (equal session (cdr (assoc id (plist-get (emacs-ade--field :snapshot) :sessions)))))
                                 (cdr (assoc id (plist-get (emacs-ade--field :snapshot) :drafts))))))
            (emacs-harness-chat-draft buf text))
          buf))))

(defun emacs-ade--pick-chat ()
  "Choose a saved chat by project and name."
  (emacs-ade--ready)
  (unless (emacs-ade--field :chats) (user-error "No saved chats"))
  (let ((items (cl-loop for (id . data) in (emacs-ade--field :chats)
                        collect (cons (format "%s  %s  [%s]" (plist-get data :name)
                                              (plist-get data :directory) (substring id 0 7))
                                      id))))
    (or (cdr (assoc (completing-read "Saved chat: " items nil t) items))
        (user-error "Choose a chat"))))

(defun emacs-ade-restore (id)
  "Resume saved chat ID without submitting any work."
  (interactive (list (emacs-ade--pick-chat)))
  (pop-to-buffer (emacs-ade--reopen id))
  (emacs-harness-chat-focus))

(defun emacs-ade-forget-chat (id)
  "Remove ID from the local catalog and groups without deleting ACP data."
  (interactive (list (emacs-ade--pick-chat)))
  (emacs-ade--ready)
  (when (yes-or-no-p "Remove this shortcut from all groups and the catalog? ")
    (when-let* ((buf (emacs-ade--live id)))
      (with-current-buffer buf (setq emacs-ade--id nil)))
    (when (emacs-ade--field :snapshot)
      (setf (plist-get (emacs-ade--field :snapshot) :open)
            (remove id (plist-get (emacs-ade--field :snapshot) :open))
            (plist-get (emacs-ade--field :snapshot) :sessions)
            (assoc-delete-all id (plist-get (emacs-ade--field :snapshot) :sessions))
            (plist-get (emacs-ade--field :snapshot) :drafts)
            (assoc-delete-all id (plist-get (emacs-ade--field :snapshot) :drafts))))
    (dolist (entry (emacs-ade--field :spaces))
      (setcdr entry (remove id (cdr entry))))
    (setf (emacs-ade--field :chats) (assoc-delete-all id (emacs-ade--field :chats))
          (emacs-ade--field :groups)
          (delq nil (mapcar (lambda (pair)
                              (when-let* ((ids (remove id (cdr pair))))
                                (cons (car pair) ids)))
                            (emacs-ade--field :groups))))
    (emacs-ade--save)))

(defun emacs-ade-save-group (name)
  "Save the selection under NAME, confirming replacement."
  (interactive (list (read-string "Save group: ")))
  (emacs-ade--ready)
  (when (or (string-blank-p name) (not emacs-ade--marks))
    (user-error "Mark chats with m and give the group a name"))
  (unless (cl-every (lambda (buf)
                      (and (buffer-live-p buf)
                           (with-current-buffer buf
                             (and (derived-mode-p 'emacs-harness-chat-mode)
                                  (or emacs-ade--id (emacs-harness-chat-standard-p))))))
                    emacs-ade--marks)
    (user-error "Only standard project chats can be saved"))
  (when (or (not (assoc name (emacs-ade--field :groups)))
            (yes-or-no-p (format "Replace members of %s? " name)))
    (setf (alist-get name (emacs-ade--field :groups) nil nil #'equal)
          (mapcar #'emacs-ade--manage emacs-ade--marks))
    (setf (emacs-ade--field :selected) name)
    (emacs-ade--save)))

(defun emacs-ade--choose-group ()
  "Select an existing named group."
  (emacs-ade--ready)
  (unless (emacs-ade--field :groups) (user-error "No saved groups"))
  (completing-read "Group: " (emacs-ade--field :groups) nil t nil nil
                   (car (assoc (emacs-ade--field :selected) (emacs-ade--field :groups)))))

(defun emacs-ade-load-group (name)
  "Resume the members of NAME and show their shared local feed."
  (interactive (list (emacs-ade--choose-group)))
  (unless (derived-mode-p 'emacs-ade-sidebar-mode) (emacs-ade))
  (emacs-ade--ready)
  (let ((ids (cdr (assoc name (emacs-ade--field :groups)))) members missing)
    (unless ids (user-error "Unknown group"))
    (when (and (emacs-ade--field :space) (cl-set-difference ids (emacs-ade--members) :test #'equal))
      (user-error "Switch to All before opening a group outside this workspace"))
    (dolist (id ids)
      (condition-case err (push (emacs-ade--reopen id) members)
        (error (push (error-message-string err) missing))))
    (setf emacs-ade--marks (nreverse members) emacs-ade--group t
          (emacs-ade--field :selected) name)
    (emacs-ade--save)
    (when (derived-mode-p 'emacs-ade-sidebar-mode) (emacs-ade-refresh))
    (when missing (message "Unavailable members: %s" (string-join missing ", ")))))

(defun emacs-ade-delete-group (name)
  "Delete group NAME, retaining chats and their histories."
  (interactive (list (emacs-ade--choose-group)))
  (emacs-ade--ready)
  (when (yes-or-no-p (format "Delete group %s? " name))
    (setf (emacs-ade--field :groups) (assoc-delete-all name (emacs-ade--field :groups)))
    (when (equal name (emacs-ade--field :selected)) (setf (emacs-ade--field :selected) nil))
    (emacs-ade--save)))

(defun emacs-ade--recipient (buf)
  "Return an exact, currently idle recipient for BUF."
  (unless (and (buffer-live-p buf) (memq buf emacs-ade--buffers)
               (with-current-buffer buf
                 (and (derived-mode-p 'emacs-harness-chat-mode)
                      (or emacs-ade--id (emacs-harness-chat-standard-p))
                      (emacs-harness-chat-available-p))))
    (user-error "%s unavailable, busy or has attachments" (or (buffer-name buf) "Chat")))
  (list buf (emacs-harness-chat-id buf)))

(provide 'emacs-ade-state)
;;; emacs-ade-state.el ends here
