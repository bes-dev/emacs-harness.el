;;; harness-workbench-undo.el --- One undo for every kind of Workbench change -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; `harness-workbench-undo' takes back the newest entry of the session journal: a
;; buffer edit made by generated code, or a configuration commit.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'harness-workbench-state)
(require 'harness-workbench-ledger)
(require 'harness-ui)

(defun harness-workbench--undo-extension (subject &optional entry)
  "Inspect the last extension with SUBJECT and retire journal ENTRY on success.
A commit the upstream branch already has is undone by a new commit; one
that is only here is deleted."
  (harness-workbench--history
   'inspect (list subject)
   (lambda (plan)
     (let ((head (plist-get plan :subject))
           (overlap (plist-get plan :overlap))
           (rewritten (plist-get plan :rewritten))
           (published (plist-get plan :published)))
       (when (and published overlap)
         (user-error "Workbench: \"%s\" is already pushed — commit or stash your edits to %s first"
                     head (string-join overlap ", ")))
       (when (or overlap (null subject) rewritten (harness-workbench--confirm-p 'undo))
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
       (harness-workbench--history
        'undo (list plan)
        (lambda (files)
          (harness-workbench-ledger-record 'undone)
          (harness-workbench--conclude "Undone" head)
          (when entry (setq harness-journal (delq entry harness-journal)))
          (message "Workbench · %s: %s" (if published "reverted" "dropped") head)
          (harness-workbench--refresh files)))))))

;;;###autoload
(defun harness-workbench-undo ()
  "Undo the most recent change Workbench made, whatever its kind.
An applied extension is, after confirmation, switched off in this session
and its commit deleted, or reverted by a new commit once it is pushed;
what a command, a quick command or the agent's own code did to a buffer is
undone in that buffer.  When the session journal is empty (a fresh Emacs),
offers to drop HEAD if it is a workbench commit.
`harness-workbench-journal' previews the stack."
  (interactive)
  (harness-workbench--require-idle)
  (let ((entry (car harness-journal)))
    (pcase entry
      (`(run . ,_) (harness-live-undo entry) (pop harness-journal))
      (`(extension . ,subject) (harness-workbench--undo-extension subject entry))
      (_ (harness-workbench--undo-extension nil)))))

;;;###autoload
(defun harness-workbench-journal ()
  "Show what `harness-workbench-undo' would undo, newest first."
  (interactive)
  (if (null harness-journal)
      (message "Workbench · no session changes")
    (harness-ui-preview "Workbench · Session journal"
             (mapconcat
              (lambda (entry)
                (pcase entry
                  (`(extension . ,subject) (format "extension  %s" subject))
                  (`(run ,buf ,_ ,_ ,name)
                   (format "run  %s in %s" name
                           (if (buffer-live-p buf) (buffer-name buf)
                             "a dead buffer")))))
              harness-journal "\n"))))

(provide 'harness-workbench-undo)
;;; harness-workbench-undo.el ends here
