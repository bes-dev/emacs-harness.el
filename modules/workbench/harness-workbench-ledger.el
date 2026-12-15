;;; harness-workbench-ledger.el --- What the environment learned and how it is used -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A recurring intention should become a command that needs no model.  The
;; ledger is how that is measured: each request to a model, each command
;; run again without one, each use of what an extension put on a key and
;; each change kept or taken back is counted here, in the Harness archive.
;; `harness-workbench-usage' reads it back per week and per extension.  Use is a
;; key an extension bound or a command its file defines; an extension that
;; only sets options has no use to count and is never called unused.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'harness-workbench-extension)
(require 'harness-archive)
(require 'harness-ui)

(defcustom harness-workbench-ledger-directory (locate-user-emacs-file "workbench-ledger/")
  "Directory of the local usage ledger, or nil to record nothing.
It holds counts and the names of extensions and generated commands."
  :type '(choice directory (const :tag "Record nothing" nil)) :group 'harness-workbench)

(defconst harness-workbench-ledger--model '(request repaired generated)
  "Kinds of event that cost a call to a model.")

(defconst harness-workbench-ledger--local '(rerun used)
  "Kinds of event served by code that already exists.")

(defvar harness-workbench-ledger--pending nil
  "Counts not yet written, as ((KIND . TEXT) . COUNT).")

(defvar harness-workbench-ledger--timer nil "Idle timer that writes the pending counts.")

(defun harness-workbench-ledger-flush ()
  "Hand the pending counts to the archive."
  (when harness-workbench-ledger--timer
    (cancel-timer harness-workbench-ledger--timer)
    (setq harness-workbench-ledger--timer nil))
  (when harness-workbench-ledger-directory
    (pcase-dolist (`((,kind . ,text) . ,count) harness-workbench-ledger--pending)
      (harness-archive-record
       (expand-file-name harness-workbench-ledger-directory)
       (list :source "workbench" :kind kind :text text :count count :time (float-time)))))
  (setq harness-workbench-ledger--pending nil))

(defun harness-workbench-ledger-record (kind &optional text)
  "Count one event of KIND about TEXT, a name or nil.
Counts are kept in memory and written when Emacs is next idle, so a
command on a key costs its user nothing."
  (when harness-workbench-ledger-directory
    (cl-incf (alist-get (cons kind (or text "")) harness-workbench-ledger--pending 0 nil #'equal))
    (unless harness-workbench-ledger--timer
      (setq harness-workbench-ledger--timer
            (run-with-idle-timer 30 nil #'harness-workbench-ledger-flush)))))

(defun harness-workbench-ledger--sum (rows kinds &optional key)
  "Add the counts of ROWS whose kind is in KINDS, grouped by KEY when given.
KEY takes a row.  Grouped, the answer is an alist of (GROUP . COUNT)."
  (let (groups (total 0))
    (dolist (row rows)
      (when (memq (plist-get row :kind) kinds)
        (let ((count (or (plist-get row :count) 1)))
          (cl-incf total count)
          (when key (cl-incf (alist-get (funcall key row) groups 0 nil #'equal) count)))))
    (if key groups total)))

(defun harness-workbench-ledger--report (rows extensions)
  "Describe ledger ROWS for a person.
EXTENSIONS are the names of the enabled extensions that bind a key, the
ones whose use can be told from their absence."
  (if (null rows)
      "Nothing recorded yet.\n"
    (let* ((count (lambda (kind) (harness-workbench-ledger--sum rows (list kind))))
           (model (harness-workbench-ledger--sum rows harness-workbench-ledger--model))
           (local (harness-workbench-ledger--sum rows harness-workbench-ledger--local))
           (week (lambda (row) (format-time-string "%G-W%V" (plist-get row :time))))
           (weeks (sort (delete-dups (mapcar week rows)) #'string<))
           (used (harness-workbench-ledger--sum rows '(used) (lambda (row) (plist-get row :text))))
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
                    (harness-workbench-ledger--sum mine harness-workbench-ledger--model)
                    (harness-workbench-ledger--sum mine harness-workbench-ledger--local))))
        weeks "")
       (when used
         (concat "\nExtension keys by use\n"
                 (mapconcat (lambda (cell) (format "  %5d  %s\n" (cdr cell) (car cell)))
                            (sort used (lambda (a b) (> (cdr a) (cdr b)))) "")))
       (when idle
         (concat "\nKeys bound, never used\n  " (string-join idle "\n  ") "\n"))))))

;;;###autoload
(defun harness-workbench-ledger-read (deliver)
  "Read the ledger for the view in the current buffer, then call DELIVER.
DELIVER takes the rows and a failure string.  A newer read from the same
view, or closing it, cancels this one."
  (harness-workbench-ledger-flush)
  (let ((directory (expand-file-name harness-workbench-ledger-directory)))
    (harness-ui-read-latest
     (lambda (done) (harness-archive-page directory '("workbench") "" nil done 20000))
     (lambda (page why) (funcall deliver (car page) why)))))

;;;###autoload
(defun harness-workbench-usage ()
  "Show how much work needed a model and which extensions are used."
  (interactive)
  (unless harness-workbench-ledger-directory (user-error "Workbench: the ledger is switched off"))
  (let ((extensions (cl-loop for extension in (harness-workbench-extension-list)
                             when (and (eq (plist-get extension :state) 'on)
                                       (cl-some (lambda (effect) (string-prefix-p "key " effect))
                                                (plist-get extension :effects)))
                             collect (plist-get extension :name))))
    (harness-ui-preview "Workbench · Usage" "Reading the ledger…\n")
    (with-current-buffer (window-buffer)
      (harness-workbench-ledger-read
       (lambda (rows why)
         (let ((inhibit-read-only t))
           (erase-buffer)
           (insert (or why (harness-workbench-ledger--report rows extensions)))
           (goto-char (point-min))))))))

(add-hook 'kill-emacs-hook #'harness-workbench-ledger-flush)

(provide 'harness-workbench-ledger)
;;; harness-workbench-ledger.el ends here
