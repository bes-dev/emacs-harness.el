;;; harness-ade-files.el --- Files and changes beside conversations -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Keep file discovery outside the editor process.  The inspector owns
;; a list request, never a chat session or a mutation.
;;; Code:

(require 'harness)
(require 'harness-ui)
(require 'tabulated-list)

(defvar-local harness-ade-files--changes nil "Show only changed files.")
(defvar-local harness-ade-files--page 0 "Current project page.")
(defvar-local harness-ade-files--pages 1 "Number of project pages.")
(defvar-local harness-ade-files--paths nil "All paths for completion.")
(defvar-local harness-ade-files--status nil "Current inspection state.")

(defun harness-ade-files--git (&rest args)
  "Return Git output for ARGS in a worker."
  (with-temp-buffer
    (unless (zerop (apply #'process-file "git" nil t nil "--no-optional-locks" args))
      (error "%s" (string-trim (buffer-string))))
    (buffer-string)))

(defun harness-ade-files-list (directory)
  "Return project root and file states for DIRECTORY from a batch worker."
  (let* ((default-directory directory)
         (root (ignore-errors (string-trim-right (harness-ade-files--git "rev-parse" "--show-toplevel"))))
         (index (make-hash-table :test #'equal)))
    (if (not root)
        (list directory (mapcar (lambda (path) (cons path ""))
                                (directory-files directory nil "\\`[^.]")))
      (setq default-directory (file-name-as-directory root))
      (dolist (name (split-string (harness-ade-files--git "ls-files" "-z" "--cached") "\0" t))
        (puthash name "" index))
      (dolist (entry (split-string (harness-ade-files--git "status" "--porcelain=v1" "-z"
                                                        "--no-renames" "--untracked-files=all")
                                   "\0" t))
        (puthash (substring entry 3) (substring entry 0 2) index))
      (list default-directory
            (mapcar (lambda (path) (cons path (gethash path index)))
                    (sort (hash-table-keys index) #'string<))))))

(defun harness-ade-files--render ()
  "Show a bounded page of paths and retain selection."
  (let* ((entries (if harness-ade-files--changes
                     (seq-remove (lambda (pair) (string-empty-p (cdr pair))) harness-ade-files--paths)
                   harness-ade-files--paths))
         (slice (harness-ui-page entries harness-ade-files--page 500)))
    (setq harness-ade-files--page (cadr slice) harness-ade-files--pages (nth 2 slice)
          tabulated-list-entries
          (mapcar (lambda (row)
                    (list (car row) (vector (cdr row)
                                            (replace-regexp-in-string "[\r\n\t]" " " (car row)))))
                  (car slice))
          harness-ade-files--status (format "%s · %d%s"
                                          (if harness-ade-files--changes "Changes" "Files")
                                          (length entries)
                                          (if (> harness-ade-files--pages 1)
                                              (format " [ %d/%d ]" (1+ harness-ade-files--page)
                                                      harness-ade-files--pages) "")))
    (harness-ui-print-rows)
    (force-mode-line-update)))

(defun harness-ade-files-refresh (&rest _)
  "Refresh this inspector asynchronously."
  (interactive)
  (setq harness-ade-files--status "Loading…")
  (let ((directory default-directory))
    (harness-ui-read-latest
     (lambda (done)
       (harness-job "harness-ade-files" 'harness-ade-files-list directory done))
     (lambda (data why)
       (if why (setq harness-ade-files--status why)
         (setq default-directory (car data) harness-ade-files--paths (cadr data))
         (harness-ade-files--render))))))

(defun harness-ade-files-toggle ()
  "Toggle the Git status filter."
  (interactive)
  (setq harness-ade-files--page 0 harness-ade-files--changes (not harness-ade-files--changes))
  (harness-ade-files--render))

(defun harness-ade-files-visit (&optional name)
  "Open NAME or the selected entry in the work area."
  (interactive)
  (let ((path (expand-file-name (or name (tabulated-list-get-id) (user-error "Select a file")))))
    (unless (assoc (or name (tabulated-list-get-id)) harness-ade-files--paths)
      (user-error "Select an indexed file"))
    (unless (file-exists-p path) (user-error "File removed.  Use d for the diff"))
    (select-window (harness-ui-main-window))
    (find-file path)))

(defun harness-ade-files-find ()
  "Visit any indexed path through completion."
  (interactive)
  (unless harness-ade-files--paths (user-error "No files indexed yet"))
  (harness-ade-files-visit (completing-read "Project file: " harness-ade-files--paths nil t)))

(defun harness-ade-files-shell (&optional directory)
  "Open an interactive shell rooted in the selected DIRECTORY."
  (interactive)
  (let* ((dir (file-name-as-directory (expand-file-name (or directory default-directory))))
         (default-directory dir))
    (when (or (file-remote-p dir) (not (file-directory-p dir))) (user-error "Choose a local project"))
    (select-window (harness-ui-main-window))
    (shell (format "*ADE shell · %s*" (abbreviate-file-name dir)))))

(defun harness-ade-files-diff ()
  "Compare the selected file against HEAD."
  (interactive)
  (let ((name (or (tabulated-list-get-id) (user-error "Select a file"))))
    (when (equal (cdr (assoc name harness-ade-files--paths)) "??")
      (user-error "Untracked file.  Use RET to inspect its contents"))
    (harness-ui-process-view
     (format "*ADE diff · %s*" (abbreviate-file-name (expand-file-name name)))
     default-directory
     (list "git" "--no-pager" "--literal-pathspecs" "diff" "--no-ext-diff" "HEAD" "--" name)
     #'diff-mode)))

(defvar harness-ade-files-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map harness-ui-rows-mode-map)
    (define-key map (kbd "RET") #'harness-ade-files-visit)
    (define-key map (kbd "TAB") #'harness-ade-files-toggle)
    (define-key map "/" #'harness-ade-files-find)
    (define-key map "s" #'harness-ade-files-find)
    (define-key map "d" #'harness-ade-files-diff)
    map)
  "Keys for project files.")

(defun harness-ade-files-page ()
  "Browse the previous or next page of indexed paths."
  (interactive)
  (let ((to (+ harness-ade-files--page (if (eq last-command-event ?\[) -1 1))))
    (unless (<= 0 to (1- harness-ade-files--pages)) (user-error "No more pages"))
    (setq harness-ade-files--page to)
    (harness-ade-files--render)
    (goto-char (point-min))))

(define-key harness-ade-files-mode-map "[" #'harness-ade-files-page)
(define-key harness-ade-files-mode-map "]" #'harness-ade-files-page)
(define-key harness-ade-files-mode-map "!" #'harness-ade-files-shell)

(define-derived-mode harness-ade-files-mode harness-ui-rows-mode "Project"
  "Inspect local files and Git changes."
  (setq tabulated-list-format [("XY" 3 t) ("Path" 0 t)]
        revert-buffer-function #'harness-ade-files-refresh)
  (setq-local harness-ui-actions
              (lambda ()
                (append (when (tabulated-list-get-id)
                          '(("Visit" . harness-ade-files-visit) ("Diff" . harness-ade-files-diff)))
                        '(("Project shell" . harness-ade-files-shell) ("Toggle files and changes" . harness-ade-files-toggle)
                          ("Find file" . harness-ade-files-find)
                          ("Refresh" . revert-buffer) ("Close" . quit-window))))
              mode-line-format (harness-ui-bar
                                '(("?" "actions" harness-ui-choose)
                                  ("RET" "visit" harness-ade-files-visit)
                                  ("/" "find" harness-ade-files-find)
                                  ("d" "diff" harness-ade-files-diff) ("q" "back" quit-window))))
  (tabulated-list-init-header)
  (setq header-line-format '(:eval (harness-ui-format
                                   (concat " " harness-ade-files--status " · TAB switch")))))

(defun harness-ade-files-show (directory modified)
  "Inspect DIRECTORY with a status filter when MODIFIED is set."
  (when (file-remote-p directory) (user-error "Choose a local directory"))
  (let ((view (get-buffer-create "*ADE project*")))
    (with-current-buffer view
      (harness-ade-files-mode)
      (setq default-directory directory harness-ade-files--changes modified)
      (tabulated-list-print)
      (harness-ade-files-refresh))
    (select-window (harness-ui-main-window))
    (select-window (or (harness-ui-display view :width 42 :reserve 56)
                       (user-error "No room for project files")))))

(provide 'harness-ade-files)
;;; harness-ade-files.el ends here
