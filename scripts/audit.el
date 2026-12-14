;;; audit.el --- Inspect declarations without loading the target -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT
;; From the checkout run emacs -Q --batch -l scripts/audit.el > audit.tsv
(require 'cl-lib)
(require 'subr-x)

(defun harness-audit-symbols (form)
  "Collect symbolic references from FORM, including quoted callbacks."
  (let (refs)
    (cl-labels ((walk (node)
                  (while (consp node) (walk (car node)) (setq node (cdr node)))
                  (cond ((vectorp node) (mapc #'walk node))
                        ((symbolp node) (push node refs)))))
      (walk form))
    (delete-dups (nreverse refs))))

(princ "file\tline\tlines\tdefinition\tname\tresponsibility\tlocal_references\toperations\tlibraries\n")
(let ((defs (make-hash-table :test #'eq)) entries)
  (dolist (file (sort (append (file-expand-wildcards "emacs-harness*.el")
                              (file-expand-wildcards "modules/*/*.el")) #'string<))
    (with-temp-buffer
      (insert-file-contents file)
      (emacs-lisp-mode)
      (goto-char (point-min))
      (while (progn (forward-comment (buffer-size)) (not (eobp)))
        (let* ((line (line-number-at-pos)) (form (read (current-buffer)))
               (kind (car-safe form)) (arg (cadr form))
               (name (if (memq (car-safe arg) '(quote function)) (cadr arg) arg))
               (named (and (symbolp name) (not (eq kind 'define-key))
                           (string-match-p "\\`\\(?:cl-\\)?def" (symbol-name kind))))
               (doc (when named
                      (if (eq kind 'define-derived-mode) (nth 4 form)
                        (nth 3 form))))
               (refs (harness-audit-symbols (if named (cddr form) form))) libraries)
          (when named (puthash name file defs))
          (cl-labels ((imports (node)
                        (when (consp node)
                          (pcase (car node)
                            ('require (when (eq (car-safe (cadr node)) 'quote)
                                        (push (symbol-name (cadr (cadr node))) libraries)))
                            ('autoload (push (format "lazy:%s" (nth 2 node)) libraries))
                            ('quote nil)
                            (_ (while (consp node) (imports (pop node))))))))
            (imports form))
          (push (list file line (1+ (- (line-number-at-pos) line)) kind
                      (if named name "-") (if (stringp doc) (car (split-string doc "\n")) "")
                      refs (string-join (delete-dups libraries) " ")) entries)))))
  (pcase-dolist (`(,file ,line ,len ,kind ,name ,doc ,refs ,libs) (nreverse entries))
    (let ((local (cl-remove-if-not (lambda (x) (gethash x defs)) refs))
          (ops (cl-intersection refs '(call-process process-file shell-command make-process
                                       start-process write-region delete-file rename-file
                                       insert-file-contents eval load read run-at-time
                                       add-hook remove-hook set-window-buffer select-window))))
      (princ (format "%s\t%d\t%d\t%s\t%s\t%s\t%s\t%s\t%s\n"
                     file line len kind name (replace-regexp-in-string "[\t\r]" " " doc)
                     (mapconcat #'symbol-name local " ") (mapconcat #'symbol-name ops " ") libs)))))
