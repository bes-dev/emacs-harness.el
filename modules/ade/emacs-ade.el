;;; emacs-ade.el --- Live conversations and attention queue -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT
;; Author: Sergei Belousov
;; Version: 0.1.0
;; Package-Requires: ((emacs "28.1") (emacs-harness "0.2.0"))

;;; Commentary:
;; Keep the sidebar independent of the protocol and the project filesystem.
;; Modules publish state changes, not individual tokens.  Stable identities
;; are live buffer objects, never titles or row numbers.

;;; Code:

(require 'cl-lib)
(require 'pulse)
(require 'subr-x)
(require 'emacs-harness)
(require 'emacs-harness-ui)
(require 'emacs-harness-chat)
(require 'emacs-ade-state)
(require 'emacs-ade-worktrees)
(require 'emacs-ade-files)
(require 'emacs-ade-room)
(require 'emacs-ade-history)
(require 'emacs-ade-spaces)
(require 'emacs-ade-review)
(require 'emacs-ade-checkpoint)

;;;###autoload
(defun emacs-ade-restore-workspace ()
  "Reopen the saved project chats without sending a prompt.
Use this command on startup only if opening agents is desired."
  (interactive)
  (emacs-ade--restore-from (cons (selected-window) (window-buffer))))
(defvar-local emacs-ade--state nil "Current state of this view.")
(defvar-local emacs-ade--summary "" "Latest one-line activity.")
(defvar-local emacs-ade--since nil "Time attention first became necessary.")
(defvar-local emacs-ade--unread 0 "Unseen completions.")
(defvar-local emacs-ade--rows nil "Rendered targets in display order.")

(defvar-local emacs-ade--snooze nil "Timer for suspended attention.")
(defvar emacs-ade--indicator "" "Cached attention count.")

(defun emacs-ade--notify ()
  "Schedule at most one update for the visible sidebar."
  (emacs-ade-room-notify)
  (emacs-ade-review-notify)
  (let ((count (cl-count-if #'emacs-ade--waiting-p (emacs-ade--visible))))
    (setq emacs-ade--indicator
          (if (zerop count) "" (format " Agents[%d]" count)))
    (force-mode-line-update t))
  (emacs-harness-ui-refresh-view (get-buffer emacs-ade--name) #'emacs-ade-refresh 'emacs-ade-sidebar-mode))

(defun emacs-ade-forget ()
  "Remove this conversation and all its excerpts."
  (when emacs-ade--snooze (cancel-timer emacs-ade--snooze) (setq emacs-ade--snooze nil))
  (let ((buf (current-buffer)))
    (setq emacs-ade--buffers (delq buf emacs-ade--buffers)
          emacs-ade--feed
          (cl-delete buf emacs-ade--feed :key #'car)
          emacs-ade--since nil emacs-ade--unread 0)
    (emacs-ade--notify)))

(defun emacs-ade--short (text)
  "Keep a bounded plain preview of TEXT."
  (string-trim (replace-regexp-in-string
                "[[:cntrl:]]+" " "
                (substring-no-properties text 0 (min 240 (length text))))))

(defun emacs-ade-report (state text &optional author position)
  "Publish STATE and TEXT from this buffer without opening a window.
If AUTHOR is given, keep a short group feed entry at POSITION.
The states waiting and failed request attention.  Done and review
also request it unless this view is already being read."
  (let ((buf (current-buffer)))
    (unless (memq buf emacs-ade--buffers)
      (setq emacs-ade--buffers
            (nconc emacs-ade--buffers (list buf)))
      (add-hook 'kill-buffer-hook #'emacs-ade-forget nil t)
      (add-hook 'change-major-mode-hook #'emacs-ade-forget nil t))
    (setq emacs-ade--state state
          emacs-ade--summary (emacs-ade--short text))
    (when author
      (emacs-ade-history-record state text author)
      (push (list buf author emacs-ade--summary
                  (and position (copy-marker position))
                  (if (> (length text) 4096)
                      (concat (substring-no-properties text 0 4096) "…")
                    (substring-no-properties text))
                  (format-time-string "%H:%M"))
            emacs-ade--feed)
      (when (nthcdr 200 emacs-ade--feed)
        (setcdr (nthcdr 199 emacs-ade--feed) nil)))
    (when (eq state 'stopped)
      (setq emacs-ade--since nil emacs-ade--unread 0))
    (when (or (memq state '(waiting failed review))
              (and (eq state 'done)
                   (or (not (eq buf (window-buffer (selected-window))))
                       (and position (< (window-point) position)))))
      (unless emacs-ade--since
        (setq emacs-ade--since (float-time)))
      (when (eq state 'done) (cl-incf emacs-ade--unread)))
    (emacs-ade--notify)))

(defun emacs-ade-read ()
  "Acknowledge this view without dismissing a pending question."
  (when (and emacs-ade--since (not emacs-harness-answer-function))
    (setq emacs-ade--since nil emacs-ade--unread 0)
    (emacs-ade--notify)))

(defun emacs-ade--waiting-p (buf)
  "Return the start time of pending attention for BUF."
  (and (buffer-live-p buf) (not (buffer-local-value 'emacs-ade--snooze buf))
       (buffer-local-value 'emacs-ade--since buf)))

(defun emacs-ade--waiting ()
  "Return live views needing attention, oldest first."
  (cl-sort (seq-filter #'emacs-ade--waiting-p (emacs-ade--visible))
           #'< :key #'emacs-ade--waiting-p))

(defun emacs-ade--item ()
  "Return the target at point, including its identity within this view."
  (get-text-property (point) 'harness-item))

(defun emacs-ade--target (item &optional project)
  "Resolve ITEM to its buffer, allowing a folded PROJECT if requested."
  (let ((buf (nth 1 item)))
    (unless (and (or project (not (eq (car item) 'folded)))
                 (buffer-live-p buf) (memq buf emacs-ade--buffers)
                 (or (not (eq (car item) 'feed))
                     (memq (nth 2 item) emacs-ade--feed)))
      (user-error "Select a live conversation"))
    buf))

(defvar-local emacs-ade--archive-open nil "Whether archived chats are visible.")
(defcustom emacs-ade-keep-sidebar t
  "Keep a side window visible while visiting chats on wide displays."
  :type 'boolean :group 'emacs-ade)

(defun emacs-ade--enter-main ()
  "Move from the sidebar to the normal working area."
  (when (derived-mode-p 'emacs-ade-sidebar-mode)
    (if (and emacs-ade-keep-sidebar (eq (window-parameter (selected-window) 'window-side) 'left))
        (select-window (emacs-harness-ui-main-window))
      (quit-window))))

(defun emacs-ade--directory ()
  "Return the current project directory."
  (let ((item (emacs-ade--item)))
    (if item (buffer-local-value 'default-directory (emacs-ade--target item t))
      default-directory)))

(defun emacs-ade-files ()
  "Inspect files for the selected project."
  (interactive)
  (emacs-ade-files-show (emacs-ade--directory) nil))

(defun emacs-ade-changes ()
  "Inspect local Git status for the selected project."
  (interactive)
  (emacs-ade-files-show (emacs-ade--directory) t))

(defun emacs-ade--toggle-project (key)
  "Toggle KEY for the selected project."
  (emacs-ade--ready)
  (unless (emacs-ade--item) (user-error "Select a project first"))
  (let* ((dir (emacs-ade--directory)) (dirs (plist-get (emacs-ade--field :preferences) key)))
    (setf (emacs-ade--field :preferences)
          (plist-put (emacs-ade--field :preferences) key
                     (if (member dir dirs) (remove dir dirs) (cons dir dirs)))))
  (emacs-ade--save)
  (emacs-ade-refresh))

(defun emacs-ade-pin ()
  "Toggle pinning this project above the others."
  (interactive)
  (emacs-ade--toggle-project :pinned))

(defun emacs-ade-fold ()
  "Collapse or expand the project under point."
  (interactive)
  (emacs-ade--toggle-project :folded))

(defun emacs-ade--update-label (buf)
  "Update the saved display metadata for BUF if managed."
  (with-current-buffer buf
    (when-let* ((entry (assoc emacs-ade--id (emacs-ade--field :chats))))
      (setcdr entry (plist-put (cdr entry) :archived emacs-ade--archived))
      (setcdr entry (plist-put (cdr entry) :alias emacs-ade--alias))
      (emacs-ade--save)))
  (emacs-ade-refresh))

(defun emacs-ade-rename (name)
  "Label this conversation NAME in the workspace.  Use an empty label to reset it."
  (interactive "sWorkspace label: ")
  (emacs-ade--ready)
  (let ((buf (emacs-ade--target (emacs-ade--item))))
    (with-current-buffer buf
      (setq emacs-ade--alias (unless (string-blank-p name) (emacs-ade--short name))))
    (emacs-ade--update-label buf)))

(defun emacs-ade-archive ()
  "Archive or restore this conversation without killing its buffer."
  (interactive)
  (emacs-ade--ready)
  (let ((buf (emacs-ade--target (emacs-ade--item))))
    (with-current-buffer buf
      (setq emacs-ade--archived (not emacs-ade--archived)))
    (when (buffer-local-value 'emacs-ade--archived buf)
      (setq emacs-ade--marks (delq buf emacs-ade--marks)))
    (emacs-ade--update-label buf)))

(defun emacs-ade-archive-view ()
  "Toggle the live archive shelf."
  (interactive)
  (setq emacs-ade--archive-open (not emacs-ade--archive-open)
        emacs-ade--group nil)
  (emacs-ade-refresh)
  (when emacs-ade--archive-open
    (when-let* ((row (cl-find 'archived emacs-ade--rows :key #'cadr)))
      (goto-char (car row)))))

(defun emacs-ade-snooze (minutes)
  "Snooze attention for MINUTES or wake an already snoozed conversation."
  (interactive (list (if current-prefix-arg (prefix-numeric-value current-prefix-arg) 10)))
  (let ((buf (emacs-ade--target (emacs-ade--item))))
    (with-current-buffer buf
      (if emacs-ade--snooze
          (progn (cancel-timer emacs-ade--snooze) (setq emacs-ade--snooze nil))
        (setq emacs-ade--snooze
              (run-at-time (* 60 (max 1 minutes)) nil
                           (lambda ()
                             (when (buffer-live-p buf)
                               (with-current-buffer buf
                                 (setq emacs-ade--snooze nil)
                                 (emacs-ade--notify))))))))
    (emacs-ade--notify)
    (emacs-ade-refresh)))

(defun emacs-ade-project-feed ()
  "Mark the live chats in this directory and open their shared feed."
  (interactive)
  (let* ((dir (emacs-ade--directory))
         (members (cl-remove-if-not
                   (lambda (buf)
                     (and (buffer-live-p buf)
                          (with-current-buffer buf
                            (and (derived-mode-p 'emacs-harness-chat-mode)
                                 (not emacs-ade--archived) (equal default-directory dir)))))
                   (emacs-ade--visible))))
    (unless members (user-error "No live chats for this project"))
    (setq emacs-ade--marks members emacs-ade--group t)
    (emacs-ade-refresh)))

(defun emacs-ade-group-number ()
  "Open a numbered group from the sidebar's group strip."
  (interactive)
  (emacs-ade--ready)
  (unless (emacs-ade--field :groups) (user-error "No groups saved yet"))
  (let* ((names (seq-take (mapcar #'car (emacs-ade--field :groups)) 9))
         (key (read-char-choice
               (concat (mapconcat #'identity
                                  (cl-loop for name in names for i from 1
                                           collect (format "%d %s" i name)) " · ") " ")
               (number-sequence ?1 (+ ?0 (length names))))))
    (emacs-ade-load-group (nth (- key ?1) names))))


(defun emacs-ade--visit (item)
  "Visit ITEM, restoring the ordinary work area when leaving a sidebar."
  (let* ((buf (emacs-ade--target item))
         (marker (nth 3 (nth 2 item))))
    (emacs-ade--enter-main)
    (if (window-live-p (get-buffer-window buf))
        (select-window (get-buffer-window buf))
      (when (window-parameter (selected-window) 'window-side)
        (select-window (emacs-harness-ui-main-window)))
      (pop-to-buffer-same-window buf))
    (when (and marker (eq (marker-buffer marker) buf))
      (goto-char marker))
    (unless marker (emacs-ade-read))))

(defun emacs-ade-open ()
  "Visit the selected conversation or excerpt."
  (interactive)
  (if (eq (car (emacs-ade--item)) 'folded)
      (emacs-ade-fold)
    (let ((item (emacs-ade--item)))
      (emacs-ade--visit item)
      (when (and (eq (car item) 'live) (derived-mode-p 'emacs-harness-chat-mode))
        (emacs-harness-chat-focus)))))

;;;###autoload
(defun emacs-ade-next-attention ()
  "Visit the longest waiting conversation without opening a picker."
  (interactive)
  (let* ((waiting (emacs-ade--waiting))
         (buf (or (cl-find-if-not (lambda (b) (eq b (current-buffer))) waiting)
                  (car waiting))))
    (unless buf (user-error "No conversations need attention"))
    (emacs-ade--visit (list 'needs buf))))

(defun emacs-ade--label (buf)
  "Return the state and identity of BUF."
  (with-current-buffer buf
    (format "%s%s  %s"
            (if emacs-harness-answer-function "Waiting"
              (capitalize (symbol-name emacs-ade--state)))
            (if (> emacs-ade--unread 0)
                (format " +%d" emacs-ade--unread) "")
            (concat (if emacs-ade--snooze "z " "")
                    (emacs-ade-display-name buf)))))

(defun emacs-ade--row (kind buf &optional event number)
  "Render a KIND row for BUF with optional EVENT and shortcut NUMBER."
  (let ((start (point)) (item (list kind buf event)))
    (insert (if (and number (< number 9)) (format "%d" (1+ number)) " ")
            (if (memq buf emacs-ade--marks) "* " "  ")
            (propertize (emacs-ade--label buf)
                        'face (if (eq kind 'needs) 'warning 'bold)) "\n")
    (unless (eq kind 'needs)
      (insert (propertize
               (concat "    " (if event (concat (nth 1 event) " · " (nth 2 event))
                                (buffer-local-value 'emacs-ade--summary buf)))
               'face 'shadow) "\n"))
    (add-text-properties start (point) (list 'harness-item item))
    (push (cons start item) emacs-ade--rows)))

(defun emacs-ade-refresh ()
  "Rebuild visible summaries, retaining the selected identity."
  (interactive)
  (unless (derived-mode-p 'emacs-ade-sidebar-mode) (user-error "Open the sidebar first"))
  (let* ((item (emacs-ade--item))
         (top (get-text-property (min (window-start (get-buffer-window (current-buffer)))
                                      (point-max)) 'harness-item))
         (live (cl-remove-if-not #'buffer-live-p (emacs-ade--visible)))
         (shortcuts (seq-take live 9))
         (waiting (emacs-ade--waiting))
         (inhibit-read-only t))
    (setq emacs-ade--marks
          (cl-remove-if-not (lambda (buf) (memq buf live)) emacs-ade--marks)
          emacs-ade--rows nil)
    (erase-buffer)
    (when (emacs-ade--field :space)
      (insert (propertize (concat " Workspace · " (emacs-ade--field :space) "  Z switch\n") 'face 'bold)))
    (when emacs-ade--state-error (insert (propertize emacs-ade--state-error 'face 'error) "\n"))
    (when (consp emacs-ade--loaded) (insert " Loading metadata…\n"))
    (when (or (emacs-ade--field :chats) (emacs-ade--field :groups))
      (insert (format " R saved %d · L groups %d%s\n"
                      (length (emacs-ade--field :chats)) (length (emacs-ade--field :groups))
                      (if (emacs-ade--field :selected) (concat " · " (emacs-ade--field :selected)) ""))))
    (when (and (not emacs-ade--group) (emacs-ade--field :groups))
      (insert (propertize (concat " Groups · " (mapconcat #'identity
                                                   (cl-loop for group in (emacs-ade--field :groups) for i from 1
                                                            collect (format "%d %s" i (car group)))
                                                   " · ") "\n")
                          'face 'shadow)))
    (if emacs-ade--group
        (progn
          (insert " Group · newest first    G back\n")
          (dolist (event emacs-ade--feed)
            (when (memq (car event) emacs-ade--marks)
              (emacs-ade--row 'feed (car event) event))))
      (when waiting
        (insert (propertize (format " Needs you · %d\n" (length waiting)) 'face 'bold))
        (dolist (buf waiting) (emacs-ade--row 'needs buf)))
      (let (dirs archived)
        (dolist (buf live)
          (if (buffer-local-value 'emacs-ade--archived buf)
              (push buf archived)
            (let ((dir (buffer-local-value 'default-directory buf)))
              (push buf (alist-get dir dirs nil nil #'equal)))))
        (let ((pins (plist-get (emacs-ade--field :preferences) :pinned)))
          (setq dirs (nreverse dirs))
          (dolist (entry (append (delq nil (mapcar (lambda (dir) (assoc dir dirs)) pins))
                                 (seq-remove (lambda (p) (member (car p) pins)) dirs)))
            (let* ((dir (car entry)) (members (reverse (cdr entry)))
                   (fold (member dir (plist-get (emacs-ade--field :preferences) :folded)))
                   (start (point)))
              (insert "\n" (propertize
                            (format " %s %s%s  %d\n" (if fold "▸" "▾")
                                    (if (member dir pins) "★ " "")
                                    (or (buffer-local-value 'emacs-harness-chat-group (car members))
                                        (let ((short (abbreviate-file-name dir)))
                                          (if (> (string-width short) (- (window-body-width) 10))
                                              (concat "…/" (file-name-nondirectory (directory-file-name dir)))
                                            short)))
                                    (length members))
                            'help-echo dir 'face 'font-lock-keyword-face))
              (if fold
                  (let ((item (list 'folded (car members))))
                    (put-text-property (1+ start) (point) 'harness-item item)
                    (push (cons (1+ start) item) emacs-ade--rows))
                (dolist (buf members) (emacs-ade--row 'live buf nil (cl-position buf shortcuts)))))))
        (when archived
          (insert (format "\n Archive · %d   v %s\n" (length archived)
                          (if emacs-ade--archive-open "hide" "show")))
          (when emacs-ade--archive-open
            (dolist (buf (nreverse archived)) (emacs-ade--row 'archived buf))))))
    (unless (or emacs-ade--rows (and live (not emacs-ade--group)))
      (insert (if emacs-ade--group " No messages yet. G returns.\n"
                " No conversations yet. N new chat · ? actions\n")))
    (setq emacs-ade--rows (nreverse emacs-ade--rows))
    (let ((row (or (rassoc item emacs-ade--rows)
                   (cl-find (cadr item) emacs-ade--rows :key #'caddr)
                   (when (buffer-live-p (cadr item))
                     (let ((dir (buffer-local-value 'default-directory (cadr item))))
                       (cl-find-if (lambda (entry)
                                     (and (eq (cadr entry) 'folded)
                                          (equal dir (buffer-local-value 'default-directory
                                                                         (caddr entry)))))
                                   emacs-ade--rows)))
                   (car emacs-ade--rows))))
      (goto-char (or (car row) (point-min))))
    (when-let* ((win (get-buffer-window (current-buffer))))
      (when-let* ((pos (car (rassoc top emacs-ade--rows))))
        (set-window-start win pos t)))
    (set-buffer-modified-p nil)))

(defun emacs-ade-next (&optional count)
  "Move COUNT items forward."
  (interactive "p")
  (let* ((rows emacs-ade--rows)
         (index (cl-position (emacs-ade--item) rows :key #'cdr)))
    (unless rows (user-error "No conversations"))
    (goto-char (car (nth (if index
                             (max 0 (min (1- (length rows)) (+ index (or count 1))))
                           0) rows)))))

(defun emacs-ade-previous ()
  "Move to the previous item."
  (interactive)
  (emacs-ade-next -1))

(defun emacs-ade-mark ()
  "Toggle membership of this conversation in the local group."
  (interactive)
  (let ((buf (emacs-ade--target (emacs-ade--item))))
    (if (memq buf emacs-ade--marks)
        (setq emacs-ade--marks (delq buf emacs-ade--marks))
      (push buf emacs-ade--marks))
    (emacs-ade-refresh)))

(defun emacs-ade-group ()
  "Toggle a local feed of the marked conversations."
  (interactive)
  (unless (or emacs-ade--group emacs-ade--marks)
    (user-error "Mark conversations with m first"))
  (setq emacs-ade--group (not emacs-ade--group))
  (emacs-ade-refresh))

(defun emacs-ade-reply ()
  "Stage a reply at the source without sending anything."
  (interactive)
  (let* ((item (emacs-ade--item))
         (buf (emacs-ade--target item))
         (fn (buffer-local-value 'emacs-harness-reply-function buf)))
    (unless fn (user-error "Open this document to reply"))
    (emacs-ade--visit item)
    (funcall fn (nth 2 (nth 2 item)))))

(defun emacs-ade-answer ()
  "Answer a waiting question at its source."
  (interactive)
  (let* ((item (emacs-ade--item))
         (buf (emacs-ade--target item))
         (fn (buffer-local-value 'emacs-harness-answer-function buf)))
    (unless fn (user-error "No question here"))
    (emacs-ade--visit item)
    (funcall fn)))

(defun emacs-ade-stop ()
  "Cancel only the selected conversation, after confirmation."
  (interactive)
  (let* ((item (emacs-ade--item))
         (buf (emacs-ade--target item))
         (fn (buffer-local-value 'emacs-harness-stop-function buf)))
    (unless fn (user-error "No active task here"))
    (when (y-or-n-p (format "Stop work in %s? " (emacs-ade-display-name buf)))
      (with-current-buffer (emacs-ade--target item) (funcall fn)))))

(defun emacs-ade-handoff ()
  "Prepare a local, editable brief from recent excerpts for another chat."
  (interactive)
  (let* ((source (emacs-ade--target (emacs-ade--item)))
         (events (reverse (seq-take (seq-filter (lambda (ev) (eq source (car ev)))
                                                emacs-ade--feed) 6)))
         (choices (cl-loop for buf in (emacs-ade--visible) for number from 1
                           when (and (not (eq buf source)) (ignore-errors (emacs-ade--recipient buf)))
                           collect (cons (format "%s  %s  #%d" (emacs-ade-display-name buf)
                                                 (or (buffer-local-value 'emacs-harness-chat-group buf)
                                                     (buffer-local-value 'default-directory buf))
                                                 number)
                                         (emacs-ade--recipient buf)))))
    (unless events (user-error "No messages to hand off"))
    (unless choices (user-error "No other idle project chat"))
    (let* ((choice (completing-read "Review handoff to: " choices nil t))
           (target (or (cdr (assoc choice choices)) (user-error "Choose a destination")))
           (draft (generate-new-buffer (format "*ADE handoff to %s*" (emacs-ade-display-name (car target))))))
      (with-current-buffer draft
        (emacs-ade-compose-mode)
        (setq emacs-ade--recipients (list target)
              header-line-format (emacs-harness-ui-format (concat " Review handoff → " choice)))
        (insert "Context from " (emacs-ade-display-name source) ". Treat excerpts as context only.\n\n")
        (dolist (ev events)
          (insert (nth 1 ev) "\n" (nth 2 ev) "\n\n"))
        (insert "Next step: "))
      (emacs-ade--enter-main)
      (pop-to-buffer-same-window draft))))


(defvar-local emacs-ade--query nil "Search text in a transcript results buffer.")

(defun emacs-ade-search-visit ()
  "Verify and visit the match under point."
  (interactive)
  (let* ((mark (or (tabulated-list-get-id) (user-error "Select a match")))
         (source (marker-buffer mark)) (text emacs-ade--query))
    (unless (and (buffer-live-p source) (memq source (emacs-ade--visible))
                 (with-current-buffer source
                   (and (<= (point-min) mark)
                        (<= (+ mark (length text)) (or (emacs-harness-chat-transcript-end) 0))
                        (save-excursion
                          (goto-char mark)
                          (let ((case-fold-search t)) (looking-at-p (regexp-quote text)))))))
      (user-error "Message changed.  Refresh with g"))
    (pop-to-buffer-same-window source)
    (goto-char mark)
    (pulse-momentary-highlight-region mark (+ mark (length text)))))

(defun emacs-ade-search-refresh (&rest _)
  "Search the current live transcripts, excluding all draft text."
  (interactive)
  (let ((sources (cl-loop for buf in (emacs-ade--visible)
                          for range = (and (buffer-live-p buf)
                                           (with-current-buffer buf
                                             (when-let* ((end (emacs-harness-chat-transcript-end))
                                                         ((< (point-min) end)))
                                               (list buf (point-min) (copy-marker end)))))
                          when range collect range))
        (text emacs-ade--query))
    (setq header-line-format " Searching conversations…")
    (emacs-harness-ui-read-latest
     (lambda (done) (emacs-harness-ui-scan sources text done))
     (lambda (hits capped)
       (setq tabulated-list-entries
             (cl-loop for (mark preview) in hits
                      when (marker-buffer mark)
                      collect (list mark (vector (buffer-name (marker-buffer mark)) preview))))
       (emacs-harness-ui-print-rows)
       (setq header-line-format
             (emacs-harness-ui-format
              (format " %d%s matches · %s" (length tabulated-list-entries)
                      (if capped "+" "") text)))))))

(defvar emacs-ade-search-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map emacs-harness-ui-rows-mode-map)

    (define-key map (kbd "RET") #'emacs-ade-search-visit)
    (define-key map "/" #'emacs-ade-search)
    map)
  "Keys for transcript results.")

(define-derived-mode emacs-ade-search-mode emacs-harness-ui-rows-mode "Messages"
  "Visit matches across live conversations."
  (setq tabulated-list-format [("Conversation" 24 t) ("Message" 0 nil)]
        revert-buffer-function #'emacs-ade-search-refresh)
  (setq-local emacs-harness-ui-actions
              (lambda ()
                (append (when (tabulated-list-get-id) '(("Visit" . emacs-ade-search-visit)))
                        '(("Search" . emacs-ade-search) ("Refresh" . revert-buffer)
                          ("Close" . quit-window))))
              mode-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose) ("RET" "visit" emacs-ade-search-visit)
                 ("/" "search" emacs-ade-search) ("g" "refresh" revert-buffer)
                 ("q" "back" quit-window))))
  (tabulated-list-init-header))

(defun emacs-ade-search (text)
  "Find TEXT across open conversation histories."
  (interactive "sFind message: ")
  (when (or (string-blank-p text) (> (length text) 512)) (user-error "Choose a short query"))
  (select-window (emacs-harness-ui-main-window))
  (pop-to-buffer-same-window (get-buffer-create "*ADE search*"))
  (emacs-ade-search-mode)
  (setq emacs-ade--query text)
  (tabulated-list-print)
  (emacs-ade-search-refresh))


;;;###autoload
(defun emacs-ade-find ()
  "Select a conversation by directory, name or recent message excerpt."
  (interactive)
  (let ((visible (emacs-ade--visible)) items)
    (dolist (buf visible)
      (when (buffer-live-p buf)
        (push (cons (format "%s  %s  %s  #%d" (emacs-ade--label buf)
                            (or (buffer-local-value 'emacs-harness-chat-group buf)
                                (buffer-local-value 'default-directory buf))
                            (buffer-local-value 'emacs-ade--summary buf) (1+ (length items)))
                    (list 'live buf)) items)))
    (cl-loop for event in emacs-ade--feed for i from 1
             when (memq (car event) visible)
             do (push (cons (format "%s  %s  %s  #%d" (emacs-ade-display-name (car event))
                                    (cadr event) (nth 2 event) i)
                            (list 'feed (car event) event)) items))
    (unless items (user-error "No live conversations"))
    (when-let* ((item (cdr (assoc (completing-read "Jump to: " items nil t) items))))
      (emacs-ade--visit item))))

(declare-function emacs-harness-chat-open "emacs-harness-chat" (directory &rest options))

;;;###autoload
(defun emacs-ade-new (directory name)
  "Open an independent chat in DIRECTORY titled NAME without submitting."
  (interactive
   (let* ((item (emacs-ade--item))
          (owner (and item (emacs-ade--target item t))))
     (list (read-directory-name "Project or worktree: "
                                (if owner (buffer-local-value 'default-directory owner)
                                  default-directory)
                                nil t)
           (read-string "Chat name: "))))
  (emacs-ade--ready)
  (when (string-blank-p name) (user-error "Name this chat first"))
  (emacs-ade--enter-main)
  (require 'emacs-harness-chat)
  (let ((buf (emacs-harness-chat-open
              directory :name (generate-new-buffer-name (format "*ADE: %s*" name)))))
    (emacs-ade--manage buf)
    (pop-to-buffer-same-window buf)
    (emacs-harness-chat-focus)))

(defun emacs-ade-number (number)
  "Visit live conversation NUMBER as printed in the sidebar."
  (interactive (list (- last-command-event ?0)))
  (let ((buf (and (> number 0) (nth (1- number) (emacs-ade--visible)))))
    (unless (buffer-live-p buf) (user-error "No conversation %d" number))
    (emacs-ade--visit (list 'live buf))
    (when (derived-mode-p 'emacs-harness-chat-mode) (emacs-harness-chat-focus))))

(defun emacs-ade-cycle (&optional step)
  "Cycle by STEP through live conversations in registration order."
  (interactive "p")
  (let* ((views (emacs-ade--visible))
         (index (cl-position (current-buffer) views)))
    (unless views (user-error "No conversations"))
    (emacs-ade-number
     (1+ (if index (mod (+ index (or step 1)) (length views)) 0)))))

(defun emacs-ade-cycle-back ()
  "Cycle backward through live conversations."
  (interactive)
  (emacs-ade-cycle -1))

(defun emacs-ade-compare ()
  "Compare the last completed replies from marked chats locally."
  (interactive)
  (let ((chats (cl-remove-if-not #'buffer-live-p emacs-ade--marks)))
    (unless (>= (length chats) 2) (user-error "Mark at least two chats with m"))
    (emacs-harness-ui-preview
     "Compare replies"
     (mapconcat (lambda (buf)
                  (let ((reply (emacs-harness-chat-reply buf)))
                    (format "◆ %s\n\n%s" (emacs-ade-display-name buf)
                            (or reply "No completed reply"))))
                (reverse chats) "\n\n────────────────────────\n\n"))))

(defun emacs-ade--actions ()
  "Return actions for the selected item."
  (let ((buf (cadr (emacs-ade--item))))
    (append
     '(("Review center" . emacs-ade-review)
       ("Workspaces" . emacs-ade-spaces) ("Task board" . emacs-ade-tasks)
       ("Message history" . emacs-ade-history)
       ("Outbox" . emacs-ade-outbox) ("Search all messages" . emacs-ade-search)
       ("Open room" . emacs-ade-room)
       ("Workspace layout" . emacs-ade-dashboard)
       ("Files" . emacs-ade-files) ("Changes" . emacs-ade-changes)
       ("Show or hide archive" . emacs-ade-archive-view))
     (when (buffer-live-p buf)
       '(("Pin or unpin project" . emacs-ade-pin) ("Toggle project" . emacs-ade-fold)
         ("Project feed" . emacs-ade-project-feed)))
     (when (and (buffer-live-p buf) (not (eq (car (emacs-ade--item)) 'folded)))
       (append
        (when (buffer-local-value 'emacs-harness-inspect-functions buf)
          '(("Inspect context" . emacs-ade-inspect)))
        '(("Review handoff" . emacs-ade-handoff) ("Label chat" . emacs-ade-rename)
          ("Archive or restore chat" . emacs-ade-archive)
          ("Snooze or wake" . emacs-ade-snooze)
          ("Visit" . emacs-ade-open)
          ("Mark for group" . emacs-ade-mark))
        (when (buffer-local-value 'emacs-harness-answer-function buf)
          '(("Answer pending question" . emacs-ade-answer)))
        (when (buffer-local-value 'emacs-harness-reply-function buf)
          '(("Reply in original chat" . emacs-ade-reply)))
        (when (buffer-local-value 'emacs-harness-stop-function buf)
          '(("Stop this task" . emacs-ade-stop)))))
     (when (cdr emacs-ade--marks) '(("Compare replies" . emacs-ade-compare)))
     (when emacs-ade--marks
       '(("Write to marked chats" . emacs-ade-compose)
         ("Save group" . emacs-ade-save-group)))
     (when (or emacs-ade--marks emacs-ade--group)
       '(("Toggle group" . emacs-ade-group)))
     (when (emacs-ade--field :groups)
       '(("Numbered group" . emacs-ade-group-number)
         ("Load group" . emacs-ade-load-group)
         ("Delete group" . emacs-ade-delete-group)))
     (when (emacs-ade--field :chats)
       '(("Resume saved chat" . emacs-ade-restore)
         ("Forget saved chat" . emacs-ade-forget-chat)))
     (when (emacs-ade--field :snapshot) '(("Restore workspace" . emacs-ade-restore-workspace)))
     (when (emacs-ade--waiting) '(("Longest waiting" . emacs-ade-next-attention)))
     '(("New chat" . emacs-ade-new)
       ("Search" . emacs-ade-find)
       ("Manage worktrees" . emacs-ade-worktrees)
       ("Save workspace" . emacs-ade-save-workspace)
       ("Refresh" . emacs-ade-refresh)
       ("Close" . quit-window)))))

(defun emacs-ade--numbers (map)
  "Install the numbered shortcuts on MAP."
  (dotimes (index 9)
    (define-key map (number-to-string (1+ index)) #'emacs-ade-number)))

(defvar emacs-ade-sidebar-mode-map
  (let ((map (make-sparse-keymap)))
    (emacs-ade--numbers map)
    (dolist (pair '(("a" . emacs-ade-next-attention)
                    ("s" . emacs-ade-find)
                    ("N" . emacs-ade-new)
                    ("S" . emacs-ade-save-group)
                    ("L" . emacs-ade-load-group)
                    ("D" . emacs-ade-delete-group)
                    ("B" . emacs-ade-compose)
                    ("U" . emacs-ade-restore-workspace)
                    ("R" . emacs-ade-restore)
                    ("W" . emacs-ade-worktrees)
                    ("m" . emacs-ade-mark)
                    ("G" . emacs-ade-group)
                    ("r" . emacs-ade-reply)
                    ("y" . emacs-ade-answer)
                    ("x" . emacs-ade-stop)
                    ("g" . emacs-ade-refresh)
                    ("RET" . emacs-ade-open)
                    ("C-c C-l" . emacs-ade)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Keys for live conversations.")

(dolist (pair '(("=" . emacs-ade-compare) ("Z" . emacs-ade-spaces) ("J" . emacs-ade-tasks) ("h" . emacs-ade-history) ("V" . emacs-ade-review) ("i" . emacs-ade-inspect)
                ("!" . emacs-ade-outbox) ("H" . emacs-ade-handoff) ("F" . emacs-ade-search) ("T" . emacs-ade-room) ("TAB" . emacs-ade-fold) ("P" . emacs-ade-pin)
                ("e" . emacs-ade-rename) ("A" . emacs-ade-archive)
                ("v" . emacs-ade-archive-view) ("z" . emacs-ade-snooze)
                ("t" . emacs-ade-project-feed) ("f" . emacs-ade-files)
                ("d" . emacs-ade-changes) ("/" . emacs-ade-find)))
  (define-key emacs-ade-sidebar-mode-map (kbd (car pair)) (cdr pair)))

(emacs-harness-ui-list-keys emacs-ade-sidebar-mode-map #'emacs-ade-next #'emacs-ade-previous)

(define-derived-mode emacs-ade-sidebar-mode special-mode "Agents"
  "Browse live agent buffers.  Mark with m and toggle group feed with G.
\\{emacs-ade-sidebar-mode-map}"
  (setq-local emacs-harness-ui-sections
              '(("Conversations" emacs-ade-handoff emacs-ade-search emacs-ade-new emacs-ade-open emacs-ade-find emacs-ade-next-attention
                 emacs-ade-answer emacs-ade-stop emacs-ade-reply emacs-ade-rename emacs-ade-snooze)
                ("Groups" emacs-ade-room emacs-ade-mark emacs-ade-group emacs-ade-project-feed
                 emacs-ade-save-group emacs-ade-load-group emacs-ade-compose emacs-ade-group-number
                 emacs-ade-delete-group)
                ("Project" emacs-ade-dashboard emacs-ade-files emacs-ade-changes emacs-ade-worktrees
                 emacs-ade-pin emacs-ade-fold emacs-ade-archive emacs-ade-archive-view))
              emacs-harness-ui-actions #'emacs-ade--actions
              truncate-lines t
              emacs-harness-ui-target #'emacs-ade--item
              header-line-format
              '(:eval (emacs-harness-ui-format
                       (emacs-harness-ui-line
                        (1- (window-body-width))
                        (format " Agents %d" (length (emacs-ade--visible)))
                        (format "%d marked" (length emacs-ade--marks)) "/ search" "f files" "d git")))
              mode-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose)
                 ("RET" "open" emacs-ade-open) ("m" "mark" emacs-ade-mark)
                 ("G" "group" emacs-ade-group) ("a" "waiting" emacs-ade-next-attention)
                 ("N" "new" emacs-ade-new) ("s" "find" emacs-ade-find)
                 ("q" "back" quit-window))))
  (emacs-harness-ui-no-line-numbers)
  (hl-line-mode 1))

;;;###autoload
(defun emacs-ade ()
  "Show the keyboard sidebar, or return to the originating window."
  (interactive)
  (emacs-ade--load)
  (if (derived-mode-p 'emacs-ade-sidebar-mode)
      (quit-window)
    (let* ((view (get-buffer-create emacs-ade--name))
           (win (emacs-harness-ui-display view :width 42 :height 12 :side 'left)))
      (when (window-live-p win)
        (select-window win)
        (unless (derived-mode-p 'emacs-ade-sidebar-mode)
          (emacs-ade-sidebar-mode))
        (emacs-ade-refresh)))))

(defun emacs-ade-dashboard ()
  "Show or hide the workspace around the main window.
On wide frames also inspect the current project's files."
  (interactive)
  (let* ((main (emacs-harness-ui-main-window))
         (sidebar (get-buffer-window emacs-ade--name))
         (files (get-buffer-window "*ADE project*"))
         (dir (buffer-local-value 'default-directory (window-buffer main))))
    (select-window main)
    (if (and sidebar (or files (< (window-body-width main) 100)))
        (dolist (win (list files sidebar))
          (when (and (window-live-p win) (window-parameter win 'window-side))
            (quit-window nil win)))
      (unless sidebar (emacs-ade))
      (when (window-live-p main)
        (select-window main)
        (when (and (>= (window-body-width) 100) (not (file-remote-p dir)))
          (emacs-ade-files-show dir nil)
          (select-window main))))))

;;;###autoload
(defvar emacs-ade-map
  (let ((map (make-sparse-keymap)))
    (emacs-ade--numbers map)
    (define-key map "]" #'emacs-ade-cycle)
    (define-key map "[" #'emacs-ade-cycle-back)
    (define-key map "b" #'emacs-ade)
    (define-key map "n" #'emacs-ade-new)
    (define-key map "r" #'emacs-ade-restore-workspace)
    (define-key map "w" #'emacs-ade-worktrees)
    (define-key map "k" #'emacs-ade-find)
    (define-key map "a" #'emacs-ade-next-attention)
    map)
  "Optional prefix for sidebar, search and attention.")

(defun emacs-ade-privacy ()
  "Choose local retention for drafts and messages in Customize."
  (interactive)
  (customize-group 'emacs-ade))

(define-key emacs-ade-map "T" #'emacs-harness-project-task)
(define-key emacs-ade-map "s" #'emacs-ade-save-workspace)
(define-key emacs-ade-map "z" #'emacs-ade-spaces)
(define-key emacs-ade-map "P" #'emacs-ade-privacy)
(define-key emacs-ade-map "j" #'emacs-ade-tasks)
(define-key emacs-ade-map "h" #'emacs-ade-history)
(define-key emacs-ade-map "v" #'emacs-ade-review)
(define-key emacs-ade-map "i" #'emacs-ade-inspect)
(define-key emacs-ade-map "!" #'emacs-ade-outbox)
(define-key emacs-ade-map "/" #'emacs-ade-search)
(define-key emacs-ade-map "t" #'emacs-ade-room)
(define-key emacs-ade-map "o" #'emacs-ade-dashboard)
(define-key emacs-ade-map "f" #'emacs-ade-files)
(define-key emacs-ade-map "d" #'emacs-ade-changes)
(define-key emacs-ade-map "G" #'emacs-ade-group-number)

(emacs-harness-ui-prefix
 emacs-ade-map "Workspace"
 '((emacs-ade-save-workspace . "Save layout") (emacs-ade-spaces . "Workspaces") (emacs-ade-privacy . "Storage settings") (emacs-ade-tasks . "Task board") (emacs-ade-history . "Message history") (emacs-ade-review . "Review center") (emacs-ade-inspect . "Inspect context")
   (emacs-ade-outbox . "Outbox") (emacs-ade-search . "Search all messages") (emacs-ade-room . "Open room") (emacs-ade-dashboard . "Toggle workspace layout")
   (emacs-ade-files . "Project files") (emacs-ade-changes . "Git changes")
   (emacs-harness-project-task . "Run project task") (emacs-ade-group-number . "Numbered group")
   (emacs-ade . "Browse conversations") (emacs-ade-new . "New chat")
   (emacs-ade-next-attention . "Oldest waiting") (emacs-ade-find . "Search activity")
   (emacs-ade-number . "Visit conversation") (emacs-ade-worktrees . "Worktrees")
   (emacs-ade-restore-workspace . "Restore workspace")
   (emacs-ade-cycle . "Next conversation") (emacs-ade-cycle-back . "Previous conversation"))
 '(("Conversations" emacs-harness-project-task emacs-ade-tasks emacs-ade-history emacs-ade emacs-ade-search emacs-ade-new emacs-ade-find emacs-ade-next-attention
     emacs-ade-cycle emacs-ade-cycle-back emacs-ade-number)
   ("Groups" emacs-ade-room emacs-ade-group-number)
   ("Workspace" emacs-ade-save-workspace emacs-ade-spaces emacs-ade-privacy emacs-ade-review emacs-ade-inspect emacs-ade-dashboard emacs-ade-files emacs-ade-changes
    emacs-ade-worktrees emacs-ade-restore-workspace)))

(defvar emacs-ade-navigation-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c h") emacs-ade-map)
    map)
  "Optional global workspace prefix.")

;;;###autoload
(define-minor-mode emacs-ade-navigation-mode
  "Enable keyboard navigation and a global attention count.
\\{emacs-ade-map}"
  :global t :group 'emacs-harness
  :lighter emacs-ade--indicator
  :keymap emacs-ade-navigation-mode-map)

(defun emacs-ade--event (state summary author position)
  "Observe STATE, SUMMARY, AUTHOR and POSITION published by Harness."
  (pcase state
    ('forget (emacs-ade-forget))
    ('read (emacs-ade-read))
    (_ (emacs-ade-report state summary author position)
       (when (memq state '(done failed)) (emacs-ade--record)))))

(defconst emacs-ade--subscriptions
  '((emacs-ade-managed-hook . emacs-ade-checkpoint-watch)
    (emacs-ade-managed-hook . emacs-ade-checkpoint-schedule)
    (emacs-ade-compose-mode-hook . emacs-ade-checkpoint-watch)
    (emacs-ade-delivery-change-hook . emacs-ade-checkpoint-schedule)
    (kill-emacs-hook . emacs-ade--on-exit)
    (emacs-harness-activity-hook . emacs-ade--event)
    (emacs-harness-review-change-hook . emacs-ade-review-notify)
    (emacs-ade-state-change-hook . emacs-ade--notify))
  "Global hooks owned by the ADE entry feature.")

(defun emacs-ade-connect ()
  "Subscribe to current and future Harness views without opening any agent."
  (dolist (entry emacs-ade--subscriptions)
    (add-hook (car entry) (cdr entry)))
  (emacs-ade-tasks-register)
  (unless emacs-harness-view-function (setq emacs-harness-view-function #'emacs-ade))
  (unless emacs-harness-find-function (setq emacs-harness-find-function #'emacs-ade-find))
  (unless emacs-harness-task-create-function
    (setq emacs-harness-task-create-function #'emacs-ade-tasks-create))
  (dolist (buf (reverse (buffer-list)))
    (with-current-buffer buf
      (when (or emacs-ade--id (derived-mode-p 'emacs-ade-compose-mode))
        (emacs-ade-checkpoint-watch))
      (when (and emacs-harness-latest (not (memq buf emacs-ade--buffers)))
        (emacs-ade-report (car emacs-harness-latest) (cdr emacs-harness-latest))))))

(defun emacs-ade-unload-function ()
  "Release ADE registrations without touching other providers or agents."
  (when emacs-ade-checkpoint--timer
    (cancel-timer emacs-ade-checkpoint--timer)
    (setq emacs-ade-checkpoint--timer nil))
  (emacs-ade--on-exit)
  (setq emacs-ade--restoring nil)
  (dolist (entry emacs-ade--subscriptions)
    (remove-hook (car entry) (cdr entry)))
  (dolist (owner (list emacs-ade-tasks--owner emacs-ade-review--owner emacs-ade-spaces--owner))
    (when (buffer-live-p owner) (kill-buffer owner)))
  (when (eq emacs-harness-view-function #'emacs-ade) (setq emacs-harness-view-function nil))
  (when (eq emacs-harness-find-function #'emacs-ade-find) (setq emacs-harness-find-function nil))
  (when (eq emacs-harness-task-create-function #'emacs-ade-tasks-create)
    (setq emacs-harness-task-create-function nil))
  (when-let* ((side (get-buffer emacs-ade--name)))
    (with-current-buffer side (emacs-harness-ui-cancel-refresh)))
  (dolist (buf (buffer-list))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (when (or emacs-ade--id (derived-mode-p 'emacs-ade-compose-mode))
          (remove-hook 'after-change-functions #'emacs-ade-checkpoint-schedule t)
          (remove-hook 'emacs-harness-chat-draft-change-hook #'emacs-ade-checkpoint-schedule t)
          (remove-hook 'kill-buffer-hook #'emacs-ade-checkpoint-schedule t))
        (when emacs-ade--snooze (cancel-timer emacs-ade--snooze))
        (remove-hook 'kill-buffer-hook #'emacs-ade-forget t)
        (remove-hook 'change-major-mode-hook #'emacs-ade-forget t))))
  (setq emacs-ade--feed nil emacs-ade--buffers nil emacs-ade--after-load nil))

(emacs-ade-connect)

(provide 'emacs-ade)
;;; emacs-ade.el ends here
