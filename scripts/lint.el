;;; lint.el --- Lint every package of the checkout -*- lexical-binding: t; no-byte-compile: t; -*-
;; SPDX-License-Identifier: MIT
;;; Commentary:
;; Run from the checkout root.  Needs network access: package-lint comes
;; from MELPA into a temporary directory, where the core is installed so
;; that the modules' dependency on it resolves.
;;; Code:
(require 'package)
(setq package-user-dir (make-temp-file "harness-lint" t))
(push '("melpa" . "https://melpa.org/packages/") package-archives)
(package-initialize)
(package-refresh-contents)
(package-install 'package-lint)
(require 'package-lint)
(let ((core (expand-file-name "harness" package-user-dir)))
  (make-directory core)
  (dolist (file (directory-files "lisp" t "\\.el\\'"))
    (copy-file file (file-name-as-directory core)))
  (package-install-file core))
(let (failed)
  (dolist (main '("lisp/harness.el" "modules/ade/harness-ade.el"
                  "modules/coauthor/harness-coauthor.el" "modules/wiki/harness-wiki.el"
                  "modules/workbench/harness-workbench.el"))
    (dolist (file (directory-files (file-name-directory main) t "\\.el\\'"))
      (with-temp-buffer
        (insert-file-contents file t)
        (emacs-lisp-mode)
        (let ((package-lint-main-file (expand-file-name main)))
          (pcase-dolist (`(,line ,column ,level ,text) (package-lint-buffer))
            (message "%s:%s:%s: %s: %s" (file-relative-name file) line column level text)
            ;; `harness-workbench-after' is deferred user configuration,
            ;; and ADE's navigation mode is opted into for its prefix.
            (unless (or (and (string-suffix-p "harness-workbench-extension.el" file)
                             (string-match-p "with-eval-after-load.*is for use in configurations" text))
                        (and (string-suffix-p "harness-ade.el" file)
                             (string-match-p "key sequence is reserved" text)))
              (setq failed t)))))))
  (kill-emacs (if failed 1 0)))
;;; lint.el ends here
