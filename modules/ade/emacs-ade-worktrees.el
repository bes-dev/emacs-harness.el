;;; emacs-ade-worktrees.el --- Linked worktrees for agent chats -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Git discovery and changes run in a batch worker.  Removing a tree
;; never removes its branch and is limited to clean, managed directories.

;;; Code:

(require 'emacs-ade-state)
(require 'emacs-ade-files)
(require 'tabulated-list)

(declare-function emacs-ade-new "emacs-ade" (directory name))
(declare-function emacs-ade--item "emacs-ade" ())

(defvar-local emacs-ade-worktrees--ticket nil "Current listing request.")
(defvar emacs-ade-worktrees--busy nil "Active worktree mutation, if any.")

(defun emacs-ade-worktrees--git (&rest args)
  "Run Git with ARGS in the worker's current directory."
  (with-temp-buffer
    (unless (eql 0 (apply #'process-file "git" nil t nil args))
      (error "%s" (string-trim (buffer-string))))
    (buffer-string)))

(defun emacs-ade-worktrees--list ()
  "Read all linked worktrees from Git, including unmanaged ones."
  (mapcar
   (lambda (item)
     (let ((fields (split-string item "\0" t)))
       (list (string-remove-prefix "worktree " (car fields))
             (or (cl-loop for field in fields
                          when (string-prefix-p "branch refs/heads/" field)
                          return (string-remove-prefix "branch refs/heads/" field))
                 "(detached)")
             (cl-loop for field in fields
                      thereis (string-prefix-p "locked" field)))))
   (split-string (emacs-ade-worktrees--git "worktree" "list" "--porcelain" "-z")
                 "\0\0" t)))

(defun emacs-ade-worktrees--run (job)
  "Perform a local worktree JOB in a worker and return the new listing."
  (pcase-let* ((`(,action ,dir ,path ,branch) job)
               (default-directory (file-name-as-directory dir)))
    (pcase action
      ((or 'create 'attach)
       (when (or (file-exists-p path) (file-symlink-p path))
         (error "Destination already exists"))
       (emacs-ade-worktrees--git "check-ref-format" "--branch" branch)
       (if (eq action 'attach)
           (progn
             (emacs-ade-worktrees--git "show-ref" "--verify" (concat "refs/heads/" branch))
             (emacs-ade-worktrees--git "worktree" "add" "--" path branch))
         (emacs-ade-worktrees--git "worktree" "add" "-b" branch "--" path "HEAD")))
      ('remove
       (let ((row (assoc path (cdr (emacs-ade-worktrees--list)))))
         (unless (and row (equal branch (cadr row)) (not (nth 2 row)))
           (error "Not the original linked worktree, or locked"))
         (let ((default-directory (file-name-as-directory path)))
           (unless (string-empty-p
                    (emacs-ade-worktrees--git "status" "--porcelain" "--ignored"
                                              "--untracked-files=all"))
             (error "Worktree contains changes, untracked or ignored files")))
         (emacs-ade-worktrees--git "worktree" "remove" "--" path)))
      ('list nil)
      (_ (error "Unknown worktree action")))
    (emacs-ade-worktrees--list)))

(defun emacs-ade-worktrees--display (rows)
  "Update this worktree table from ROWS, preserving the selected path."
  (setq tabulated-list-entries
        (mapcar (lambda (row)
                  (let ((path (car row)))
                    (list path (vector (cond ((nth 2 row) "locked")
                                             ((assoc path emacs-ade--trees) "managed")
                                             (t "external"))
                                       (cadr row) (abbreviate-file-name path)))))
                rows))
  (tabulated-list-print t))

(defun emacs-ade-worktrees--request (action &optional path branch)
  "Schedule ACTION for PATH and BRANCH and update the originating view."
  (emacs-ade--ready)
  (when (or (file-remote-p default-directory) (and path (file-remote-p path)))
    (user-error "Worktrees require local paths"))
  (when emacs-ade-worktrees--busy (user-error "A worktree change is in progress"))
  (let* ((view (current-buffer))
         (directory default-directory)
         (job (list action directory path branch)))
    (setq emacs-ade-worktrees--ticket job)
    (unless (eq action 'list) (setq emacs-ade-worktrees--busy job))
    (message "Git worktree · %s…" action)
    (emacs-harness-job
     "emacs-ade-worktrees" 'emacs-ade-worktrees--run job
     (lambda (rows why)
       (when (eq emacs-ade-worktrees--busy job) (setq emacs-ade-worktrees--busy nil))
       (if why (message "Worktree operation failed: %s" why)
         (unless (eq action 'list)
           (if (eq action 'remove)
               (setq emacs-ade--trees (assoc-delete-all path emacs-ade--trees))
             (let ((row (cl-find-if (lambda (r) (equal (cadr r) branch)) rows)))
               (when row
                 (setf (alist-get (car row) emacs-ade--trees nil nil #'equal) branch))))
           (emacs-ade--save))
         (when (buffer-live-p view)
           (with-current-buffer view
             (when (eq job emacs-ade-worktrees--ticket)
               (emacs-ade-worktrees--display rows))))
         (message "Git worktree · %s complete" action))))))

(defun emacs-ade-worktrees-refresh (&rest _)
  "Reload the current worktree list."
  (interactive)
  (emacs-ade-worktrees--request 'list))

(defun emacs-ade-worktrees-add (path branch &optional existing)
  "Add linked PATH for a new BRANCH, or attach EXISTING with a prefix."
  (interactive (list (read-directory-name "New worktree directory: ")
                     (read-string (if current-prefix-arg "Existing branch: " "New branch: "))
                     current-prefix-arg))
  (when (or (string-blank-p branch) (string-prefix-p "-" branch))
    (user-error "Choose a branch name"))
  (emacs-ade-worktrees--request (if existing 'attach 'create)
                                (directory-file-name (expand-file-name path)) branch))

(defun emacs-ade-worktrees-remove ()
  "Remove a clean managed worktree, keeping its branch."
  (interactive)
  (let* ((path (or (tabulated-list-get-id) (user-error "Select a worktree")))
         (branch (cdr (assoc path emacs-ade--trees)))
         (dir (file-name-as-directory path)))
    (unless branch (user-error "Only worktrees created here can be removed"))
    (dolist (buf (buffer-list))
      (with-current-buffer buf
        (when (and (or buffer-file-name (derived-mode-p 'emacs-harness-chat-mode 'shell-mode))
                   (string-prefix-p dir (expand-file-name (or buffer-file-name default-directory))))
          (user-error "Close %s before removing the worktree" (buffer-name)))))
    (when (yes-or-no-p (format "Remove clean worktree %s and keep branch %s? " path branch))
      (emacs-ade-worktrees--request 'remove path branch))))

(defun emacs-ade-worktrees-visit ()
  "Open the selected directory in Dired."
  (interactive)
  (dired (or (tabulated-list-get-id) (user-error "Select a worktree"))))

(defun emacs-ade-worktrees-chat (name)
  "Start a chat named NAME in the selected worktree."
  (interactive "sChat name: ")
  (emacs-ade-new (or (tabulated-list-get-id) (user-error "Select a worktree")) name))

(defun emacs-ade-worktrees-shell ()
  "Open a shell in the selected worktree."
  (interactive)
  (emacs-ade-files-shell (or (tabulated-list-get-id) (user-error "Select a worktree"))))

(defun emacs-ade-worktrees-changes ()
  "Show Git status and diffs in the selected worktree."
  (interactive)
  (emacs-ade-files-show (file-name-as-directory
                         (or (tabulated-list-get-id) (user-error "Select a worktree"))) t))

(defvar emacs-ade-worktrees-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (dolist (pair '(("n" . next-line) ("p" . previous-line)
                    ("+" . emacs-ade-worktrees-add) ("d" . emacs-ade-worktrees-remove)
                    ("c" . emacs-ade-worktrees-chat) ("RET" . emacs-ade-worktrees-visit)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Keymap for linked worktrees.")

(define-key emacs-ade-worktrees-mode-map "!" #'emacs-ade-worktrees-shell)
(define-key emacs-ade-worktrees-mode-map "v" #'emacs-ade-worktrees-changes)
(define-key emacs-ade-worktrees-mode-map "N" #'emacs-ade-worktrees-add)
(emacs-harness-ui-list-keys emacs-ade-worktrees-mode-map #'emacs-harness-ui-next-row
                            #'emacs-harness-ui-previous-row)

(defun emacs-ade-worktrees--actions ()
  "List operations for the selected worktree."
  (let ((path (tabulated-list-get-id)))
    (append
     (when path
       '(("Visit directory" . emacs-ade-worktrees-visit)
         ("New chat here" . emacs-ade-worktrees-chat)
         ("Changes and diffs" . emacs-ade-worktrees-changes)
         ("Worktree shell" . emacs-ade-worktrees-shell)))
     (unless emacs-ade-worktrees--busy
       (append '(("Add worktree" . emacs-ade-worktrees-add)
                 ("Refresh" . revert-buffer))
               (when (and path (equal (aref (tabulated-list-get-entry) 0) "managed"))
                 '(("Remove clean worktree" . emacs-ade-worktrees-remove)))))
     '(("Close" . quit-window)))))

(define-derived-mode emacs-ade-worktrees-mode tabulated-list-mode "Worktrees"
  "Manage linked worktrees without changing the branch in the main directory."
  (setq tabulated-list-format [("State" 10 t) ("Branch" 24 t) ("Path" 0 t)]
        revert-buffer-function #'emacs-ade-worktrees-refresh
        mode-line-format
        (emacs-harness-ui-bar
         '(("?" "actions" emacs-harness-ui-choose) ("RET" "visit" emacs-ade-worktrees-visit)
           ("+" "new" emacs-ade-worktrees-add) ("c" "chat" emacs-ade-worktrees-chat)
           ("g" "refresh" revert-buffer) ("q" "back" quit-window))))
  (setq-local emacs-harness-ui-target #'tabulated-list-get-id
              emacs-harness-ui-actions #'emacs-ade-worktrees--actions)
  (tabulated-list-init-header))

;;;###autoload
(defun emacs-ade-worktrees (directory)
  "List worktrees for DIRECTORY without opening a new chat."
  (interactive
   (list (let ((buf (cadr (emacs-ade--item))))
           (if (buffer-live-p buf) (buffer-local-value 'default-directory buf)
             (read-directory-name "Repository: " nil nil t)))))
  (let ((dir (file-name-as-directory (expand-file-name directory))))
    (pop-to-buffer (get-buffer-create (format "*Worktrees: %s*" (abbreviate-file-name dir))))
    (emacs-ade-worktrees-mode)
    (setq default-directory dir)
    (emacs-ade-worktrees-refresh)))

(provide 'emacs-ade-worktrees)
;;; emacs-ade-worktrees.el ends here
