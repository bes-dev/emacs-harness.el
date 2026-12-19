;;; harness-ade-worktrees.el --- Linked worktrees for agent chats -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Git discovery and changes run in a batch worker.  Removing a tree
;; never removes its branch and is limited to clean, managed directories.

;;; Code:

(require 'harness-ade-state)
(require 'harness-ade-files)
(require 'tabulated-list)

(declare-function harness-ade-new "harness-ade" (directory name))
(declare-function harness-ade--item "harness-ade" ())

(defvar-local harness-ade-worktrees--ticket nil "Current listing request.")
(defvar harness-ade-worktrees--busy nil "Active worktree mutation, if any.")

(defun harness-ade-worktrees--git (&rest args)
  "Run Git with ARGS in the worker's current directory."
  (with-temp-buffer
    (unless (eql 0 (apply #'process-file "git" nil t nil args))
      (error "%s" (string-trim (buffer-string))))
    (buffer-string)))

(defun harness-ade-worktrees--list ()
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
   (split-string (harness-ade-worktrees--git "worktree" "list" "--porcelain" "-z")
                 "\0\0" t)))

(defcustom harness-ade-worktree-arguments nil
  "More arguments for `git worktree add' when ADE makes a worktree.
Such as (\"--no-checkout\") for a sparse checkout to set up after."
  :type '(repeat string) :group 'harness-ade)

(defun harness-ade-worktrees--run (job)
  "Perform a local worktree JOB in a worker and return the new listing."
  (pcase-let* ((`(,action ,dir ,path ,branch ,arguments) job)
               (default-directory (file-name-as-directory dir)))
    (pcase action
      ((or 'create 'attach)
       (when (or (file-exists-p path) (file-symlink-p path))
         (error "Destination already exists"))
       (harness-ade-worktrees--git "check-ref-format" "--branch" branch)
       (if (eq action 'attach)
           (progn
             (harness-ade-worktrees--git "show-ref" "--verify" (concat "refs/heads/" branch))
             (apply #'harness-ade-worktrees--git "worktree" "add"
                    (append arguments (list "--" path branch))))
         (apply #'harness-ade-worktrees--git "worktree" "add"
                (append arguments (list "-b" branch "--" path "HEAD")))))
      ('remove
       (let ((row (assoc path (cdr (harness-ade-worktrees--list)))))
         (unless (and row (equal branch (cadr row)) (not (nth 2 row)))
           (error "Not the original linked worktree, or locked"))
         (let ((default-directory (file-name-as-directory path)))
           (unless (string-empty-p
                    (harness-ade-worktrees--git "status" "--porcelain" "--ignored"
                                              "--untracked-files=all"))
             (error "Worktree contains changes, untracked or ignored files")))
         (harness-ade-worktrees--git "worktree" "remove" "--" path)))
      ('list nil)
      (_ (error "Unknown worktree action")))
    (harness-ade-worktrees--list)))

(defun harness-ade-worktrees--display (rows)
  "Update this worktree table from ROWS, preserving the selected path."
  (setq tabulated-list-entries
        (mapcar (lambda (row)
                  (let ((path (car row)))
                    (list path (vector (cond ((nth 2 row) "locked")
                                             ((assoc path (harness-ade--field :trees)) "managed")
                                             (t "external"))
                                       (cadr row) (abbreviate-file-name path)))))
                rows))
  (harness-ui-print-rows))

(defun harness-ade-worktrees--request (action &optional path branch)
  "Schedule ACTION for PATH and BRANCH and update the originating view."
  (harness-ade--ready)
  (when (or (file-remote-p default-directory) (and path (file-remote-p path)))
    (user-error "Worktrees require local paths"))
  (when harness-ade-worktrees--busy (user-error "A worktree change is in progress"))
  (let* ((view (current-buffer))
         (directory default-directory)
         (job (list action directory path branch harness-ade-worktree-arguments)))
    (setq harness-ade-worktrees--ticket job)
    (unless (eq action 'list) (setq harness-ade-worktrees--busy job))
    (message "Git worktree · %s…" action)
    (harness-job
     "harness-ade-worktrees" 'harness-ade-worktrees--run job
     (lambda (rows why)
       (when (eq harness-ade-worktrees--busy job) (setq harness-ade-worktrees--busy nil))
       (if why (message "Worktree operation failed: %s" why)
         (unless (eq action 'list)
           (if (eq action 'remove)
               (setf (harness-ade--field :trees) (assoc-delete-all path (harness-ade--field :trees)))
             (let ((row (cl-find-if (lambda (r) (equal (cadr r) branch)) rows)))
               (when row
                 (setf (alist-get (car row) (harness-ade--field :trees) nil nil #'equal) branch))))
           (harness-ade--save))
         (when (buffer-live-p view)
           (with-current-buffer view
             (when (eq job harness-ade-worktrees--ticket)
               (harness-ade-worktrees--display rows))))
         (message "Git worktree · %s complete" action))))))

(defun harness-ade-worktrees-refresh (&rest _)
  "Reload the current worktree list."
  (interactive)
  (harness-ade-worktrees--request 'list))

(defun harness-ade-worktrees-add (path branch &optional existing)
  "Add linked PATH for a new BRANCH, or attach EXISTING with a prefix."
  (interactive (list (read-directory-name "New worktree directory: ")
                     (read-string (if current-prefix-arg "Existing branch: " "New branch: "))
                     current-prefix-arg))
  (when (or (string-blank-p branch) (string-prefix-p "-" branch))
    (user-error "Choose a branch name"))
  (harness-ade-worktrees--request (if existing 'attach 'create)
                                (directory-file-name (expand-file-name path)) branch))

(defun harness-ade-worktrees-remove ()
  "Remove a clean managed worktree, keeping its branch."
  (interactive)
  (let* ((path (or (tabulated-list-get-id) (user-error "Select a worktree")))
         (branch (cdr (assoc path (harness-ade--field :trees))))
         (dir (file-name-as-directory path)))
    (unless branch (user-error "Only worktrees created here can be removed"))
    (dolist (buf (buffer-list))
      (with-current-buffer buf
        (when (and (or buffer-file-name (derived-mode-p 'harness-chat-mode 'shell-mode))
                   (string-prefix-p dir (expand-file-name (or buffer-file-name default-directory))))
          (user-error "Close %s before removing the worktree" (buffer-name)))))
    (when (yes-or-no-p (format "Remove clean worktree %s and keep branch %s? " path branch))
      (harness-ade-worktrees--request 'remove path branch))))

(defun harness-ade-worktrees-visit ()
  "Open the selected directory in Dired."
  (interactive)
  (dired (or (tabulated-list-get-id) (user-error "Select a worktree"))))

(defun harness-ade-worktrees-chat (name)
  "Start a chat named NAME in the selected worktree."
  (interactive "sChat name: ")
  (harness-ade-new (or (tabulated-list-get-id) (user-error "Select a worktree")) name))

(defun harness-ade-worktrees-shell ()
  "Open a shell in the selected worktree."
  (interactive)
  (harness-ade-files-shell (or (tabulated-list-get-id) (user-error "Select a worktree"))))

(defun harness-ade-worktrees-changes ()
  "Show Git status and diffs in the selected worktree."
  (interactive)
  (harness-ade-files-show (file-name-as-directory
                         (or (tabulated-list-get-id) (user-error "Select a worktree"))) t))

(defvar harness-ade-worktrees-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map harness-ui-rows-mode-map)
    (dolist (pair '(("+" . harness-ade-worktrees-add) ("d" . harness-ade-worktrees-remove)
                    ("c" . harness-ade-worktrees-chat) ("RET" . harness-ade-worktrees-visit)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Keymap for linked worktrees.")

(define-key harness-ade-worktrees-mode-map "!" #'harness-ade-worktrees-shell)
(define-key harness-ade-worktrees-mode-map "v" #'harness-ade-worktrees-changes)
(define-key harness-ade-worktrees-mode-map "N" #'harness-ade-worktrees-add)


(defun harness-ade-worktrees--actions ()
  "List operations for the selected worktree."
  (let ((path (tabulated-list-get-id)))
    (append
     (when path
       '(("Visit directory" . harness-ade-worktrees-visit)
         ("New chat here" . harness-ade-worktrees-chat)
         ("Changes and diffs" . harness-ade-worktrees-changes)
         ("Worktree shell" . harness-ade-worktrees-shell)))
     (unless harness-ade-worktrees--busy
       (append '(("Add worktree" . harness-ade-worktrees-add)
                 ("Refresh" . revert-buffer))
               (when (and path (equal (aref (tabulated-list-get-entry) 0) "managed"))
                 '(("Remove clean worktree" . harness-ade-worktrees-remove)))))
     '(("Close" . quit-window)))))

(define-derived-mode harness-ade-worktrees-mode harness-ui-rows-mode "Worktrees"
  "Manage linked worktrees without changing the branch in the main directory."
  (setq tabulated-list-format [("State" 10 t) ("Branch" 24 t) ("Path" 0 t)]
        revert-buffer-function #'harness-ade-worktrees-refresh
        mode-line-format
        (harness-ui-bar
         '(("?" "actions" harness-ui-choose) ("RET" "visit" harness-ade-worktrees-visit)
           ("+" "new" harness-ade-worktrees-add) ("c" "chat" harness-ade-worktrees-chat)
           ("g" "refresh" revert-buffer) ("q" "back" quit-window))))
  (setq-local harness-ui-actions #'harness-ade-worktrees--actions)
  (tabulated-list-init-header))

;;;###autoload
(defun harness-ade-worktrees (directory)
  "List worktrees for DIRECTORY without opening a new chat."
  (interactive
   (list (let ((buf (cadr (harness-ade--item))))
           (if (buffer-live-p buf) (buffer-local-value 'default-directory buf)
             (read-directory-name "Repository: " nil nil t)))))
  (let ((dir (file-name-as-directory (expand-file-name directory))))
    (pop-to-buffer (get-buffer-create (format "*Worktrees: %s*" (abbreviate-file-name dir))))
    (harness-ade-worktrees-mode)
    (setq default-directory dir)
    (harness-ade-worktrees-refresh)))

(provide 'harness-ade-worktrees)
;;; harness-ade-worktrees.el ends here
