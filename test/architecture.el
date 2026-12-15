;;; architecture.el --- Verify dependency direction in a clean process -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

(defun harness-test-layer (library forbidden)
  "Load LIBRARY and verify that none of FORBIDDEN became a dependency."
  (require library)
  (dolist (feature forbidden)
    (when (featurep feature) (error "%s loaded %s" library feature))))

(let ((apps '(harness-ade harness-workbench harness-workbench-pipeline harness-coauthor harness-wiki))
      (modules (split-string (getenv "HARNESS_MODULES"))))
  (when (member "workbench" modules)
    (add-to-list 'load-path (expand-file-name "modules/workbench"))
    (harness-test-layer 'harness-workbench-git (cons 'harness apps)))
  (when (member "wiki" modules)
    (add-to-list 'load-path (expand-file-name "modules/wiki"))
    (harness-test-layer 'harness-wiki-graph (cons 'harness apps)))
  (harness-test-layer 'harness-chat-state
                      (append '(harness-chat-session harness-transcript
                                harness-ui harness-chat) apps))
  (harness-test-layer 'harness-transcript
                      (append '(harness-chat-session harness-chat) apps))
  (harness-test-layer 'harness-chat-session (cons 'harness-chat apps))
  (harness-test-layer 'harness-chat apps)
  (when (member "ade" modules)
    (add-to-list 'load-path (expand-file-name "modules/ade"))
    (harness-test-layer 'harness-ade-state
                        (append '(harness-ade-room harness-ade-checkpoint harness-ade-outbox) apps))
    (harness-test-layer 'harness-ade-outbox (cons 'harness-ade-checkpoint apps))))
(princ "Dependency boundaries passed\n")
