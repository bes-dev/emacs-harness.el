;;; genie-chat.el --- Conversations with the elmee agent -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Version: 0.20.0
;; Keywords: tools, convenience
;; URL: https://github.com/bes-dev/emacs-harness.el/tree/main/modules/genie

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

;; Retain Genie command names and shortcuts for the shared chat.

;;; Code:

(require 'genie-live)
(require 'emacs-harness-chat)
(require 'emacs-harness-sessions)

;;;###autoload
(defalias 'genie-ask #'emacs-harness-ask)
;;;###autoload
(defalias 'genie-login #'emacs-harness-login)
;;;###autoload
(defalias 'genie-sessions #'emacs-harness-sessions)
(defalias 'genie-chat-command #'emacs-harness-chat-command)
(defun genie-chat-open (directory &rest options)
  "Open a Genie conversation in DIRECTORY with Harness OPTIONS."
  (let ((chat (apply #'emacs-harness-chat-open directory options)))
    (with-current-buffer chat (setq-local emacs-harness-chat-prefix "🧞"))
    chat))
(defalias 'genie-chat-note #'emacs-harness-chat-note)
(defalias 'genie-chat-touched #'emacs-harness-chat-touched)
(defalias 'genie-chat-say #'emacs-harness-chat-say)
(defalias 'genie-chat-busy-p #'emacs-harness-chat-busy-p)
(defalias 'genie-chat-submit #'emacs-harness-chat-submit)
(defalias 'genie-chat-send #'emacs-harness-chat-send)
(defalias 'genie-chat-abort #'emacs-harness-chat-abort)
(defalias 'genie-chat-new #'emacs-harness-chat-new)
(defalias 'genie-chat-earlier #'emacs-harness-chat-earlier)
(defalias 'genie-chat-later #'emacs-harness-chat-later)
(defalias 'genie-chat-attach #'emacs-harness-chat-attach)
(defalias 'genie-chat-draft #'emacs-harness-chat-draft)
(defalias 'genie-chat-region-context #'emacs-harness-chat-region-context)
(defalias 'genie-chat-context #'emacs-harness-chat-context)
(defalias 'genie-chat-rewind #'emacs-harness-chat-rewind)
(defalias 'genie-chat-branches #'emacs-harness-chat-branches)
(defalias 'genie-chat-skill #'emacs-harness-chat-skill)
(defalias 'genie-chat-model #'emacs-harness-chat-model)
(defalias 'genie-sessions-open #'emacs-harness-sessions-open)
(defalias 'genie-sessions-new #'emacs-harness-sessions-new)
(defalias 'genie-sessions-rename #'emacs-harness-sessions-rename)
(defalias 'genie-sessions-delete #'emacs-harness-sessions-delete)

(provide 'genie-chat)
;;; genie-chat.el ends here
