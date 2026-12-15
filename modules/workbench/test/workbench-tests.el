;;; workbench-tests.el --- Tests for Workbench with Emacs Harness -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: Apache-2.0

;;; Commentary:

;; ERT suite: the chat buffer (transcript, skills, the list of
;; conversations), extensions that can be taken back, Emacs as the agent's
;; tools, workbench's git pipeline (snapshot / detect / reject / commit /
;; undo), validation, the turn state machine, the dashboard, and the
;; command/quick command pipeline with the unified undo journal.  No network and
;; no real agent needed.

;;; Code:

(require 'ert)
(require 'warnings)
(require 'workbench)

;; The suite counts nothing in the real ledger.
(setq workbench-ledger-directory nil)

;; Whatever must not run in a process filter is put off to the event loop
;; by `emacs-harness-live-when-free'.  A test has no event loop running, so here it
;; happens at once — except where the putting off is what is being tested.
;; No test may start the real agent: whether one is installed is not the
;; suite's business, and its sessions are not the suite's to open.
(advice-add 'emacs-harness-acp--start :override #'ignore)

(defvar workbench-tests--put-off nil "Non-nil to let `emacs-harness-live-when-free' wait.")
(advice-add 'emacs-harness-live-when-free :around
            (lambda (wait function)
              (if workbench-tests--put-off (funcall wait function) (funcall function))))

;;;; Helpers

(defmacro workbench-tests--with-repo (&rest body)
  "Run BODY with `workbench-config-root' bound to a fresh throwaway git repo."
  (declare (indent 0))
  `(let* ((workbench-config-root (make-temp-file "workbench-tests-repo" t))
          (workbench-extension-directory (expand-file-name "workbench.d" workbench-config-root))
          (workbench-extension--all nil) (workbench-extension--on nil) (workbench--cautions nil)
          (workbench--validation nil)
          (warning-suppress-log-types '((workbench)))
          (workbench--changed nil) (workbench--created nil) (workbench--verdict nil)
          (workbench--pre nil) (workbench--pre-untracked nil) (workbench--repairs 0) (workbench--tried nil)
          (workbench--request nil) (emacs-harness-journal nil) (workbench--state 'idle)
          (workbench--outcome nil) (workbench--current-command nil) (workbench--recent nil))
     (unwind-protect
         (progn
           (workbench--git "init" "-q")
           (workbench--git "config" "user.email" "test@test")
           (workbench--git "config" "user.name" "test")
           (make-directory workbench-extension-directory t)
           ,@body)
       (dolist (extension (workbench-extension-list))
         (workbench-extension-off (plist-get extension :name)))
       ;; The chat belongs to this disposable workspace as well.
       (when-let* ((chat (get-buffer workbench-buffer))
                   (dir (buffer-local-value 'emacs-harness-chat--directory chat))
                   ((file-equal-p dir workbench-config-root)))
         (kill-buffer chat))
       (delete-directory workbench-config-root t))))

(defun workbench-tests--write (name content)
  "Write CONTENT to file NAME under the test repo."
  (let ((file (expand-file-name name (workbench--root))))
    (make-directory (file-name-directory file) t)
    (with-temp-file file (insert content))))

(defun workbench-tests--agent-writes (name content)
  "Write CONTENT to file NAME under the test repo, as an editing tool would.
The agent's chat is told, which is how the pipeline knows the file is
the agent's to commit and to take back."
  (workbench-tests--write name content)
  (with-current-buffer (workbench--buffer)
    (push (expand-file-name name (workbench--root)) emacs-harness-chat--touched)))

(defun workbench-tests--read (name)
  "Return the content of file NAME under the test repo."
  (with-temp-buffer
    (insert-file-contents (expand-file-name name (workbench--root)))
    (buffer-string)))

;;;; workbench-chat: the buffer

(defmacro workbench-tests--with-chat (&rest body)
  "Run BODY in a fresh chat buffer about a throwaway directory."
  (declare (indent 0))
  `(let* ((directory (make-temp-file "workbench-tests-chat" t))
          (chat (workbench-chat-open directory :name " *workbench-tests-chat*")))
     (unwind-protect
         (with-current-buffer chat ,@body)
       (kill-buffer chat)
       (delete-directory directory t))))







(ert-deftest workbench-chat-a-turn-carries-what-was-attached ()
  "What `emacs-harness-ask' attached goes with the next message, once."
  (workbench-tests--with-chat
    (let (sent)
      (cl-letf (((symbol-function 'emacs-harness-acp-prompt)
                 (lambda (_session blocks) (setq sent blocks))))
        (push (cons "init.el:1-2" '(:type "resource" :resource (:text "x")))
              emacs-harness-chat--attached)
        (emacs-harness-chat-submit (current-buffer) "explain this")
        (should (equal (mapcar (lambda (block) (plist-get block :type)) sent)
                       '("resource" "text")))
        (should-not emacs-harness-chat--attached)
        (should (string-match-p "\nexplain this\n\n📎 init.el:1-2" (buffer-string)))
        ;; a second message while that one runs is refused, not queued
        (should-error (emacs-harness-chat-submit (current-buffer) "and this")
                      :type 'user-error)))))








;;;; workbench: git pipeline

;;;; workbench: git pipeline

(ert-deftest workbench-git-snapshot-and-detect ()
  "Snapshot baselines and change detection, including created files."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench-tests--write "b.el" "(setq b 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (workbench-tests--write "b.el" "(setq b 2)\n") ; user WIP before the extension
    (workbench--snapshot)
    (should (equal (workbench--changed-since "HEAD" workbench--pre) '("b.el")))
    (workbench-tests--write "a.el" "(setq a 2)\n")
    (workbench-tests--write "b.el" "(setq b 3)\n")
    (workbench-tests--agent-writes "c.el" "(setq c 1)\n")
    (workbench--detect-changes)
    (should (equal (sort (copy-sequence workbench--changed) #'string<)
                   '("a.el" "b.el" "c.el")))
    (should (equal workbench--created '("c.el")))))

(ert-deftest workbench-snapshot-survives-a-staged-leftover ()
  "A file left staged by an interrupted review must not break the snapshot.
Created files are staged outright — the intent-to-add entries of older
workbenchs were what `git stash create' refused to merge."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (workbench-tests--write "WORKBENCH.md" "# leftover manual\n")
    (workbench--git "add" "--" "WORKBENCH.md")         ; what a lost review leaves
    (workbench--snapshot)                          ; must not signal
    (workbench-tests--agent-writes "b.el" "(setq b 1)\n")
    (workbench--detect-changes)
    (should (member "b.el" workbench--changed))
    (should (equal (workbench-tests--read "WORKBENCH.md") "# leftover manual\n"))))

(ert-deftest workbench-git-reject-restores ()
  "Reject restores the pre-extension worktree but keeps the user's own WIP."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench-tests--write "b.el" "(setq b 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (workbench-tests--write "b.el" "(setq b 2)\n") ; user WIP
    (workbench--snapshot)
    (workbench-tests--write "a.el" "(setq a 2)\n")
    (workbench-tests--write "b.el" "(setq b 3)\n")
    (workbench-tests--agent-writes "c.el" "(setq c 1)\n")
    (workbench--detect-changes)
    (setq workbench--state 'reviewing)
    (workbench-reject)
    (should (equal (workbench-tests--read "a.el") "(setq a 1)\n"))
    (should (equal (workbench-tests--read "b.el") "(setq b 2)\n"))
    (should-not (file-exists-p (expand-file-name "c.el" (workbench--root))))
    (should-not workbench--changed)
    (should (eq workbench--state 'idle))))

(ert-deftest workbench-git-commit-and-undo ()
  "Apply commits only touched files; undo confirms, then drops the commit.
The commit leaves history entirely, its created files leave the
worktree, and unrelated uncommitted work survives untouched."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench-tests--write "b.el" "(setq b 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (workbench-tests--write "b.el" "(setq b 2)\n") ; user WIP, must survive
    (workbench--snapshot)
    (workbench-tests--write "a.el" "(setq a 5)\n")
    (workbench-tests--agent-writes "d.el" "(setq d 1)\n")
    (workbench--detect-changes)
    (setq workbench--request "make a five")
    (apply #'workbench--git "commit" "-m" (format "workbench: %s" workbench--request)
           "--" workbench--changed)
    (workbench--reset)
    (should (string-prefix-p "workbench: make a five"
                             (workbench--git "log" "-1" "--format=%s")))
    (should (member "b.el" (split-string
                            (workbench--git "diff" "--name-only" "HEAD") "\n" t)))
    ;; undo asks first; declining leaves the commit alone
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) nil)))
      (should-error (workbench-undo) :type 'user-error))
    (should (string-prefix-p "workbench: " (workbench--git "log" "-1" "--format=%s")))
    (cl-letf (((symbol-function 'workbench--refresh) #'ignore)
              ((symbol-function 'y-or-n-p) (lambda (_) t)))
      (workbench-undo))
    (should (equal (workbench-tests--read "a.el") "(setq a 1)\n"))
    (should-not (file-exists-p (expand-file-name "d.el" (workbench--root))))
    (should (equal (workbench-tests--read "b.el") "(setq b 2)\n"))
    ;; the commit is gone from history, not reverted on top of it
    (should (equal (workbench--git "log" "--format=%s") "base"))))

(ert-deftest workbench-reload-covers-init-el ()
  "Reload evaluates changed modules first, then init.el itself."
  (workbench-tests--with-repo
    (workbench-tests--write "mod.el" "(setq workbench-tests--mod-loaded t)\n")
    (workbench-tests--write
     "init.el"
     "(setq workbench-tests--init-saw-mod (bound-and-true-p workbench-tests--mod-loaded))\n")
    (setq workbench-tests--mod-loaded nil workbench-tests--init-saw-mod nil)
    (workbench--refresh '("mod.el" "init.el" "WORKBENCH.md"))
    (should (bound-and-true-p workbench-tests--mod-loaded))
    (should (bound-and-true-p workbench-tests--init-saw-mod)))) ; init ran last

(ert-deftest workbench-reload-failure-offers-restart ()
  "A file that fails to load falls back to the restart offer, not a crash."
  (workbench-tests--with-repo
    (workbench-tests--write "boom.el" "(error \"broken module\")\n")
    (let (asked)
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (prompt) (setq asked prompt) nil)))
        (workbench--refresh '("boom.el")))
      (should (string-match-p "boom\\.el" asked)))))

(ert-deftest workbench-undo-warns-only-about-overlapping-edits ()
  "The drop prompt names later edits to the extension's files, and only those."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench-tests--write "b.el" "(setq b 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (workbench-tests--write "a.el" "(setq a 5)\n")
    (workbench--git "commit" "-qm" "workbench: five" "--" "a.el")
    ;; unrelated WIP must not be mentioned…
    (workbench-tests--write "b.el" "(setq b 99)\n")
    (let (prompt)
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (p) (setq prompt p) nil)))
        (should-error (workbench--undo-extension nil) :type 'user-error))
      (should-not (string-match-p "b\\.el" prompt))
      ;; …but a later edit to the extension's own file must be
      (workbench-tests--write "a.el" "(setq a 7)\n")
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (p) (setq prompt p) nil)))
        (should-error (workbench--undo-extension nil) :type 'user-error))
      (should (string-match-p "a\\.el" prompt)))
    ;; declining changed nothing
    (should (equal (workbench-tests--read "b.el") "(setq b 99)\n"))
    (should (string-prefix-p "workbench: " (workbench--git "log" "-1" "--format=%s")))))

(ert-deftest workbench-undo-refuses-foreign-head ()
  "Undo refuses when HEAD is not a workbench commit."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (should-error (workbench-undo) :type 'user-error)))

;;;; workbench: validation and state machine

(ert-deftest workbench-parens-check ()
  "The parens validator accepts balanced files and pinpoints broken ones."
  (workbench-tests--with-repo
    (workbench-tests--write "ok.el" "(defun f () 1)\n")
    (workbench-tests--write "bad.el" "(defun f ( () 1)\n")
    (cl-flet ((check (&rest names)
                (workbench-validate--parens
                 (mapcar (lambda (name) (expand-file-name name (workbench--root)))
                         names))))
      (should (car (check "ok.el")))
      (let ((verdict (check "ok.el" "bad.el")))
        (should-not (car verdict))
        (should (string-match-p "bad\\.el" (cdr verdict)))))))

(ert-deftest workbench-state-blocks-new-turns ()
  "Turns cannot start while one is thinking or validating."
  (dolist (state '(thinking validating))
    (let ((workbench--state state))
      (should-error (workbench--submit "x") :type 'user-error)))
  (let ((workbench--state 'thinking))
    (should-error (workbench--require-ready) :type 'user-error)))

(ert-deftest workbench-state-guards-review-commands ()
  "Apply and reject demand the reviewing state; undo demands idle."
  (let ((workbench--state 'thinking) (workbench--changed '("a.el")))
    (should-error (workbench-apply) :type 'user-error)
    (should-error (workbench-reject) :type 'user-error)
    (should-error (workbench-undo) :type 'user-error)))



(ert-deftest workbench-finish-turn-ignores-late-events ()
  "A finish outside the thinking state must not re-run the pipeline."
  (let ((workbench--state 'idle))
    (cl-letf (((symbol-function 'workbench--detect-changes)
               (lambda () (error "Pipeline ran twice"))))
      (workbench--finish-turn))))                   ; no error means it was ignored

;;;; workbench: the confirmation dial

(ert-deftest workbench-confirm-dial ()
  "`workbench--confirm-p' reads the dial."
  (let ((workbench-confirm '(extension risky-code undo)))
    (should (workbench--confirm-p 'extension))
    (should (workbench--confirm-p 'undo)))
  (let ((workbench-confirm '(risky-code)))
    (should-not (workbench--confirm-p 'extension))
    (should (workbench--confirm-p 'risky-code)))
  (let ((workbench-confirm nil))
    (should-not (workbench--confirm-p 'risky-code))))

(ert-deftest workbench-instant-extension-skips-the-review ()
  "Without `extension' confirmation a validated change applies straight away."
  (let ((workbench-confirm nil) (workbench--state 'thinking)
        (workbench--changed '("a.el")) applied shown)
    (cl-letf (((symbol-function 'workbench--detect-changes) #'ignore)
              ((symbol-function 'workbench--validate)
               (lambda () (workbench--judged '(t . "ok"))))
              ((symbol-function 'workbench-apply) (lambda () (setq applied t)))
              ((symbol-function 'workbench--show-diff) (lambda () (setq shown t))))
      (workbench--finish-turn))
    (should applied)
    (should-not shown)))

(defmacro workbench-tests--failing-turn (&rest body)
  "Run an extension turn whose validation fails, with the outcomes recorded.
BODY sees `applied', `shown', `repaired' and `gave-up'."
  (declare (indent 0))
  `(let ((workbench--state 'thinking)
         (workbench--changed '("a.el")) applied shown repaired gave-up)
     (cl-letf (((symbol-function 'workbench--detect-changes) #'ignore)
               ((symbol-function 'workbench--validate)
                (lambda () (workbench--judged '(nil . "void-function foo"))))
               ((symbol-function 'workbench-apply) (lambda () (setq applied t)))
               ((symbol-function 'workbench--show-diff) (lambda () (setq shown t)))
               ((symbol-function 'workbench--repair)
                (lambda (_) (setq repaired t)))
               ((symbol-function 'workbench--give-up)
                (lambda (_) (setq gave-up t))))
       (workbench--finish-turn))
     ,@body))

(ert-deftest workbench-failed-validation-goes-back-to-the-agent ()
  "A broken change is handed back for repair before anyone is bothered."
  (dolist (confirm '(nil (extension)))            ; in both flows
    (let ((workbench-confirm confirm) (workbench-repair-attempts 2) (workbench--repairs 0))
      (workbench-tests--failing-turn
        (should repaired)
        (should-not (or applied shown gave-up))
        (should (= workbench--repairs 0))))))    ; the stub did not count a try

(ert-deftest workbench-exhausted-repairs-undo-quietly-in-the-instant-flow ()
  "Out of attempts, a beginner gets the change undone — not a diff to judge."
  (let ((workbench-confirm nil) (workbench-repair-attempts 2) (workbench--repairs 2))
    (workbench-tests--failing-turn
      (should gave-up)
      (should-not (or applied shown repaired)))))

(ert-deftest workbench-exhausted-repairs-review-when-asked ()
  "Out of attempts, someone who reviews diffs is shown one."
  (let ((workbench-confirm '(extension)) (workbench-repair-attempts 2) (workbench--repairs 2))
    (workbench-tests--failing-turn
      (should shown)
      (should-not (or applied gave-up repaired))
      (should (= workbench--repairs 0)))))       ; the counter is cleared for next time

(ert-deftest workbench-give-up-restores-the-worktree ()
  "Giving up undoes the change: files restored, created ones deleted."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (workbench--snapshot)
    (workbench-tests--write "a.el" "(setq a (broken\n")
    (workbench-tests--agent-writes "new.el" "(setq new 1)\n")
    (workbench--detect-changes)
    (setq workbench--request "break everything" workbench--repairs 2)
    (cl-letf (((symbol-function 'display-buffer) #'ignore))
      (workbench--give-up '(nil . "end-of-file")))
    (should (equal (workbench-tests--read "a.el") "(setq a 1)\n"))
    (should-not (file-exists-p (expand-file-name "new.el" (workbench--root))))
    (should-not workbench--changed)
    (should (eq workbench--state 'idle))
    (should (= workbench--repairs 0))
    ;; nothing was committed, and the index is clean for the next extension
    (should (equal (workbench--git "log" "--format=%s") "base"))
    (should (equal (workbench--git "status" "--porcelain") ""))))


(ert-deftest workbench-repair-turn-stays-out-of-the-commit-message ()
  "A repair turn does not append itself to the extension used as commit message."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (let ((workbench--state 'idle) (workbench--changed nil) (workbench--request nil)
          (workbench--repairs 0) sent)
      (cl-letf (((symbol-function 'emacs-harness-acp-prompt)
                 (lambda (_session blocks)
                   (setq sent (plist-get (car (last blocks)) :text)))))
        (unwind-protect
            (progn
              (workbench--submit "add a keybinding")
              (should (equal workbench--request "add a keybinding"))
              (should (eq workbench--state 'thinking))
              ;; the turn ends with a change pending, which fails to load
              (with-current-buffer (workbench--buffer) (setq emacs-harness-chat--busy nil))
              (setq workbench--changed '("a.el"))
              (workbench--set-state 'reviewing)
              (workbench--repair '(nil . "void-function foo"))
              (should (equal workbench--request "add a keybinding")) ; unchanged
              (should (string-match-p "void-function foo" sent))
              (should (= workbench--repairs 1)))
          (kill-buffer (workbench--buffer))
          (workbench--set-state 'idle))))))

(ert-deftest workbench-a-turn-typed-into-the-chat-is-an-extension-too ()
  "RET in the config chat opens the same pipeline `M-x workbench' does."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (cl-letf (((symbol-function 'emacs-harness-acp-prompt) #'ignore))
      (unwind-protect
          (with-current-buffer (workbench--buffer)
            (goto-char (point-max))
            (insert "bind C-c f")
            (emacs-harness-chat-send)
            (should (equal workbench--request "bind C-c f"))
            (should (eq workbench--state 'thinking))
            (should workbench--pre))
        (kill-buffer (workbench--buffer))
        (workbench--set-state 'idle)))))

(ert-deftest workbench-a-turn-that-did-not-finish-is-held-not-applied ()
  "Stopped mid-edit, what the agent left is neither committed nor discarded."
  (dolist (stop '("cancelled" "max_turn_requests" failed exited))
    (let ((workbench-confirm nil) (workbench--state 'thinking)
          (workbench--changed '("a.el")) (workbench--verdict '(t . "stale")) touched)
      (cl-letf (((symbol-function 'workbench--detect-changes) #'ignore)
                ((symbol-function 'workbench--validate)
                 (lambda () (setq touched 'validated)))
                ((symbol-function 'workbench-apply) (lambda () (setq touched 'applied)))
                ((symbol-function 'workbench--restore-worktree)
                 (lambda () (setq touched 'restored))))
        (workbench--finish-turn stop))
      (should-not touched)
      (should (eq workbench--state 'reviewing))
      (should-not workbench--verdict))))

(ert-deftest workbench-instant-undo-skips-the-prompt ()
  "Without `undo' confirmation the commit is dropped without asking…"
  (workbench-tests--with-repo
    (let ((workbench-confirm nil) asked)
      (workbench-tests--write "a.el" "(setq a 1)\n")
      (workbench--git "add" "-A")
      (workbench--git "commit" "-qm" "base")
      (workbench-tests--write "a.el" "(setq a 5)\n")
      (workbench--git "commit" "-qm" "workbench: five" "--" "a.el")
      (cl-letf (((symbol-function 'workbench--refresh) #'ignore)
                ((symbol-function 'y-or-n-p) (lambda (_) (setq asked t) nil)))
        ;; with nothing journaled this session, which commit is meant is a
        ;; guess, and a guess is asked about whatever the dial says
        (should-error (workbench--undo-extension nil) :type 'user-error)
        (should asked)
        (setq asked nil)
        (workbench--undo-extension "workbench: five"))
      (should-not asked)
      (should (equal (workbench--git "log" "--format=%s") "base"))
      ;; …unless the user's own later edits would go with it
      (workbench-tests--write "a.el" "(setq a 9)\n")
      (workbench--git "commit" "-qm" "workbench: nine" "--" "a.el")
      (workbench-tests--write "a.el" "(setq a 10)\n")   ; later edit of your own
      (cl-letf (((symbol-function 'workbench--refresh) #'ignore)
                ((symbol-function 'y-or-n-p) (lambda (_) (setq asked t) nil)))
        (should-error (workbench--undo-extension nil) :type 'user-error))
      (should asked))))

(ert-deftest workbench-instant-risky-code-reports-instead-of-asking ()
  "Without the gate risky code is evaluated, but the call is still named."
  (let ((workbench-confirm nil) (workbench--current-command nil) (workbench--quick-target nil)
        said)
    (cl-letf (((symbol-function 'yes-or-no-p)
               (lambda (_) (error "Must not ask")))
              ((symbol-function 'message)
               (lambda (fmt &rest args) (push (apply #'format fmt args) said))))
      (workbench--store-command
       "(defun workbench-cmd/risky () (interactive) (shell-command \"ls\"))"))
    (should (eq (car workbench--current-command) 'workbench-cmd/risky))
    (should (cl-some (lambda (s) (string-match-p "shell-command" s)) said))))

;;;; workbench: maintainer charter

(ert-deftest workbench-charter-covers-maintainer-duties ()
  "The system prompt carries the charter: the forms, the extension file, the rules."
  (workbench-tests--with-repo
    (let ((prompt (workbench--context-prompt)))
      (dolist (duty '("An answer" "An act" "An extension file" "workbench-extension"
                      "cannot be taken back" "one thread" "thin bootstrap"
                      "docstring" "ask before applying"))
        (should (string-match-p duty prompt))))))

(ert-deftest workbench-manual-lists-recorded-effects ()
  "The manual is what the enabled extensions recorded, and nothing else."
  (workbench-tests--with-repo
    (should-error (workbench-manual) :type 'user-error)
    (workbench-extension manual-probe "Keep context around point."
      (workbench-set 'scroll-margin 3))
    (cl-letf (((symbol-function 'emacs-harness-ui-preview)
               (lambda (_title body)
                 (should (string-match-p "manual-probe\nKeep context around point.\n  set scroll-margin to 3" body)))))
      (workbench-manual))
    ;; Every Harness agent is offered the same text as a tool.
    (let ((tool (cl-find "capabilities" emacs-harness-tools :test #'equal
                         :key (lambda (tool) (plist-get tool :name))))
          said)
      (cl-letf (((symbol-function 'run-at-time)
                 (lambda (_time _repeat function &rest args) (apply function args))))
        (funcall (plist-get tool :call) nil (lambda (text &optional _failed) (setq said text))))
      (should (string-search "set scroll-margin to 3" said)))))

;;;; workbench: commands

(ert-deftest workbench-extract-elisp ()
  "Code extraction handles fenced blocks and bare code."
  (should (equal (workbench--extract-elisp "text\n```elisp\n(+ 1 2)\n```\ntail")
                 "(+ 1 2)\n"))
  (should (equal (workbench--extract-elisp "(+ 1 2)") "(+ 1 2)")))

(ert-deftest workbench-eval-command ()
  "Command evaluation returns the interactive command, or errors clearly."
  (should (eq (workbench--eval-command
               "(defun workbench-cmd/test-noop () (interactive) 42)")
              'workbench-cmd/test-noop))
  (should-error (workbench--eval-command "(setq workbench-tests--nothing 1)")))

(ert-deftest workbench-risky-code-gate ()
  "Generated code calling risky functions is screened; declining discards it."
  (should (equal (emacs-harness-live-mentions
                  "(defun f () (interactive) (shell-command \"ls\"))"
                  emacs-harness-risky-functions)
                 '(shell-command)))
  (should-not (emacs-harness-live-mentions "(defun f () (interactive) (upcase 1))"
                               emacs-harness-risky-functions))
  (let ((workbench--current-command 'sentinel) )
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) nil))
              ((symbol-function 'display-buffer) #'ignore))
      (workbench--store-command
       "(defun workbench-cmd/evil () (interactive) (delete-file \"x\"))"))
    (should (eq workbench--current-command 'sentinel))        ; nothing armed
    (should-not (fboundp 'workbench-cmd/evil))))  ; nothing evaluated

(defvar workbench-tests--generation nil "Handlers of the generation under test.")

(defmacro workbench-tests--generation (&rest body)
  "Run BODY with the command agent replaced by a recording of what it is asked.
`workbench-tests--generated' then answers as the agent would."
  (declare (indent 0))
  `(let ((workbench--command-agent nil) (workbench--command-session nil)
         (workbench-tests--generation nil))
     (cl-letf (((symbol-function 'emacs-harness-acp-open)
                (lambda (agent _directory &rest handlers)
                  (setq workbench-tests--generation (cons agent handlers))
                  'session))
               ((symbol-function 'emacs-harness-acp-prompt) #'ignore)
               ((symbol-function 'emacs-harness-acp-close) #'ignore)
               ((symbol-function 'workbench--emit) #'ignore))
       ,@body)))

(defun workbench-tests--command-argv ()
  "Return the part of the command agent's argv that strips it of tools."
  (let ((argv (emacs-harness-acp-agent-command (car workbench-tests--generation))))
    (cl-subseq (member "--tools" argv) 0 2)))

(defun workbench-tests--generated (answer)
  "Deliver ANSWER as the command agent's whole reply, and end its turn."
  (funcall (plist-get (cdr workbench-tests--generation) :on-text) answer)
  (funcall (plist-get (cdr workbench-tests--generation) :on-done) "end_turn"))




;;;; workbench: unified undo journal

(ert-deftest workbench-undo-run-effect ()
  "A journaled run is undone by `workbench-undo' in the buffer it edited."
  (let ((emacs-harness-journal nil) (workbench--state 'idle))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "hello\nworld\n")
      (undo-boundary)
      (emacs-harness-live-call
       'test (lambda () (interactive) (upcase-region (point-min) (point-max))))
      (should (equal (buffer-string) "HELLO\nWORLD\n"))
      (should (eq (caar emacs-harness-journal) 'run))
      (workbench-undo)
      (should (equal (buffer-string) "hello\nworld\n"))
      (should-not emacs-harness-journal))))

(ert-deftest workbench-undo-run-survives-truncated-history ()
  "GC dropping the pre-run tail must not strand the journal entry.
When nothing changed since the run, its groups are the list head and
are undone whole even though the recorded tail is gone."
  (let ((emacs-harness-journal nil) (workbench--state 'idle))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "aged history\n")
      (undo-boundary)
      (emacs-harness-live-call
       'test (lambda () (interactive) (upcase-region (point-min) (point-max))))
      (should (equal (buffer-string) "AGED HISTORY\n"))
      ;; emulate truncate_undo_list: cut the tail in place, head cons intact
      (pcase-let ((`(run ,_ ,pre ,_ ,_) (car emacs-harness-journal)))
        (let ((cons buffer-undo-list))
          (while (not (eq (cdr cons) pre)) (setq cons (cdr cons)))
          (setcdr cons nil)))
      (workbench-undo)
      (should (equal (buffer-string) "aged history\n"))
      (should-not emacs-harness-journal))))

(ert-deftest workbench-undo-run-tolerates-rebuilt-history ()
  "A rebuilt undo list (buffer revert) drops the entry with a message.
The effect is gone with the revert; undo must not error or strand it."
  (let ((emacs-harness-journal nil) (workbench--state 'idle))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "x\n")
      (undo-boundary)
      (emacs-harness-live-call
       'test (lambda () (interactive) (upcase-region (point-min) (point-max))))
      (setq buffer-undo-list '(nil))    ; what a revert leaves behind
      (workbench-undo)                      ; no error, entry consumed
      (should-not emacs-harness-journal))))

(ert-deftest workbench-undo-empty-journal-message ()
  "With an empty journal and a foreign HEAD, undo explains itself."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (let ((err (should-error (workbench-undo) :type 'user-error)))
      (should (string-match-p "journal is empty" (cadr err))))))

(ert-deftest workbench-journal-skips-effectless-runs ()
  "A run that edits nothing leaves no journal entry."
  (let ((emacs-harness-journal nil))
    (with-temp-buffer
      (buffer-enable-undo)
      (emacs-harness-live-call 'noop (lambda () (interactive) 'noop))
      (should-not emacs-harness-journal))))

(ert-deftest workbench-quick-command-pipeline ()
  "A quick command turn executes immediately on the captured region and is undoable."
  (let ((workbench--current-command nil)
        (workbench--state 'idle) (workbench--changed nil) (emacs-harness-journal nil))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "alpha\nbeta\n")
      (undo-boundary)
      (setq workbench--quick-target
            (list :buffer (current-buffer) :point (point-marker)
                  :region (cons (copy-marker (point-min))
                                (copy-marker (point-max)))))
      (workbench-tests--generation
        (workbench--generate "upcase it" "quick command: upcase it")
        (workbench-tests--generated
         (concat "```elisp\n"
                 "(defun workbench-cmd/upcase-it (beg end)\n"
                 "  \"Upcase the region.\"\n"
                 "  (interactive \"r\")\n"
                 "  (upcase-region beg end))\n"
                 "```")))
      (should (equal (buffer-string) "ALPHA\nBETA\n"))
      (should (eq (car workbench--current-command) 'workbench-cmd/upcase-it))
      (should (eq (caar emacs-harness-journal) 'run))
      (should (eq workbench--state 'idle))
      (workbench-undo)
      (should (equal (buffer-string) "alpha\nbeta\n")))))

;;;; workbench-extension: extensions that can be taken back

(defvar workbench-tests--map (make-sparse-keymap) "A keymap for extensions to bind in.")
(defvar workbench-tests--hook nil "A hook for extensions to add to.")
(defvar workbench-tests--list '(a) "A list for extensions to add to.")
(defvar workbench-tests--option 1 "An option for extensions to set.")
(defvar workbench-tests--effect nil "What a bare effect did.")
(define-minor-mode workbench-tests-mode "A mode for extensions to switch." :global t)
(defun workbench-tests--advice (&rest _) "An advice for extensions to add." nil)
(defun workbench-tests--advised () "A function for extensions to advise." nil)

(defmacro workbench-tests--with-extensions (&rest body)
  "Run BODY with no extensions defined and a throwaway directory to keep them in."
  (declare (indent 0))
  `(let ((workbench-extension--all nil)
         (workbench-extension-directory (make-temp-file "workbench-tests-extensions" t))
         (warning-suppress-log-types '((workbench))))
     (unwind-protect (progn ,@body)
       (dolist (extension (workbench-extension-list))
         (workbench-extension-off (plist-get extension :name)))
       (delete-directory workbench-extension-directory t))))

(defun workbench-tests--state ()
  "Return everything the test extensions may have changed."
  (list (lookup-key workbench-tests--map (kbd "C-c d")) workbench-tests--option
        (and (memq #'ignore workbench-tests--hook) t) workbench-tests-mode
        workbench-tests--list
        (and (advice-member-p #'workbench-tests--advice 'workbench-tests--advised) t)
        workbench-tests--effect))

(ert-deftest workbench-extension-every-effect-is-taken-back ()
  "Switching an extension off puts each thing it changed back as it was."
  (workbench-tests--with-extensions
    (define-key workbench-tests--map (kbd "C-c d") #'ignore)
    (let ((before (workbench-tests--state)) timer)
      (workbench-extension everything
        "Change one of everything."
        (workbench-key workbench-tests--map "C-c d" #'forward-char)
        (workbench-set 'workbench-tests--option 5)
        (workbench-hook 'workbench-tests--hook #'ignore)
        (workbench-enable 'workbench-tests-mode)
        (workbench-add 'workbench-tests--list 'b)
        (workbench-advice 'workbench-tests--advised :before #'workbench-tests--advice)
        (setq timer (workbench-timer (run-at-time 3600 nil #'ignore)))
        (workbench-effect "a flag" (lambda () (setq workbench-tests--effect t))
                      (lambda () (setq workbench-tests--effect nil))))
      (should (equal (workbench-tests--state)
                     '(forward-char 5 t t (b a) t t)))
      (should (memq timer timer-list))
      (should (equal (plist-get (car (workbench-extension-list)) :state) 'on))
      (should (member "key C-c d runs forward-char"
                      (plist-get (car (workbench-extension-list)) :effects)))
      (workbench-extension-off 'everything)
      (should (equal (workbench-tests--state) before))
      (should-not (memq timer timer-list))
      (should-not (plist-get (car (workbench-extension-list)) :effects))
      ;; on again, then defined anew: the old definition's changes go first
      (workbench-extension-on 'everything)
      (should (= workbench-tests--option 5))
      (workbench-extension everything "Only the option now."
        (workbench-set 'workbench-tests--option 9))
      (should (equal (workbench-tests--state)
                     (cons (car before) (cons 9 (cddr before)))))
      (should (= (length (workbench-extension-list)) 1)))))

(ert-deftest workbench-extension-one-that-signals-is-switched-off-whole ()
  "An extension that fails halfway leaves nothing of itself, and says why."
  (workbench-tests--with-extensions
    (workbench-extension halfway "Fail after the first change."
      (workbench-set 'workbench-tests--option 5)
      (error "No such thing"))
    (should (= workbench-tests--option 1))
    (let ((extension (car (workbench-extension-list))))
      (should (eq (plist-get extension :state) 'broken))
      (should (equal (plist-get extension :error) "No such thing")))
    ;; and an effect has nowhere to be remembered outside an extension
    (should-error (workbench-set 'workbench-tests--option 5))
    ;; a mode named by its library says what was probably meant
    (workbench-extension misnamed "x" (workbench-enable 'workbench-tests))
    (should (string-match-p "did you mean .workbench-tests-mode"
                            (plist-get (cadr (workbench-extension-list)) :error)))))

(ert-deftest workbench-extension-a-deferred-part-waits-and-respects-off ()
  "What waits for a library runs when it loads, unless the extension is off by then."
  (workbench-tests--with-extensions
    (let ((soon (intern (format "workbench-tests-soon-%d" (random 100000))))
          (late (intern (format "workbench-tests-late-%d" (random 100000)))))
      (workbench-extension patient "Wait for two libraries."
        (workbench-after 'subr-x (workbench-add 'workbench-tests--list 'now))
        (workbench-after soon (workbench-set 'workbench-tests--option 5))
        (workbench-after late (workbench-add 'workbench-tests--list 'never)))
      (should (memq 'now workbench-tests--list)) ; already loaded: at once
      (should (= workbench-tests--option 1))
      (provide soon)
      (should (= workbench-tests--option 5))
      (workbench-extension-off 'patient)
      (should (= workbench-tests--option 1))     ; the deferred part is undone too
      (provide late)
      (should-not (memq 'never workbench-tests--list)))))

(ert-deftest workbench-extension-files-load-on-their-own-and-kept-off-stays-off ()
  "A directory of extensions starts whatever one file does; off is remembered."
  (workbench-tests--with-extensions
    (cl-flet ((write (name content)
                (with-temp-file (expand-file-name name workbench-extension-directory)
                  (insert content))))
      (write "a-broken.el" "(workbench-extension broken-file \"x\" (workbench-set")
      (write "b-good.el"
             "(workbench-extension good \"Set the option.\" (workbench-set 'workbench-tests--option 5))")
      (write "c-quiet.el"
             "(workbench-extension quiet \"Add to the list.\" (workbench-add 'workbench-tests--list 'q))"))
    (workbench-extension-load)
    (should (= workbench-tests--option 5))
    (should (memq 'q workbench-tests--list))
    (workbench-extension-keep 'quiet nil)
    (should-not (memq 'q workbench-tests--list))
    (should (equal (workbench-extension-disabled) '(quiet)))
    ;; a new session: the same files, the same choice
    (workbench-extension-off 'good)
    (setq workbench-extension--all nil)
    (workbench-extension-load)
    (should (= workbench-tests--option 5))
    (should-not (memq 'q workbench-tests--list))
    (should (eq (plist-get (cadr (workbench-extension-list)) :state) 'off))
    (workbench-extension-keep 'quiet t)
    (should (memq 'q workbench-tests--list))
    (should-not (workbench-extension-disabled))))

(ert-deftest workbench-extension-a-mode-hook-holds-for-what-is-already-open ()
  "An extension on a mode's hook reaches the open buffers, and leaves them again."
  (workbench-tests--with-extensions
    (let ((code (generate-new-buffer "workbench-tests.el"))
          (text (generate-new-buffer "workbench-tests.txt")))
      (unwind-protect
          (progn
            (with-current-buffer code (delay-mode-hooks (emacs-lisp-mode)))
            (with-current-buffer text (delay-mode-hooks (text-mode)))
            (workbench-extension numbers "Number the lines of programs."
              (workbench-hook 'prog-mode-hook #'display-line-numbers-mode))
            (should (buffer-local-value 'display-line-numbers-mode code))
            (should-not (buffer-local-value 'display-line-numbers-mode text))
            (workbench-extension-off 'numbers)
            (should-not (buffer-local-value 'display-line-numbers-mode code))
            (should-not (memq #'display-line-numbers-mode prog-mode-hook)))
        (kill-buffer code)
        (kill-buffer text)))))

;;;; workbench-pipeline: an extension file is accepted only if it can be taken back

(ert-deftest workbench-refresh-follows-the-extension-files ()
  "An extension file that changed is live at once; one that is gone is taken back."
  (workbench-tests--with-repo
    (workbench-tests--write
     "workbench.d/five.el"
     "(workbench-extension five \"Five.\" (workbench-set 'workbench-tests--option 5))\n")
    (workbench--refresh '("workbench.d/five.el"))
    (should (= workbench-tests--option 5))
    (workbench-tests--write
     "workbench.d/five.el"
     "(workbench-extension five \"Seven now.\" (workbench-set 'workbench-tests--option 7))\n")
    (workbench--refresh '("workbench.d/five.el"))
    (should (= workbench-tests--option 7))
    (delete-file (expand-file-name "workbench.d/five.el" (workbench--root)))
    (workbench--refresh '("workbench.d/five.el"))
    (should (= workbench-tests--option 1))
    (should-not (workbench-extension-list))))

;;;; workbench-dashboard

(ert-deftest workbench-dashboard-switches-an-extension-off-as-a-commit-undo-takes-back ()
  "Off in the dashboard is off now, kept, committed — and undone like an extension."
  (workbench-tests--with-repo
    (workbench-tests--write
     "workbench.d/five.el"
     "(workbench-extension five \"Five.\" (workbench-set 'workbench-tests--option 5))\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-q" "-m" "workbench: five")
    (workbench--refresh '("workbench.d/five.el"))
    (save-window-excursion
      (workbench-dashboard)
      (set-buffer "*Workbench*")
      (workbench-tests--card 'five)
      (should (string-search "● five\n     Five." (buffer-string)))
      (workbench-dashboard-toggle)
      (should (= workbench-tests--option 1))
      (should (equal (workbench-dashboard--id) 'five))
      (should (string-search "○ five · off" (buffer-string)))
      (kill-buffer))
    (should (equal (workbench--git "log" "-1" "--format=%s") "workbench: switch five off"))
    (should (equal (workbench-extension-disabled) '(five)))
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
      (workbench-undo))
    (should (= workbench-tests--option 5))
    (should-not (workbench-extension-disabled))
    (workbench-extension-off 'five)))

;;;; emacs-harness-tools and workbench-live: Emacs as the agent's tools

(ert-deftest workbench-tools-ask-the-running-emacs ()
  "The asking tools answer from this session, and say so when there is nothing."
  (should (string-match-p "forward-char is a command"
                          (emacs-harness-tools--describe '(:symbol "forward-char"))))
  (should (string-match-p "workbench-tests--option is a variable.*\nValue: 1"
                          (emacs-harness-tools--describe '(:symbol "workbench-tests--option"))))
  (should (string-match-p "apropos"
                          (emacs-harness-tools--describe '(:symbol "workbench-tests-no-such"))))
  (should (string-match-p "command workbench-dashboard — "
                          (emacs-harness-tools--apropos '(:pattern "^workbench-dashboard$"))))
  (should (string-match-p "(defun emacs-harness-tools--clip"
                          (emacs-harness-tools--source '(:symbol "emacs-harness-tools--clip"))))
  (should (<= (length (emacs-harness-tools--clip (make-string 9000 ?x))) 6010)))

(ert-deftest workbench-tools-eval-acts-where-the-extension-was-made ()
  "Code runs in the buffer asked from, on its region, and undo takes it back."
  (let ((emacs-harness-journal nil) (workbench--state 'idle) (workbench-confirm nil))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "hello world")
      (undo-boundary)
      (set-mark 1) (goto-char 6) (activate-mark)
      (let ((transient-mark-mode t)) (emacs-harness-live-remember-place))
      (deactivate-mark)
      (let ((target (current-buffer)))
        (with-temp-buffer             ; the agent's call arrives elsewhere
          (should (string-match-p
                   "=> \"HELLO\"\n(ran in buffer"
                   (emacs-harness-tools--eval
                    '(:code "(upcase-region (region-beginning) (region-end))
(buffer-substring (region-beginning) (region-end))"))))
          (should (equal (with-current-buffer target (buffer-string))
                         "HELLO world"))))
      (should (eq (caar emacs-harness-journal) 'run))
      (workbench-undo)
      (should (equal (buffer-string) "hello world")))))

(ert-deftest workbench-tools-eval-is-screened-and-never-runs-in-the-filter ()
  "Risky code a person declines is not run; a tool call only schedules."
  (let ((workbench-confirm '(risky-code)) (emacs-harness-live--place nil))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) nil)))
      (should-error (emacs-harness-tools--eval '(:code "(delete-file \"/nope\")")))))
  (let ((emacs-harness-live--place (emacs-harness-live-place))
        (tool (cl-find "eval" emacs-harness-tools :test #'equal
                       :key (lambda (tool) (plist-get tool :name))))
        scheduled said)
    (cl-letf ((workbench-tests--put-off t)
              (emacs-harness-live--waiting nil) (emacs-harness-live--timer nil)
              ((symbol-function 'run-at-time)
               (lambda (_time _repeat function &rest args)
                 (push (lambda () (apply function args)) scheduled))))
      (funcall (plist-get tool :call) '(:code "(+ 1 2)")
               (lambda (text &optional failed) (setq said (list text failed))))
      (should-not said)                 ; nothing ran on the caller's stack
      (let ((emacs-harness-live--place nil)) (funcall (car scheduled))))
    (should (string-match-p "=> 3" (car said)))
    (should-not (cadr said))))

;;;; workbench: one way in

(ert-deftest workbench-an-extension-says-where-it-was-made ()
  "The extension carries the buffer and the region; the commit keeps only the extension."
  (workbench-tests--with-repo
    (let (sent)
      (cl-letf (((symbol-function 'emacs-harness-chat-submit)
                 (lambda (_buffer text shown)
                   (setq sent (append sent (list text shown)))))
                ((symbol-function 'emacs-harness-chat-attach)
                 (lambda (_buffer label _block) (push label sent))))
        (unwind-protect
            (with-temp-buffer
              (insert "some text")
              (set-mark 1) (goto-char 5)
              (let ((transient-mark-mode t) (mark-active t))
                (workbench "make this louder"))
              (should (eq (plist-get emacs-harness-live--place :buffer) (current-buffer)))
              (should (plist-get emacs-harness-live--place :region)))
          (workbench--cleanup)))
      (should (string-match-p "1-1\\'" (car sent)))   ; the region went along
      (should (string-match-p "\\`make this louder\n\n\\[Asked from the buffer"
                              (cadr sent)))
      (should (equal (caddr sent) "make this louder")))))

(ert-deftest workbench-setup-adds-only-what-is-missing ()
  "Setup has init.el load the extensions and applies the keys, once."
  (workbench-tests--with-repo
    (workbench-tests--write "init.el" ";;; mine\n(setq my-thing 1)\n")
    (let ((bound (lookup-key global-map (kbd "C-c g"))))
      (unwind-protect
          (progn
            ;; an extension with nowhere to be kept would be gone at restart
            (delete-directory workbench-extension-directory t)
            (should-error (workbench--turn-starting "an extension") :type 'user-error)
            (workbench-setup)
            (should (string-match-p
                     "(setq my-thing 1)\n\n;; Extensions applied.*\n(setq workbench-extension-directory\n.*\n(require 'workbench-extension)\n(workbench-extension-load)\n\\'"
                     (workbench-tests--read "init.el")))
            (should (eq (lookup-key global-map (kbd "C-c g")) 'workbench-command-map))
            (should (equal (workbench--git "log" "-1" "--format=%s") "workbench: setup"))
            (workbench-setup)
            (should (equal (workbench--git "rev-list" "--count" "HEAD") "1"))
            ;; and panic takes even that back, for the session
            (cl-letf (((symbol-function 'workbench--cleanup) #'ignore))
              (workbench-panic))
            (should (equal (lookup-key global-map (kbd "C-c g")) bound)))
        (define-key global-map (kbd "C-c g") bound)))))



;;;; What the review of 0.16 found, each as the test that would have caught it

(ert-deftest workbench-extension-two-on-one-thing-come-off-in-either-order ()
  "Two extensions on one key and one option leave what was there, whichever goes first."
  (dolist (first '(early late))
    (workbench-tests--with-extensions
      (define-key workbench-tests--map (kbd "C-c d") nil)
      (workbench-extension early "First." (workbench-key workbench-tests--map "C-c d" #'forward-char)
        (workbench-set 'workbench-tests--option 80))
      (workbench-extension late "Second." (workbench-key workbench-tests--map "C-c d" #'backward-char)
        (workbench-set 'workbench-tests--option 100))
      (workbench-extension-off first)
      ;; the one still on is what holds
      (should (eq (lookup-key workbench-tests--map (kbd "C-c d"))
                  (if (eq first 'early) #'backward-char #'forward-char)))
      (should (= workbench-tests--option (if (eq first 'early) 100 80)))
      (workbench-extension-off (if (eq first 'early) 'late 'early))
      (should-not (lookup-key workbench-tests--map (kbd "C-c d")))
      (should (= workbench-tests--option 1)))))

(ert-deftest workbench-extension-a-deferred-part-does-not-outlive-its-extension ()
  "Redefined or forgotten, an extension's deferred part stays out when the library loads."
  (workbench-tests--with-extensions
    (let ((feature (intern (format "workbench-tests-late-%d" (random 100000))))
          (file (expand-file-name "gone.el" workbench-extension-directory)))
      (workbench-extension redefined "Once." (workbench-after feature (workbench-add 'workbench-tests--list 'old)))
      (workbench-extension redefined "Again." (workbench-after feature (workbench-add 'workbench-tests--list 'new)))
      (with-temp-file file
        (insert (format "(workbench-extension gone \"x\" (workbench-after '%s (workbench-add 'workbench-tests--list 'gone)))" feature)))
      (workbench-extension-load-file file)
      (workbench-extension-forget-file file)
      (provide feature)
      (should (memq 'new workbench-tests--list))
      (should-not (memq 'old workbench-tests--list))
      (should-not (memq 'gone workbench-tests--list)))))

(ert-deftest workbench-extension-a-change-that-signals-halfway-is-still-taken-back ()
  "The way back is noted before the change is made."
  (workbench-tests--with-extensions
    (workbench-extension half "Fail inside one effect."
      (workbench-effect "a flag, then a failure"
                    (lambda () (setq workbench-tests--effect t) (error "Halfway"))
                    (lambda () (setq workbench-tests--effect nil))))
    (should-not workbench-tests--effect)
    (should (eq (plist-get (car (workbench-extension-list)) :state) 'broken))))

(ert-deftest workbench-extension-a-mode-hook-lets-go-of-buffers-opened-since ()
  "Off, an extension leaves the buffers it reached — and no others."
  (workbench-tests--with-extensions
    (let ((mine (generate-new-buffer "workbench-tests-mine.el"))
          later)
      (unwind-protect
          (progn
            (with-current-buffer mine
              (delay-mode-hooks (emacs-lisp-mode))
              (display-line-numbers-mode 1)) ; on before the extension: not its
            (workbench-extension numbers "Number the lines of programs."
              (workbench-hook 'prog-mode-hook #'display-line-numbers-mode))
            (setq later (generate-new-buffer "workbench-tests-later.el"))
            (with-current-buffer later (emacs-lisp-mode))
            (should (buffer-local-value 'display-line-numbers-mode later))
            (workbench-extension-off 'numbers)
            (should-not (buffer-local-value 'display-line-numbers-mode later))
            (should (buffer-local-value 'display-line-numbers-mode mine)))
        (kill-buffer mine)
        (when later (kill-buffer later))))))

(ert-deftest workbench-extension-a-damaged-off-file-and-a-symlinked-path-do-no-harm ()
  "A list of extensions kept off that is not a list keeps nothing off."
  (workbench-tests--with-extensions
    (with-temp-file (workbench-extension-off-file) (insert "<<<<<<< HEAD\n(a)\n"))
    (should-not (workbench-extension-disabled))
    (workbench-extension fine "Still on." (workbench-set 'workbench-tests--option 5))
    (should (= workbench-tests--option 5))
    ;; and an extension is forgotten by the file it is, however that is spelled
    (let* ((file (expand-file-name "linked.el" workbench-extension-directory))
           (link (make-temp-file "workbench-tests-link")))
      (with-temp-file file
        (insert "(workbench-extension linked \"x\" (workbench-add 'workbench-tests--list 'linked))"))
      (delete-file link)
      (make-symbolic-link workbench-extension-directory link)
      (unwind-protect
          (progn
            (workbench-extension-load-file (expand-file-name "linked.el" link))
            (should (memq 'linked workbench-tests--list))
            (workbench-extension-forget-file file)
            (should-not (memq 'linked workbench-tests--list)))
        (delete-file link)))))

(ert-deftest workbench-lint-reads-an-extension-file-for-what-has-no-way-back ()
  "Anything changed where it stands is named; what is only defined is not."
  (cl-flet ((problems (form) (workbench-validate--at-top form)))
    ;; at the top level, only definitions
    (dolist (form '((add-hook 'a #'b) (load-theme 'x t) (setq a 1) (push 1 a)
                    (vertico-mode 1) (when t (global-set-key "a" #'b))))
      (should (problems form)))
    (dolist (form '((defun f () (add-hook 'a #'b nil t) (setq x 1))
                    (defvar v 1) (require 'cl-lib)
                    (use-package magit :ensure t :defer t)))
      (should-not (problems form)))
    (should (string-match-p ":bind"
                            (car (problems '(use-package magit :ensure t
                                              :bind ("C-x g" . magit))))))
    ;; inside an extension, at any depth
    (dolist (body '(((setq a 1))
                    ((dolist (h hooks) (add-hook h #'f)))
                    ((mapc (lambda (k) k) keys) (cond (x (define-key m "a" #'b))))
                    ((workbench-after 'org (and x (advice-add 'f :around #'g))))
                    ((foo-mode 1)) ((foo-mode))))
      (should (problems `(workbench-extension w "d" ,@body))))
    (dolist (body '(((workbench-key global-map "C-c d" #'f)
                     (workbench-timer (run-at-time 1 nil #'f)))
                    ((let ((n 0)) (setq n (1+ n)) (workbench-set 'x n)))
                    ((dolist (h hooks) (workbench-hook h #'f)))
                    ((when (foo-mode) (workbench-set 'x 1)))
                    ((workbench-effect "x" (lambda () (setq a 1)) (lambda () (setq a 0))))))
      (should-not (problems `(workbench-extension w "d" ,@body))))))



(ert-deftest workbench-validate-refuses-what-waits-for-the-package-it-would-load ()
  "A theme or a mode deferred until its own freshly installed package loads never comes."
  (let ((file (make-temp-file "workbench-extension" nil ".el" "\
(use-package doom-themes :ensure t :defer t)
(use-package doom-modeline :ensure t :defer t)
(use-package markdown-mode :ensure t :defer t)
(workbench-extension dark
  \"Dark.\"
  (workbench-after 'doom-themes
    (workbench-effect \"theme\" (lambda () (load-theme 'doom-molokai t)) #'ignore))
  (workbench-after 'doom-modeline (workbench-enable 'doom-modeline-mode))
  (workbench-after 'markdown-mode
    (workbench-key markdown-mode-map \"<f6>\" #'ignore))
  (workbench-after 'org (workbench-enable 'org-indent-mode)))")))
    (unwind-protect
        (let ((why (workbench-validate-reversible file)))
          (should (= (length why) 2))
          (should (string-match-p "doom-themes.*the theme" (car why)))
          (should (string-match-p "doom-modeline-mode" (cadr why))))
      (delete-file file))))

(ert-deftest workbench-packages-a-half-unpacked-package-is-installed-again ()
  "A package whose install was interrupted is reinstalled; a whole one is left alone."
  (require 'workbench-packages)
  (let* ((package-user-dir (make-temp-file "workbench-elpa" t))
         (whole (expand-file-name "whole-1.0" package-user-dir))
         (broken (expand-file-name "broken-1.0" package-user-dir))
         (package-alist
          (list (list 'whole (package-desc-create :name 'whole :version '(1 0)
                                                  :dir whole))
                (list 'broken (package-desc-create :name 'broken :version '(1 0)
                                                   :dir broken))))
         again)
    (unwind-protect
        (cl-letf (((symbol-function 'package-reinstall)
                   (lambda (name) (push name again))))
          (make-directory whole) (make-directory broken)
          (write-region "" nil (expand-file-name "whole-autoloads.el" whole))
          (write-region "" nil (expand-file-name "broken.el" broken))
          (workbench-packages-mend-broken)
          (should (equal again '(broken))))
      (delete-directory package-user-dir t))))

(ert-deftest workbench-tools-look-says-what-each-window-shows ()
  "The agent is told which windows there are, what they show and which is selected."
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (rename-buffer "workbench-look-a" t)
      (insert "alpha text")
      (switch-to-buffer (current-buffer))
      (let ((other (split-window)))
        (with-temp-buffer
          (rename-buffer "workbench-look-b" t)
          (insert "beta text")
          (set-window-buffer other (current-buffer))
          (let ((seen (emacs-harness-tools--look nil)))
            (should (string-match-p "\\[1\\] (selected) workbench-look-a" seen))
            (should (string-match-p "alpha text" seen))
            (should (string-match-p "\\[2\\] workbench-look-b" seen))
            (should (string-match-p "beta text" seen))))))))







(ert-deftest workbench-a-library-a-new-package-replaces-is-loaded-again ()
  "What was loaded from elsewhere is loaded from the package that now has it."
  (let* ((old (make-temp-file "workbench-tests-old" t))
         (package-user-dir (make-temp-file "workbench-tests-elpa" t))
         (new (expand-file-name "shadowed-1.0" package-user-dir))
         (load-path (list old)))
    (unwind-protect
        (progn
          (make-directory new)
          (dolist (version `((,old . 1) (,new . 2)))
            (with-temp-file (expand-file-name "workbench-tests-shadowed.el" (car version))
              (insert (format "(defun workbench-tests-shadowed () %d)\n\
(provide 'workbench-tests-shadowed)\n" (cdr version)))))
          (require 'workbench-tests-shadowed)
          (push new load-path)
          (workbench-packages-reload-shadowed)
          (should (= (workbench-tests-shadowed) 2)))
      (setq features (delq 'workbench-tests-shadowed features))
      (fmakunbound 'workbench-tests-shadowed)
      (delete-directory old t)
      (delete-directory package-user-dir t))))

(ert-deftest workbench-an-extension-can-be-made-in-a-configuration-that-was-copied ()
  "A tracked file with a new date and the same text does not stop the snapshot."
  (workbench-tests--with-repo
    (workbench-tests--write "init.el" ";; nothing yet\n")
    (workbench--git "add" "init.el")
    (workbench--git "commit" "-qm" "a configuration")
    (set-file-times (expand-file-name "init.el" (workbench--root)) (time-add nil 3600))
    (workbench--snapshot)
    (should (equal workbench--pre "HEAD"))))

(ert-deftest workbench-validation-refuses-a-package-that-was-not-installed ()
  "`use-package' only warns when an install fails; the start is not clean."
  (should (equal (workbench-validate--refusal
                  "Loading init.el...\nError (use-package): Failed to install \
doom-themes: Package ‘doom-themes’ is unavailable\n")
                 "Failed to install doom-themes: Package ‘doom-themes’ is unavailable"))
  (should-not (workbench-validate--refusal "Loading init.el...\nPackage refresh done")))

(ert-deftest workbench-validation-refuses-an-extension-with-no-way-back ()
  "The refusal reaches the agent as a verdict, before anything is loaded."
  (workbench-tests--with-repo
    (workbench-tests--write "workbench.d/slow.el"
                        "(add-hook 'post-command-hook #'ignore)\n")
    (workbench-tests--write "mod.el" "(add-hook 'x #'ignore)\n")
    (let ((workbench--changed '("workbench.d/slow.el" "mod.el")) verdict)
      (cl-letf (((symbol-function 'workbench--judged) (lambda (it) (setq verdict it))))
        (workbench--validate))
      (should-not (car verdict))
      (should (string-match-p "`add-hook' at the top level" (cdr verdict)))
      ;; outside the extensions nothing is asked of old code — but a hook that
      ;; runs on every key is named wherever it is
      (should (equal workbench--cautions '(post-command-hook))))))

(ert-deftest workbench-batch-validation-is-this-emacs-and-fails-an-extension-that-would-not-start ()
  "The other Emacs is told where the configuration lives; an extension that signals fails it."
  (workbench-tests--with-repo
    (let ((user-emacs-directory (workbench--root)))
      (should (equal (cadr (workbench-validate--like-here))
                     `(setq user-emacs-directory ,(workbench--root))))
      (workbench-tests--write "early-init.el" "(setq workbench-tests-early t)\n")
      (should (member `(load ,(expand-file-name "early-init.el" (workbench--root)) nil t)
                      (workbench-validate--like-here)))
      ;; the extensions are found because the directory is, not because init says
      (workbench-tests--write "init.el" "(require 'workbench-extension)\n(workbench-extension-load)\n")
      (workbench-tests--write "workbench.d/bad.el"
                          "(workbench-extension bad \"x\" (error \"Not today\"))\n")
      (let ((workbench--changed '("workbench.d/bad.el")) (workbench-validate 'batch) verdict)
        (setq workbench--state 'validating)
        (cl-letf (((symbol-function 'workbench--judged)
                   (lambda (it) (setq verdict it))))
          (workbench--validate)
          (with-timeout (30 (error "Validation never answered"))
            (while (not verdict) (accept-process-output nil 0.05))))
        (should-not (car verdict))
        (should (string-match-p "Not today" (cdr verdict)))))))

(ert-deftest workbench-validation-finds-what-an-extension-names-that-is-not-there ()
  "An extension that loads but calls a function nobody defined goes back to the agent."
  (workbench-tests--with-repo
    (let ((user-emacs-directory (workbench--root)))
      (workbench-tests--write "init.el" "(require 'workbench-extension)\n(workbench-extension-load)\n")
      (workbench-tests--write
       "workbench.d/wrap.el"
       ";;; -*- lexical-binding: t; -*-
(defun workbench-tests-wrap () (setq-local workbench-tests-nothing t) (workbench-tests-no-such-function 1))
(workbench-extension wrap \"Wrap.\" (workbench-hook 'text-mode-hook #'workbench-tests-wrap))\n")
      (let ((workbench--changed '("workbench.d/wrap.el")) (workbench-validate 'batch) verdict)
        (setq workbench--state 'validating)
        (cl-letf (((symbol-function 'workbench--judged)
                   (lambda (it) (setq verdict it))))
          (workbench--validate)
          (with-timeout (30 (error "Validation never answered"))
            (while (not verdict) (accept-process-output nil 0.05))))
        (should-not (car verdict))
        (should (string-match-p "workbench-tests-no-such-function.*not known to be defined"
                                (cdr verdict)))
        ;; and nothing was left behind by the compiling
        (should-not (file-exists-p (expand-file-name "workbench.d/wrap.elc" (workbench--root))))))))

(ert-deftest workbench-a-verdict-for-a-change-no-longer-pending-is-nobodys ()
  "Quitting while a change is checked stops the check and forgets the change."
  (workbench-tests--with-repo
    (workbench-tests--write "init.el" "(sleep-for 30)\n")
    (let ((workbench--changed '("init.el")) (workbench-validate 'batch) judged)
      (setq workbench--state 'validating)
      (cl-letf (((symbol-function 'workbench--judged) (lambda (_) (setq judged t))))
        (workbench--validate)
        (let ((child (lambda () (cl-find "workbench-validate" (process-list)
                                         :key #'process-name :test #'string-prefix-p))))
          (should (functionp workbench--validation))
          (should (funcall child))
          (workbench--abandon)
          (should-not (funcall child))
          (accept-process-output nil 0.2)))
      (should-not judged)
      (should-not workbench--changed)
      (should (eq workbench--state 'idle)))))

(ert-deftest workbench-only-what-is-the-agents-is-committed-or-deleted ()
  "A file that merely appeared during a turn is not the agent's."
  (workbench-tests--with-repo
    (workbench-tests--write "init.el" ";; base\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (workbench--snapshot)
    (workbench-tests--write "elpa/foo-1.0/foo.el" "(setq workbench-tests-foo t)\n")
    (workbench-tests--write "auto-save-list/.saves-1" "x\n")
    (workbench-tests--write "workbench.d/w.el" "(workbench-extension w \"W.\")\n")
    (workbench-tests--agent-writes "extra.el" "(defvar workbench-tests-extra 1)\n")
    (workbench--detect-changes)
    (should (equal (sort (copy-sequence workbench--changed) #'string<)
                   '("extra.el" "workbench.d/w.el")))
    (setq workbench--state 'reviewing)
    (workbench-reject)
    (should (file-exists-p (expand-file-name "elpa/foo-1.0/foo.el" (workbench--root))))
    (should (file-exists-p (expand-file-name "auto-save-list/.saves-1" (workbench--root))))
    (should-not (file-exists-p (expand-file-name "extra.el" (workbench--root))))))

(ert-deftest workbench-undo-gives-back-the-file-as-it-was-before-the-extension ()
  "What was uncommitted in a file before the extension survives taking the extension back."
  (workbench-tests--with-repo
    (let ((workbench-confirm nil))
      (workbench-tests--write "init.el" ";; base\n")
      (workbench--git "add" "-A")
      (workbench--git "commit" "-qm" "base")
      (workbench-tests--write "init.el" ";; base\n;; mine, not committed\n")
      (workbench--snapshot)
      (workbench-tests--write "init.el" ";; base\n;; mine, not committed\n;; the agent's\n")
      (workbench--detect-changes)
      (setq workbench--request "add a line" workbench--state 'reviewing
            workbench--verdict '(t . "ok"))
      (cl-letf (((symbol-function 'workbench--refresh) #'ignore))
        (workbench-apply)
        (should (equal (workbench--git "log" "-1" "--format=%s") "workbench: add a line"))
        (workbench-undo))
      (should (equal (workbench-tests--read "init.el")
                     ";; base\n;; mine, not committed\n"))
      (should (equal (workbench--git "log" "--format=%s") "base"))
      ;; and nothing is left behind to say there was an extension
      (should (string-empty-p (workbench--git "for-each-ref" "refs/workbench"))))))

(ert-deftest workbench-a-config-in-a-larger-repository-is-told-apart ()
  "The configuration may be one directory of a repository; paths stay its own."
  (let* ((outer (make-temp-file "workbench-tests-outer" t))
         (workbench-config-root (expand-file-name "emacs/" outer))
         (workbench-extension-directory (expand-file-name "workbench.d" workbench-config-root))
         (workbench-extension--all nil) (workbench-extension--on nil) (emacs-harness-journal nil)
         (workbench--changed nil) (workbench--created nil) (workbench--pre nil)
         (workbench--pre-untracked nil) (workbench--state 'idle)
         (warning-suppress-log-types '((workbench)))
         (bound (lookup-key global-map (kbd "C-c g"))))
    (unwind-protect
        (let ((default-directory (file-name-as-directory outer)))
          (make-directory workbench-config-root)
          (call-process "git" nil nil nil "init" "-q")
          (call-process "git" nil nil nil "config" "user.email" "t@t")
          (call-process "git" nil nil nil "config" "user.name" "t")
          (with-temp-file (expand-file-name "emacs/init.el" outer) (insert ";; mine\n"))
          (with-temp-file (expand-file-name "other.txt" outer) (insert "x\n"))
          (call-process "git" nil nil nil "add" "-A")
          (call-process "git" nil nil nil "commit" "-qm" "base")
          (workbench-setup)
          (should-not (file-exists-p (expand-file-name ".git" workbench-config-root)))
          (should (file-exists-p (expand-file-name ".gitignore" workbench-config-root)))
          (with-temp-file (expand-file-name "other.txt" outer) (insert "y\n"))
          (workbench--snapshot)
          (with-temp-file (expand-file-name "init.el" workbench-config-root)
            (insert ";; changed\n"))
          (workbench--detect-changes)
          (should (equal workbench--changed '("init.el"))))
      (dolist (extension (workbench-extension-list)) (workbench-extension-off (plist-get extension :name)))
      (define-key global-map (kbd "C-c g") bound)
      (delete-directory outer t))))

(ert-deftest workbench-an-extension-git-would-ignore-is-refused-at-the-start ()
  "An extension directory git ignores would be written to and never noticed."
  (workbench-tests--with-repo
    (workbench-tests--write ".gitignore" "/*\n!init.el\n")
    (should-error (workbench--turn-starting "an extension") :type 'user-error)))

(ert-deftest workbench-a-turn-that-cannot-be-taken-in-is-not-left-running ()
  "Git refusing at the end of a turn must not leave the turn looking alive."
  (let ((workbench--state 'thinking) (workbench--changed nil) )
    (cl-letf (((symbol-function 'workbench--detect-changes)
               (lambda () (error "Unable to create index.lock"))))
      (workbench--finish-turn "end_turn"))
    ;; over, and what it wrote is still to be looked at, not forgotten
    (should (eq workbench--state 'reviewing))
    (cl-letf (((symbol-function 'workbench--detect-changes) #'ignore))
      (should-error (workbench-diff) :type 'user-error))
    (should (eq workbench--state 'idle))))

(ert-deftest workbench-what-could-slow-emacs-is-shown-before-it-is-applied ()
  "Not mentioned afterwards, and not asked in a way a stray key could answer."
  (let ((workbench-confirm '(risky-code)) (workbench--state 'validating)
        (workbench--cautions '(post-command-hook))
        applied shown)
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) (error "Asked")))
              ((symbol-function 'workbench-apply) (lambda () (setq applied t)))
              ((symbol-function 'workbench--show-diff) (lambda () (setq shown t))))
      (workbench--judged '(t . "ok")))
    (should shown)
    (should-not applied)))


(ert-deftest workbench-tools-leave-the-persons-point-where-it-is ()
  "Code acts where the extension was made; the cursor does not jump under their hands."
  (let ((emacs-harness-journal nil) (workbench-confirm nil))
    (with-temp-buffer
      (insert "hello world")
      (goto-char 3)
      (emacs-harness-live-remember-place)
      (goto-char 9)                     ; they went on typing elsewhere
      (emacs-harness-tools--describe '(:key "C-f"))
      (should (= (point) 9))
      (should (string-match-p "=> 3" (emacs-harness-tools--eval '(:code "(point)"))))
      (should (= (point) 9))
      (should-not mark-active))))

(ert-deftest workbench-a-quick-command-is-run-from-the-event-loop ()
  "What was generated is not evaluated in the filter that delivered it."
  (let ((workbench--current-command nil) (emacs-harness-journal nil)

        (emacs-harness-live--waiting nil) (emacs-harness-live--timer nil)
        (workbench-tests--put-off t) waiting)
    (cl-letf (((symbol-function 'run-at-time)
               (lambda (_time _repeat function &rest args)
                 (push (lambda () (apply function args)) waiting))))
      (workbench-tests--generation
        (workbench--generate "noop" "quick command: noop")
        (workbench-tests--generated "(defun workbench-cmd/late () (interactive) 'run)")
        (should-not workbench--current-command)       ; the filter only scheduled it
        (funcall (car waiting))))
    (should (eq (car workbench--current-command) 'workbench-cmd/late))))





(ert-deftest workbench-dashboard-says-what-is-and-waits-its-turn ()
  "An extension that cannot be switched on is not reported as on; nothing moves mid-change."
  (workbench-tests--with-repo
    (workbench-tests--write "workbench.d/bad.el" "(workbench-extension bad \"Bad.\" (error \"No\"))\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "workbench: bad")
    (workbench--refresh '("workbench.d/bad.el"))
    (save-window-excursion
      (workbench-dashboard)
      (set-buffer "*Workbench*")
      (workbench-tests--card 'bad)
      (should (string-search "✗ bad · failed\n     No" (buffer-string)))
      (let (said)
        (cl-letf (((symbol-function 'message)
                   (lambda (format &rest args) (setq said (apply #'format format args)))))
          (workbench-dashboard-toggle)
          (should (string-match-p "could not be switched on: No" said))
          (workbench-dashboard-toggle)))            ; nothing new to commit: no error
      (setq workbench--state 'reviewing)
      (should-error (workbench-dashboard-toggle) :type 'user-error)
      (kill-buffer))))

(ert-deftest workbench-validation-accepts-an-extension-that-names-its-libraries ()
  "What a library defines is not missing when the extension waits for it or requires it."
  (workbench-tests--with-repo
    (let ((user-emacs-directory (workbench--root)))
      ;; an init that compiles someone else's untidy file is not the extension's fault
      (workbench-tests--write "other.el" "(defun workbench-tests-other () (workbench-tests-nowhere))\n")
      (workbench-tests--write
       "init.el"
       (format "(require 'workbench-extension)\n(require 'bytecomp)
(let ((byte-compile-dest-file-function (lambda (_) %S)))
  (byte-compile-file %S))\n(workbench-extension-load)\n"
               (expand-file-name "other.elc" (workbench--root))
               (expand-file-name "other.el" (workbench--root))))
      (workbench-tests--write
       "workbench.d/org-key.el"
       ";;; -*- lexical-binding: t; -*-
(defun workbench-tests-omit () (interactive) (require 'dired-x) (dired-omit-mode 1))
(workbench-extension org-key \"A key in Org.\"
  (workbench-after 'org
    (workbench-key org-mode-map \"C-c d\" #'org-toggle-checkbox)))\n")
      (let ((workbench--changed '("workbench.d/org-key.el")) (workbench-validate 'batch) verdict
            (before (directory-files temporary-file-directory nil "\\`workbench-validate")))
        (setq workbench--state 'validating)
        (cl-letf (((symbol-function 'workbench--judged)
                   (lambda (it) (setq verdict it))))
          (workbench--validate)
          (with-timeout (60 (error "Validation never answered"))
            (while (not verdict) (accept-process-output nil 0.05))))
        (should (equal verdict '(t . "the config starts cleanly")))
        (should (equal (directory-files temporary-file-directory nil "\\`workbench-validate")
                       before))))))

(ert-deftest workbench-lint-knows-a-definition-and-a-local-when-it-sees-one ()
  "Definitions by any name pass; what is done to something made here passes."
  (cl-flet ((problems (form) (workbench-validate--at-top form "/nowhere/w.el")))
    (dolist (form '((defvar-keymap my-map "a" #'ignore)
                    (transient-define-prefix my-menu () "Menu.")
                    (define-skeleton my-skel "S." nil "x")
                    (easy-menu-define my-menu-var nil "M." '("x"))
                    (put 'my-cmd 'repeat-map 'my-map)
                    (workbench-extension w "d"
                      (let ((map (make-sparse-keymap)))
                        (define-key map "a" #'ignore)
                        (workbench-key global-map "C-c m" map)))
                    (workbench-extension w "d"
                      (when-let* ((value (getenv "X"))) (setq value (upcase value))
                                 (workbench-set 'x value)))))
      (should-not (problems form)))
    (dolist (form '((defalias 'yes-or-no-p 'y-or-n-p)
                    (defun forward-char () nil)
                    (workbench-extension w "d" (mapc (lambda (k) (global-set-key k #'ignore)) keys))
                    (workbench-extension w "d" (funcall #'global-set-key "a" #'ignore))
                    (workbench-extension w "d" (set 'x 1))
                    (workbench-extension w "d" (setf (alist-get 'a some-alist) 1))
                    (workbench-extension w "d" (put 'x 'y 1))
                    (workbench-extension w "d" (set-face-attribute 'default nil :height 120))
                    (workbench-extension w "d" (load "x"))))
      (should (problems form)))))

(ert-deftest workbench-extension-what-is-changed-last-is-taken-back-first ()
  "A deferred part lands after extensions switched on since, and is undone as the latest."
  (workbench-tests--with-extensions
    (let ((feature (intern (format "workbench-tests-order-%d" (random 100000)))))
      (workbench-extension early "Sets it when the library loads."
        (workbench-after feature (workbench-set 'workbench-tests--option 1000)))
      (workbench-extension late "Sets it now." (workbench-set 'workbench-tests--option 2000))
      (provide feature)
      (should (= workbench-tests--option 1000))
      (workbench-extension-off 'late)
      (should (= workbench-tests--option 1000)) ; early is still on, and still holds
      (workbench-extension-off 'early)
      (should (= workbench-tests--option 1)))))

(ert-deftest workbench-tools-eval-may-move-a-cursor-that-is-still-there ()
  "\"Go to the end\" is a fair extension — for someone who has not moved on."
  (let ((emacs-harness-journal nil) (workbench-confirm nil))
    (with-temp-buffer
      (insert "hello world")
      (goto-char 3)
      (emacs-harness-live-remember-place)
      (emacs-harness-tools--eval '(:code "(goto-char (point-max))"))
      (should (= (point) (point-max))))))

(ert-deftest workbench-undo-says-when-it-cannot-give-back-what-was-not-committed ()
  "An extension commit amended since has lost the note of what the files were before."
  (workbench-tests--with-repo
    (let ((workbench-confirm nil) asked)
      (workbench-tests--write "init.el" ";; base\n")
      (workbench--git "add" "-A")
      (workbench--git "commit" "-qm" "base")
      (workbench-tests--write "init.el" ";; base\n;; mine\n")
      (workbench--snapshot)
      (workbench-tests--write "init.el" ";; base\n;; mine\n;; the agent's\n")
      (workbench--detect-changes)
      (setq workbench--request "add a line" workbench--state 'reviewing workbench--verdict '(t . "ok"))
      (cl-letf (((symbol-function 'workbench--refresh) #'ignore)
                ((symbol-function 'y-or-n-p) (lambda (prompt) (setq asked prompt) nil)))
        (workbench-apply)
        (workbench--git "commit" "-q" "--amend" "--no-edit" "--date=2001-01-01T00:00:00")
        (should-error (workbench-undo) :type 'user-error))
      (should (string-match-p "changed after workbench made it" asked))
      (should (equal (workbench-tests--read "init.el") ";; base\n;; mine\n;; the agent's\n")))))

(ert-deftest workbench-keyboard-review-and-empty-dashboard ()
  (with-temp-buffer
    (workbench-dashboard-mode)
    (should (eq (key-binding "N") #'workbench-dashboard-request))
    (should (eq (key-binding "a") #'workbench-apply))
    (should (eq (key-binding "?") #'emacs-harness-ui-choose))
    (should-not (assoc "Forget" (emacs-harness-ui-available)))
    (should (eq (key-binding "n") #'workbench-dashboard-next))
    (should (eq (key-binding (kbd "TAB")) #'workbench-dashboard-fold))
    (let ((inhibit-read-only t))
      (workbench-dashboard--card 'first "first")
      (workbench-dashboard--card "init.el" "init.el")
      (setq workbench-dashboard--rows (nreverse workbench-dashboard--rows)))
    (workbench-tests--card 'first)
    (should (assoc "Toggle" (emacs-harness-ui-available)))
    (workbench-dashboard-next)
    (should-not (assoc "Toggle" (emacs-harness-ui-available)))
    (should (assoc "Adopt as extensions" (emacs-harness-ui-available)))
    (workbench-dashboard-next)
    (should (equal (workbench-dashboard--id) "init.el"))
    (workbench-dashboard-previous)
    (should (equal (workbench-dashboard--id) 'first)))
  (with-temp-buffer
    (workbench-diff-mode)
    (let ((workbench--state 'idle))
      (should-not (assoc "Apply change" (emacs-harness-ui-available)))
      (setq workbench--state 'reviewing)
      (should (assoc "Apply change" (emacs-harness-ui-available)))
      (should (eq (key-binding (kbd "C-n")) #'diff-hunk-next))
      (should (eq (key-binding (kbd "C-c ?")) #'emacs-harness-ui-choose)))))

(ert-deftest workbench-dashboard-rechecks-file-after-confirmation ()
  (workbench-tests--with-repo
    (workbench-tests--write "workbench.d/five.el" "(workbench-extension five \"Five.\" (ignore))\n")
    (workbench--refresh '("workbench.d/five.el"))
    (with-temp-buffer
      (workbench-dashboard-mode)
      (workbench-dashboard--draw)
      (workbench-tests--card 'five)
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (_) (workbench-tests--write "workbench.d/five.el" ";; changed\n") t)))
        (should-error (workbench-dashboard-forget) :type 'user-error))
      (should (equal ";; changed\n" (workbench-tests--read "workbench.d/five.el")))
      (let ((workbench-extension--all nil))
        (should-error (workbench-dashboard--extension) :type 'user-error)))))

(ert-deftest workbench-async-scan-keeps-live-definition-checks ()
  (workbench-tests--with-repo
    (let ((workbench-async-history t) (workbench-validate 'parens)
          (workbench--changed '("workbench.d/example.el")) verdict)
      (workbench-tests--write "workbench.d/example.el" "(defun workbench-tests-owned () 42)\n")
      (cl-letf (((symbol-function 'workbench-tests-owned) (lambda () 'original))
                ((symbol-function 'workbench-validate-heavy)
                 (lambda (_) (ert-fail "File scan on editor thread")))
                ((symbol-function 'workbench--judged) (lambda (value) (setq verdict value))))
        (workbench--validate)
        (should-not verdict)
        (with-timeout (6 (ert-fail "Scan timeout"))
          (while (not verdict) (accept-process-output nil .01)))
        (should-not (car verdict))
        (should (string-match-p "already a function" (cdr verdict)))))))

(ert-deftest workbench-review-retry-never-runs-git-in-editor ()
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "old")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (workbench--snapshot)
    (workbench-tests--write "a.el" "new")
    (let ((workbench-async-history t) (workbench--state 'reviewing) shown)
      (cl-letf (((symbol-function 'workbench--git-status)
                 (lambda (&rest _) (ert-fail "Git ran in the editor")))
                ((symbol-function 'workbench--show-diff) (lambda (&rest _) (setq shown t))))
        (workbench-diff)
        (should-not shown)
        (workbench-tests--settle-history)
        (should shown)
        (should (equal workbench--changed '("a.el")))))))
(ert-deftest workbench-keyboard-review-real-hunks ()
  "Review a real two-hunk change without the completion stealing focus."
  (workbench-tests--with-repo
    (let ((workbench-diff-buffer " *Test keyboard review*")
          (workbench--request "review two changes")
          (workbench--cancel-review nil)
          (origin (selected-window))
          (old (concat "before\n" (apply #'concat (make-list 25 "context\n")) "end\n")))
      (workbench-tests--write "init.el" old)
      (workbench--git "add" "init.el")
      (workbench--git "commit" "-qm" "Initial")
      (setq workbench--pre "HEAD" workbench--state 'reviewing
            workbench--changed '("init.el") workbench--verdict '(t . "Clean"))
      (workbench-tests--write "init.el"
                          (replace-regexp-in-string "end" "new end" (concat "new " old)))
      (unwind-protect
          (progn
            (workbench--show-diff)
            (should workbench--cancel-review)
            (with-timeout (5 (ert-fail "Git never returned"))
              (while workbench--cancel-review (accept-process-output nil .01)))
            (should (eq (selected-window) origin))
            (pop-to-buffer workbench-diff-buffer)
            (should (derived-mode-p 'workbench-diff-mode))
            (let* ((item (car (emacs-harness-review-items)))
                   (key (list (current-buffer) (emacs-harness-review-item-id item))))
              (should (eq 'extension (emacs-harness-review-item-kind item)))
              (should (equal "init.el" (emacs-harness-review-item-detail item)))
              (let ((workbench--state 'idle)) (should-error (emacs-harness-review-resolve key))))
            (execute-kbd-macro "n")
            (let ((first (point)))
              (execute-kbd-macro "n")
              (should (> (point) first))
              (execute-kbd-macro "p")
              (should (= (point) first)))
            (execute-kbd-macro "r")
            (should (eq workbench--state 'idle))
            (should (equal (workbench-tests--read "init.el") old)))
        (workbench--stop-review)
        (when (get-buffer workbench-diff-buffer) (kill-buffer workbench-diff-buffer))))))

(defun workbench-tests--settle-history ()
  "Drive the test event loop until Git has settled or failed."
  (with-timeout (10 (ert-fail "History worker did not settle"))
    (while workbench--history-job (accept-process-output nil .01))))

(ert-deftest workbench-async-history-round-trip ()
  (workbench-tests--with-repo
    (let ((workbench-async-history t) (workbench--history-job nil)
          (workbench--review-signature nil) (workbench--history-error nil)
          (workbench-confirm nil) (workbench--request "review asynchronously"))
      (workbench-tests--write "A.md" "before\n")
      (workbench-tests--write "B.md" "other\n")
      (workbench--git "add" "-A")
      (workbench--git "commit" "-qm" "base")
      (workbench--snapshot)
      (workbench-tests--write "A.md" "after\n")
      (workbench--detect-changes)
      (setq workbench--state 'reviewing workbench--verdict '(t . "pass"))
      (workbench-apply)
      (should (eq workbench--state 'writing))
      (should-error (workbench-apply) :type 'user-error)
      (workbench-tests--settle-history)
      (should-not workbench--history-error)
      (should (eq (caar emacs-harness-journal) 'extension))
      (should (equal "after" (workbench--git "show" "HEAD:A.md")))
      (workbench-tests--write "B.md" "mine\n")
      (workbench--git "add" "B.md")
      (workbench-undo)
      (workbench-tests--settle-history)
      (should-not workbench--history-error)
      (should-not emacs-harness-journal)
      (should (equal "base" (workbench--git "log" "-1" "--format=%s")))
      (should (equal "before\n" (workbench-tests--read "A.md")))
      (should (equal "mine" (workbench--git "show" ":B.md")))
      (workbench-tests--write "A.md" "again\n")
      (setq workbench--state 'reviewing workbench--changed '("A.md") workbench--pre "HEAD")
      (workbench-reject)
      (workbench-tests--settle-history)
      (should-not workbench--history-error)
      (should (equal "before\n" (workbench-tests--read "A.md"))))))

(ert-deftest workbench-async-history-stale-diff-protected ()
  (workbench-tests--with-repo
    (let ((workbench-async-history t) (workbench--history-job nil)
          (workbench--review-signature "not the same") (workbench--history-error nil)
          (workbench--pre "HEAD") (workbench--state 'reviewing) (workbench--changed '("a")))
      (workbench-tests--write "a" "first")
      (workbench--git "add" "-A")
      (workbench--git "commit" "-qm" "original")
      (workbench-tests--write "a" "a later edit")
      (workbench-reject)
      (workbench-tests--settle-history)
      (should (string-match-p "changed during review" workbench--history-error))
      (should (eq workbench--state 'reviewing))
      (should (equal (workbench-tests--read "a") "a later edit")))))

(ert-deftest workbench-async-history-preflight-and-detection ()
  (workbench-tests--with-repo
    (let ((workbench-async-history t) (workbench--history-job nil)
          (workbench--review-signature nil) (workbench--history-error nil)
          (workbench--runtime nil) sent validated)
      (workbench-tests--write "init.el" "baseline\n")
      (workbench--git "add" "-A")
      (workbench--git "commit" "-qm" "base")
      (cl-letf (((symbol-function 'emacs-harness-acp-prompt)
                 (lambda (_ content) (setq sent content)))
                ((symbol-function 'workbench--validate) (lambda () (setq validated t))))
        (let ((chat (workbench--buffer)))
          (emacs-harness-chat-submit chat "preflight")
          (should-not sent)
          (should (eq workbench--state 'writing))
          (workbench-tests--settle-history)
          (should-not workbench--history-error)
          (should sent)
          (should (eq workbench--state 'thinking))
          (workbench-tests--agent-writes "workbench.d/new.el" "example")
          (workbench-tests--write "private.txt" "outside")
          (with-current-buffer chat (emacs-harness-chat--finish-turn "end_turn"))
          (workbench-tests--settle-history)
          (should-not workbench--history-error)
          (should validated)
          (should (equal workbench--changed '("workbench.d/new.el")))
          (should (equal (workbench--untracked) '("private.txt"))))))))

(ert-deftest workbench-async-history-cancel-before-submit ()
  (workbench-tests--with-repo
    (let ((workbench-async-history t) (workbench--history-job nil)
          (workbench--review-signature nil) (workbench--history-error nil) sent)
      (workbench-tests--write "init.el" "before\n")
      (workbench--git "add" "-A")
      (workbench--git "commit" "-qm" "base")
      (cl-letf (((symbol-function 'emacs-harness-acp-prompt)
                 (lambda (&rest _) (setq sent t))))
        (with-current-buffer (workbench--buffer)
          (goto-char (point-max))
          (insert "Preserve me")
          (emacs-harness-chat-send)
          (emacs-harness-chat-abort)
          (workbench-tests--settle-history)
          (should-not sent)
          (should (equal (emacs-harness-chat-input-text) "Preserve me"))
          (should (eq workbench--state 'idle)))))))





(ert-deftest workbench-rejects-extra-forms-before-evaluation ()
  (let ((workbench-tests--option 1))
    (should-error
     (workbench--eval-command
      "(setq workbench-tests--option 3) (defun workbench-cmd/unexpected () (interactive))"))
    (should (= 1 workbench-tests--option))
    (should-not (fboundp 'workbench-cmd/unexpected))
    (should-error (workbench--eval-command "(defun other-command () (interactive))"))
    (should-not (fboundp 'other-command))))

(ert-deftest workbench-cancel-after-reply-revokes-deferred-command ()
  (let ((workbench--current-command nil)
        (workbench--quick-target nil) pending)
    (cl-letf (((symbol-function 'emacs-harness-acp-cancel) #'ignore)
              ((symbol-function 'emacs-harness-live-when-free)
               (lambda (fn) (setq pending fn))))
      (workbench-tests--generation
       (workbench--generate "one" "First")
       (workbench-tests--generated "(defun workbench-cmd/old () (interactive))")
       (workbench-abort)
       (workbench--generate "two" "Second")
       (funcall pending)
       (should-not workbench--current-command)
       (should workbench--command-session)
       (workbench-abort)))))

;;;; The ledger: what needed a model and what no longer does

(ert-deftest workbench-ledger-counts-in-memory-and-writes-when-idle ()
  "Events of one kind about one thing are one archive row with a count."
  (let ((workbench-ledger-directory (make-temp-file "workbench-tests-ledger" t))
        (workbench-ledger--pending nil) (workbench-ledger--timer nil) rows)
    (unwind-protect
        (cl-letf (((symbol-function 'emacs-harness-archive-record)
                   (lambda (_directory event) (push event rows))))
          (workbench-ledger-record 'used "wrap")
          (workbench-ledger-record 'used "wrap")
          (workbench-ledger-record 'request)
          (should (timerp workbench-ledger--timer))
          (should-not rows)
          (workbench-ledger-flush)
          (should-not workbench-ledger--timer)
          (should-not workbench-ledger--pending)
          (should (equal (sort (mapcar (lambda (row)
                                         (list (plist-get row :kind) (plist-get row :text)
                                               (plist-get row :count)))
                                       rows)
                               (lambda (a b) (string< (car a) (car b))))
                         '((request "" 1) (used "wrap" 2))))
          (let ((workbench-ledger-directory nil))
            (workbench-ledger-record 'used "wrap")
            (should-not workbench-ledger--pending)))
      (delete-directory workbench-ledger-directory t))))

(ert-deftest workbench-ledger-report-says-what-needed-no-model ()
  "The report weighs model calls against local runs and names what lies idle."
  (let* ((time (float-time (encode-time '(0 0 12 14 12 2026 nil nil t))))
         (row (lambda (kind count &optional text)
                (list :kind kind :count count :text (or text "") :time time)))
         (report (workbench-ledger--report
                  (list (funcall row 'request 2) (funcall row 'generated 1 "workbench-cmd/a")
                        (funcall row 'rerun 4 "workbench-cmd/a") (funcall row 'used 5 "wrap")
                        (funcall row 'kept 1) (funcall row 'applied 2) (funcall row 'undone 1))
                  '(wrap dark))))
    (should (string-search "With a model     3 · requests 2, generated commands 1, repairs 0" report))
    (should (string-search "Without a model  9 · command reruns 4, extension keys 5" report))
    (should (string-search "asked to keep 1, applied 2, rejected 0, undone 1" report))
    (should (string-search "75% of this work needed no model." report))
    (should (string-search "2026-W51        3      9" report))
    (should (string-search "      5  wrap" report))
    (should (string-search "Keys bound, never used\n  dark" report))
    (should (equal (workbench-ledger--report nil nil) "Nothing recorded yet.\n"))))

(ert-deftest workbench-extension-key-use-is-reported-while-the-binding-stands ()
  "Only the extension's own key counts, and nothing listens once it is off."
  (workbench-tests--with-extensions
    (let* (used (keys (kbd "C-c d"))
           (workbench-extension-used-function (lambda (name) (push name used)))
           (press (lambda (typed command)
                    (cl-letf (((symbol-function 'this-single-command-keys) (lambda () typed)))
                      (let ((this-command command)) (run-hooks 'pre-command-hook))))))
      (workbench-extension keyed
        "Put a command on a key."
        (workbench-key workbench-tests--map "C-c d" #'forward-char))
      (funcall press keys 'forward-char)
      (funcall press (kbd "C-f") 'forward-char)
      (funcall press keys 'backward-char)
      (should (equal used '(keyed)))
      (workbench-extension-off 'keyed)
      (funcall press keys 'forward-char)
      (should (equal used '(keyed)))
      (should (zerop (hash-table-count workbench-extension--bound))))))

(ert-deftest workbench-extension-command-use-is-reported-however-it-is-run ()
  "A command an extension's file defines counts by M-x too, while it is on."
  (workbench-tests--with-repo
    (workbench-tests--write
     "workbench.d/owned.el"
     "(defun workbench-tests-owned () (interactive))
(workbench-extension owned \"Own a command.\" (ignore))\n")
    (workbench--refresh '("workbench.d/owned.el"))
    (let* (used
           (workbench-extension-used-function (lambda (name) (push name used)))
           (run (lambda (command)
                  (let ((this-command command)) (workbench-extension--note-use)))))
      (funcall run 'workbench-tests-owned)
      (funcall run 'forward-char)
      (funcall run 'workbench-tests-owned)
      (should (equal used '(owned owned)))
      (should (eq 'none (gethash 'forward-char workbench-extension--owners)))
      (workbench-extension-off 'owned)
      (funcall run 'workbench-tests-owned)
      (should (equal used '(owned owned))))))

(ert-deftest workbench-keep-command-asks-for-the-latest-one-as-an-extension ()
  "The command a model wrote once goes through the usual request and review."
  (let ((workbench--current-command nil) asked)
    (cl-letf (((symbol-function 'workbench) (lambda (request) (setq asked request))))
      (should-error (workbench-keep-command) :type 'user-error)
      (setq workbench--current-command
            (list 'workbench-cmd/up #'ignore "(defun workbench-cmd/up () (interactive))"))
      (workbench-keep-command)
      (should (string-search "persistent extension" asked))
      (should (string-search "(defun workbench-cmd/up () (interactive))" asked)))))

;;;; The panel: cards that follow a request

(defun workbench-tests--card (id)
  "Move to the card ID of the panel in the current buffer."
  (goto-char (or (car (rassoc id workbench-dashboard--rows)) (error "No card %S" id))))

(defun workbench-tests--panel ()
  "Return the text of a freshly drawn panel, without faces."
  (with-temp-buffer
    (workbench-dashboard-mode)
    (workbench-dashboard--draw)
    (buffer-substring-no-properties (point-min) (point-max))))

(ert-deftest workbench-panel-names-each-stage-with-a-fact ()
  "A request is one card: what was asked, then a fact to check for each stage."
  (workbench-tests--with-repo
    (let ((workbench--request "wrap prose") (workbench--changed '("workbench.d/wrap.el" "init.el"))
          (workbench--command-session nil) (workbench--state 'thinking))
      (should (string-prefix-p "\n In progress\n   wrap prose\n     ● Working   The agent is drafting\n\n ▾ Extensions · none yet\n   Press N and say what Emacs should do.\n"
                               (workbench-tests--panel)))
      (setq workbench--state 'validating)
      (should (string-search "   wrap prose\n     ✓ Drafted   2 files · wrap.el, init.el\n     ● Checking  Starting a clean Emacs…\n"
                             (workbench-tests--panel)))
      (setq workbench--state 'reviewing workbench--verdict '(t . "starts\nclean")
            workbench--cautions '(post-command-hook))
      (should (string-search "\n Needs you\n   wrap prose\n     ✓ Drafted   2 files · wrap.el, init.el\n     ✓ Checked   starts clean\n     ! Caution   post-command-hook can slow every key\n     ● Review    Waiting for your decision\n"
                             (workbench-tests--panel)))
      (setq workbench--tried '("workbench.d/wrap.el") workbench--verdict '(nil . "void-function x")
            workbench--cautions nil)
      (should (string-search "     ✗ Failed    void-function x\n     ● Live      On in this session, not committed\n"
                             (workbench-tests--panel)))
      (setq workbench--state 'idle workbench--outcome '("Applied" . "workbench.d/wrap.el"))
      (should (string-search "\n Last request\n   wrap prose\n     ✓ Applied   workbench.d/wrap.el\n"
                             (workbench-tests--panel)))
      (setq workbench--outcome nil
            workbench--current-command (list 'workbench-cmd/up #'ignore "(defun workbench-cmd/up ())"))
      (should (string-prefix-p "\n Quick command\n   workbench-cmd/up\n     Ready to run again in your buffer\n\n ▾ Extensions"
                               (workbench-tests--panel))))))

(ert-deftest workbench-panel-shows-keys-use-and-what-needs-no-model ()
  "An extension says which keys it gives and how often they were used."
  (workbench-tests--with-repo
    (workbench-extension keyed "Wrap prose softly."
      (workbench-key workbench-tests--map "C-c d" #'forward-char))
    (workbench-extension quiet "Second." (workbench-set 'workbench-tests--option 5))
    (workbench-extension-off 'quiet)
    (with-temp-buffer
      (workbench-dashboard-mode)
      (setq workbench-dashboard--usage '(2 6 ("keyed" . 6)))
      (workbench-dashboard--draw)
      (let ((text (buffer-substring-no-properties (point-min) (point-max))))
        (should (string-search " ▾ Extensions · 1 of 2 on\n" text))
        (should (string-search "   ● keyed · C-c d · used 6×\n     Wrap prose softly.\n" text))
        (should (string-search "   ○ quiet · off\n     Second.\n" text))
        (should (string-search "\n Without a model\n   [######--] 6/8 actions\n" text)))
      (workbench-tests--card 'keyed)
      (should (string-search "t off" (workbench-dashboard--keys)))
      (workbench-tests--card 'quiet)
      (should (string-search "t on" (workbench-dashboard--keys)))
      (workbench-tests--card '(usage))
      (cl-letf (((symbol-function 'workbench-usage) (lambda () (interactive) 'report)))
        (should (eq (workbench-dashboard-visit) 'report))))))

(ert-deftest workbench-panel-cards-predict-the-verb ()
  "RET, SPC and t act on the card at point, and the hints lead with the decision."
  (workbench-tests--with-repo
    (let ((workbench--request "wrap prose") (workbench--changed '("workbench.d/wrap.el"))
          (workbench--verdict '(t . "starts clean")) (workbench--state 'reviewing)
          (workbench--current-command (list 'workbench-cmd/up #'ignore "(defun workbench-cmd/up ())"))
          (workbench--command-session nil)
          calls)
      (with-temp-buffer
        (workbench-dashboard-mode)
        (workbench-dashboard--draw)
        (should (equal (workbench-dashboard--id) '(change)))
        (should (assoc "Apply change" (emacs-harness-ui-available)))
        (should (string-search "d diff · a apply · r reject · t try" (workbench-dashboard--keys)))
        (cl-letf (((symbol-function 'workbench-diff) (lambda () (push 'diff calls)))
                  ((symbol-function 'workbench-try) (lambda () (push 'try calls)))
                  ((symbol-function 'workbench-run-command)
                   (lambda () (interactive) (push 'run calls)))
                  ((symbol-function 'emacs-harness-ui-preview)
                   (lambda (title body) (push (list title body) calls))))
          (workbench-dashboard-visit)
          (workbench-dashboard-toggle)
          (workbench-dashboard-effects)
          (should (equal (caar calls) "Change"))
          (should (string-search "Validation passed\n  starts clean" (cadar calls)))
          (workbench-dashboard-next)
          (should (equal (workbench-dashboard--id) '(command)))
          (should (assoc "Keep as extension" (emacs-harness-ui-available)))
          ;; The decision stays in the hints wherever the cursor is.
          (should (string-search "d diff · a apply · r reject · RET run · p keep"
                                 (workbench-dashboard--keys)))
          (workbench-dashboard-visit)
          (workbench-dashboard-effects)
          (should (equal (car calls) '("Quick command" "(defun workbench-cmd/up ())")))
          (should (equal (seq-filter #'symbolp calls) '(run try diff))))
        (let ((workbench--state 'thinking))
          (should (string-search "k stop · c chat" (workbench-dashboard--keys))))))))

(ert-deftest workbench-panel-follows-the-request-without-taking-focus ()
  "A state change redraws a visible panel in place; a hidden one is left alone."
  (workbench-tests--with-repo
    (workbench-extension keyed "Wrap prose softly." (workbench-set 'workbench-tests--option 5))
    (let ((workbench--request "wrap prose") (workbench--command-session nil)
          (wconfig (current-window-configuration)))
      (unwind-protect
          (cl-letf (((symbol-function 'run-at-time)
                     (lambda (_time _repeat function &rest args) (apply function args) nil)))
            (workbench-dashboard)
            (let ((panel (get-buffer "*Workbench*")) (window (selected-window)))
              (should (eq (window-buffer window) panel))
              (should (window-parameter window 'window-side))
              (workbench-tests--card 'keyed)
              (set-window-point window (point))
              (select-window (emacs-harness-ui-main-window))
              (workbench--set-state 'thinking)
              (should-not (eq (selected-window) window))
              (with-current-buffer panel
                (should (string-search "The agent is drafting" (buffer-string)))
                ;; The cursor is still on the card it was on, three lines lower.
                (should (equal (get-text-property (window-point window) 'workbench-row) 'keyed)))
              ;; What the chat reports while it works is shown as it comes.
              (with-current-buffer (get-buffer-create workbench-buffer)
                (emacs-harness-publish 'working "Reading init.el"))
              (should (string-search "● Working   Reading init.el"
                                     (with-current-buffer panel (buffer-string))))
              (delete-window window)
              (workbench--set-state 'idle)
              (should (string-search "Reading init.el"
                                     (with-current-buffer panel (buffer-string))))
              ;; Opening it again shows where things are now; once more leaves.
              (workbench-dashboard)
              (should-not (string-search "Reading init.el" (buffer-string)))
              (workbench-dashboard)
              (should-not (get-buffer-window panel))))
        (set-window-configuration wconfig)
        (dolist (name (list "*Workbench*" workbench-buffer))
          (when (get-buffer name) (kill-buffer name)))))))

(ert-deftest workbench-panel-is-not-a-file ()
  "Line numbers switched on everywhere stay out, and a stale panel starts afresh."
  (workbench-tests--with-repo
    (let ((wconfig (current-window-configuration)))
      (unwind-protect
          (progn
            (global-display-line-numbers-mode 1)
            ;; What an older version of the panel left behind.
            (with-current-buffer (get-buffer-create "*Workbench*")
              (special-mode)
              (setq-local mode-line-format "old"))
            (workbench-dashboard)
            (should (eq major-mode 'workbench-dashboard-mode))
            (should-not display-line-numbers)
            (should (equal mode-line-format '(:eval (workbench-dashboard--keys)))))
        (global-display-line-numbers-mode -1)
        (set-window-configuration wconfig)
        (when (get-buffer "*Workbench*") (kill-buffer "*Workbench*"))))))

(ert-deftest workbench-panel-shows-the-rest-of-the-editor-folded ()
  "Emacs itself, earlier requests and decisions elsewhere each have a place."
  (workbench-tests--with-repo
    (let ((workbench--request "second") (workbench--outcome '("Rejected" . "Configuration restored"))
          (workbench--recent '(("second" "Rejected" . "Configuration restored")
                               ("first" "Applied" . "workbench.d/a.el")))
          (global-minor-modes '(workbench-tests-mode))
          (pre-command-hook nil) (post-command-hook '(ignore))
          (timer-list nil) (timer-idle-list nil) shown)
      (with-temp-buffer
        (rename-buffer "*Essay*" t)
        (emacs-harness-review-register
         (lambda () (list (emacs-harness-review-item :id 7 :kind 'note :title "Accept the edit"
                                                     :visit (lambda () (setq shown 'visited))))))
        (let ((essay (current-buffer)))
          (with-temp-buffer
            (workbench-dashboard-mode)
            (workbench-dashboard--draw)
            (let ((text (buffer-substring-no-properties (point-min) (point-max))))
              (should (string-search (format "\n Also waiting\n   Accept the edit\n     %s · note\n"
                                             (buffer-name essay))
                                     text))
              (should (string-search "\n ▸ Emacs now · 1 mode · 1 on every key\n" text))
              (should (string-search "\n ▸ Earlier · 1 in this session\n" text))
              (should-not (string-search "Global modes" text)))
            ;; A decision elsewhere is one key away.
            (workbench-tests--card (list 'review essay 7))
            (should (string-search "RET go to it" (workbench-dashboard--keys)))
            (save-window-excursion (workbench-dashboard-visit))
            (should (eq shown 'visited))))
        (with-temp-buffer
          (workbench-dashboard-mode)
          (workbench-dashboard--draw)
          (workbench-tests--card '(section . editor))
          (workbench-dashboard-visit)
          (should (string-search "   Global modes · 1\n     workbench-tests-mode\n"
                                 (buffer-substring-no-properties (point-min) (point-max))))
          (workbench-tests--card '(editor . keys))
          (cl-letf (((symbol-function 'emacs-harness-ui-preview)
                     (lambda (title body) (setq shown (list title body)))))
            (workbench-dashboard-visit)
            (should (equal (car shown) "On every key"))
            (should (string-match-p "^ignore +Emacs$" (cadr shown)))
            (workbench-tests--card '(section . earlier))
            (workbench-dashboard-fold)
            (should (string-search "   first\n     ✓ Applied   workbench.d/a.el\n"
                                   (buffer-substring-no-properties (point-min) (point-max))))
            (workbench-tests--card '(earlier . 0))
            (workbench-dashboard-effects)
            (should (equal shown '("Earlier request"
                                   "Request\n  first\n\nApplied\n  workbench.d/a.el\n")))))))))

(ert-deftest workbench-an-agent-that-failed-has-not-answered ()
  "A turn the agent could not finish is a failure, also when no file changed."
  (workbench-tests--with-repo
    (workbench-tests--write "a.el" "(setq a 1)\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (let ((workbench-async-history nil))
      (dolist (case '(("end_turn" . "Answered") (failed . "Failed")))
        (setq workbench--request "say hello")
        (workbench--snapshot)
        (workbench--set-state 'thinking)
        (workbench--finish-turn (car case))
        (should (eq workbench--state 'idle))
        (should (equal (car workbench--outcome) (cdr case))))
      (should (string-search "stopped (failed)" (cdr workbench--outcome))))))

(ert-deftest workbench-requests-are-remembered-as-they-end ()
  "Each ending is the outcome of the first card and one more line of history."
  (let ((workbench--request "one") (workbench--outcome nil) (workbench--recent nil))
    (workbench--conclude "Applied" "a.el")
    (setq workbench--request "two")
    (workbench--conclude "Rejected" "Configuration restored")
    (should (equal workbench--outcome '("Rejected" . "Configuration restored")))
    (should (equal workbench--recent '(("two" "Rejected" . "Configuration restored")
                                       ("one" "Applied" . "a.el"))))
    (dotimes (_ 20) (workbench--conclude "Answered" "No files changed"))
    (should (= 9 (length workbench--recent)))))

(ert-deftest workbench-what-an-agent-writes-by-habit-works ()
  "A bare library name defers like a quoted one, and a missing library is said."
  (let ((workbench-extension--all nil) (workbench-extension--on nil)
        (workbench-tests--list nil) warned)
    (cl-letf (((symbol-function 'display-warning)
               (lambda (_type message &rest _) (push message warned))))
      (workbench-extension bare "Defer with a bare name."
        (workbench-after cl-lib (workbench-add 'workbench-tests--list 'bare))
        (workbench-after 'cl-lib (workbench-add 'workbench-tests--list 'quoted)))
      (should (equal workbench-tests--list '(quoted bare)))
      (should-not warned)
      (workbench-extension nowhere "Wait for what never comes."
        (workbench-after workbench-tests-no-such-library (ignore)))
      (should (string-match-p "`nowhere' waits .* `workbench-tests-no-such-library'.*never runs"
                              (car warned)))
      (setq warned nil)
      ;; a name without its quote is told apart from a wrong value
      (workbench-extension bare-hook "Forget a quote."
        (workbench-hook text-mode-hook #'ignore))
      (should (string-match-p "workbench-hook. takes a quoted name such as 'text-mode-hook"
                              (car warned)))
      (setq warned nil)
      (workbench-extension bare-advice "Forget a quote in an argument."
        (workbench-advice workbench-tests--no-such-variable :around #'ignore))
      (should (string-match-p "put a quote before it: 'workbench-tests--no-such-variable"
                              (car warned)))
      (setq warned nil)
      (workbench-extension wrong-place "Say the place in words."
        (workbench-advice 'workbench-tests--advised "around" #'ignore))
      (should (string-match-p "takes the place as a keyword.*:around" (car warned)))
      (setq warned nil)
      (workbench-extension lost "Require what is not there."
        (require 'workbench-tests-no-such-library))
      (should (string-match-p "`lost' was switched off: Cannot open load file.*No library of that name"
                              (car warned))))))

(ert-deftest workbench-the-agent-can-ask-for-the-verdict-before-it-finishes ()
  "The check tool answers with the verdict a finished turn would get."
  (workbench-tests--with-repo
    (workbench-tests--write "init.el" ";; base\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (let ((workbench-async-history nil) (workbench-validate 'parens) said)
      (workbench--check-now nil (lambda (text) (setq said text)))
      (should (string-search "No request is in progress" said))
      (workbench--snapshot)
      (workbench--set-state 'thinking)
      (workbench--check-now nil (lambda (text) (setq said text)))
      (should (string-search "No file of the configuration has changed" said))
      (workbench-tests--agent-writes "workbench.d/a.el" "(workbench-extension a \"A.\" (ignore))\n")
      (workbench--check-now nil (lambda (text) (setq said text)))
      (should (string-prefix-p "Passed" said))
      (should (string-search "Checked: workbench.d/a.el" said))
      ;; a caution is named, not a crash
      (cl-letf (((symbol-function 'workbench--check)
                 (lambda (_changed done &rest _) (funcall done '(t . "fine") '(sleep-for)) #'ignore)))
        (workbench--check-now nil (lambda (text) (setq said text))))
      (should (string-search "Caution: sleep-for can make Emacs wait" said))
      (workbench-tests--agent-writes "workbench.d/a.el" "(workbench-extension a \"A.\" (ignore)\n")
      (workbench--check-now nil (lambda (text) (setq said text)))
      (should (string-prefix-p "Failed, and nothing is applied" said))
      ;; asking changes nothing about the request
      (should (eq workbench--state 'thinking)))))

;;;; Trying a change, published history, the rest of the configuration

(ert-deftest workbench-stages-are-published-from-the-configuration-chat ()
  "Checking and Git work reach every Harness observer, and end there too."
  (workbench-tests--with-repo
    (let ((chat (workbench--buffer)) seen)
      (let ((emacs-harness-activity-hook
             (list (lambda (state summary &rest _)
                     (push (list (current-buffer) state summary) seen)))))
        (workbench--set-state 'validating)
        (workbench--set-state 'reviewing)
        (workbench--set-state 'idle))
      (should (equal (nreverse seen)
                     (list (list chat 'working "Validating")
                           (list chat 'ready "Review pending")))))))

(ert-deftest workbench-try-is-live-before-the-commit-and-reject-takes-it-back ()
  "A pending extension can be switched on uncommitted; rejecting undoes both."
  (workbench-tests--with-repo
    (defvar workbench-tests--tried-option)
    (setq workbench-tests--tried-option 1)
    (workbench-tests--write "init.el" ";; base\n")
    (workbench--git "add" "-A")
    (workbench--git "commit" "-qm" "base")
    (workbench--snapshot)
    (workbench-tests--write
     "workbench.d/probe.el"
     "(workbench-extension probe \"Probe.\" (workbench-set 'workbench-tests--tried-option 2))\n")
    (workbench--detect-changes)
    (setq workbench--state 'reviewing workbench--request "probe")
    (cl-letf (((symbol-function 'workbench--show-diff) #'ignore))
      (should-error (workbench-try) :type 'user-error) ; not validated yet
      (setq workbench--verdict '(t . "ok"))
      (workbench-try)
      (should (= 2 workbench-tests--tried-option))
      (should (equal (workbench--git "log" "--format=%s") "base"))
      (workbench-reject))
    (should (= 1 workbench-tests--tried-option))
    (should-not (workbench-extension-list))
    (should-not (file-exists-p (expand-file-name "workbench.d/probe.el" (workbench--root))))
    (should (eq workbench--state 'idle))))

(ert-deftest workbench-try-refuses-what-has-no-way-back ()
  "Only managed extensions are switched on before they are committed."
  (workbench-tests--with-repo
    (setq workbench--state 'reviewing workbench--verdict '(t . "ok")
          workbench--changed '("init.el" "workbench.d/a.el"))
    (should-error (workbench-try) :type 'user-error)
    (should-not workbench--tried)))

(ert-deftest workbench-undo-reverts-a-commit-that-is-already-pushed ()
  "History the upstream branch has is kept: the undo is a commit of its own."
  (workbench-tests--with-repo
    (let ((remote (make-temp-file "workbench-tests-remote" t)))
      (unwind-protect
          (progn
            (workbench-tests--write "a.el" "(setq a 1)\n")
            (workbench--git "add" "-A")
            (workbench--git "commit" "-qm" "base")
            (workbench-tests--write "a.el" "(setq a 5)\n")
            (workbench-tests--write "d.el" "(setq d 1)\n")
            (workbench--git "add" "-A")
            (workbench--git "commit" "-qm" "workbench: make a five")
            (let ((default-directory remote)) (call-process "git" nil nil nil "init" "-q" "--bare"))
            (workbench--git "remote" "add" "origin" remote)
            (workbench--git "push" "-q" "-u" "origin" "HEAD")
            ;; Edits that overlap a pushed commit are not thrown away for it.
            (workbench-tests--write "a.el" "(setq a 7)\n")
            (should-error (workbench-undo) :type 'user-error)
            (workbench-tests--write "a.el" "(setq a 5)\n")
            (cl-letf (((symbol-function 'workbench--refresh) #'ignore)
                      ((symbol-function 'y-or-n-p) (lambda (_) t)))
              (workbench-undo))
            (should (equal (workbench-tests--read "a.el") "(setq a 1)\n"))
            (should-not (file-exists-p (expand-file-name "d.el" (workbench--root))))
            (should (equal (split-string (workbench--git "log" "--format=%s") "\n")
                           '("workbench: undo make a five" "workbench: make a five" "base")))
            (should (string-empty-p (workbench--git "status" "--porcelain"))))
        (delete-directory remote t)))))

(ert-deftest workbench-dashboard-shows-the-rest-of-the-configuration ()
  "Loaded files outside the managed directory are listed and can be adopted."
  (workbench-tests--with-repo
    (workbench-tests--write "extensions/keys.el" ";;; keys.el --- Global keys -*- lexical-binding: t; -*-\n")
    (workbench-tests--write "workbench.d/a.el" "(workbench-extension a \"A.\")\n")
    (let* ((root (file-truename (workbench--root)))
           (workbench-config-root root)
           (workbench-extension-directory (expand-file-name "workbench.d" root))
           (load-history (list (list (expand-file-name "extensions/keys.elc" root))
                               (list (expand-file-name "workbench.d/a.el" root))
                               (list "/elsewhere/other.el")))
           asked)
      (should (equal (workbench-dashboard--files) '("extensions/keys.el")))
      (with-temp-buffer
        (workbench-dashboard-mode)
        (workbench-dashboard--draw)
        (should (string-search "▾ Files · 1 not reversible yet\n   extensions/keys.el\n     Global keys"
                               (buffer-string)))
        (workbench-tests--card "extensions/keys.el")
        (should-error (workbench-dashboard-toggle) :type 'user-error)
        ;; TAB from a card folds its section and lands on the heading.
        (workbench-dashboard-fold)
        (should (equal (workbench-dashboard--id) '(section . files)))
        (should-not (string-search "Global keys" (buffer-string)))
        (workbench-dashboard-visit)
        (workbench-tests--card "extensions/keys.el")
        (cl-letf (((symbol-function 'workbench) (lambda (request) (setq asked request))))
          (workbench-dashboard-adopt))
        (should (string-match-p "extensions/keys.el" asked))))))

(ert-deftest workbench-diagnostics-are-about-the-editor ()
  "Diagnostics name startup, per-key work and extensions that overlap."
  (workbench-tests--with-repo
    (defvar workbench-tests--shared)
    (workbench-extension first "First." (workbench-set 'workbench-tests--shared 1))
    (workbench-extension second "Second." (workbench-set 'workbench-tests--shared 2))
    (cl-letf (((symbol-function 'emacs-harness-ui-preview)
               (lambda (_title body)
                 (should (string-match-p "^Startup" body))
                 (should (string-match-p "post-command-hook" body))
                 (should (string-match-p "^Modules +workbench$" body))
                 (should (string-match-p "^Agent tools .*eval.*capabilities" body))
                 (should (string-match-p "^Pending review  .* · Probe change$" body))
                 (should (string-match-p "first ↔ second" body)))))
      (with-temp-buffer
        (emacs-harness-review-register
         (lambda () (list (emacs-harness-review-item :id 1 :kind 'change :title "Probe change"))))
        (workbench-status)))))

(provide 'workbench-tests)
;;; workbench-tests.el ends here
