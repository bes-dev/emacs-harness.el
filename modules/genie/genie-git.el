;;; genie-git.el --- Git snapshots and guarded history transactions -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: Apache-2.0

;;; Commentary:
;; Git snapshots and guarded history transactions.  Loaded by the application entry point.
;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'genie-wish)

(defvar genie-config-root)
(defvar genie-manual-file)

(defvar genie--pre nil "Commit capturing the pre-wish worktree (restore point).")
(defvar genie--pre-untracked nil "Files already untracked before the wish.")
(defvar genie--changed nil "Files changed by the pending wish.")
(defvar genie--created nil "Files newly created by the pending wish.")

(defun genie--root ()
  "Return `genie-config-root' as an expanded directory name."
  (file-name-as-directory (expand-file-name genie-config-root)))

(defun genie--git-status (&rest args)
  "Run git ARGS in the config root; return its exit status and its output."
  (with-temp-buffer
    (let ((default-directory (genie--root)))
      (cons (apply #'call-process "git" nil t nil args)
            (string-trim (buffer-string))))))

(defun genie--git (&rest args)
  "Run git ARGS in the config root; return trimmed output, signal on failure."
  (pcase-let ((`(,status . ,output) (apply #'genie--git-status args)))
    (unless (eql status 0)
      (error "Genie: git %s failed — %s" (car args) output))
    output))

(defun genie--git-p (&rest args)
  "Return non-nil when git ARGS, run in the config root, succeeds."
  (eql (car (apply #'genie--git-status args)) 0))

(defun genie--lines (&rest args)
  "Return the lines git ARGS prints, run in the config root."
  (split-string (apply #'genie--git args) "\n" t))

(defun genie--changed-since (commit &rest more)
  "Return the files that differ from COMMIT, relative to the config root.
MORE is passed to git.  Relative, and only what is under the root: the
configuration may be one directory of a larger repository."
  (apply #'genie--lines "diff" "--relative" "--name-only" commit more))

(defun genie--untracked ()
  "Return the list of untracked files in the config root."
  (genie--lines "ls-files" "--others" "--exclude-standard"))

(defun genie--own (files reported)
  "Filter new FILES using the wish directory, manual and REPORTED edits.
Leave unrelated new files out of the commit and rollback."
  (let* ((root (genie--root))
         (wishes (file-relative-name (file-name-as-directory genie-wish-directory)
                                     root))
         (touched (mapcar #'file-truename reported)))
    (cl-remove-if-not
     (lambda (file)
       (or (string-prefix-p wishes file)
           (equal file genie-manual-file)
           (and touched
                (member (file-truename (expand-file-name file root)) touched))))
     files)))

(defun genie--snapshot ()
  "Capture the pre-wish worktree as the restore point everything measures from."
  ;; A file that was copied or touched looks changed to an index that has not
  ;; looked again, and `git stash create' then fails with nothing to say.
  (genie--git-p "update-index" "-q" "--refresh")
  (let ((stash (genie--git "stash" "create" "genie pre-wish")))
    (setq genie--pre (if (string-empty-p stash) "HEAD" stash)
          genie--pre-untracked (genie--untracked)
          genie--created nil)))

(defun genie--git-detect (reported)
  "Collect modified paths and REPORTED creations since the snapshot.
Files the agent created are staged, which is what puts them in the diff
and lets the commit name them."
  (let* ((appeared (cl-set-difference (genie--untracked) genie--pre-untracked
                                      :test #'equal))
         (new (genie--own appeared reported)) notice)
    ;; A file the agent made with a shell command looks like any other
    ;; that appeared, and is left as it is; say so rather than nothing.
    (when-let* ((others (cl-set-difference appeared new :test #'equal)))
      (setq notice (format "%d new file(s) here are not committed, since nothing says they are the agent's: %s\n"
                           (length others)
                           (string-join (seq-take others 3) ", "))))
    (when new
      (apply #'genie--git "add" "--" new)
      (setq genie--created (cl-union genie--created new :test #'equal)))
    (setq genie--changed
          (cl-union (genie--changed-since genie--pre) new :test #'equal))
    (list genie--changed genie--created notice)))

(defun genie--commit-now (subject files)
  "Commit FILES of the configuration as \"genie: SUBJECT\", for undo to find.
Return non-nil if there was anything to commit."
  (let ((subject (format "genie: %s" subject)))
    (apply #'genie--git-status "add" "-A" "--" files)
    (unless (apply #'genie--git-p "diff" "--cached" "--quiet" "--" files)
      (apply #'genie--git "commit" "-q" "-m" subject "--" files)
      t)))

(defun genie--pre-ref ()
  "Return the name under which the worktree before HEAD's wish is kept."
  (concat "refs/genie/pre/" (genie--git "rev-parse" "HEAD")))

(defun genie--pre-refs ()
  "Return every kept pre-wish worktree, as the names of their refs."
  (genie--lines "for-each-ref" "--format=%(refname)" "refs/genie/pre"))

(defun genie--prune-pre-refs ()
  "Forget the pre-wish worktrees of commits that are no longer in history."
  (dolist (ref (genie--pre-refs))
    (unless (genie--git-p "merge-base" "--is-ancestor"
                          (file-name-nondirectory ref) "HEAD")
      (genie--git-status "update-ref" "-d" ref))))

(defun genie--restore-worktree ()
  "Put every file the pending change touched back as it was before it."
  (when-let* ((tracked (cl-set-difference genie--changed genie--created
                                          :test #'equal)))
    ;; --worktree only: restoring via checkout would stage the files, and a
    ;; non-clean index later blocks the drop in `genie-undo'.
    (apply #'genie--git "restore" "--source" genie--pre "--worktree"
           "--" tracked))
  (dolist (file genie--created)
    (genie--git "restore" "--staged" "--" file)
    (ignore-errors (delete-file (expand-file-name file (genie--root))))))

(defun genie--undo-plan (subject)
  "Inspect HEAD for undo, optionally requiring journal SUBJECT."
  (let ((head (genie--git "log" "-1" "--format=%s"))
        (sha (genie--git "rev-parse" "HEAD")))
    (unless (string-prefix-p "genie: " head)
      (if subject (user-error "Genie: HEAD is not a genie commit (%s)" head)
        (user-error "Genie: nothing to undo — the session journal is empty and HEAD is not a genie commit")))
    (when (and subject (not (equal head subject)))
      (user-error "Genie: HEAD moved since that wish (now at: %s)" head))
    (let* ((before (genie--pre-ref))
           (saved (genie--git-p "rev-parse" "--verify" "-q" before))
           (rewritten (and (not saved)
                           (cl-remove-if
                            (lambda (ref)
                              (genie--git-p "merge-base" "--is-ancestor"
                                            (file-name-nondirectory ref) "HEAD"))
                            (genie--pre-refs))))
           (files (genie--changed-since "HEAD~" "--no-renames" "HEAD"))
           (overlap (cl-intersection (genie--changed-since "HEAD") files :test #'equal)))
      (unless files (user-error "No changed files in this configuration"))
      (list :sha sha :subject head :before before :rewritten rewritten
            :parent (genie--git "rev-parse" "HEAD~")
            :source (genie--git "rev-parse" (if saved before "HEAD~"))
            :files files :overlap overlap
            :changes (secure-hash 'sha256
                                  (apply #'genie--git "diff" "--no-ext-diff"
                                         "--binary" "HEAD" "--" files))))))

(defun genie--drop-confirmed (plan)
  "Apply the previously confirmed PLAN, refusing stale decisions."
  (unless (equal plan (genie--undo-plan (plist-get plan :subject)))
    (user-error "History or edits changed while waiting.  Review again"))
  (let ((files (plist-get plan :files))
        (parent (plist-get plan :parent)))
    ;; Restore only this commit's paths.  Never reset the entire index.
    (apply #'genie--git "restore" "--source" (plist-get plan :source)
           "--worktree" "--" files)
    (apply #'genie--git "restore" "--source" parent "--staged" "--" files)
    (genie--git "update-ref" "-m" "genie undo" "HEAD" parent (plist-get plan :sha))
    (genie--git-status "update-ref" "-d" (plist-get plan :before))
    (genie--prune-pre-refs)
    files))

(defun genie--history-worker (job)
  "Perform the Git portion of JOB in a separate Emacs."
  (pcase-let ((`(,root ,action ,pre ,changed ,created ,digest ,args) job))
    (let ((genie-config-root root)
          (genie--pre pre) (genie--changed changed) (genie--created created)
          (default-directory root))
      (when (and digest (memq action '(apply restore)))
        (unless (equal digest
                       (secure-hash
                        'sha256
                        (apply #'genie--git "diff" "--no-color" "--no-ext-diff"
                               "--no-textconv" "--relative" pre "--" changed)))
          (user-error "Files changed during review.  Run genie-diff again")))
      (pcase action
        ('snapshot
         (when (genie--git-p "check-ignore" "-q" (car args))
           (user-error "Git ignores the wishes directory"))
         (unless (cadr args)
           (genie--snapshot)
           (list genie--pre genie--pre-untracked)))
        ('detect
         (pcase-let ((`(,genie--pre-untracked ,genie-wish-directory ,genie-manual-file ,touched) args))
           (genie--git-detect touched)))
        ('init
         (unless (genie--git-p "rev-parse" "--is-inside-work-tree")
           (genie--git "init" "-q")
           t))
        ('commit (apply #'genie--commit-now args))
        ('apply
         (apply #'genie--git "commit" "-m" (car args) "--" changed)
         (genie--prune-pre-refs)
         (unless (equal pre "HEAD")
           (genie--git "update-ref" (genie--pre-ref) pre))
         (genie--git "rev-parse" "HEAD"))
        ('restore (genie--restore-worktree) t)
        ('inspect (genie--undo-plan (car args)))
        ('undo (genie--drop-confirmed (car args)))
        (_ (error "Unknown history operation"))))))

(provide 'genie-git)
;;; genie-git.el ends here
