;;; harness-ade-board.el --- Every agent at a glance, attempts side by side -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; The board is one card per live agent: its state, turn time, model,
;; last check, latest activity and what it shows on its canvas.  Above
;; the cards, attempts at one task, each by its own agent in its own
;; worktree, compare by what they changed and how their check ended; the
;; best one is committed and merged into the repository it came from.
;; The board reads what is already in memory and never asks an agent.

;;; Code:

(require 'harness-canvas)
(require 'harness-jobs)
(require 'harness-ade-state)
(require 'harness-ade-check)
(require 'harness-ade-worktrees)
(declare-function harness-ade--visible "harness-ade" ())
(declare-function harness-ade--meta "harness-ade" (buf))
(declare-function harness-ade--item "harness-ade" ())
(declare-function harness-ade--enter-main "harness-ade" ())
(declare-function harness-ade-open "harness-ade" ())
(declare-function harness-ade-answer "harness-ade" ())
(declare-function harness-ade-stop "harness-ade" ())
(declare-function harness-ade-reply "harness-ade" ())
(declare-function harness-ade-changes "harness-ade" ())
(declare-function harness-ade-next-attention "harness-ade" ())

(defvar harness-ade--state)
(defvar harness-ade--summary)

(defconst harness-ade-board--name "*ADE board*")

(defvar harness-ade-board--attempts nil
  "Attempts, newest first: plists of :task :repo :base :branch :path :chat :stat.")
(defvar harness-ade-board--timer nil "Pending redraw that advances turn times.")
(defvar-local harness-ade-board--starts nil "Where each card or attempt begins.")

(defun harness-ade-board--state (buf)
  "Return the state of BUF as a glyph and a word."
  (with-current-buffer buf
    (if harness-answer-function (propertize "◆ Waiting" 'face 'warning)
      (pcase harness-ade--state
        ('working (propertize "▸ Working" 'face 'harness-ui-heading))
        ('failed (propertize "✗ Failed" 'face 'error))
        ('stopped (propertize "■ Stopped" 'face 'shadow))
        ((or 'ready 'review) (propertize "✓ Ready" 'face 'success))
        (_ (propertize "◦ Idle" 'face 'shadow))))))

(defun harness-ade-board--check (buf)
  "Return how the last check in BUF ended, as one glyph."
  (pcase (buffer-local-value 'harness-ade-check-result buf)
    ('passed (propertize "✓" 'face 'success))
    ('failed (propertize "✗" 'face 'error))
    (_ (propertize "·" 'face 'shadow))))

(defun harness-ade-board--attempts ()
  "Insert live attempts, grouped by task."
  (setq harness-ade-board--attempts
        (seq-filter (lambda (a) (buffer-live-p (plist-get a :chat))) harness-ade-board--attempts))
  (dolist (task (delete-dups (mapcar (lambda (a) (plist-get a :task)) harness-ade-board--attempts)))
    (insert "\n " (propertize "Attempts" 'face 'harness-ui-heading) "  "
            (propertize (truncate-string-to-width task 60 nil nil "…") 'face 'bold) "\n"
            (propertize (format "   %-11s %-22s %-6s %s\n" "State" "Changed" "Check" "Agent")
                        'face 'shadow))
    (dolist (attempt (reverse (seq-filter (lambda (a) (equal (plist-get a :task) task))
                                          harness-ade-board--attempts)))
      (let ((start (point)) (chat (plist-get attempt :chat)))
        (push start harness-ade-board--starts)
        (insert (format "   %-11s %-22s %-6s %s\n"
                        (harness-ade-board--state chat)
                        (or (plist-get attempt :stat) (propertize "…" 'face 'shadow))
                        (harness-ade-board--check chat)
                        (harness-ade-display-name chat)))
        (add-text-properties start (point) (list 'harness-item (list 'live chat)
                                                 'harness-ade-board-attempt attempt))))))

(defun harness-ade-board--card (buf width)
  "Insert the card of BUF, fitting WIDTH."
  (let ((start (point))
        (summary (buffer-local-value 'harness-ade--summary buf)))
    (push start harness-ade-board--starts)
    (insert (format "   %-11s " (harness-ade-board--state buf))
            (propertize (harness-ade-display-name buf) 'face 'bold)
            (propertize (harness-ade--meta buf) 'face 'shadow)
            (if (buffer-local-value 'harness-ade-check-result buf)
                (concat " · check " (harness-ade-board--check buf))
              "")
            "\n")
    (unless (string-empty-p summary)
      (insert "               " (propertize (truncate-string-to-width
                                 (replace-regexp-in-string "[\n\t]+" " " summary)
                                 (max 20 (- width 16)) nil nil "…")
                                'face 'shadow)
              "\n"))
    (pcase-dolist (`(,id . ,spec) (harness-canvas-items buf))
      (let ((from (point)))
        (insert (propertize (or (plist-get spec :title) id) 'face 'bold) "\n")
        (harness-canvas-insert buf spec)
        (indent-rigidly from (point) 15)))
    (insert "\n")
    (add-text-properties start (point) (list 'harness-item (list 'live buf)))))

(defun harness-ade-board--draw ()
  "Draw the board again, keeping point on the same agent."
  (let ((inhibit-read-only t)
        (at (cadr (get-text-property (point) 'harness-item)))
        (chats (seq-filter #'buffer-live-p (harness-ade--visible)))
        (width (window-body-width (get-buffer-window (current-buffer) t))))
    (setq harness-ade-board--starts nil)
    (erase-buffer)
    (harness-ade-board--attempts)
    (insert "\n " (propertize "Agents" 'face 'harness-ui-heading) "\n")
    (if chats
        (dolist (buf chats) (harness-ade-board--card buf (or width 80)))
      (insert (propertize "   No agents yet.  N starts one, M sends one task to several.\n"
                          'face 'shadow)))
    (setq harness-ade-board--starts (nreverse harness-ade-board--starts))
    (goto-char (or (and at (text-property-any (point-min) (point-max) 'harness-item (list 'live at)))
                   (car harness-ade-board--starts)
                   (point-min)))
    (when (and (cl-some (lambda (buf) (buffer-local-value 'harness-chat--busy buf)) chats)
               (not (timerp harness-ade-board--timer)))
      (setq harness-ade-board--timer
            (run-at-time 1 nil (lambda ()
                                 (setq harness-ade-board--timer nil)
                                 (harness-ade-board-notify)))))))

(defun harness-ade-board--header ()
  "Count agents by what they are doing."
  (let* ((chats (seq-filter #'buffer-live-p (harness-ade--visible)))
         (count (lambda (state) (seq-count (lambda (buf) (eq (buffer-local-value 'harness-ade--state buf)
                                                             state))
                                           chats)))
         (waiting (seq-count (lambda (buf) (buffer-local-value 'harness-answer-function buf)) chats)))
    (concat " " (propertize "Board" 'face 'harness-ui-heading)
            (format "   %d agents · %d working · %d waiting · %d failed"
                    (length chats) (funcall count 'working) waiting (funcall count 'failed)))))

(defun harness-ade-board-notify (&rest _)
  "Redraw a visible board once."
  (harness-ui-refresh-view (get-buffer harness-ade-board--name) #'harness-ade-board--draw
                           'harness-ade-board-mode))

(defun harness-ade-board--stat (attempt)
  "Count what ATTEMPT changed since it started, then redraw."
  (let* ((tree (file-name-as-directory (plist-get attempt :path)))
         (default-directory tree))
    (when (file-directory-p tree)
      (harness-process
       (list "git" "diff" "--numstat" (plist-get attempt :base))
       (lambda (status text)
         (when (eq status 0)
           (let ((files 0) (added 0) (removed 0))
             (dolist (line (split-string text "\n" t))
               (pcase (split-string line "\t")
                 (`(,a ,r . ,_) (cl-incf files) (cl-incf added (string-to-number a))
                  (cl-incf removed (string-to-number r)))))
             (let ((default-directory tree))
               (harness-process
		'("git" "ls-files" "--others" "--exclude-standard")
		(lambda (_ new)
                  (let ((new (length (split-string new "\n" t))))
                    (plist-put attempt :stat
                               (concat (propertize (format "+%d" added) 'face 'success) " "
                                       (propertize (format "−%d" removed) 'face 'error)
                                       (format " · %d files" (+ files new))))
                    (harness-ade-board-notify))))))))))))

(defun harness-ade-board--activity (state &rest _)
  "Recount the attempt in this buffer when its agent reaches STATE, then redraw."
  (when-let* ((attempt (and (memq state '(ready review failed stopped))
                            (seq-find (lambda (a) (eq (plist-get a :chat) (current-buffer)))
                                      harness-ade-board--attempts))))
    (harness-ade-board--stat attempt))
  (harness-ade-board-notify))

(defun harness-ade-board--slug (text)
  "Return a short name for branches and directories, made from TEXT."
  (let ((slug (string-trim (replace-regexp-in-string "[^a-z0-9]+" "-" (downcase text)) "-" "-")))
    (if (string-empty-p slug) "task" (truncate-string-to-width slug 24))))

(defun harness-ade-board--make (job count)
  "Make attempt number N of JOB, then the next one, up to COUNT.
JOB is a plist of :task :repo :base :slug :stamp and :n."
  (let* ((n (plist-get job :n))
         (name (format "%s-%s-%d" (plist-get job :slug) (plist-get job :stamp) n))
         (branch (concat "attempt/" name))
         (path (expand-file-name name (concat (directory-file-name (plist-get job :repo)) ".attempts/"))))
    (message "◆ Making attempt %d of %d…" n count)
    (harness-job
     "harness-ade-worktrees" 'harness-ade-worktrees--run
     (list 'create (plist-get job :repo) path branch harness-ade-worktree-arguments)
     (lambda (rows why)
       (if why (message "◆ Attempt %d could not start: %s" n why)
         (when-let* ((row (cl-find-if (lambda (r) (equal (cadr r) branch)) rows)))
           (setf (alist-get (car row) (harness-ade--field :trees) nil nil #'equal) branch)
           (harness-ade--save))
         (let ((chat (harness-chat-open path :app 'ade
                                        :name (generate-new-buffer-name
                                               (format "*ADE: %s · %d*" (plist-get job :slug) n)))))
           (harness-ade--manage chat)
           (push (list :task (plist-get job :task) :repo (plist-get job :repo)
                       :base (plist-get job :base) :branch branch :path path :chat chat)
                 harness-ade-board--attempts)
           (harness-chat-submit chat (plist-get job :task))
           (when (< n count)
             (harness-ade-board--make (plist-put (copy-sequence job) :n (1+ n)) count))))
       (harness-ade-board-notify)))))

(defun harness-ade-board-attempts (task count)
  "Give TASK to COUNT agents, each in a new worktree of this repository."
  (interactive (list (read-string "◆ Task for every attempt: ")
                     (read-number "◆ How many attempts: " 2)))
  (when (string-blank-p task) (user-error "Say what the agents should do"))
  (unless (<= 1 count 6) (user-error "From one to six attempts"))
  (harness-ade--ready)
  (let* ((buf (cadr (harness-ade--item)))
         (dir (if (buffer-live-p buf) (buffer-local-value 'default-directory buf) default-directory))
         (repo (or (locate-dominating-file dir ".git") (user-error "Not in a Git repository")))
         (default-directory (expand-file-name repo)))
    (when (file-remote-p default-directory) (user-error "Attempts need a local repository"))
    (harness-process
     '("git" "rev-parse" "HEAD")
     (lambda (status text)
       (if (not (eq status 0)) (message "◆ No commit to start from: %s" (string-trim text))
         (harness-ade-board--make
          (list :task task :repo default-directory :base (string-trim text) :n 1
                :slug (harness-ade-board--slug task) :stamp (format-time-string "%m%d%H%M"))
          count))))
    (harness-ade-board)))

(defun harness-ade-board-take ()
  "Commit the attempt at point and merge it into its repository."
  (interactive)
  (let* ((attempt (or (get-text-property (point) 'harness-ade-board-attempt)
                      (user-error "Move to an attempt first")))
         (branch (plist-get attempt :branch))
         (repo (plist-get attempt :repo)))
    (when (yes-or-no-p (format "◆ Commit %s and merge it into %s? "
                               branch (abbreviate-file-name repo)))
      (let* ((tree (file-name-as-directory (plist-get attempt :path)))
             (default-directory tree))
        (harness-process
         '("git" "add" "-A")
         (lambda (_ _)
           (let ((default-directory tree))
             (harness-process
              (list "git" "commit" "-q" "-m" (plist-get attempt :task))
              (lambda (_ _)
		(let ((default-directory repo))
                  (harness-process
                   (list "git" "merge" "--no-edit" branch)
                   (lambda (status text)
                     (message (if (eq status 0) "◆ Merged %s" "◆ Merge of %s failed: %s")
                              branch (string-trim text))))))))))))))

(defun harness-ade-board--move (forward)
  "Go to the next card or attempt, or the previous one unless FORWARD."
  (let ((target (if forward
                    (seq-find (lambda (s) (> s (point))) harness-ade-board--starts)
                  (car (last (seq-filter (lambda (s) (< s (line-beginning-position)))
                                         harness-ade-board--starts))))))
    (if target (goto-char target) (message "◆ No more agents"))))

(defun harness-ade-board-next ()
  "Go to the next agent."
  (interactive)
  (harness-ade-board--move t))

(defun harness-ade-board-previous ()
  "Go to the previous agent."
  (interactive)
  (harness-ade-board--move nil))

(defun harness-ade-board--actions ()
  "List what can be done from the board."
  (append
   (when (harness-ade--item)
     '(("Open agent" . harness-ade-open) ("Answer" . harness-ade-answer)
       ("Reply" . harness-ade-reply) ("Stop" . harness-ade-stop)
       ("Changes" . harness-ade-changes)))
   (when (get-text-property (point) 'harness-ade-board-attempt)
     '(("Take this attempt" . harness-ade-board-take)))
   '(("Same task to several agents" . harness-ade-board-attempts)
     ("Next waiting" . harness-ade-next-attention) ("Close" . quit-window))))

(defvar harness-ade-board-mode-map
  (let ((map (make-sparse-keymap)))
    (dolist (pair '(("RET" . harness-ade-open) ("y" . harness-ade-answer) ("r" . harness-ade-reply)
                    ("x" . harness-ade-stop) ("d" . harness-ade-changes) ("a" . harness-ade-next-attention)
                    ("M" . harness-ade-board-attempts) ("t" . harness-ade-board-take)
                    ("?" . harness-ui-choose) ("g" . revert-buffer)))
      (define-key map (kbd (car pair)) (cdr pair)))
    (harness-ui-list-keys map #'harness-ade-board-next #'harness-ade-board-previous)
    map)
  "Keys of the board.")

(define-derived-mode harness-ade-board-mode special-mode "Board"
  "Every live agent at a glance; attempts at one task side by side.
\\{harness-ade-board-mode-map}"
  (setq-local truncate-lines t indent-tabs-mode nil
              revert-buffer-function (lambda (&rest _)
                                       (mapc #'harness-ade-board--stat harness-ade-board--attempts)
                                       (harness-ade-board--draw))
              harness-ui-actions #'harness-ade-board--actions
              harness-ui-target #'harness-ade--item
              header-line-format '(:eval (harness-ade-board--header))
              mode-line-format
              (harness-ui-bar
               '(("?" "actions" harness-ui-choose) ("RET" "open" harness-ade-open)
                 ("y" "answer" harness-ade-answer) ("x" "stop" harness-ade-stop)
                 ("d" "changes" harness-ade-changes) ("M" "attempts" harness-ade-board-attempts)
                 ("t" "take" harness-ade-board-take) ("q" "close" quit-window))))
  (harness-ui-no-line-numbers))

;;;###autoload
(defun harness-ade-board ()
  "Show every live agent at a glance in the main window."
  (interactive)
  (harness-ade--load)
  (harness-ade--enter-main)
  (select-window (harness-ui-main-window))
  (pop-to-buffer-same-window (get-buffer-create harness-ade-board--name))
  (unless (derived-mode-p 'harness-ade-board-mode) (harness-ade-board-mode))
  (harness-ade-board--draw))

(provide 'harness-ade-board)
;;; harness-ade-board.el ends here
