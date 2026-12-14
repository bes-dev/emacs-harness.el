;;; genie-live.el --- Running conjured code in the live session -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Version: 0.20.0
;; Keywords: lisp, tools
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

;; User options and the approval policy for live Genie actions.

;;; Code:

(defgroup genie nil
  "Changes to the running editor and its configuration."
  :group 'tools)

(defvaralias 'genie-risky-functions 'emacs-harness-risky-functions)
(defvaralias 'genie-follow-seconds 'emacs-harness-follow-seconds)
(defvaralias 'genie--journal 'emacs-harness-journal)
(defvaralias 'genie-chat-show-thoughts 'emacs-harness-chat-show-thoughts)
(defvaralias 'genie-chat-wiki-roots 'emacs-harness-chat-wiki-roots)
(defvaralias 'genie-elmee-program 'emacs-harness-elmee-program)
(defvaralias 'genie-elmee-args 'emacs-harness-elmee-args)

(eval-and-compile
  ;; Find the runtime in the same checkout.
  (unless (locate-library "emacs-harness")
    (let* ((file (or load-file-name (bound-and-true-p byte-compile-current-file)
                     buffer-file-name))
           (dir (and file (expand-file-name "../.."
                                             (file-name-directory file)))))
      (when (and dir (file-readable-p (expand-file-name "emacs-harness.el" dir)))
        (add-to-list 'load-path dir)))))

(require 'emacs-harness-live)

(defcustom genie-confirm '(wish risky-code undo)
  "Which genie actions stop to ask you first.

  `wish'        review the diff before a change to the config is committed
  `risky-code'  approve conjured code that calls a risky function
                \(see `genie-risky-functions')
  `undo'        approve deleting a wish's commit from history

Drop `wish' for the frictionless flow the README recommends: a wish is
validated, committed and switched on on the spot, and you judge the
result in the running editor instead of in a diff.  Nothing is lost by
it — every wish is still one commit that `genie-undo' takes back, and a
change that fails validation is handed back to the agent to fix (see
`genie-repair-attempts'), then undone rather than applied, instead of
becoming a diff you did not ask to read.  Set to nil to never be asked
anything."
  :type '(set (const :tag "Review the diff of a wish" wish)
              (const :tag "Approve risky conjured code" risky-code)
              (const :tag "Approve dropping a commit" undo))
  :group 'genie)

(defun genie--confirm-p (what)
  "Return non-nil when `genie-confirm' lists WHAT as needing approval."
  (memq what genie-confirm))

(setq emacs-harness-confirm-risky-function
      (lambda () (genie--confirm-p 'risky-code)))

(provide 'genie-live)
;;; genie-live.el ends here
