;;; lint.el --- Lint Workbench as one multi-file package -*- lexical-binding: t; no-byte-compile: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: Apache-2.0
;;; Commentary:
;; Install Harness from the checkout under test in the temporary package tree.
;;; Code:
(require 'package-lint)
(setq package-lint-main-file (expand-file-name "workbench.el"))
(let ((source (file-name-directory (locate-library "emacs-harness")))
      (dir (expand-file-name "emacs-harness" package-user-dir)))
  (make-directory dir t)
  (dolist (file (directory-files source t "\\`emacs-harness.*\\.el\\'"))
    (copy-file file (file-name-as-directory dir) t))
  (package-install-file dir))

;; This macro implements deferred user configuration.  Permit exactly
;; that advisory and keep all other warnings fatal.
(with-temp-buffer
  (insert-file-contents (expand-file-name "workbench-extension.el") t)
  (emacs-lisp-mode)
  (pcase-dolist (`(,line ,column ,level ,text) (package-lint-buffer))
    (message "workbench-extension.el:%s:%s: %s: %s" line column level text)
    (unless (and (eq level 'warning)
                 (string-match-p "with-eval-after-load.*is for use in configurations" text))
      (kill-emacs 1))))
;;; lint.el ends here
