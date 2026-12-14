;;; emacs-ade-checkpoint.el --- Recover workspace layout and local drafts -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Capture only managed conversations.  An interrupted broadcast can
;; have external effects, so its recovery buffer is never sendable.
;;; Code:

(require 'emacs-ade-state)
(require 'emacs-harness-composer)
(defvar emacs-ade-files--changes)
(defvar emacs-ade--name)
(defvar emacs-ade--buffers)
(defvar emacs-ade-room--views)
(defvar emacs-ade-room--draft)
(declare-function emacs-ade-files-show "emacs-ade-files" (directory modified))
(declare-function emacs-ade-room "emacs-ade-room" ())
(declare-function emacs-ade--notify "emacs-ade" ())
(declare-function emacs-ade "emacs-ade" ())

(defvar emacs-ade-checkpoint--timer nil "Bounded checkpoint timer.")
(defvar emacs-ade-checkpoint--recovered nil "Whether saved group drafts are loaded.")
(defvar-local emacs-ade-checkpoint--key nil "Stable draft identity.")
(defvar-local emacs-ade-checkpoint--targets nil "Managed recipients before a chat closed.")
(defvar-local emacs-ade-checkpoint--copy nil "Original recovery record for a text-only draft.")

(defun emacs-ade-checkpoint-schedule (&rest _)
  "Arrange one checkpoint after a burst of draft activity."
  (when (and emacs-ade-save-drafts emacs-ade-state-file
             (equal emacs-ade--loaded emacs-ade-state-file)
             (not emacs-ade--restoring) (not emacs-ade-checkpoint--timer))
    (let ((file emacs-ade-state-file))
      (setq emacs-ade-checkpoint--timer
            (run-at-time
             1 nil
             (lambda ()
               (setq emacs-ade-checkpoint--timer nil)
               (when (and (equal file emacs-ade-state-file)
                          (equal file emacs-ade--loaded) (not emacs-ade--restoring))
                 (emacs-ade-save-workspace t))))))))

(defun emacs-ade-checkpoint-watch ()
  "Watch the current managed chat or group editor for local edits."
  (if (derived-mode-p 'emacs-ade-compose-mode)
      (add-hook 'after-change-functions #'emacs-ade-checkpoint-schedule nil t)
    (add-hook 'emacs-harness-chat-draft-change-hook #'emacs-ade-checkpoint-schedule nil t))
  (add-hook 'kill-buffer-hook #'emacs-ade-checkpoint-schedule nil t))

(defun emacs-ade-checkpoint--members (members)
  "Resolve MEMBERS to persistent managed identities."
  (delq nil (mapcar (lambda (buf) (and (buffer-live-p buf) (buffer-local-value 'emacs-ade--id buf)))
                    members)))

(defun emacs-ade-checkpoint--group ()
  "Snapshot the current group editor as plain data."
  (when (and (derived-mode-p 'emacs-ade-compose-mode) (> (buffer-size) 0))
    (let ((targets
           (cl-loop for (buf sid) in emacs-ade--recipients
                    collect (list (and (buffer-live-p buf) (buffer-local-value 'emacs-ade--id buf)) sid))))
      (if (and targets (cl-every #'car targets))
          (setq emacs-ade-checkpoint--targets targets)
        (setq targets emacs-ade-checkpoint--targets))
      (when (or emacs-ade-checkpoint--copy (and targets (cl-every #'car targets)))
        (unless emacs-ade-checkpoint--key
          (setq emacs-ade-checkpoint--key (secure-hash 'sha256 (format "%s/%s" (current-time) (random)))))
        (list :key emacs-ade-checkpoint--key :text (buffer-substring-no-properties (point-min) (point-max))
              :targets (or targets (plist-get emacs-ade-checkpoint--copy :targets))
              :addressed emacs-ade--addressed :aliases emacs-ade--addresses
              :copy (and (or emacs-ade-checkpoint--copy emacs-ade--deliveries) t))))))

(defun emacs-ade-checkpoint-capture ()
  "Return a workspace snapshot without processes, tools or attachments."
  (let* ((current (window-buffer (selected-window)))
         (focus (or (buffer-local-value 'emacs-harness-composer-owner current) current))
         (side (get-buffer emacs-ade--name))
         (panel (get-buffer-window "*ADE project*"))
         (room (and (eq (buffer-local-value 'major-mode current) 'emacs-ade-room-mode)
                    (emacs-ade-checkpoint--members (buffer-local-value 'emacs-ade--marks current))))
         (drafts (and emacs-ade-save-drafts (copy-tree (plist-get emacs-ade--snapshot :drafts))))
         (sessions (and emacs-ade-save-drafts (copy-tree (plist-get emacs-ade--snapshot :sessions))))
         (groups (and emacs-ade-save-drafts (not emacs-ade-checkpoint--recovered)
                      (copy-tree (plist-get emacs-ade--snapshot :compositions))))
         ids)
    (dolist (buf emacs-ade--buffers)
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (when emacs-ade--id
            (push emacs-ade--id ids)
            (when emacs-ade-save-drafts
              (let ((text (emacs-harness-chat-input-text)))
                (setq drafts (assoc-delete-all emacs-ade--id drafts)
                      sessions (assoc-delete-all emacs-ade--id sessions))
                (unless (string-empty-p text)
                  (push (cons emacs-ade--id text) drafts)
                  (push (cons emacs-ade--id (emacs-harness-chat-id)) sessions))))))))
    (when emacs-ade-save-drafts
      (dolist (buf (buffer-list))
        (when (eq (buffer-local-value 'major-mode buf) 'emacs-ade-compose-mode)
          (when-let* ((record (with-current-buffer buf (emacs-ade-checkpoint--group))))
            (push record groups)))))
    (list :space emacs-ade--space :open (nreverse ids) :focus (buffer-local-value 'emacs-ade--id focus)
          :docked (not (eq focus current)) :drafts drafts :sessions sessions
          :compositions groups :room room
          :sidebar (and side (get-buffer-window side) t)
          :marks (and side (emacs-ade-checkpoint--members
                            (buffer-local-value 'emacs-ade--marks side)))
          :feed (and side (buffer-local-value 'emacs-ade--group side))
          :panel (when panel
                   (with-current-buffer (window-buffer panel)
                     (list default-directory emacs-ade-files--changes))))))

(defun emacs-ade-checkpoint--restore-draft (record)
  "Recover RECORD only into an empty new buffer, never submit it."
  (let* ((key (plist-get record :key))
         (targets (cl-loop for (id sid) in (plist-get record :targets)
                           collect (list (emacs-ade--live id) sid)))
         (copy (or (plist-get record :copy) (null targets)
                   (cl-some (lambda (pair) (or (not (buffer-live-p (car pair))) (not (cadr pair))
                                               (not (equal (cadr pair) (emacs-harness-chat-id (car pair))))))
                            targets))))
    (unless (cl-find-if (lambda (buf) (equal key (buffer-local-value 'emacs-ade-checkpoint--key buf)))
                        (buffer-list))
      (let ((draft (generate-new-buffer "*Recovered ADE draft*")))
        (with-current-buffer draft
          (emacs-ade-compose-mode)
          (setq emacs-ade-checkpoint--key key
                emacs-ade-checkpoint--targets (plist-get record :targets)
                emacs-ade-checkpoint--copy (and copy record)
                emacs-ade--addressed (and (not copy) (plist-get record :addressed))
                emacs-ade--addresses (plist-get record :aliases)
                emacs-ade--recipients (unless copy targets)
                header-line-format
                (if copy " Recovered text only · check prior delivery before reusing"
                  (emacs-harness-ui-format
                   (concat " Recovered · "
                           (mapconcat (lambda (pair) (buffer-name (car pair))) targets ", ")))))
          (insert (plist-get record :text))
          (set-buffer-modified-p nil))
        (when (and (not copy) (plist-get record :addressed))
          (dolist (room emacs-ade-room--views)
            (when (and (buffer-live-p room)
                       (equal (buffer-local-value 'emacs-ade--marks room) (mapcar #'car targets)))
              (with-current-buffer room
                (unless (buffer-live-p emacs-ade-room--draft) (setq emacs-ade-room--draft draft))))))))))

(defun emacs-ade-checkpoint-restore (origin)
  "Restore workspace views only if ORIGIN still owns the selection."
  (let* ((snapshot (or (cdr (assoc (or emacs-ade--space :all) emacs-ade--layouts))
                       emacs-ade--snapshot))
         (focus (emacs-ade--live (plist-get snapshot :focus)))
         (room (plist-get snapshot :room))
         (ids (if (plist-member snapshot :marks) (plist-get snapshot :marks) (cdr (assoc emacs-ade--active-group emacs-ade--groups))))
         (panel (plist-get snapshot :panel)))
    (when (and (equal emacs-ade--space (plist-get snapshot :space))
               (eq (selected-window) (car origin)) (eq (window-buffer) (cdr origin))
               (not (active-minibuffer-window)))
      (select-window (emacs-harness-ui-main-window))
      (when (and focus (memq focus (emacs-ade--visible))) (pop-to-buffer-same-window focus))
      (dolist (pair (list (cons emacs-ade--name (plist-get snapshot :sidebar))
                          (cons "*ADE project*" panel)))
        (when-let* ((win (get-buffer-window (car pair)))
                    ((window-parameter win 'window-side))
                    ((not (cdr pair))))
          (quit-window nil win)))
      (when (plist-get snapshot :sidebar)
        (save-selected-window (emacs-ade)))
      (when (and panel (not (file-remote-p (car panel))) (file-directory-p (car panel))
                 (>= (window-body-width) 100))
        (save-selected-window (emacs-ade-files-show (car panel) (cadr panel))))
      (when (get-buffer emacs-ade--name)
        (with-current-buffer emacs-ade--name
          (setq emacs-ade--marks (cl-remove-if-not (lambda (buf) (memq buf (emacs-ade--visible)))
                                                        (mapcar #'emacs-ade--live ids))
                emacs-ade--group (and emacs-ade--marks (plist-get snapshot :feed)))
          (emacs-ade--notify)))
      (when (and room (cl-every (lambda (id) (memq (emacs-ade--live id) (emacs-ade--visible))) room))
        (let ((emacs-ade--marks (mapcar #'emacs-ade--live room))) (emacs-ade-room)))
      (when (and focus (eq focus (current-buffer)) (plist-get snapshot :docked))
        (let ((emacs-harness-chat-input-style 'auto)) (emacs-harness-chat-focus))))
    (when (and emacs-ade-save-drafts (not emacs-ade-checkpoint--recovered))
      (dolist (record (plist-get emacs-ade--snapshot :compositions))
        (emacs-ade-checkpoint--restore-draft record))
      (setq emacs-ade-checkpoint--recovered t))))

(dolist (buf (buffer-list))
  (with-current-buffer buf
    (when (or emacs-ade--id (derived-mode-p 'emacs-ade-compose-mode))
      (emacs-ade-checkpoint-watch))))

(provide 'emacs-ade-checkpoint)
;;; emacs-ade-checkpoint.el ends here
