;;; harness-wiki-move.el --- Reviewed local article moves -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Plan on disk, validate again in a separate worker, then replace files
;; individually with rollback copies.  No editor buffer is written.

;;; Code:

(require 'harness-wiki)

(defun harness-wiki-move--digest (file)
  "Hash FILE without decoding or newline conversion."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (secure-hash 'sha256 (current-buffer))))

(defun harness-wiki-move--rewrite (file links new)
  "Rewrite resolved LINKS in FILE to NEW, preserving fragments and labels."
  (unless (and (file-regular-p file) (= (file-attribute-link-number (file-attributes file)) 1))
    (error "Move requires regular files with no hard links"))
  (with-temp-buffer
    (let ((coding-system-for-read nil)) (insert-file-contents file))
    (let ((coding buffer-file-coding-system)
          (before (harness-wiki-move--digest file)))
      (unless (equal before (secure-hash 'sha256 (encode-coding-string (buffer-string) coding)))
        (error "Cannot preserve file encoding in %s" file))
      (dolist (entry (reverse links))
        (goto-char (point-min))
        (forward-line (1- (cdr entry)))
        (let ((end (copy-marker (line-end-position))) found)
          (while (and (not found) (re-search-forward harness-wiki-index-link-re end t))
            (when (and (equal (string-trim (match-string 1)) (car entry))
                       (not (save-match-data
                              (cl-oddp (cl-count ?`
                                                 (buffer-substring (line-beginning-position)
                                                                   (match-beginning 0)))))))
              (replace-match new t t nil 1)
              (setq found t)))
          (unless found (error "Cannot verify a link in %s" file))))
      (list before coding (buffer-string)))))

(defun harness-wiki-move--plan (root old new)
  "Compute the edits needed to move OLD to NEW under ROOT."
  (let* ((target (harness-wiki-index-safe root new))
         (pages (harness-wiki-index--scan root nil nil))
         (names (harness-wiki-index-names pages))
         (by-id (make-hash-table :test #'equal)) edits)
    (dolist (page pages) (puthash (plist-get page :id) page by-id))
    (unless (and (eq (plist-get (gethash old by-id) :tier) 'article)
                 (string-match-p "\\`\\(?:projects\\|resources\\)/[^/]+/.+" new)
                 (not (string-match-p "[][#|]\\|/notes/\\|\\.md\\'" new))
                 (not (member (file-name-nondirectory new) '("index" "context" "log")))
                 (not (gethash new by-id)) (not (file-exists-p target))
                 (file-directory-p (file-name-directory target))
                 (cl-every (lambda (id) (equal id old))
                           (gethash (file-name-nondirectory new) names)))
      (error "Choose an article and an unused page ID in an existing article directory"))
    (dolist (page pages)
      (let ((id (plist-get page :id)) links)
        (dolist (path (plist-get page :sources))
          (when (member old (harness-wiki-index-targets path by-id names))
            (error "Review source metadata in %s before moving" id)))
        (dolist (link (plist-get page :links))
          (let ((ids (harness-wiki-index-targets (car link) by-id names)))
            (when (and (string-prefix-p "/" (car link)) (or (equal id old) (member old ids)))
              (error "Review relative Markdown links in %s before moving" id))
            (when (member old ids)
              (when (or (cdr ids) (string-prefix-p "raw/" id))
                (error "Ambiguous or read-only reference in %s" id))
              (push link links))))
        (when (or links (equal id old))
          (let ((file (harness-wiki-index-safe root id)))
            (push (append (list id file (if (equal id old) target file) (length links))
                          (harness-wiki-move--rewrite file (nreverse links) new))
                  edits)))))
    (sort edits (lambda (a b) (string< (car a) (car b))))))

(defun harness-wiki-move--summary (edits)
  "Return the reviewable part of EDITS without article bodies."
  (mapcar (lambda (row) (list (car row) (nth 3 row) (nth 4 row))) edits))

(defun harness-wiki-move--apply (edits)
  "Stage EDITS next to the originals, restoring backups on errors."
  (let (staged backups installed completed)
    (unwind-protect
        (progn
          (pcase-dolist (`(,_ ,file ,dest ,_ ,digest ,coding ,text) edits)
            (let ((tmp (make-nearby-temp-file (concat dest ".stage-")))
                  (coding-system-for-write coding))
              (push (list file dest tmp digest) staged)
              (write-region text nil tmp nil 'silent)
              (set-file-modes tmp (file-modes file))))
          (pcase-dolist (`(,file ,dest ,tmp ,digest) staged)
            (unless (and (not (file-symlink-p file))
                         (equal digest (harness-wiki-move--digest file)))
              (error "File changed during move"))
            (let ((backup (make-nearby-temp-file (concat file ".rollback-"))))
              (rename-file file backup t)
              (push (cons file backup) backups))
            (rename-file tmp dest)
            (push dest installed))
          (setq completed t))
      (unless completed
        (dolist (file installed) (delete-file file))
        (dolist (pair backups) (rename-file (cdr pair) (car pair))))
      (when completed (dolist (pair backups) (delete-file (cdr pair))))
      (dolist (row staged)
        (when (file-exists-p (nth 2 row)) (delete-file (nth 2 row)))))))

(defun harness-wiki-move-job (request)
  "Prepare or apply a reviewed REQUEST in an isolated worker."
  (pcase-let* ((`(,root ,old ,new ,review) request)
               (harness-wiki-index--policy (assq 'kb harness-wiki-profiles))
               (plan (harness-wiki-move--plan root old new))
               (summary (harness-wiki-move--summary plan)))
    (when review
      (unless (equal summary review) (error "Wiki changed.  Preview again"))
      (harness-wiki-move--apply plan))
    summary))

(defun harness-wiki-move--confirm (root old new summary)
  "Confirm SUMMARY and move OLD to NEW under ROOT."
  (unless (harness-wiki--kb-p root) (user-error "Wiki profile changed"))
  (when (yes-or-no-p (format "Move %s and update %d files? " old (length summary)))
    (when (harness-wiki--snapshots root)
      (user-error "Save pending Wiki edits before updating links"))
    (dolist (id (cons new (mapcar #'car summary)))
      (when (find-buffer-visiting (harness-wiki-index-safe root id))
        (user-error "Close the affected page first: %s" id)))
    (let ((preview (current-buffer)))
      (local-set-key (kbd "C-c C-c") #'ignore)
      (setq header-line-format " Applying reviewed move…")
      (harness-job
       "harness-wiki-move" 'harness-wiki-move-job (list root old new summary)
       (lambda (_result why)
         (if why
             (progn
               (when (buffer-live-p preview)
                 (with-current-buffer preview
                   (setq header-line-format " Move failed · q to close and preview again")))
               (message "Move failed: %s" why))
           (when (buffer-live-p preview) (kill-buffer preview))
           (harness-wiki-index root)
           (message "Moved to %s" new)))))))

;;;###autoload
(defun harness-wiki-move (new)
  "Preview moving the selected saved article to NEW, a root-relative ID."
  (interactive (progn
                 (unless (harness-wiki--kb-p) (user-error "Moves require the Knowledge Base profile"))
                 (list (read-string "New page ID: " (harness-wiki-id)))))
  (let ((root (harness-wiki-root)) (old (harness-wiki-id))
        (origin (selected-window)) (target (harness-wiki--target)))
    (when harness-wiki--query (harness-wiki-cancel))
    (harness-ui-read-latest
     (lambda (done)
       (harness-job "harness-wiki-move" 'harness-wiki-move-job (list root old new nil) done))
     (lambda (summary why)
       (cond
        (why (message "%s" why))
        ((and (eq origin (selected-window)) (eq (window-buffer) (current-buffer))
              (equal target (harness-wiki--target)) (not (active-minibuffer-window)))
         (harness-ui-preview
          "Move article"
          (concat old " → " new "\n\n"
                  (mapconcat (lambda (row) (format "%4d links   %s" (cadr row) (car row))) summary "\n")
                  "\n\nClose affected pages. C-c C-c confirms the move. q cancels."))
         (with-current-buffer (window-buffer)
           (local-set-key (kbd "C-c C-c")
                          (lambda () (interactive)
                            (harness-wiki-move--confirm root old new summary))))))))))

(provide 'harness-wiki-move)
;;; harness-wiki-move.el ends here
