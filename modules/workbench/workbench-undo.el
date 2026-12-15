;;; workbench-undo.el --- One undo for every kind of Workbench change -*- lexical-binding: t; -*-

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

;; `workbench-undo' takes back the newest entry of the session journal: a
;; buffer edit made by generated code, or a configuration commit.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'workbench-state)
(require 'workbench-ledger)
(require 'emacs-harness-ui)

(defun workbench--undo-extension (subject &optional entry)
  "Inspect the last extension with SUBJECT and retire journal ENTRY on success.
A commit the upstream branch already has is undone by a new commit; one
that is only here is deleted."
  (workbench--history
   'inspect (list subject)
   (lambda (plan)
     (let ((head (plist-get plan :subject))
           (overlap (plist-get plan :overlap))
           (rewritten (plist-get plan :rewritten))
           (published (plist-get plan :published)))
       (when (and published overlap)
         (user-error "Workbench: \"%s\" is already pushed — commit or stash your edits to %s first"
                     head (string-join overlap ", ")))
       (when (or overlap (null subject) rewritten (workbench--confirm-p 'undo))
         (unless (y-or-n-p
                  (format "%s%s%sUndo \"%s\" — %s? "
                          (if rewritten "This commit was changed after workbench made it, so edits you had not committed before the extension cannot be given back.  " "")
                          (if subject "" "No workbench change journaled this session.  ")
                          (if overlap (format "Your later edits to %s go too.  "
                                              (string-join overlap ", ")) "")
                          head
                          (if published "it is pushed, so with a new commit"
                            "delete the commit entirely")))
           (user-error "Workbench: not undone")))
       (workbench--history
        'undo (list plan)
        (lambda (files)
          (workbench-ledger-record 'undone)
          (workbench--conclude "Undone" head)
          (when entry (setq emacs-harness-journal (delq entry emacs-harness-journal)))
          (message "Workbench · %s: %s" (if published "reverted" "dropped") head)
          (workbench--refresh files)))))))

;;;###autoload
(defun workbench-undo ()
  "Undo the most recent workbench-made change, whatever its kind.
An applied extension is, after confirmation, switched off in this session
and its commit deleted, or reverted by a new commit once it is pushed;
what a command, a quick command or the agent's own code did to a buffer is
undone in that buffer.  When the session journal is empty (a fresh Emacs),
offers to drop HEAD if it is a workbench commit.  `workbench-journal' previews
the stack."
  (interactive)
  (workbench--require-idle)
  (let ((entry (car emacs-harness-journal)))
    (pcase entry
      (`(run . ,_) (emacs-harness-live-undo entry) (pop emacs-harness-journal))
      (`(extension . ,subject) (workbench--undo-extension subject entry))
      (_ (workbench--undo-extension nil)))))

;;;###autoload
(defun workbench-journal ()
  "Show what `workbench-undo' would undo, newest first."
  (interactive)
  (if (null emacs-harness-journal)
      (message "Workbench · no session changes")
    (emacs-harness-ui-preview "Workbench · Session journal"
             (mapconcat
              (lambda (entry)
                (pcase entry
                  (`(extension . ,subject) (format "extension  %s" subject))
                  (`(run ,buf ,_ ,_ ,name)
                   (format "run  %s in %s" name
                           (if (buffer-live-p buf) (buffer-name buf)
                             "a dead buffer")))))
              emacs-harness-journal "\n"))))

(provide 'workbench-undo)
;;; workbench-undo.el ends here
