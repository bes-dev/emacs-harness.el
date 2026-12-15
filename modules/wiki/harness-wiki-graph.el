;;; harness-wiki-graph.el --- Incremental page relationships -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Keep unresolved references indexed too.  A name can become resolvable
;; or ambiguous when another page changes without its source being edited.
;;; Code:

(require 'harness-wiki-index)
(defvar harness-wiki-stale-days)
(defvar harness-wiki-agenda-headings)

(cl-defstruct (harness-wiki-graph (:constructor harness-wiki--graph))
  root pages names back issues projects agenda changed sources articles
  readers headings cutoff)

(defun harness-wiki--project (id)
  "Return the project or resource root of ID."
  (when (string-match "\\`\\(\\(?:projects\\|resources\\)/[^/]+\\)/" id)
    (match-string 1 id)))

(defun harness-wiki--index-remove (table key id)
  "Remove ID from KEY in TABLE, leaving shared lists intact."
  (let ((rest (remove id (gethash key table))))
    (if rest (puthash key rest table) (remhash key table))))

(defun harness-wiki--refs (page)
  "Return outgoing references from PAGE in their original order."
  (unless (memq (plist-get page :tier) '(map source))
    (append (plist-get page :links)
            (mapcar (lambda (path) (cons (string-remove-suffix "/" path) 1))
                    (plist-get page :sources)))))

(defun harness-wiki--labels (page)
  "Return reference names provided by PAGE."
  (when-let* ((id (plist-get page :id)))
    (delete-dups (append (list id (file-name-nondirectory id))
                         (when (string-suffix-p "/_map" id)
                           (list (string-remove-suffix "/_map" id)))
                         (copy-sequence (plist-get page :aliases))))))

(defun harness-wiki--resolve (page pages names)
  "Resolve one PAGE against PAGES and NAMES, returning edges and diagnostics."
  (let (edges issues)
    (dolist (link (harness-wiki--refs page))
      (let ((ids (harness-wiki-index-targets (car link) pages names)))
        (if (length= ids 1) (push (car ids) edges)
          (push (list (plist-get page :id) (cdr link)
                      (if ids "Ambiguous" "Missing") (car link)) issues))))
    (cons (delete-dups (nreverse edges)) (nreverse issues))))

(defun harness-wiki--build (root rows &optional old deleted headings)
  "Patch OLD with changed ROWS and DELETED IDs under ROOT using HEADINGS.
Without OLD, build the initial graph.  Publish only a complete snapshot."
  (let* ((pages (if old (copy-hash-table (harness-wiki-graph-pages old)) (make-hash-table :test #'equal)))
         (names (if old (copy-hash-table (harness-wiki-graph-names old)) (make-hash-table :test #'equal)))
         (back (if old (copy-hash-table (harness-wiki-graph-back old)) (make-hash-table :test #'equal)))
         (readers (if old (copy-hash-table (harness-wiki-graph-readers old)) (make-hash-table :test #'equal)))
         (projects (if old (copy-hash-table (harness-wiki-graph-projects old)) (make-hash-table :test #'equal)))
         (dirty (make-hash-table :test #'equal))
         (cutoff (format-time-string "%F" (time-subtract nil (* 86400 harness-wiki-stale-days))))
         (ids (append deleted (mapcar (lambda (r) (plist-get r :id)) rows)))
         (agenda (and old (harness-wiki-graph-agenda old)))
         (articles (and old (harness-wiki-graph-articles old)))
         (sources (and old (harness-wiki-graph-sources old)))
         (changed (and old (harness-wiki-graph-changed old)))
         health issues page-issues)
    (dolist (id ids)
      (puthash id t dirty)
      (when-let* ((page (gethash id pages)))
        (dolist (label (harness-wiki--labels page))
          (harness-wiki--index-remove names label id))
        (dolist (link (harness-wiki--refs page))
          (harness-wiki--index-remove readers (harness-wiki-index-key (car link)) id))
        (harness-wiki--index-remove projects (harness-wiki--project id) id)
        (remhash id pages)))
    (when old
      (let ((edited (lambda (id) (gethash id dirty))))
        (setq agenda (seq-remove (lambda (item) (funcall edited (car item))) agenda)
              articles (seq-remove edited articles) sources (seq-remove edited sources)
              changed (seq-remove edited changed))))
    (dolist (row rows)
      (let* ((id (plist-get row :id)) (project (harness-wiki--project id)))
        (puthash id row pages)
        (when project (push id (gethash project projects)))
        (dolist (name (delete-dups (cons (file-name-nondirectory id)
                                        (copy-sequence (plist-get row :aliases)))))
          (push id (gethash name names)))
        (dolist (link (harness-wiki--refs row))
          (push id (gethash (harness-wiki-index-key (car link)) readers)))
        (pcase (plist-get row :tier)
          ('article (push id articles))
          ('map (push id sources)))
        (when (plist-get row :changed) (push id changed))
        (dolist (entry (plist-get row :agenda)) (push (cons id entry) agenda))))
    (when old
      (dolist (id ids)
        (let ((prior (harness-wiki--labels (gethash id (harness-wiki-graph-pages old))))
              (now (harness-wiki--labels (gethash id pages))))
          (dolist (label (cl-set-exclusive-or prior now :test #'equal))
            (dolist (source (gethash label readers)) (puthash source t dirty))))))
    (setq health (copy-hash-table dirty))
    (maphash
     (lambda (id _)
       (when old
         (dolist (dest (plist-get (gethash id (harness-wiki-graph-pages old)) :edges))
           (puthash dest t health)
           (harness-wiki--index-remove back dest id)))
       (when-let* ((page (gethash id pages)))
         (let ((result (harness-wiki--resolve page pages names)))
           (dolist (dest (car result))
             (puthash dest t health)
             (push id (gethash dest back)))
           (puthash id (plist-put (plist-put (copy-sequence page) :edges (car result))
                                  :problems (cdr result)) pages))))
     dirty)
    (setq articles (sort articles #'string<))
    (when (and old (not (equal cutoff (harness-wiki-graph-cutoff old))))
      (dolist (id articles) (puthash id t health)))
    (dolist (issue (and old (harness-wiki-graph-issues old)))
      (unless (gethash (car issue) health)
        (if (member (nth 2 issue) '("Stale" "Orphan"))
            (push issue page-issues) (push issue issues))))
    (maphash
     (lambda (id _)
       (let* ((page (gethash id pages)) (date (plist-get page :updated)))
         (dolist (issue (plist-get page :problems)) (push issue issues))
         (when (eq (plist-get page :tier) 'article)
           (unless (gethash id back) (push (list id 1 "Orphan" id) page-issues))
           (when (and date (not (string-empty-p date)) (string< date cutoff))
             (push (list id 1 "Stale" date) page-issues)))))
     health)
    (harness-wiki--graph
     :root root :pages pages :names names :back back :readers readers :projects projects
     :headings (or headings harness-wiki-agenda-headings) :cutoff cutoff
     :issues (append (cl-stable-sort (nreverse issues) #'string< :key #'car)
                     (cl-stable-sort (nreverse page-issues) #'string> :key #'car))
     :changed (sort changed #'string<)
     :agenda (cl-stable-sort agenda (lambda (a b) (if (equal (car a) (car b))
                                                   (< (nth 2 a) (nth 2 b))
                                                 (string< (car a) (car b)))))
     :sources (sort sources #'string<) :articles articles)))

(provide 'harness-wiki-graph)
;;; harness-wiki-graph.el ends here
