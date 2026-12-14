;;; architecture.el --- Verify dependency direction in a clean process -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

(defun harness-test-layer (library forbidden)
  "Load LIBRARY and verify that none of FORBIDDEN became a dependency."
  (require library)
  (dolist (feature forbidden)
    (when (featurep feature) (error "%s loaded %s" library feature))))

(let ((apps '(emacs-ade workbench workbench-pipeline coauthor harness-wiki))
      (modules (split-string (getenv "HARNESS_MODULES"))))
  (when (member "workbench" modules)
    (add-to-list 'load-path (expand-file-name "modules/workbench"))
    (harness-test-layer 'workbench-git (cons 'emacs-harness apps)))
  (when (member "wiki" modules)
    (add-to-list 'load-path (expand-file-name "modules/wiki"))
    (harness-test-layer 'harness-wiki-graph (cons 'emacs-harness apps)))
  (harness-test-layer 'emacs-harness-chat-state
                      (append '(emacs-harness-chat-session emacs-harness-transcript
                                emacs-harness-ui emacs-harness-chat) apps))
  (harness-test-layer 'emacs-harness-transcript
                      (append '(emacs-harness-chat-session emacs-harness-chat) apps))
  (harness-test-layer 'emacs-harness-chat-session (cons 'emacs-harness-chat apps))
  (harness-test-layer 'emacs-harness-chat apps)
  (when (member "ade" modules)
    (add-to-list 'load-path (expand-file-name "modules/ade"))
    (harness-test-layer 'emacs-ade-state
                        (append '(emacs-ade-room emacs-ade-checkpoint emacs-ade-outbox) apps))
    (harness-test-layer 'emacs-ade-outbox (cons 'emacs-ade-checkpoint apps))))
(princ "Dependency boundaries passed\n")
