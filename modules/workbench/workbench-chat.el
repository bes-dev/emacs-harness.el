;;; workbench-chat.el --- Conversations with the elmee agent -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Keywords: tools, convenience
;; URL: https://github.com/bes-dev/emacs-harness.el/tree/main/modules/workbench

;; This file is not part of GNU Emacs.

;; Licensed under the Apache License, Version 2.0 (the "License");
;; you may not use this file except in compliance with the License.
;; You may obtain a copy of the License at
;;
;;     http://www.apache.org/licenses/LICENSE-2.0
;;
;; Unless required by applicable law or agreed to in writing, software
;; distributed under the License is distributed on an "AS IS" BASIS,
;; WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
;; implied.  See the License for the specific language governing
;; permissions and limitations under the License.


;;; Commentary:

;; A Harness chat that carries the Workbench approval policy.

;;; Code:

(require 'workbench-live)
(require 'emacs-harness-chat)
(require 'emacs-harness-sessions)

(defun workbench-chat-open (directory &rest options)
  "Open a Workbench conversation in DIRECTORY with Harness OPTIONS."
  (let ((chat (apply #'emacs-harness-chat-open directory :confirm-risky #'workbench--confirm-code options)))
    (with-current-buffer chat (setq-local emacs-harness-chat-prefix "Workbench ·"))
    chat))
(provide 'workbench-chat)
;;; workbench-chat.el ends here
