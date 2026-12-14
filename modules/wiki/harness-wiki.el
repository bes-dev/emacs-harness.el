;;; harness-wiki.el --- Local Markdown wiki with optional agent assistance -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT
;; Author: Sergei Belousov
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1") (emacs-harness "0.2.0"))

;;; Commentary:
;; A project wiki over ordinary files.  The graph lives in memory.
;; Compilation, search and agent tools run in background jobs.  Navigation
;; does not start a model.  Use the optional page mode alongside Markdown.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'button)
(require 'xref)
(require 'emacs-harness)
(require 'emacs-harness-ui)
(require 'emacs-harness-task)
(require 'emacs-harness-graph)
(require 'harness-wiki-graph)

(defgroup harness-wiki nil "Local project wiki." :group 'emacs-harness)
(defcustom harness-wiki-directory nil
  "Optional default directory for local Wiki commands."
  :type '(choice (const nil) directory))
(defcustom harness-wiki-agenda-headings
  '(("open questions\\|unresolved\\|pending" . question)
    ("decisions\\|resolved" . decision))
  "Regular expressions and kinds for context headings."
  :type '(alist :key-type regexp :value-type symbol))
(defcustom harness-wiki-stale-days 90
  "Age in days at which an article is worth revisiting."
  :type 'integer)
(defcustom harness-wiki-sync-function nil
  "Optional interactive sync command explicitly provided by the user."
  :type '(choice (const nil) function))

(autoload 'harness-wiki-move "harness-wiki-move" nil t)
(autoload 'harness-wiki-chat "harness-wiki-chat" nil t)
(autoload 'harness-wiki-discuss "harness-wiki-chat" nil t)
(autoload 'harness-wiki-ingest "harness-wiki-chat" nil t)
(autoload 'harness-wiki-review "harness-wiki-chat" nil t)
(autoload 'harness-wiki-capture "harness-wiki-edit" nil t)
(autoload 'harness-wiki-article "harness-wiki-edit" nil t)
(autoload 'harness-wiki-reader-mode "harness-wiki-reader" nil t)
(autoload 'harness-wiki-page-mode "harness-wiki-edit" nil t)
(autoload 'harness-wiki-global-mode "harness-wiki-edit" nil t)
(autoload 'harness-wiki-insert-link "harness-wiki-edit" nil t)
(autoload 'harness-wiki-follow "harness-wiki-edit" nil t)
(autoload 'harness-wiki-toc "harness-wiki-edit" nil t)
(autoload 'harness-wiki-diff "harness-wiki-edit" nil t)
(autoload 'harness-wiki-history "harness-wiki-edit" nil t)

(cl-defstruct (harness-wiki-request (:constructor harness-wiki--request))
  again callbacks cancel)
(defvar harness-wiki--graphs (make-hash-table :test #'equal) "Snapshots by local root.")
(defvar harness-wiki--requests (make-hash-table :test #'equal) "Index requests by root.")
(defvar-local harness-wiki-root nil "Root associated with this view.")
(defvar-local harness-wiki--view nil "View descriptor.")
(defvar-local harness-wiki--past nil "Previous views and their anchors.")
(defvar-local harness-wiki--future nil "Forward views.")
(defvar-local harness-wiki--status nil "Current operation.")
(defvar-local harness-wiki--folds nil "Section overlays.")
(defvar-local harness-wiki--query nil "Active search token.")

(defvar harness-wiki--recent nil "Local folders opened during this Emacs session.")

(defun harness-wiki--kb-p (&optional root)
  "Check ROOT for the structured knowledge base layout."
  (eq (car (harness-wiki-index-profile (or root (harness-wiki-root)))) 'kb))

(defun harness-wiki--job (request done &optional policy)
  "Run REQUEST under the captured profile POLICY and call DONE."
  (let* ((root (cadr request))
         (profile (or policy (harness-wiki-index-profile root))))
    (unless (equal profile (harness-wiki-index-profile root))
      (user-error "The Wiki profile changed.  Reopen the conversation"))
    (emacs-harness-job
     "harness-wiki-index" 'harness-wiki-index-scoped-job (cons profile request)
     (lambda (value why)
       (if (equal profile (harness-wiki-index-profile root))
           (funcall done value why)
         (funcall done nil "Wiki profile changed"))))))

(defun harness-wiki-root ()
  "Return the current local root."
  (let ((dir (or harness-wiki-root harness-wiki-directory (car harness-wiki--recent))))
    (unless (and dir (not (file-remote-p dir)) (file-directory-p dir))
      (user-error "Set harness-wiki-directory or use M-x harness-wiki-open"))
    (file-name-as-directory (expand-file-name dir))))

(defun harness-wiki-current (&optional optional)
  "Return the active graph; return nil if OPTIONAL and unavailable."
  (or (gethash (harness-wiki-root) harness-wiki--graphs)
      (unless optional (user-error "Open the wiki first to build its index"))))

(defun harness-wiki-page (id)
  "Return metadata for ID."
  (gethash id (harness-wiki-graph-pages (harness-wiki-current))))

(defun harness-wiki-targets (name)
  "Return all legitimate resolutions of NAME."
  (let ((graph (harness-wiki-current)))
    (harness-wiki-index-targets name (harness-wiki-graph-pages graph)
                                (harness-wiki-graph-names graph))))

(defun harness-wiki--snapshots (root)
  "Collect unsaved local Wiki pages in ROOT for interactive use only."
  (let (pages)
    (dolist (buf (buffer-list) pages)
      (with-current-buffer buf
        (when (and (bound-and-true-p harness-wiki-page-mode) (buffer-modified-p)
                   (equal harness-wiki-root root) buffer-file-name
                   (string-prefix-p root buffer-file-name)
                   (string-suffix-p ".md" buffer-file-name))
          (let ((id (substring buffer-file-name (length root) -3)))
            (when (and (not (string-prefix-p "raw/" id))
                       (equal buffer-file-name (ignore-errors (harness-wiki-index-safe root id))))
              (save-restriction
                (widen)
                (push (cons id (buffer-substring-no-properties (point-min) (point-max))) pages)))))))))

(defun harness-wiki-task-visit (source)
  "Open the saved page position in SOURCE without changing the page."
  (pcase-let ((`(,root ,id ,line ,text) source))
    (let ((harness-wiki-root root))
      (harness-wiki-goto id line text))))

(unless (assq 'wiki emacs-harness-task-sources)
  (setf (alist-get 'wiki emacs-harness-task-sources) #'harness-wiki-task-visit))

(defun harness-wiki-task ()
  "Capture a local task from a page or agenda entry."
  (interactive)
  (unless emacs-harness-task-create-function (user-error "Load a task provider such as ADE"))
  (let* ((root (harness-wiki-root)) (id (harness-wiki-id))
         (row (harness-wiki--target))
         (line (if row (or (nth 2 row) 1) (line-number-at-pos nil t)))
         (text (if row (nth 3 row)
                 (string-trim (buffer-substring-no-properties
                               (line-beginning-position) (line-end-position))))))
    (harness-wiki-index-safe root id)
    (funcall emacs-harness-task-create-function
             (read-string "Local task: " (if (string-blank-p (or text "")) id text))
             (list 'wiki root id line text))))

(defun harness-wiki--patch (root old delta headings)
  "Apply the worker DELTA for ROOT to OLD under HEADINGS."
  (pcase-let ((`(,rows ,deleted) delta))
    (if (and old (not rows) (not deleted)
             (equal (harness-wiki-graph-cutoff old)
                    (format-time-string "%F" (time-subtract nil (* 86400 harness-wiki-stale-days)))))
        old
      (harness-wiki--build
       root
       (mapcar (lambda (row)
                 (if (plist-get row :reuse)
                     (plist-put (copy-sequence (gethash (plist-get row :id)
                                                        (harness-wiki-graph-pages old)))
                                :changed (plist-get row :changed))
                   row))
               rows)
       old deleted headings))))

(defun harness-wiki--indexed (root ticket old headings delta why)
  "Publish DELTA or WHY for ROOT if TICKET still owns OLD and HEADINGS."
  (when (eq ticket (gethash root harness-wiki--requests))
    (remhash root harness-wiki--requests)
    (let ((callbacks (harness-wiki-request-callbacks ticket)))
      (if (harness-wiki-request-again ticket)
          (harness-wiki--start-index root callbacks nil)
        (let ((graph (unless why (harness-wiki--patch root old delta headings)))
              (view (get-buffer (harness-wiki--name root))))
          (when graph (puthash root graph harness-wiki--graphs))
          (when view
            (with-current-buffer view
              (when (and graph (emacs-harness-table-visible-p "Links"))
                (emacs-harness-table-update "Links"))
              (unless harness-wiki--query
                (setq harness-wiki--status why)
                (harness-wiki--render))))
          (dolist (fn (reverse callbacks))
            (with-demoted-errors "Wiki: %S" (funcall fn graph why))))))))

(defun harness-wiki-index (root &optional callback single)
  "Update ROOT asynchronously and call CALLBACK with the graph and failure.
SINGLE is a saved page ID.  Overlapping refreshes converge on a full scan."
  (if-let* ((pending (gethash root harness-wiki--requests)))
      (progn
        (when callback (push callback (harness-wiki-request-callbacks pending)))
        (setf (harness-wiki-request-again pending) t))
    (harness-wiki--start-index root (and callback (list callback)) single)))

(defun harness-wiki--start-index (root callbacks single)
  "Start a refresh of ROOT or SINGLE with waiting CALLBACKS."
  (let* ((ticket (harness-wiki--request :callbacks callbacks))
         (headings (copy-tree harness-wiki-agenda-headings))
         (graph (gethash root harness-wiki--graphs))
         (old (and graph (ignore-errors (equal headings (harness-wiki-graph-headings graph))) graph))
         (id (and old single))
         (stamps (when (and old (not id))
                   (cl-loop for page being the hash-values of (harness-wiki-graph-pages old)
                            collect (list (plist-get page :id)
                                          (and (or (not (plist-get page :links))
                                                   (plist-member page :excerpts))
                                               (plist-get page :stamp))
                                          (plist-get page :changed))))))
    (puthash root ticket harness-wiki--requests)
    (setf (harness-wiki-request-cancel ticket)
          (harness-wiki--job
           (list 'delta root headings nil (unless id (harness-wiki--snapshots root)) stamps id)
           (apply-partially #'harness-wiki--indexed root ticket old headings)))))

(defun harness-wiki--name (root)
  "Return a stable view name for ROOT."
  (format "*Wiki · %s · %s*" (file-name-nondirectory (directory-file-name root))
          (substring (secure-hash 'sha1 root) 0 6)))

(defun harness-wiki--title (id)
  "Return the display name for ID."
  (or (plist-get (harness-wiki-page id) :title) id))

(defun harness-wiki--heading (label &optional count)
  "Insert a section LABEL with optional COUNT."
  (insert "\n")
  (insert (propertize (concat "  " label (if count (format "  %d" count) ""))
                      'face 'outline-2 'wiki-heading label) "\n"))

(defun harness-wiki--row (label target &optional detail)
  "Insert selectable LABEL for TARGET with optional DETAIL."
  (let ((start (point)))
    (insert "    ")
    (insert-text-button label 'follow-link t 'face 'link
                        'help-echo "Open with RET"
                        'action (lambda (button)
                                  (goto-char (button-start button))
                                  (harness-wiki-visit)))
    (when (and detail (not (string-empty-p detail)))
      (insert (propertize (concat "   " detail) 'face 'shadow)))
    (insert "\n")
    (put-text-property start (point) 'wiki-target target)))

(defun harness-wiki--pages (title ids &optional limit)
  "Insert TITLE and links to IDS, optionally up to LIMIT."
  (harness-wiki--heading title (length ids))
  (dolist (id (if limit (seq-take ids limit) ids))
    (let ((page (harness-wiki-page id)))
      (harness-wiki--row (harness-wiki--title id) (list 'page id)
                         (or (plist-get page :description) (plist-get page :category)))))
  (when (and limit (> (length ids) limit))
    (harness-wiki--row "Show all" (list 'list title ids))))

(defun harness-wiki--project-title (root)
  "Prefer the authored index title for ROOT."
  (let ((title (plist-get (harness-wiki-page (concat root "/index")) :title)))
    (if (and title (not (string-equal-ignore-case title "index"))) title
      (capitalize (replace-regexp-in-string "[-_]" " " (file-name-nondirectory root))))))

(defun harness-wiki--folder (graph prefix)
  "Show direct pages and subfolders of PREFIX in GRAPH."
  (let (files folders)
    (dolist (id (harness-wiki-graph-articles graph))
      (when (string-prefix-p prefix id)
        (let ((slash (string-search "/" id (length prefix))))
          (if slash (push (substring id 0 (1+ slash)) folders)
            (push id files)))))
    (setq files (nreverse files))
    (when-let* ((entry (seq-find (lambda (id) (member (file-name-nondirectory id)
                                                       '("README" "index" "Home"))) files)))
      (setq files (cons entry (delete entry files))))
    (when files (harness-wiki--pages "Pages" files 30))
    (when folders
      (harness-wiki--heading "Folders")
      (dolist (folder (delete-dups (nreverse folders)))
        (harness-wiki--row (substring folder (length prefix)) (list 'folder folder))))
    (unless (or files folders)
      (insert "  No Markdown pages here.  N new page   o open folder   P profile\n"))))

(defun harness-wiki--home (graph)
  "Show open articles and the library in GRAPH."
  (let ((roots (sort (hash-table-keys (harness-wiki-graph-projects graph)) #'string<))
        (root (harness-wiki-root)) recent)
    (dolist (buf (buffer-list))
      (with-current-buffer buf
        (when (and (bound-and-true-p harness-wiki-page-mode) (equal harness-wiki-root root)
                   buffer-file-name)
          (let ((id (ignore-errors (harness-wiki-id))))
            (when (eq (plist-get (harness-wiki-page id) :tier) 'article)
              (push id recent))))))
    (when recent (harness-wiki--pages "Continue reading" (nreverse recent) 4))
    (if (not (harness-wiki--kb-p root))
        (harness-wiki--folder graph "")
      (harness-wiki--library roots))))

(defun harness-wiki--library (roots)
  "Render the project and resource ROOTS of a structured library."
  (when (harness-wiki-page "index")
    (harness-wiki--heading "Library")
    (harness-wiki--row "Vault index" '(page "index")))
  (dolist (kind '("projects" "resources"))
    (when-let* ((items (seq-filter (lambda (id) (string-prefix-p (concat kind "/") id)) roots)))
      (harness-wiki--heading (capitalize kind))
      (dolist (id items)
        (let ((index (harness-wiki-page (concat id "/index")))
              (context (harness-wiki-page (concat id "/context"))))
          (harness-wiki--row (harness-wiki--project-title id) (list 'project id)
                             (or (plist-get index :description) (plist-get context :description)))))))
  (unless (or roots (harness-wiki-page "index"))
    (insert "  Press N to write your first article.\n")))

(defun harness-wiki-tools ()
  "Show maintenance and source views."
  (interactive)
  (harness-wiki--route '(tools)))

(defun harness-wiki--project-view (graph root)
  "Show categories in GRAPH under ROOT."
  (let* ((ids (sort (copy-sequence (gethash root (harness-wiki-graph-projects graph))) #'string<))
         (overview (list (concat root "/index") (concat root "/context")))
         (groups (seq-group-by
                  (lambda (id)
                    (let ((parts (split-string (substring id (1+ (length root))) "/")))
                      (if (cdr parts) (car parts) "Articles")))
                  (seq-difference ids overview))))
    (dolist (entry '(("index" . "Contents") ("context" . "Current state")))
      (let ((id (concat root "/" (car entry))))
        (when (member id ids)
          (harness-wiki--row (cdr entry) (list 'page id) (plist-get (harness-wiki-page id) :description)))))
    (dolist (group groups)
      (when (cdr group) (harness-wiki--pages (capitalize (car group)) (cdr group))))))

(defun harness-wiki--agenda (graph)
  "Show open tasks, questions and decisions from GRAPH."
  (dolist (kind '(task question decision))
    (let ((rows (seq-filter (lambda (r) (eq (cadr r) kind))
                            (harness-wiki-graph-agenda graph))))
      (harness-wiki--heading (pcase kind ('task "Open tasks") ('question "Open questions")
                                    (_ "Decisions")) (length rows))
      (pcase-dolist (`(,id ,_ ,line ,text) rows)
        (harness-wiki--row text (list 'page id line text) id)))))

(defun harness-wiki--target ()
  "Return the action under point."
  (get-text-property (line-beginning-position) 'wiki-target))

(defun harness-wiki-id ()
  "Return the current article ID or signal a user error."
  (or (pcase (harness-wiki--target) (`(page ,id . ,_) id))
      (when (and buffer-file-name (file-in-directory-p buffer-file-name (harness-wiki-root)))
        (file-name-sans-extension (file-relative-name buffer-file-name (harness-wiki-root))))
      (user-error "Select a page first")))

(defun harness-wiki--mentions (from to)
  "Return (LINE TARGET EXCERPT) for each line in FROM linking to TO."
  (let* ((page (harness-wiki-page from))
         (excerpts (plist-get page :excerpts)) rows)
    (pcase-dolist (`(,name . ,line) (plist-get page :links))
      (let ((excerpt (pop excerpts)))
        (when (and (not (equal line (caar rows))) (equal (harness-wiki-targets name) (list to)))
          (push (list line name (or excerpt (format "Line %d" line))) rows))))
    (if rows (nreverse rows)
      (when-let* ((source (seq-find (lambda (path)
                                      (equal (harness-wiki-targets (string-remove-suffix "/" path))
                                             (list to)))
                                    (plist-get page :sources))))
        (list (list 1 source "Source declaration"))))))

(defun harness-wiki--nearby (id)
  "Insert the local table of contents and connections for ID."
  (let* ((page (harness-wiki-page id))
         (back (harness-wiki--edges id t))
         (links (harness-wiki--edges id nil)))
    (insert "  " (propertize (harness-wiki--title id) 'face 'bold) "\n")
    (harness-wiki--heading "Contents")
    (dolist (section (plist-get page :sections))
      (harness-wiki--row (car section) (list 'page id (cdr section) (car section))))
    (when back
      (harness-wiki--heading "Linked from" (length back))
      (dolist (from (sort (copy-sequence back) #'string<))
        (pcase-dolist (`(,line ,target ,excerpt) (harness-wiki--mentions from id))
          (harness-wiki--row (harness-wiki--title from) (list 'page from line target) excerpt))))
    (harness-wiki--pages "Links to" (seq-remove (lambda (to) (string-prefix-p "raw/" to)) links))
    (harness-wiki--pages "Sources" (seq-filter (lambda (to) (string-prefix-p "raw/" to)) links))))

(defvar-local harness-wiki--intent nil "Command, point and tick waiting for the first index.")

(defun harness-wiki--abandon ()
  "Cancel the pending action on further user input."
  (setq harness-wiki--intent nil)
  (remove-hook 'pre-command-hook #'harness-wiki--abandon t))

(defun harness-wiki--untouched-p ()
  "Return non-nil if the command still has its original location."
  (and harness-wiki--intent (= (point) (nth 1 harness-wiki--intent))
       (= (buffer-chars-modified-tick) (nth 2 harness-wiki--intent))))

(defvar-local harness-wiki--rendered nil "Last route rendered in this buffer.")

(defun harness-wiki--render (&optional focus)
  "Render the current route and preserve FOCUS or the selected entry."
  (let ((resume (harness-wiki--untouched-p))
        (current (or focus (harness-wiki--target))) (inhibit-read-only t)
        (graph (harness-wiki-current t)) (view harness-wiki--view)
        (folded (when (eq harness-wiki--view harness-wiki--rendered)
                  (delq nil (mapcar (lambda (ov) (when (overlay-buffer ov) (overlay-get ov 'section)))
                                   harness-wiki--folds))))
        (heading (and (eq harness-wiki--view harness-wiki--rendered)
                      (get-text-property (line-beginning-position) 'wiki-heading))))
    (setq harness-wiki--rendered view)
    (mapc #'delete-overlay harness-wiki--folds)
    (setq harness-wiki--folds nil)
    (erase-buffer)
    (cond
     ((not graph) (insert "  " (or harness-wiki--status "Indexing…") "\n"))
     (t
      (pcase view
        ('(home) (harness-wiki--home graph))
        ('(tools)
         (harness-wiki--heading "Maintenance")
         (harness-wiki--row "Agenda" '(agenda))
         (harness-wiki--row "Review changes" '(changes))
         (harness-wiki--row "Link health" '(health))
         (when (harness-wiki--kb-p)
           (harness-wiki--row "Source maps" '(sources))
           (when (harness-wiki-page "log") (harness-wiki--row "Activity log" '(page "log")))))
        ('(agenda) (harness-wiki--agenda graph))
        ('(changes) (harness-wiki--pages "Changed pages" (harness-wiki-graph-changed graph)))
        ('(sources) (harness-wiki--pages "Source maps" (harness-wiki-graph-sources graph)))
        ('(health)
         (harness-wiki--heading "Link health" (length (harness-wiki-graph-issues graph)))
         (pcase-dolist (`(,id ,line ,kind ,target) (harness-wiki-graph-issues graph))
           (harness-wiki--row (concat kind " · " target) (list 'page id line) id)))
        (`(folder ,prefix) (harness-wiki--folder graph prefix))
        (`(project ,project) (harness-wiki--project-view graph project))
        (`(related ,id) (harness-wiki--nearby id))
        (`(list ,label ,ids) (harness-wiki--pages label ids))
        (`(filter ,query)
         (harness-wiki--pages (concat "Filter · " query) (harness-wiki-query-ids query)))
        (`(search ,terms ,hits)
         (harness-wiki--heading (concat "Search · " terms) (length hits))
         (unless hits (insert "    No results. Press / to try another query.\n"))
         (dolist (hit hits)
           (let ((id (plist-get hit :id)))
             (harness-wiki--row (harness-wiki--title id)
                                (list 'page id (plist-get hit :line)
                                      (plist-get hit :snippet))
                                (concat id " · " (or (plist-get hit :snippet) "")))))))))
    (goto-char (point-min))
    (let (first found)
      (while (and (not (eobp)) (or folded (not found)))
        (let ((target (harness-wiki--target)) (section (get-text-property (point) 'wiki-heading)))
          (when (and section (member section folded)) (harness-wiki-toggle))
          (when (and heading (equal section heading)) (setq found (point)))
          (when (and target (not (invisible-p (point))))
            (unless first (setq first (point)))
            (when (equal current target) (setq found (point)))))
        (forward-line 1))
      (goto-char (or found first (point-min))))
    (when resume
      (setcdr harness-wiki--intent (list (point) (buffer-chars-modified-tick))))
    (set-buffer-modified-p nil)
    (force-mode-line-update)))

(defun harness-wiki--view-buffer (root)
  "Return the overview belonging to ROOT."
  (let ((buffer (get-buffer-create (harness-wiki--name root))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'harness-wiki-mode)
        (harness-wiki-mode)
        (setq harness-wiki-root root default-directory root harness-wiki--view '(home))))
    buffer))

(defun harness-wiki--route (view)
  "Navigate to VIEW and retain the current location."
  (when harness-wiki--query (harness-wiki-cancel))
  (unless (equal view harness-wiki--view)
    (push (cons harness-wiki--view (harness-wiki--target)) harness-wiki--past)
    (setq harness-wiki--future nil harness-wiki--view view))
  (harness-wiki--render))

(defun harness-wiki--show (view)
  "Show VIEW of the active vault."
  (let* ((root (harness-wiki-root)) (buf (harness-wiki--view-buffer root)))
    (pop-to-buffer-same-window buf)
    (harness-wiki--route view)
    (unless (harness-wiki-current t) (harness-wiki-refresh))))

(defun harness-wiki--choose-profile ()
  "Read a profile name with completion."
  (let ((choices (cons '("Auto" . auto)
                       (mapcar (lambda (profile) (cons (cadr profile) (car profile)))
                               harness-wiki-profiles))))
    (cdr (assoc (completing-read "Profile: " choices nil t nil nil "Auto") choices))))

;;;###autoload
(defun harness-wiki-start ()
  "Choose an existing folder, a new knowledge base or a recent folder."
  (interactive)
  (let* ((open "Open a folder") (new "Create a knowledge base")
         (choice (completing-read "Wiki: " (append (list open new) harness-wiki--recent)
                                  nil t nil nil open)))
    (cond
     ((equal choice open) (call-interactively #'harness-wiki-open))
     ((equal choice new)
      (let ((dir (read-directory-name "New knowledge base: ")))
        (when (or (file-remote-p dir) (file-exists-p dir))
          (user-error "Choose a new local directory"))
        (make-directory (expand-file-name "projects" dir) t)
        (make-directory (expand-file-name "resources" dir))
        (harness-wiki-open dir 'kb)))
     (t (harness-wiki-open choice)))))

;;;###autoload
(defun harness-wiki ()
  "Open the current wiki or start with a folder picker."
  (interactive)
  (if (or harness-wiki-root harness-wiki-directory harness-wiki--recent)
      (harness-wiki--show '(home))
    (harness-wiki-start)))

(defun harness-wiki-change-profile ()
  "Choose the current folder's profile and rebuild its local index."
  (interactive)
  (harness-wiki-open (harness-wiki-root) (harness-wiki--choose-profile)))

;;;###autoload
(defun harness-wiki-open (directory &optional profile)
  "Browse DIRECTORY with optional PROFILE.  With a prefix, choose a profile."
  (interactive (list (read-directory-name "Wiki directory: " nil nil t)
                     (when current-prefix-arg (harness-wiki--choose-profile))))
  (when (or (file-remote-p directory) (not (file-directory-p directory)))
    (user-error "Choose a local wiki"))
  (let* ((root (file-name-as-directory (expand-file-name directory)))
         (old (harness-wiki-index-profile root))
         (policy (if profile
                     (assq (if (eq profile 'auto) (harness-wiki-index-detect root) profile)
                           harness-wiki-profiles)
                   old)))
    (unless policy (user-error "Unknown Wiki profile"))
    (setq harness-wiki--recent (cons root (delete root harness-wiki--recent)))
    (pop-to-buffer-same-window (harness-wiki--view-buffer root))
    (unless (equal policy old)
      (harness-wiki-cancel)
      (let ((ticket (gethash root harness-wiki--requests)))
        (remhash root harness-wiki--requests)
        (when-let* ((cancel (and ticket (harness-wiki-request-cancel ticket)))) (funcall cancel)))
      (remhash root harness-wiki--graphs)
      (puthash root policy harness-wiki-index--profiles)
      (harness-wiki--abandon)
      (setq harness-wiki--past nil harness-wiki--future nil harness-wiki--view '(home))
      (dolist (buffer (buffer-list))
        (with-current-buffer buffer
          (when (and (bound-and-true-p harness-wiki-page-mode) (equal harness-wiki-root root)
                     (not (ignore-errors (harness-wiki-index-safe root (harness-wiki-id)))))
            (harness-wiki-page-mode -1)))))
    (harness-wiki)
    (when (harness-wiki-current t) (harness-wiki-refresh))))

(defun harness-wiki-refresh (&rest _)
  "Reindex this wiki asynchronously."
  (interactive)
  (setq harness-wiki--status "Indexing…")
  (force-mode-line-update)
  (harness-wiki-index (harness-wiki-root)))

(defun harness-wiki--history (back)
  "Move through the navigation stack according to BACK."
  (when harness-wiki--query (harness-wiki-cancel))
  (let ((entry (if back (pop harness-wiki--past) (pop harness-wiki--future)))
        (here (cons harness-wiki--view (harness-wiki--target))))
    (unless entry (user-error "No more history"))
    (if back (push here harness-wiki--future) (push here harness-wiki--past))
    (setq harness-wiki--view (car entry))
    (harness-wiki--render (cdr entry))))

(defun harness-wiki-back ()
  "Restore the previous view."
  (interactive)
  (harness-wiki--history t))

(defun harness-wiki-forward ()
  "Restore the next view."
  (interactive)
  (harness-wiki--history nil))

(defun harness-wiki-goto (id &optional line text)
  "Visit ID, checking LINE against TEXT when present."
  (let* ((root (harness-wiki-root)) (file (harness-wiki-index-safe root id)))
    (unless (or (file-regular-p file) (find-buffer-visiting file)) (user-error "Missing page: %s" id))
    (xref-push-marker-stack)
    (when (window-parameter (selected-window) 'window-side)
      (select-window (emacs-harness-ui-main-window)))
    (find-file file)
    (setq-local harness-wiki-root root)
    (harness-wiki-page-mode 1)
    (when line
      (goto-char (point-min))
      (forward-line (1- line))
      (when (and text (not (string-empty-p text))
                 (not (save-excursion (search-forward text (line-end-position) t))))
        (goto-char (point-min))
        (unless (search-forward text nil t) (message "Page changed. Refresh with g")))
      (beginning-of-line))))

(defun harness-wiki-read (id &optional line text)
  "Read ID at LINE matching TEXT, respecting ongoing edits."
  (harness-wiki-goto id line text)
  (harness-wiki--resume-reading))

(defun harness-wiki--resume-reading ()
  "Reveal the current target while keeping pending edits writable."
  (unless (or (buffer-modified-p) (bound-and-true-p harness-wiki-reader-mode))
    (harness-wiki-reader-mode 1))
  (harness-wiki-reveal))

(defun harness-wiki-reveal ()
  "Reveal a navigation target inside a folded section."
  (dolist (ov (overlays-at (point)))
    (when (overlay-get ov 'wiki-fold) (delete-overlay ov))))

(defun harness-wiki--visit-mention (id line target)
  "Visit the occurrence of TARGET on LINE of ID, skipping inline code."
  (harness-wiki-goto id line (unless (string-prefix-p "/" target) target))
  (let ((end (line-end-position)) start)
    (save-excursion
      (while (and (not start) (re-search-forward harness-wiki-index-inline-re end t))
        (when (equal (car (harness-wiki-index-link id)) target)
          (setq start (match-beginning 0)))))
    (cond
     (start
      (goto-char start)
      (harness-wiki--resume-reading))
     ((member target (plist-get (harness-wiki-page id) :sources))
      (when (bound-and-true-p harness-wiki-reader-mode) (harness-wiki-reader-mode -1)))
     (t (message "Reference changed. Refresh with g")))))

(defun harness-wiki-visit ()
  "Open the item at point or toggle its heading."
  (interactive)
  (pcase (harness-wiki--target)
    (`(page ,id . ,args)
     (cond
      ((memq (car harness-wiki--view) '(agenda health changes))
       (apply #'harness-wiki-goto id args)
       (when (bound-and-true-p harness-wiki-reader-mode) (harness-wiki-reader-mode -1)))
      ((and args (eq (car harness-wiki--view) 'related)
            (not (equal id (cadr harness-wiki--view))))
       (apply #'harness-wiki--visit-mention id args))
      (t (apply #'harness-wiki-read id args))))
    ('nil (harness-wiki-toggle))
    (route (harness-wiki--route route))))

(defun harness-wiki-next (&optional count)
  "Move by COUNT visible entries."
  (interactive "p")
  (setq count (or count 1))
  (let ((direction (if (< count 0) -1 1)))
    (dotimes (_ (abs count))
      (let ((old (point)))
        (while (and (zerop (forward-line direction)) (not (eobp))
                    (or (invisible-p (point)) (not (harness-wiki--target)))))
        (when (or (eobp) (not (harness-wiki--target))) (goto-char old))))))

(defun harness-wiki-previous ()
  "Select the previous entry."
  (interactive)
  (harness-wiki-next -1))

(defun harness-wiki-toggle ()
  "Fold or reveal the current section."
  (interactive)
  (beginning-of-line)
  (while (and (not (bobp)) (not (get-text-property (point) 'wiki-heading)))
    (forward-line -1))
  (unless (get-text-property (point) 'wiki-heading) (user-error "Move to a section"))
  (let* ((beg (line-beginning-position 2))
         (end (or (text-property-not-all beg (point-max) 'wiki-heading nil) (point-max)))
         (ov (cl-find beg harness-wiki--folds :key #'overlay-start)))
    (if ov
        (progn (delete-overlay ov) (setq harness-wiki--folds (delq ov harness-wiki--folds)))
      (when (< beg end)
        (let ((fold (make-overlay beg end)))
          (overlay-put fold 'section (get-text-property (point) 'wiki-heading))
          (overlay-put fold 'invisible t)
          (overlay-put fold 'isearch-open-invisible #'delete-overlay)
          (push fold harness-wiki--folds))))))

(defun harness-wiki-agenda ()
  "Show tasks, questions and decisions."
  (interactive)
  (harness-wiki--show '(agenda)))

(defun harness-wiki-health ()
  "Show broken links, ambiguous names, orphans and stale articles."
  (interactive)
  (harness-wiki--show '(health)))

(defun harness-wiki--edges (id reverse)
  "Return unique resolved links of ID, or backlinks for REVERSE."
  (if reverse (gethash id (harness-wiki-graph-back (harness-wiki-current)))
    (let ((page (harness-wiki-page id)))
      (if (plist-member page :edges) (plist-get page :edges)
        ;; An index created before a live upgrade has no cached edges yet.
        (let ((g (harness-wiki-current)))
          (car (harness-wiki--resolve page (harness-wiki-graph-pages g)
                                     (harness-wiki-graph-names g))))))))

(defun harness-wiki--reference (from to &optional preview)
  "Visit or PREVIEW the first reference in FROM that resolves to TO."
  (pcase (car (harness-wiki--mentions from to))
    (`(,line ,target ,_)
     (if preview
         (let ((root (harness-wiki-root)))
           (with-current-buffer (window-buffer)
             (harness-wiki--preview-at root from line)))
       (if (string-prefix-p "/" target)
           (harness-wiki--visit-mention from line target)
         (harness-wiki-goto from line target))))
    (_ (user-error "Reference changed.  Refresh the index"))))

(defun harness-wiki-links ()
  "Explore the directed link graph around the page at point."
  (interactive)
  (unless (harness-wiki-defer #'harness-wiki-links)
    (let* ((id (harness-wiki-id)) (view (harness-wiki--view-buffer (harness-wiki-root))))
      (select-window (emacs-harness-ui-main-window))
      (with-current-buffer view
        (emacs-harness-graph-open
         "Links" id
         (lambda (key) (let ((title (harness-wiki--title key)))
                         (if (equal key title) key (concat title " · " key))))
         #'harness-wiki--edges '("Links to" "Linked from") #'harness-wiki-goto
         (lambda ()
           (mapcar (lambda (key) (cons key key))
                   (hash-table-keys (harness-wiki-graph-pages (harness-wiki-current)))))
         #'harness-wiki--reference (lambda (from to) (harness-wiki--reference from to t)))))
      (set-buffer (window-buffer))))

(defun harness-wiki-related ()
  "Show backlinks, outgoing links, sources and headings beside this page."
  (interactive)
  (unless (harness-wiki-defer #'harness-wiki-related)
    (let* ((id (harness-wiki-id)) (view (harness-wiki--view-buffer (harness-wiki-root))))
      (if (eq view (current-buffer)) (harness-wiki--route (list 'related id))
        (with-current-buffer view (harness-wiki--route (list 'related id)))
        (select-window (or (emacs-harness-ui-display view) (user-error "No room for links")))))))

(defun harness-wiki--resume-command (doc win root intent prefix why)
  "Resume INTENT in DOC and WIN under ROOT with PREFIX unless WHY or stale."
  (when (buffer-live-p doc)
    (with-current-buffer doc
      (when (eq intent harness-wiki--intent)
        (let ((ready (and (eq win (selected-window)) (eq doc (window-buffer win))
                          (not (active-minibuffer-window)) (harness-wiki--untouched-p))))
          (harness-wiki--abandon)
          (when ready
            (if why (message "Wiki: %s" why)
              (when (equal root (harness-wiki-root))
                (let ((current-prefix-arg prefix))
                  (call-interactively (car intent)))))))))))

(defun harness-wiki-defer (command)
  "Queue COMMAND for a cold wiki.  Return nil if already indexed."
  (unless (harness-wiki-current t)
    (let* ((root (harness-wiki-root)) (doc (current-buffer))
           (win (selected-window)) (prefix current-prefix-arg)
           (intent (list command (point) (buffer-chars-modified-tick)))
           (ready (lambda (_graph why)
                    (run-at-time 0 nil #'harness-wiki--resume-command
                                 doc win root intent prefix why))))
      (setq harness-wiki--intent intent)
      (add-hook 'pre-command-hook #'harness-wiki--abandon nil t)
      (message "Indexing wiki…")
      (if-let* ((ticket (gethash root harness-wiki--requests)))
          (push ready (harness-wiki-request-callbacks ticket))
        (harness-wiki-index root ready)))
    t))

(defun harness-wiki-choose-page (&optional prompt)
  "Pick a page by title, path or alias using PROMPT."
  (let (items)
    (maphash
     (lambda (id page)
       (unless (eq (plist-get page :tier) 'source)
         (push (cons (concat (plist-get page :title) "  " id "  "
                             (string-join (plist-get page :aliases) " ")) id)
               items)))
     (harness-wiki-graph-pages (harness-wiki-current)))
    (or (cdr (assoc (completing-read (or prompt "Page: ") items nil t) items))
        (user-error "Choose a page"))))

(defun harness-wiki-jump ()
  "Jump to a page by name, alias or path."
  (interactive)
  (unless (harness-wiki-defer #'harness-wiki-jump)
    (harness-wiki-read (harness-wiki-choose-page))))

(defun harness-wiki-tag ()
  "Choose a tag and browse its articles."
  (interactive)
  (unless (harness-wiki-defer #'harness-wiki-tag)
    (let (tags)
      (maphash (lambda (id page)
                 (dolist (tag (plist-get page :tags))
                   (push id (alist-get tag tags nil nil #'equal))))
               (harness-wiki-graph-pages (harness-wiki-current)))
      (unless tags (user-error "No tags"))
      (let ((tag (completing-read "Tag: " tags nil t)))
        (harness-wiki--show (list 'list (concat "#" tag) (cdr (assoc tag tags))))))))

(defun harness-wiki-cancel ()
  "Cancel the active search."
  (interactive)
  (emacs-harness-ui-cancel-read)
  (setq harness-wiki--query nil harness-wiki--status nil)
  (force-mode-line-update))

(defun harness-wiki-search (terms)
  "Search titles, descriptions and page contents for TERMS."
  (interactive "sWiki search: ")
  (when (string-blank-p terms) (user-error "Enter a search term"))
  (let* ((root (harness-wiki-root)) (view (harness-wiki--view-buffer root)))
    (pop-to-buffer-same-window view)
    (unless (or (harness-wiki-current t) (gethash root harness-wiki--requests))
      (harness-wiki-index root))
    (setq harness-wiki--query terms harness-wiki--status "Searching…")
    (emacs-harness-ui-read-latest
     (lambda (done)
       (harness-wiki--job (list 'search root terms nil (harness-wiki--snapshots root)) done))
     (lambda (hits why)
       (setq harness-wiki--query nil harness-wiki--status why)
       (unless why (harness-wiki--route (list 'search terms hits)))
       (force-mode-line-update)))))

(defun harness-wiki--match (page term)
  "Check a PAGE against a single query TERM."
  (let* ((id (plist-get page :id))
         (parts (split-string term ":"))
         (value (string-join (cdr parts) ":")))
    (if (not (cdr parts))
        (string-match-p (regexp-quote term)
                        (format "%s %s %s" id (plist-get page :title) (plist-get page :description)))
      (pcase (car parts)
        ("tag" (member value (plist-get page :tags)))
        ("path" (string-prefix-p value id))
        ("kind" (equal value (symbol-name (plist-get page :tier))))
        ("has" (cl-some (lambda (item) (equal (symbol-name (car item)) value))
                        (plist-get page :agenda)))
        ("links" (member value (harness-wiki--edges id nil)))
        ("is" (and (equal value "changed") (plist-get page :changed)))
        (_ (user-error "Unknown filter %s" (car parts)))))))

(defun harness-wiki-query-ids (query)
  "Return indexed pages satisfying every term in QUERY."
  (let ((terms (split-string query nil t)) ids)
    (maphash
     (lambda (id page)
       (when (and (not (eq (plist-get page :tier) 'source))
                  (cl-every (lambda (term) (harness-wiki--match page term)) terms))
         (push id ids)))
     (harness-wiki-graph-pages (harness-wiki-current)))
    (sort ids #'string<)))

(defun harness-wiki-query (query)
  "Filter the local index with QUERY over metadata and agenda."
  (interactive "sFilter (tag: path: has: kind: links: is:changed): ")
  (when (string-blank-p query) (user-error "Enter a filter"))
  (harness-wiki--show (list 'filter query)))

(defun harness-wiki-preview ()
  "Preview the selected page around its target line without visiting it."
  (interactive)
  (when harness-wiki--query (harness-wiki-cancel))
  (harness-wiki--preview-at (harness-wiki-root) (harness-wiki-id)
                            (or (nth 2 (harness-wiki--target)) 1)))

(defun harness-wiki--preview-at (root id line)
  "Preview ID from ROOT near LINE if the selected entry has not changed."
  (let* ((target (funcall emacs-harness-ui-target)) (start (max 1 (- line 4)))
         (window (selected-window)) (view (current-buffer))
         (buf (find-buffer-visiting (harness-wiki-index-safe root id))))
    (if buf
        (emacs-harness-ui-preview
         id (with-current-buffer buf
              (save-restriction
                (widen)
                (save-excursion
                  (goto-char (point-min)) (forward-line (1- start))
                  (buffer-substring-no-properties (point) (min (+ (point) 12000) (point-max)))))))
      (emacs-harness-ui-read-latest
       (lambda (done)
         (harness-wiki--job
          (list 'read root (list id start) nil) done))
       (lambda (body why)
         (when (and (eq (selected-window) window) (eq (window-buffer) view)
                    (not (active-minibuffer-window)) (equal target (funcall emacs-harness-ui-target)))
           (if why (message "%s" why) (emacs-harness-ui-preview id body))))))))

(declare-function coauthor-local-note "coauthor" ())

(defun harness-wiki-annotate ()
  "Start a local Coauthor note on the selected Wiki passage."
  (interactive)
  (let ((id (harness-wiki-id)) (target (harness-wiki--target)))
    (when (string-prefix-p "raw/" id) (user-error "Source material is read-only"))
    (when target (harness-wiki-goto id (nth 2 target) (nth 3 target)))
    (when (bound-and-true-p harness-wiki-reader-mode) (harness-wiki-reader-mode -1))
    (unless (and (bound-and-true-p harness-wiki-page-mode) (not buffer-read-only))
      (user-error "Visit an editable page"))
    (emacs-harness-use 'coauthor)
    (coauthor-local-note)))

(defun harness-wiki-sync ()
  "Invoke the configured external synchronization command."
  (interactive)
  (unless (commandp harness-wiki-sync-function) (user-error "No sync command configured"))
  (call-interactively harness-wiki-sync-function))

(defun harness-wiki--actions ()
  "Return actions for this view."
  (append '(("Open or create Wiki" . harness-wiki-start) ("Change profile" . harness-wiki-change-profile))
          (when harness-wiki--query '(("Cancel search" . harness-wiki-cancel)))
          (when harness-wiki--past '(("Back" . harness-wiki-back)))
          (when harness-wiki--future '(("Forward" . harness-wiki-forward)))
          (when (harness-wiki--target) '(("Open" . harness-wiki-visit)))
          '(("Filter pages" . harness-wiki-query) ("Home" . harness-wiki) ("Browse tag" . harness-wiki-tag)
            ("Refresh" . harness-wiki-refresh) ("Close" . quit-window)
            ("Find page" . harness-wiki-jump) ("Search" . harness-wiki-search)
            ("Maintenance" . harness-wiki-tools) ("Agenda" . harness-wiki-agenda) ("Link health" . harness-wiki-health)
            ("New article" . harness-wiki-article)
            ("Chat" . harness-wiki-chat) ("Review changes" . harness-wiki-changes))
          (when (harness-wiki--kb-p)
            (append '(("Capture evidence" . harness-wiki-capture))
                    (when (eq (car-safe (harness-wiki--target)) 'page)
                      '(("Move article" . harness-wiki-move)))))
          (when (and emacs-harness-task-create-function (eq (car-safe (harness-wiki--target)) 'page))
            '(("Create local task" . harness-wiki-task)))
          (when (eq (car-safe (harness-wiki--target)) 'page)
            '(("Preview" . harness-wiki-preview) ("Local note" . harness-wiki-annotate)
              ("Link graph" . harness-wiki-links) ("Connections" . harness-wiki-related)
              ("Ask about page" . harness-wiki-discuss) ("Diff" . harness-wiki-diff)
              ("History" . harness-wiki-history)))))

(defun harness-wiki-changes ()
  "Browse changed wiki pages."
  (interactive)
  (harness-wiki--show '(changes)))

(defvar-keymap harness-wiki-mode-map
  :parent special-mode-map
  "RET" #'harness-wiki-visit "n" #'harness-wiki-next "p" #'harness-wiki-previous
  "TAB" #'harness-wiki-toggle "l" #'harness-wiki-back "r" #'harness-wiki-forward
  "h" #'harness-wiki "j" #'harness-wiki-jump "/" #'harness-wiki-search
  "a" #'harness-wiki-agenda "b" #'harness-wiki-related "t" #'harness-wiki-tag
  "v" #'harness-wiki-changes "!" #'harness-wiki-health "x" #'harness-wiki-cancel
  "i" #'harness-wiki-capture "N" #'harness-wiki-article
  "d" #'harness-wiki-diff "L" #'harness-wiki-history
  "k" #'harness-wiki-chat "D" #'harness-wiki-discuss)

(define-key harness-wiki-mode-map "o" #'harness-wiki-start)
(define-key harness-wiki-mode-map "P" #'harness-wiki-change-profile)
(define-key harness-wiki-mode-map "m" #'harness-wiki-tools)
(define-key harness-wiki-mode-map "M" #'harness-wiki-move)
(define-key harness-wiki-mode-map "Q" #'harness-wiki-query)
(define-key harness-wiki-mode-map "C" #'harness-wiki-annotate)
(define-key harness-wiki-mode-map (kbd "SPC") #'harness-wiki-preview)
(define-key harness-wiki-mode-map "G" #'harness-wiki-links)
(define-key harness-wiki-mode-map "J" #'harness-wiki-task)
(define-key harness-wiki-mode-map "s" #'harness-wiki-search)
(emacs-harness-ui-list-keys harness-wiki-mode-map #'harness-wiki-next #'harness-wiki-previous)

(define-derived-mode harness-wiki-mode special-mode "Wiki"
  "Browse local wiki views with the keyboard.
\\{harness-wiki-mode-map}"
  (setq-local revert-buffer-function #'harness-wiki-refresh
              emacs-harness-ui-sections
              '(("Navigate" harness-wiki-visit harness-wiki-back harness-wiki-forward harness-wiki
                 harness-wiki-jump harness-wiki-search harness-wiki-related harness-wiki-tag)
                ("Create" harness-wiki-capture harness-wiki-article harness-wiki-chat harness-wiki-discuss)
                ("Review" harness-wiki-agenda harness-wiki-health harness-wiki-changes harness-wiki-diff
                 harness-wiki-history))
              emacs-harness-ui-actions #'harness-wiki--actions
              emacs-harness-ui-target #'harness-wiki--target
              truncate-lines nil
              word-wrap t
              line-prefix nil
              wrap-prefix "    "
              display-line-numbers nil
              header-line-format
              '(:eval (emacs-harness-ui-trail
                       "Wiki" (and harness-wiki-root (cadr (harness-wiki-index-profile harness-wiki-root)))
                       (capitalize (symbol-name (car harness-wiki--view)))
                       (pcase harness-wiki--view
                         (`(project ,id) (harness-wiki--project-title id))
                         (`(related ,id) (harness-wiki--title id))
                         (_ (and (stringp (cadr harness-wiki--view)) (cadr harness-wiki--view))))
                       harness-wiki--status))
              mode-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose)
                 ("RET" "open" harness-wiki-visit) ("TAB" "fold" harness-wiki-toggle)
                 ("l" "back" harness-wiki-back) ("/" "search" harness-wiki-search)
                 ("o" "open folder" harness-wiki-start) ("m" "tools" harness-wiki-tools) ("k" "chat" harness-wiki-chat) ("q" "quit" quit-window))))
  (add-hook 'kill-buffer-hook #'harness-wiki-cancel nil t)
  (hl-line-mode 1))

(defvar-keymap harness-wiki-map
  "w" #'harness-wiki "j" #'harness-wiki-jump "/" #'harness-wiki-search
  "a" #'harness-wiki-agenda "t" #'harness-wiki-tag "h" #'harness-wiki-related
  "c" #'harness-wiki-capture "n" #'harness-wiki-article
  "k" #'harness-wiki-chat "d" #'harness-wiki-discuss "b" #'harness-wiki-discuss
  "i" #'harness-wiki-ingest "r" #'harness-wiki-review
  "s" #'harness-wiki-sync "v" #'harness-wiki-changes "!" #'harness-wiki-health
  "l" #'harness-wiki-insert-link "o" #'harness-wiki-follow "T" #'harness-wiki-toc)

(define-key harness-wiki-map "O" #'harness-wiki-start)
(define-key harness-wiki-map "Q" #'harness-wiki-query)
(define-key harness-wiki-map "C" #'harness-wiki-annotate)
(define-key harness-wiki-map "G" #'harness-wiki-links)
(define-key harness-wiki-map "J" #'harness-wiki-task)
(emacs-harness-ui-prefix
 harness-wiki-map "Wiki"
 '((harness-wiki-query . "Filter pages") (harness-wiki-annotate . "Local note")
   (harness-wiki-start . "Open or create Wiki")
   (harness-wiki-links . "Link graph") (harness-wiki-task . "Create local task") (harness-wiki . "Open overview") (harness-wiki-jump . "Find page")
   (harness-wiki-search . "Search contents") (harness-wiki-agenda . "Agenda")
   (harness-wiki-tag . "Browse tag") (harness-wiki-related . "Connections")
   (harness-wiki-capture . "Capture evidence") (harness-wiki-article . "New article")
   (harness-wiki-chat . "Open chat") (harness-wiki-discuss . "Discuss page or selection")
   (harness-wiki-ingest . "Draft evidence in chat") (harness-wiki-review . "Review in Coauthor")
   (harness-wiki-sync . "Sync") (harness-wiki-changes . "Review changes")
   (harness-wiki-health . "Link health") (harness-wiki-insert-link . "Insert link")
   (harness-wiki-follow . "Follow link") (harness-wiki-toc . "Update contents"))
 '(("Navigate" harness-wiki harness-wiki-links harness-wiki-jump harness-wiki-search harness-wiki-related
     harness-wiki-follow harness-wiki-tag harness-wiki-agenda)
   ("Write" harness-wiki-task harness-wiki-capture harness-wiki-article harness-wiki-insert-link harness-wiki-toc)
   ("Discuss" harness-wiki-chat harness-wiki-discuss harness-wiki-ingest harness-wiki-review)))

(defun harness-wiki-unload-function ()
  "Detach local providers and invalidate pending index requests."
  (let ((requests (hash-table-values harness-wiki--requests)))
    (clrhash harness-wiki--requests)
    (dolist (ticket requests)
      (when-let* ((cancel (harness-wiki-request-cancel ticket))) (funcall cancel))))
  (when (eq (alist-get 'wiki emacs-harness-task-sources) #'harness-wiki-task-visit)
    (setf (alist-get 'wiki emacs-harness-task-sources nil t) nil))
  (when (bound-and-true-p harness-wiki-global-mode) (harness-wiki-global-mode -1))
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (bound-and-true-p harness-wiki-page-mode) (harness-wiki-page-mode -1))
      (when (derived-mode-p 'harness-wiki-mode) (harness-wiki-cancel))))
  nil)

;; Pre-delta reloads may still have the old cons-shaped tickets.
(maphash (lambda (root ticket)
           (when (consp ticket) (remhash root harness-wiki--requests)))
         harness-wiki--requests)

(provide 'harness-wiki)
;;; harness-wiki.el ends here
