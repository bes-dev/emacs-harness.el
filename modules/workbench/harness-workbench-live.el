;;; harness-workbench-live.el --- Running generated code in the live session -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; User options and the approval policy for live Workbench actions.

;;; Code:

(require 'harness-workbench-extension)

(require 'harness-live)

(defcustom harness-workbench-confirm '(extension risky-code undo)
  "Actions that require approval.
Include `extension' for diff review, `risky-code' for generated Lisp
screening and `undo' for confirmation before removing a commit.
Validation and stale-file checks also run when approval is disabled."
  :type '(set (const :tag "Review the diff of an extension" extension)
              (const :tag "Approve risky generated code" risky-code)
              (const :tag "Approve dropping a commit" undo))
  :group 'harness-workbench)

(defun harness-workbench--confirm-p (what)
  "Return non-nil when `harness-workbench-confirm' lists WHAT as needing approval."
  (memq what harness-workbench-confirm))

(defun harness-workbench--confirm-code ()
  "Return the approval setting for a Workbench request."
  (harness-workbench--confirm-p 'risky-code))

(provide 'harness-workbench-live)
;;; harness-workbench-live.el ends here
