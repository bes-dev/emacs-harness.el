;;; harness-markdown.el --- Markdown, dressed a line at a time -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; What a model writes is markdown, and it arrives a few characters at a
;; time.  `harness-markdown-line' dresses one finished line of it where it
;; stands: the marks are hidden rather than removed, so the text is still
;; what was written — copy it and the markdown comes along — while what
;; is read is headings, emphasis, code and things to click.
;;
;; A line at a time is what makes this usable while text streams: nothing
;; is ever re-read, and the only thing carried from one line to the next
;; is whether a fenced block is open.
;;
;;   # heading          a heading, without the hashes
;;   **bold** `code`    emphasis and code, without the marks
;;   - item             a bullet
;;   > quoted           a quotation
;;   ```lang … ```      a block of code, set apart by a rule down its side
;;   [text](url)        a link, as its text
;;   https://… /a/file.el:12 [[page]]   things to click

;;; Code:

(require 'cl-lib)
(require 'button)
(require 'harness-ui)
(require 'harness-jobs)

(defface harness-markdown-heading '((t :inherit bold :height 1.1))
  "Face for a heading."
  :group 'harness)

(defface harness-markdown-code '((t :inherit (font-lock-constant-face fixed-pitch)))
  "Face for code within a line."
  :group 'harness)

(defface harness-markdown-block '((t :inherit fixed-pitch))
  "Face for the lines of a fenced block of code."
  :group 'harness)

(defface harness-markdown-quote '((t :inherit (italic shadow)))
  "Face for a quotation."
  :group 'harness)

(defface harness-markdown-rule '((t :inherit shadow))
  "Face for what sets text apart: a block's side rule, a bullet, a divider."
  :group 'harness)

(defvar harness-markdown-page-function nil
  "Function called with the name of a [[page]] when its link is followed.
Nil leaves such links as plain text.")

(define-button-type 'harness-markdown-file
  'follow-link t 'help-echo "Open this file"
  'action (lambda (button)
            (let ((file (button-get button 'file)))
              (unless (and (not (file-remote-p file)) (file-exists-p file))
                (user-error "Local path unavailable: %s" file))
              (find-file-other-window file))
            (when-let* ((line (button-get button 'line)))
              (goto-char (point-min))
              (forward-line (1- line)))))

(define-button-type 'harness-markdown-url
  'follow-link t 'help-echo "Open this in a browser"
  'action (lambda (button) (browse-url (button-get button 'url))))

(define-button-type 'harness-markdown-page
  'follow-link t 'help-echo "Open this page"
  'action (lambda (button)
            (funcall harness-markdown-page-function (button-get button 'page))))

(defun harness-markdown--hide (beg end)
  "Hide the text between BEG and END without removing it."
  (put-text-property beg end 'invisible t))

(defun harness-markdown--each (beg end regexp function)
  "Call FUNCTION at each match of REGEXP between BEG and END."
  (goto-char beg)
  (while (re-search-forward regexp end t)
    (save-match-data (funcall function))))

(defvar-local harness-markdown--paths nil "File links awaiting verification.")
(defvar-local harness-markdown--checking nil "Cancel the current path check.")

(defun harness-markdown-reset ()
  "Cancel pending link verification."
  (when (functionp harness-markdown--checking)
    (funcall harness-markdown--checking))
  (setq harness-markdown--checking nil harness-markdown--paths nil))

(defun harness-markdown--existing (paths)
  "Return the local PATHS that still exist in a worker."
  (cl-remove-if-not (lambda (path) (and (not (file-remote-p path)) (file-exists-p path))) paths))

(defun harness-markdown--verify ()
  "Check one batch of paths and decorate only the original text."
  (when (and harness-markdown--paths (not harness-markdown--checking))
    (let ((view (current-buffer)) (batch harness-markdown--paths)
          (token (list 'checking)))
      (setq harness-markdown--paths nil harness-markdown--checking token)
      (let ((cancel
             (harness-job
              "harness-markdown" 'harness-markdown--existing
              (delete-dups (mapcar #'car batch))
              (lambda (paths _why)
                (when (and (buffer-live-p view)
                           (eq token (buffer-local-value 'harness-markdown--checking view)))
                  (with-current-buffer view
                    (setq harness-markdown--checking nil)
                    (save-restriction
                      (widen)
                      (with-silent-modifications
                        (pcase-dolist (`(,file ,beg ,end ,line ,text) batch)
                          (when (and (member file paths) (< beg end)
                                     (equal text (buffer-substring-no-properties beg end)))
                            (make-text-button beg end 'type 'harness-markdown-file
                                              'file file 'line line)))))
                    (harness-markdown--verify)))))))
        (when (eq token harness-markdown--checking)
          (setq token cancel harness-markdown--checking cancel))))))

(defun harness-markdown--width (beg end)
  "Return the displayed width of BEG to END, hidden text left out."
  (let ((width 0))
    (while (< beg end)
      (let ((next (min (next-single-char-property-change beg 'invisible nil end)
                       (next-single-char-property-change beg 'display nil end)))
            (shown (get-char-property beg 'display)))
        (unless (invisible-p beg)
          (setq width (+ width (string-width (if (stringp shown) shown
                                               (buffer-substring-no-properties beg next))))))
        (setq beg next)))
    width))

(defconst harness-markdown-table-row "[ \t]*|.*|[ \t]*$" "A line of a table.")

(defun harness-markdown-table (pos &optional put)
  "Align the table that has a row at POS, and draw its rules.
Every row aligns the whole table again, so it reads right while it is
still arriving.  Only how it displays changes: the text stays.  PUT,
called with start, end and a display value, sets it; by default as a
text property, and a file's reader passes one that makes overlays."
  (save-excursion
    (goto-char pos)
    (beginning-of-line)
    (while (and (not (bobp))
                (save-excursion (forward-line -1) (looking-at harness-markdown-table-row)))
      (forward-line -1))
    (let ((put (or put (lambda (start end value) (put-text-property start end 'display value))))
          rows widths)
      (while (and (not (eobp)) (looking-at harness-markdown-table-row))
        (let ((rule (looking-at "[ \t]*|[-:| \t]+|[ \t]*$"))
              (pipes (save-excursion
                       (let (found)
                         (while (search-forward "|" (line-end-position) t)
                           (push (1- (point)) found))
                         (nreverse found)))))
          (push (cons rule pipes) rows)
          (unless rule
            (cl-loop for (a b) on pipes for i from 0 while b
                     for w = (harness-markdown--width (1+ a) b)
                     do (if (< i (length widths))
                            (setf (nth i widths) (max w (nth i widths)))
                          (setq widths (append widths (list w))))))
          (forward-line 1)))
      (pcase-dolist (`(,rule . ,pipes) rows)
        (cl-loop for (a b) on pipes for i from 0
                 for pad = (if (= i 0) ""
                             (make-string (max 0 (- (or (nth (1- i) widths) 0)
                                                    (if rule 0 (harness-markdown--width
                                                                (1+ (nth (1- i) pipes)) a))))
                                          (if rule ?─ ?\s)))
                 do (funcall
                     put a (1+ a)
                     (concat (propertize pad 'face 'harness-markdown-rule)
                             (propertize (if rule (cond ((= i 0) "├") ((not b) "┤") (t "┼")) "│")
                                         'face 'harness-markdown-rule)))
                 (when (and rule b) (funcall put (1+ a) b "")))))))

(defun harness-markdown-copy ()
  "Copy the region, or what is at point: a link, a code block or a table cell."
  (interactive)
  (let* ((button (button-at (point)))
         (text (cond ((use-region-p) nil)
                     (button (or (button-get button 'url) (button-get button 'file)
                                 (button-get button 'page)))
                     ((get-text-property (point) 'harness-markdown-block)
                      (buffer-substring-no-properties
                       (if (and (> (point) (point-min))
                                (get-text-property (1- (point)) 'harness-markdown-block))
                           (previous-single-property-change (point) 'harness-markdown-block
                                                            nil (point-min))
                         (point))
                       (next-single-property-change (point) 'harness-markdown-block
                                                    nil (point-max))))
                     ((save-excursion (beginning-of-line) (looking-at harness-markdown-table-row))
                      (string-trim
                       (buffer-substring-no-properties
                        (save-excursion (skip-chars-backward "^|" (line-beginning-position)) (point))
                        (save-excursion (skip-chars-forward "^|" (line-end-position)) (point))))))))
    (if (not text)
        (call-interactively #'kill-ring-save)
      (kill-new text)
      (message "◆ copied %s" (truncate-string-to-width (car (split-string text "\n")) 40 nil nil "…")))))

(defun harness-markdown--inline (beg end directory)
  "Dress what stands within the line from BEG to END.
Paths are looked up against DIRECTORY."
  ;; Code first: what stands inside it is not markdown.
  (harness-markdown--each
   beg end "\\(`\\)\\([^`\n]+\\)\\(`\\)"
   (lambda ()
     (harness-markdown--hide (match-beginning 1) (match-end 1))
     (harness-markdown--hide (match-beginning 3) (match-end 3))
     (put-text-property (match-beginning 2) (match-end 2) 'harness-markdown-code t)
     (add-face-text-property (match-beginning 2) (match-end 2)
                             'harness-markdown-code)))
  (when (display-images-p)
    (harness-markdown--each
     beg end "!\\[[^]\n]*\\](\\([^)\n ]+\\))"
     (lambda ()
       (let ((file (expand-file-name (match-string-no-properties 1) directory)))
         (when (and (not (file-remote-p file)) (file-readable-p file)
                    (fboundp 'image-supported-file-p) (image-supported-file-p file))
           (put-text-property (match-beginning 0) (match-end 0) 'display
                              (create-image file nil nil :max-width 480 :max-height 320)))))))
  ;; Emphasis opens after a space or at the start and closes before one or
  ;; at the end: `2**10' and `**kwargs' are not emphasis.
  (harness-markdown--each
   beg end "\\(?:^\\|[ \t(\"'>]\\)\\(\\*\\*\\)\\([^ *\n][^*\n]*\\)\\(\\*\\*\\)\\(?:$\\|[^[:alnum:]_*]\\)"
   (lambda ()
     (unless (text-property-any (match-beginning 1) (match-end 3)
                                'harness-markdown-code t)
       (harness-markdown--hide (match-beginning 1) (match-end 1))
       (harness-markdown--hide (match-beginning 3) (match-end 3))
       (add-face-text-property (match-beginning 2) (match-end 2) 'bold))
     ;; What closed this one may be what the next one opens after.
     (goto-char (match-end 3))))
  (harness-markdown--each
   beg end "\\(\\[\\)\\([^]\n[]+\\)\\(\\](\\(https?://[^)\n ]+\\))\\)"
   (lambda ()
     (harness-markdown--hide (match-beginning 1) (match-end 1))
     (harness-markdown--hide (match-beginning 3) (match-end 3))
     (make-text-button (match-beginning 2) (match-end 2)
                       'type 'harness-markdown-url
                       'url (match-string-no-properties 4))))
  (harness-markdown--each
   beg end "https?://[^ \t\n<>\"')]+[^ \t\n<>\"').,;:!?]"
   (lambda ()
     (unless (get-text-property (match-beginning 0) 'invisible)
       (make-text-button (match-beginning 0) (match-end 0)
                         'type 'harness-markdown-url
                         'url (match-string-no-properties 0)))))
  (when harness-markdown-page-function
    (harness-markdown--each
     beg end "\\[\\[\\([^]|\n]+\\)\\(?:|[^]\n]*\\)?\\]\\]"
     (lambda ()
       (make-text-button (match-beginning 0) (match-end 0)
                         'type 'harness-markdown-page
                         'page (match-string-no-properties 1)))))
  (harness-markdown--each
   beg end
   "\\(?:^\\|[ \t(`\"']\\)\\(\\(?:~\\|\\.\\{0,2\\}\\)?/[^ \t\n`\"'()<>:,;]+\\)\\(?::\\([0-9]+\\)\\)?"
   (lambda ()
     (let ((file (expand-file-name (match-string-no-properties 1) directory)))
       (unless (file-remote-p file)
         (let ((start (match-beginning 1)) (stop (or (match-end 2) (match-end 1))))
           (push (list file (copy-marker start t) (copy-marker stop)
                       (and (match-string 2) (string-to-number (match-string 2)))
                       (buffer-substring-no-properties start stop))
                 harness-markdown--paths)
           (add-hook 'kill-buffer-hook #'harness-markdown-reset nil t)
           (add-hook 'change-major-mode-hook #'harness-markdown-reset nil t)
           (harness-ui-request-refresh #'harness-markdown--verify)))))))

(defun harness-markdown-line (beg end fence directory prefix)
  "Dress the line of markdown from BEG to END; return whether a fence is open.
FENCE says whether the line stands inside a fenced block, DIRECTORY is
what a path in it is relative to, and PREFIX is what the lines around
it are indented with, which a block's side rule is added to.  The text
is not changed: marks are hidden, and faces and buttons are laid over."
  (save-excursion
    (goto-char beg)
    (cond
     ((looking-at "[ \t]*```\\(.*\\)$")
      ;; The fence itself is not for reading.  One that names a language
      ;; shows the name, small, above the block; any other is not shown.
      (if (or fence (string-empty-p (match-string 1)))
          (harness-markdown--hide beg (min (1+ end) (point-max)))
        (put-text-property beg end 'display
                           (propertize (match-string 1)
                                       'face 'harness-markdown-rule)))
      (not fence))
     (fence
      (let ((ruled (concat prefix (propertize "│ " 'face 'harness-markdown-rule))))
        (add-text-properties beg (min (1+ end) (point-max))
                             (list 'line-prefix ruled 'wrap-prefix ruled
                                   'harness-markdown-block t)))
      (add-face-text-property beg end 'harness-markdown-block)
      t)
     (t
      (cond
       ((looking-at harness-markdown-table-row))
       ((looking-at "\\(#+ +\\)\\(.*\\)$")
        (harness-markdown--hide (match-beginning 1) (match-end 1))
        (add-face-text-property (match-beginning 2) (match-end 2)
                                'harness-markdown-heading))
       ((looking-at "[ \t]*\\([-*]\\) ")
        (put-text-property (match-beginning 1) (match-end 1) 'display
                           (propertize "•" 'face 'harness-markdown-rule)))
       ((looking-at "\\(> ?\\)\\(.*\\)$")
        (put-text-property (match-beginning 1) (match-end 1) 'display
                           (propertize "▎ " 'face 'harness-markdown-rule))
        (add-face-text-property (match-beginning 2) (match-end 2)
                                'harness-markdown-quote))
       ((looking-at "\\(?:-\\{3,\\}\\|\\*\\{3,\\}\\|_\\{3,\\}\\)[ \t]*$")
        (put-text-property beg end 'display
                           (propertize (make-string 24 ?─)
                                       'face 'harness-markdown-rule))))
      (when (save-excursion (re-search-forward "[*/[`]" end t))
        (harness-markdown--inline beg end directory))
      (when (looking-at harness-markdown-table-row) (harness-markdown-table beg))
      nil))))

(provide 'harness-markdown)
;;; harness-markdown.el ends here
