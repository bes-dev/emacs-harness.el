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
(require 'subr-x)
(require 'emacs-harness)
(require 'emacs-harness-ui)
(require 'emacs-harness-chat)
(require 'emacs-ade-state)
(require 'emacs-ade-worktrees)

(defconst emacs-ade--name "*Harness workspace*")
(defvar emacs-ade--buffers nil "Live views in creation order.")
(defvar emacs-ade--feed nil "Recent bounded message excerpts.")
(defvar-local emacs-ade--state nil "Current state of this view.")
(defvar-local emacs-ade--summary "" "Latest one-line activity.")
(defvar-local emacs-ade--since nil "Time attention first became necessary.")
(defvar-local emacs-ade--unread 0 "Unseen completions.")
(defvar-local emacs-ade--rows nil "Rendered targets in display order.")

(defvar emacs-ade--indicator "" "Cached attention count.")

(defun emacs-ade--notify ()
  "Schedule at most one update for the visible sidebar."
  (let ((count (cl-count-if
                (lambda (buf)
                  (and (buffer-live-p buf)
                       (buffer-local-value 'emacs-ade--since buf)))
                emacs-ade--buffers)))
    (setq emacs-ade--indicator
          (if (zerop count) "" (format " Agents[%d]" count)))
    (force-mode-line-update t))
  (when-let* ((view (get-buffer emacs-ade--name))
              ((get-buffer-window view t)))
    (with-current-buffer view
      (when (derived-mode-p 'emacs-ade-sidebar-mode)
        (emacs-harness-ui-request-refresh #'emacs-ade--idle-refresh 0.1)))))

(defun emacs-ade--idle-refresh ()
  "Refresh only outside an active selection or search."
  (when (get-buffer-window (current-buffer) t)
    (if (or (bound-and-true-p isearch-mode) (use-region-p) (active-minibuffer-window))
        (add-hook 'post-command-hook #'emacs-ade--resume nil t)
      (emacs-ade-refresh))))

(defun emacs-ade--resume ()
  "Resume rendering after a local interaction."
  (unless (or (bound-and-true-p isearch-mode) (use-region-p) (active-minibuffer-window))
    (remove-hook 'post-command-hook #'emacs-ade--resume t)
    (emacs-ade--notify)))

(defun emacs-ade-forget ()
  "Remove this conversation and all its excerpts."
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
      (push (list buf author emacs-ade--summary
                  (and position (copy-marker position)))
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

(defun emacs-ade--waiting ()
  "Return live views needing attention, oldest first."
  (let ((age (lambda (buf) (buffer-local-value 'emacs-ade--since buf))))
    (sort (cl-loop for buf in emacs-ade--buffers
                   when (and (buffer-live-p buf) (funcall age buf)) collect buf)
          (lambda (a b) (< (funcall age a) (funcall age b))))))

(defun emacs-ade--item ()
  "Return the target at point, including its identity within this view."
  (get-text-property (point) 'harness-item))

(defun emacs-ade--target (item)
  "Resolve ITEM to its buffer, checking that the same view is still active."
  (let ((buf (nth 1 item)))
    (unless (and (buffer-live-p buf) (memq buf emacs-ade--buffers)
                 (or (not (eq (car item) 'feed))
                     (memq (nth 2 item) emacs-ade--feed)))
      (user-error "Select a live conversation"))
    buf))

(defun emacs-ade--visit (item)
  "Visit ITEM, restoring the ordinary work area when leaving a sidebar."
  (let* ((buf (emacs-ade--target item))
         (marker (nth 3 (nth 2 item))))
    (when (derived-mode-p 'emacs-ade-sidebar-mode) (quit-window))
    (if (window-live-p (get-buffer-window buf))
        (select-window (get-buffer-window buf))
      (pop-to-buffer buf))
    (when (and marker (eq (marker-buffer marker) buf))
      (goto-char marker))
    (unless marker (emacs-ade-read))))

(defun emacs-ade-open ()
  "Visit the selected conversation or excerpt."
  (interactive)
  (emacs-ade--visit (emacs-ade--item)))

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
            (buffer-name))))

(defun emacs-ade--row (kind buf &optional event)
  "Render a KIND row for BUF or a specific EVENT."
  (let ((start (point)) (item (list kind buf event))
        (number (and (eq kind 'live)
                     (cl-position buf emacs-ade--buffers))))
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
  (let ((item (emacs-ade--item))
        (top (get-text-property (min (window-start (get-buffer-window (current-buffer)))
                                     (point-max)) 'harness-item))
        (live (cl-remove-if-not #'buffer-live-p emacs-ade--buffers))
        (waiting (emacs-ade--waiting))
        (inhibit-read-only t))
    (setq emacs-ade--marks
          (cl-remove-if-not (lambda (buf) (memq buf live)) emacs-ade--marks)
          emacs-ade--rows nil)
    (erase-buffer)
    (when emacs-ade--state-error (insert (propertize emacs-ade--state-error 'face 'error) "\n"))
    (when (consp emacs-ade--loaded) (insert " Loading metadata…\n"))
    (when (or emacs-ade--catalog emacs-ade--groups)
      (insert (format " R saved %d · L groups %d%s\n"
                      (length emacs-ade--catalog) (length emacs-ade--groups)
                      (if emacs-ade--active-group (concat " · " emacs-ade--active-group) ""))))
    (when (and (not emacs-ade--group) emacs-ade--groups)
      (insert (propertize (concat " " (mapconcat #'car emacs-ade--groups " · ") "\n")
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
      (let (dirs)
        (dolist (buf live)
          (let ((dir (buffer-local-value 'default-directory buf)))
            (push buf (alist-get dir dirs nil nil #'equal))))
        (dolist (entry (nreverse dirs))
          (insert "\n" (propertize (concat " " (abbreviate-file-name (car entry)))
                                   'face 'font-lock-keyword-face) "\n")
          (dolist (buf (nreverse (cdr entry)))
            (emacs-ade--row 'live buf)))))
    (unless emacs-ade--rows
      (insert (if emacs-ade--group " No messages yet. G returns.\n"
                " No conversations yet. M-x emacs-harness opens a chat.\n")))
    (setq emacs-ade--rows (nreverse emacs-ade--rows))
    (let ((row (or (rassoc item emacs-ade--rows)
                   (cl-find (cadr item) emacs-ade--rows :key #'caddr)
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
    (when (y-or-n-p (format "Stop work in %s? " (buffer-name buf)))
      (with-current-buffer (emacs-ade--target item) (funcall fn)))))

;;;###autoload
(defun emacs-ade-find ()
  "Select a conversation by directory, name or recent message excerpt."
  (interactive)
  (let (items)
    (dolist (buf emacs-ade--buffers)
      (when (buffer-live-p buf)
        (push (cons (format "%s  %s  %s" (emacs-ade--label buf)
                            (buffer-local-value 'default-directory buf)
                            (buffer-local-value 'emacs-ade--summary buf))
                    (list 'live buf)) items)))
    (cl-loop for event in emacs-ade--feed for i from 1
             do (push (cons (format "%s  %s  %s  #%d" (buffer-name (car event))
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
          (owner (and item (emacs-ade--target item))))
     (list (read-directory-name "Project or worktree: "
                                (if owner (buffer-local-value 'default-directory owner)
                                  default-directory)
                                nil t)
           (read-string "Chat name: "))))
  (emacs-ade--ready)
  (when (string-blank-p name) (user-error "Name this chat first"))
  (when (derived-mode-p 'emacs-ade-sidebar-mode) (quit-window))
  (require 'emacs-harness-chat)
  (let ((buf (emacs-harness-chat-open
              directory :name (generate-new-buffer-name (format "*ADE: %s*" name)))))
    (emacs-ade--manage buf)
    (pop-to-buffer buf)))

(defun emacs-ade-number (number)
  "Visit live conversation NUMBER as printed in the sidebar."
  (interactive (list (- last-command-event ?0)))
  (let ((buf (and (> number 0) (nth (1- number) emacs-ade--buffers))))
    (unless (buffer-live-p buf) (user-error "No conversation %d" number))
    (emacs-ade--visit (list 'live buf))))

(defun emacs-ade-cycle (&optional step)
  "Cycle by STEP through live conversations in registration order."
  (interactive "p")
  (let* ((views emacs-ade--buffers)
         (index (cl-position (current-buffer) views)))
    (unless views (user-error "No conversations"))
    (emacs-ade-number
     (1+ (if index (mod (+ index (or step 1)) (length views)) 0)))))

(defun emacs-ade-cycle-back ()
  "Cycle backward through live conversations."
  (interactive)
  (emacs-ade-cycle -1))

(defun emacs-ade--actions ()
  "Return actions for the selected item."
  (let ((buf (cadr (emacs-ade--item))))
    (append
     (when (buffer-live-p buf)
       (append
        '(("Visit" . emacs-ade-open)
          ("Mark for group" . emacs-ade-mark))
        (when (buffer-local-value 'emacs-harness-answer-function buf)
          '(("Answer pending question" . emacs-ade-answer)))
        (when (buffer-local-value 'emacs-harness-reply-function buf)
          '(("Reply in original chat" . emacs-ade-reply)))
        (when (buffer-local-value 'emacs-harness-stop-function buf)
          '(("Stop this task" . emacs-ade-stop)))))
     '(("Manage worktrees" . emacs-ade-worktrees)
       ("Save group" . emacs-ade-save-group)
       ("Load group" . emacs-ade-load-group)
       ("Delete group" . emacs-ade-delete-group)
       ("Save workspace" . emacs-ade-save-workspace)
       ("Restore workspace" . emacs-ade-restore-workspace)
       ("Resume saved chat" . emacs-ade-restore)
       ("Forget saved chat" . emacs-ade-forget-chat)
       ("Write to marked chats" . emacs-ade-compose)
       ("New chat" . emacs-ade-new)
       ("Search" . emacs-ade-find)
       ("Toggle group" . emacs-ade-group)
       ("Longest waiting" . emacs-ade-next-attention)
       ("Close" . quit-window)))))

(defun emacs-ade--numbers (map)
  "Install the numbered shortcuts on MAP."
  (dotimes (index 9)
    (define-key map (number-to-string (1+ index)) #'emacs-ade-number)))

(defvar emacs-ade-sidebar-mode-map
  (let ((map (make-sparse-keymap)))
    (emacs-ade--numbers map)
    (dolist (pair '(("n" . emacs-ade-next)
                    ("p" . emacs-ade-previous)
                    ("a" . emacs-ade-next-attention)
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
                    ("C-c C-l" . emacs-ade)
                    ("C-c ?" . emacs-harness-ui-choose)
                    ("?" . emacs-harness-ui-choose)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Keys for live conversations.")

(define-derived-mode emacs-ade-sidebar-mode special-mode "Agents"
  "Browse live agent buffers.  Mark with m and toggle group feed with G.
\\{emacs-ade-sidebar-mode-map}"
  (setq-local emacs-harness-ui-actions #'emacs-ade--actions
              truncate-lines t
              header-line-format " Agents   a needs you   s find   ? keys"
              mode-line-format " n/p  RET open  m mark  G group  q back")
  (hl-line-mode 1))

;;;###autoload
(defun emacs-ade ()
  "Show the keyboard sidebar, or return to the originating window."
  (interactive)
  (emacs-ade--load)
  (if (derived-mode-p 'emacs-ade-sidebar-mode)
      (quit-window)
    (let* ((view (get-buffer-create emacs-ade--name))
           (wide (>= (window-body-width) 116))
           (win (display-buffer
                 view `((display-buffer-reuse-window emacs-harness-ui--side
                                                     display-buffer-pop-up-window)
                        (side . ,(if wide 'left 'bottom))
                        ,(if wide '(window-width . 42) '(window-height . 12))))))
      (when (window-live-p win)
        (select-window win)
        (unless (derived-mode-p 'emacs-ade-sidebar-mode)
          (emacs-ade-sidebar-mode))
        (emacs-ade-refresh)))))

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

(defun emacs-ade-connect ()
  "Subscribe to current and future Harness views without opening any agent."
  (add-hook 'emacs-harness-activity-hook #'emacs-ade--event)
  (setq emacs-harness-view-function #'emacs-ade
        emacs-harness-find-function #'emacs-ade-find)
  (dolist (buf (reverse (buffer-list)))
    (with-current-buffer buf
      (when (and emacs-harness-latest (not (memq buf emacs-ade--buffers)))
        (emacs-ade-report (car emacs-harness-latest) (cdr emacs-harness-latest))))))

(emacs-ade-connect)

(provide 'emacs-ade)
;;; emacs-ade.el ends here
