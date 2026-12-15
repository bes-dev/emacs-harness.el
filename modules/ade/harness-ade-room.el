;;; harness-ade-room.el --- Addressable conversation rooms -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A room is a local view of the existing event feed.  Only confirmed
;; messages can leave a draft.  Neither replay nor refresh sends anything.
;;; Code:

(require 'harness-ade-outbox)
(require 'harness-ade-history)
(require 'harness-ui)
(declare-function harness-ade--visit "harness-ade" (item))
(declare-function harness-ade--item "harness-ade" ())
(declare-function harness-ade--directory "harness-ade" ())
(declare-function harness-ade--enter-main "harness-ade" ())

(defvar harness-ade-room--views nil "Live room buffers.")
(defvar-local harness-ade-room--entries nil "Displayed events in chronological order.")
(defvar-local harness-ade-room--compact nil "Use one-line excerpts.")
(defvar-local harness-ade-room--filter nil "Optional solo member.")
(defvar-local harness-ade-room--draft nil "The room's private editor.")

(defun harness-ade-room--member (member)
  "Return the stable address of MEMBER in this room."
  (format "@%d %s" (1+ (cl-position member harness-ade--marks))
          (harness-ade-display-name member)))

(defun harness-ade-room--event ()
  "Return the event at point."
  (get-text-property (point) 'ade-event))

(defun harness-ade-room--render (event)
  "Insert EVENT with its sender, body and provenance."
  (let ((start (point)))
    (insert (propertize (harness-ade-room--member (car event)) 'face 'font-lock-keyword-face)
            (propertize (concat "   " (nth 1 event) "   " (or (nth 5 event) "")) 'face 'shadow)
            "\n" (if harness-ade-room--compact (nth 2 event) (or (nth 4 event) (nth 2 event)))
            "\n\n")
    (put-text-property start (point) 'ade-event event)))

(defun harness-ade-room-refresh (&optional force)
  "Add incoming messages while preserving the reader's position.
With FORCE, rebuild labels and excerpts."
  (interactive (list t))
  (let* ((events (reverse
                  (seq-filter (lambda (ev)
                                (and (memq (car ev) harness-ade--marks)
                                     (or (not harness-ade-room--filter)
                                         (eq (car ev) harness-ade-room--filter))))
                              harness-ade--feed)))
         (old harness-ade-room--entries)
         (focus (harness-ade-room--event))
         (at (and focus (text-property-any (point-min) (point-max) 'ade-event focus)))
         (offset (and at (- (point) at)))
         (follow (or (not old) (eobp)))
         (inhibit-read-only t))
    (unless (and (not force) (equal events old))
      (if (and (not force) old (eq (car old) (car events))
               (equal old (seq-take events (length old))))
          (save-excursion
            (goto-char (point-max))
            (mapc #'harness-ade-room--render (nthcdr (length old) events)))
        (erase-buffer)
        (if events (mapc #'harness-ade-room--render events)
          (insert "No messages yet.  Press w to write.\n")))
      (setq harness-ade-room--entries events)
      (let ((start (and focus (text-property-any (point-min) (point-max) 'ade-event focus))))
        (cond (follow (goto-char (point-max)))
              (start (goto-char (min (+ start offset)
                                     (1- (next-single-property-change start 'ade-event nil (point-max))))))
              (t (goto-char (point-min)))))
      (set-buffer-modified-p nil))
    (setq header-line-format
          (harness-ui-format
           (concat " Room   " (mapconcat #'harness-ade-room--member harness-ade--marks "    ")
                   (when harness-ade-room--filter
                     (concat "   ·   only " (harness-ade-display-name harness-ade-room--filter))))))))

(defun harness-ade-room-notify ()
  "Schedule at most one update per visible room."
  (dolist (room harness-ade-room--views)
    (harness-ui-refresh-view room #'harness-ade-room-refresh 'harness-ade-room-mode)))

(defun harness-ade-room--forget ()
  "Unregister the current room."
  (setq harness-ade-room--views (delq (current-buffer) harness-ade-room--views)))

(defun harness-ade-room-next (&optional backwards)
  "Move to the next message, or the previous one with BACKWARDS."
  (interactive)
  (let* ((event (harness-ade-room--event))
         (i (cl-position event harness-ade-room--entries))
         (target (if i (nth (if backwards (max 0 (1- i)) (1+ i)) harness-ade-room--entries)
                   (car (last harness-ade-room--entries)))))
    (if target (goto-char (text-property-any (point-min) (point-max) 'ade-event target))
      (goto-char (point-max)))))

(defun harness-ade-room-previous ()
  "Read the preceding message."
  (interactive)
  (harness-ade-room-next t))

(defun harness-ade-room-visit ()
  "Visit the original message in its conversation."
  (interactive)
  (let ((ev (or (harness-ade-room--event) (user-error "Select a message"))))
    (harness-ade--visit (list 'feed (car ev) ev))))

(defun harness-ade-room-compact ()
  "Toggle compact excerpts."
  (interactive)
  (setq harness-ade-room--compact (not harness-ade-room--compact))
  (harness-ade-room-refresh t))

(defun harness-ade-room-filter ()
  "Show only the selected sender or return to all members."
  (interactive)
  (setq harness-ade-room--filter
        (unless harness-ade-room--filter
          (or (car (harness-ade-room--event)) (user-error "Select a message"))))
  (harness-ade-room-refresh t))

(defun harness-ade-room-write (&optional reply)
  "Edit a separate draft below the conversation, optionally quoting REPLY."
  (interactive)
  (let* ((members harness-ade--marks)
         (names (mapconcat #'harness-ade-room--member members "   "))
         (draft (if (buffer-live-p harness-ade-room--draft) harness-ade-room--draft
                  (setq harness-ade-room--draft
                        (or (cl-find-if
                             (lambda (buf)
                               (with-current-buffer buf
                                 (and (derived-mode-p 'harness-ade-compose-mode)
                                      harness-ade--addressed
                                      (equal members (mapcar #'car harness-ade--recipients)))))
                             (buffer-list))
                            (generate-new-buffer "*ADE message*"))))))
    (with-current-buffer draft
      (unless (derived-mode-p 'harness-ade-compose-mode)
        (harness-ade-compose-mode)
        (setq harness-ade--recipients (mapcar (lambda (buf)
                                              (list buf (and (buffer-live-p buf)
                                                             (harness-chat-id buf))))
                                            members)
              harness-ade--addresses (mapcar (lambda (buf)
                                                (and (buffer-live-p buf)
                                                     (buffer-local-value 'harness-ade--alias buf)))
                                              members)
              harness-ade--addressed t
              header-line-format (harness-ui-format (concat " @all or " names))))
      (when reply
        (unless (zerop (buffer-size)) (user-error "Draft exists.  Press w to resume it"))
        (insert (format "@%d " (1+ (cl-position (car reply) members)))
                (replace-regexp-in-string "^" "> " (or (nth 4 reply) (nth 2 reply))) "\n\n")))
    (harness-ui-compose-window draft)))

(defun harness-ade-room-reply ()
  "Address and quote the selected sender without submitting."
  (interactive)
  (harness-ade-room-write (or (harness-ade-room--event) (user-error "Select a message"))))

(defun harness-ade-room-history ()
  "Browse earlier messages for these members without opening any agent."
  (interactive)
  (harness-ade-history harness-ade--marks))

(defvar harness-ade-room-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (harness-ui-list-keys map #'harness-ade-room-next #'harness-ade-room-previous)
    (dolist (pair '(("RET" . harness-ade-room-visit) ("r" . harness-ade-room-reply)
                    ("w" . harness-ade-room-write) ("TAB" . harness-ade-room-compact)
                    ("f" . harness-ade-room-filter) ("g" . harness-ade-room-refresh)
                    ("/" . isearch-forward) ("s" . isearch-forward)
                    ("C-c C-j" . harness-ade-room-write)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Read-only room commands.")

(define-key harness-ade-room-mode-map "h" #'harness-ade-room-history)

(define-derived-mode harness-ade-room-mode special-mode "Room"
  "Read a merged conversation.  Use w to open its addressed composer."
  (visual-line-mode 1)
  (setq-local harness-ui-target #'harness-ade-room--event
              harness-ui-actions
              (lambda ()
                (append (when (harness-ade-room--event)
                          '(("Visit original" . harness-ade-room-visit)
                            ("Reply to sender" . harness-ade-room-reply)))
                        '(("Message history" . harness-ade-room-history) ("Write to members" . harness-ade-room-write)
                          ("Filter sender" . harness-ade-room-filter)
                          ("Toggle excerpts" . harness-ade-room-compact)
                          ("Search" . isearch-forward) ("Close" . quit-window))))
              mode-line-format
              (harness-ui-bar
               '(("?" "actions" harness-ui-choose) ("w" "write" harness-ade-room-write)
                 ("r" "reply" harness-ade-room-reply) ("RET" "source" harness-ade-room-visit)
                 ("TAB" "compact" harness-ade-room-compact) ("q" "back" quit-window))))
  (add-hook 'kill-buffer-hook #'harness-ade-room--forget nil t)
  (add-hook 'change-major-mode-hook #'harness-ade-room--forget nil t))

(defun harness-ade-room ()
  "Open marked chats or this project's live chats in the main window."
  (interactive)
  (let* ((dir (harness-ade--directory))
         (members (or harness-ade--marks
                      (when-let* ((sidebar (get-buffer harness-ade--name)))
                        (buffer-local-value 'harness-ade--marks sidebar))
                      (cl-remove-if-not
                       (lambda (buf)
                         (and (buffer-live-p buf)
                              (with-current-buffer buf
                                (and (derived-mode-p 'harness-chat-mode)
                                     (not harness-ade--archived) (equal dir default-directory)))))
                       (harness-ade--visible))))
         (room (cl-find-if (lambda (buf)
                             (and (buffer-live-p buf)
                                  (equal members (buffer-local-value 'harness-ade--marks buf))))
                           harness-ade-room--views)))
    (unless members (user-error "No chats here.  Mark conversations with m"))
    (unless room
      (setq room (generate-new-buffer "*ADE room*"))
      (with-current-buffer room
        (harness-ade-room-mode)
        (setq harness-ade--marks (copy-sequence members) default-directory dir)
        (push room harness-ade-room--views)))
    (harness-ade--enter-main)
    (select-window (harness-ui-main-window))
    (pop-to-buffer-same-window room)
    (harness-ade-room-refresh t)))

(provide 'harness-ade-room)
;;; harness-ade-room.el ends here
