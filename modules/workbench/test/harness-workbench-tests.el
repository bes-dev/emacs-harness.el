;;; harness-workbench-tests.el --- Tests for Workbench with Emacs Harness -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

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
(require 'harness-workbench)

;; The suite counts nothing in the real ledger.
(setq harness-workbench-ledger-directory nil)

;; Whatever must not run in a process filter is put off to the event loop
;; by `harness-live-when-free'.  A test has no event loop running, so here it
;; happens at once — except where the putting off is what is being tested.
;; No test may start the real agent: whether one is installed is not the
;; suite's business, and its sessions are not the suite's to open.
(advice-add 'harness-acp--start :override #'ignore)

(defvar harness-workbench-tests--put-off nil "Non-nil to let `harness-live-when-free' wait.")
(advice-add 'harness-live-when-free :around
            (lambda (wait function)
              (if harness-workbench-tests--put-off (funcall wait function) (funcall function))))

;;;; Helpers

(defmacro harness-workbench-tests--with-repo (&rest body)
  "Run BODY with `harness-workbench-config-root' bound to a fresh throwaway git repo."
  (declare (indent 0))
  `(let* ((harness-workbench-config-root (make-temp-file "harness-workbench-tests-repo" t))
          (harness-workbench-extension-directory (expand-file-name "workbench.d" harness-workbench-config-root))
          (harness-workbench-extension--all nil) (harness-workbench-extension--on nil) (harness-workbench--cautions nil)
          (harness-workbench--validation nil)
          (warning-suppress-log-types '((harness-workbench)))
          (harness-workbench--changed nil) (harness-workbench--created nil) (harness-workbench--verdict nil)
          (harness-workbench--pre nil) (harness-workbench--pre-untracked nil) (harness-workbench--repairs 0) (harness-workbench--tried nil)
          (harness-workbench--request nil) (harness-journal nil) (harness-workbench--state 'idle)
          (harness-workbench--outcome nil) (harness-workbench--current-command nil) (harness-workbench--recent nil))
     (unwind-protect
         (progn
           (harness-workbench--git "init" "-q")
           (harness-workbench--git "config" "user.email" "test@test")
           (harness-workbench--git "config" "user.name" "test")
           (make-directory harness-workbench-extension-directory t)
           ,@body)
       (dolist (extension (harness-workbench-extension-list))
         (harness-workbench-extension-off (plist-get extension :name)))
       ;; The chat belongs to this disposable workspace as well.
       (when-let* ((chat (get-buffer harness-workbench-buffer))
                   (dir (buffer-local-value 'harness-chat--directory chat))
                   ((file-equal-p dir harness-workbench-config-root)))
         (kill-buffer chat))
       (delete-directory harness-workbench-config-root t))))

(defun harness-workbench-tests--write (name content)
  "Write CONTENT to file NAME under the test repo."
  (let ((file (expand-file-name name (harness-workbench--root))))
    (make-directory (file-name-directory file) t)
    (with-temp-file file (insert content))))

(defun harness-workbench-tests--agent-writes (name content)
  "Write CONTENT to file NAME under the test repo, as an editing tool would.
The agent's chat is told, which is how the pipeline knows the file is
the agent's to commit and to take back."
  (harness-workbench-tests--write name content)
  (with-current-buffer (harness-workbench--buffer)
    (push (expand-file-name name (harness-workbench--root)) harness-chat--touched)))

(defun harness-workbench-tests--read (name)
  "Return the content of file NAME under the test repo."
  (with-temp-buffer
    (insert-file-contents (expand-file-name name (harness-workbench--root)))
    (buffer-string)))

;;;; harness-workbench-chat: the buffer

(defmacro harness-workbench-tests--with-chat (&rest body)
  "Run BODY in a fresh chat buffer about a throwaway directory."
  (declare (indent 0))
  `(let* ((directory (make-temp-file "harness-workbench-tests-chat" t))
          (chat (harness-workbench-chat-open directory :name " *harness-workbench-tests-chat*")))
     (unwind-protect
         (with-current-buffer chat ,@body)
       (kill-buffer chat)
       (delete-directory directory t))))







(ert-deftest harness-workbench-chat-a-turn-carries-what-was-attached ()
  "What `harness-ask' attached goes with the next message, once."
  (harness-workbench-tests--with-chat
    (let (sent)
      (cl-letf (((symbol-function 'harness-acp-prompt)
                 (lambda (_session blocks) (setq sent blocks))))
        (push (cons "init.el:1-2" '(:type "resource" :resource (:text "x")))
              harness-chat--attached)
        (harness-chat-submit (current-buffer) "explain this")
        (should (equal (mapcar (lambda (block) (plist-get block :type)) sent)
                       '("resource" "text")))
        (should-not harness-chat--attached)
        (should (string-match-p "\nexplain this\n\n📎 init.el:1-2" (buffer-string)))
        ;; a second message while that one runs is refused, not queued
        (should-error (harness-chat-submit (current-buffer) "and this")
                      :type 'user-error)))))








;;;; workbench: git pipeline

;;;; workbench: git pipeline

(ert-deftest harness-workbench-git-snapshot-and-detect ()
  "Snapshot baselines and change detection, including created files."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench-tests--write "b.el" "(setq b 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (harness-workbench-tests--write "b.el" "(setq b 2)\n") ; user WIP before the extension
    (harness-workbench--snapshot)
    (should (equal (harness-workbench--changed-since "HEAD" harness-workbench--pre) '("b.el")))
    (harness-workbench-tests--write "a.el" "(setq a 2)\n")
    (harness-workbench-tests--write "b.el" "(setq b 3)\n")
    (harness-workbench-tests--agent-writes "c.el" "(setq c 1)\n")
    (harness-workbench--detect-changes)
    (should (equal (sort (copy-sequence harness-workbench--changed) #'string<)
                   '("a.el" "b.el" "c.el")))
    (should (equal harness-workbench--created '("c.el")))))

(ert-deftest harness-workbench-snapshot-survives-a-staged-leftover ()
  "A file left staged by an interrupted review must not break the snapshot.
Created files are staged outright — the intent-to-add entries of older
workbenchs were what `git stash create' refused to merge."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (harness-workbench-tests--write "WORKBENCH.md" "# leftover manual\n")
    (harness-workbench--git "add" "--" "WORKBENCH.md")         ; what a lost review leaves
    (harness-workbench--snapshot)                          ; must not signal
    (harness-workbench-tests--agent-writes "b.el" "(setq b 1)\n")
    (harness-workbench--detect-changes)
    (should (member "b.el" harness-workbench--changed))
    (should (equal (harness-workbench-tests--read "WORKBENCH.md") "# leftover manual\n"))))

(ert-deftest harness-workbench-git-reject-restores ()
  "Reject restores the pre-extension worktree but keeps the user's own WIP."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench-tests--write "b.el" "(setq b 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (harness-workbench-tests--write "b.el" "(setq b 2)\n") ; user WIP
    (harness-workbench--snapshot)
    (harness-workbench-tests--write "a.el" "(setq a 2)\n")
    (harness-workbench-tests--write "b.el" "(setq b 3)\n")
    (harness-workbench-tests--agent-writes "c.el" "(setq c 1)\n")
    (harness-workbench--detect-changes)
    (setq harness-workbench--state 'reviewing)
    (harness-workbench-reject)
    (should (equal (harness-workbench-tests--read "a.el") "(setq a 1)\n"))
    (should (equal (harness-workbench-tests--read "b.el") "(setq b 2)\n"))
    (should-not (file-exists-p (expand-file-name "c.el" (harness-workbench--root))))
    (should-not harness-workbench--changed)
    (should (eq harness-workbench--state 'idle))))

(ert-deftest harness-workbench-git-commit-and-undo ()
  "Apply commits only touched files; undo confirms, then drops the commit.
The commit leaves history entirely, its created files leave the
worktree, and unrelated uncommitted work survives untouched."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench-tests--write "b.el" "(setq b 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (harness-workbench-tests--write "b.el" "(setq b 2)\n") ; user WIP, must survive
    (harness-workbench--snapshot)
    (harness-workbench-tests--write "a.el" "(setq a 5)\n")
    (harness-workbench-tests--agent-writes "d.el" "(setq d 1)\n")
    (harness-workbench--detect-changes)
    (setq harness-workbench--request "make a five")
    (apply #'harness-workbench--git "commit" "-m" (format "workbench: %s" harness-workbench--request)
           "--" harness-workbench--changed)
    (harness-workbench--reset)
    (should (string-prefix-p "workbench: make a five"
                             (harness-workbench--git "log" "-1" "--format=%s")))
    (should (member "b.el" (split-string
                            (harness-workbench--git "diff" "--name-only" "HEAD") "\n" t)))
    ;; undo asks first; declining leaves the commit alone
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) nil)))
      (should-error (harness-workbench-undo) :type 'user-error))
    (should (string-prefix-p "workbench: " (harness-workbench--git "log" "-1" "--format=%s")))
    (cl-letf (((symbol-function 'harness-workbench--refresh) #'ignore)
              ((symbol-function 'y-or-n-p) (lambda (_) t)))
      (harness-workbench-undo))
    (should (equal (harness-workbench-tests--read "a.el") "(setq a 1)\n"))
    (should-not (file-exists-p (expand-file-name "d.el" (harness-workbench--root))))
    (should (equal (harness-workbench-tests--read "b.el") "(setq b 2)\n"))
    ;; the commit is gone from history, not reverted on top of it
    (should (equal (harness-workbench--git "log" "--format=%s") "base"))))

(ert-deftest harness-workbench-reload-covers-init-el ()
  "Reload evaluates changed modules first, then init.el itself."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "mod.el" "(setq harness-workbench-tests--mod-loaded t)\n")
    (harness-workbench-tests--write
     "init.el"
     "(setq harness-workbench-tests--init-saw-mod (bound-and-true-p harness-workbench-tests--mod-loaded))\n")
    (setq harness-workbench-tests--mod-loaded nil harness-workbench-tests--init-saw-mod nil)
    (harness-workbench--refresh '("mod.el" "init.el" "WORKBENCH.md"))
    (should (bound-and-true-p harness-workbench-tests--mod-loaded))
    (should (bound-and-true-p harness-workbench-tests--init-saw-mod)))) ; init ran last

(ert-deftest harness-workbench-reload-failure-offers-restart ()
  "A file that fails to load falls back to the restart offer, not a crash."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "boom.el" "(error \"broken module\")\n")
    (let (asked)
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (prompt) (setq asked prompt) nil)))
        (harness-workbench--refresh '("boom.el")))
      (should (string-match-p "boom\\.el" asked)))))

(ert-deftest harness-workbench-undo-warns-only-about-overlapping-edits ()
  "The drop prompt names later edits to the extension's files, and only those."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench-tests--write "b.el" "(setq b 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (harness-workbench-tests--write "a.el" "(setq a 5)\n")
    (harness-workbench--git "commit" "-qm" "workbench: five" "--" "a.el")
    ;; unrelated WIP must not be mentioned…
    (harness-workbench-tests--write "b.el" "(setq b 99)\n")
    (let (prompt)
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (p) (setq prompt p) nil)))
        (should-error (harness-workbench--undo-extension nil) :type 'user-error))
      (should-not (string-match-p "b\\.el" prompt))
      ;; …but a later edit to the extension's own file must be
      (harness-workbench-tests--write "a.el" "(setq a 7)\n")
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (p) (setq prompt p) nil)))
        (should-error (harness-workbench--undo-extension nil) :type 'user-error))
      (should (string-match-p "a\\.el" prompt)))
    ;; declining changed nothing
    (should (equal (harness-workbench-tests--read "b.el") "(setq b 99)\n"))
    (should (string-prefix-p "workbench: " (harness-workbench--git "log" "-1" "--format=%s")))))

(ert-deftest harness-workbench-undo-refuses-foreign-head ()
  "Undo refuses when HEAD is not a workbench commit."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (should-error (harness-workbench-undo) :type 'user-error)))

;;;; workbench: validation and state machine

(ert-deftest harness-workbench-parens-check ()
  "The parens validator accepts balanced files and pinpoints broken ones."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "ok.el" "(defun f () 1)\n")
    (harness-workbench-tests--write "bad.el" "(defun f ( () 1)\n")
    (cl-flet ((check (&rest names)
                (harness-workbench-validate--parens
                 (mapcar (lambda (name) (expand-file-name name (harness-workbench--root)))
                         names))))
      (should (car (check "ok.el")))
      (let ((verdict (check "ok.el" "bad.el")))
        (should-not (car verdict))
        (should (string-match-p "bad\\.el" (cdr verdict)))))))

(ert-deftest harness-workbench-state-blocks-new-turns ()
  "Turns cannot start while one is thinking or validating."
  (dolist (state '(thinking validating))
    (let ((harness-workbench--state state))
      (should-error (harness-workbench--submit "x") :type 'user-error)))
  (let ((harness-workbench--state 'thinking))
    (should-error (harness-workbench--require-ready) :type 'user-error)))

(ert-deftest harness-workbench-state-guards-review-commands ()
  "Apply and reject demand the reviewing state; undo demands idle."
  (let ((harness-workbench--state 'thinking) (harness-workbench--changed '("a.el")))
    (should-error (harness-workbench-apply) :type 'user-error)
    (should-error (harness-workbench-reject) :type 'user-error)
    (should-error (harness-workbench-undo) :type 'user-error)))



(ert-deftest harness-workbench-finish-turn-ignores-late-events ()
  "A finish outside the thinking state must not re-run the pipeline."
  (let ((harness-workbench--state 'idle))
    (cl-letf (((symbol-function 'harness-workbench--detect-changes)
               (lambda () (error "Pipeline ran twice"))))
      (harness-workbench--finish-turn))))                   ; no error means it was ignored

;;;; workbench: the confirmation dial

(ert-deftest harness-workbench-confirm-dial ()
  "`harness-workbench--confirm-p' reads the dial."
  (let ((harness-workbench-confirm '(extension undo)))
    (should (harness-workbench--confirm-p 'extension))
    (should (harness-workbench--confirm-p 'undo)))
  (let ((harness-workbench-confirm nil))
    (should-not (harness-workbench--confirm-p 'extension)))
  (should-not (harness-workbench--confirm-code))
  (let ((harness-permissions '((workbench :confirm t))))
    (should (harness-workbench--confirm-code))))

(ert-deftest harness-workbench-instant-extension-skips-the-review ()
  "Without `extension' confirmation a validated change applies straight away."
  (let ((harness-workbench-confirm nil) (harness-workbench--state 'thinking)
        (harness-workbench--changed '("a.el")) applied shown)
    (cl-letf (((symbol-function 'harness-workbench--detect-changes) #'ignore)
              ((symbol-function 'harness-workbench--validate)
               (lambda () (harness-workbench--judged '(t . "ok"))))
              ((symbol-function 'harness-workbench-apply) (lambda () (setq applied t)))
              ((symbol-function 'harness-workbench--show-diff) (lambda () (setq shown t))))
      (harness-workbench--finish-turn))
    (should applied)
    (should-not shown)))

(defmacro harness-workbench-tests--failing-turn (&rest body)
  "Run an extension turn whose validation fails, with the outcomes recorded.
BODY sees `applied', `shown', `repaired' and `gave-up'."
  (declare (indent 0))
  `(let ((harness-workbench--state 'thinking)
         (harness-workbench--changed '("a.el")) applied shown repaired gave-up)
     (cl-letf (((symbol-function 'harness-workbench--detect-changes) #'ignore)
               ((symbol-function 'harness-workbench--validate)
                (lambda () (harness-workbench--judged '(nil . "void-function foo"))))
               ((symbol-function 'harness-workbench-apply) (lambda () (setq applied t)))
               ((symbol-function 'harness-workbench--show-diff) (lambda () (setq shown t)))
               ((symbol-function 'harness-workbench--repair)
                (lambda (_) (setq repaired t)))
               ((symbol-function 'harness-workbench--give-up)
                (lambda (_) (setq gave-up t))))
       (harness-workbench--finish-turn))
     ,@body))

(ert-deftest harness-workbench-failed-validation-goes-back-to-the-agent ()
  "A broken change is handed back for repair before anyone is bothered."
  (dolist (confirm '(nil (extension)))            ; in both flows
    (let ((harness-workbench-confirm confirm) (harness-workbench-repair-attempts 2) (harness-workbench--repairs 0))
      (harness-workbench-tests--failing-turn
        (should repaired)
        (should-not (or applied shown gave-up))
        (should (= harness-workbench--repairs 0))))))    ; the stub did not count a try

(ert-deftest harness-workbench-exhausted-repairs-undo-quietly-in-the-instant-flow ()
  "Out of attempts, a beginner gets the change undone — not a diff to judge."
  (let ((harness-workbench-confirm nil) (harness-workbench-repair-attempts 2) (harness-workbench--repairs 2))
    (harness-workbench-tests--failing-turn
      (should gave-up)
      (should-not (or applied shown repaired)))))

(ert-deftest harness-workbench-exhausted-repairs-review-when-asked ()
  "Out of attempts, someone who reviews diffs is shown one."
  (let ((harness-workbench-confirm '(extension)) (harness-workbench-repair-attempts 2) (harness-workbench--repairs 2))
    (harness-workbench-tests--failing-turn
      (should shown)
      (should-not (or applied gave-up repaired))
      (should (= harness-workbench--repairs 0)))))       ; the counter is cleared for next time

(ert-deftest harness-workbench-give-up-restores-the-worktree ()
  "Giving up undoes the change: files restored, created ones deleted."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (harness-workbench--snapshot)
    (harness-workbench-tests--write "a.el" "(setq a (broken\n")
    (harness-workbench-tests--agent-writes "new.el" "(setq new 1)\n")
    (harness-workbench--detect-changes)
    (setq harness-workbench--request "break everything" harness-workbench--repairs 2)
    (cl-letf (((symbol-function 'display-buffer) #'ignore))
      (harness-workbench--give-up '(nil . "end-of-file")))
    (should (equal (harness-workbench-tests--read "a.el") "(setq a 1)\n"))
    (should-not (file-exists-p (expand-file-name "new.el" (harness-workbench--root))))
    (should-not harness-workbench--changed)
    (should (eq harness-workbench--state 'idle))
    (should (= harness-workbench--repairs 0))
    ;; nothing was committed, and the index is clean for the next extension
    (should (equal (harness-workbench--git "log" "--format=%s") "base"))
    (should (equal (harness-workbench--git "status" "--porcelain") ""))))


(ert-deftest harness-workbench-repair-turn-stays-out-of-the-commit-message ()
  "A repair turn does not append itself to the extension used as commit message."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (let ((harness-workbench--state 'idle) (harness-workbench--changed nil) (harness-workbench--request nil)
          (harness-workbench--repairs 0) sent)
      (cl-letf (((symbol-function 'harness-acp-prompt)
                 (lambda (_session blocks)
                   (setq sent (plist-get (car (last blocks)) :text)))))
        (unwind-protect
            (progn
              (harness-workbench--submit "add a keybinding")
              (should (equal harness-workbench--request "add a keybinding"))
              (should (eq harness-workbench--state 'thinking))
              ;; the turn ends with a change pending, which fails to load
              (with-current-buffer (harness-workbench--buffer) (setq harness-chat--busy nil))
              (setq harness-workbench--changed '("a.el"))
              (harness-workbench--set-state 'reviewing)
              (harness-workbench--repair '(nil . "void-function foo"))
              (should (equal harness-workbench--request "add a keybinding")) ; unchanged
              (should (string-match-p "void-function foo" sent))
              (should (= harness-workbench--repairs 1)))
          (kill-buffer (harness-workbench--buffer))
          (harness-workbench--set-state 'idle))))))

(ert-deftest harness-workbench-a-turn-typed-into-the-chat-is-an-extension-too ()
  "RET in the config chat opens the same pipeline `M-x harness-workbench' does."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (cl-letf (((symbol-function 'harness-acp-prompt) #'ignore))
      (unwind-protect
          (with-current-buffer (harness-workbench--buffer)
            (goto-char (point-max))
            (insert "bind C-c f")
            (harness-chat-send)
            (should (equal harness-workbench--request "bind C-c f"))
            (should (eq harness-workbench--state 'thinking))
            (should harness-workbench--pre))
        (kill-buffer (harness-workbench--buffer))
        (harness-workbench--set-state 'idle)))))

(ert-deftest harness-workbench-a-turn-that-did-not-finish-is-held-not-applied ()
  "Stopped mid-edit, what the agent left is neither committed nor discarded."
  (dolist (stop '("cancelled" "max_turn_requests" failed exited))
    (let ((harness-workbench-confirm nil) (harness-workbench--state 'thinking)
          (harness-workbench--changed '("a.el")) (harness-workbench--verdict '(t . "stale")) touched)
      (cl-letf (((symbol-function 'harness-workbench--detect-changes) #'ignore)
                ((symbol-function 'harness-workbench--validate)
                 (lambda () (setq touched 'validated)))
                ((symbol-function 'harness-workbench-apply) (lambda () (setq touched 'applied)))
                ((symbol-function 'harness-workbench--restore-worktree)
                 (lambda () (setq touched 'restored))))
        (harness-workbench--finish-turn stop))
      (should-not touched)
      (should (eq harness-workbench--state 'reviewing))
      (should-not harness-workbench--verdict))))

(ert-deftest harness-workbench-instant-undo-skips-the-prompt ()
  "Without `undo' confirmation the commit is dropped without asking…"
  (harness-workbench-tests--with-repo
    (let ((harness-workbench-confirm nil) asked)
      (harness-workbench-tests--write "a.el" "(setq a 1)\n")
      (harness-workbench--git "add" "-A")
      (harness-workbench--git "commit" "-qm" "base")
      (harness-workbench-tests--write "a.el" "(setq a 5)\n")
      (harness-workbench--git "commit" "-qm" "workbench: five" "--" "a.el")
      (cl-letf (((symbol-function 'harness-workbench--refresh) #'ignore)
                ((symbol-function 'y-or-n-p) (lambda (_) (setq asked t) nil)))
        ;; with nothing journaled this session, which commit is meant is a
        ;; guess, and a guess is asked about whatever the dial says
        (should-error (harness-workbench--undo-extension nil) :type 'user-error)
        (should asked)
        (setq asked nil)
        (harness-workbench--undo-extension "workbench: five"))
      (should-not asked)
      (should (equal (harness-workbench--git "log" "--format=%s") "base"))
      ;; …unless the user's own later edits would go with it
      (harness-workbench-tests--write "a.el" "(setq a 9)\n")
      (harness-workbench--git "commit" "-qm" "workbench: nine" "--" "a.el")
      (harness-workbench-tests--write "a.el" "(setq a 10)\n")   ; later edit of your own
      (cl-letf (((symbol-function 'harness-workbench--refresh) #'ignore)
                ((symbol-function 'y-or-n-p) (lambda (_) (setq asked t) nil)))
        (should-error (harness-workbench--undo-extension nil) :type 'user-error))
      (should asked))))

(ert-deftest harness-workbench-instant-risky-code-reports-instead-of-asking ()
  "Without the gate risky code is evaluated, but the call is still named."
  (let ((harness-workbench-confirm nil) (harness-workbench--current-command nil) (harness-workbench--quick-target nil)
        said)
    (cl-letf (((symbol-function 'yes-or-no-p)
               (lambda (_) (error "Must not ask")))
              ((symbol-function 'message)
               (lambda (fmt &rest args) (push (apply #'format fmt args) said))))
      (harness-workbench--store-command
       "(defun harness-workbench-cmd/risky () (interactive) (shell-command \"ls\"))"))
    (should (eq (car harness-workbench--current-command) 'harness-workbench-cmd/risky))
    (should (cl-some (lambda (s) (string-match-p "shell-command" s)) said))))

;;;; workbench: maintainer charter

(ert-deftest harness-workbench-charter-covers-maintainer-duties ()
  "The system prompt carries the charter: the forms, the extension file, the rules."
  (harness-workbench-tests--with-repo
    (let ((prompt (harness-workbench--context-prompt)))
      (dolist (duty '("An answer" "An act" "An extension file" "harness-workbench-extension"
                      "cannot be taken back" "one thread" "thin bootstrap"
                      "docstring" "ask before applying"))
        (should (string-match-p duty prompt))))))

(ert-deftest harness-workbench-manual-lists-recorded-effects ()
  "The manual is what the enabled extensions recorded, and nothing else."
  (harness-workbench-tests--with-repo
    (should-error (harness-workbench-manual) :type 'user-error)
    (harness-workbench-extension manual-probe "Keep context around point."
      (harness-workbench-set 'scroll-margin 3))
    (cl-letf (((symbol-function 'harness-ui-preview)
               (lambda (_title body)
                 (should (string-match-p "manual-probe\nKeep context around point.\n  set scroll-margin to 3" body)))))
      (harness-workbench-manual))
    ;; Every Harness agent is offered the same text as a tool.
    (let ((tool (cl-find "capabilities" harness-tools :test #'equal
                         :key (lambda (tool) (plist-get tool :name))))
          said)
      (cl-letf (((symbol-function 'run-at-time)
                 (lambda (_time _repeat function &rest args) (apply function args))))
        (funcall (plist-get tool :call) nil (lambda (text &optional _failed) (setq said text))))
      (should (string-search "set scroll-margin to 3" said)))))

;;;; workbench: commands

(ert-deftest harness-workbench-extract-elisp ()
  "Code extraction handles fenced blocks and bare code."
  (should (equal (harness-workbench--extract-elisp "text\n```elisp\n(+ 1 2)\n```\ntail")
                 "(+ 1 2)\n"))
  (should (equal (harness-workbench--extract-elisp "(+ 1 2)") "(+ 1 2)")))

(ert-deftest harness-workbench-eval-command ()
  "Command evaluation returns the interactive command, or errors clearly."
  (should (eq (harness-workbench--eval-command
               "(defun harness-workbench-cmd/test-noop () (interactive) 42)")
              'harness-workbench-cmd/test-noop))
  (should-error (harness-workbench--eval-command "(setq harness-workbench-tests--nothing 1)")))

(ert-deftest harness-workbench-risky-code-gate ()
  "Generated code calling risky functions is screened; declining discards it."
  (should (equal (harness-live-mentions
                  "(defun f () (interactive) (shell-command \"ls\"))"
                  harness-risky-functions)
                 '(shell-command)))
  (should-not (harness-live-mentions "(defun f () (interactive) (upcase 1))"
                               harness-risky-functions))
  (let ((harness-workbench--current-command 'sentinel)
        (harness-permissions '((workbench :confirm t))))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) nil))
              ((symbol-function 'display-buffer) #'ignore))
      (harness-workbench--store-command
       "(defun harness-workbench-cmd/evil () (interactive) (delete-file \"x\"))"))
    (should (eq harness-workbench--current-command 'sentinel))        ; nothing armed
    (should-not (fboundp 'harness-workbench-cmd/evil))))  ; nothing evaluated

(defvar harness-workbench-tests--generation nil "Handlers of the generation under test.")

(defmacro harness-workbench-tests--generation (&rest body)
  "Run BODY with the command agent replaced by a recording of what it is asked.
`harness-workbench-tests--generated' then answers as the agent would."
  (declare (indent 0))
  `(let ((harness-workbench--command-agent nil) (harness-workbench--command-session nil)
         (harness-workbench-tests--generation nil))
     (cl-letf (((symbol-function 'harness-acp-open)
                (lambda (agent _directory &rest handlers)
                  (setq harness-workbench-tests--generation (cons agent handlers))
                  'session))
               ((symbol-function 'harness-acp-prompt) #'ignore)
               ((symbol-function 'harness-acp-close) #'ignore)
               ((symbol-function 'harness-workbench--emit) #'ignore))
       ,@body)))

(defun harness-workbench-tests--command-argv ()
  "Return the part of the command agent's argv that strips it of tools."
  (let ((argv (harness-acp-agent-command (car harness-workbench-tests--generation))))
    (cl-subseq (member "--tools" argv) 0 2)))

(defun harness-workbench-tests--generated (answer)
  "Deliver ANSWER as the command agent's whole reply, and end its turn."
  (funcall (plist-get (cdr harness-workbench-tests--generation) :on-text) answer)
  (funcall (plist-get (cdr harness-workbench-tests--generation) :on-done) "end_turn"))




;;;; workbench: unified undo journal

(ert-deftest harness-workbench-undo-run-effect ()
  "A journaled run is undone by `harness-workbench-undo' in the buffer it edited."
  (let ((harness-journal nil) (harness-workbench--state 'idle))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "hello\nworld\n")
      (undo-boundary)
      (harness-live-call
       'test (lambda () (interactive) (upcase-region (point-min) (point-max))))
      (should (equal (buffer-string) "HELLO\nWORLD\n"))
      (should (eq (caar harness-journal) 'run))
      (harness-workbench-undo)
      (should (equal (buffer-string) "hello\nworld\n"))
      (should-not harness-journal))))

(ert-deftest harness-workbench-undo-run-survives-truncated-history ()
  "GC dropping the pre-run tail must not strand the journal entry.
When nothing changed since the run, its groups are the list head and
are undone whole even though the recorded tail is gone."
  (let ((harness-journal nil) (harness-workbench--state 'idle))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "aged history\n")
      (undo-boundary)
      (harness-live-call
       'test (lambda () (interactive) (upcase-region (point-min) (point-max))))
      (should (equal (buffer-string) "AGED HISTORY\n"))
      ;; emulate truncate_undo_list: cut the tail in place, head cons intact
      (pcase-let ((`(run ,_ ,pre ,_ ,_) (car harness-journal)))
        (let ((cons buffer-undo-list))
          (while (not (eq (cdr cons) pre)) (setq cons (cdr cons)))
          (setcdr cons nil)))
      (harness-workbench-undo)
      (should (equal (buffer-string) "aged history\n"))
      (should-not harness-journal))))

(ert-deftest harness-workbench-undo-run-tolerates-rebuilt-history ()
  "A rebuilt undo list (buffer revert) drops the entry with a message.
The effect is gone with the revert; undo must not error or strand it."
  (let ((harness-journal nil) (harness-workbench--state 'idle))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "x\n")
      (undo-boundary)
      (harness-live-call
       'test (lambda () (interactive) (upcase-region (point-min) (point-max))))
      (setq buffer-undo-list '(nil))    ; what a revert leaves behind
      (harness-workbench-undo)                      ; no error, entry consumed
      (should-not harness-journal))))

(ert-deftest harness-workbench-undo-empty-journal-message ()
  "With an empty journal and a foreign HEAD, undo explains itself."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (let ((err (should-error (harness-workbench-undo) :type 'user-error)))
      (should (string-match-p "journal is empty" (cadr err))))))

(ert-deftest harness-workbench-journal-skips-effectless-runs ()
  "A run that edits nothing leaves no journal entry."
  (let ((harness-journal nil))
    (with-temp-buffer
      (buffer-enable-undo)
      (harness-live-call 'noop (lambda () (interactive) 'noop))
      (should-not harness-journal))))

(ert-deftest harness-workbench-quick-command-pipeline ()
  "A quick command turn executes immediately on the captured region and is undoable."
  (let ((harness-workbench--current-command nil)
        (harness-workbench--state 'idle) (harness-workbench--changed nil) (harness-journal nil))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "alpha\nbeta\n")
      (undo-boundary)
      (setq harness-workbench--quick-target
            (list :buffer (current-buffer) :point (point-marker)
                  :region (cons (copy-marker (point-min))
                                (copy-marker (point-max)))))
      (harness-workbench-tests--generation
        (harness-workbench--generate "upcase it" "quick command: upcase it")
        (harness-workbench-tests--generated
         (concat "```elisp\n"
                 "(defun harness-workbench-cmd/upcase-it (beg end)\n"
                 "  \"Upcase the region.\"\n"
                 "  (interactive \"r\")\n"
                 "  (upcase-region beg end))\n"
                 "```")))
      (should (equal (buffer-string) "ALPHA\nBETA\n"))
      (should (eq (car harness-workbench--current-command) 'harness-workbench-cmd/upcase-it))
      (should (eq (caar harness-journal) 'run))
      (should (eq harness-workbench--state 'idle))
      (harness-workbench-undo)
      (should (equal (buffer-string) "alpha\nbeta\n")))))

;;;; harness-workbench-extension: extensions that can be taken back

(defvar harness-workbench-tests--map (make-sparse-keymap) "A keymap for extensions to bind in.")
(defvar harness-workbench-tests--hook nil "A hook for extensions to add to.")
(defvar harness-workbench-tests--list '(a) "A list for extensions to add to.")
(defvar harness-workbench-tests--option 1 "An option for extensions to set.")
(defvar harness-workbench-tests--effect nil "What a bare effect did.")
(define-minor-mode harness-workbench-tests-mode "A mode for extensions to switch." :global t)
(defun harness-workbench-tests--advice (&rest _) "An advice for extensions to add." nil)
(defun harness-workbench-tests--advised () "A function for extensions to advise." nil)

(defmacro harness-workbench-tests--with-extensions (&rest body)
  "Run BODY with no extensions defined and a throwaway directory to keep them in."
  (declare (indent 0))
  `(let ((harness-workbench-extension--all nil)
         (harness-workbench-extension-directory (make-temp-file "harness-workbench-tests-extensions" t))
         (warning-suppress-log-types '((harness-workbench))))
     (unwind-protect (progn ,@body)
       (dolist (extension (harness-workbench-extension-list))
         (harness-workbench-extension-off (plist-get extension :name)))
       (delete-directory harness-workbench-extension-directory t))))

(defun harness-workbench-tests--state ()
  "Return everything the test extensions may have changed."
  (list (lookup-key harness-workbench-tests--map (kbd "C-c d")) harness-workbench-tests--option
        (and (memq #'ignore harness-workbench-tests--hook) t) harness-workbench-tests-mode
        harness-workbench-tests--list
        (and (advice-member-p #'harness-workbench-tests--advice 'harness-workbench-tests--advised) t)
        harness-workbench-tests--effect))

(ert-deftest harness-workbench-extension-every-effect-is-taken-back ()
  "Switching an extension off puts each thing it changed back as it was."
  (harness-workbench-tests--with-extensions
    (define-key harness-workbench-tests--map (kbd "C-c d") #'ignore)
    (let ((before (harness-workbench-tests--state)) timer)
      (harness-workbench-extension everything
        "Change one of everything."
        (harness-workbench-key harness-workbench-tests--map "C-c d" #'forward-char)
        (harness-workbench-set 'harness-workbench-tests--option 5)
        (harness-workbench-hook 'harness-workbench-tests--hook #'ignore)
        (harness-workbench-enable 'harness-workbench-tests-mode)
        (harness-workbench-add 'harness-workbench-tests--list 'b)
        (harness-workbench-advice 'harness-workbench-tests--advised :before #'harness-workbench-tests--advice)
        (setq timer (harness-workbench-timer (run-at-time 3600 nil #'ignore)))
        (harness-workbench-effect "a flag" (lambda () (setq harness-workbench-tests--effect t))
                      (lambda () (setq harness-workbench-tests--effect nil))))
      (should (equal (harness-workbench-tests--state)
                     '(forward-char 5 t t (b a) t t)))
      (should (memq timer timer-list))
      (should (equal (plist-get (car (harness-workbench-extension-list)) :state) 'on))
      (should (member "key C-c d runs forward-char"
                      (plist-get (car (harness-workbench-extension-list)) :effects)))
      (harness-workbench-extension-off 'everything)
      (should (equal (harness-workbench-tests--state) before))
      (should-not (memq timer timer-list))
      (should-not (plist-get (car (harness-workbench-extension-list)) :effects))
      ;; on again, then defined anew: the old definition's changes go first
      (harness-workbench-extension-on 'everything)
      (should (= harness-workbench-tests--option 5))
      (harness-workbench-extension everything "Only the option now."
        (harness-workbench-set 'harness-workbench-tests--option 9))
      (should (equal (harness-workbench-tests--state)
                     (cons (car before) (cons 9 (cddr before)))))
      (should (= (length (harness-workbench-extension-list)) 1)))))

(ert-deftest harness-workbench-extension-one-that-signals-is-switched-off-whole ()
  "An extension that fails halfway leaves nothing of itself, and says why."
  (harness-workbench-tests--with-extensions
    (harness-workbench-extension halfway "Fail after the first change."
      (harness-workbench-set 'harness-workbench-tests--option 5)
      (error "No such thing"))
    (should (= harness-workbench-tests--option 1))
    (let ((extension (car (harness-workbench-extension-list))))
      (should (eq (plist-get extension :state) 'broken))
      (should (equal (plist-get extension :error) "No such thing")))
    ;; and an effect has nowhere to be remembered outside an extension
    (should-error (harness-workbench-set 'harness-workbench-tests--option 5))
    ;; a mode named by its library says what was probably meant
    (harness-workbench-extension misnamed "x" (harness-workbench-enable 'harness-workbench-tests))
    (should (string-match-p "did you mean .harness-workbench-tests-mode"
                            (plist-get (cadr (harness-workbench-extension-list)) :error)))))

(ert-deftest harness-workbench-extension-a-deferred-part-waits-and-respects-off ()
  "What waits for a library runs when it loads, unless the extension is off by then."
  (harness-workbench-tests--with-extensions
    (let ((soon (intern (format "harness-workbench-tests-soon-%d" (random 100000))))
          (late (intern (format "harness-workbench-tests-late-%d" (random 100000)))))
      (harness-workbench-extension patient "Wait for two libraries."
        (harness-workbench-after 'subr-x (harness-workbench-add 'harness-workbench-tests--list 'now))
        (harness-workbench-after soon (harness-workbench-set 'harness-workbench-tests--option 5))
        (harness-workbench-after late (harness-workbench-add 'harness-workbench-tests--list 'never)))
      (should (memq 'now harness-workbench-tests--list)) ; already loaded: at once
      (should (= harness-workbench-tests--option 1))
      (provide soon)
      (should (= harness-workbench-tests--option 5))
      (harness-workbench-extension-off 'patient)
      (should (= harness-workbench-tests--option 1))     ; the deferred part is undone too
      (provide late)
      (should-not (memq 'never harness-workbench-tests--list)))))

(ert-deftest harness-workbench-extension-files-load-on-their-own-and-kept-off-stays-off ()
  "A directory of extensions starts whatever one file does; off is remembered."
  (harness-workbench-tests--with-extensions
    (cl-flet ((write (name content)
                (with-temp-file (expand-file-name name harness-workbench-extension-directory)
                  (insert content))))
      (write "a-broken.el" "(harness-workbench-extension broken-file \"x\" (harness-workbench-set")
      (write "b-good.el"
             "(harness-workbench-extension good \"Set the option.\" (harness-workbench-set 'harness-workbench-tests--option 5))")
      (write "c-quiet.el"
             "(harness-workbench-extension quiet \"Add to the list.\" (harness-workbench-add 'harness-workbench-tests--list 'q))"))
    (harness-workbench-extension-load)
    (should (= harness-workbench-tests--option 5))
    (should (memq 'q harness-workbench-tests--list))
    (harness-workbench-extension-keep 'quiet nil)
    (should-not (memq 'q harness-workbench-tests--list))
    (should (equal (harness-workbench-extension-disabled) '(quiet)))
    ;; a new session: the same files, the same choice
    (harness-workbench-extension-off 'good)
    (setq harness-workbench-extension--all nil)
    (harness-workbench-extension-load)
    (should (= harness-workbench-tests--option 5))
    (should-not (memq 'q harness-workbench-tests--list))
    (should (eq (plist-get (cadr (harness-workbench-extension-list)) :state) 'off))
    (harness-workbench-extension-keep 'quiet t)
    (should (memq 'q harness-workbench-tests--list))
    (should-not (harness-workbench-extension-disabled))))

(ert-deftest harness-workbench-extension-a-mode-hook-holds-for-what-is-already-open ()
  "An extension on a mode's hook reaches the open buffers, and leaves them again."
  (harness-workbench-tests--with-extensions
    (let ((code (generate-new-buffer "harness-workbench-tests.el"))
          (text (generate-new-buffer "harness-workbench-tests.txt")))
      (unwind-protect
          (progn
            (with-current-buffer code (delay-mode-hooks (emacs-lisp-mode)))
            (with-current-buffer text (delay-mode-hooks (text-mode)))
            (harness-workbench-extension numbers "Number the lines of programs."
              (harness-workbench-hook 'prog-mode-hook #'display-line-numbers-mode))
            (should (buffer-local-value 'display-line-numbers-mode code))
            (should-not (buffer-local-value 'display-line-numbers-mode text))
            (harness-workbench-extension-off 'numbers)
            (should-not (buffer-local-value 'display-line-numbers-mode code))
            (should-not (memq #'display-line-numbers-mode prog-mode-hook)))
        (kill-buffer code)
        (kill-buffer text)))))

;;;; harness-workbench-pipeline: an extension file is accepted only if it can be taken back

(ert-deftest harness-workbench-refresh-follows-the-extension-files ()
  "An extension file that changed is live at once; one that is gone is taken back."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write
     "workbench.d/five.el"
     "(harness-workbench-extension five \"Five.\" (harness-workbench-set 'harness-workbench-tests--option 5))\n")
    (harness-workbench--refresh '("workbench.d/five.el"))
    (should (= harness-workbench-tests--option 5))
    (harness-workbench-tests--write
     "workbench.d/five.el"
     "(harness-workbench-extension five \"Seven now.\" (harness-workbench-set 'harness-workbench-tests--option 7))\n")
    (harness-workbench--refresh '("workbench.d/five.el"))
    (should (= harness-workbench-tests--option 7))
    (delete-file (expand-file-name "workbench.d/five.el" (harness-workbench--root)))
    (harness-workbench--refresh '("workbench.d/five.el"))
    (should (= harness-workbench-tests--option 1))
    (should-not (harness-workbench-extension-list))))

;;;; harness-workbench-dashboard

(ert-deftest harness-workbench-dashboard-switches-an-extension-off-as-a-commit-undo-takes-back ()
  "Off in the dashboard is off now, kept, committed — and undone like an extension."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write
     "workbench.d/five.el"
     "(harness-workbench-extension five \"Five.\" (harness-workbench-set 'harness-workbench-tests--option 5))\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-q" "-m" "workbench: five")
    (harness-workbench--refresh '("workbench.d/five.el"))
    (save-window-excursion
      (harness-workbench-dashboard)
      (set-buffer "*Workbench*")
      (harness-workbench-tests--card 'five)
      (should (string-search "● five\n     Five." (buffer-string)))
      (harness-workbench-dashboard-toggle)
      (should (= harness-workbench-tests--option 1))
      (should (equal (harness-workbench-dashboard--id) 'five))
      (should (string-search "○ five · off" (buffer-string)))
      (kill-buffer))
    (should (equal (harness-workbench--git "log" "-1" "--format=%s") "workbench: switch five off"))
    (should (equal (harness-workbench-extension-disabled) '(five)))
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
      (harness-workbench-undo))
    (should (= harness-workbench-tests--option 5))
    (should-not (harness-workbench-extension-disabled))
    (harness-workbench-extension-off 'five)))

;;;; harness-tools and harness-workbench-live: Emacs as the agent's tools

(ert-deftest harness-workbench-tools-ask-the-running-emacs ()
  "The asking tools answer from this session, and say so when there is nothing."
  (should (string-match-p "forward-char is a command"
                          (harness-tools--describe '(:symbol "forward-char"))))
  (should (string-match-p "harness-workbench-tests--option is a variable.*\nValue: 1"
                          (harness-tools--describe '(:symbol "harness-workbench-tests--option"))))
  (should (string-match-p "apropos"
                          (harness-tools--describe '(:symbol "harness-workbench-tests-no-such"))))
  (should (string-match-p "command harness-workbench-dashboard — "
                          (harness-tools--apropos '(:pattern "^harness-workbench-dashboard$"))))
  (should (string-match-p "(defun harness-tools--clip"
                          (harness-tools--source '(:symbol "harness-tools--clip"))))
  (should (<= (length (harness-tools--clip (make-string 9000 ?x))) 6010)))

(ert-deftest harness-workbench-tools-eval-acts-where-the-extension-was-made ()
  "Code runs in the buffer asked from, on its region, and undo takes it back."
  (let ((harness-journal nil) (harness-workbench--state 'idle) (harness-workbench-confirm nil))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "hello world")
      (undo-boundary)
      (set-mark 1) (goto-char 6) (activate-mark)
      (let ((transient-mark-mode t)) (harness-live-remember-place))
      (deactivate-mark)
      (let ((target (current-buffer)))
        (with-temp-buffer             ; the agent's call arrives elsewhere
          (should (string-match-p
                   "=> \"HELLO\"\n(ran in buffer"
                   (harness-tools--eval
                    '(:code "(upcase-region (region-beginning) (region-end))
(buffer-substring (region-beginning) (region-end))"))))
          (should (equal (with-current-buffer target (buffer-string))
                         "HELLO world"))))
      (should (eq (caar harness-journal) 'run))
      (harness-workbench-undo)
      (should (equal (buffer-string) "hello world")))))

(ert-deftest harness-workbench-tools-eval-is-screened-and-never-runs-in-the-filter ()
  "Risky code a person declines is not run; a tool call only schedules."
  (let ((harness-confirm-risky-function (lambda () t)) (harness-live--place nil))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) nil)))
      (should-error (harness-tools--eval '(:code "(delete-file \"/nope\")")))))
  (let ((harness-live--place (harness-live-place))
        (tool (cl-find "eval" harness-tools :test #'equal
                       :key (lambda (tool) (plist-get tool :name))))
        scheduled said)
    (cl-letf ((harness-workbench-tests--put-off t)
              (harness-live--waiting nil) (harness-live--timer nil)
              ((symbol-function 'run-at-time)
               (lambda (_time _repeat function &rest args)
                 (push (lambda () (apply function args)) scheduled))))
      (funcall (plist-get tool :call) '(:code "(+ 1 2)")
               (lambda (text &optional failed) (setq said (list text failed))))
      (should-not said)                 ; nothing ran on the caller's stack
      (let ((harness-live--place nil)) (funcall (car scheduled))))
    (should (string-match-p "=> 3" (car said)))
    (should-not (cadr said))))

;;;; workbench: one way in

(ert-deftest harness-workbench-an-extension-says-where-it-was-made ()
  "The extension carries the buffer and the region; the commit keeps only the extension."
  (harness-workbench-tests--with-repo
    (let (sent)
      (cl-letf (((symbol-function 'harness-chat-submit)
                 (lambda (_buffer text shown)
                   (setq sent (append sent (list text shown)))))
                ((symbol-function 'harness-chat-attach)
                 (lambda (_buffer label _block) (push label sent))))
        (unwind-protect
            (with-temp-buffer
              (insert "some text")
              (set-mark 1) (goto-char 5)
              (let ((transient-mark-mode t) (mark-active t))
                (harness-workbench "make this louder"))
              (should (eq (plist-get harness-live--place :buffer) (current-buffer)))
              (should (plist-get harness-live--place :region)))
          (harness-workbench--cleanup)))
      (should (string-match-p "1-1\\'" (car sent)))   ; the region went along
      (should (string-match-p "\\`make this louder\n\n\\[Asked from the buffer"
                              (cadr sent)))
      (should (equal (caddr sent) "make this louder")))))

(ert-deftest harness-workbench-setup-adds-only-what-is-missing ()
  "Setup has init.el load the extensions and applies the keys, once."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "init.el" ";;; mine\n(setq my-thing 1)\n")
    (let ((bound (lookup-key global-map (kbd "C-c g"))))
      (unwind-protect
          (progn
            ;; an extension with nowhere to be kept would be gone at restart
            (delete-directory harness-workbench-extension-directory t)
            (should-error (harness-workbench--turn-starting "an extension") :type 'user-error)
            (harness-workbench-setup)
            (should (string-match-p
                     "(setq my-thing 1)\n\n;; Extensions applied.*\n(setq harness-workbench-extension-directory\n.*\n(require 'harness-workbench-extension)\n(harness-workbench-extension-load)\n\\'"
                     (harness-workbench-tests--read "init.el")))
            (should (eq (lookup-key global-map (kbd "C-c g")) 'harness-workbench-command-map))
            (should (equal (harness-workbench--git "log" "-1" "--format=%s") "workbench: setup"))
            (harness-workbench-setup)
            (should (equal (harness-workbench--git "rev-list" "--count" "HEAD") "1"))
            ;; and panic takes even that back, for the session
            (cl-letf (((symbol-function 'harness-workbench--cleanup) #'ignore))
              (harness-workbench-panic))
            (should (equal (lookup-key global-map (kbd "C-c g")) bound)))
        (define-key global-map (kbd "C-c g") bound)))))



;;;; What the review of 0.16 found, each as the test that would have caught it

(ert-deftest harness-workbench-extension-two-on-one-thing-come-off-in-either-order ()
  "Two extensions on one key and one option leave what was there, whichever goes first."
  (dolist (first '(early late))
    (harness-workbench-tests--with-extensions
      (define-key harness-workbench-tests--map (kbd "C-c d") nil)
      (harness-workbench-extension early "First." (harness-workbench-key harness-workbench-tests--map "C-c d" #'forward-char)
        (harness-workbench-set 'harness-workbench-tests--option 80))
      (harness-workbench-extension late "Second." (harness-workbench-key harness-workbench-tests--map "C-c d" #'backward-char)
        (harness-workbench-set 'harness-workbench-tests--option 100))
      (harness-workbench-extension-off first)
      ;; the one still on is what holds
      (should (eq (lookup-key harness-workbench-tests--map (kbd "C-c d"))
                  (if (eq first 'early) #'backward-char #'forward-char)))
      (should (= harness-workbench-tests--option (if (eq first 'early) 100 80)))
      (harness-workbench-extension-off (if (eq first 'early) 'late 'early))
      (should-not (lookup-key harness-workbench-tests--map (kbd "C-c d")))
      (should (= harness-workbench-tests--option 1)))))

(ert-deftest harness-workbench-extension-a-deferred-part-does-not-outlive-its-extension ()
  "Redefined or forgotten, an extension's deferred part stays out when the library loads."
  (harness-workbench-tests--with-extensions
    (let ((feature (intern (format "harness-workbench-tests-late-%d" (random 100000))))
          (file (expand-file-name "gone.el" harness-workbench-extension-directory)))
      (harness-workbench-extension redefined "Once." (harness-workbench-after feature (harness-workbench-add 'harness-workbench-tests--list 'old)))
      (harness-workbench-extension redefined "Again." (harness-workbench-after feature (harness-workbench-add 'harness-workbench-tests--list 'new)))
      (with-temp-file file
        (insert (format "(harness-workbench-extension gone \"x\" (harness-workbench-after '%s (harness-workbench-add 'harness-workbench-tests--list 'gone)))" feature)))
      (harness-workbench-extension-load-file file)
      (harness-workbench-extension-forget-file file)
      (provide feature)
      (should (memq 'new harness-workbench-tests--list))
      (should-not (memq 'old harness-workbench-tests--list))
      (should-not (memq 'gone harness-workbench-tests--list)))))

(ert-deftest harness-workbench-extension-a-change-that-signals-halfway-is-still-taken-back ()
  "The way back is noted before the change is made."
  (harness-workbench-tests--with-extensions
    (harness-workbench-extension half "Fail inside one effect."
      (harness-workbench-effect "a flag, then a failure"
                    (lambda () (setq harness-workbench-tests--effect t) (error "Halfway"))
                    (lambda () (setq harness-workbench-tests--effect nil))))
    (should-not harness-workbench-tests--effect)
    (should (eq (plist-get (car (harness-workbench-extension-list)) :state) 'broken))))

(ert-deftest harness-workbench-extension-a-mode-hook-lets-go-of-buffers-opened-since ()
  "Off, an extension leaves the buffers it reached — and no others."
  (harness-workbench-tests--with-extensions
    (let ((mine (generate-new-buffer "harness-workbench-tests-mine.el"))
          later)
      (unwind-protect
          (progn
            (with-current-buffer mine
              (delay-mode-hooks (emacs-lisp-mode))
              (display-line-numbers-mode 1)) ; on before the extension: not its
            (harness-workbench-extension numbers "Number the lines of programs."
              (harness-workbench-hook 'prog-mode-hook #'display-line-numbers-mode))
            (setq later (generate-new-buffer "harness-workbench-tests-later.el"))
            (with-current-buffer later (emacs-lisp-mode))
            (should (buffer-local-value 'display-line-numbers-mode later))
            (harness-workbench-extension-off 'numbers)
            (should-not (buffer-local-value 'display-line-numbers-mode later))
            (should (buffer-local-value 'display-line-numbers-mode mine)))
        (kill-buffer mine)
        (when later (kill-buffer later))))))

(ert-deftest harness-workbench-extension-a-damaged-off-file-and-a-symlinked-path-do-no-harm ()
  "A list of extensions kept off that is not a list keeps nothing off."
  (harness-workbench-tests--with-extensions
    (with-temp-file (harness-workbench-extension-off-file) (insert "<<<<<<< HEAD\n(a)\n"))
    (should-not (harness-workbench-extension-disabled))
    (harness-workbench-extension fine "Still on." (harness-workbench-set 'harness-workbench-tests--option 5))
    (should (= harness-workbench-tests--option 5))
    ;; and an extension is forgotten by the file it is, however that is spelled
    (let* ((file (expand-file-name "linked.el" harness-workbench-extension-directory))
           (link (make-temp-file "harness-workbench-tests-link")))
      (with-temp-file file
        (insert "(harness-workbench-extension linked \"x\" (harness-workbench-add 'harness-workbench-tests--list 'linked))"))
      (delete-file link)
      (make-symbolic-link harness-workbench-extension-directory link)
      (unwind-protect
          (progn
            (harness-workbench-extension-load-file (expand-file-name "linked.el" link))
            (should (memq 'linked harness-workbench-tests--list))
            (harness-workbench-extension-forget-file file)
            (should-not (memq 'linked harness-workbench-tests--list)))
        (delete-file link)))))

(ert-deftest harness-workbench-lint-reads-an-extension-file-for-what-has-no-way-back ()
  "Anything changed where it stands is named; what is only defined is not."
  (cl-flet ((problems (form) (harness-workbench-validate--at-top form)))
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
                    ((harness-workbench-after 'org (and x (advice-add 'f :around #'g))))
                    ((foo-mode 1)) ((foo-mode))))
      (should (problems `(harness-workbench-extension w "d" ,@body))))
    (dolist (body '(((harness-workbench-key global-map "C-c d" #'f)
                     (harness-workbench-timer (run-at-time 1 nil #'f)))
                    ((let ((n 0)) (setq n (1+ n)) (harness-workbench-set 'x n)))
                    ((dolist (h hooks) (harness-workbench-hook h #'f)))
                    ((when (foo-mode) (harness-workbench-set 'x 1)))
                    ((harness-workbench-effect "x" (lambda () (setq a 1)) (lambda () (setq a 0))))))
      (should-not (problems `(harness-workbench-extension w "d" ,@body))))))



(ert-deftest harness-workbench-validate-refuses-what-waits-for-the-package-it-would-load ()
  "A theme or a mode deferred until its own freshly installed package loads never comes."
  (let ((file (make-temp-file "harness-workbench-extension" nil ".el" "\
(use-package doom-themes :ensure t :defer t)
(use-package doom-modeline :ensure t :defer t)
(use-package markdown-mode :ensure t :defer t)
(harness-workbench-extension dark
  \"Dark.\"
  (harness-workbench-after 'doom-themes
    (harness-workbench-effect \"theme\" (lambda () (load-theme 'doom-molokai t)) #'ignore))
  (harness-workbench-after 'doom-modeline (harness-workbench-enable 'doom-modeline-mode))
  (harness-workbench-after 'markdown-mode
    (harness-workbench-key markdown-mode-map \"<f6>\" #'ignore))
  (harness-workbench-after 'org (harness-workbench-enable 'org-indent-mode)))")))
    (unwind-protect
        (let ((why (harness-workbench-validate-reversible file)))
          (should (= (length why) 2))
          (should (string-match-p "doom-themes.*the theme" (car why)))
          (should (string-match-p "doom-modeline-mode" (cadr why))))
      (delete-file file))))

(ert-deftest harness-workbench-packages-a-half-unpacked-package-is-installed-again ()
  "A package whose install was interrupted is reinstalled; a whole one is left alone."
  (require 'harness-workbench-packages)
  (let* ((package-user-dir (make-temp-file "harness-workbench-elpa" t))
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
          (harness-workbench-packages-mend-broken)
          (should (equal again '(broken))))
      (delete-directory package-user-dir t))))

(ert-deftest harness-workbench-tools-look-says-what-each-window-shows ()
  "The agent is told which windows there are, what they show and which is selected."
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (rename-buffer "harness-workbench-look-a" t)
      (insert "alpha text")
      (switch-to-buffer (current-buffer))
      (let ((other (split-window)))
        (with-temp-buffer
          (rename-buffer "harness-workbench-look-b" t)
          (insert "beta text")
          (set-window-buffer other (current-buffer))
          (let ((seen (harness-tools--look nil)))
            (should (string-match-p "\\[1\\] (selected) harness-workbench-look-a" seen))
            (should (string-match-p "alpha text" seen))
            (should (string-match-p "\\[2\\] harness-workbench-look-b" seen))
            (should (string-match-p "beta text" seen))))))))







(ert-deftest harness-workbench-a-library-a-new-package-replaces-is-loaded-again ()
  "What was loaded from elsewhere is loaded from the package that now has it."
  (let* ((old (make-temp-file "harness-workbench-tests-old" t))
         (package-user-dir (make-temp-file "harness-workbench-tests-elpa" t))
         (new (expand-file-name "shadowed-1.0" package-user-dir))
         (load-path (list old)))
    (unwind-protect
        (progn
          (make-directory new)
          (dolist (version `((,old . 1) (,new . 2)))
            (with-temp-file (expand-file-name "harness-workbench-tests-shadowed.el" (car version))
              (insert (format "(defun harness-workbench-tests-shadowed () %d)\n\
(provide 'harness-workbench-tests-shadowed)\n" (cdr version)))))
          (require 'harness-workbench-tests-shadowed)
          (push new load-path)
          (harness-workbench-packages-reload-shadowed)
          (should (= (harness-workbench-tests-shadowed) 2)))
      (setq features (delq 'harness-workbench-tests-shadowed features))
      (fmakunbound 'harness-workbench-tests-shadowed)
      (delete-directory old t)
      (delete-directory package-user-dir t))))

(ert-deftest harness-workbench-an-extension-can-be-made-in-a-configuration-that-was-copied ()
  "A tracked file with a new date and the same text does not stop the snapshot."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "init.el" ";; nothing yet\n")
    (harness-workbench--git "add" "init.el")
    (harness-workbench--git "commit" "-qm" "a configuration")
    (set-file-times (expand-file-name "init.el" (harness-workbench--root)) (time-add nil 3600))
    (harness-workbench--snapshot)
    (should (equal harness-workbench--pre "HEAD"))))

(ert-deftest harness-workbench-validation-refuses-a-package-that-was-not-installed ()
  "`use-package' only warns when an install fails; the start is not clean."
  (should (equal (harness-workbench-validate--refusal
                  "Loading init.el...\nError (use-package): Failed to install \
doom-themes: Package ‘doom-themes’ is unavailable\n")
                 "Failed to install doom-themes: Package ‘doom-themes’ is unavailable"))
  (should-not (harness-workbench-validate--refusal "Loading init.el...\nPackage refresh done")))

(ert-deftest harness-workbench-validation-refuses-an-extension-with-no-way-back ()
  "The refusal reaches the agent as a verdict, before anything is loaded."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "workbench.d/slow.el"
                        "(add-hook 'post-command-hook #'ignore)\n")
    (harness-workbench-tests--write "mod.el" "(add-hook 'x #'ignore)\n")
    (let ((harness-workbench--changed '("workbench.d/slow.el" "mod.el")) verdict)
      (cl-letf (((symbol-function 'harness-workbench--judged) (lambda (it) (setq verdict it))))
        (harness-workbench--validate))
      (should-not (car verdict))
      (should (string-match-p "`add-hook' at the top level" (cdr verdict)))
      ;; outside the extensions nothing is asked of old code — but a hook that
      ;; runs on every key is named wherever it is
      (should (equal harness-workbench--cautions '(post-command-hook))))))

(ert-deftest harness-workbench-batch-validation-is-this-emacs-and-fails-an-extension-that-would-not-start ()
  "The other Emacs is told where the configuration lives; an extension that signals fails it."
  (harness-workbench-tests--with-repo
    (let ((user-emacs-directory (harness-workbench--root)))
      (should (equal (cadr (harness-workbench-validate--like-here))
                     `(setq user-emacs-directory ,(harness-workbench--root))))
      (harness-workbench-tests--write "early-init.el" "(setq harness-workbench-tests-early t)\n")
      (should (member `(load ,(expand-file-name "early-init.el" (harness-workbench--root)) nil t)
                      (harness-workbench-validate--like-here)))
      ;; the extensions are found because the directory is, not because init says
      (harness-workbench-tests--write "init.el" "(require 'harness-workbench-extension)\n(harness-workbench-extension-load)\n")
      (harness-workbench-tests--write "workbench.d/bad.el"
                          "(harness-workbench-extension bad \"x\" (error \"Not today\"))\n")
      (let ((harness-workbench--changed '("workbench.d/bad.el")) (harness-workbench-validate 'batch) verdict)
        (setq harness-workbench--state 'validating)
        (cl-letf (((symbol-function 'harness-workbench--judged)
                   (lambda (it) (setq verdict it))))
          (harness-workbench--validate)
          (with-timeout (30 (error "Validation never answered"))
            (while (not verdict) (accept-process-output nil 0.05))))
        (should-not (car verdict))
        (should (string-match-p "Not today" (cdr verdict)))))))

(ert-deftest harness-workbench-validation-finds-what-an-extension-names-that-is-not-there ()
  "An extension that loads but calls a function nobody defined goes back to the agent."
  (harness-workbench-tests--with-repo
    (let ((user-emacs-directory (harness-workbench--root)))
      (harness-workbench-tests--write "init.el" "(require 'harness-workbench-extension)\n(harness-workbench-extension-load)\n")
      (harness-workbench-tests--write
       "workbench.d/wrap.el"
       ";;; -*- lexical-binding: t; -*-
(defun harness-workbench-tests-wrap () (setq-local harness-workbench-tests-nothing t) (harness-workbench-tests-no-such-function 1))
(harness-workbench-extension wrap \"Wrap.\" (harness-workbench-hook 'text-mode-hook #'harness-workbench-tests-wrap))\n")
      (let ((harness-workbench--changed '("workbench.d/wrap.el")) (harness-workbench-validate 'batch) verdict)
        (setq harness-workbench--state 'validating)
        (cl-letf (((symbol-function 'harness-workbench--judged)
                   (lambda (it) (setq verdict it))))
          (harness-workbench--validate)
          (with-timeout (30 (error "Validation never answered"))
            (while (not verdict) (accept-process-output nil 0.05))))
        (should-not (car verdict))
        (should (string-match-p "harness-workbench-tests-no-such-function.*not known to be defined"
                                (cdr verdict)))
        ;; and nothing was left behind by the compiling
        (should-not (file-exists-p (expand-file-name "workbench.d/wrap.elc" (harness-workbench--root))))))))

(ert-deftest harness-workbench-a-verdict-for-a-change-no-longer-pending-is-nobodys ()
  "Quitting while a change is checked stops the check and forgets the change."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "init.el" "(sleep-for 30)\n")
    (let ((harness-workbench--changed '("init.el")) (harness-workbench-validate 'batch) judged)
      (setq harness-workbench--state 'validating)
      (cl-letf (((symbol-function 'harness-workbench--judged) (lambda (_) (setq judged t))))
        (harness-workbench--validate)
        (let ((child (lambda () (cl-find "harness-workbench-validate" (process-list)
                                         :key #'process-name :test #'string-prefix-p))))
          (should (functionp harness-workbench--validation))
          (should (funcall child))
          (harness-workbench--abandon)
          (should-not (funcall child))
          (accept-process-output nil 0.2)))
      (should-not judged)
      (should-not harness-workbench--changed)
      (should (eq harness-workbench--state 'idle)))))

(ert-deftest harness-workbench-only-what-is-the-agents-is-committed-or-deleted ()
  "A file that merely appeared during a turn is not the agent's."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "init.el" ";; base\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (harness-workbench--snapshot)
    (harness-workbench-tests--write "elpa/foo-1.0/foo.el" "(setq harness-workbench-tests-foo t)\n")
    (harness-workbench-tests--write "auto-save-list/.saves-1" "x\n")
    (harness-workbench-tests--write "workbench.d/w.el" "(harness-workbench-extension w \"W.\")\n")
    (harness-workbench-tests--agent-writes "extra.el" "(defvar harness-workbench-tests-extra 1)\n")
    (harness-workbench--detect-changes)
    (should (equal (sort (copy-sequence harness-workbench--changed) #'string<)
                   '("extra.el" "workbench.d/w.el")))
    (setq harness-workbench--state 'reviewing)
    (harness-workbench-reject)
    (should (file-exists-p (expand-file-name "elpa/foo-1.0/foo.el" (harness-workbench--root))))
    (should (file-exists-p (expand-file-name "auto-save-list/.saves-1" (harness-workbench--root))))
    (should-not (file-exists-p (expand-file-name "extra.el" (harness-workbench--root))))))

(ert-deftest harness-workbench-undo-gives-back-the-file-as-it-was-before-the-extension ()
  "What was uncommitted in a file before the extension survives taking the extension back."
  (harness-workbench-tests--with-repo
    (let ((harness-workbench-confirm nil))
      (harness-workbench-tests--write "init.el" ";; base\n")
      (harness-workbench--git "add" "-A")
      (harness-workbench--git "commit" "-qm" "base")
      (harness-workbench-tests--write "init.el" ";; base\n;; mine, not committed\n")
      (harness-workbench--snapshot)
      (harness-workbench-tests--write "init.el" ";; base\n;; mine, not committed\n;; the agent's\n")
      (harness-workbench--detect-changes)
      (setq harness-workbench--request "add a line" harness-workbench--state 'reviewing
            harness-workbench--verdict '(t . "ok"))
      (cl-letf (((symbol-function 'harness-workbench--refresh) #'ignore))
        (harness-workbench-apply)
        (should (equal (harness-workbench--git "log" "-1" "--format=%s") "workbench: add a line"))
        (harness-workbench-undo))
      (should (equal (harness-workbench-tests--read "init.el")
                     ";; base\n;; mine, not committed\n"))
      (should (equal (harness-workbench--git "log" "--format=%s") "base"))
      ;; and nothing is left behind to say there was an extension
      (should (string-empty-p (harness-workbench--git "for-each-ref" "refs/workbench"))))))

(ert-deftest harness-workbench-a-config-in-a-larger-repository-is-told-apart ()
  "The configuration may be one directory of a repository; paths stay its own."
  (let* ((outer (make-temp-file "harness-workbench-tests-outer" t))
         (harness-workbench-config-root (expand-file-name "emacs/" outer))
         (harness-workbench-extension-directory (expand-file-name "workbench.d" harness-workbench-config-root))
         (harness-workbench-extension--all nil) (harness-workbench-extension--on nil) (harness-journal nil)
         (harness-workbench--changed nil) (harness-workbench--created nil) (harness-workbench--pre nil)
         (harness-workbench--pre-untracked nil) (harness-workbench--state 'idle)
         (warning-suppress-log-types '((harness-workbench)))
         (bound (lookup-key global-map (kbd "C-c g"))))
    (unwind-protect
        (let ((default-directory (file-name-as-directory outer)))
          (make-directory harness-workbench-config-root)
          (call-process "git" nil nil nil "init" "-q")
          (call-process "git" nil nil nil "config" "user.email" "t@t")
          (call-process "git" nil nil nil "config" "user.name" "t")
          (with-temp-file (expand-file-name "emacs/init.el" outer) (insert ";; mine\n"))
          (with-temp-file (expand-file-name "other.txt" outer) (insert "x\n"))
          (call-process "git" nil nil nil "add" "-A")
          (call-process "git" nil nil nil "commit" "-qm" "base")
          (harness-workbench-setup)
          (should-not (file-exists-p (expand-file-name ".git" harness-workbench-config-root)))
          (should (file-exists-p (expand-file-name ".gitignore" harness-workbench-config-root)))
          (with-temp-file (expand-file-name "other.txt" outer) (insert "y\n"))
          (harness-workbench--snapshot)
          (with-temp-file (expand-file-name "init.el" harness-workbench-config-root)
            (insert ";; changed\n"))
          (harness-workbench--detect-changes)
          (should (equal harness-workbench--changed '("init.el"))))
      (dolist (extension (harness-workbench-extension-list)) (harness-workbench-extension-off (plist-get extension :name)))
      (define-key global-map (kbd "C-c g") bound)
      (delete-directory outer t))))

(ert-deftest harness-workbench-an-extension-git-would-ignore-is-refused-at-the-start ()
  "An extension directory git ignores would be written to and never noticed."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write ".gitignore" "/*\n!init.el\n")
    (should-error (harness-workbench--turn-starting "an extension") :type 'user-error)))

(ert-deftest harness-workbench-a-turn-that-cannot-be-taken-in-is-not-left-running ()
  "Git refusing at the end of a turn must not leave the turn looking alive."
  (let ((harness-workbench--state 'thinking) (harness-workbench--changed nil) )
    (cl-letf (((symbol-function 'harness-workbench--detect-changes)
               (lambda () (error "Unable to create index.lock"))))
      (harness-workbench--finish-turn "end_turn"))
    ;; over, and what it wrote is still to be looked at, not forgotten
    (should (eq harness-workbench--state 'reviewing))
    (cl-letf (((symbol-function 'harness-workbench--detect-changes) #'ignore))
      (should-error (harness-workbench-diff) :type 'user-error))
    (should (eq harness-workbench--state 'idle))))

(ert-deftest harness-workbench-what-could-slow-emacs-is-shown-before-it-is-applied ()
  "Not mentioned afterwards, and not asked in a way a stray key could answer."
  (let ((harness-workbench-confirm nil) (harness-permissions '((workbench :confirm t)))
        (harness-workbench--state 'validating)
        (harness-workbench--cautions '(post-command-hook))
        applied shown)
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) (error "Asked")))
              ((symbol-function 'harness-workbench-apply) (lambda () (setq applied t)))
              ((symbol-function 'harness-workbench--show-diff) (lambda () (setq shown t))))
      (harness-workbench--judged '(t . "ok")))
    (should shown)
    (should-not applied)))


(ert-deftest harness-workbench-tools-leave-the-persons-point-where-it-is ()
  "Code acts where the extension was made; the cursor does not jump under their hands."
  (let ((harness-journal nil) (harness-workbench-confirm nil))
    (with-temp-buffer
      (insert "hello world")
      (goto-char 3)
      (harness-live-remember-place)
      (goto-char 9)                     ; they went on typing elsewhere
      (harness-tools--describe '(:key "C-f"))
      (should (= (point) 9))
      (should (string-match-p "=> 3" (harness-tools--eval '(:code "(point)"))))
      (should (= (point) 9))
      (should-not mark-active))))

(ert-deftest harness-workbench-a-quick-command-is-run-from-the-event-loop ()
  "What was generated is not evaluated in the filter that delivered it."
  (let ((harness-workbench--current-command nil) (harness-journal nil)

        (harness-live--waiting nil) (harness-live--timer nil)
        (harness-workbench-tests--put-off t) waiting)
    (cl-letf (((symbol-function 'run-at-time)
               (lambda (_time _repeat function &rest args)
                 (push (lambda () (apply function args)) waiting))))
      (harness-workbench-tests--generation
        (harness-workbench--generate "noop" "quick command: noop")
        (harness-workbench-tests--generated "(defun harness-workbench-cmd/late () (interactive) 'run)")
        (should-not harness-workbench--current-command)       ; the filter only scheduled it
        (funcall (car waiting))))
    (should (eq (car harness-workbench--current-command) 'harness-workbench-cmd/late))))





(ert-deftest harness-workbench-dashboard-says-what-is-and-waits-its-turn ()
  "An extension that cannot be switched on is not reported as on; nothing moves mid-change."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "workbench.d/bad.el" "(harness-workbench-extension bad \"Bad.\" (error \"No\"))\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "workbench: bad")
    (harness-workbench--refresh '("workbench.d/bad.el"))
    (save-window-excursion
      (harness-workbench-dashboard)
      (set-buffer "*Workbench*")
      (harness-workbench-tests--card 'bad)
      (should (string-search "✗ bad · failed\n     No" (buffer-string)))
      (let (said)
        (cl-letf (((symbol-function 'message)
                   (lambda (format &rest args) (setq said (apply #'format format args)))))
          (harness-workbench-dashboard-toggle)
          (should (string-match-p "could not be switched on: No" said))
          (harness-workbench-dashboard-toggle)))            ; nothing new to commit: no error
      (setq harness-workbench--state 'reviewing)
      (should-error (harness-workbench-dashboard-toggle) :type 'user-error)
      (kill-buffer))))

(ert-deftest harness-workbench-validation-accepts-an-extension-that-names-its-libraries ()
  "What a library defines is not missing when the extension waits for it or requires it."
  (harness-workbench-tests--with-repo
    (let ((user-emacs-directory (harness-workbench--root)))
      ;; an init that compiles someone else's untidy file is not the extension's fault
      (harness-workbench-tests--write "other.el" "(defun harness-workbench-tests-other () (harness-workbench-tests-nowhere))\n")
      (harness-workbench-tests--write
       "init.el"
       (format "(require 'harness-workbench-extension)\n(require 'bytecomp)
(let ((byte-compile-dest-file-function (lambda (_) %S)))
  (byte-compile-file %S))\n(harness-workbench-extension-load)\n"
               (expand-file-name "other.elc" (harness-workbench--root))
               (expand-file-name "other.el" (harness-workbench--root))))
      (harness-workbench-tests--write
       "workbench.d/org-key.el"
       ";;; -*- lexical-binding: t; -*-
(defun harness-workbench-tests-omit () (interactive) (require 'dired-x) (dired-omit-mode 1))
(harness-workbench-extension org-key \"A key in Org.\"
  (harness-workbench-after 'org
    (harness-workbench-key org-mode-map \"C-c d\" #'org-toggle-checkbox)))\n")
      (let ((harness-workbench--changed '("workbench.d/org-key.el")) (harness-workbench-validate 'batch) verdict
            (before (directory-files temporary-file-directory nil "\\`harness-workbench-validate")))
        (setq harness-workbench--state 'validating)
        (cl-letf (((symbol-function 'harness-workbench--judged)
                   (lambda (it) (setq verdict it))))
          (harness-workbench--validate)
          (with-timeout (60 (error "Validation never answered"))
            (while (not verdict) (accept-process-output nil 0.05))))
        (should (equal verdict '(t . "the config starts cleanly")))
        (should (equal (directory-files temporary-file-directory nil "\\`harness-workbench-validate")
                       before))))))

(ert-deftest harness-workbench-lint-knows-a-definition-and-a-local-when-it-sees-one ()
  "Definitions by any name pass; what is done to something made here passes."
  (cl-flet ((problems (form) (harness-workbench-validate--at-top form "/nowhere/w.el")))
    (dolist (form '((defvar-keymap my-map "a" #'ignore)
                    (transient-define-prefix my-menu () "Menu.")
                    (define-skeleton my-skel "S." nil "x")
                    (easy-menu-define my-menu-var nil "M." '("x"))
                    (put 'my-cmd 'repeat-map 'my-map)
                    (harness-workbench-extension w "d"
                      (let ((map (make-sparse-keymap)))
                        (define-key map "a" #'ignore)
                        (harness-workbench-key global-map "C-c m" map)))
                    (harness-workbench-extension w "d"
                      (when-let* ((value (getenv "X"))) (setq value (upcase value))
                                 (harness-workbench-set 'x value)))))
      (should-not (problems form)))
    (dolist (form '((defalias 'yes-or-no-p 'y-or-n-p)
                    (defun forward-char () nil)
                    (harness-workbench-extension w "d" (mapc (lambda (k) (global-set-key k #'ignore)) keys))
                    (harness-workbench-extension w "d" (funcall #'global-set-key "a" #'ignore))
                    (harness-workbench-extension w "d" (set 'x 1))
                    (harness-workbench-extension w "d" (setf (alist-get 'a some-alist) 1))
                    (harness-workbench-extension w "d" (put 'x 'y 1))
                    (harness-workbench-extension w "d" (set-face-attribute 'default nil :height 120))
                    (harness-workbench-extension w "d" (load "x"))))
      (should (problems form)))))

(ert-deftest harness-workbench-extension-what-is-changed-last-is-taken-back-first ()
  "A deferred part lands after extensions switched on since, and is undone as the latest."
  (harness-workbench-tests--with-extensions
    (let ((feature (intern (format "harness-workbench-tests-order-%d" (random 100000)))))
      (harness-workbench-extension early "Sets it when the library loads."
        (harness-workbench-after feature (harness-workbench-set 'harness-workbench-tests--option 1000)))
      (harness-workbench-extension late "Sets it now." (harness-workbench-set 'harness-workbench-tests--option 2000))
      (provide feature)
      (should (= harness-workbench-tests--option 1000))
      (harness-workbench-extension-off 'late)
      (should (= harness-workbench-tests--option 1000)) ; early is still on, and still holds
      (harness-workbench-extension-off 'early)
      (should (= harness-workbench-tests--option 1)))))

(ert-deftest harness-workbench-tools-eval-may-move-a-cursor-that-is-still-there ()
  "\"Go to the end\" is a fair extension — for someone who has not moved on."
  (let ((harness-journal nil) (harness-workbench-confirm nil))
    (with-temp-buffer
      (insert "hello world")
      (goto-char 3)
      (harness-live-remember-place)
      (harness-tools--eval '(:code "(goto-char (point-max))"))
      (should (= (point) (point-max))))))

(ert-deftest harness-workbench-undo-says-when-it-cannot-give-back-what-was-not-committed ()
  "An extension commit amended since has lost the note of what the files were before."
  (harness-workbench-tests--with-repo
    (let ((harness-workbench-confirm nil) asked)
      (harness-workbench-tests--write "init.el" ";; base\n")
      (harness-workbench--git "add" "-A")
      (harness-workbench--git "commit" "-qm" "base")
      (harness-workbench-tests--write "init.el" ";; base\n;; mine\n")
      (harness-workbench--snapshot)
      (harness-workbench-tests--write "init.el" ";; base\n;; mine\n;; the agent's\n")
      (harness-workbench--detect-changes)
      (setq harness-workbench--request "add a line" harness-workbench--state 'reviewing harness-workbench--verdict '(t . "ok"))
      (cl-letf (((symbol-function 'harness-workbench--refresh) #'ignore)
                ((symbol-function 'y-or-n-p) (lambda (prompt) (setq asked prompt) nil)))
        (harness-workbench-apply)
        (harness-workbench--git "commit" "-q" "--amend" "--no-edit" "--date=2001-01-01T00:00:00")
        (should-error (harness-workbench-undo) :type 'user-error))
      (should (string-match-p "changed after workbench made it" asked))
      (should (equal (harness-workbench-tests--read "init.el") ";; base\n;; mine\n;; the agent's\n")))))

(ert-deftest harness-workbench-keyboard-review-and-empty-dashboard ()
  (with-temp-buffer
    (harness-workbench-dashboard-mode)
    (should (eq (key-binding "N") #'harness-workbench-dashboard-request))
    (should (eq (key-binding "a") #'harness-workbench-apply))
    (should (eq (key-binding "?") #'harness-ui-choose))
    (should-not (assoc "Forget" (harness-ui-available)))
    (should (eq (key-binding "n") #'harness-workbench-dashboard-next))
    (should (eq (key-binding (kbd "TAB")) #'harness-workbench-dashboard-fold))
    (let ((inhibit-read-only t))
      (harness-workbench-dashboard--card 'first "first")
      (harness-workbench-dashboard--card "init.el" "init.el")
      (setq harness-workbench-dashboard--rows (nreverse harness-workbench-dashboard--rows)))
    (harness-workbench-tests--card 'first)
    (should (assoc "Toggle" (harness-ui-available)))
    (harness-workbench-dashboard-next)
    (should-not (assoc "Toggle" (harness-ui-available)))
    (should (assoc "Adopt as extensions" (harness-ui-available)))
    (harness-workbench-dashboard-next)
    (should (equal (harness-workbench-dashboard--id) "init.el"))
    (harness-workbench-dashboard-previous)
    (should (equal (harness-workbench-dashboard--id) 'first)))
  (with-temp-buffer
    (harness-workbench-diff-mode)
    (let ((harness-workbench--state 'idle))
      (should-not (assoc "Apply change" (harness-ui-available)))
      (setq harness-workbench--state 'reviewing)
      (should (assoc "Apply change" (harness-ui-available)))
      (should (eq (key-binding (kbd "C-n")) #'diff-hunk-next))
      (should (eq (key-binding (kbd "C-c ?")) #'harness-ui-choose)))))

(ert-deftest harness-workbench-dashboard-rechecks-file-after-confirmation ()
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "workbench.d/five.el" "(harness-workbench-extension five \"Five.\" (ignore))\n")
    (harness-workbench--refresh '("workbench.d/five.el"))
    (with-temp-buffer
      (harness-workbench-dashboard-mode)
      (harness-workbench-dashboard--draw)
      (harness-workbench-tests--card 'five)
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (_) (harness-workbench-tests--write "workbench.d/five.el" ";; changed\n") t)))
        (should-error (harness-workbench-dashboard-forget) :type 'user-error))
      (should (equal ";; changed\n" (harness-workbench-tests--read "workbench.d/five.el")))
      (let ((harness-workbench-extension--all nil))
        (should-error (harness-workbench-dashboard--extension) :type 'user-error)))))

(ert-deftest harness-workbench-async-scan-keeps-live-definition-checks ()
  (harness-workbench-tests--with-repo
    (let ((harness-workbench-async-history t) (harness-workbench-validate 'parens)
          (harness-workbench--changed '("workbench.d/example.el")) verdict)
      (harness-workbench-tests--write "workbench.d/example.el" "(defun harness-workbench-tests-owned () 42)\n")
      (cl-letf (((symbol-function 'harness-workbench-tests-owned) (lambda () 'original))
                ((symbol-function 'harness-workbench-validate-heavy)
                 (lambda (_) (ert-fail "File scan on editor thread")))
                ((symbol-function 'harness-workbench--judged) (lambda (value) (setq verdict value))))
        (harness-workbench--validate)
        (should-not verdict)
        (with-timeout (6 (ert-fail "Scan timeout"))
          (while (not verdict) (accept-process-output nil .01)))
        (should-not (car verdict))
        (should (string-match-p "already a function" (cdr verdict)))))))

(ert-deftest harness-workbench-review-retry-never-runs-git-in-editor ()
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "old")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (harness-workbench--snapshot)
    (harness-workbench-tests--write "a.el" "new")
    (let ((harness-workbench-async-history t) (harness-workbench--state 'reviewing) shown)
      (cl-letf (((symbol-function 'harness-workbench--git-status)
                 (lambda (&rest _) (ert-fail "Git ran in the editor")))
                ((symbol-function 'harness-workbench--show-diff) (lambda (&rest _) (setq shown t))))
        (harness-workbench-diff)
        (should-not shown)
        (harness-workbench-tests--settle-history)
        (should shown)
        (should (equal harness-workbench--changed '("a.el")))))))
(ert-deftest harness-workbench-keyboard-review-real-hunks ()
  "Review a real two-hunk change without the completion stealing focus."
  (harness-workbench-tests--with-repo
    (let ((harness-workbench-diff-buffer " *Test keyboard review*")
          (harness-workbench--request "review two changes")
          (harness-workbench--cancel-review nil)
          (origin (selected-window))
          (old (concat "before\n" (apply #'concat (make-list 25 "context\n")) "end\n")))
      (harness-workbench-tests--write "init.el" old)
      (harness-workbench--git "add" "init.el")
      (harness-workbench--git "commit" "-qm" "Initial")
      (setq harness-workbench--pre "HEAD" harness-workbench--state 'reviewing
            harness-workbench--changed '("init.el") harness-workbench--verdict '(t . "Clean"))
      (harness-workbench-tests--write "init.el"
                          (replace-regexp-in-string "end" "new end" (concat "new " old)))
      (unwind-protect
          (progn
            (harness-workbench--show-diff)
            (should harness-workbench--cancel-review)
            (with-timeout (5 (ert-fail "Git never returned"))
              (while harness-workbench--cancel-review (accept-process-output nil .01)))
            (should (eq (selected-window) origin))
            (pop-to-buffer harness-workbench-diff-buffer)
            (should (derived-mode-p 'harness-workbench-diff-mode))
            (let* ((item (car (harness-review-items)))
                   (key (list (current-buffer) (harness-review-item-id item))))
              (should (eq 'extension (harness-review-item-kind item)))
              (should (equal "init.el" (harness-review-item-detail item)))
              (let ((harness-workbench--state 'idle)) (should-error (harness-review-resolve key))))
            (execute-kbd-macro "n")
            (let ((first (point)))
              (execute-kbd-macro "n")
              (should (> (point) first))
              (execute-kbd-macro "p")
              (should (= (point) first)))
            (execute-kbd-macro "r")
            (should (eq harness-workbench--state 'idle))
            (should (equal (harness-workbench-tests--read "init.el") old)))
        (harness-workbench--stop-review)
        (when (get-buffer harness-workbench-diff-buffer) (kill-buffer harness-workbench-diff-buffer))))))

(defun harness-workbench-tests--settle-history ()
  "Drive the test event loop until Git has settled or failed."
  (with-timeout (10 (ert-fail "History worker did not settle"))
    (while harness-workbench--history-job (accept-process-output nil .01))))

(ert-deftest harness-workbench-async-history-round-trip ()
  (harness-workbench-tests--with-repo
    (let ((harness-workbench-async-history t) (harness-workbench--history-job nil)
          (harness-workbench--review-signature nil) (harness-workbench--history-error nil)
          (harness-workbench-confirm nil) (harness-workbench--request "review asynchronously"))
      (harness-workbench-tests--write "A.md" "before\n")
      (harness-workbench-tests--write "B.md" "other\n")
      (harness-workbench--git "add" "-A")
      (harness-workbench--git "commit" "-qm" "base")
      (harness-workbench--snapshot)
      (harness-workbench-tests--write "A.md" "after\n")
      (harness-workbench--detect-changes)
      (setq harness-workbench--state 'reviewing harness-workbench--verdict '(t . "pass"))
      (harness-workbench-apply)
      (should (eq harness-workbench--state 'writing))
      (should-error (harness-workbench-apply) :type 'user-error)
      (harness-workbench-tests--settle-history)
      (should-not harness-workbench--history-error)
      (should (eq (caar harness-journal) 'extension))
      (should (equal "after" (harness-workbench--git "show" "HEAD:A.md")))
      (harness-workbench-tests--write "B.md" "mine\n")
      (harness-workbench--git "add" "B.md")
      (harness-workbench-undo)
      (harness-workbench-tests--settle-history)
      (should-not harness-workbench--history-error)
      (should-not harness-journal)
      (should (equal "base" (harness-workbench--git "log" "-1" "--format=%s")))
      (should (equal "before\n" (harness-workbench-tests--read "A.md")))
      (should (equal "mine" (harness-workbench--git "show" ":B.md")))
      (harness-workbench-tests--write "A.md" "again\n")
      (setq harness-workbench--state 'reviewing harness-workbench--changed '("A.md") harness-workbench--pre "HEAD")
      (harness-workbench-reject)
      (harness-workbench-tests--settle-history)
      (should-not harness-workbench--history-error)
      (should (equal "before\n" (harness-workbench-tests--read "A.md"))))))

(ert-deftest harness-workbench-async-history-stale-diff-protected ()
  (harness-workbench-tests--with-repo
    (let ((harness-workbench-async-history t) (harness-workbench--history-job nil)
          (harness-workbench--review-signature "not the same") (harness-workbench--history-error nil)
          (harness-workbench--pre "HEAD") (harness-workbench--state 'reviewing) (harness-workbench--changed '("a")))
      (harness-workbench-tests--write "a" "first")
      (harness-workbench--git "add" "-A")
      (harness-workbench--git "commit" "-qm" "original")
      (harness-workbench-tests--write "a" "a later edit")
      (harness-workbench-reject)
      (harness-workbench-tests--settle-history)
      (should (string-match-p "changed during review" harness-workbench--history-error))
      (should (eq harness-workbench--state 'reviewing))
      (should (equal (harness-workbench-tests--read "a") "a later edit")))))

(ert-deftest harness-workbench-async-history-preflight-and-detection ()
  (harness-workbench-tests--with-repo
    (let ((harness-workbench-async-history t) (harness-workbench--history-job nil)
          (harness-workbench--review-signature nil) (harness-workbench--history-error nil)
          (harness-workbench--runtime nil) sent validated)
      (harness-workbench-tests--write "init.el" "baseline\n")
      (harness-workbench--git "add" "-A")
      (harness-workbench--git "commit" "-qm" "base")
      (cl-letf (((symbol-function 'harness-acp-prompt)
                 (lambda (_ content) (setq sent content)))
                ((symbol-function 'harness-workbench--validate) (lambda () (setq validated t))))
        (let ((chat (harness-workbench--buffer)))
          (harness-chat-submit chat "preflight")
          (should-not sent)
          (should (eq harness-workbench--state 'writing))
          (harness-workbench-tests--settle-history)
          (should-not harness-workbench--history-error)
          (should sent)
          (should (eq harness-workbench--state 'thinking))
          (harness-workbench-tests--agent-writes "workbench.d/new.el" "example")
          (harness-workbench-tests--write "private.txt" "outside")
          (with-current-buffer chat (harness-chat--finish-turn "end_turn"))
          (harness-workbench-tests--settle-history)
          (should-not harness-workbench--history-error)
          (should validated)
          (should (equal harness-workbench--changed '("workbench.d/new.el")))
          (should (equal (harness-workbench--untracked) '("private.txt"))))))))

(ert-deftest harness-workbench-async-history-cancel-before-submit ()
  (harness-workbench-tests--with-repo
    (let ((harness-workbench-async-history t) (harness-workbench--history-job nil)
          (harness-workbench--review-signature nil) (harness-workbench--history-error nil) sent)
      (harness-workbench-tests--write "init.el" "before\n")
      (harness-workbench--git "add" "-A")
      (harness-workbench--git "commit" "-qm" "base")
      (cl-letf (((symbol-function 'harness-acp-prompt)
                 (lambda (&rest _) (setq sent t))))
        (with-current-buffer (harness-workbench--buffer)
          (goto-char (point-max))
          (insert "Preserve me")
          (harness-chat-send)
          (harness-chat-abort)
          (harness-workbench-tests--settle-history)
          (should-not sent)
          (should (equal (harness-chat-input-text) "Preserve me"))
          (should (eq harness-workbench--state 'idle)))))))





(ert-deftest harness-workbench-rejects-extra-forms-before-evaluation ()
  (let ((harness-workbench-tests--option 1))
    (should-error
     (harness-workbench--eval-command
      "(setq harness-workbench-tests--option 3) (defun harness-workbench-cmd/unexpected () (interactive))"))
    (should (= 1 harness-workbench-tests--option))
    (should-not (fboundp 'harness-workbench-cmd/unexpected))
    (should-error (harness-workbench--eval-command "(defun other-command () (interactive))"))
    (should-not (fboundp 'other-command))))

(ert-deftest harness-workbench-cancel-after-reply-revokes-deferred-command ()
  (let ((harness-workbench--current-command nil)
        (harness-workbench--quick-target nil) pending)
    (cl-letf (((symbol-function 'harness-acp-cancel) #'ignore)
              ((symbol-function 'harness-live-when-free)
               (lambda (fn) (setq pending fn))))
      (harness-workbench-tests--generation
       (harness-workbench--generate "one" "First")
       (harness-workbench-tests--generated "(defun harness-workbench-cmd/old () (interactive))")
       (harness-workbench-abort)
       (harness-workbench--generate "two" "Second")
       (funcall pending)
       (should-not harness-workbench--current-command)
       (should harness-workbench--command-session)
       (harness-workbench-abort)))))

;;;; The ledger: what needed a model and what no longer does

(ert-deftest harness-workbench-ledger-counts-in-memory-and-writes-when-idle ()
  "Events of one kind about one thing are one archive row with a count."
  (let ((harness-workbench-ledger-directory (make-temp-file "harness-workbench-tests-ledger" t))
        (harness-workbench-ledger--pending nil) (harness-workbench-ledger--timer nil) rows)
    (unwind-protect
        (cl-letf (((symbol-function 'harness-archive-record)
                   (lambda (_directory event) (push event rows))))
          (harness-workbench-ledger-record 'used "wrap")
          (harness-workbench-ledger-record 'used "wrap")
          (harness-workbench-ledger-record 'request)
          (should (timerp harness-workbench-ledger--timer))
          (should-not rows)
          (harness-workbench-ledger-flush)
          (should-not harness-workbench-ledger--timer)
          (should-not harness-workbench-ledger--pending)
          (should (equal (sort (mapcar (lambda (row)
                                         (list (plist-get row :kind) (plist-get row :text)
                                               (plist-get row :count)))
                                       rows)
                               (lambda (a b) (string< (car a) (car b))))
                         '((request "" 1) (used "wrap" 2))))
          (let ((harness-workbench-ledger-directory nil))
            (harness-workbench-ledger-record 'used "wrap")
            (should-not harness-workbench-ledger--pending)))
      (delete-directory harness-workbench-ledger-directory t))))

(ert-deftest harness-workbench-ledger-report-says-what-needed-no-model ()
  "The report weighs model calls against local runs and names what lies idle."
  (let* ((time (float-time (encode-time '(0 0 12 14 12 2026 nil nil t))))
         (row (lambda (kind count &optional text)
                (list :kind kind :count count :text (or text "") :time time)))
         (report (harness-workbench-ledger--report
                  (list (funcall row 'request 2) (funcall row 'generated 1 "harness-workbench-cmd/a")
                        (funcall row 'rerun 4 "harness-workbench-cmd/a") (funcall row 'used 5 "wrap")
                        (funcall row 'kept 1) (funcall row 'applied 2) (funcall row 'undone 1))
                  '(wrap dark))))
    (should (string-search "With a model     3 · requests 2, generated commands 1, repairs 0" report))
    (should (string-search "Without a model  9 · command reruns 4, extension keys 5" report))
    (should (string-search "asked to keep 1, applied 2, rejected 0, undone 1" report))
    (should (string-search "75% of this work needed no model." report))
    (should (string-search "2026-W51        3      9" report))
    (should (string-search "      5  wrap" report))
    (should (string-search "Keys bound, never used\n  dark" report))
    (should (equal (harness-workbench-ledger--report nil nil) "Nothing recorded yet.\n"))))

(ert-deftest harness-workbench-extension-key-use-is-reported-while-the-binding-stands ()
  "Only the extension's own key counts, and nothing listens once it is off."
  (harness-workbench-tests--with-extensions
    (let* (used (keys (kbd "C-c d"))
           (harness-workbench-extension-used-function (lambda (name) (push name used)))
           (press (lambda (typed command)
                    (cl-letf (((symbol-function 'this-single-command-keys) (lambda () typed)))
                      (let ((this-command command)) (run-hooks 'pre-command-hook))))))
      (harness-workbench-extension keyed
        "Put a command on a key."
        (harness-workbench-key harness-workbench-tests--map "C-c d" #'forward-char))
      (funcall press keys 'forward-char)
      (funcall press (kbd "C-f") 'forward-char)
      (funcall press keys 'backward-char)
      (should (equal used '(keyed)))
      (harness-workbench-extension-off 'keyed)
      (funcall press keys 'forward-char)
      (should (equal used '(keyed)))
      (should (zerop (hash-table-count harness-workbench-extension--bound))))))

(ert-deftest harness-workbench-extension-command-use-is-reported-however-it-is-run ()
  "A command an extension's file defines counts by M-x too, while it is on."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write
     "workbench.d/owned.el"
     "(defun harness-workbench-tests-owned () (interactive))
(harness-workbench-extension owned \"Own a command.\" (ignore))\n")
    (harness-workbench--refresh '("workbench.d/owned.el"))
    (let* (used
           (harness-workbench-extension-used-function (lambda (name) (push name used)))
           (run (lambda (command)
                  (let ((this-command command)) (harness-workbench-extension--note-use)))))
      (funcall run 'harness-workbench-tests-owned)
      (funcall run 'forward-char)
      (funcall run 'harness-workbench-tests-owned)
      (should (equal used '(owned owned)))
      (should (eq 'none (gethash 'forward-char harness-workbench-extension--owners)))
      (harness-workbench-extension-off 'owned)
      (funcall run 'harness-workbench-tests-owned)
      (should (equal used '(owned owned))))))

(ert-deftest harness-workbench-keep-command-asks-for-the-latest-one-as-an-extension ()
  "The command a model wrote once goes through the usual request and review."
  (let ((harness-workbench--current-command nil) asked)
    (cl-letf (((symbol-function 'harness-workbench) (lambda (request) (setq asked request))))
      (should-error (harness-workbench-keep-command) :type 'user-error)
      (setq harness-workbench--current-command
            (list 'harness-workbench-cmd/up #'ignore "(defun harness-workbench-cmd/up () (interactive))"))
      (harness-workbench-keep-command)
      (should (string-search "persistent extension" asked))
      (should (string-search "(defun harness-workbench-cmd/up () (interactive))" asked)))))

;;;; The panel: cards that follow a request

(defun harness-workbench-tests--card (id)
  "Move to the card ID of the panel in the current buffer."
  (goto-char (or (car (rassoc id harness-workbench-dashboard--rows)) (error "No card %S" id))))

(defun harness-workbench-tests--panel ()
  "Return the text of a freshly drawn panel, without faces."
  (with-temp-buffer
    (harness-workbench-dashboard-mode)
    (harness-workbench-dashboard--draw)
    (buffer-substring-no-properties (point-min) (point-max))))

(ert-deftest harness-workbench-panel-names-each-stage-with-a-fact ()
  "A request is one card: what was asked, then a fact to check for each stage."
  (harness-workbench-tests--with-repo
    (let ((harness-workbench--request "wrap prose") (harness-workbench--changed '("workbench.d/wrap.el" "init.el"))
          (harness-workbench--command-session nil) (harness-workbench--state 'thinking))
      (should (string-prefix-p "\n In progress\n   wrap prose\n     ● Working   The agent is drafting\n\n ▾ Extensions · none yet\n   Press N and say what Emacs should do.\n"
                               (harness-workbench-tests--panel)))
      (setq harness-workbench--state 'validating)
      (should (string-search "   wrap prose\n     ✓ Drafted   2 files · wrap.el, init.el\n     ● Checking  Starting a clean Emacs…\n"
                             (harness-workbench-tests--panel)))
      (setq harness-workbench--state 'reviewing harness-workbench--verdict '(t . "starts\nclean")
            harness-workbench--cautions '(post-command-hook))
      (should (string-search "\n Needs you\n   wrap prose\n     ✓ Drafted   2 files · wrap.el, init.el\n     ✓ Checked   starts clean\n     ! Caution   post-command-hook can slow every key\n     ● Review    Waiting for your decision\n"
                             (harness-workbench-tests--panel)))
      (setq harness-workbench--tried '("workbench.d/wrap.el") harness-workbench--verdict '(nil . "void-function x")
            harness-workbench--cautions nil)
      (should (string-search "     ✗ Failed    void-function x\n     ● Live      On in this session, not committed\n"
                             (harness-workbench-tests--panel)))
      (setq harness-workbench--state 'idle harness-workbench--outcome '("Applied" . "workbench.d/wrap.el"))
      (should (string-search "\n Last request\n   wrap prose\n     ✓ Applied   workbench.d/wrap.el\n"
                             (harness-workbench-tests--panel)))
      (setq harness-workbench--outcome nil
            harness-workbench--current-command (list 'harness-workbench-cmd/up #'ignore "(defun harness-workbench-cmd/up ())"))
      (should (string-prefix-p "\n Quick command\n   harness-workbench-cmd/up\n     Ready to run again in your buffer\n\n ▾ Extensions"
                               (harness-workbench-tests--panel))))))

(ert-deftest harness-workbench-panel-shows-keys-use-and-what-needs-no-model ()
  "An extension says which keys it gives and how often they were used."
  (harness-workbench-tests--with-repo
    (harness-workbench-extension keyed "Wrap prose softly."
      (harness-workbench-key harness-workbench-tests--map "C-c d" #'forward-char))
    (harness-workbench-extension quiet "Second." (harness-workbench-set 'harness-workbench-tests--option 5))
    (harness-workbench-extension-off 'quiet)
    (with-temp-buffer
      (harness-workbench-dashboard-mode)
      (setq harness-workbench-dashboard--usage '(2 6 ("keyed" . 6)))
      (harness-workbench-dashboard--draw)
      (let ((text (buffer-substring-no-properties (point-min) (point-max))))
        (should (string-search " ▾ Extensions · 1 of 2 on\n" text))
        (should (string-search "   ● keyed · C-c d · used 6×\n     Wrap prose softly.\n" text))
        (should (string-search "   ○ quiet · off\n     Second.\n" text))
        (should (string-search "\n Without a model\n   [######--] 6/8 actions\n" text)))
      (harness-workbench-tests--card 'keyed)
      (should (string-search "t off" (harness-workbench-dashboard--keys)))
      (harness-workbench-tests--card 'quiet)
      (should (string-search "t on" (harness-workbench-dashboard--keys)))
      (harness-workbench-tests--card '(usage))
      (cl-letf (((symbol-function 'harness-workbench-usage) (lambda () (interactive) 'report)))
        (should (eq (harness-workbench-dashboard-visit) 'report))))))

(ert-deftest harness-workbench-panel-cards-predict-the-verb ()
  "RET, SPC and t act on the card at point, and the hints lead with the decision."
  (harness-workbench-tests--with-repo
    (let ((harness-workbench--request "wrap prose") (harness-workbench--changed '("workbench.d/wrap.el"))
          (harness-workbench--verdict '(t . "starts clean")) (harness-workbench--state 'reviewing)
          (harness-workbench--current-command (list 'harness-workbench-cmd/up #'ignore "(defun harness-workbench-cmd/up ())"))
          (harness-workbench--command-session nil)
          calls)
      (with-temp-buffer
        (harness-workbench-dashboard-mode)
        (harness-workbench-dashboard--draw)
        (should (equal (harness-workbench-dashboard--id) '(change)))
        (should (assoc "Apply change" (harness-ui-available)))
        (should (string-search "d diff · a apply · r reject · t try" (harness-workbench-dashboard--keys)))
        (cl-letf (((symbol-function 'harness-workbench-diff) (lambda () (push 'diff calls)))
                  ((symbol-function 'harness-workbench-try) (lambda () (push 'try calls)))
                  ((symbol-function 'harness-workbench-run-command)
                   (lambda () (interactive) (push 'run calls)))
                  ((symbol-function 'harness-ui-preview)
                   (lambda (title body) (push (list title body) calls))))
          (harness-workbench-dashboard-visit)
          (harness-workbench-dashboard-toggle)
          (harness-workbench-dashboard-effects)
          (should (equal (caar calls) "Change"))
          (should (string-search "Validation passed\n  starts clean" (cadar calls)))
          (harness-workbench-dashboard-next)
          (should (equal (harness-workbench-dashboard--id) '(command)))
          (should (assoc "Keep as extension" (harness-ui-available)))
          ;; The decision stays in the hints wherever the cursor is.
          (should (string-search "d diff · a apply · r reject · RET run · p keep"
                                 (harness-workbench-dashboard--keys)))
          (harness-workbench-dashboard-visit)
          (harness-workbench-dashboard-effects)
          (should (equal (car calls) '("Quick command" "(defun harness-workbench-cmd/up ())")))
          (should (equal (seq-filter #'symbolp calls) '(run try diff))))
        (let ((harness-workbench--state 'thinking))
          (should (string-search "k stop · c chat" (harness-workbench-dashboard--keys))))))))

(ert-deftest harness-workbench-panel-follows-the-request-without-taking-focus ()
  "A state change redraws a visible panel in place; a hidden one is left alone."
  (harness-workbench-tests--with-repo
    (harness-workbench-extension keyed "Wrap prose softly." (harness-workbench-set 'harness-workbench-tests--option 5))
    (let ((harness-workbench--request "wrap prose") (harness-workbench--command-session nil)
          (wconfig (current-window-configuration)))
      (unwind-protect
          (cl-letf (((symbol-function 'run-at-time)
                     (lambda (_time _repeat function &rest args) (apply function args) nil)))
            (harness-workbench-dashboard)
            (let ((panel (get-buffer "*Workbench*")) (window (selected-window)))
              (should (eq (window-buffer window) panel))
              (should (window-parameter window 'window-side))
              (harness-workbench-tests--card 'keyed)
              (set-window-point window (point))
              (select-window (harness-ui-main-window))
              (harness-workbench--set-state 'thinking)
              (should-not (eq (selected-window) window))
              (with-current-buffer panel
                (should (string-search "The agent is drafting" (buffer-string)))
                ;; The cursor is still on the card it was on, three lines lower.
                (should (equal (get-text-property (window-point window) 'harness-workbench-row) 'keyed)))
              ;; What the chat reports while it works is shown as it comes.
              (with-current-buffer (get-buffer-create harness-workbench-buffer)
                (harness-publish 'working "Reading init.el"))
              (should (string-search "● Working   Reading init.el"
                                     (with-current-buffer panel (buffer-string))))
              (delete-window window)
              (harness-workbench--set-state 'idle)
              (should (string-search "Reading init.el"
                                     (with-current-buffer panel (buffer-string))))
              ;; Opening it again shows where things are now; once more leaves.
              (harness-workbench-dashboard)
              (should-not (string-search "Reading init.el" (buffer-string)))
              (harness-workbench-dashboard)
              (should-not (get-buffer-window panel))))
        (set-window-configuration wconfig)
        (dolist (name (list "*Workbench*" harness-workbench-buffer))
          (when (get-buffer name) (kill-buffer name)))))))

(ert-deftest harness-workbench-panel-is-not-a-file ()
  "Line numbers switched on everywhere stay out, and a stale panel starts afresh."
  (harness-workbench-tests--with-repo
    (let ((wconfig (current-window-configuration)))
      (unwind-protect
          (progn
            (global-display-line-numbers-mode 1)
            ;; What an older version of the panel left behind.
            (with-current-buffer (get-buffer-create "*Workbench*")
              (special-mode)
              (setq-local mode-line-format "old"))
            (harness-workbench-dashboard)
            (should (eq major-mode 'harness-workbench-dashboard-mode))
            (should-not display-line-numbers)
            (should (equal mode-line-format '(:eval (harness-workbench-dashboard--keys)))))
        (global-display-line-numbers-mode -1)
        (set-window-configuration wconfig)
        (when (get-buffer "*Workbench*") (kill-buffer "*Workbench*"))))))

(ert-deftest harness-workbench-panel-shows-the-rest-of-the-editor-folded ()
  "Emacs itself, earlier requests and decisions elsewhere each have a place."
  (harness-workbench-tests--with-repo
    (let ((harness-workbench--request "second") (harness-workbench--outcome '("Rejected" . "Configuration restored"))
          (harness-workbench--recent '(("second" "Rejected" . "Configuration restored")
                               ("first" "Applied" . "workbench.d/a.el")))
          (global-minor-modes '(harness-workbench-tests-mode))
          (pre-command-hook nil) (post-command-hook '(ignore))
          (timer-list nil) (timer-idle-list nil) shown)
      (with-temp-buffer
        (rename-buffer "*Essay*" t)
        (harness-review-register
         (lambda () (list (harness-review-item :id 7 :kind 'note :title "Accept the edit"
                                                     :visit (lambda () (setq shown 'visited))))))
        (let ((essay (current-buffer)))
          (with-temp-buffer
            (harness-workbench-dashboard-mode)
            (harness-workbench-dashboard--draw)
            (let ((text (buffer-substring-no-properties (point-min) (point-max))))
              (should (string-search (format "\n Also waiting\n   Accept the edit\n     %s · note\n"
                                             (buffer-name essay))
                                     text))
              (should (string-search "\n ▸ Emacs now · 1 mode · 1 on every key\n" text))
              (should (string-search "\n ▸ Earlier · 1 in this session\n" text))
              (should-not (string-search "Global modes" text)))
            ;; A decision elsewhere is one key away.
            (harness-workbench-tests--card (list 'review essay 7))
            (should (string-search "RET go to it" (harness-workbench-dashboard--keys)))
            (save-window-excursion (harness-workbench-dashboard-visit))
            (should (eq shown 'visited))))
        (with-temp-buffer
          (harness-workbench-dashboard-mode)
          (harness-workbench-dashboard--draw)
          (harness-workbench-tests--card '(section . editor))
          (harness-workbench-dashboard-visit)
          (should (string-search "   Global modes · 1\n     harness-workbench-tests-mode\n"
                                 (buffer-substring-no-properties (point-min) (point-max))))
          (harness-workbench-tests--card '(editor . keys))
          (cl-letf (((symbol-function 'harness-ui-preview)
                     (lambda (title body) (setq shown (list title body)))))
            (harness-workbench-dashboard-visit)
            (should (equal (car shown) "On every key"))
            (should (string-match-p "^ignore +Emacs$" (cadr shown)))
            (harness-workbench-tests--card '(section . earlier))
            (harness-workbench-dashboard-fold)
            (should (string-search "   first\n     ✓ Applied   workbench.d/a.el\n"
                                   (buffer-substring-no-properties (point-min) (point-max))))
            (harness-workbench-tests--card '(earlier . 0))
            (harness-workbench-dashboard-effects)
            (should (equal shown '("Earlier request"
                                   "Request\n  first\n\nApplied\n  workbench.d/a.el\n")))))))))

(ert-deftest harness-workbench-an-agent-that-failed-has-not-answered ()
  "A turn the agent could not finish is a failure, also when no file changed."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "a.el" "(setq a 1)\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (let ((harness-workbench-async-history nil))
      (dolist (case '(("end_turn" . "Answered") (failed . "Failed")))
        (setq harness-workbench--request "say hello")
        (harness-workbench--snapshot)
        (harness-workbench--set-state 'thinking)
        (harness-workbench--finish-turn (car case))
        (should (eq harness-workbench--state 'idle))
        (should (equal (car harness-workbench--outcome) (cdr case))))
      (should (string-search "stopped (failed)" (cdr harness-workbench--outcome))))))

(ert-deftest harness-workbench-requests-are-remembered-as-they-end ()
  "Each ending is the outcome of the first card and one more line of history."
  (let ((harness-workbench--request "one") (harness-workbench--outcome nil) (harness-workbench--recent nil))
    (harness-workbench--conclude "Applied" "a.el")
    (setq harness-workbench--request "two")
    (harness-workbench--conclude "Rejected" "Configuration restored")
    (should (equal harness-workbench--outcome '("Rejected" . "Configuration restored")))
    (should (equal harness-workbench--recent '(("two" "Rejected" . "Configuration restored")
                                       ("one" "Applied" . "a.el"))))
    (dotimes (_ 20) (harness-workbench--conclude "Answered" "No files changed"))
    (should (= 9 (length harness-workbench--recent)))))

(ert-deftest harness-workbench-what-an-agent-writes-by-habit-works ()
  "A bare library name defers like a quoted one, and a missing library is said."
  (let ((harness-workbench-extension--all nil) (harness-workbench-extension--on nil)
        (harness-workbench-tests--list nil) warned)
    (cl-letf (((symbol-function 'display-warning)
               (lambda (_type message &rest _) (push message warned))))
      (harness-workbench-extension bare "Defer with a bare name."
        (harness-workbench-after cl-lib (harness-workbench-add 'harness-workbench-tests--list 'bare))
        (harness-workbench-after 'cl-lib (harness-workbench-add 'harness-workbench-tests--list 'quoted)))
      (should (equal harness-workbench-tests--list '(quoted bare)))
      (should-not warned)
      (harness-workbench-extension nowhere "Wait for what never comes."
        (harness-workbench-after harness-workbench-tests-no-such-library (ignore)))
      (should (string-match-p "`nowhere' waits .* `harness-workbench-tests-no-such-library'.*never runs"
                              (car warned)))
      (setq warned nil)
      ;; a name without its quote is told apart from a wrong value
      (harness-workbench-extension bare-hook "Forget a quote."
        (harness-workbench-hook text-mode-hook #'ignore))
      (should (string-match-p "harness-workbench-hook. takes a quoted name such as 'text-mode-hook"
                              (car warned)))
      (setq warned nil)
      (harness-workbench-extension bare-advice "Forget a quote in an argument."
        (harness-workbench-advice harness-workbench-tests--no-such-variable :around #'ignore))
      (should (string-match-p "put a quote before it: 'harness-workbench-tests--no-such-variable"
                              (car warned)))
      (setq warned nil)
      (harness-workbench-extension wrong-place "Say the place in words."
        (harness-workbench-advice 'harness-workbench-tests--advised "around" #'ignore))
      (should (string-match-p "takes the place as a keyword.*:around" (car warned)))
      (setq warned nil)
      (harness-workbench-extension lost "Require what is not there."
        (require 'harness-workbench-tests-no-such-library))
      (should (string-match-p "`lost' was switched off: Cannot open load file.*No library of that name"
                              (car warned))))))

(ert-deftest harness-workbench-the-agent-can-ask-for-the-verdict-before-it-finishes ()
  "The check tool answers with the verdict a finished turn would get."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "init.el" ";; base\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (let ((harness-workbench-async-history nil) (harness-workbench-validate 'parens) said)
      (harness-workbench--check-now nil (lambda (text) (setq said text)))
      (should (string-search "No request is in progress" said))
      (harness-workbench--snapshot)
      (harness-workbench--set-state 'thinking)
      (harness-workbench--check-now nil (lambda (text) (setq said text)))
      (should (string-search "No file of the configuration has changed" said))
      (harness-workbench-tests--agent-writes "workbench.d/a.el" "(harness-workbench-extension a \"A.\" (ignore))\n")
      (harness-workbench--check-now nil (lambda (text) (setq said text)))
      (should (string-prefix-p "Passed" said))
      (should (string-search "Checked: workbench.d/a.el" said))
      ;; a caution is named, not a crash
      (cl-letf (((symbol-function 'harness-workbench--check)
                 (lambda (_changed done &rest _) (funcall done '(t . "fine") '(sleep-for)) #'ignore)))
        (harness-workbench--check-now nil (lambda (text) (setq said text))))
      (should (string-search "Caution: sleep-for can make Emacs wait" said))
      (harness-workbench-tests--agent-writes "workbench.d/a.el" "(harness-workbench-extension a \"A.\" (ignore)\n")
      (harness-workbench--check-now nil (lambda (text) (setq said text)))
      (should (string-prefix-p "Failed, and nothing is applied" said))
      ;; asking changes nothing about the request
      (should (eq harness-workbench--state 'thinking)))))

;;;; Trying a change, published history, the rest of the configuration

(ert-deftest harness-workbench-stages-are-published-from-the-configuration-chat ()
  "Checking and Git work reach every Harness observer, and end there too."
  (harness-workbench-tests--with-repo
    (let ((chat (harness-workbench--buffer)) seen)
      (let ((harness-activity-hook
             (list (lambda (state summary &rest _)
                     (push (list (current-buffer) state summary) seen)))))
        (harness-workbench--set-state 'validating)
        (harness-workbench--set-state 'reviewing)
        (harness-workbench--set-state 'idle))
      (should (equal (nreverse seen)
                     (list (list chat 'working "Validating")
                           (list chat 'ready "Review pending")))))))

(ert-deftest harness-workbench-try-is-live-before-the-commit-and-reject-takes-it-back ()
  "A pending extension can be switched on uncommitted; rejecting undoes both."
  (harness-workbench-tests--with-repo
    (defvar harness-workbench-tests--tried-option)
    (setq harness-workbench-tests--tried-option 1)
    (harness-workbench-tests--write "init.el" ";; base\n")
    (harness-workbench--git "add" "-A")
    (harness-workbench--git "commit" "-qm" "base")
    (harness-workbench--snapshot)
    (harness-workbench-tests--write
     "workbench.d/probe.el"
     "(harness-workbench-extension probe \"Probe.\" (harness-workbench-set 'harness-workbench-tests--tried-option 2))\n")
    (harness-workbench--detect-changes)
    (setq harness-workbench--state 'reviewing harness-workbench--request "probe")
    (cl-letf (((symbol-function 'harness-workbench--show-diff) #'ignore))
      (should-error (harness-workbench-try) :type 'user-error) ; not validated yet
      (setq harness-workbench--verdict '(t . "ok"))
      (harness-workbench-try)
      (should (= 2 harness-workbench-tests--tried-option))
      (should (equal (harness-workbench--git "log" "--format=%s") "base"))
      (harness-workbench-reject))
    (should (= 1 harness-workbench-tests--tried-option))
    (should-not (harness-workbench-extension-list))
    (should-not (file-exists-p (expand-file-name "workbench.d/probe.el" (harness-workbench--root))))
    (should (eq harness-workbench--state 'idle))))

(ert-deftest harness-workbench-try-refuses-what-has-no-way-back ()
  "Only managed extensions are switched on before they are committed."
  (harness-workbench-tests--with-repo
    (setq harness-workbench--state 'reviewing harness-workbench--verdict '(t . "ok")
          harness-workbench--changed '("init.el" "workbench.d/a.el"))
    (should-error (harness-workbench-try) :type 'user-error)
    (should-not harness-workbench--tried)))

(ert-deftest harness-workbench-undo-reverts-a-commit-that-is-already-pushed ()
  "History the upstream branch has is kept: the undo is a commit of its own."
  (harness-workbench-tests--with-repo
    (let ((remote (make-temp-file "harness-workbench-tests-remote" t)))
      (unwind-protect
          (progn
            (harness-workbench-tests--write "a.el" "(setq a 1)\n")
            (harness-workbench--git "add" "-A")
            (harness-workbench--git "commit" "-qm" "base")
            (harness-workbench-tests--write "a.el" "(setq a 5)\n")
            (harness-workbench-tests--write "d.el" "(setq d 1)\n")
            (harness-workbench--git "add" "-A")
            (harness-workbench--git "commit" "-qm" "workbench: make a five")
            (let ((default-directory remote)) (call-process "git" nil nil nil "init" "-q" "--bare"))
            (harness-workbench--git "remote" "add" "origin" remote)
            (harness-workbench--git "push" "-q" "-u" "origin" "HEAD")
            ;; Edits that overlap a pushed commit are not thrown away for it.
            (harness-workbench-tests--write "a.el" "(setq a 7)\n")
            (should-error (harness-workbench-undo) :type 'user-error)
            (harness-workbench-tests--write "a.el" "(setq a 5)\n")
            (cl-letf (((symbol-function 'harness-workbench--refresh) #'ignore)
                      ((symbol-function 'y-or-n-p) (lambda (_) t)))
              (harness-workbench-undo))
            (should (equal (harness-workbench-tests--read "a.el") "(setq a 1)\n"))
            (should-not (file-exists-p (expand-file-name "d.el" (harness-workbench--root))))
            (should (equal (split-string (harness-workbench--git "log" "--format=%s") "\n")
                           '("workbench: undo make a five" "workbench: make a five" "base")))
            (should (string-empty-p (harness-workbench--git "status" "--porcelain"))))
        (delete-directory remote t)))))

(ert-deftest harness-workbench-dashboard-shows-the-rest-of-the-configuration ()
  "Loaded files outside the managed directory are listed and can be adopted."
  (harness-workbench-tests--with-repo
    (harness-workbench-tests--write "extensions/keys.el" ";;; keys.el --- Global keys -*- lexical-binding: t; -*-\n")
    (harness-workbench-tests--write "workbench.d/a.el" "(harness-workbench-extension a \"A.\")\n")
    (let* ((root (file-truename (harness-workbench--root)))
           (harness-workbench-config-root root)
           (harness-workbench-extension-directory (expand-file-name "workbench.d" root))
           (load-history (list (list (expand-file-name "extensions/keys.elc" root))
                               (list (expand-file-name "workbench.d/a.el" root))
                               (list "/elsewhere/other.el")))
           asked)
      (should (equal (harness-workbench-dashboard--files) '("extensions/keys.el")))
      (with-temp-buffer
        (harness-workbench-dashboard-mode)
        (harness-workbench-dashboard--draw)
        (should (string-search "▾ Files · 1 not reversible yet\n   extensions/keys.el\n     Global keys"
                               (buffer-string)))
        (harness-workbench-tests--card "extensions/keys.el")
        (should-error (harness-workbench-dashboard-toggle) :type 'user-error)
        ;; TAB from a card folds its section and lands on the heading.
        (harness-workbench-dashboard-fold)
        (should (equal (harness-workbench-dashboard--id) '(section . files)))
        (should-not (string-search "Global keys" (buffer-string)))
        (harness-workbench-dashboard-visit)
        (harness-workbench-tests--card "extensions/keys.el")
        (cl-letf (((symbol-function 'harness-workbench) (lambda (request) (setq asked request))))
          (harness-workbench-dashboard-adopt))
        (should (string-match-p "extensions/keys.el" asked))))))

(ert-deftest harness-workbench-diagnostics-are-about-the-editor ()
  "Diagnostics name startup, per-key work and extensions that overlap."
  (harness-workbench-tests--with-repo
    (defvar harness-workbench-tests--shared)
    (harness-workbench-extension first "First." (harness-workbench-set 'harness-workbench-tests--shared 1))
    (harness-workbench-extension second "Second." (harness-workbench-set 'harness-workbench-tests--shared 2))
    (cl-letf (((symbol-function 'harness-ui-preview)
               (lambda (_title body)
                 (should (string-match-p "^Startup" body))
                 (should (string-match-p "post-command-hook" body))
                 (should (string-match-p "^Modules +workbench$" body))
                 (should (string-match-p "^Agent tools .*eval.*capabilities" body))
                 (should (string-match-p "^Pending review  .* · Probe change$" body))
                 (should (string-match-p "first ↔ second" body)))))
      (with-temp-buffer
        (harness-review-register
         (lambda () (list (harness-review-item :id 1 :kind 'change :title "Probe change"))))
        (harness-workbench-status)))))

(provide 'harness-workbench-tests)
;;; harness-workbench-tests.el ends here
