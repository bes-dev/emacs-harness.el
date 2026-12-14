;;; independent.el --- Outside consumer of public contracts -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;; A disposable module.  No application or chat implementation on load-path.
(require 'emacs-harness)
(require 'emacs-harness-ui)

(defvar brief-module
  (emacs-harness-module
   :name "brief"
   :command (list "python3" (expand-file-name "modules/ade/scripts/workspace-demo.py")
                  "--peer" "Docs")))

(defvar-local brief-answer nil)

(defun brief-request (text)
  "Request a brief for TEXT.  A newer request supersedes this one."
  (emacs-harness-ui-read-latest
   (lambda (done) (emacs-harness-once brief-module default-directory text done))
   (lambda (answer failure) (setq brief-answer (or failure answer)))))

(let* ((root (make-temp-file "brief" t))
       (default-directory (file-name-as-directory root))
       (source (current-buffer)))
  (unwind-protect
      (progn
        (with-temp-buffer
          (brief-request "Discard this result"))
        (with-temp-buffer
          (insert "Untouched draft")
          (brief-request "Summarize the fixture")
          (with-timeout (6 (error "No reply"))
            (while (not brief-answer) (accept-process-output nil .01)))
          (cl-assert (string-match-p "migration guide\\|follow-up" brief-answer))
          (cl-assert (equal (buffer-string) "Untouched draft")))
        (cl-assert (eq source (current-buffer)))
        (dolist (feature '(emacs-harness-chat emacs-ade workbench coauthor harness-wiki))
          (cl-assert (not (featurep feature))))
        (princ "Independent consumer passed\n"))
    (emacs-harness-shutdown brief-module)
    (delete-directory root t)))
