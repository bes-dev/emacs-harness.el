;;; workbench-ledger.el --- What the environment learned and how it is used -*- lexical-binding: t; -*-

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

;; A recurring intention should become a command that needs no model.  The
;; ledger is how that is measured: each request to a model, each command
;; run again without one, each use of what an extension put on a key and
;; each change kept or taken back is counted here, in the Harness archive.
;; `workbench-usage' reads it back per week and per extension.  Use is a
;; key an extension bound or a command its file defines; an extension that
;; only sets options has no use to count and is never called unused.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'workbench-extension)
(require 'emacs-harness-archive)
(require 'emacs-harness-ui)

(defcustom workbench-ledger-directory (locate-user-emacs-file "workbench-ledger/")
  "Directory of the local usage ledger, or nil to record nothing.
It holds counts and the names of extensions and generated commands."
  :type '(choice directory (const :tag "Record nothing" nil)) :group 'workbench)

(defconst workbench-ledger--model '(request repaired generated)
  "Kinds of event that cost a call to a model.")

(defconst workbench-ledger--local '(rerun used)
  "Kinds of event served by code that already exists.")

(defvar workbench-ledger--pending nil
  "Counts not yet written, as ((KIND . TEXT) . COUNT).")

(defvar workbench-ledger--timer nil "Idle timer that writes the pending counts.")

(defun workbench-ledger-flush ()
  "Hand the pending counts to the archive."
  (when workbench-ledger--timer
    (cancel-timer workbench-ledger--timer)
    (setq workbench-ledger--timer nil))
  (when workbench-ledger-directory
    (pcase-dolist (`((,kind . ,text) . ,count) workbench-ledger--pending)
      (emacs-harness-archive-record
       (expand-file-name workbench-ledger-directory)
       (list :source "workbench" :kind kind :text text :count count :time (float-time)))))
  (setq workbench-ledger--pending nil))

(defun workbench-ledger-record (kind &optional text)
  "Count one event of KIND about TEXT, a name or nil.
Counts are kept in memory and written when Emacs is next idle, so a
command on a key costs its user nothing."
  (when workbench-ledger-directory
    (cl-incf (alist-get (cons kind (or text "")) workbench-ledger--pending 0 nil #'equal))
    (unless workbench-ledger--timer
      (setq workbench-ledger--timer
            (run-with-idle-timer 30 nil #'workbench-ledger-flush)))))

(defun workbench-ledger--sum (rows kinds &optional key)
  "Add the counts of ROWS whose kind is in KINDS, grouped by KEY when given.
KEY takes a row.  Grouped, the answer is an alist of (GROUP . COUNT)."
  (let (groups (total 0))
    (dolist (row rows)
      (when (memq (plist-get row :kind) kinds)
        (let ((count (or (plist-get row :count) 1)))
          (cl-incf total count)
          (when key (cl-incf (alist-get (funcall key row) groups 0 nil #'equal) count)))))
    (if key groups total)))

(defun workbench-ledger--report (rows extensions)
  "Describe ledger ROWS for a person.
EXTENSIONS are the names of the enabled extensions that bind a key, the
ones whose use can be told from their absence."
  (if (null rows)
      "Nothing recorded yet.\n"
    (let* ((count (lambda (kind) (workbench-ledger--sum rows (list kind))))
           (model (workbench-ledger--sum rows workbench-ledger--model))
           (local (workbench-ledger--sum rows workbench-ledger--local))
           (week (lambda (row) (format-time-string "%G-W%V" (plist-get row :time))))
           (weeks (sort (delete-dups (mapcar week rows)) #'string<))
           (used (workbench-ledger--sum rows '(used) (lambda (row) (plist-get row :text))))
           (idle (cl-remove-if (lambda (name) (assoc name used))
                               (mapcar #'symbol-name extensions))))
      (concat
       (format "With a model     %d · requests %d, generated commands %d, repairs %d\n"
               model (funcall count 'request) (funcall count 'generated)
               (funcall count 'repaired))
       (format "Without a model  %d · command reruns %d, extension keys %d\n"
               local (funcall count 'rerun) (funcall count 'used))
       (format "Changes          asked to keep %d, applied %d, rejected %d, undone %d\n"
               (funcall count 'kept) (funcall count 'applied)
               (funcall count 'rejected) (funcall count 'undone))
       (when (> (+ model local) 0)
         (format "\n%d%% of this work needed no model.\n" (/ (* 100 local) (+ model local))))
       "\nWeek        Model  Local\n"
       (mapconcat
        (lambda (name)
          (let ((mine (cl-remove-if-not (lambda (row) (equal (funcall week row) name)) rows)))
            (format "%-10s  %5d  %5d\n" name
                    (workbench-ledger--sum mine workbench-ledger--model)
                    (workbench-ledger--sum mine workbench-ledger--local))))
        weeks "")
       (when used
         (concat "\nExtension keys by use\n"
                 (mapconcat (lambda (cell) (format "  %5d  %s\n" (cdr cell) (car cell)))
                            (sort used (lambda (a b) (> (cdr a) (cdr b)))) "")))
       (when idle
         (concat "\nKeys bound, never used\n  " (string-join idle "\n  ") "\n"))))))

;;;###autoload
(defun workbench-ledger-read (deliver)
  "Read the ledger for the view in the current buffer, then call DELIVER.
DELIVER takes the rows and a failure string.  A newer read from the same
view, or closing it, cancels this one."
  (workbench-ledger-flush)
  (let ((directory (expand-file-name workbench-ledger-directory)))
    (emacs-harness-ui-read-latest
     (lambda (done) (emacs-harness-archive-page directory '("workbench") "" nil done 20000))
     (lambda (page why) (funcall deliver (car page) why)))))

;;;###autoload
(defun workbench-usage ()
  "Show how much work needed a model and which extensions are used."
  (interactive)
  (unless workbench-ledger-directory (user-error "Workbench: the ledger is switched off"))
  (let ((extensions (cl-loop for extension in (workbench-extension-list)
                             when (and (eq (plist-get extension :state) 'on)
                                       (cl-some (lambda (effect) (string-prefix-p "key " effect))
                                                (plist-get extension :effects)))
                             collect (plist-get extension :name))))
    (emacs-harness-ui-preview "Workbench · Usage" "Reading the ledger…\n")
    (with-current-buffer (window-buffer)
      (workbench-ledger-read
       (lambda (rows why)
         (let ((inhibit-read-only t))
           (erase-buffer)
           (insert (or why (workbench-ledger--report rows extensions)))
           (goto-char (point-min))))))))

(add-hook 'kill-emacs-hook #'workbench-ledger-flush)

(provide 'workbench-ledger)
;;; workbench-ledger.el ends here
