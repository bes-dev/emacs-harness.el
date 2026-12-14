;;; emacs-ade-room.el --- Addressable conversation rooms -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; A room is a local view of the existing event feed.  Only confirmed
;; messages can leave a draft.  Neither replay nor refresh sends anything.
;;; Code:

(require 'emacs-ade-state)
(require 'emacs-ade-history)
(require 'emacs-harness-ui)
(defvar emacs-ade--feed)
(defvar emacs-ade--buffers)
(defvar emacs-ade--name)
(declare-function emacs-ade--visit "emacs-ade" (item))
(declare-function emacs-ade--item "emacs-ade" ())
(declare-function emacs-ade--directory "emacs-ade" ())
(declare-function emacs-ade--enter-main "emacs-ade" ())

(defvar emacs-ade-room--views nil "Live room buffers.")
(defvar-local emacs-ade-room--entries nil "Displayed events in chronological order.")
(defvar-local emacs-ade-room--compact nil "Use one-line excerpts.")
(defvar-local emacs-ade-room--filter nil "Optional solo member.")
(defvar-local emacs-ade-room--draft nil "The room's private editor.")

(defun emacs-ade-room--name (member)
  "Return the display label of MEMBER."
  (if (buffer-live-p member)
      (or (buffer-local-value 'emacs-ade--alias member) (buffer-name member))
    "closed"))

(defun emacs-ade-room--member (member)
  "Return the stable address of MEMBER in this room."
  (format "@%d %s" (1+ (cl-position member emacs-ade--marks))
          (emacs-ade-room--name member)))

(defun emacs-ade-room--event ()
  "Return the event at point."
  (get-text-property (point) 'ade-event))

(defun emacs-ade-room--render (event)
  "Insert EVENT with its sender, body and provenance."
  (let ((start (point)))
    (insert (propertize (emacs-ade-room--member (car event)) 'face 'font-lock-keyword-face)
            (propertize (concat "   " (nth 1 event) "   " (or (nth 5 event) "")) 'face 'shadow)
            "\n" (if emacs-ade-room--compact (nth 2 event) (or (nth 4 event) (nth 2 event)))
            "\n\n")
    (put-text-property start (point) 'ade-event event)))

(defun emacs-ade-room-refresh (&optional force)
  "Add incoming messages while preserving the reader's position.
With FORCE, rebuild labels and excerpts."
  (interactive (list t))
  (let* ((events (reverse
                  (seq-filter (lambda (ev)
                                (and (memq (car ev) emacs-ade--marks)
                                     (or (not emacs-ade-room--filter)
                                         (eq (car ev) emacs-ade-room--filter))))
                              emacs-ade--feed)))
         (old emacs-ade-room--entries)
         (focus (emacs-ade-room--event))
         (at (and focus (text-property-any (point-min) (point-max) 'ade-event focus)))
         (offset (and at (- (point) at)))
         (follow (or (not old) (eobp)))
         (inhibit-read-only t))
    (unless (and (not force) (equal events old))
      (if (and (not force) old (eq (car old) (car events))
               (equal old (seq-take events (length old))))
          (save-excursion
            (goto-char (point-max))
            (mapc #'emacs-ade-room--render (nthcdr (length old) events)))
        (erase-buffer)
        (if events (mapc #'emacs-ade-room--render events)
          (insert "No messages yet.  Press w to write.\n")))
      (setq emacs-ade-room--entries events)
      (let ((start (and focus (text-property-any (point-min) (point-max) 'ade-event focus))))
        (cond (follow (goto-char (point-max)))
              (start (goto-char (min (+ start offset)
                                     (1- (next-single-property-change start 'ade-event nil (point-max))))))
              (t (goto-char (point-min)))))
      (set-buffer-modified-p nil))
    (setq header-line-format
          (emacs-harness-ui-format
           (concat " Room   " (mapconcat #'emacs-ade-room--member emacs-ade--marks "    ")
                   (when emacs-ade-room--filter
                     (concat "   ·   only " (emacs-ade-room--name emacs-ade-room--filter))))))))

(defun emacs-ade-room--update ()
  "Refresh a visible room outside active reading operations."
  (when (and (derived-mode-p 'emacs-ade-room-mode) (get-buffer-window (current-buffer) t))
    (if (or (use-region-p) (bound-and-true-p isearch-mode) (active-minibuffer-window))
        (add-hook 'post-command-hook #'emacs-ade-room--update nil t)
      (remove-hook 'post-command-hook #'emacs-ade-room--update t)
      (emacs-ade-room-refresh))))

(defun emacs-ade-room-notify ()
  "Schedule at most one update per visible room."
  (dolist (room emacs-ade-room--views)
    (when (and (buffer-live-p room) (get-buffer-window room t))
      (with-current-buffer room
        (emacs-harness-ui-request-refresh #'emacs-ade-room--update 0.1)))))

(defun emacs-ade-room--forget ()
  "Unregister the current room."
  (setq emacs-ade-room--views (delq (current-buffer) emacs-ade-room--views)))

(defun emacs-ade-room-next (&optional backwards)
  "Move to the next message, or the previous one with BACKWARDS."
  (interactive)
  (let* ((event (emacs-ade-room--event))
         (i (cl-position event emacs-ade-room--entries))
         (target (if i (nth (if backwards (max 0 (1- i)) (1+ i)) emacs-ade-room--entries)
                   (car (last emacs-ade-room--entries)))))
    (if target (goto-char (text-property-any (point-min) (point-max) 'ade-event target))
      (goto-char (point-max)))))

(defun emacs-ade-room-previous ()
  "Read the preceding message."
  (interactive)
  (emacs-ade-room-next t))

(defun emacs-ade-room-visit ()
  "Visit the original message in its conversation."
  (interactive)
  (let ((ev (or (emacs-ade-room--event) (user-error "Select a message"))))
    (emacs-ade--visit (list 'feed (car ev) ev))))

(defun emacs-ade-room-compact ()
  "Toggle compact excerpts."
  (interactive)
  (setq emacs-ade-room--compact (not emacs-ade-room--compact))
  (emacs-ade-room-refresh t))

(defun emacs-ade-room-filter ()
  "Show only the selected sender or return to all members."
  (interactive)
  (setq emacs-ade-room--filter
        (unless emacs-ade-room--filter
          (or (car (emacs-ade-room--event)) (user-error "Select a message"))))
  (emacs-ade-room-refresh t))

(defun emacs-ade-room-write (&optional reply)
  "Edit a separate draft below the conversation, optionally quoting REPLY."
  (interactive)
  (let* ((members emacs-ade--marks)
         (names (mapconcat #'emacs-ade-room--member members "   "))
         (draft (if (buffer-live-p emacs-ade-room--draft) emacs-ade-room--draft
                  (setq emacs-ade-room--draft
                        (or (cl-find-if
                             (lambda (buf)
                               (with-current-buffer buf
                                 (and (derived-mode-p 'emacs-ade-compose-mode)
                                      emacs-ade--addressed
                                      (equal members (mapcar #'car emacs-ade--recipients)))))
                             (buffer-list))
                            (generate-new-buffer "*ADE message*"))))))
    (with-current-buffer draft
      (unless (derived-mode-p 'emacs-ade-compose-mode)
        (emacs-ade-compose-mode)
        (setq emacs-ade--recipients (mapcar (lambda (buf)
                                              (list buf (and (buffer-live-p buf)
                                                             (emacs-harness-chat-id buf))))
                                            members)
              emacs-ade--addresses (mapcar (lambda (buf)
                                                (and (buffer-live-p buf)
                                                     (buffer-local-value 'emacs-ade--alias buf)))
                                              members)
              emacs-ade--addressed t
              header-line-format (emacs-harness-ui-format (concat " @all or " names))))
      (when reply
        (unless (zerop (buffer-size)) (user-error "Draft exists.  Press w to resume it"))
        (insert (format "@%d " (1+ (cl-position (car reply) members)))
                (replace-regexp-in-string "^" "> " (or (nth 4 reply) (nth 2 reply))) "\n\n")))
    (emacs-harness-ui-compose-window draft)))

(defun emacs-ade-room-reply ()
  "Address and quote the selected sender without submitting."
  (interactive)
  (emacs-ade-room-write (or (emacs-ade-room--event) (user-error "Select a message"))))

(defun emacs-ade-room-history ()
  "Browse earlier messages for these members without opening any agent."
  (interactive)
  (emacs-ade-history emacs-ade--marks))

(defvar emacs-ade-room-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (emacs-harness-ui-list-keys map #'emacs-ade-room-next #'emacs-ade-room-previous)
    (dolist (pair '(("h" . emacs-ade-room-history) ("RET" . emacs-ade-room-visit) ("r" . emacs-ade-room-reply)
                    ("w" . emacs-ade-room-write) ("TAB" . emacs-ade-room-compact)
                    ("f" . emacs-ade-room-filter) ("g" . emacs-ade-room-refresh)
                    ("/" . isearch-forward) ("s" . isearch-forward)
                    ("C-c C-j" . emacs-ade-room-write)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Read-only room commands.")

(define-key emacs-ade-room-mode-map "h" #'emacs-ade-room-history)

(define-derived-mode emacs-ade-room-mode special-mode "Room"
  "Read a merged conversation.  Use w to open its addressed composer."
  (visual-line-mode 1)
  (setq-local emacs-harness-ui-target #'emacs-ade-room--event
              emacs-harness-ui-actions
              (lambda ()
                (append (when (emacs-ade-room--event)
                          '(("Visit original" . emacs-ade-room-visit)
                            ("Reply to sender" . emacs-ade-room-reply)))
                        '(("Message history" . emacs-ade-room-history) ("Write to members" . emacs-ade-room-write)
                          ("Filter sender" . emacs-ade-room-filter)
                          ("Toggle excerpts" . emacs-ade-room-compact)
                          ("Search" . isearch-forward) ("Close" . quit-window))))
              mode-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose) ("w" "write" emacs-ade-room-write)
                 ("r" "reply" emacs-ade-room-reply) ("RET" "source" emacs-ade-room-visit)
                 ("TAB" "compact" emacs-ade-room-compact) ("q" "back" quit-window))))
  (add-hook 'kill-buffer-hook #'emacs-ade-room--forget nil t)
  (add-hook 'change-major-mode-hook #'emacs-ade-room--forget nil t))

(defun emacs-ade-room ()
  "Open marked chats or this project's live chats in the main window."
  (interactive)
  (let* ((dir (emacs-ade--directory))
         (members (or emacs-ade--marks
                      (when-let* ((sidebar (get-buffer emacs-ade--name)))
                        (buffer-local-value 'emacs-ade--marks sidebar))
                      (cl-remove-if-not
                       (lambda (buf)
                         (and (buffer-live-p buf)
                              (with-current-buffer buf
                                (and (derived-mode-p 'emacs-harness-chat-mode)
                                     (not emacs-ade--archived) (equal dir default-directory)))))
                       (emacs-ade--visible))))
         (room (cl-find-if (lambda (buf)
                             (and (buffer-live-p buf)
                                  (equal members (buffer-local-value 'emacs-ade--marks buf))))
                           emacs-ade-room--views)))
    (unless members (user-error "No chats here.  Mark conversations with m"))
    (unless room
      (setq room (generate-new-buffer "*ADE room*"))
      (with-current-buffer room
        (emacs-ade-room-mode)
        (setq emacs-ade--marks (copy-sequence members) default-directory dir)
        (push room emacs-ade-room--views)))
    (emacs-ade--enter-main)
    (select-window (emacs-harness-ui-main-window))
    (pop-to-buffer-same-window room)
    (emacs-ade-room-refresh t)))

(provide 'emacs-ade-room)
;;; emacs-ade-room.el ends here
