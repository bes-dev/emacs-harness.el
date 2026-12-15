;;; workbench-git.el --- Git snapshots and guarded history transactions -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: Apache-2.0

;;; Commentary:
;; Git snapshots and guarded history transactions.  Loaded by the application entry point.
;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'workbench-extension)

(defvar workbench-config-root)

(defvar workbench--pre nil "Commit capturing the pre-extension worktree (restore point).")
(defvar workbench--pre-untracked nil "Files already untracked before the extension.")
(defvar workbench--changed nil "Files changed by the pending extension.")
(defvar workbench--created nil "Files newly created by the pending extension.")

(defun workbench--root ()
  "Return `workbench-config-root' as an expanded directory name."
  (file-name-as-directory (expand-file-name workbench-config-root)))

(defun workbench--git-status (&rest args)
  "Run git ARGS in the config root; return its exit status and its output."
  (with-temp-buffer
    (let ((default-directory (workbench--root)))
      (cons (apply #'call-process "git" nil t nil args)
            (string-trim (buffer-string))))))

(defun workbench--git (&rest args)
  "Run git ARGS in the config root; return trimmed output, signal on failure."
  (pcase-let ((`(,status . ,output) (apply #'workbench--git-status args)))
    (unless (eql status 0)
      (error "Workbench: git %s failed — %s" (car args) output))
    output))

(defun workbench--git-p (&rest args)
  "Return non-nil when git ARGS, run in the config root, succeeds."
  (eql (car (apply #'workbench--git-status args)) 0))

(defun workbench--lines (&rest args)
  "Return the lines git ARGS prints, run in the config root."
  (split-string (apply #'workbench--git args) "\n" t))

(defun workbench--changed-since (commit &rest more)
  "Return the files that differ from COMMIT, relative to the config root.
MORE is passed to git.  Relative, and only what is under the root: the
configuration may be one directory of a larger repository."
  (apply #'workbench--lines "diff" "--relative" "--name-only" commit more))

(defun workbench--untracked ()
  "Return the list of untracked files in the config root."
  (workbench--lines "ls-files" "--others" "--exclude-standard"))

(defun workbench--own (files reported)
  "Filter new FILES using the extension directory and REPORTED edits.
Leave unrelated new files out of the commit and rollback."
  (let* ((root (workbench--root))
         (extensions (file-relative-name (file-name-as-directory workbench-extension-directory)
                                     root))
         (touched (mapcar #'file-truename reported)))
    (cl-remove-if-not
     (lambda (file)
       (or (string-prefix-p extensions file)
           (and touched
                (member (file-truename (expand-file-name file root)) touched))))
     files)))

(defun workbench--snapshot ()
  "Capture the current worktree as a restore point."
  ;; A file that was copied or touched looks changed to an index that has not
  ;; looked again, and `git stash create' then fails with nothing to say.
  (workbench--git-p "update-index" "-q" "--refresh")
  (let ((stash (workbench--git "stash" "create" "workbench pre-extension")))
    (setq workbench--pre (if (string-empty-p stash) "HEAD" stash)
          workbench--pre-untracked (workbench--untracked)
          workbench--created nil)))

(defun workbench--git-detect (reported)
  "Collect modified paths and REPORTED creations since the snapshot.
Files the agent created are staged, which is what puts them in the diff
and lets the commit name them."
  (let* ((appeared (cl-set-difference (workbench--untracked) workbench--pre-untracked
                                      :test #'equal))
         (new (workbench--own appeared reported)) notice)
    ;; A file the agent made with a shell command looks like any other
    ;; that appeared, and is left as it is; say so rather than nothing.
    (when-let* ((others (cl-set-difference appeared new :test #'equal)))
      (setq notice (format "%d new file(s) here are not committed, since nothing says they are the agent's: %s\n"
                           (length others)
                           (string-join (seq-take others 3) ", "))))
    (when new
      (apply #'workbench--git "add" "--" new)
      (setq workbench--created (cl-union workbench--created new :test #'equal)))
    (setq workbench--changed
          (cl-union (workbench--changed-since workbench--pre) new :test #'equal))
    (list workbench--changed workbench--created notice)))

(defun workbench--commit-now (subject files)
  "Commit FILES of the configuration as \"workbench: SUBJECT\", for undo to find.
Return non-nil if there was anything to commit."
  (let ((subject (format "workbench: %s" subject)))
    (apply #'workbench--git-status "add" "-A" "--" files)
    (unless (apply #'workbench--git-p "diff" "--cached" "--quiet" "--" files)
      (apply #'workbench--git "commit" "-q" "-m" subject "--" files)
      t)))

(defun workbench--pre-ref ()
  "Return the name under which the worktree before HEAD's extension is kept."
  (concat "refs/workbench/pre/" (workbench--git "rev-parse" "HEAD")))

(defun workbench--pre-refs ()
  "Return every kept pre-extension worktree, as the names of their refs."
  (workbench--lines "for-each-ref" "--format=%(refname)" "refs/workbench/pre"))

(defun workbench--prune-pre-refs ()
  "Forget the pre-extension worktrees of commits that are no longer in history."
  (dolist (ref (workbench--pre-refs))
    (unless (workbench--git-p "merge-base" "--is-ancestor"
                          (file-name-nondirectory ref) "HEAD")
      (workbench--git-status "update-ref" "-d" ref))))

(defun workbench--restore-worktree ()
  "Put every file the pending change touched back as it was before it."
  (when-let* ((tracked (cl-set-difference workbench--changed workbench--created
                                          :test #'equal)))
    ;; --worktree only: restoring via checkout would stage the files, and a
    ;; non-clean index later blocks the drop in `workbench-undo'.
    (apply #'workbench--git "restore" "--source" workbench--pre "--worktree"
           "--" tracked))
  (dolist (file workbench--created)
    (workbench--git "restore" "--staged" "--" file)
    (ignore-errors (delete-file (expand-file-name file (workbench--root))))))

(defun workbench--undo-plan (subject)
  "Inspect HEAD for undo, optionally requiring journal SUBJECT."
  (let ((head (workbench--git "log" "-1" "--format=%s"))
        (sha (workbench--git "rev-parse" "HEAD")))
    (unless (string-prefix-p "workbench: " head)
      (if subject (user-error "Workbench: HEAD is not a workbench commit (%s)" head)
        (user-error "Workbench: nothing to undo — the session journal is empty and HEAD is not a workbench commit")))
    (when (and subject (not (equal head subject)))
      (user-error "Workbench: HEAD moved since that extension (now at: %s)" head))
    (let* ((before (workbench--pre-ref))
           (saved (workbench--git-p "rev-parse" "--verify" "-q" before))
           (rewritten (and (not saved)
                           (cl-remove-if
                            (lambda (ref)
                              (workbench--git-p "merge-base" "--is-ancestor"
                                            (file-name-nondirectory ref) "HEAD"))
                            (workbench--pre-refs))))
           (files (workbench--changed-since "HEAD~" "--no-renames" "HEAD"))
           (overlap (cl-intersection (workbench--changed-since "HEAD") files :test #'equal)))
      (unless files (user-error "No changed files in this configuration"))
      (list :sha sha :subject head :before before :rewritten rewritten
            ;; A commit the upstream branch has is not ours alone to delete.
            :published (workbench--git-p "merge-base" "--is-ancestor" "HEAD" "@{upstream}")
            :parent (workbench--git "rev-parse" "HEAD~")
            :source (workbench--git "rev-parse" (if saved before "HEAD~"))
            :files files :overlap overlap
            :changes (secure-hash 'sha256
                                  (apply #'workbench--git "diff" "--no-ext-diff"
                                         "--binary" "HEAD" "--" files))))))

(defun workbench--drop-confirmed (plan)
  "Apply the previously confirmed PLAN, refusing stale decisions."
  (unless (equal plan (workbench--undo-plan (plist-get plan :subject)))
    (user-error "History or edits changed while waiting.  Review again"))
  (let ((files (plist-get plan :files))
        (parent (plist-get plan :parent)))
    ;; Restore only this commit's paths.  Never reset the entire index.
    (if (plist-get plan :published)
        (progn
          (apply #'workbench--git "restore" "--source" parent "--staged" "--worktree" "--" files)
          (apply #'workbench--git "commit" "-q" "-m"
                 (concat "workbench: undo "
                         (string-remove-prefix "workbench: " (plist-get plan :subject)))
                 "--" files))
      (apply #'workbench--git "restore" "--source" (plist-get plan :source)
             "--worktree" "--" files)
      (apply #'workbench--git "restore" "--source" parent "--staged" "--" files)
      (workbench--git "update-ref" "-m" "workbench undo" "HEAD" parent (plist-get plan :sha)))
    (workbench--git-status "update-ref" "-d" (plist-get plan :before))
    (workbench--prune-pre-refs)
    files))

(defun workbench--history-worker (job)
  "Perform the Git portion of JOB in a separate Emacs."
  (pcase-let ((`(,root ,action ,pre ,changed ,created ,digest ,args) job))
    (let ((workbench-config-root root)
          (workbench--pre pre) (workbench--changed changed) (workbench--created created)
          (default-directory root))
      (when (and digest (memq action '(apply restore)))
        (unless (equal digest
                       (secure-hash
                        'sha256
                        (apply #'workbench--git "diff" "--no-color" "--no-ext-diff"
                               "--no-textconv" "--relative" pre "--" changed)))
          (user-error "Files changed during review.  Run workbench-diff again")))
      (pcase action
        ('snapshot
         (when (workbench--git-p "check-ignore" "-q" (car args))
           (user-error "Git ignores the extensions directory"))
         (unless (cadr args)
           (workbench--snapshot)
           (list workbench--pre workbench--pre-untracked)))
        ('detect
         (pcase-let ((`(,workbench--pre-untracked ,workbench-extension-directory ,touched) args))
           (workbench--git-detect touched)))
        ('init
         (unless (workbench--git-p "rev-parse" "--is-inside-work-tree")
           (workbench--git "init" "-q")
           t))
        ('commit (apply #'workbench--commit-now args))
        ('apply
         (apply #'workbench--git "commit" "-m" (car args) "--" changed)
         (workbench--prune-pre-refs)
         (unless (equal pre "HEAD")
           (workbench--git "update-ref" (workbench--pre-ref) pre))
         (workbench--git "rev-parse" "HEAD"))
        ('restore (workbench--restore-worktree) t)
        ('inspect (workbench--undo-plan (car args)))
        ('undo (workbench--drop-confirmed (car args)))
        (_ (error "Unknown history operation"))))))

(provide 'workbench-git)
;;; workbench-git.el ends here
