;;; harness-workbench-chat.el --- Conversations with the elmee agent -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A Harness chat that carries the Workbench approval policy.

;;; Code:

(require 'harness-workbench-live)
(require 'harness-chat)
(require 'harness-sessions)

(defun harness-workbench-chat-open (directory &rest options)
  "Open a Workbench conversation in DIRECTORY with Harness OPTIONS."
  (let ((chat (apply #'harness-chat-open directory :confirm-risky #'harness-workbench--confirm-code options)))
    (with-current-buffer chat (setq-local harness-chat-prefix "Workbench ·"))
    chat))
(provide 'harness-workbench-chat)
;;; harness-workbench-chat.el ends here
