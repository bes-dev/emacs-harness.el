;;; harness-ade-checkpoint.el --- Recover workspace layout and local drafts -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Capture only managed conversations.  An interrupted broadcast can
;; have external effects, so its recovery buffer is never sendable.
;;; Code:

(require 'harness-ade-room)
(require 'harness-ade-files)
(declare-function harness-ade "harness-ade" ())

(defvar harness-ade-checkpoint--timer nil "Bounded checkpoint timer.")
(defvar-local harness-ade-checkpoint--key nil "Stable draft identity.")
(defvar-local harness-ade-checkpoint--targets nil "Managed recipients before a chat closed.")

(defun harness-ade-checkpoint-schedule (&rest _)
  "Arrange one checkpoint after a burst of draft activity."
  (when (and (featurep 'harness-ade) harness-ade-save-drafts harness-ade-state-file
             (equal harness-ade--loaded harness-ade-state-file)
             (not harness-ade--restoring) (not harness-ade-checkpoint--timer))
    (let ((file harness-ade-state-file))
      (setq harness-ade-checkpoint--timer
            (run-at-time
             1 nil
             (lambda ()
               (setq harness-ade-checkpoint--timer nil)
               (when (and (equal file harness-ade-state-file)
                          (equal file harness-ade--loaded) (not harness-ade--restoring))
                 (harness-ade-save-workspace t))))))))

(defun harness-ade-checkpoint-watch ()
  "Watch the current managed chat or group editor for local edits."
  (if (derived-mode-p 'harness-ade-compose-mode)
      (add-hook 'after-change-functions #'harness-ade-checkpoint-schedule nil t)
    (add-hook 'harness-chat-draft-change-hook #'harness-ade-checkpoint-schedule nil t))
  (add-hook 'kill-buffer-hook #'harness-ade-checkpoint-schedule nil t))

(defun harness-ade-checkpoint--members (members)
  "Resolve MEMBERS to persistent managed identities."
  (delq nil (mapcar (lambda (buf) (and (buffer-live-p buf) (buffer-local-value 'harness-ade--id buf)))
                    members)))

(defun harness-ade-checkpoint--group ()
  "Snapshot the current group editor as plain data."
  (when (and (derived-mode-p 'harness-ade-compose-mode) (> (buffer-size) 0))
    (let ((targets
           (cl-loop for (buf sid) in harness-ade--recipients
                    collect (list (and (buffer-live-p buf) (buffer-local-value 'harness-ade--id buf)) sid))))
      (if (and targets (cl-every #'car targets))
          (setq harness-ade-checkpoint--targets targets)
        (setq targets harness-ade-checkpoint--targets))
      (when (or harness-ade-checkpoint--copy (and targets (cl-every #'car targets)))
        (unless harness-ade-checkpoint--key
          (setq harness-ade-checkpoint--key (secure-hash 'sha256 (format "%s/%s" (current-time) (random)))))
        (list :key harness-ade-checkpoint--key :text (buffer-substring-no-properties (point-min) (point-max))
              :targets (or targets (plist-get harness-ade-checkpoint--copy :targets))
              :addressed harness-ade--addressed :aliases harness-ade--addresses
              :copy (and (or harness-ade-checkpoint--copy harness-ade--deliveries) t))))))

(defun harness-ade-checkpoint-layout ()
  "Capture only window and selection state for the current workspace."
  (let* ((current (window-buffer (selected-window)))
         (side (get-buffer harness-ade--name))
         (panel (get-buffer-window "*ADE project*"))
         (room (and (eq (buffer-local-value 'major-mode current) 'harness-ade-room-mode)
                    (harness-ade-checkpoint--members (buffer-local-value 'harness-ade--marks current)))))
    (list :space (harness-ade--field :space) :focus (buffer-local-value 'harness-ade--id current)
          :room room
          :sidebar (and side (get-buffer-window side) t)
          :marks (and side (harness-ade-checkpoint--members
                            (buffer-local-value 'harness-ade--marks side)))
          :feed (and side (buffer-local-value 'harness-ade--group side))
          :panel (when panel
                   (with-current-buffer (window-buffer panel)
                     (list default-directory harness-ade-files--changes))))))

(defun harness-ade-checkpoint-capture ()
  "Capture the open set and one current copy of each retained draft."
  (let ((drafts (and harness-ade-save-drafts (copy-tree (plist-get (harness-ade--field :snapshot) :drafts))))
         (sessions (and harness-ade-save-drafts (copy-tree (plist-get (harness-ade--field :snapshot) :sessions))))
         (groups (and harness-ade-save-drafts harness-ade--pending-drafts))
         ids)
    (dolist (buf harness-ade--buffers)
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (when harness-ade--id
            (push harness-ade--id ids)
            (when harness-ade-save-drafts
              (let ((text (harness-chat-input-text)))
                (setq drafts (assoc-delete-all harness-ade--id drafts)
                      sessions (assoc-delete-all harness-ade--id sessions))
                (unless (string-empty-p text)
                  (push (cons harness-ade--id text) drafts)
                  (push (cons harness-ade--id (harness-chat-id)) sessions))))))))
    (when harness-ade-save-drafts
      (dolist (buf (buffer-list))
        (when (eq (buffer-local-value 'major-mode buf) 'harness-ade-compose-mode)
          (when-let* ((record (with-current-buffer buf (harness-ade-checkpoint--group))))
            (push record groups)))))
    (list :open (nreverse ids) :drafts drafts :sessions sessions :compositions groups)))

(defun harness-ade-checkpoint--restore-draft (record)
  "Recover RECORD only into an empty new buffer, never submit it."
  (let* ((key (plist-get record :key))
         (targets (cl-loop for (id sid) in (plist-get record :targets)
                           collect (list (harness-ade--live id) sid)))
         (copy (or (plist-get record :copy) (null targets)
                   (cl-some (lambda (pair) (or (not (buffer-live-p (car pair))) (not (cadr pair))
                                               (not (equal (cadr pair) (harness-chat-id (car pair))))))
                            targets))))
    (unless (cl-find-if (lambda (buf) (equal key (buffer-local-value 'harness-ade-checkpoint--key buf)))
                        (buffer-list))
      (let ((draft (generate-new-buffer "*Recovered ADE draft*")))
        (with-current-buffer draft
          (harness-ade-compose-mode)
          (setq harness-ade-checkpoint--key key
                harness-ade-checkpoint--targets (plist-get record :targets)
                harness-ade-checkpoint--copy (and copy record)
                harness-ade--addressed (and (not copy) (plist-get record :addressed))
                harness-ade--addresses (plist-get record :aliases)
                harness-ade--recipients (unless copy targets)
                header-line-format
                (if copy " Recovered text only · check prior delivery before reusing"
                  (harness-ui-format
                   (concat " Recovered · "
                           (mapconcat (lambda (pair) (buffer-name (car pair))) targets ", ")))))
          (insert (plist-get record :text))
          (set-buffer-modified-p nil))
        (when (and (not copy) (plist-get record :addressed))
          (dolist (room harness-ade-room--views)
            (when (and (buffer-live-p room)
                       (equal (buffer-local-value 'harness-ade--marks room) (mapcar #'car targets)))
              (with-current-buffer room
                (unless (buffer-live-p harness-ade-room--draft) (setq harness-ade-room--draft draft))))))))))

(defun harness-ade-checkpoint-restore (origin)
  "Restore workspace views only if ORIGIN still owns the selection."
  (let* ((snapshot (or (cdr (assoc (or (harness-ade--field :space) :all) (harness-ade--field :layouts)))
                       (harness-ade--field :snapshot)))
         (focus (harness-ade--live (plist-get snapshot :focus)))
         (room (plist-get snapshot :room))
         (ids (if (plist-member snapshot :marks) (plist-get snapshot :marks) (cdr (assoc (harness-ade--field :selected) (harness-ade--field :groups)))))
         (panel (plist-get snapshot :panel)))
    (when (and (equal (harness-ade--field :space) (plist-get snapshot :space))
               (eq (selected-window) (car origin)) (eq (window-buffer) (cdr origin))
               (not (active-minibuffer-window)))
      (select-window (harness-ui-main-window))
      (when (and focus (memq focus (harness-ade--visible))) (pop-to-buffer-same-window focus))
      (dolist (pair (list (cons harness-ade--name (plist-get snapshot :sidebar))
                          (cons "*ADE project*" panel)))
        (when-let* ((win (get-buffer-window (car pair)))
                    ((window-parameter win 'window-side))
                    ((not (cdr pair))))
          (quit-window nil win)))
      (when (plist-get snapshot :sidebar)
        (save-selected-window (harness-ade)))
      (when (and panel (not (file-remote-p (car panel))) (file-directory-p (car panel))
                 (>= (window-body-width) 100))
        (save-selected-window (harness-ade-files-show (car panel) (cadr panel))))
      (when (get-buffer harness-ade--name)
        (with-current-buffer harness-ade--name
          (setq harness-ade--marks (cl-remove-if-not (lambda (buf) (memq buf (harness-ade--visible)))
                                                        (mapcar #'harness-ade--live ids))
                harness-ade--group (and harness-ade--marks (plist-get snapshot :feed)))
          (run-hooks 'harness-ade-state-change-hook)))
      (when (and room (cl-every (lambda (id) (memq (harness-ade--live id) (harness-ade--visible))) room))
        (let ((harness-ade--marks (mapcar #'harness-ade--live room))) (harness-ade-room))))
    (when harness-ade-save-drafts
      (dolist (record harness-ade--pending-drafts)
        (harness-ade-checkpoint--restore-draft record))
      (setq harness-ade--pending-drafts nil))))

(defun harness-ade-save-workspace (&optional automatic)
  "Save layout and drafts.  AUTOMATIC preserves explicitly pinned layouts."
  (interactive)
  (harness-ade--ready)
  (setf (harness-ade--field :snapshot) (harness-ade-checkpoint-capture))
  (let ((key (or (harness-ade--field :space) :all)))
    (unless (and automatic (plist-get (cdr (assoc key (harness-ade--field :layouts))) :pinned))
      (setf (alist-get key (harness-ade--field :layouts) nil nil #'equal)
            (plist-put (harness-ade-checkpoint-layout) :pinned (not automatic)))))
  (harness-ade--save))

(defun harness-ade--on-exit ()
  "Save managed views before Harness drains its file queue."
  (when (and (featurep 'harness-ade) harness-ade-state-file (equal harness-ade--loaded harness-ade-state-file)
             (or (and harness-ade-save-drafts (harness-ade--outbox-rows))
                 (cl-some (lambda (buf) (and (buffer-live-p buf)
                                             (buffer-local-value 'harness-ade--id buf)))
                          harness-ade--buffers)))
    (unless (bound-and-true-p harness-ade--restoring) (harness-ade-save-workspace t))))

(defun harness-ade--restore-queue (ids token origin)
  "Restore IDS for TOKEN, observing the selection in ORIGIN."
  (when (eq token harness-ade--restoring)
    (if ids
        (progn
          (condition-case err (harness-ade--reopen (car ids))
            (error (message "Skipping unavailable conversation: %s" (error-message-string err))))
          (run-at-time 0.05 nil #'harness-ade--restore-queue (cdr ids) token origin))
      (setq harness-ade--restoring nil)
      (harness-ade-checkpoint-restore origin))))

(defun harness-ade--restore-from (origin)
  "Restore from ORIGIN after the asynchronous state read."
  (harness-ade--load)
  (if (consp harness-ade--loaded)
      (push (lambda () (harness-ade--restore-from origin)) harness-ade--after-load)
    (harness-ade--ready)
    (let ((ids (if (harness-ade--field :space) (harness-ade--members)
                 (or (plist-get (harness-ade--field :snapshot) :open)
                     (reverse (mapcar #'car (harness-ade--field :chats)))))))
      (when (and (harness-ade--field :space) (null ids)) (user-error "Workspace has no chats"))
      (unless (or ids (and harness-ade-save-drafts (plist-get (harness-ade--field :snapshot) :compositions)))
        (user-error "No saved conversations"))
      (setq harness-ade--restoring (list 'restore))
      (harness-ade--restore-queue ids harness-ade--restoring origin))))

(provide 'harness-ade-checkpoint)
;;; harness-ade-checkpoint.el ends here
