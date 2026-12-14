;;; emacs-harness-markdown.el --- Markdown, dressed a line at a time -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Keywords: text, convenience

;; This file is not part of GNU Emacs.

;; SPDX-License-Identifier: MIT
;;; Commentary:

;; What a model writes is markdown, and it arrives a few characters at a
;; time.  `emacs-harness-markdown-line' dresses one finished line of it where it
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
(require 'emacs-harness-ui)
(require 'emacs-harness-jobs)

(defface emacs-harness-markdown-heading '((t :inherit bold :height 1.1))
  "Face for a heading."
  :group 'emacs-harness)

(defface emacs-harness-markdown-code '((t :inherit (font-lock-constant-face fixed-pitch)))
  "Face for code within a line."
  :group 'emacs-harness)

(defface emacs-harness-markdown-block '((t :inherit fixed-pitch))
  "Face for the lines of a fenced block of code."
  :group 'emacs-harness)

(defface emacs-harness-markdown-quote '((t :inherit (italic shadow)))
  "Face for a quotation."
  :group 'emacs-harness)

(defface emacs-harness-markdown-rule '((t :inherit shadow))
  "Face for what sets text apart: a block's side rule, a bullet, a divider."
  :group 'emacs-harness)

(defvar emacs-harness-markdown-page-function nil
  "Function called with the name of a [[page]] when its link is followed.
Nil leaves such links as plain text.")

(define-button-type 'emacs-harness-markdown-file
  'follow-link t 'help-echo "Open this file"
  'action (lambda (button)
            (let ((file (button-get button 'file)))
              (unless (and (not (file-remote-p file)) (file-exists-p file))
                (user-error "Local path unavailable: %s" file))
              (find-file-other-window file))
            (when-let* ((line (button-get button 'line)))
              (goto-char (point-min))
              (forward-line (1- line)))))

(define-button-type 'emacs-harness-markdown-url
  'follow-link t 'help-echo "Open this in a browser"
  'action (lambda (button) (browse-url (button-get button 'url))))

(define-button-type 'emacs-harness-markdown-page
  'follow-link t 'help-echo "Open this page"
  'action (lambda (button)
            (funcall emacs-harness-markdown-page-function (button-get button 'page))))

(defun emacs-harness-markdown--hide (beg end)
  "Hide the text between BEG and END without removing it."
  (put-text-property beg end 'invisible t))

(defun emacs-harness-markdown--each (beg end regexp function)
  "Call FUNCTION at each match of REGEXP between BEG and END."
  (goto-char beg)
  (while (re-search-forward regexp end t)
    (save-match-data (funcall function))))

(defvar-local emacs-harness-markdown--paths nil "File links awaiting verification.")
(defvar-local emacs-harness-markdown--checking nil "Cancel the current path check.")

(defun emacs-harness-markdown-reset ()
  "Cancel pending link verification."
  (when (functionp emacs-harness-markdown--checking)
    (funcall emacs-harness-markdown--checking))
  (setq emacs-harness-markdown--checking nil emacs-harness-markdown--paths nil))

(defun emacs-harness-markdown--existing (paths)
  "Return the local PATHS that still exist in a worker."
  (cl-remove-if-not (lambda (path) (and (not (file-remote-p path)) (file-exists-p path))) paths))

(defun emacs-harness-markdown--verify ()
  "Check one batch of paths and decorate only the original text."
  (when (and emacs-harness-markdown--paths (not emacs-harness-markdown--checking))
    (let ((view (current-buffer)) (batch emacs-harness-markdown--paths)
          (token (list 'checking)))
      (setq emacs-harness-markdown--paths nil emacs-harness-markdown--checking token)
      (let ((cancel
             (emacs-harness-job
              "emacs-harness-markdown" 'emacs-harness-markdown--existing
              (delete-dups (mapcar #'car batch))
              (lambda (paths _why)
                (when (and (buffer-live-p view)
                           (eq token (buffer-local-value 'emacs-harness-markdown--checking view)))
                  (with-current-buffer view
                    (setq emacs-harness-markdown--checking nil)
                    (save-restriction
                      (widen)
                      (with-silent-modifications
                        (pcase-dolist (`(,file ,beg ,end ,line ,text) batch)
                          (when (and (member file paths) (< beg end)
                                     (equal text (buffer-substring-no-properties beg end)))
                            (make-text-button beg end 'type 'emacs-harness-markdown-file
                                              'file file 'line line)))))
                    (emacs-harness-markdown--verify)))))))
        (when (eq token emacs-harness-markdown--checking)
          (setq token cancel emacs-harness-markdown--checking cancel))))))

(defun emacs-harness-markdown--inline (beg end directory)
  "Dress what stands within the line from BEG to END.
Paths are looked up against DIRECTORY."
  ;; Code first: what stands inside it is not markdown.
  (emacs-harness-markdown--each
   beg end "\\(`\\)\\([^`\n]+\\)\\(`\\)"
   (lambda ()
     (emacs-harness-markdown--hide (match-beginning 1) (match-end 1))
     (emacs-harness-markdown--hide (match-beginning 3) (match-end 3))
     (put-text-property (match-beginning 2) (match-end 2) 'emacs-harness-markdown-code t)
     (add-face-text-property (match-beginning 2) (match-end 2)
                             'emacs-harness-markdown-code)))
  ;; Emphasis opens after a space or at the start and closes before one or
  ;; at the end: `2**10' and `**kwargs' are not emphasis.
  (emacs-harness-markdown--each
   beg end "\\(?:^\\|[ \t(\"'>]\\)\\(\\*\\*\\)\\([^ *\n][^*\n]*\\)\\(\\*\\*\\)\\(?:$\\|[^[:alnum:]_*]\\)"
   (lambda ()
     (unless (text-property-any (match-beginning 1) (match-end 3)
                                'emacs-harness-markdown-code t)
       (emacs-harness-markdown--hide (match-beginning 1) (match-end 1))
       (emacs-harness-markdown--hide (match-beginning 3) (match-end 3))
       (add-face-text-property (match-beginning 2) (match-end 2) 'bold))
     ;; What closed this one may be what the next one opens after.
     (goto-char (match-end 3))))
  (emacs-harness-markdown--each
   beg end "\\(\\[\\)\\([^]\n[]+\\)\\(\\](\\(https?://[^)\n ]+\\))\\)"
   (lambda ()
     (emacs-harness-markdown--hide (match-beginning 1) (match-end 1))
     (emacs-harness-markdown--hide (match-beginning 3) (match-end 3))
     (make-text-button (match-beginning 2) (match-end 2)
                       'type 'emacs-harness-markdown-url
                       'url (match-string-no-properties 4))))
  (emacs-harness-markdown--each
   beg end "https?://[^ \t\n<>\"')]+[^ \t\n<>\"').,;:!?]"
   (lambda ()
     (unless (get-text-property (match-beginning 0) 'invisible)
       (make-text-button (match-beginning 0) (match-end 0)
                         'type 'emacs-harness-markdown-url
                         'url (match-string-no-properties 0)))))
  (when emacs-harness-markdown-page-function
    (emacs-harness-markdown--each
     beg end "\\[\\[\\([^]|\n]+\\)\\(?:|[^]\n]*\\)?\\]\\]"
     (lambda ()
       (make-text-button (match-beginning 0) (match-end 0)
                         'type 'emacs-harness-markdown-page
                         'page (match-string-no-properties 1)))))
  (emacs-harness-markdown--each
   beg end
   "\\(?:^\\|[ \t(`\"']\\)\\(\\(?:~\\|\\.\\{0,2\\}\\)?/[^ \t\n`\"'()<>:,;]+\\)\\(?::\\([0-9]+\\)\\)?"
   (lambda ()
     (let ((file (expand-file-name (match-string-no-properties 1) directory)))
       (unless (file-remote-p file)
         (let ((start (match-beginning 1)) (stop (or (match-end 2) (match-end 1))))
           (push (list file (copy-marker start t) (copy-marker stop)
                       (and (match-string 2) (string-to-number (match-string 2)))
                       (buffer-substring-no-properties start stop))
                 emacs-harness-markdown--paths)
           (add-hook 'kill-buffer-hook #'emacs-harness-markdown-reset nil t)
           (add-hook 'change-major-mode-hook #'emacs-harness-markdown-reset nil t)
           (emacs-harness-ui-request-refresh #'emacs-harness-markdown--verify)))))))

(defun emacs-harness-markdown-line (beg end fence directory prefix)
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
          (emacs-harness-markdown--hide beg (min (1+ end) (point-max)))
        (put-text-property beg end 'display
                           (propertize (match-string 1)
                                       'face 'emacs-harness-markdown-rule)))
      (not fence))
     (fence
      (let ((ruled (concat prefix (propertize "│ " 'face 'emacs-harness-markdown-rule))))
        (add-text-properties beg (min (1+ end) (point-max))
                             (list 'line-prefix ruled 'wrap-prefix ruled)))
      (add-face-text-property beg end 'emacs-harness-markdown-block)
      t)
     (t
      (cond
       ((looking-at "\\(#+ +\\)\\(.*\\)$")
        (emacs-harness-markdown--hide (match-beginning 1) (match-end 1))
        (add-face-text-property (match-beginning 2) (match-end 2)
                                'emacs-harness-markdown-heading))
       ((looking-at "[ \t]*\\([-*]\\) ")
        (put-text-property (match-beginning 1) (match-end 1) 'display
                           (propertize "•" 'face 'emacs-harness-markdown-rule)))
       ((looking-at "\\(> ?\\)\\(.*\\)$")
        (put-text-property (match-beginning 1) (match-end 1) 'display
                           (propertize "▎ " 'face 'emacs-harness-markdown-rule))
        (add-face-text-property (match-beginning 2) (match-end 2)
                                'emacs-harness-markdown-quote))
       ((looking-at "\\(?:-\\{3,\\}\\|\\*\\{3,\\}\\|_\\{3,\\}\\)[ \t]*$")
        (put-text-property beg end 'display
                           (propertize (make-string 24 ?─)
                                       'face 'emacs-harness-markdown-rule))))
      (when (save-excursion (re-search-forward "[*/[`]" end t))
        (emacs-harness-markdown--inline beg end directory))
      nil))))

(provide 'emacs-harness-markdown)
;;; emacs-harness-markdown.el ends here
