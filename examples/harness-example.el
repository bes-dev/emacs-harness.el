;;; harness-example.el --- An on-demand command without a chat -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Select text, then run M-x harness-example-explain.  The snapshot is
;; sent only when invoked.  Loading the module starts no agent.

;;; Code:

(require 'harness)

(defvar harness-example-module
  (harness-module :name "explain"
                        :command '("elmee" "--acp" "--tools" "" "--no-session")
                        :changed (lambda ()
                                   (message "%s" (or (harness-status)
                                                     harness-report))))
  "Module shared across buffers.  It grants no editor tools.")

(defun harness-example-explain (start end)
  "Ask for a one-sentence explanation of the text from START to END."
  (interactive "r")
  (unless (< start end) (user-error "Select some text first"))
  (harness-bind harness-example-module)
  (harness-submit
   (concat "Explain in one sentence.\n\n" (buffer-substring-no-properties start end))
   (lambda (text) (harness-tell "%s" text))
   "Explaining selection"))

(provide 'harness-example)
;;; harness-example.el ends here
