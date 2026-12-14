;;; emacs-ade-state.el --- Local workspace and named chat groups -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Store durable identities and optional drafts.  Saved groups refer
;; to stable chat IDs across buffer renames.

;;; Code:

(require 'emacs-harness)
(require 'emacs-harness-chat)
(require 'emacs-harness-delivery)
(require 'emacs-harness-review)

(declare-function emacs-ade-checkpoint-watch "emacs-ade-checkpoint" ())
(declare-function emacs-ade-checkpoint-schedule "emacs-ade-checkpoint" (&rest args))
(declare-function emacs-ade-checkpoint-capture "emacs-ade-checkpoint" ())
(declare-function emacs-ade-checkpoint-restore "emacs-ade-checkpoint" (origin))
(declare-function emacs-ade-checkpoint-layout "emacs-ade-checkpoint" ())
(defvar emacs-ade-checkpoint--copy)

(defgroup emacs-ade nil "Agent development environment." :group 'tools)
(defcustom emacs-ade-state-file (locate-user-emacs-file "emacs-ade/workspace.eld")
  "Local metadata file, or nil to use an ephemeral workspace."
  :type '(choice file (const nil)) :group 'emacs-ade)

(defvar emacs-ade--catalog nil "Alist of stable IDs and saved chat descriptors.")
(defvar emacs-ade--spaces nil "Workspace names mapped to managed chat IDs.")
(defvar emacs-ade--space nil "Selected workspace or nil for all conversations.")
(defvar emacs-ade--tasks nil "Local task graph.")
(defvar emacs-ade--groups nil "Named groups of stable chat IDs.")
(defvar emacs-ade--trees nil "Linked worktrees created from this workspace.")
(defvar emacs-ade--loaded nil "Loaded file, loading token or nil.")
(defvar emacs-ade--state-error nil "Last persistence failure.")
(defvar emacs-ade--active-group nil "Name of the last selected group.")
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
  (cdr (assoc emacs-ade--space emacs-ade--spaces)))

(defun emacs-ade--visible ()
  "Return registered buffers in the current workspace."
  (if (not emacs-ade--space) emacs-ade--buffers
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

(defvar emacs-ade--preferences nil "Pinned and folded project directories.")
(defvar-local emacs-ade--archived nil "Whether this live chat is archived.")
(defvar-local emacs-ade--alias nil "Optional workspace label for this chat.")

(defvar emacs-ade--layouts nil "Saved panel layouts keyed by workspace.")
(defvar emacs-ade--snapshot nil "Open chat IDs and optional unsent text.")
(defvar emacs-ade--pending-drafts
  (unless (bound-and-true-p emacs-ade-checkpoint--recovered)
    (plist-get emacs-ade--snapshot :compositions))
  "Group drafts read from disk and awaiting explicit recovery.")
(defvar emacs-ade--after-load nil "Commands to run after the first metadata read.")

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
             (setq emacs-ade--pending-drafts
                   (cl-remove-duplicates (plist-get (plist-get data :snapshot) :compositions)
                                         :key (lambda (item) (plist-get item :key))
                                         :from-end t :test #'equal)
                   emacs-ade--catalog (plist-get data :chats)
                   emacs-ade--groups (plist-get data :groups)
                   emacs-ade--spaces (plist-get data :spaces)
                   emacs-ade--space (car (assoc (plist-get data :space) emacs-ade--spaces))
                   emacs-ade--tasks
                   (mapcar (lambda (task)
                             (when (eq (plist-get task :state) 'running)
                               (plist-put task :state 'unknown))
                             task)
                           (plist-get data :tasks))
                   emacs-ade--trees (plist-get data :trees)
                   emacs-ade--preferences (plist-get data :preferences)
                   emacs-ade--active-group (plist-get data :selected)
                   emacs-ade--layouts (plist-get data :layouts)
                   emacs-ade--snapshot (plist-get data :snapshot)
                   emacs-ade--loaded file
                   emacs-ade--state-error nil))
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
     (copy-tree (list :version 1 :chats emacs-ade--catalog :groups emacs-ade--groups
                      :spaces emacs-ade--spaces :space emacs-ade--space :layouts emacs-ade--layouts
                      :tasks emacs-ade--tasks :trees emacs-ade--trees :snapshot emacs-ade--snapshot
                      :selected emacs-ade--active-group :preferences emacs-ade--preferences))
     (lambda (_ok why)
       (setq emacs-ade--state-error why)
       (run-hooks 'emacs-ade-state-change-hook))))
  (run-hooks 'emacs-ade-state-change-hook))

(defun emacs-ade--record ()
  "Save the current managed chat's durable ACP ID when available."
  (when-let* ((id emacs-ade--id)
              (entry (assoc id emacs-ade--catalog))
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
              emacs-ade--catalog)
        (when-let* ((space (assoc emacs-ade--space emacs-ade--spaces)))
          (push emacs-ade--id (cdr space)))
        (emacs-ade--save))
      (require 'emacs-ade-checkpoint)
      (emacs-ade-checkpoint-watch)
      (emacs-ade-checkpoint-schedule)
      (add-hook 'emacs-harness-chat-ready-hook #'emacs-ade--record nil t))
    emacs-ade--id))

(defun emacs-ade--reopen (id)
  "Reopen ID once from its trusted local chat descriptor."
  (or (emacs-ade--live id)
      (let* ((entry (cdr (assoc id emacs-ade--catalog)))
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
                                 (or (not (assoc id (plist-get emacs-ade--snapshot :sessions)))
                                     (equal session (cdr (assoc id (plist-get emacs-ade--snapshot :sessions)))))
                                 (cdr (assoc id (plist-get emacs-ade--snapshot :drafts))))))
            (emacs-harness-chat-draft buf text))
          buf))))

(defun emacs-ade--pick-chat ()
  "Choose a saved chat by project and name."
  (emacs-ade--ready)
  (unless emacs-ade--catalog (user-error "No saved chats"))
  (let ((items (cl-loop for (id . data) in emacs-ade--catalog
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
    (when emacs-ade--snapshot
      (setf (plist-get emacs-ade--snapshot :open)
            (remove id (plist-get emacs-ade--snapshot :open))
            (plist-get emacs-ade--snapshot :sessions)
            (assoc-delete-all id (plist-get emacs-ade--snapshot :sessions))
            (plist-get emacs-ade--snapshot :drafts)
            (assoc-delete-all id (plist-get emacs-ade--snapshot :drafts))))
    (dolist (entry emacs-ade--spaces)
      (setcdr entry (remove id (cdr entry))))
    (setq emacs-ade--catalog (assoc-delete-all id emacs-ade--catalog)
          emacs-ade--groups
          (delq nil (mapcar (lambda (pair)
                              (when-let* ((ids (remove id (cdr pair))))
                                (cons (car pair) ids)))
                            emacs-ade--groups)))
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
  (when (or (not (assoc name emacs-ade--groups))
            (yes-or-no-p (format "Replace members of %s? " name)))
    (setf (alist-get name emacs-ade--groups nil nil #'equal)
          (mapcar #'emacs-ade--manage emacs-ade--marks))
    (setq emacs-ade--active-group name)
    (emacs-ade--save)))

(defun emacs-ade--choose-group ()
  "Select an existing named group."
  (emacs-ade--ready)
  (unless emacs-ade--groups (user-error "No saved groups"))
  (completing-read "Group: " emacs-ade--groups nil t nil nil
                   (car (assoc emacs-ade--active-group emacs-ade--groups))))

(defun emacs-ade-load-group (name)
  "Resume the members of NAME and show their shared local feed."
  (interactive (list (emacs-ade--choose-group)))
  (unless (derived-mode-p 'emacs-ade-sidebar-mode) (emacs-ade))
  (emacs-ade--ready)
  (let ((ids (cdr (assoc name emacs-ade--groups))) members missing)
    (unless ids (user-error "Unknown group"))
    (when (and emacs-ade--space (cl-set-difference ids (emacs-ade--members) :test #'equal))
      (user-error "Switch to All before opening a group outside this workspace"))
    (dolist (id ids)
      (condition-case err (push (emacs-ade--reopen id) members)
        (error (push (error-message-string err) missing))))
    (setq emacs-ade--marks (nreverse members) emacs-ade--group t
          emacs-ade--active-group name)
    (emacs-ade--save)
    (when (derived-mode-p 'emacs-ade-sidebar-mode) (emacs-ade-refresh))
    (when missing (message "Unavailable members: %s" (string-join missing ", ")))))

(defun emacs-ade-delete-group (name)
  "Delete group NAME, retaining chats and their histories."
  (interactive (list (emacs-ade--choose-group)))
  (emacs-ade--ready)
  (when (yes-or-no-p (format "Delete group %s? " name))
    (setq emacs-ade--groups (assoc-delete-all name emacs-ade--groups))
    (when (equal name emacs-ade--active-group) (setq emacs-ade--active-group nil))
    (emacs-ade--save)))

(defvar-local emacs-ade--recipients nil "Frozen buffer and session identities for this draft.")

(defun emacs-ade--recipient (buf)
  "Return an exact, currently idle recipient for BUF."
  (unless (and (buffer-live-p buf) (memq buf emacs-ade--buffers)
               (with-current-buffer buf
                 (and (derived-mode-p 'emacs-harness-chat-mode)
                      (or emacs-ade--id (emacs-harness-chat-standard-p))
                      (emacs-harness-chat-available-p))))
    (user-error "%s unavailable, busy or has attachments" (or (buffer-name buf) "Chat")))
  (list buf (emacs-harness-chat-id buf)))

(defvar-local emacs-ade--addresses nil "Frozen aliases matching recipient numbers.")
(defvar-local emacs-ade--addressed nil "Require explicit addressing in this draft.")
(defvar-local emacs-ade--deliveries nil "Recipient identities and delivery receipts.")
(defvar-local emacs-ade--sent-tick nil "Revision submitted for this draft.")
(defvar-local emacs-ade--draft-header nil "Original recipient header.")

(defun emacs-ade--destinations (text)
  "Return (TARGETS . BODY) for the leading addresses of TEXT."
  (if (not emacs-ade--addressed) (cons emacs-ade--recipients text)
    (let ((case-fold-search nil) targets all)
      (while (string-match "\\`@\\([^ \t\n]+\\)\\(?:[ \t\n]+\\|\\'\\)" text)
        (let ((token (match-string 1 text)))
          (setq text (substring text (match-end 0)))
          (cond
           ((equal token "all") (setq all t))
           ((string-match-p "\\`[1-9][0-9]*\\'" token)
            (let ((n (string-to-number token)))
              (unless (<= n (length emacs-ade--recipients)) (user-error "Unknown recipient @%s" token))
              (cl-pushnew (nth (1- n) emacs-ade--recipients) targets)))
           (t
            (unless (= 1 (cl-count token emacs-ade--addresses :test #'equal))
              (user-error "Unknown or ambiguous @%s.  Use C-c C-t" token))
            (cl-pushnew (nth (cl-position token emacs-ade--addresses :test #'equal)
                             emacs-ade--recipients) targets)))))
      (when (and all targets) (user-error "Use @all on its own"))
      (unless (or all targets) (user-error "Start with @1, @2 or @all"))
      (cons (if all emacs-ade--recipients (nreverse targets)) text))))

(defun emacs-ade-address ()
  "Insert a numbered recipient from the complete list."
  (interactive)
  (unless emacs-ade--addressed (user-error "This is a fixed group draft"))
  (let* ((choices (cl-loop for (buf _) in emacs-ade--recipients for i from 1
                           collect (cons (format "@%d  %s" i (or (buffer-name buf) "closed")) i)))
         (choice (completing-read "Add recipient: " choices nil t)))
    (let ((address (format "@%d " (or (cdr (assoc choice choices))
                                      (user-error "Pick a recipient"))))
          (pos (point)))
      (goto-char (point-min))
      (insert address)
      (goto-char (+ pos (length address))))))

(defun emacs-ade--outcome (target)
  "Return the current state of TARGET for this draft."
  (when-let* ((receipt (cdr (assoc target emacs-ade--deliveries))))
    (emacs-harness-delivery-state receipt)))

(defun emacs-ade--outbox-rows ()
  "Summarize in-memory drafts without displaying message bodies."
  (cl-loop for buf in (buffer-list)
           when (and (eq (buffer-local-value 'major-mode buf) 'emacs-ade-compose-mode)
                     (or (buffer-local-value 'emacs-ade--recipients buf)
                         (and (local-variable-p 'emacs-ade-checkpoint--copy buf)
                              (buffer-local-value 'emacs-ade-checkpoint--copy buf))))
           collect
           (with-current-buffer buf
             (let* ((states (mapcar (lambda (pair) (emacs-harness-delivery-state (cdr pair)))
                                    emacs-ade--deliveries))
                    (pending (cl-count 'pending states))
                    (check (- (length states) pending (cl-count 'done states))))
               (list buf
                     (vector (cond ((> check 0) (format "%d to check" check))
                                   ((> pending 0) (format "%d pending" pending))
                                   ((bound-and-true-p emacs-ade-checkpoint--copy) "Copy only")
                                   (t "Draft"))
                             (buffer-name)
                             (mapconcat (lambda (pair) (or (buffer-name (car pair)) "Closed"))
                                        (or (mapcar #'car emacs-ade--deliveries)
                                            emacs-ade--recipients) ", ")))))))

(defun emacs-ade-outbox ()
  "Browse pending group deliveries and hidden drafts in this editor."
  (interactive)
  (emacs-harness-table-open
   "ADE outbox" [("State" 14 t) ("Draft" 28 t) ("Recipients" 0 nil)]
   #'emacs-ade--outbox-rows
   '(("RET" "Open draft" pop-to-buffer)
     ("s" "Delivery status" emacs-ade--inspect-delivery))))

(defun emacs-ade--inspect-delivery (draft)
  "Inspect the delivery attempts for DRAFT."
  (with-current-buffer draft (emacs-ade-delivery-status)))


(defun emacs-ade-delivery-status ()
  "Show each recipient's current delivery outcome."
  (interactive)
  (unless emacs-ade--deliveries (user-error "No submission yet"))
  (let ((entries emacs-ade--deliveries))
    (emacs-harness-table-open
   "ADE delivery" [("Outcome" 12 nil) ("Chat" 25 nil) ("Details" 0 nil)]
   (lambda ()
     (cl-loop for (target . receipt) in entries
              collect
              (list target (vector
                            (symbol-name (emacs-harness-delivery-state receipt))
                            (or (buffer-name (car target)) "Closed chat")
                            (replace-regexp-in-string
                             "[\r\n]+" " "
                             (or (emacs-harness-delivery-reason receipt) ""))))))
   '(("RET" "Visit" emacs-ade-visit-recipient)))))

(defun emacs-ade-visit-recipient (target)
  "Visit the original chat for TARGET if still available."
  (unless (and (buffer-live-p (car target))
               (equal (cadr target) (emacs-harness-chat-id (car target))))
    (user-error "Conversation closed or changed"))
  (pop-to-buffer (car target)))

(defun emacs-ade--delivery-update (draft)
  "Update DRAFT without selecting it or deleting later edits."
  (when (buffer-live-p draft)
    (with-current-buffer draft
      (let* ((states (mapcar (lambda (entry) (emacs-harness-delivery-state (cdr entry)))
                             emacs-ade--deliveries))
             (count (length states))
             (done (cl-count 'done states))
             (pending (cl-count 'pending states))
             (check (- count done pending)))
        (setq header-line-format
              (format " %d/%d done · %d pending · %d to check · C-c C-s status"
                      done count pending check))
        (emacs-ade-checkpoint-schedule)
        (emacs-harness-review-changed)
        (emacs-harness-table-update "ADE delivery")
        (force-mode-line-update)
        (when (and (> count 0) (= done count))
          (setq emacs-ade--deliveries nil header-line-format emacs-ade--draft-header)
          (when (= emacs-ade--sent-tick (buffer-chars-modified-tick))
            (set-buffer-modified-p nil)
            (if (or (get-buffer-window draft t)
                    (emacs-harness-table-visible-p "ADE delivery"))
                (progn (erase-buffer) (set-buffer-modified-p nil))
              (kill-buffer draft))))))))

(defun emacs-ade-send ()
  "Confirm submission.  Keep the draft until every recipient finishes."
  (interactive)
  (let* ((parsed (emacs-ade--destinations
                  (string-trim (buffer-substring-no-properties (point-min) (point-max)))))
         (text (cdr parsed))
         (targets (seq-remove (lambda (target)
                                (memq (emacs-ade--outcome target) '(done pending)))
                              (car parsed)))
         (draft (current-buffer))
         (tick (buffer-chars-modified-tick))
         (uncertain (seq-some (lambda (target) (eq (emacs-ade--outcome target) 'unknown)) targets)))
    (when (string-blank-p text) (user-error "Empty message"))
    (unless targets (user-error "No remaining recipients"))
    (when (and emacs-ade--deliveries
               (not (equal (mapcar #'car emacs-ade--deliveries) (car parsed))))
      (user-error "Recipients changed.  Start a separate draft for a different group"))
    (cl-labels ((check (target)
                  (unless (equal target (emacs-ade--recipient (car target)))
                    (user-error "Destination changed.  Reopen this draft"))))
      (mapc #'check targets)
      (when (yes-or-no-p
             (format "%sSend to %s? "
                     (if uncertain "Delivery unknown. This may repeat work. " "")
                     (mapconcat (lambda (target) (buffer-name (car target))) targets ", ")))
        (unless (= tick (buffer-chars-modified-tick)) (user-error "Draft changed.  Review again"))
        (mapc #'check targets)
        (unless emacs-ade--deliveries
          (setq emacs-ade--draft-header header-line-format
                emacs-ade--deliveries
                (mapcar (lambda (target) (cons target (emacs-harness-delivery-create)))
                        (car parsed))))
        (setq emacs-ade--sent-tick tick)
        (dolist (target targets)
          (let ((receipt
                 (condition-case err
                     (progn
                       (check target)
                       (emacs-harness-chat-submit (car target) text))
                   (error (emacs-harness-delivery-finish
                           (emacs-harness-delivery-create) 'failed (error-message-string err))))))
            (setcdr (assoc target emacs-ade--deliveries) receipt)))
        (let ((problem (seq-some (lambda (target)
                                   (memq (emacs-ade--outcome target) '(failed cancelled unknown)))
                                 targets)))
          (unless problem (quit-window nil (selected-window)))
          (dolist (entry (buffer-local-value 'emacs-ade--deliveries draft))
            (let ((receipt (cdr entry)))
              (when (and (member (car entry) targets)
                         (eq (emacs-harness-delivery-state receipt) 'pending))
                (emacs-harness-delivery-watch
                 receipt (lambda (_) (emacs-ade--delivery-update draft))))))
          (emacs-ade--delivery-update draft)
          (when problem (message "Delivery incomplete. Draft retained · C-c C-s status")))))))

(defvar emacs-ade-compose-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'emacs-ade-send)
    (define-key map (kbd "C-c C-k") #'quit-window)
    map)
  "Keys for group drafts.")

(define-key emacs-ade-compose-mode-map (kbd "C-c C-s") #'emacs-ade-delivery-status)
(define-key emacs-ade-compose-mode-map (kbd "C-c C-t") #'emacs-ade-address)
(define-key emacs-ade-compose-mode-map (kbd "C-c ?") #'emacs-harness-ui-choose)

(defun emacs-ade--delivery-reviews ()
  "Expose unsuccessful group deliveries for inspection."
  (cl-loop for (target . receipt) in emacs-ade--deliveries
           for state = (emacs-harness-delivery-state receipt)
           when (memq state '(failed cancelled unknown))
           collect (emacs-harness-review-item
                    :id (list emacs-ade--sent-tick target state) :kind 'delivery
                    :title (format "%s · %s" (or (buffer-name (car target)) "Closed") state)
                    :detail (emacs-harness-delivery-reason receipt)
                    :visit (lambda () (message "C-c C-s to inspect delivery outcomes")))))

(define-derived-mode emacs-ade-compose-mode text-mode "Group draft"
  "Prepare a message for explicit, confirmed recipients."
  (require 'emacs-ade-checkpoint)
  (emacs-ade-checkpoint-watch)
  (emacs-harness-review-register #'emacs-ade--delivery-reviews)
  (setq-local mode-line-format
              '(:eval (emacs-harness-ui-hints
                       (max 1 (- (window-body-width) 3)) "C-c ?"
                       (append '("C-c C-c confirm" "C-c C-k hide")
                               (when emacs-ade--addressed '("C-c C-t address")))))
              emacs-harness-ui-actions
              (lambda ()
                (append (when emacs-ade--deliveries '(("Delivery status" . emacs-ade-delivery-status)))
                        (when emacs-ade--addressed '(("Add recipient" . emacs-ade-address)))
                        (when (and emacs-ade--recipients (not (string-blank-p (buffer-string))))
                          '(("Confirm and send to group" . emacs-ade-send)))
                        '(("Hide draft" . quit-window)))))
  (visual-line-mode 1))

(defun emacs-ade-compose ()
  "Write to the marked chats in a dedicated draft."
  (interactive)
  (unless emacs-ade--marks (user-error "Mark recipients with m"))
  (let* ((targets (mapcar #'emacs-ade--recipient emacs-ade--marks))
         (names (mapconcat (lambda (target) (buffer-name (car target))) targets ", "))
         (name (format "*ADE draft: %s*" names))
         (buf (get-buffer-create name)))
    (with-current-buffer buf
      (unless (derived-mode-p 'emacs-ade-compose-mode) (emacs-ade-compose-mode))
      (when (and emacs-ade--recipients (not (equal emacs-ade--recipients targets)))
        (user-error "A draft for different sessions is still open"))
      (setq emacs-ade--recipients targets)
      (unless emacs-ade--deliveries
        (setq-local header-line-format
                    (emacs-harness-ui-format (concat " C-c ? actions · C-c C-c send · C-c C-k hide · " names)))))
    (pop-to-buffer buf)))

(defun emacs-ade-save-workspace (&optional automatic)
  "Save layout and drafts.  AUTOMATIC preserves explicitly pinned layouts."
  (interactive)
  (emacs-ade--ready)
  (require 'emacs-ade-checkpoint)
  (setq emacs-ade--snapshot (emacs-ade-checkpoint-capture))
  (let ((key (or emacs-ade--space :all)))
    (unless (and automatic (plist-get (cdr (assoc key emacs-ade--layouts)) :pinned))
      (setf (alist-get key emacs-ade--layouts nil nil #'equal)
            (plist-put (emacs-ade-checkpoint-layout) :pinned (not automatic)))))
  (emacs-ade--save))

(defun emacs-ade--on-exit ()
  "Save managed views before Harness drains its file queue."
  (when (and (featurep 'emacs-ade) emacs-ade-state-file (equal emacs-ade--loaded emacs-ade-state-file)
             (or (and emacs-ade-save-drafts (emacs-ade--outbox-rows))
                 (cl-some (lambda (buf) (and (buffer-live-p buf)
                                             (buffer-local-value 'emacs-ade--id buf)))
                          emacs-ade--buffers)))
    (unless (bound-and-true-p emacs-ade--restoring) (emacs-ade-save-workspace t))))

(defvar emacs-ade--restoring nil "Token identifying the current restore.")

(defun emacs-ade--restore-queue (ids token origin)
  "Restore IDS for TOKEN, observing the selection in ORIGIN."
  (when (eq token emacs-ade--restoring)
    (if ids
        (progn
          (condition-case err (emacs-ade--reopen (car ids))
            (error (message "Skipping unavailable conversation: %s" (error-message-string err))))
          (run-at-time 0.05 nil #'emacs-ade--restore-queue (cdr ids) token origin))
      (setq emacs-ade--restoring nil)
      (emacs-ade-checkpoint-restore origin))))

;;;###autoload
(defun emacs-ade-restore-workspace ()
  "Reopen the saved project chats without sending a prompt.
Use this command on startup only if opening agents is desired."
  (interactive)
  (require 'emacs-ade)
  (emacs-ade--restore-from (cons (selected-window) (window-buffer))))

(defun emacs-ade--restore-from (origin)
  "Restore from ORIGIN after the asynchronous state read."
  (emacs-ade--load)
  (if (consp emacs-ade--loaded)
      (push (lambda () (emacs-ade--restore-from origin)) emacs-ade--after-load)
    (emacs-ade--ready)
    (let ((ids (if emacs-ade--space (emacs-ade--members)
                 (or (plist-get emacs-ade--snapshot :open)
                     (reverse (mapcar #'car emacs-ade--catalog))))))
      (when (and emacs-ade--space (null ids)) (user-error "Workspace has no chats"))
      (unless (or ids (and emacs-ade-save-drafts (plist-get emacs-ade--snapshot :compositions)))
        (user-error "No saved conversations"))
      (setq emacs-ade--restoring (list 'restore))
      (emacs-ade--restore-queue ids emacs-ade--restoring origin))))

(add-hook 'kill-emacs-hook #'emacs-ade--on-exit)

(provide 'emacs-ade-state)
;;; emacs-ade-state.el ends here
