;;; workbench-live.el --- Running generated code in the live session -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Keywords: lisp, tools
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

;; User options and the approval policy for live Workbench actions.

;;; Code:

(require 'workbench-extension)

(require 'emacs-harness-live)

(defcustom workbench-confirm '(extension risky-code undo)
  "Actions that require approval.
Include `extension' for diff review, `risky-code' for generated Lisp
screening and `undo' for confirmation before removing a commit.
Validation and stale-file checks also run when approval is disabled."
  :type '(set (const :tag "Review the diff of an extension" extension)
              (const :tag "Approve risky generated code" risky-code)
              (const :tag "Approve dropping a commit" undo))
  :group 'workbench)

(defun workbench--confirm-p (what)
  "Return non-nil when `workbench-confirm' lists WHAT as needing approval."
  (memq what workbench-confirm))

(defun workbench--confirm-code ()
  "Return the approval setting for a Workbench request."
  (workbench--confirm-p 'risky-code))

(provide 'workbench-live)
;;; workbench-live.el ends here
