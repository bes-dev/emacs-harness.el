;;; harness-wiki-index.el --- Local Markdown graph and search worker -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Standalone, read-only indexer.  Only plain data crosses the worker
;; boundary.  Project decks, evidence and immutable sources share path IDs.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'seq)

(defconst harness-wiki-index-link-re
  "\\[\\[\\([^]|#\n]+\\)\\(?:#\\([^]|\n]+\\)\\)?\\(?:|\\([^]\n]+\\)\\)?\\]\\]"
  "A vault-root path or unique basename, optional fragment and label.")

(defun harness-wiki-index-safe (root id &optional archive)
  "Return the local Markdown file for ID under ROOT, allowing ARCHIVE if set.
Reject traversal, dotfiles, transcripts and symlink components."
  (unless (and (stringp id) (not (string-empty-p id))
               (not (file-remote-p root))
               (not (string-match-p "[\\\\:\n\r\0]" id))
               (or (member id '("index" "log"))
                   (member (car (split-string id "/"))
                           (append '("projects" "resources" "raw")
                                   (when archive '("archive"))))))
    (error "Outside the wiki scope"))
  (let ((dir (file-name-as-directory root)))
    (dolist (part (split-string (concat id ".md") "/"))
      (when (or (string-empty-p part) (memq (aref part 0) '(?. ?~ ?#)))
        (error "Invalid wiki path"))
      (setq dir (expand-file-name part dir))
      (when (file-symlink-p dir) (error "Linked paths are outside the wiki scope")))
    (unless (file-in-directory-p dir root) (error "Outside the vault"))
    dir))

(defvar harness-wiki-index--snapshots nil "Local unsaved pages for a UI request.")

(defun harness-wiki-index--insert (id file)
  "Insert the local version of ID or its saved FILE."
  (if-let* ((entry (assoc id harness-wiki-index--snapshots)))
      (progn (insert (cdr entry)) (goto-char (point-min)))
    (insert-file-contents file)))

(defun harness-wiki-index--paths (root archive)
  "Enumerate Markdown IDs under ROOT, optionally including ARCHIVE."
  (let ((default-directory root) ids)
    (cl-labels
        ((walk (dir)
           (dolist (file (directory-files dir t "\\`[^.#~]" t))
             (unless (file-symlink-p file)
               (cond ((file-directory-p file) (walk file))
                     ((and (string-suffix-p ".md" file) (file-regular-p file)
                           (not (string-match-p "[\\\\:\n\r]" file)))
                      (push (file-name-sans-extension (file-relative-name file root)) ids)))))))
      (dolist (part (append '("projects" "resources" "raw") (when archive '("archive"))))
        (let ((dir (expand-file-name part root)))
          (when (and (not (file-symlink-p dir)) (file-directory-p dir)) (walk dir))))
      (dolist (name '("index" "log"))
        (when (file-regular-p (harness-wiki-index-safe root name)) (push name ids))))
    (dolist (entry harness-wiki-index--snapshots)
      (harness-wiki-index-safe root (car entry))
      (cl-pushnew (car entry) ids :test #'equal))
    (sort ids #'string<)))

(defun harness-wiki-index--value (value)
  "Trim VALUE and remove simple quotes."
  (string-trim (string-trim value) "['\"]" "['\"]"))

(defun harness-wiki-index--front ()
  "Read supported front matter in this buffer, leaving point at the body."
  (goto-char (point-min))
  (let (fields key)
    (when (and (looking-at "---[ \t]*$")
               (save-excursion (forward-line 1) (re-search-forward "^---[ \t]*$" nil t)))
      (forward-line 1)
      (while (not (looking-at "---[ \t]*$"))
        (cond
         ((looking-at "\\([a-zA-Z_-]+\\):[ \t]*\\(.*\\)$")
          (setq key (downcase (match-string 1)))
          (let ((val (string-trim (match-string 2))))
            (push (cons key
                        (if (member key '("tags" "aliases" "sources"))
                            (mapcar #'harness-wiki-index--value
                                    (split-string (string-trim val "\\[" "\\]") "," t "[ \t]+"))
                          (harness-wiki-index--value val)))
                  fields)))
         ((and (member key '("tags" "aliases" "sources"))
               (looking-at "[ \t]*- +\\(.+\\)$"))
          (setcdr (car fields) (append (cdar fields)
                                       (list (harness-wiki-index--value (match-string 1)))))))
        (forward-line 1))
      (forward-line 1))
    fields))

(defun harness-wiki-index--walk (visit)
  "Call VISIT on each body line outside fenced code, starting at point.
Pass the line number and heading depth (nil for ordinary text).
On a heading, visit the first character after the Markdown prefix.
Return a non-nil value for an unterminated code block."
  (let ((line (line-number-at-pos)) fence)
    (while (not (eobp))
      (cond
       ((looking-at " *\\(```+\\|~~~+\\)")
        (let ((run (match-string-no-properties 1)))
          (cond ((null fence) (setq fence run))
                ((and (string-prefix-p fence run)
                      (string-match-p "\\`[ \t]*\\'"
                                      (buffer-substring-no-properties (match-end 0) (line-end-position))))
                 (setq fence nil)))))
       ((not fence)
        (save-excursion
          (let ((level (when (looking-at "\\(#+\\) +[^ \n]")
                         (prog1 (- (match-end 1) (point))
                           (goto-char (1- (match-end 0)))))))
            (funcall visit line level)))))
      (forward-line 1)
      (cl-incf line))
    fence))

(defconst harness-wiki-index-inline-re
  (concat "`[^`\n]*`\\|" harness-wiki-index-link-re)
  "Inline code or a Wiki link with a captured target.")

(defun harness-wiki-index--excerpt (position)
  "Return a short readable excerpt around the link at POSITION."
  (let* ((start (max (line-beginning-position) (- position 56)))
         (end (min (line-end-position) (+ position 112)))
         (text (buffer-substring-no-properties start end)))
    (concat (when (> start (line-beginning-position)) "…")
            (string-trim
             (replace-regexp-in-string
              harness-wiki-index-link-re
              (lambda (link) (or (match-string 3 link)
                                 (file-name-nondirectory (match-string 1 link))))
              text t t))
            (when (< end (line-end-position)) "…"))))

(defun harness-wiki-index--page (root id headings)
  "Return metadata for ID in ROOT with agenda section HEADINGS."
  (let* ((file (expand-file-name (concat id ".md") root))
         (chunk (and (string-prefix-p "raw/" id)
                     (not (string-suffix-p "/_map" id)))))
    (if chunk (list :id id :title (file-name-nondirectory id) :tier 'source)
      (with-temp-buffer
        (harness-wiki-index--insert id file)
        (let* ((fields (harness-wiki-index--front))
               (title (cdr (assoc "title" fields)))
               (context (string-suffix-p "/context" id))
               (tier (cond ((string-prefix-p "raw/" id) 'map)
                           ((string-match-p "/notes/" id) 'evidence)
                           (context 'context)
                           ((member (file-name-nondirectory id) '("index" "log")) 'home)
                           (t 'article)))
               links sections agenda kind excerpts)
          (harness-wiki-index--walk
           (lambda (line level)
             (cond
              (level
               (let ((label (buffer-substring-no-properties (point) (line-end-position))))
                 (when (and (= level 1) (string-empty-p (or title ""))) (setq title label))
                 (push (cons label line) sections)
                 (when (and context (<= level 2))
                   (setq kind (cl-loop for (re . value) in headings
                                       when (string-match-p re label) return value)))))
              ((looking-at "[ \t]*\\(?:[-*]\\|[0-9]+[.]\\) +\\[ \\] +\\(.+\\)$")
               (push (list 'task line (match-string 1)) agenda))
              ((looking-at "[ \t]*\\(?:[-*]\\|[0-9]+[.]\\) +\\[[xX]\\]") nil)
              ((and kind (looking-at "[ \t]*\\(?:[-*]\\|[0-9]+[.]\\) +\\(.+\\)$"))
               (push (list kind line (match-string 1)) agenda)))
             (while (re-search-forward harness-wiki-index-inline-re (line-end-position) t)
               (when (match-beginning 1)
                 (push (cons (string-trim (match-string 1)) line) links)
                 (unless (eq tier 'map)
                   (push (harness-wiki-index--excerpt (match-beginning 0)) excerpts))))))
          (list :id id :tier tier :title (if (string-empty-p (or title ""))
                                             (file-name-nondirectory id) title)
                :description (cdr (assoc "description" fields))
                :tags (cdr (assoc "tags" fields)) :aliases (cdr (assoc "aliases" fields))
                :updated (or (cdr (assoc "updated" fields)) (cdr (assoc "created" fields)))
                :category (cdr (assoc "category" fields))
                :sources (cdr (assoc "sources" fields))
                :links (nreverse links) :excerpts (nreverse excerpts) :sections (nreverse sections)
                :agenda (nreverse agenda)))))))

(defun harness-wiki-index-names (pages)
  "Build a basename and alias lookup for PAGES."
  (let ((names (make-hash-table :test #'equal)))
    (dolist (page pages names)
      (let ((id (plist-get page :id)))
        (dolist (label (cons (file-name-nondirectory id) (plist-get page :aliases)))
          (cl-pushnew id (gethash label names) :test #'equal))))))

(defun harness-wiki-index-key (name)
  "Normalize the link NAME used for resolution and invalidation."
  (string-remove-suffix ".md" (string-trim name)))

(defun harness-wiki-index-targets (name pages names)
  "Look up NAME in PAGES and NAMES, preserving ambiguous matches."
  (let ((id (harness-wiki-index-key name)))
    (cond ((gethash id pages) (list id))
          ((and (string-prefix-p "raw/" id) (gethash (concat id "/_map") pages))
           (list (concat id "/_map")))
          ((not (string-search "/" id)) (gethash id names)))))

(defun harness-wiki-index--changed (root)
  "Return the set of locally modified Markdown paths in ROOT."
  (let ((default-directory root) (inhibit-message t))
    (with-temp-buffer
      (when (and (executable-find "git")
                 (zerop (process-file "git" nil '(t nil) nil "--no-optional-locks"
                                      "status" "--porcelain" "--no-renames" "-z"
                                      "--untracked-files=all" "--" "projects" "resources" "index.md" "log.md")))
        (cl-loop for entry in (split-string (buffer-string) "\0" t)
                 when (string-suffix-p ".md" entry)
                 collect (file-name-sans-extension (substring entry 3)))))))

(defun harness-wiki-index--stamp (root id)
  "Identify the saved version of ID under ROOT."
  (when-let* ((attrs (file-attributes (expand-file-name (concat id ".md") root))))
    (list (file-attribute-size attrs) (file-attribute-modification-time attrs)
          (file-attribute-status-change-time attrs) (file-attribute-inode-number attrs))))

(defun harness-wiki-index--scan (root archive headings &optional previous)
  "Scan ROOT and optionally ARCHIVE with HEADINGS and PREVIOUS file stamps."
  (let ((changed (make-hash-table :test #'equal)) (old (make-hash-table :test #'equal)) pages)
    (dolist (id (harness-wiki-index--changed root)) (puthash id t changed))
    (dolist (pair previous) (puthash (car pair) (cdr pair) old))
    (dolist (id (harness-wiki-index--paths root archive))
      (let* ((stamp (unless (assoc id harness-wiki-index--snapshots)
                      (harness-wiki-index--stamp root id)))
             (page (if (and stamp (equal stamp (gethash id old)))
                       (list :id id :reuse t)
                     (plist-put (harness-wiki-index--page root id headings) :stamp stamp))))
        (when (gethash id changed) (setq page (plist-put page :changed t)))
        (push page pages)))
    (nreverse pages)))

(defun harness-wiki-index--search (root terms archive)
  "Rank matches for TERMS under ROOT and optionally ARCHIVE."
  (let ((case-fold-search t) results)
    (dolist (id (harness-wiki-index--paths root archive))
      (unless (and (string-prefix-p "raw/" id) (not (string-suffix-p "/_map" id)))
        (with-temp-buffer
          (harness-wiki-index--insert id (expand-file-name (concat id ".md") root))
          (let* ((meta (harness-wiki-index--front))
                 (body (point))
                 (title (format "%s %s %s %s" id (cdr (assoc "title" meta))
                                (cdr (assoc "tags" meta)) (cdr (assoc "aliases" meta))))
                 (description (or (cdr (assoc "description" meta)) ""))
                 (score 0) (matched 0) line snippet)
            (dolist (term terms)
              (let ((re (regexp-quote term)))
                (goto-char body)
                (let ((in-title (string-match-p re title))
                      (in-desc (string-match-p re description))
                      (hit (re-search-forward re nil t)))
                  (when (or in-title in-desc hit)
                    (cl-incf matched)
                    (cl-incf score (+ (if in-title 10 0) (if in-desc 5 0) (if hit 1 0)))
                    (when (and hit (not line))
                      (setq line (line-number-at-pos)
                            snippet (buffer-substring (line-beginning-position)
                                                      (min (line-end-position)
                                                           (+ (line-beginning-position) 240)))))))))
            (when (> score 0)
              (push (list :id id :line line :snippet (or snippet description)
                          :score (+ score (* 100 matched))) results))))))
    (seq-take (sort (nreverse results)
                    (lambda (a b) (> (plist-get a :score) (plist-get b :score)))) 80)))

(defun harness-wiki-index--delta (root headings previous single)
  "Return edited and deleted IDs under ROOT for HEADINGS and PREVIOUS state.
SINGLE requests only the file just saved, without a vault walk."
  (if single
      (let ((file (harness-wiki-index-safe root single)))
        (if (file-regular-p file)
            (let ((page (harness-wiki-index--page root single headings)))
              (setq page (plist-put page :stamp (harness-wiki-index--stamp root single)))
              (when (member single (harness-wiki-index--changed root))
                (setq page (plist-put page :changed t)))
              (list (list page) nil))
          (list nil (list single))))
    (let ((old (make-hash-table :test #'equal)) modified)
      (dolist (entry previous) (puthash (car entry) (cdr entry) old))
      (dolist (row (harness-wiki-index--scan root nil headings
                                             (mapcar (lambda (item) (cons (car item) (cadr item))) previous)))
        (let ((id (plist-get row :id)))
          (unless (and (plist-get row :reuse)
                       (eq (cadr (gethash id old)) (plist-get row :changed)))
            (push row modified))
          (remhash id old)))
      (list (nreverse modified) (hash-table-keys old)))))

(defun harness-wiki-index-job (request)
  "Execute a local, read-only REQUEST from the UI or a scoped wiki tool."
  (pcase-let ((`(,action ,root ,arg ,archive . ,_) request)
              (harness-wiki-index--snapshots (nth 4 request)))
    (unless (and (stringp root) (not (file-remote-p root)) (file-directory-p root))
      (error "Choose a local wiki directory"))
    (pcase action
      ('delta (harness-wiki-index--delta root arg (nth 5 request) (nth 6 request)))
      ('index (harness-wiki-index--scan root archive arg (nth 5 request)))
      ('search (harness-wiki-index--search root (split-string arg nil t) archive))
      ('read
       (pcase-let ((`(,id ,start) arg))
         (let ((file (harness-wiki-index-safe root id archive)))
           (unless (file-regular-p file) (error "Missing wiki page"))
           (with-temp-buffer
             (insert-file-contents file)
             (goto-char (point-min))
             (forward-line (max 0 (1- (or start 1))))
             (buffer-substring (point) (min (point-max) (+ (point) 12000)))))))
      (_ (error "Unknown wiki request")))))

(provide 'harness-wiki-index)
;;; harness-wiki-index.el ends here
