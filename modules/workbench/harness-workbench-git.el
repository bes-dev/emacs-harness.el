;;; harness-workbench-git.el --- Git snapshots and guarded history transactions -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Git snapshots and guarded history transactions.  Loaded by the application entry point.
;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'harness-workbench-extension)

(defvar harness-workbench-config-root)

(defvar harness-workbench--pre nil "Commit capturing the pre-extension worktree (restore point).")
(defvar harness-workbench--pre-untracked nil "Files already untracked before the extension.")
(defvar harness-workbench--changed nil "Files changed by the pending extension.")
(defvar harness-workbench--created nil "Files newly created by the pending extension.")

(defun harness-workbench--root ()
  "Return `harness-workbench-config-root' as an expanded directory name."
  (file-name-as-directory (expand-file-name harness-workbench-config-root)))

(defun harness-workbench--git-status (&rest args)
  "Run git ARGS in the config root; return its exit status and its output."
  (with-temp-buffer
    (let ((default-directory (harness-workbench--root)))
      (cons (apply #'call-process "git" nil t nil args)
            (string-trim (buffer-string))))))

(defun harness-workbench--git (&rest args)
  "Run git ARGS in the config root; return trimmed output, signal on failure."
  (pcase-let ((`(,status . ,output) (apply #'harness-workbench--git-status args)))
    (unless (eql status 0)
      (error "Workbench: git %s failed — %s" (car args) output))
    output))

(defun harness-workbench--git-p (&rest args)
  "Return non-nil when git ARGS, run in the config root, succeeds."
  (eql (car (apply #'harness-workbench--git-status args)) 0))

(defun harness-workbench--lines (&rest args)
  "Return the lines git ARGS prints, run in the config root."
  (split-string (apply #'harness-workbench--git args) "\n" t))

(defun harness-workbench--changed-since (commit &rest more)
  "Return the files that differ from COMMIT, relative to the config root.
MORE is passed to git.  Relative, and only what is under the root: the
configuration may be one directory of a larger repository."
  (apply #'harness-workbench--lines "diff" "--relative" "--name-only" commit more))

(defun harness-workbench--untracked ()
  "Return the list of untracked files in the config root."
  (harness-workbench--lines "ls-files" "--others" "--exclude-standard"))

(defun harness-workbench--own (files reported)
  "Filter new FILES using the extension directory and REPORTED edits.
Leave unrelated new files out of the commit and rollback."
  (let* ((root (harness-workbench--root))
         (extensions (file-relative-name (file-name-as-directory harness-workbench-extension-directory)
                                     root))
         (touched (mapcar #'file-truename reported)))
    (cl-remove-if-not
     (lambda (file)
       (or (string-prefix-p extensions file)
           (and touched
                (member (file-truename (expand-file-name file root)) touched))))
     files)))

(defun harness-workbench--snapshot ()
  "Capture the current worktree as a restore point."
  ;; A file that was copied or touched looks changed to an index that has not
  ;; looked again, and `git stash create' then fails with nothing to say.
  (harness-workbench--git-p "update-index" "-q" "--refresh")
  (let ((stash (harness-workbench--git "stash" "create" "workbench pre-extension")))
    (setq harness-workbench--pre (if (string-empty-p stash) "HEAD" stash)
          harness-workbench--pre-untracked (harness-workbench--untracked)
          harness-workbench--created nil)))

(defun harness-workbench--git-detect (reported)
  "Collect modified paths and REPORTED creations since the snapshot.
Files the agent created are staged, which is what puts them in the diff
and lets the commit name them."
  (let* ((appeared (cl-set-difference (harness-workbench--untracked) harness-workbench--pre-untracked
                                      :test #'equal))
         (new (harness-workbench--own appeared reported)) notice)
    ;; A file the agent made with a shell command looks like any other
    ;; that appeared, and is left as it is; say so rather than nothing.
    (when-let* ((others (cl-set-difference appeared new :test #'equal)))
      (setq notice (format "%d new file(s) here are not committed, since nothing says they are the agent's: %s\n"
                           (length others)
                           (string-join (seq-take others 3) ", "))))
    (when new
      (apply #'harness-workbench--git "add" "--" new)
      (setq harness-workbench--created (cl-union harness-workbench--created new :test #'equal)))
    (setq harness-workbench--changed
          (cl-union (harness-workbench--changed-since harness-workbench--pre) new :test #'equal))
    (list harness-workbench--changed harness-workbench--created notice)))

(defun harness-workbench--commit-now (subject files)
  "Commit FILES of the configuration as \"workbench: SUBJECT\", for undo to find.
Return non-nil if there was anything to commit."
  (let ((subject (format "workbench: %s" subject)))
    (apply #'harness-workbench--git-status "add" "-A" "--" files)
    (unless (apply #'harness-workbench--git-p "diff" "--cached" "--quiet" "--" files)
      (apply #'harness-workbench--git "commit" "-q" "-m" subject "--" files)
      t)))

(defun harness-workbench--pre-ref ()
  "Return the name under which the worktree before HEAD's extension is kept."
  (concat "refs/workbench/pre/" (harness-workbench--git "rev-parse" "HEAD")))

(defun harness-workbench--pre-refs ()
  "Return every kept pre-extension worktree, as the names of their refs."
  (harness-workbench--lines "for-each-ref" "--format=%(refname)" "refs/workbench/pre"))

(defun harness-workbench--prune-pre-refs ()
  "Forget the pre-extension worktrees of commits that are no longer in history."
  (dolist (ref (harness-workbench--pre-refs))
    (unless (harness-workbench--git-p "merge-base" "--is-ancestor"
                          (file-name-nondirectory ref) "HEAD")
      (harness-workbench--git-status "update-ref" "-d" ref))))

(defun harness-workbench--restore-worktree ()
  "Put every file the pending change touched back as it was before it."
  (when-let* ((tracked (cl-set-difference harness-workbench--changed harness-workbench--created
                                          :test #'equal)))
    ;; --worktree only: restoring via checkout would stage the files, and a
    ;; non-clean index later blocks the drop in `harness-workbench-undo'.
    (apply #'harness-workbench--git "restore" "--source" harness-workbench--pre "--worktree"
           "--" tracked))
  (dolist (file harness-workbench--created)
    (harness-workbench--git "restore" "--staged" "--" file)
    (ignore-errors (delete-file (expand-file-name file (harness-workbench--root))))))

(defun harness-workbench--undo-plan (subject)
  "Inspect HEAD for undo, optionally requiring journal SUBJECT."
  (let ((head (harness-workbench--git "log" "-1" "--format=%s"))
        (sha (harness-workbench--git "rev-parse" "HEAD")))
    (unless (string-prefix-p "workbench: " head)
      (if subject (user-error "Workbench: HEAD is not a workbench commit (%s)" head)
        (user-error "Workbench: nothing to undo — the session journal is empty and HEAD is not a workbench commit")))
    (when (and subject (not (equal head subject)))
      (user-error "Workbench: HEAD moved since that extension (now at: %s)" head))
    (let* ((before (harness-workbench--pre-ref))
           (saved (harness-workbench--git-p "rev-parse" "--verify" "-q" before))
           (rewritten (and (not saved)
                           (cl-remove-if
                            (lambda (ref)
                              (harness-workbench--git-p "merge-base" "--is-ancestor"
                                            (file-name-nondirectory ref) "HEAD"))
                            (harness-workbench--pre-refs))))
           (files (harness-workbench--changed-since "HEAD~" "--no-renames" "HEAD"))
           (overlap (cl-intersection (harness-workbench--changed-since "HEAD") files :test #'equal)))
      (unless files (user-error "No changed files in this configuration"))
      (list :sha sha :subject head :before before :rewritten rewritten
            ;; A commit the upstream branch has is not ours alone to delete.
            :published (harness-workbench--git-p "merge-base" "--is-ancestor" "HEAD" "@{upstream}")
            :parent (harness-workbench--git "rev-parse" "HEAD~")
            :source (harness-workbench--git "rev-parse" (if saved before "HEAD~"))
            :files files :overlap overlap
            :changes (secure-hash 'sha256
                                  (apply #'harness-workbench--git "diff" "--no-ext-diff"
                                         "--binary" "HEAD" "--" files))))))

(defun harness-workbench--drop-confirmed (plan)
  "Apply the previously confirmed PLAN, refusing stale decisions."
  (unless (equal plan (harness-workbench--undo-plan (plist-get plan :subject)))
    (user-error "History or edits changed while waiting.  Review again"))
  (let ((files (plist-get plan :files))
        (parent (plist-get plan :parent)))
    ;; Restore only this commit's paths.  Never reset the entire index.
    (if (plist-get plan :published)
        (progn
          (apply #'harness-workbench--git "restore" "--source" parent "--staged" "--worktree" "--" files)
          (apply #'harness-workbench--git "commit" "-q" "-m"
                 (concat "workbench: undo "
                         (string-remove-prefix "workbench: " (plist-get plan :subject)))
                 "--" files))
      (apply #'harness-workbench--git "restore" "--source" (plist-get plan :source)
             "--worktree" "--" files)
      (apply #'harness-workbench--git "restore" "--source" parent "--staged" "--" files)
      (harness-workbench--git "update-ref" "-m" "workbench undo" "HEAD" parent (plist-get plan :sha)))
    (harness-workbench--git-status "update-ref" "-d" (plist-get plan :before))
    (harness-workbench--prune-pre-refs)
    files))

(defun harness-workbench--history-worker (job)
  "Perform the Git portion of JOB in a separate Emacs."
  (pcase-let ((`(,root ,action ,pre ,changed ,created ,digest ,args) job))
    (let ((harness-workbench-config-root root)
          (harness-workbench--pre pre) (harness-workbench--changed changed) (harness-workbench--created created)
          (default-directory root))
      (when (and digest (memq action '(apply restore)))
        (unless (equal digest
                       (secure-hash
                        'sha256
                        (apply #'harness-workbench--git "diff" "--no-color" "--no-ext-diff"
                               "--no-textconv" "--relative" pre "--" changed)))
          (user-error "Files changed during review.  Run harness-workbench-diff again")))
      (pcase action
        ('snapshot
         (when (harness-workbench--git-p "check-ignore" "-q" (car args))
           (user-error "Git ignores the extensions directory"))
         (unless (cadr args)
           (harness-workbench--snapshot)
           (list harness-workbench--pre harness-workbench--pre-untracked)))
        ('detect
         (pcase-let ((`(,harness-workbench--pre-untracked ,harness-workbench-extension-directory ,touched) args))
           (harness-workbench--git-detect touched)))
        ('init
         (unless (harness-workbench--git-p "rev-parse" "--is-inside-work-tree")
           (harness-workbench--git "init" "-q")
           t))
        ('commit (apply #'harness-workbench--commit-now args))
        ('apply
         (apply #'harness-workbench--git "commit" "-m" (car args) "--" changed)
         (harness-workbench--prune-pre-refs)
         (unless (equal pre "HEAD")
           (harness-workbench--git "update-ref" (harness-workbench--pre-ref) pre))
         (harness-workbench--git "rev-parse" "HEAD"))
        ('restore (harness-workbench--restore-worktree) t)
        ('inspect (harness-workbench--undo-plan (car args)))
        ('undo (harness-workbench--drop-confirmed (car args)))
        (_ (error "Unknown history operation"))))))

(provide 'harness-workbench-git)
;;; harness-workbench-git.el ends here
