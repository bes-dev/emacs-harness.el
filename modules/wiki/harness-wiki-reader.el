;;; harness-wiki-reader.el --- Read Wiki pages in place -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Keep file positions, selections, xref and undo in the original document.
;;; Code:

(require 'harness-wiki-edit)
(require 'harness-markdown)

(defvar markdown-hide-markup)
(defvar markdown-hide-urls)
(defvar markdown-enable-wiki-links)
(defvar-local harness-wiki-reader--saved nil)
(defvar-local harness-wiki-reader--marks nil)
(defvar-local harness-wiki-reader--sections nil)
(defvar-local harness-wiki-reader--links nil)

(defun harness-wiki-reader--mark (start end &rest properties)
  "Decorate START to END with PROPERTIES until leaving the reader."
  (let ((ov (make-overlay start end)))
    (while properties (overlay-put ov (pop properties) (pop properties)))
    (push ov harness-wiki-reader--marks)
    ov))

(defun harness-wiki-reader--link (link)
  "Present LINK by alias or unambiguous title."
  (let* ((start (match-beginning 0)) (end (match-end 0))
         (target (car link)) (fragment (cadr link)) (alias (nth 2 link))
         (asset (nth 3 link))
         (ids (unless asset (harness-wiki-targets target)))
         (title (if (and ids (not (cdr ids))) (harness-wiki--title (car ids)) target))
         (label (if asset (file-name-nondirectory target)
                  (or alias (if fragment (concat title " › " fragment) title)))))
    (push start harness-wiki-reader--links)
    (harness-wiki-reader--mark
     start end 'display (propertize label 'face (if (or asset ids) 'link 'warning))
     'priority 50 'help-echo target)))

(defun harness-wiki-reader--decorate (id)
  "Render headings, references and tables in ID outside literal blocks."
  (let (tables)
   (save-excursion
    (harness-wiki-index--front)
    (when (> (point) (point-min))
      (harness-wiki-reader--mark (point-min) (point) 'invisible 'wiki-reader))
    ;; Bound display work on large imports.  Markdown font lock is lazy.
    (when (< (buffer-size) 250000)
      (harness-wiki-index--walk
       (lambda (_line level)
         (when (looking-at "<!-- toc:\\(?:start\\|end\\) -->[ \t]*$")
           (harness-wiki-reader--mark (point) (min (point-max) (1+ (line-end-position)))
                                      'invisible 'wiki-reader))
         (when level
           (let ((start (line-beginning-position)))
             (push (cons start level) harness-wiki-reader--sections)
             (harness-wiki-reader--mark start (point) 'invisible 'wiki-reader)
             (harness-wiki-reader--mark
              (point) (line-end-position)
              'face (list :inherit (intern (format "outline-%d" (min 8 level)))
                          :weight 'bold :height (pcase level (1 1.35) (2 1.15) (_ 1.0))))))
         (when (and (not level) (looking-at harness-markdown-table-row)
                    (save-excursion (or (bobp) (progn (forward-line -1)
                                                      (not (looking-at harness-markdown-table-row))))))
           (push (point) tables))
         (while (re-search-forward harness-wiki-index-inline-re (line-end-position) t)
           (when-let* ((link (harness-wiki-index-link id))) (harness-wiki-reader--link link)))))
      (dolist (start tables)
        (font-lock-ensure start (save-excursion (goto-char start)
                                                (while (looking-at harness-markdown-table-row)
                                                  (forward-line 1))
                                                (point)))
        (harness-markdown-table start (lambda (from to value)
                                        (harness-wiki-reader--mark from to 'display value))))
      (setq harness-wiki-reader--sections (nreverse harness-wiki-reader--sections)
            harness-wiki-reader--links (nreverse harness-wiki-reader--links))))))

(defun harness-wiki-reader-fold ()
  "Toggle this section up to the next sibling or ancestor."
  (interactive)
  (let* ((start (line-beginning-position))
         (tail (member (assq start harness-wiki-reader--sections) harness-wiki-reader--sections))
         (end (line-end-position))
         (fold (seq-find (lambda (ov) (overlay-get ov 'wiki-fold)) (overlays-at end))))
    (cond
     (fold (delete-overlay fold)
           (setq harness-wiki-reader--marks (delq fold harness-wiki-reader--marks)))
     (tail
      (let* ((next (seq-find (lambda (entry) (<= (cdr entry) (cdar tail))) (cdr tail)))
             (stop (if next (1- (car next)) (point-max))))
        (when (> stop end)
          (harness-wiki-reader--mark end stop 'wiki-fold t 'invisible 'wiki-reader
                                     'after-string " …" 'isearch-open-invisible #'delete-overlay))))
     (t (harness-wiki-reader-next)))))

(defun harness-wiki-reader--move (positions backwards)
  "Visit the next visible entry in POSITIONS, or the previous if BACKWARDS."
  (let ((pos (seq-find (lambda (p) (and (if backwards (< p (point)) (> p (point)))
                                         (not (invisible-p p))))
                       (if backwards (reverse positions) positions))))
    (if pos (goto-char pos) (user-error "No more entries"))))

(defun harness-wiki-reader-next ()
  "Move to the next Wiki link."
  (interactive)
  (harness-wiki-reader--move harness-wiki-reader--links nil))

(defun harness-wiki-reader-previous ()
  "Move to the preceding Wiki link."
  (interactive)
  (harness-wiki-reader--move harness-wiki-reader--links t))

(defun harness-wiki-reader-section (&optional backwards)
  "Move to the next visible heading, or the previous one if BACKWARDS."
  (interactive)
  (harness-wiki-reader--move
   (mapcar (lambda (entry)
             (save-excursion (goto-char (+ (car entry) (cdr entry))) (skip-chars-forward " ") (point)))
           harness-wiki-reader--sections)
   backwards))

(defun harness-wiki-reader-previous-section ()
  "Move to the previous visible heading."
  (interactive)
  (harness-wiki-reader-section t))

(defvar-keymap harness-wiki-reader-mode-map
  "<remap> <read-only-mode>" #'harness-wiki-reader-mode
  "M-n" #'harness-wiki-reader-section "M-p" #'harness-wiki-reader-previous-section
  "n" #'harness-wiki-reader-next "p" #'harness-wiki-reader-previous
  "TAB" #'harness-wiki-reader-fold "RET" #'harness-wiki-follow
  "i" #'harness-wiki-heading "b" #'harness-wiki-related "G" #'harness-wiki-links
  "l" #'xref-go-back "r" #'xref-go-forward "h" #'harness-wiki
  "j" #'harness-wiki-jump "/" #'harness-wiki-search
  "k" #'harness-wiki-chat "D" #'harness-wiki-discuss "C" #'harness-wiki-annotate
  "e" #'harness-wiki-reader-mode "?" #'harness-ui-choose
  "SPC" #'scroll-up-command "q" #'quit-window)

(defun harness-wiki-reader--leave ()
  "Leave the reader before reverting or switching modes."
  (harness-wiki-reader-mode -1))

(define-minor-mode harness-wiki-reader-mode
  "Read this Wiki page without changing its Markdown."
  :lighter " Read"
  (cond
   ((and harness-wiki-reader-mode (not harness-wiki-reader--saved))
    (unless (and harness-wiki-page-mode (harness-wiki-current t))
      (setq harness-wiki-reader-mode nil)
      (user-error "Open an indexed Wiki page first"))
    (let* ((id (harness-wiki-id)) (project (and (harness-wiki--kb-p) (harness-wiki--project id)))
           (title (harness-wiki--title id))
           (name (if project (harness-wiki--project-title project)
                   (and (not (harness-wiki--kb-p)) (file-name-directory id)))))
      (dolist (var '(buffer-read-only buffer-invisibility-spec word-wrap truncate-lines
                     display-line-numbers header-line-format mode-line-format line-spacing
                     markdown-hide-markup markdown-hide-urls markdown-enable-wiki-links))
        (push (list var (local-variable-p var) (and (boundp var) (symbol-value var)))
              harness-wiki-reader--saved))
      (setq-local buffer-read-only t word-wrap t truncate-lines nil
                  display-line-numbers nil line-spacing 0.15
                  header-line-format
                  (list :eval (list 'harness-ui-trail "Wiki" name title))
                  mode-line-format
                  (harness-ui-bar
                   '(("?" "actions" harness-ui-choose)
                     ("e" "source" harness-wiki-reader-mode)
                     ("TAB" "fold" harness-wiki-reader-fold)
                     ("i" "contents" harness-wiki-heading)
                     ("n" "link" harness-wiki-reader-next)
                     ("RET" "follow" harness-wiki-follow)
                     ("l" "back" xref-go-back)
                     ("b" "connections" harness-wiki-related)
                     ("/" "search" harness-wiki-search)))
                  markdown-hide-markup t markdown-hide-urls t markdown-enable-wiki-links nil)
      (add-to-invisibility-spec 'wiki-reader)
      (add-to-invisibility-spec 'markdown-markup)
      (add-hook 'before-revert-hook #'harness-wiki-reader--leave nil t)
      (add-hook 'change-major-mode-hook #'harness-wiki-reader--leave nil t)
      (condition-case err
          (harness-wiki-reader--decorate id)
        ((error quit) (harness-wiki-reader-mode -1) (signal (car err) (cdr err))))
      (when (and (= (point) (point-min)) (invisible-p (point)))
        (goto-char (next-overlay-change (point))))
      (when font-lock-mode (font-lock-flush))))
   ((and (not harness-wiki-reader-mode) harness-wiki-reader--saved)
    (remove-hook 'before-revert-hook #'harness-wiki-reader--leave t)
    (remove-hook 'change-major-mode-hook #'harness-wiki-reader--leave t)
    (mapc #'delete-overlay harness-wiki-reader--marks)
    (pcase-dolist (`(,var ,local ,value) harness-wiki-reader--saved)
      (if local (set var value) (kill-local-variable var)))
    (setq harness-wiki-reader--saved nil harness-wiki-reader--marks nil
          harness-wiki-reader--sections nil harness-wiki-reader--links nil)
    (when font-lock-mode (font-lock-flush)))))

(provide 'harness-wiki-reader)
;;; harness-wiki-reader.el ends here
