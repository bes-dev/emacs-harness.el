;;; harness-ade.el --- Live conversations and attention queue -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; URL: https://github.com/bes-dev/emacs-harness.el/tree/main/modules/ade
;; Version: 0.2.0
;; Package-Requires: ((emacs "28.1") (harness "0.3.0"))
;; Keywords: tools, processes
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Keep the sidebar independent of the protocol and the project filesystem.
;; Modules publish state changes, not individual tokens.  Stable identities
;; are live buffer objects, never titles or row numbers.

;;; Code:

(require 'cl-lib)
(require 'pulse)
(require 'subr-x)
(require 'harness)
(require 'harness-ui)
(require 'harness-chat)
(require 'harness-ade-state)
(require 'harness-ade-worktrees)
(require 'harness-ade-files)
(require 'harness-ade-room)
(require 'harness-ade-history)
(require 'harness-ade-spaces)
(require 'harness-ade-review)
(require 'harness-ade-checkpoint)
(require 'harness-ade-check)
(require 'harness-ade-board)

;;;###autoload
(defun harness-ade-restore-workspace ()
  "Reopen the saved project chats without sending a prompt.
Use this command on startup only if opening agents is desired."
  (interactive)
  (harness-ade--restore-from (cons (selected-window) (window-buffer))))
(defvar-local harness-ade--state nil "Current state of this view.")
(defvar-local harness-ade--summary "" "Latest one-line activity.")
(defvar-local harness-ade--since nil "Time attention first became necessary.")
(defvar-local harness-ade--unread 0 "Unseen completions.")
(defvar-local harness-ade--rows nil "Rendered targets in display order.")

(defvar-local harness-ade--snooze nil "Timer for suspended attention.")
(defvar harness-ade--indicator "" "Cached attention count.")

(defun harness-ade--notify ()
  "Schedule at most one update for the visible sidebar."
  (harness-ade-room-notify)
  (harness-ade-review-notify)
  (let ((count (cl-count-if #'harness-ade--waiting-p (harness-ade--visible))))
    (setq harness-ade--indicator
          (if (zerop count) "" (format " Agents[%d]" count)))
    (force-mode-line-update t))
  (harness-ui-refresh-view (get-buffer harness-ade--name) #'harness-ade-refresh 'harness-ade-sidebar-mode))

(defun harness-ade-forget ()
  "Remove this conversation and all its excerpts."
  (when harness-ade--snooze (cancel-timer harness-ade--snooze) (setq harness-ade--snooze nil))
  (let ((buf (current-buffer)))
    (setq harness-ade--buffers (delq buf harness-ade--buffers)
          harness-ade--feed
          (cl-delete buf harness-ade--feed :key #'car)
          harness-ade--since nil harness-ade--unread 0)
    (harness-ade--notify)))

(defun harness-ade--short (text)
  "Keep a bounded plain preview of TEXT."
  (string-trim (replace-regexp-in-string
                "[[:cntrl:]]+" " "
                (substring-no-properties text 0 (min 240 (length text))))))

(defun harness-ade-report (state text &optional author position)
  "Publish STATE and TEXT from this buffer without opening a window.
If AUTHOR is given, keep a short group feed entry at POSITION.
The states waiting and failed request attention.  Done and review
also request it unless this view is already being read."
  (let ((buf (current-buffer)))
    (unless (memq buf harness-ade--buffers)
      (setq harness-ade--buffers
            (nconc harness-ade--buffers (list buf)))
      (add-hook 'kill-buffer-hook #'harness-ade-forget nil t)
      (add-hook 'change-major-mode-hook #'harness-ade-forget nil t))
    (setq harness-ade--state state
          harness-ade--summary (harness-ade--short text))
    (when author
      (harness-ade-history-record state text author)
      (push (list buf author harness-ade--summary
                  (and position (copy-marker position))
                  (if (> (length text) 4096)
                      (concat (substring-no-properties text 0 4096) "…")
                    (substring-no-properties text))
                  (format-time-string "%H:%M"))
            harness-ade--feed)
      (when (nthcdr 200 harness-ade--feed)
        (setcdr (nthcdr 199 harness-ade--feed) nil)))
    (when (eq state 'stopped)
      (setq harness-ade--since nil harness-ade--unread 0))
    (when (or (memq state '(waiting failed review))
              (and (eq state 'done)
                   (or (not (eq buf (window-buffer (selected-window))))
                       (and position (< (window-point) position)))))
      (unless harness-ade--since
        (setq harness-ade--since (float-time)))
      (when (eq state 'done) (cl-incf harness-ade--unread)))
    (harness-ade--notify)))

(defun harness-ade-read ()
  "Acknowledge this view without dismissing a pending question."
  (when (and harness-ade--since (not harness-answer-function))
    (setq harness-ade--since nil harness-ade--unread 0)
    (harness-ade--notify)))

(defun harness-ade--waiting-p (buf)
  "Return the start time of pending attention for BUF."
  (and (buffer-live-p buf) (not (buffer-local-value 'harness-ade--snooze buf))
       (buffer-local-value 'harness-ade--since buf)))

(defun harness-ade--waiting ()
  "Return live views needing attention, oldest first."
  (cl-sort (seq-filter #'harness-ade--waiting-p (harness-ade--visible))
           #'< :key #'harness-ade--waiting-p))

(defun harness-ade--item ()
  "Return the target at point, including its identity within this view."
  (get-text-property (point) 'harness-item))

(defun harness-ade--target (item &optional project)
  "Resolve ITEM to its buffer, allowing a folded PROJECT if requested."
  (let ((buf (nth 1 item)))
    (unless (and (or project (not (eq (car item) 'folded)))
                 (buffer-live-p buf) (memq buf harness-ade--buffers)
                 (or (not (eq (car item) 'feed))
                     (memq (nth 2 item) harness-ade--feed)))
      (user-error "Select a live conversation"))
    buf))

(defvar-local harness-ade--archive-open nil "Whether archived chats are visible.")
(defcustom harness-ade-keep-sidebar t
  "Keep a side window visible while visiting chats on wide displays."
  :type 'boolean :group 'harness-ade)

(defun harness-ade--enter-main ()
  "Move from the sidebar to the normal working area."
  (when (derived-mode-p 'harness-ade-sidebar-mode)
    (if (and harness-ade-keep-sidebar (eq (window-parameter (selected-window) 'window-side) 'left))
        (select-window (harness-ui-main-window))
      (quit-window))))

(defun harness-ade--directory ()
  "Return the current project directory."
  (let ((item (harness-ade--item)))
    (if item (buffer-local-value 'default-directory (harness-ade--target item t))
      default-directory)))

(defun harness-ade-files ()
  "Inspect files for the selected project."
  (interactive)
  (harness-ade-files-show (harness-ade--directory) nil))

(defun harness-ade-changes ()
  "Inspect local Git status for the selected project."
  (interactive)
  (harness-ade-files-show (harness-ade--directory) t))

(defun harness-ade--toggle-project (key)
  "Toggle KEY for the selected project."
  (harness-ade--ready)
  (unless (harness-ade--item) (user-error "Select a project first"))
  (let* ((dir (harness-ade--directory)) (dirs (plist-get (harness-ade--field :preferences) key)))
    (setf (harness-ade--field :preferences)
          (plist-put (harness-ade--field :preferences) key
                     (if (member dir dirs) (remove dir dirs) (cons dir dirs)))))
  (harness-ade--save)
  (harness-ade-refresh))

(defun harness-ade-pin ()
  "Toggle pinning this project above the others."
  (interactive)
  (harness-ade--toggle-project :pinned))

(defun harness-ade-fold ()
  "Collapse or expand the project under point."
  (interactive)
  (harness-ade--toggle-project :folded))

(defun harness-ade--update-label (buf)
  "Update the saved display metadata for BUF if managed."
  (with-current-buffer buf
    (when-let* ((entry (assoc harness-ade--id (harness-ade--field :chats))))
      (setcdr entry (plist-put (cdr entry) :archived harness-ade--archived))
      (setcdr entry (plist-put (cdr entry) :alias harness-ade--alias))
      (harness-ade--save)))
  (harness-ade-refresh))

(defun harness-ade-rename (name)
  "Label this conversation NAME in the workspace.  Use an empty label to reset it."
  (interactive "sWorkspace label: ")
  (harness-ade--ready)
  (let ((buf (harness-ade--target (harness-ade--item))))
    (with-current-buffer buf
      (setq harness-ade--alias (unless (string-blank-p name) (harness-ade--short name))))
    (harness-ade--update-label buf)))

(defun harness-ade-archive ()
  "Archive or restore this conversation without killing its buffer."
  (interactive)
  (harness-ade--ready)
  (let ((buf (harness-ade--target (harness-ade--item))))
    (with-current-buffer buf
      (setq harness-ade--archived (not harness-ade--archived)))
    (when (buffer-local-value 'harness-ade--archived buf)
      (setq harness-ade--marks (delq buf harness-ade--marks)))
    (harness-ade--update-label buf)))

(defun harness-ade-archive-view ()
  "Toggle the live archive shelf."
  (interactive)
  (setq harness-ade--archive-open (not harness-ade--archive-open)
        harness-ade--group nil)
  (harness-ade-refresh)
  (when harness-ade--archive-open
    (when-let* ((row (cl-find 'archived harness-ade--rows :key #'cadr)))
      (goto-char (car row)))))

(defun harness-ade-snooze (minutes)
  "Snooze attention for MINUTES or wake an already snoozed conversation."
  (interactive (list (if current-prefix-arg (prefix-numeric-value current-prefix-arg) 10)))
  (let ((buf (harness-ade--target (harness-ade--item))))
    (with-current-buffer buf
      (if harness-ade--snooze
          (progn (cancel-timer harness-ade--snooze) (setq harness-ade--snooze nil))
        (setq harness-ade--snooze
              (run-at-time (* 60 (max 1 minutes)) nil
                           (lambda ()
                             (when (buffer-live-p buf)
                               (with-current-buffer buf
                                 (setq harness-ade--snooze nil)
                                 (harness-ade--notify))))))))
    (harness-ade--notify)
    (harness-ade-refresh)))

(defun harness-ade-project-feed ()
  "Mark the live chats in this directory and open their shared feed."
  (interactive)
  (let* ((dir (harness-ade--directory))
         (members (cl-remove-if-not
                   (lambda (buf)
                     (and (buffer-live-p buf)
                          (with-current-buffer buf
                            (and (derived-mode-p 'harness-chat-mode)
                                 (not harness-ade--archived) (equal default-directory dir)))))
                   (harness-ade--visible))))
    (unless members (user-error "No live chats for this project"))
    (setq harness-ade--marks members harness-ade--group t)
    (harness-ade-refresh)))

(defun harness-ade-group-number ()
  "Open a numbered group from the sidebar's group strip."
  (interactive)
  (harness-ade--ready)
  (unless (harness-ade--field :groups) (user-error "No groups saved yet"))
  (let* ((names (seq-take (mapcar #'car (harness-ade--field :groups)) 9))
         (key (read-char-choice
               (concat (mapconcat #'identity
                                  (cl-loop for name in names for i from 1
                                           collect (format "%d %s" i name)) " · ") " ")
               (number-sequence ?1 (+ ?0 (length names))))))
    (harness-ade-load-group (nth (- key ?1) names))))


(defun harness-ade--visit (item)
  "Visit ITEM, restoring the ordinary work area when leaving a sidebar."
  (let* ((buf (harness-ade--target item))
         (marker (nth 3 (nth 2 item))))
    (harness-ade--enter-main)
    (if (window-live-p (get-buffer-window buf))
        (select-window (get-buffer-window buf))
      (when (window-parameter (selected-window) 'window-side)
        (select-window (harness-ui-main-window)))
      (pop-to-buffer-same-window buf))
    (when (and marker (eq (marker-buffer marker) buf))
      (goto-char marker))
    (unless marker (harness-ade-read))))

(defun harness-ade-open ()
  "Visit the selected conversation or excerpt."
  (interactive)
  (if (eq (car (harness-ade--item)) 'folded)
      (harness-ade-fold)
    (let ((item (harness-ade--item)))
      (harness-ade--visit item)
      (when (and (eq (car item) 'live) (derived-mode-p 'harness-chat-mode))
        (harness-chat-focus)))))

;;;###autoload
(defun harness-ade-next-attention ()
  "Visit the longest waiting conversation without opening a picker."
  (interactive)
  (let* ((waiting (harness-ade--waiting))
         (buf (or (cl-find-if-not (lambda (b) (eq b (current-buffer))) waiting)
                  (car waiting))))
    (unless buf (user-error "No conversations need attention"))
    (harness-ade--visit (list 'needs buf))))

(defun harness-ade--label (buf)
  "Return the state and identity of BUF."
  (with-current-buffer buf
    (format "%s%s  %s"
            (if harness-answer-function "Waiting"
              (capitalize (symbol-name harness-ade--state)))
            (if (> harness-ade--unread 0)
                (format " +%d" harness-ade--unread) "")
            (concat (if harness-ade--snooze "z " "")
                    (harness-ade-display-name buf)))))

(defun harness-ade--meta (buf)
  "Return how long chat BUF has worked on its turn and on which model."
  (with-current-buffer buf
    (if (not (derived-mode-p 'harness-chat-mode)) ""
      (let ((model (plist-get (harness-chat--option "model") :currentValue)))
        (concat (if harness-chat--busy
                    (format " · %ds" (floor (float-time (time-since harness-chat--busy))))
                  "")
                (if model (concat " · " model) ""))))))

(defun harness-ade--row (kind buf &optional event number)
  "Render a KIND row for BUF with optional EVENT and shortcut NUMBER."
  (let ((start (point)) (item (list kind buf event)))
    (insert (if (and number (< number 9)) (format "%d" (1+ number)) " ")
            (if (memq buf harness-ade--marks) "* " "  ")
            (propertize (harness-ade--label buf)
                        'face (if (eq kind 'needs) 'warning 'bold)) "\n")
    (unless (eq kind 'needs)
      (insert (propertize
               (concat "    " (if event (concat (nth 1 event) " · " (nth 2 event))
                                (buffer-local-value 'harness-ade--summary buf))
                       (harness-ade--meta buf))
               'face 'shadow) "\n"))
    (add-text-properties start (point) (list 'harness-item item))
    (push (cons start item) harness-ade--rows)))

(defun harness-ade-refresh ()
  "Rebuild visible summaries, retaining the selected identity."
  (interactive)
  (unless (derived-mode-p 'harness-ade-sidebar-mode) (user-error "Open the sidebar first"))
  (let* ((item (harness-ade--item))
         (top (get-text-property (min (window-start (get-buffer-window (current-buffer)))
                                      (point-max)) 'harness-item))
         (live (cl-remove-if-not #'buffer-live-p (harness-ade--visible)))
         (shortcuts (seq-take live 9))
         (waiting (harness-ade--waiting))
         (inhibit-read-only t))
    (setq harness-ade--marks
          (cl-remove-if-not (lambda (buf) (memq buf live)) harness-ade--marks)
          harness-ade--rows nil)
    (erase-buffer)
    (when (harness-ade--field :space)
      (insert (propertize (concat " Workspace · " (harness-ade--field :space) "  Z switch\n") 'face 'bold)))
    (when harness-ade--state-error (insert (propertize harness-ade--state-error 'face 'error) "\n"))
    (when (consp harness-ade--loaded) (insert " Loading metadata…\n"))
    (when (or (harness-ade--field :chats) (harness-ade--field :groups))
      (insert (format " R saved %d · L groups %d%s\n"
                      (length (harness-ade--field :chats)) (length (harness-ade--field :groups))
                      (if (harness-ade--field :selected) (concat " · " (harness-ade--field :selected)) ""))))
    (when (and (not harness-ade--group) (harness-ade--field :groups))
      (insert (propertize (concat " Groups · " (mapconcat #'identity
                                                   (cl-loop for group in (harness-ade--field :groups) for i from 1
                                                            collect (format "%d %s" i (car group)))
                                                   " · ") "\n")
                          'face 'shadow)))
    (if harness-ade--group
        (progn
          (insert " Group · newest first    G back\n")
          (dolist (event harness-ade--feed)
            (when (memq (car event) harness-ade--marks)
              (harness-ade--row 'feed (car event) event))))
      (when waiting
        (insert (propertize (format " Needs you · %d\n" (length waiting)) 'face 'bold))
        (dolist (buf waiting) (harness-ade--row 'needs buf)))
      (let (dirs archived)
        (dolist (buf live)
          (if (buffer-local-value 'harness-ade--archived buf)
              (push buf archived)
            (let ((dir (buffer-local-value 'default-directory buf)))
              (push buf (alist-get dir dirs nil nil #'equal)))))
        (let ((pins (plist-get (harness-ade--field :preferences) :pinned)))
          (setq dirs (nreverse dirs))
          (dolist (entry (append (delq nil (mapcar (lambda (dir) (assoc dir dirs)) pins))
                                 (seq-remove (lambda (p) (member (car p) pins)) dirs)))
            (let* ((dir (car entry)) (members (reverse (cdr entry)))
                   (fold (member dir (plist-get (harness-ade--field :preferences) :folded)))
                   (start (point)))
              (insert "\n" (propertize
                            (format " %s %s%s  %d\n" (if fold "▸" "▾")
                                    (if (member dir pins) "★ " "")
                                    (or (buffer-local-value 'harness-chat-group (car members))
                                        (let ((short (abbreviate-file-name dir)))
                                          (if (> (string-width short) (- (window-body-width) 10))
                                              (concat "…/" (file-name-nondirectory (directory-file-name dir)))
                                            short)))
                                    (length members))
                            'help-echo dir 'face 'font-lock-keyword-face))
              (if fold
                  (let ((item (list 'folded (car members))))
                    (put-text-property (1+ start) (point) 'harness-item item)
                    (push (cons (1+ start) item) harness-ade--rows))
                (dolist (buf members) (harness-ade--row 'live buf nil (cl-position buf shortcuts)))))))
        (when archived
          (insert (format "\n Archive · %d   v %s\n" (length archived)
                          (if harness-ade--archive-open "hide" "show")))
          (when harness-ade--archive-open
            (dolist (buf (nreverse archived)) (harness-ade--row 'archived buf))))))
    (unless (or harness-ade--rows (and live (not harness-ade--group)))
      (insert (if harness-ade--group " No messages yet. G returns.\n"
                " No conversations yet. N new chat · ? actions\n")))
    (setq harness-ade--rows (nreverse harness-ade--rows))
    (let ((row (or (rassoc item harness-ade--rows)
                   (cl-find (cadr item) harness-ade--rows :key #'caddr)
                   (when (buffer-live-p (cadr item))
                     (let ((dir (buffer-local-value 'default-directory (cadr item))))
                       (cl-find-if (lambda (entry)
                                     (and (eq (cadr entry) 'folded)
                                          (equal dir (buffer-local-value 'default-directory
                                                                         (caddr entry)))))
                                   harness-ade--rows)))
                   (car harness-ade--rows))))
      (goto-char (or (car row) (point-min))))
    (when-let* ((win (get-buffer-window (current-buffer))))
      (when-let* ((pos (car (rassoc top harness-ade--rows))))
        (set-window-start win pos t)))
    (set-buffer-modified-p nil)))

(defun harness-ade-next (&optional count)
  "Move COUNT items forward."
  (interactive "p")
  (let* ((rows harness-ade--rows)
         (index (cl-position (harness-ade--item) rows :key #'cdr)))
    (unless rows (user-error "No conversations"))
    (goto-char (car (nth (if index
                             (max 0 (min (1- (length rows)) (+ index (or count 1))))
                           0) rows)))))

(defun harness-ade-previous ()
  "Move to the previous item."
  (interactive)
  (harness-ade-next -1))

(defun harness-ade-mark ()
  "Toggle membership of this conversation in the local group."
  (interactive)
  (let ((buf (harness-ade--target (harness-ade--item))))
    (if (memq buf harness-ade--marks)
        (setq harness-ade--marks (delq buf harness-ade--marks))
      (push buf harness-ade--marks))
    (harness-ade-refresh)))

(defun harness-ade-group ()
  "Toggle a local feed of the marked conversations."
  (interactive)
  (unless (or harness-ade--group harness-ade--marks)
    (user-error "Mark conversations with m first"))
  (setq harness-ade--group (not harness-ade--group))
  (harness-ade-refresh))

(defun harness-ade-reply ()
  "Stage a reply at the source without sending anything."
  (interactive)
  (let* ((item (harness-ade--item))
         (buf (harness-ade--target item))
         (fn (buffer-local-value 'harness-reply-function buf)))
    (unless fn (user-error "Open this document to reply"))
    (harness-ade--visit item)
    (funcall fn (nth 2 (nth 2 item)))))

(defun harness-ade-answer ()
  "Answer a waiting question at its source."
  (interactive)
  (let* ((item (harness-ade--item))
         (buf (harness-ade--target item))
         (fn (buffer-local-value 'harness-answer-function buf)))
    (unless fn (user-error "No question here"))
    (harness-ade--visit item)
    (funcall fn)))

(defun harness-ade-stop ()
  "Cancel only the selected conversation, after confirmation."
  (interactive)
  (let* ((item (harness-ade--item))
         (buf (harness-ade--target item))
         (fn (buffer-local-value 'harness-stop-function buf)))
    (unless fn (user-error "No active task here"))
    (when (y-or-n-p (format "Stop work in %s? " (harness-ade-display-name buf)))
      (with-current-buffer (harness-ade--target item) (funcall fn)))))

(defun harness-ade-handoff ()
  "Prepare a local, editable brief from recent excerpts for another chat."
  (interactive)
  (let* ((source (harness-ade--target (harness-ade--item)))
         (events (reverse (seq-take (seq-filter (lambda (ev) (eq source (car ev)))
                                                harness-ade--feed) 6)))
         (choices (cl-loop for buf in (harness-ade--visible) for number from 1
                           when (and (not (eq buf source)) (ignore-errors (harness-ade--recipient buf)))
                           collect (cons (format "%s  %s  #%d" (harness-ade-display-name buf)
                                                 (or (buffer-local-value 'harness-chat-group buf)
                                                     (buffer-local-value 'default-directory buf))
                                                 number)
                                         (harness-ade--recipient buf)))))
    (unless events (user-error "No messages to hand off"))
    (unless choices (user-error "No other idle project chat"))
    (let* ((choice (completing-read "Review handoff to: " choices nil t))
           (target (or (cdr (assoc choice choices)) (user-error "Choose a destination")))
           (draft (generate-new-buffer (format "*ADE handoff to %s*" (harness-ade-display-name (car target))))))
      (with-current-buffer draft
        (harness-ade-compose-mode)
        (setq harness-ade--recipients (list target)
              header-line-format (harness-ui-format (concat " Review handoff → " choice)))
        (insert "Context from " (harness-ade-display-name source) ". Treat excerpts as context only.\n\n")
        (dolist (ev events)
          (insert (nth 1 ev) "\n" (nth 2 ev) "\n\n"))
        (insert "Next step: "))
      (harness-ade--enter-main)
      (pop-to-buffer-same-window draft))))


(defvar-local harness-ade--query nil "Search text in a transcript results buffer.")

(defun harness-ade-search-visit ()
  "Verify and visit the match under point."
  (interactive)
  (let* ((mark (or (tabulated-list-get-id) (user-error "Select a match")))
         (source (marker-buffer mark)) (text harness-ade--query))
    (unless (and (buffer-live-p source) (memq source (harness-ade--visible))
                 (with-current-buffer source
                   (and (<= (point-min) mark)
                        (<= (+ mark (length text)) (or (harness-chat-transcript-end) 0))
                        (save-excursion
                          (goto-char mark)
                          (let ((case-fold-search t)) (looking-at-p (regexp-quote text)))))))
      (user-error "Message changed.  Refresh with g"))
    (pop-to-buffer-same-window source)
    (goto-char mark)
    (pulse-momentary-highlight-region mark (+ mark (length text)))))

(defun harness-ade-search-refresh (&rest _)
  "Search the current live transcripts, excluding all draft text."
  (interactive)
  (let ((sources (cl-loop for buf in (harness-ade--visible)
                          for range = (and (buffer-live-p buf)
                                           (with-current-buffer buf
                                             (when-let* ((end (harness-chat-transcript-end))
                                                         ((< (point-min) end)))
                                               (list buf (point-min) (copy-marker end)))))
                          when range collect range))
        (text harness-ade--query))
    (setq header-line-format " Searching conversations…")
    (harness-ui-read-latest
     (lambda (done) (harness-ui-scan sources text done))
     (lambda (hits capped)
       (setq tabulated-list-entries
             (cl-loop for (mark preview) in hits
                      when (marker-buffer mark)
                      collect (list mark (vector (buffer-name (marker-buffer mark)) preview))))
       (harness-ui-print-rows)
       (setq header-line-format
             (harness-ui-format
              (format " %d%s matches · %s" (length tabulated-list-entries)
                      (if capped "+" "") text)))))))

(defvar harness-ade-search-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map harness-ui-rows-mode-map)

    (define-key map (kbd "RET") #'harness-ade-search-visit)
    (define-key map "/" #'harness-ade-search)
    map)
  "Keys for transcript results.")

(define-derived-mode harness-ade-search-mode harness-ui-rows-mode "Messages"
  "Visit matches across live conversations."
  (setq tabulated-list-format [("Conversation" 24 t) ("Message" 0 nil)]
        revert-buffer-function #'harness-ade-search-refresh)
  (setq-local harness-ui-actions
              (lambda ()
                (append (when (tabulated-list-get-id) '(("Visit" . harness-ade-search-visit)))
                        '(("Search" . harness-ade-search) ("Refresh" . revert-buffer)
                          ("Close" . quit-window))))
              mode-line-format
              (harness-ui-bar
               '(("?" "actions" harness-ui-choose) ("RET" "visit" harness-ade-search-visit)
                 ("/" "search" harness-ade-search) ("g" "refresh" revert-buffer)
                 ("q" "back" quit-window))))
  (tabulated-list-init-header))

(defun harness-ade-search (text)
  "Find TEXT across open conversation histories."
  (interactive "sFind message: ")
  (when (or (string-blank-p text) (> (length text) 512)) (user-error "Choose a short query"))
  (select-window (harness-ui-main-window))
  (pop-to-buffer-same-window (get-buffer-create "*ADE search*"))
  (harness-ade-search-mode)
  (setq harness-ade--query text)
  (tabulated-list-print)
  (harness-ade-search-refresh))


;;;###autoload
(defun harness-ade-find ()
  "Select a conversation by directory, name or recent message excerpt."
  (interactive)
  (let ((visible (harness-ade--visible)) items)
    (dolist (buf visible)
      (when (buffer-live-p buf)
        (push (cons (format "%s  %s  %s  #%d" (harness-ade--label buf)
                            (or (buffer-local-value 'harness-chat-group buf)
                                (buffer-local-value 'default-directory buf))
                            (buffer-local-value 'harness-ade--summary buf) (1+ (length items)))
                    (list 'live buf)) items)))
    (cl-loop for event in harness-ade--feed for i from 1
             when (memq (car event) visible)
             do (push (cons (format "%s  %s  %s  #%d" (harness-ade-display-name (car event))
                                    (cadr event) (nth 2 event) i)
                            (list 'feed (car event) event)) items))
    (unless items (user-error "No live conversations"))
    (when-let* ((item (cdr (assoc (completing-read "Jump to: " items nil t) items))))
      (harness-ade--visit item))))

(declare-function harness-chat-open "harness-chat" (directory &rest options))

;;;###autoload
(defun harness-ade-new (directory name)
  "Open an independent chat in DIRECTORY titled NAME without submitting."
  (interactive
   (let* ((item (harness-ade--item))
          (owner (and item (harness-ade--target item t))))
     (list (read-directory-name "Project or worktree: "
                                (if owner (buffer-local-value 'default-directory owner)
                                  default-directory)
                                nil t)
           (read-string "Chat name: "))))
  (harness-ade--ready)
  (when (string-blank-p name) (user-error "Name this chat first"))
  (harness-ade--enter-main)
  (require 'harness-chat)
  (let ((buf (harness-chat-open
              directory :name (generate-new-buffer-name (format "*ADE: %s*" name)) :app 'ade)))
    (harness-ade--manage buf)
    (pop-to-buffer-same-window buf)
    (harness-chat-focus)))

(defun harness-ade-number (number)
  "Visit live conversation NUMBER as printed in the sidebar."
  (interactive (list (- last-command-event ?0)))
  (let ((buf (and (> number 0) (nth (1- number) (harness-ade--visible)))))
    (unless (buffer-live-p buf) (user-error "No conversation %d" number))
    (harness-ade--visit (list 'live buf))
    (when (derived-mode-p 'harness-chat-mode) (harness-chat-focus))))

(defun harness-ade-cycle (&optional step)
  "Cycle by STEP through live conversations in registration order."
  (interactive "p")
  (let* ((views (harness-ade--visible))
         (index (cl-position (current-buffer) views)))
    (unless views (user-error "No conversations"))
    (harness-ade-number
     (1+ (if index (mod (+ index (or step 1)) (length views)) 0)))))

(defun harness-ade-cycle-back ()
  "Cycle backward through live conversations."
  (interactive)
  (harness-ade-cycle -1))

(defun harness-ade-compare ()
  "Compare the last completed replies from marked chats locally."
  (interactive)
  (let ((chats (cl-remove-if-not #'buffer-live-p harness-ade--marks)))
    (unless (>= (length chats) 2) (user-error "Mark at least two chats with m"))
    (harness-ui-preview
     "Compare replies"
     (mapconcat (lambda (buf)
                  (let ((reply (harness-chat-reply buf)))
                    (format "◆ %s\n\n%s" (harness-ade-display-name buf)
                            (or reply "No completed reply"))))
                (reverse chats) "\n\n────────────────────────\n\n"))))

(defun harness-ade--actions ()
  "Return actions for the selected item."
  (let ((buf (cadr (harness-ade--item))))
    (append
     '(("Board of all agents" . harness-ade-board) ("Same task to several agents" . harness-ade-board-attempts)
       ("Review center" . harness-ade-review)
       ("Workspaces" . harness-ade-spaces) ("Task board" . harness-ade-tasks)
       ("Message history" . harness-ade-history)
       ("Outbox" . harness-ade-outbox) ("Search all messages" . harness-ade-search)
       ("Open room" . harness-ade-room)
       ("Workspace layout" . harness-ade-dashboard)
       ("Files" . harness-ade-files) ("Changes" . harness-ade-changes)
       ("Show or hide archive" . harness-ade-archive-view))
     (when (buffer-live-p buf)
       '(("Pin or unpin project" . harness-ade-pin) ("Toggle project" . harness-ade-fold)
         ("Project feed" . harness-ade-project-feed)))
     (when (and (buffer-live-p buf) (not (eq (car (harness-ade--item)) 'folded)))
       (append
        (when (buffer-local-value 'harness-inspect-functions buf)
          '(("Inspect context" . harness-ade-inspect)))
        '(("Review handoff" . harness-ade-handoff) ("Label chat" . harness-ade-rename)
          ("Archive or restore chat" . harness-ade-archive)
          ("Snooze or wake" . harness-ade-snooze)
          ("Visit" . harness-ade-open)
          ("Mark for group" . harness-ade-mark))
        (when (buffer-local-value 'harness-answer-function buf)
          '(("Answer pending question" . harness-ade-answer)))
        (when (buffer-local-value 'harness-reply-function buf)
          '(("Reply in original chat" . harness-ade-reply)))
        (when (buffer-local-value 'harness-stop-function buf)
          '(("Stop this task" . harness-ade-stop)))))
     (when (cdr harness-ade--marks) '(("Compare replies" . harness-ade-compare)))
     (when harness-ade--marks
       '(("Write to marked chats" . harness-ade-compose)
         ("Save group" . harness-ade-save-group)))
     (when (or harness-ade--marks harness-ade--group)
       '(("Toggle group" . harness-ade-group)))
     (when (harness-ade--field :groups)
       '(("Numbered group" . harness-ade-group-number)
         ("Load group" . harness-ade-load-group)
         ("Delete group" . harness-ade-delete-group)))
     (when (harness-ade--field :chats)
       '(("Resume saved chat" . harness-ade-restore)
         ("Forget saved chat" . harness-ade-forget-chat)))
     (when (harness-ade--field :snapshot) '(("Restore workspace" . harness-ade-restore-workspace)))
     (when (harness-ade--waiting) '(("Longest waiting" . harness-ade-next-attention)))
     '(("New chat" . harness-ade-new)
       ("Search" . harness-ade-find)
       ("Manage worktrees" . harness-ade-worktrees)
       ("Save workspace" . harness-ade-save-workspace)
       ("Refresh" . harness-ade-refresh)
       ("Close" . quit-window)))))

(defun harness-ade--numbers (map)
  "Install the numbered shortcuts on MAP."
  (dotimes (index 9)
    (define-key map (number-to-string (1+ index)) #'harness-ade-number)))

(defvar harness-ade-sidebar-mode-map
  (let ((map (make-sparse-keymap)))
    (harness-ade--numbers map)
    (dolist (pair '(("a" . harness-ade-next-attention)
                    ("s" . harness-ade-find)
                    ("N" . harness-ade-new)
                    ("S" . harness-ade-save-group)
                    ("L" . harness-ade-load-group)
                    ("D" . harness-ade-delete-group)
                    ("B" . harness-ade-compose)
                    ("U" . harness-ade-restore-workspace)
                    ("R" . harness-ade-restore)
                    ("W" . harness-ade-worktrees)
                    ("m" . harness-ade-mark)
                    ("G" . harness-ade-group)
                    ("r" . harness-ade-reply)
                    ("y" . harness-ade-answer)
                    ("x" . harness-ade-stop)
                    ("g" . harness-ade-refresh)
                    ("RET" . harness-ade-open)
                    ("C-c C-l" . harness-ade)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Keys for live conversations.")

(dolist (pair '(("O" . harness-ade-board) ("M" . harness-ade-board-attempts) ("=" . harness-ade-compare) ("Z" . harness-ade-spaces) ("J" . harness-ade-tasks) ("h" . harness-ade-history) ("V" . harness-ade-review) ("i" . harness-ade-inspect)
                ("!" . harness-ade-outbox) ("H" . harness-ade-handoff) ("F" . harness-ade-search) ("T" . harness-ade-room) ("TAB" . harness-ade-fold) ("P" . harness-ade-pin)
                ("e" . harness-ade-rename) ("A" . harness-ade-archive)
                ("v" . harness-ade-archive-view) ("z" . harness-ade-snooze)
                ("t" . harness-ade-project-feed) ("f" . harness-ade-files)
                ("d" . harness-ade-changes) ("/" . harness-ade-find)))
  (define-key harness-ade-sidebar-mode-map (kbd (car pair)) (cdr pair)))

(harness-ui-list-keys harness-ade-sidebar-mode-map #'harness-ade-next #'harness-ade-previous)

(define-derived-mode harness-ade-sidebar-mode special-mode "Agents"
  "Browse live agent buffers.  Mark with m and toggle group feed with G.
\\{harness-ade-sidebar-mode-map}"
  (setq-local harness-ui-sections
              '(("Conversations" harness-ade-board harness-ade-board-attempts harness-ade-handoff harness-ade-search harness-ade-new harness-ade-open harness-ade-find harness-ade-next-attention
                 harness-ade-answer harness-ade-stop harness-ade-reply harness-ade-rename harness-ade-snooze)
                ("Groups" harness-ade-room harness-ade-mark harness-ade-group harness-ade-project-feed
                 harness-ade-save-group harness-ade-load-group harness-ade-compose harness-ade-group-number
                 harness-ade-delete-group)
                ("Project" harness-ade-dashboard harness-ade-files harness-ade-changes harness-ade-worktrees
                 harness-ade-pin harness-ade-fold harness-ade-archive harness-ade-archive-view))
              harness-ui-actions #'harness-ade--actions
              truncate-lines t
              harness-ui-target #'harness-ade--item
              header-line-format
              '(:eval (harness-ui-format
                       (harness-ui-line
                        (1- (window-body-width))
                        (format " Agents %d" (length (harness-ade--visible)))
                        (format "%d marked" (length harness-ade--marks)) "/ search" "f files" "d git")))
              mode-line-format
              (harness-ui-bar
               '(("?" "actions" harness-ui-choose)
                 ("RET" "open" harness-ade-open) ("m" "mark" harness-ade-mark)
                 ("G" "group" harness-ade-group) ("a" "waiting" harness-ade-next-attention)
                 ("N" "new" harness-ade-new) ("s" "find" harness-ade-find)
                 ("q" "back" quit-window))))
  (harness-ui-no-line-numbers)
  (hl-line-mode 1))

;;;###autoload
(defcustom harness-ade-restore-on-start 'ask
  "Whether opening ADE first reopens the chats saved when Emacs last quit.
t reopens them, `ask' asks, nil leaves them for \\[harness-ade-restore-workspace]."
  :type '(choice (const t) (const ask) (const nil)) :group 'harness-ade)

(defvar harness-ade--offered nil "Non-nil once restoring was offered in this session.")

(defun harness-ade--offer-restore ()
  "Offer, once a session, to reopen the chats saved last time."
  (unless harness-ade--offered
    (setq harness-ade--offered t)
    (let ((offer (lambda ()
                   (harness-ade--ready)
                   (when (and (plist-get (harness-ade--field :snapshot) :open)
                              (not (cl-some #'buffer-live-p harness-ade--buffers))
                              (or (eq harness-ade-restore-on-start t)
                                  (y-or-n-p "◆ Reopen the chats from last time? ")))
                     (harness-ade-restore-workspace)))))
      (when harness-ade-restore-on-start
        (if (consp harness-ade--loaded)
            (push (lambda () (harness-live-when-free offer)) harness-ade--after-load)
          (harness-live-when-free offer))))))

(defun harness-ade ()
  "Show the keyboard sidebar, or return to the originating window."
  (interactive)
  (harness-ade--load)
  (harness-ade--offer-restore)
  (if (derived-mode-p 'harness-ade-sidebar-mode)
      (quit-window)
    (let* ((view (get-buffer-create harness-ade--name))
           (win (harness-ui-display view :width 42 :height 12 :side 'left)))
      (when (window-live-p win)
        (select-window win)
        (unless (derived-mode-p 'harness-ade-sidebar-mode)
          (harness-ade-sidebar-mode))
        (harness-ade-refresh)))))

(defun harness-ade-dashboard ()
  "Show or hide the workspace around the main window.
On wide frames also inspect the current project's files."
  (interactive)
  (let* ((main (harness-ui-main-window))
         (sidebar (get-buffer-window harness-ade--name))
         (files (get-buffer-window "*ADE project*"))
         (dir (buffer-local-value 'default-directory (window-buffer main))))
    (select-window main)
    (if (and sidebar (or files (< (window-body-width main) 100)))
        (dolist (win (list files sidebar))
          (when (and (window-live-p win) (window-parameter win 'window-side))
            (quit-window nil win)))
      (unless sidebar (harness-ade))
      (when (window-live-p main)
        (select-window main)
        (when (and (>= (window-body-width) 100) (not (file-remote-p dir)))
          (harness-ade-files-show dir nil)
          (select-window main))))))

;;;###autoload
(defvar harness-ade-map
  (let ((map (make-sparse-keymap)))
    (harness-ade--numbers map)
    (define-key map "]" #'harness-ade-cycle)
    (define-key map "[" #'harness-ade-cycle-back)
    (define-key map "b" #'harness-ade)
    (define-key map "n" #'harness-ade-new)
    (define-key map "r" #'harness-ade-restore-workspace)
    (define-key map "w" #'harness-ade-worktrees)
    (define-key map "k" #'harness-ade-find)
    (define-key map "a" #'harness-ade-next-attention)
    map)
  "Optional prefix for sidebar, search and attention.")

(defun harness-ade-privacy ()
  "Choose local retention for drafts and messages in Customize."
  (interactive)
  (customize-group 'harness-ade))

(define-key harness-ade-map "T" #'harness-project-task)
(define-key harness-ade-map "O" #'harness-ade-board)
(define-key harness-ade-map "M" #'harness-ade-board-attempts)
(define-key harness-ade-map "s" #'harness-ade-save-workspace)
(define-key harness-ade-map "z" #'harness-ade-spaces)
(define-key harness-ade-map "P" #'harness-ade-privacy)
(define-key harness-ade-map "j" #'harness-ade-tasks)
(define-key harness-ade-map "h" #'harness-ade-history)
(define-key harness-ade-map "v" #'harness-ade-review)
(define-key harness-ade-map "i" #'harness-ade-inspect)
(define-key harness-ade-map "!" #'harness-ade-outbox)
(define-key harness-ade-map "/" #'harness-ade-search)
(define-key harness-ade-map "t" #'harness-ade-room)
(define-key harness-ade-map "o" #'harness-ade-dashboard)
(define-key harness-ade-map "f" #'harness-ade-files)
(define-key harness-ade-map "d" #'harness-ade-changes)
(define-key harness-ade-map "G" #'harness-ade-group-number)

(harness-ui-prefix
 harness-ade-map "Workspace"
 '((harness-ade-save-workspace . "Save layout") (harness-ade-spaces . "Workspaces") (harness-ade-privacy . "Storage settings") (harness-ade-tasks . "Task board") (harness-ade-history . "Message history") (harness-ade-review . "Review center") (harness-ade-inspect . "Inspect context")
   (harness-ade-outbox . "Outbox") (harness-ade-search . "Search all messages") (harness-ade-room . "Open room") (harness-ade-dashboard . "Toggle workspace layout")
   (harness-ade-files . "Project files") (harness-ade-changes . "Git changes")
   (harness-project-task . "Run project task") (harness-ade-group-number . "Numbered group")
   (harness-ade . "Browse conversations") (harness-ade-new . "New chat")
   (harness-ade-next-attention . "Oldest waiting") (harness-ade-find . "Search activity")
   (harness-ade-number . "Visit conversation") (harness-ade-worktrees . "Worktrees")
   (harness-ade-restore-workspace . "Restore workspace")
   (harness-ade-board . "Board of all agents") (harness-ade-board-attempts . "Same task to several")
   (harness-ade-cycle . "Next conversation") (harness-ade-cycle-back . "Previous conversation"))
 '(("Conversations" harness-project-task harness-ade-tasks harness-ade-history harness-ade harness-ade-search harness-ade-new harness-ade-find harness-ade-next-attention
     harness-ade-cycle harness-ade-cycle-back harness-ade-number)
   ("Groups" harness-ade-room harness-ade-group-number)
   ("Workspace" harness-ade-board harness-ade-board-attempts harness-ade-save-workspace harness-ade-spaces harness-ade-privacy harness-ade-review harness-ade-inspect harness-ade-dashboard harness-ade-files harness-ade-changes
    harness-ade-worktrees harness-ade-restore-workspace)))

(defvar harness-ade-navigation-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c h") harness-ade-map)
    map)
  "Optional global workspace prefix.")

;;;###autoload
(define-minor-mode harness-ade-navigation-mode
  "Enable keyboard navigation and a global attention count.
\\{harness-ade-map}"
  :global t :group 'harness
  :lighter harness-ade--indicator
  :keymap harness-ade-navigation-mode-map)

(defun harness-ade--event (state summary author position)
  "Observe STATE, SUMMARY, AUTHOR and POSITION published by Harness."
  (pcase state
    ('forget (harness-ade-forget))
    ('read (harness-ade-read))
    (_ (harness-ade-report state summary author position)
       (when (memq state '(done failed)) (harness-ade--record)))))

(defconst harness-ade--subscriptions
  '((harness-ade-managed-hook . harness-ade-checkpoint-watch)
    (harness-ade-managed-hook . harness-ade-checkpoint-schedule)
    (harness-ade-compose-mode-hook . harness-ade-checkpoint-watch)
    (harness-ade-delivery-change-hook . harness-ade-checkpoint-schedule)
    (kill-emacs-hook . harness-ade--on-exit)
    (harness-activity-hook . harness-ade--event)
    (harness-activity-hook . harness-ade-check-after-turn)
    (harness-activity-hook . harness-ade-board--activity)
    (harness-canvas-change-hook . harness-ade-board-notify)
    (harness-review-change-hook . harness-ade-review-notify)
    (harness-ade-state-change-hook . harness-ade--notify))
  "Global hooks owned by the ADE entry feature.")

(defun harness-ade-connect ()
  "Subscribe to current and future Harness views without opening any agent."
  (dolist (entry harness-ade--subscriptions)
    (add-hook (car entry) (cdr entry)))
  (harness-ade-tasks-register)
  (unless harness-view-function (setq harness-view-function #'harness-ade))
  (unless harness-find-function (setq harness-find-function #'harness-ade-find))
  (unless harness-task-create-function
    (setq harness-task-create-function #'harness-ade-tasks-create))
  (dolist (buf (reverse (buffer-list)))
    (with-current-buffer buf
      (when (or harness-ade--id (derived-mode-p 'harness-ade-compose-mode))
        (harness-ade-checkpoint-watch))
      (when (and harness-latest (not (memq buf harness-ade--buffers)))
        (harness-ade-report (car harness-latest) (cdr harness-latest))))))

(defun harness-ade-unload-function ()
  "Release ADE registrations without touching other providers or agents."
  (when harness-ade-checkpoint--timer
    (cancel-timer harness-ade-checkpoint--timer)
    (setq harness-ade-checkpoint--timer nil))
  (harness-ade--on-exit)
  (setq harness-ade--restoring nil)
  (dolist (entry harness-ade--subscriptions)
    (remove-hook (car entry) (cdr entry)))
  (dolist (owner (list harness-ade-tasks--owner harness-ade-review--owner harness-ade-spaces--owner))
    (when (buffer-live-p owner) (kill-buffer owner)))
  (when (eq harness-view-function #'harness-ade) (setq harness-view-function nil))
  (when (eq harness-find-function #'harness-ade-find) (setq harness-find-function nil))
  (when (eq harness-task-create-function #'harness-ade-tasks-create)
    (setq harness-task-create-function nil))
  (when-let* ((side (get-buffer harness-ade--name)))
    (with-current-buffer side (harness-ui-cancel-refresh)))
  (dolist (buf (buffer-list))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (when (or harness-ade--id (derived-mode-p 'harness-ade-compose-mode))
          (remove-hook 'after-change-functions #'harness-ade-checkpoint-schedule t)
          (remove-hook 'harness-chat-draft-change-hook #'harness-ade-checkpoint-schedule t)
          (remove-hook 'kill-buffer-hook #'harness-ade-checkpoint-schedule t))
        (when harness-ade--snooze (cancel-timer harness-ade--snooze))
        (remove-hook 'kill-buffer-hook #'harness-ade-forget t)
        (remove-hook 'change-major-mode-hook #'harness-ade-forget t))))
  (setq harness-ade--feed nil harness-ade--buffers nil harness-ade--after-load nil))

(harness-ade-connect)

(provide 'harness-ade)
;;; harness-ade.el ends here
