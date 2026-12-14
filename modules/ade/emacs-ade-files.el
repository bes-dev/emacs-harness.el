;;; emacs-ade-files.el --- Files and changes beside conversations -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Keep file discovery outside the editor process.  The inspector owns
;; a list request, never a chat session or a mutation.
;;; Code:

(require 'emacs-harness)
(require 'emacs-harness-ui)
(require 'tabulated-list)

(defvar-local emacs-ade-files--changes nil "Show only changed files.")
(defvar-local emacs-ade-files--page 0 "Current project page.")
(defvar-local emacs-ade-files--pages 1 "Number of project pages.")
(defvar-local emacs-ade-files--paths nil "All paths for completion.")
(defvar-local emacs-ade-files--status nil "Current inspection state.")

(defun emacs-ade-files--git (&rest args)
  "Return Git output for ARGS in a worker."
  (with-temp-buffer
    (unless (zerop (apply #'process-file "git" nil t nil "--no-optional-locks" args))
      (error "%s" (string-trim (buffer-string))))
    (buffer-string)))

(defun emacs-ade-files-list (directory)
  "Return project root and file states for DIRECTORY from a batch worker."
  (let* ((default-directory directory)
         (root (ignore-errors (string-trim-right (emacs-ade-files--git "rev-parse" "--show-toplevel"))))
         (index (make-hash-table :test #'equal)))
    (if (not root)
        (list directory (mapcar (lambda (path) (cons path ""))
                                (directory-files directory nil "\\`[^.]")))
      (setq default-directory (file-name-as-directory root))
      (dolist (name (split-string (emacs-ade-files--git "ls-files" "-z" "--cached") "\0" t))
        (puthash name "" index))
      (dolist (entry (split-string (emacs-ade-files--git "status" "--porcelain=v1" "-z"
                                                        "--no-renames" "--untracked-files=all")
                                   "\0" t))
        (puthash (substring entry 3) (substring entry 0 2) index))
      (list default-directory
            (mapcar (lambda (path) (cons path (gethash path index)))
                    (sort (hash-table-keys index) #'string<))))))

(defun emacs-ade-files--render ()
  "Show a bounded page of paths and retain selection."
  (let* ((entries (if emacs-ade-files--changes
                     (seq-remove (lambda (pair) (string-empty-p (cdr pair))) emacs-ade-files--paths)
                   emacs-ade-files--paths))
         (slice (emacs-harness-ui-page entries emacs-ade-files--page 500)))
    (setq emacs-ade-files--page (cadr slice) emacs-ade-files--pages (nth 2 slice)
          tabulated-list-entries
          (mapcar (lambda (row)
                    (list (car row) (vector (cdr row)
                                            (replace-regexp-in-string "[\r\n\t]" " " (car row)))))
                  (car slice))
          emacs-ade-files--status (format "%s · %d%s"
                                          (if emacs-ade-files--changes "Changes" "Files")
                                          (length entries)
                                          (if (> emacs-ade-files--pages 1)
                                              (format " [ %d/%d ]" (1+ emacs-ade-files--page)
                                                      emacs-ade-files--pages) "")))
    (tabulated-list-print t)
    (force-mode-line-update)))

(defun emacs-ade-files-refresh (&rest _)
  "Refresh this inspector asynchronously."
  (interactive)
  (setq emacs-ade-files--status "Loading…")
  (let ((directory default-directory))
    (emacs-harness-ui-read-latest
     (lambda (done)
       (emacs-harness-job "emacs-ade-files" 'emacs-ade-files-list directory done))
     (lambda (data why)
       (if why (setq emacs-ade-files--status why)
         (setq default-directory (car data) emacs-ade-files--paths (cadr data))
         (emacs-ade-files--render))))))

(defun emacs-ade-files-toggle ()
  "Toggle the Git status filter."
  (interactive)
  (setq emacs-ade-files--page 0 emacs-ade-files--changes (not emacs-ade-files--changes))
  (emacs-ade-files--render))

(defun emacs-ade-files-visit (&optional name)
  "Open NAME or the selected entry in the work area."
  (interactive)
  (let ((path (expand-file-name (or name (tabulated-list-get-id) (user-error "Select a file")))))
    (unless (assoc (or name (tabulated-list-get-id)) emacs-ade-files--paths)
      (user-error "Select an indexed file"))
    (unless (file-exists-p path) (user-error "File removed.  Use d for the diff"))
    (select-window (emacs-harness-ui-main-window))
    (find-file path)))

(defun emacs-ade-files-find ()
  "Visit any indexed path through completion."
  (interactive)
  (unless emacs-ade-files--paths (user-error "No files indexed yet"))
  (emacs-ade-files-visit (completing-read "Project file: " emacs-ade-files--paths nil t)))

(defun emacs-ade-files-shell (&optional directory)
  "Open an interactive shell rooted in the selected DIRECTORY."
  (interactive)
  (let* ((dir (file-name-as-directory (expand-file-name (or directory default-directory))))
         (default-directory dir))
    (when (or (file-remote-p dir) (not (file-directory-p dir))) (user-error "Choose a local project"))
    (select-window (emacs-harness-ui-main-window))
    (shell (format "*ADE shell · %s*" (abbreviate-file-name dir)))))

(defun emacs-ade-files-diff ()
  "Compare the selected file against HEAD."
  (interactive)
  (let ((name (or (tabulated-list-get-id) (user-error "Select a file"))))
    (when (equal (cdr (assoc name emacs-ade-files--paths)) "??")
      (user-error "Untracked file.  Use RET to inspect its contents"))
    (emacs-harness-ui-process-view
     (format "*ADE diff · %s*" (abbreviate-file-name (expand-file-name name)))
     default-directory
     (list "git" "--no-pager" "--literal-pathspecs" "diff" "--no-ext-diff" "HEAD" "--" name)
     #'diff-mode)))

(defvar emacs-ade-files-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'emacs-ade-files-visit)
    (define-key map (kbd "TAB") #'emacs-ade-files-toggle)
    (define-key map "/" #'emacs-ade-files-find)
    (define-key map "s" #'emacs-ade-files-find)
    (define-key map "d" #'emacs-ade-files-diff)
    (emacs-harness-ui-list-keys map #'emacs-harness-ui-next-row #'emacs-harness-ui-previous-row))
  "Keys for project files.")

(defun emacs-ade-files-page ()
  "Browse the previous or next page of indexed paths."
  (interactive)
  (let ((to (+ emacs-ade-files--page (if (eq last-command-event ?\[) -1 1))))
    (unless (<= 0 to (1- emacs-ade-files--pages)) (user-error "No more pages"))
    (setq emacs-ade-files--page to)
    (emacs-ade-files--render)
    (goto-char (point-min))))

(define-key emacs-ade-files-mode-map "[" #'emacs-ade-files-page)
(define-key emacs-ade-files-mode-map "]" #'emacs-ade-files-page)
(define-key emacs-ade-files-mode-map "!" #'emacs-ade-files-shell)

(define-derived-mode emacs-ade-files-mode tabulated-list-mode "Project"
  "Inspect local files and Git changes."
  (setq tabulated-list-format [("XY" 3 t) ("Path" 0 t)]
        revert-buffer-function #'emacs-ade-files-refresh)
  (setq-local emacs-harness-ui-target #'tabulated-list-get-id
              emacs-harness-ui-actions
              (lambda ()
                (append (when (tabulated-list-get-id)
                          '(("Visit" . emacs-ade-files-visit) ("Diff" . emacs-ade-files-diff)))
                        '(("Project shell" . emacs-ade-files-shell) ("Toggle files and changes" . emacs-ade-files-toggle)
                          ("Find file" . emacs-ade-files-find)
                          ("Refresh" . revert-buffer) ("Close" . quit-window))))
              mode-line-format (emacs-harness-ui-bar
                                '(("?" "actions" emacs-harness-ui-choose)
                                  ("RET" "visit" emacs-ade-files-visit)
                                  ("/" "find" emacs-ade-files-find)
                                  ("d" "diff" emacs-ade-files-diff) ("q" "back" quit-window))))
  (tabulated-list-init-header)
  (setq header-line-format '(:eval (emacs-harness-ui-format
                                   (concat " " emacs-ade-files--status " · TAB switch")))))

(defun emacs-ade-files-show (directory modified)
  "Inspect DIRECTORY with a status filter when MODIFIED is set."
  (when (file-remote-p directory) (user-error "Choose a local directory"))
  (let ((view (get-buffer-create "*ADE project*")))
    (with-current-buffer view
      (emacs-ade-files-mode)
      (setq default-directory directory emacs-ade-files--changes modified)
      (tabulated-list-print)
      (emacs-ade-files-refresh))
    (select-window (emacs-harness-ui-main-window))
    (select-window (or (emacs-harness-ui-display view :width 42 :reserve 56)
                       (user-error "No room for project files")))))

(provide 'emacs-ade-files)
;;; emacs-ade-files.el ends here
