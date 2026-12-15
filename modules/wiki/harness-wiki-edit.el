;;; harness-wiki-edit.el --- Wiki editing and capture -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Keep the document's major mode and normal save and undo commands.
;;; Code:

(require 'harness-wiki)
(require 'map)
(defvar harness-coauthor-agent-allow-materials)

(defun harness-wiki-visit-link (link)
  "Follow LINK, disambiguating any conflicting page names."
  (let* ((parts (split-string link "#"))
         (ids (harness-wiki-targets (car parts)))
         (id (cond ((null ids) (user-error "Unknown page %s" link))
                   ((cdr ids) (completing-read "Which page? " ids nil t))
                   (t (car ids)))))
    (if (or (bound-and-true-p harness-wiki-reader-mode)
            (derived-mode-p 'harness-chat-mode))
        (harness-wiki-read id)
      (harness-wiki-goto id))
    (when (cadr parts)
      (let* ((fragment (string-trim (cadr parts)))
             (heading (seq-find
                       (lambda (item)
                         (let ((title (nth 3 item)))
                           (or (string-equal-ignore-case title fragment)
                               (equal (replace-regexp-in-string " " "-" (downcase title))
                                      (downcase fragment)))))
                       (harness-wiki--outline))))
        (unless heading (user-error "Heading no longer present"))
        (goto-char (car heading)))
      (harness-wiki-reveal))))

(defun harness-wiki--attachment (name)
  "Locate an embedded attachment NAME and reveal it in Dired."
  (let ((root (harness-wiki-root)) (window (selected-window)) (pos (point)))
    (harness-ui-read-latest
     (lambda (done) (harness-wiki--job (list 'attachment root name nil) done))
     (lambda (paths why)
       (when (and (eq (selected-window) window) (eq (window-buffer window) (current-buffer))
                  (= (point) pos) (not (active-minibuffer-window)))
         (if (or why (not paths)) (message "%s" (or why "No matching local attachment"))
           (let* ((path (if (cdr paths) (completing-read "Attachment: " paths nil t) (car paths)))
                  (file (harness-wiki-index-local-file root path)))
             (dired (list (file-name-directory file) file)))))))))

(defun harness-wiki-follow ()
  "Follow the local link at point."
  (interactive)
  (unless (harness-wiki-defer #'harness-wiki-follow)
    (let ((pos (point)) (id (harness-wiki-id)) link)
      (save-excursion
        (beginning-of-line)
        (while (and (not link) (re-search-forward harness-wiki-index-inline-re (line-end-position) t))
          (when (<= (match-beginning 0) pos (point))
            (setq link (harness-wiki-index-link id)))))
      (unless link (user-error "Move to a local Wiki or Markdown link"))
      (if (nth 3 link) (harness-wiki--attachment (car link))
        (harness-wiki-visit-link (string-join (delq nil (list (car link) (cadr link))) "#"))))))

(defun harness-wiki--short (id)
  "Return the shortest unambiguous spelling of ID."
  (let ((base (file-name-nondirectory id)))
    (if (equal (harness-wiki-targets base) (list id)) base id)))

(defun harness-wiki-insert-link ()
  "Insert a link, keeping selected text as its label."
  (interactive)
  (unless (harness-wiki-defer #'harness-wiki-insert-link)
    (let* ((id (harness-wiki-choose-page))
           (label (when (use-region-p) (buffer-substring-no-properties (region-beginning) (region-end))))
           (text
            (if (memq (car (harness-wiki-index-profile (harness-wiki-root))) '(kb obsidian))
                (concat "[[" (harness-wiki--short id) (if label (concat "|" label) "") "]]")
              (let ((path (file-relative-name (harness-wiki-index-safe (harness-wiki-root) id)
                                              (or (and buffer-file-name (file-name-directory buffer-file-name))
                                                  default-directory))))
                (format "[%s](%s)" (or label (harness-wiki--title id))
                        (mapconcat #'url-hexify-string (split-string path "/") "/"))))))
      (atomic-change-group
        (when label (delete-region (region-beginning) (region-end)))
        (insert text)))))

(defun harness-wiki-complete ()
  "Offer page IDs after a double opening bracket."
  (when (and (harness-wiki-current t)
             (looking-back "\\[\\[\\([^]|#\n]*\\)" (line-beginning-position)))
    (list (match-beginning 1) (point)
          (completion-table-dynamic
           (lambda (_)
             (mapcar #'harness-wiki--short
                     (map-keys (harness-wiki-graph-pages (harness-wiki-current))))))
          :exclusive 'no)))

(defun harness-wiki-toggle-task ()
  "Toggle the Markdown task at point."
  (interactive)
  (save-excursion
    (beginning-of-line)
    (unless (looking-at "[ \t]*\\(?:[-*]\\|[0-9]+[.]\\) +\\[\\([ xX]\\)\\]") (user-error "No task here"))
    (replace-match (if (equal (match-string 1) " ") "x" " ") t t nil 1)))

(defun harness-wiki--outline (&optional strict)
  "List (POSITION LEVEL LINE TITLE) entries, rejecting open fences if STRICT."
  (save-excursion
    (harness-wiki-index--front)
    (let (entries)
      (when (and (harness-wiki-index--walk
                  (lambda (line level)
                    (when level
                      (push (list (line-beginning-position) level line
                                  (string-trim-right
                                   (buffer-substring-no-properties (point) (line-end-position))))
                            entries))))
                 strict)
        (user-error "Close the code fence before moving sections"))
      (nreverse entries))))

(defun harness-wiki-heading ()
  "Jump to a heading, including unsaved edits."
  (interactive)
  (let ((entries (cl-loop for (start _level line title) in (harness-wiki--outline)
                          collect (cons (format "%s  · %d" title line) start))))
    (unless entries (user-error "No headings"))
    (let ((where (completing-read "Heading: " entries nil t)))
      (xref-push-marker-stack)
      (goto-char (cdr (assoc where entries)))
      (harness-wiki-reveal))))

(defun harness-wiki--move-section (down)
  "Exchange the current section with its previous sibling, or next if DOWN."
  (barf-if-buffer-read-only)
  (when (or (buffer-narrowed-p) (string-prefix-p "raw/" (harness-wiki-id)))
    (user-error "Move sections only in a complete editable page"))
  (let* ((outline (harness-wiki--outline t))
         (current (cl-find-if (lambda (item) (<= (car item) (point))) outline :from-end t)))
    (unless current (user-error "Move to a section first"))
    (let* ((level (cadr current))
           (peers (seq-filter (lambda (item) (<= (cadr item) level)) outline))
           (index (cl-position current peers))
           (tail (and (or down (> index 0)) (nthcdr (if down index (1- index)) peers))))
      (unless (and (equal (cadar tail) level) (equal (cadadr tail) level))
        (user-error "No sibling in that direction"))
      (let* ((first (caar tail))
             (second (caadr tail))
             (stop (or (car (nth 2 tail)) (point-max)))
             (end-a (save-excursion (goto-char second) (skip-chars-backward "\n") (point)))
             (end-b (save-excursion (goto-char stop) (skip-chars-backward "\n") (point)))
             (offset (- (point) (car current))))
        (when (save-excursion (goto-char first) (re-search-forward "^<!-- toc:" stop t))
          (user-error "Keep generated contents in place"))
        (atomic-change-group
          (transpose-regions first end-a second end-b)
          (goto-char (+ (if down (+ first (- end-b end-a)) first)
                        (min offset (if down (- end-a first) (- end-b second))))))))))

(defun harness-wiki-section-up ()
  "Move this section and all its children before the previous sibling."
  (interactive)
  (harness-wiki--move-section nil))

(defun harness-wiki-section-down ()
  "Move this section and all its children after the next sibling."
  (interactive)
  (harness-wiki--move-section t))

(defun harness-wiki--saved ()
  "Request a fresh graph for the saved file."
  (harness-wiki-index (harness-wiki-root) nil (harness-wiki-id)))

(defun harness-wiki--date ()
  "Refresh an existing updated date inside front matter."
  (when (and (buffer-modified-p) (harness-wiki--kb-p))
    (save-excursion
      (save-restriction
        (widen)
        (let ((end (progn (harness-wiki-index--front) (point))))
          (goto-char (point-min))
          (when (re-search-forward "^updated: +[0-9-]+$" end t)
            (replace-match (format-time-string "updated: %F") t t)))))))

(defvar-keymap harness-wiki-page-mode-map
  "C-c C-o" #'harness-wiki-follow "M-." #'harness-wiki-follow
  "C-c C-l" #'harness-wiki-insert-link "C-c C-b" #'harness-wiki-related
  "C-c C-t" #'harness-wiki-toggle-task "C-c C-j" #'harness-wiki-heading)

(defun harness-wiki-page-actions ()
  "Offer page operations while respecting read-only source material."
  (append (if (bound-and-true-p harness-wiki-reader-mode)
              '(("Show Markdown" . harness-wiki-reader-mode) ("Fold section" . harness-wiki-reader-fold)
                ("Next link" . harness-wiki-reader-next) ("Previous link" . harness-wiki-reader-previous)
                ("Next section" . harness-wiki-reader-section)
                ("Previous section" . harness-wiki-reader-previous-section)
                ("Back" . xref-go-back) ("Forward" . xref-go-forward))
            '(("Read page" . harness-wiki-reader-mode)))
          '(("Link graph" . harness-wiki-links) ("Heading" . harness-wiki-heading) ("Connections" . harness-wiki-related)
            ("Follow link" . harness-wiki-follow) ("Find page" . harness-wiki-jump)
            ("Search" . harness-wiki-search) ("Home" . harness-wiki)
            ("Discuss" . harness-wiki-discuss) ("Chat" . harness-wiki-chat)
            ("History" . harness-wiki-history) ("Diff" . harness-wiki-diff))
          (when harness-task-create-function '(("Create local task" . harness-wiki-task)))
          (unless (or buffer-read-only (string-prefix-p "raw/" (harness-wiki-id)))
            '(("Move section up" . harness-wiki-section-up) ("Move section down" . harness-wiki-section-down)
              ("Insert link" . harness-wiki-insert-link) ("Toggle task" . harness-wiki-toggle-task)
              ("Local note" . harness-wiki-annotate) ("Review" . harness-wiki-review)))))

(define-key harness-wiki-page-mode-map (kbd "C-c <up>") #'harness-wiki-section-up)
(define-key harness-wiki-page-mode-map (kbd "C-c <down>") #'harness-wiki-section-down)
(define-key harness-wiki-page-mode-map (kbd "C-c C-r") #'harness-wiki-reader-mode)
(define-key harness-wiki-page-mode-map (kbd "C-c ?") #'harness-ui-choose)

(defvar-local harness-wiki--prior-access nil "Saved material lookup policy.")

(define-minor-mode harness-wiki-page-mode
  "Navigate a Markdown wiki article."
  :lighter " Wiki"
  (if harness-wiki-page-mode
      (progn
        (unless (local-variable-p 'harness-wiki--prior-access)
          (setq-local harness-wiki--prior-access
                      (cons (local-variable-p 'harness-coauthor-agent-allow-materials)
                            (bound-and-true-p harness-coauthor-agent-allow-materials))))
        (setq-local harness-coauthor-agent-allow-materials nil)
        (when (string-prefix-p "raw/" (harness-wiki-id)) (read-only-mode 1))
        (add-hook 'harness-ui-action-functions #'harness-wiki-page-actions nil t)
        (add-hook 'completion-at-point-functions #'harness-wiki-complete nil t)
        (add-hook 'after-save-hook #'harness-wiki--saved nil t)
        (add-hook 'before-save-hook #'harness-wiki--date nil t)
        (unless (or (harness-wiki-current t)
                    (gethash (harness-wiki-root) harness-wiki--requests))
          (harness-wiki--saved)))
    (when (bound-and-true-p harness-wiki-reader-mode) (harness-wiki-reader-mode -1))
    (when harness-wiki--prior-access
      (if (car harness-wiki--prior-access)
          (setq-local harness-coauthor-agent-allow-materials (cdr harness-wiki--prior-access))
        (kill-local-variable 'harness-coauthor-agent-allow-materials))
      (kill-local-variable 'harness-wiki--prior-access))
    (remove-hook 'harness-ui-action-functions #'harness-wiki-page-actions t)
    (remove-hook 'completion-at-point-functions #'harness-wiki-complete t)
    (remove-hook 'after-save-hook #'harness-wiki--saved t)
    (remove-hook 'before-save-hook #'harness-wiki--date t)))

(defun harness-wiki--maybe ()
  "Enable navigation for files in the configured wiki."
  (when (and harness-wiki-directory buffer-file-name
             (string-suffix-p ".md" buffer-file-name)
             (not (file-remote-p buffer-file-name))
             (not (file-remote-p harness-wiki-directory))
             (string-prefix-p (file-name-as-directory (expand-file-name harness-wiki-directory))
                              buffer-file-name)
             (ignore-errors
               (harness-wiki-index-safe harness-wiki-directory (harness-wiki-id))))
    (setq-local harness-wiki-root (harness-wiki-root))
    (harness-wiki-page-mode 1)))

;;;###autoload
(define-minor-mode harness-wiki-global-mode
  "Enable navigation when opening files under the configured root."
  :global t :group 'harness-wiki
  (if harness-wiki-global-mode
      (add-hook 'find-file-hook #'harness-wiki--maybe)
    (remove-hook 'find-file-hook #'harness-wiki--maybe)))

(defun harness-wiki--project-name ()
  "Choose an existing project or start a new one."
  (unless (harness-wiki--kb-p) (user-error "This command requires the Knowledge Base profile"))
  (or (harness-wiki--project (or (ignore-errors (harness-wiki-id)) ""))
      (let ((project (completing-read "Project or resource: "
                                     (map-keys (harness-wiki-graph-projects
                                                (harness-wiki-current))))))
        (if (string-match-p "/" project) project (concat "projects/" project)))))

(defun harness-wiki--new-page (id)
  "Visit a new unsaved Markdown page with root-relative ID."
  (let* ((root (harness-wiki-root)) (path (harness-wiki-index-safe root id)))
    (when (or (file-exists-p path) (find-buffer-visiting path))
      (user-error "A page with that name already exists"))
    (make-directory (file-name-directory path) t)
    (find-file path)
    (setq-local harness-wiki-root root)
    (harness-wiki-page-mode 1)))

(defun harness-wiki--create (project category title &optional body)
  "Start an unsaved page with TITLE and BODY under PROJECT and CATEGORY."
  (unless (and (string-match-p "\\`\\(?:projects\\|resources\\)/[[:alnum:]_-]+\\'" project)
               (string-match-p "\\`[[:alnum:]_-]+\\'" category))
    (user-error "Use a simple project slug and category"))
  (let* ((slug (string-trim (replace-regexp-in-string "[^[:alnum:]]+" "-" (downcase title)) "-" "-"))
         (today (format-time-string "%F")))
    (when (string-empty-p slug) (user-error "Choose a nonempty page name"))
    (harness-wiki--new-page (concat project "/" category "/" slug))
    (insert "---\ntitle: " (harness-acp-text (json-serialize title)) "\ndescription: \ncategory: " category
            "\ntags: []\nsources: []\ncreated: " today "\nupdated: " today "\n---\n\n# " title "\n\n")
    (when body (insert body "\n\n"))
    (when (equal category "notes")
      (save-excursion (insert "## What happened\n\n\n## Root cause\n\n\n## Fix\n\n\n## Evidence\n")))))

(defun harness-wiki-capture ()
  "Capture the selected passage as an unsaved evidence note."
  (interactive)
  (unless (harness-wiki-defer #'harness-wiki-capture)
    (let ((text (when (use-region-p)
                  (buffer-substring-no-properties (region-beginning) (region-end)))))
      (harness-wiki--create (harness-wiki--project-name) "notes" (read-string "Note: ") text))))

(defun harness-wiki-article ()
  "Start a new wiki article."
  (interactive)
  (unless (harness-wiki-defer #'harness-wiki-article)
    (if (harness-wiki--kb-p)
        (harness-wiki--create (harness-wiki--project-name) (read-string "Category: ")
                              (read-string "Title: "))
      (let* ((prefix (pcase harness-wiki--view
                       (`(folder ,dir) dir)
                       (_ (and buffer-file-name (file-name-directory (harness-wiki-id))))))
             (id (string-remove-suffix ".md" (string-trim (read-string "Page path: " prefix)))))
        (harness-wiki--new-page id)
        (insert "# " (file-name-nondirectory id) "\n\n")))))

(defun harness-wiki-toc ()
  "Update only the marked contents of a project's index, leaving it unsaved."
  (interactive)
  (unless (harness-wiki-defer #'harness-wiki-toc)
    (let* ((project (harness-wiki--project-name))
           (ids (gethash project (harness-wiki-graph-projects (harness-wiki-current))))
           (index (concat project "/index")))
      (harness-wiki-goto index)
      (when (bound-and-true-p harness-wiki-reader-mode) (harness-wiki-reader-mode -1))
      (save-excursion
        (goto-char (point-min))
        (unless (re-search-forward "^<!-- toc:start -->$" nil t) (user-error "Missing TOC start"))
        (let ((start (point)))
          (unless (re-search-forward "^<!-- toc:end -->$" nil t) (user-error "Missing TOC end"))
          (atomic-change-group
            (delete-region start (line-beginning-position))
            (goto-char start)
            (insert "\n")
            (dolist (id (sort (remove index (copy-sequence ids)) #'string<))
              (insert "- [[" id "|" (harness-wiki--title id) "]]\n"))))))))

(defun harness-wiki--git (action args)
  "Display asynchronous Git ACTION with ARGS for this page."
  (let ((id (harness-wiki-id)))
    (harness-ui-process-view
     (format "*Wiki %s · %s · %s*" action (harness-wiki--name (harness-wiki-root)) id)
     (harness-wiki-root)
     (append '("git" "--no-pager" "--literal-pathspecs") args (list "--" (concat id ".md")))
     (and (equal action "diff") #'diff-mode))))

(defun harness-wiki-diff ()
  "Compare this page with HEAD."
  (interactive)
  (harness-wiki--git "diff" '("diff" "--no-ext-diff" "HEAD")))

(defun harness-wiki-history ()
  "Show recent commits affecting this page."
  (interactive)
  (harness-wiki--git "history" '("log" "-50" "--oneline" "--follow")))

(provide 'harness-wiki-edit)
;;; harness-wiki-edit.el ends here
