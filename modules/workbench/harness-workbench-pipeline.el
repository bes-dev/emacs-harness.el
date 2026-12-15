;;; harness-workbench-pipeline.el --- A configuration request, start to finish -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; The configuration has an agent of its own: an ordinary workbench chat
;; about the directory the config lives in, carrying a charter that says
;; how this configuration is built.  This file is what brackets each of
;; its turns:
;;
;;   before   the worktree is noted, to measure the turn against
;;   after    what changed is checked — an extension that cannot be taken back
;;            and a config that no longer loads both go back to the agent
;;            to fix — then reviewed as a diff when that is asked for,
;;            committed as "workbench: <extension>" and made live
;;
;; Made live means the session is brought to what the files now say:
;; an extension file is switched off and loaded again, one that is gone is
;; switched off, anything else is loaded.  `harness-workbench-undo' is the same
;; walk backwards: the commit is dropped and the session follows.
;;
;; A turn that changes nothing is simply an answer, or something done on
;; the spot through the agent's tools; the pipeline has nothing to add.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'harness-workbench-state)
(require 'harness-workbench-validate)
(require 'harness-workbench-charter)
(require 'harness-workbench-chat)
(require 'harness-workbench-review)
(require 'harness-workbench-ledger)

(defcustom harness-workbench-repair-attempts 2
  "How many times a change that fails validation is handed back to the agent.
The error goes back to the agent to fix, which is where a broken change
belongs before it reaches a person.  When the attempts run out, someone
reviewing diffs is shown one; for everyone else the change is undone and
reported in plain words.  Zero disables repair."
  :type 'integer :group 'harness-workbench)

(defun harness-workbench--agent-command ()
  "Return the argv of the config's agent: elmee, carrying the charter."
  (append (harness-chat-command)
          (list "--append-system-prompt" (harness-workbench--context-prompt))))

(defvar harness-workbench--check-tool)

(defun harness-workbench--buffer ()
  "Return the chat about this configuration, creating it when needed.
It is an ordinary `harness-workbench-chat' whose turns are bracketed by the
pipeline: a snapshot before, change detection and validation after."
  (let ((chat (harness-workbench-chat-open (harness-workbench--root) :name harness-workbench-buffer
                                       :group "Workbench" :label "Configuration"
                                       :command (harness-workbench--agent-command)
                                       :tools (append harness-tools
                                                      (list harness-workbench--check-tool))
                                       :start #'harness-workbench--turn-starting
                                       :finish #'harness-workbench--turn-ended)))
    ;; An extension is judged by what Emacs becomes, not by reading its Lisp:
    ;; the files of the configuration are not put on the screen.
    (with-current-buffer chat
      (setq-local harness-follow-seconds nil))
    chat))

(defun harness-workbench--abandon ()
  "Stop checking and forget the pending change; what it wrote stays written."
  ;; Forgotten before it is stopped: stopping it runs its sentinel, and its
  ;; verdict must find nobody waiting.
  (let ((checking harness-workbench--validation))
    (setq harness-workbench--validation nil)
    (when checking (funcall checking)))
  (when harness-workbench--changed
    (message "Workbench · the pending change is left in the files: git shows it"))
  (harness-workbench--reset)
  (harness-workbench--set-state 'idle))

(defun harness-workbench--emit (text &optional face)
  "Write TEXT (in FACE) into the config chat as an aside."
  (harness-chat-note text face (harness-workbench--buffer)))

(defun harness-workbench--turn-starting (label)
  "Open the pipeline for a turn of the config chat.
LABEL is what was asked — it becomes part of the commit message — or
the symbol `note' for a follow-up workbench sent on its own.  Called for
every turn, typed into the chat or made as an extension, before it is sent;
an error here refuses it."
  (harness-workbench--require-ready)
  ;; An extension written where init.el does not look would be gone at restart,
  ;; and one git is told to ignore would never be noticed at all.
  (unless (and (file-directory-p harness-workbench-extension-directory)
               (file-in-directory-p harness-workbench-extension-directory (harness-workbench--root)))
    (user-error "Workbench: run M-x harness-workbench-setup first — this configuration has \
nowhere to keep extensions yet"))
  (let ((refine (or harness-workbench--changed (eq harness-workbench--state 'reviewing))))
    (if harness-workbench-async-history
        (cons :defer
              (lambda (ready)
                (harness-workbench--history
                 'snapshot (list harness-workbench-extension-directory (and refine t))
                 (lambda (snapshot)
                   (funcall ready nil
                            (lambda ()
                              (unless refine
                                (setq harness-workbench--pre (car snapshot)
                                      harness-workbench--pre-untracked (cadr snapshot)
                                      harness-workbench--created nil))
                              (harness-workbench--begin-turn label refine))))
                 ready)))
      (when (harness-workbench--git-p "check-ignore" "-q" harness-workbench-extension-directory)
        (user-error "Workbench: %s is ignored by git" (abbreviate-file-name harness-workbench-extension-directory)))
      (unless refine (harness-workbench--snapshot))
      (harness-workbench--begin-turn label refine))))

(defun harness-workbench--begin-turn (label refine)
  "Begin the approved turn with LABEL, preserving the baseline for REFINE."
  (unless refine (setq harness-workbench--request nil harness-workbench--repairs 0))
  (setq harness-workbench--outcome nil)
  (harness-workbench-ledger-record (if (eq label 'note) 'repaired 'request))
  (unless (eq label 'note)
    (setq harness-workbench--request (if harness-workbench--request (concat harness-workbench--request "; " label) label)))
  (setq harness-workbench--review-signature nil)
  (harness-workbench--set-state 'thinking))

(defun harness-workbench--submit (request &optional label region)
  "Send REQUEST with optional REGION to the config's agent.
The transcript and the commit message use LABEL instead when given; the
symbol `silent' marks a follow-up workbench asked for on its own, which
stays out of the commit message and shows as a note."
  (harness-workbench--require-ready)
  (let ((silent (eq label 'silent)))
    (when silent (harness-workbench--emit "↻ fixing what was not accepted\n"))
    (harness-chat-submit-isolated (harness-workbench--buffer) request
                                        (if silent 'note (or label request))
                                        (and region (list region)))
    (message "Workbench · working · M-x harness-workbench-abort to stop")))

(defun harness-workbench--turn-ended (stop)
  "Close the pipeline for a turn of the config chat that ended with STOP.
Not from where this is called, which is the agent's process filter:
what follows runs git, may load files and may ask a question."
  (harness-live-when-free (lambda () (harness-workbench--finish-turn stop))))

(defun harness-workbench--finish-turn (&optional stop)
  "End the turn in flight: detect what it changed, then validate and review.
STOP is why the turn ended; anything but a normal end means the agent
did not finish what it was doing, and what it left is held for review
rather than validated and applied.  A no-op unless a turn is actually
in flight, so late or duplicate agent events cannot re-run the pipeline."
  (when (eq harness-workbench--state 'thinking)
    (if (not harness-workbench-async-history)
        (harness-workbench--after-detection stop nil)
      (harness-workbench--detect-changes (lambda () (harness-workbench--after-detection stop t))))))

(defun harness-workbench--after-detection (stop detected)
  "Continue a turn after STOP with DETECTED results or detect in batch."
  (when (eq harness-workbench--state 'thinking)
    (condition-case err
        (progn
          (unless detected (harness-workbench--detect-changes))
          (cond
           ((null harness-workbench--changed)
            (setq harness-workbench--verdict nil harness-workbench--repairs 0)
            ;; An agent that could not answer has not answered.
            (if (member stop '(nil "end_turn"))
                (harness-workbench--conclude "Answered" "No files changed")
              (harness-workbench--conclude
               "Failed" (format "The agent stopped (%s) and changed nothing; the chat says why"
                                stop)))
            (harness-workbench--set-state 'idle)
            (harness-chat-say (harness-workbench--buffer)))
           ((not (member stop '(nil "end_turn")))
            ;; Stopped, refused or dead in the middle of an edit.  Half a
            ;; change is nobody's extension: it is neither committed nor thrown
            ;; away unasked.
            (setq harness-workbench--verdict nil harness-workbench--repairs 0)
            (harness-workbench--set-state 'reviewing)
            (message "Workbench · the request did not finish — %d file(s) left \
half-changed: M-x harness-workbench-diff shows them, M-x harness-workbench-reject restores them"
                     (length harness-workbench--changed)))
           (t
            (harness-workbench--set-state 'validating)
            (message "Workbench · validating %d file(s)…" (length harness-workbench--changed))
            (harness-workbench--validate))))
      ;; Whatever went wrong — git refusing, say — must not leave a turn
      ;; that is over looking like one that is still going.  Nor is what
      ;; it wrote forgotten: it waits to be looked at again.
      (error
       (harness-workbench--set-state 'reviewing)
       (message "Workbench · the request ended, but its changes could not be read (%s) — M-x harness-workbench-diff tries again"
                (error-message-string err))))))

(defun harness-workbench--check (changed done &optional own)
  "Check the files CHANGED, relative to the root, the way a change is judged.
DONE gets the verdict, (OK . DETAIL), and the cautions.  With OWN, cautions
are about extension files only: what stood elsewhere before is not news to
whoever is writing.  Return a function that stops the checking."
  (let* ((root (harness-workbench--root))
         (files (mapcar (lambda (file) (expand-file-name file root)) changed))
         (extensions (cl-loop for file in changed
                          for path = (expand-file-name file root)
                          when (and (harness-workbench--extension-file-p file) (file-exists-p path)) collect path))
         (request (list files extensions (eq harness-workbench-validate 'parens)
                        (if own extensions files)))
         stopped cancel)
    (cl-labels
        ((scanned (result why)
           (unless stopped
             (pcase-let* ((`(,problems ,names ,cautions ,parens) result)
                          (conflicts (cl-loop for (name . file) in names
                                              append (harness-workbench-validate-name name file)))
                          (errors (append problems conflicts))
                          (finish (lambda (verdict) (unless stopped (funcall done verdict cautions)))))
               (cond
                (why (funcall finish (cons nil why)))
                ((not (equal root (harness-workbench--root))) (funcall finish '(nil . "Configuration changed")))
                (errors (funcall finish (cons nil (string-join errors "\n  "))))
                (parens (funcall finish parens))
                (t
                 (let ((process (harness-workbench-validate-starts
                                 (or (harness-workbench--init-file) (expand-file-name "init.el" root))
                                 files finish extensions)))
                   (setq cancel (and (processp process)
                                     (lambda () (when (process-live-p process)
                                                  (delete-process process))))))))))))
      (if (not harness-workbench-async-history)
          (scanned (harness-workbench-validate-scan request) nil)
        (setq cancel (harness-job "harness-workbench-validate" 'harness-workbench-validate-scan
                                        request #'scanned)))
      (lambda () (setq stopped t) (when cancel (funcall cancel))))))

(defun harness-workbench--validate ()
  "Check the pending change outside the event loop, then judge it."
  (let* ((root (harness-workbench--root))
         (stop (list nil))
         (mine (lambda () (when (car stop) (funcall (car stop))))))
    (setq harness-workbench--validation mine)
    (setcar stop
            (harness-workbench--check
             harness-workbench--changed
             (lambda (verdict cautions)
               (harness-live-when-free
                (lambda ()
                  (when (eq mine harness-workbench--validation)
                    (setq harness-workbench--cautions cautions)
                    (if (equal root (harness-workbench--root)) (harness-workbench--judged verdict)
                      (setq harness-workbench--validation nil)
                      (harness-workbench--set-state 'reviewing)
                      (message "Workbench · configuration changed · review %s" root))))))))))

(defun harness-workbench--check-now (_args reply)
  "Answer the agent's `check' through REPLY: the verdict on what it wrote so far."
  (if (not (eq harness-workbench--state 'thinking))
      (progn (funcall reply "No request is in progress, so there is nothing to check.") nil)
    (let ((stop (list nil)))
      (cl-flet ((check ()
                  (if (null harness-workbench--changed)
                      (funcall reply "No file of the configuration has changed yet.")
                    (let ((changed harness-workbench--changed))
                      (setcar stop
                              (harness-workbench--check
                               changed
                               (lambda (verdict cautions)
                                 (funcall
                                  reply
                                  (concat
                                   (if (car verdict)
                                       "Passed: a clean Emacs starts with these files.  \
If the request is met, finish."
                                     (format "Failed, and nothing is applied:\n  %s\n\
Fix that in the files and call check again." (cdr verdict)))
                                   (format "\nChecked: %s" (string-join changed ", "))
                                   (when cautions
                                     (format "\nCaution: %s can make Emacs wait on every key; \
use an asynchronous call instead"
                                             (mapconcat #'symbol-name cautions ", "))))))
                               t))))))
        (if harness-workbench-async-history (harness-workbench--detect-changes #'check)
          (harness-workbench--detect-changes)
          (check)))
      (lambda () (when (car stop) (funcall (car stop)))))))

(defconst harness-workbench--check-tool
  (harness-tool
   "check"
   "Check the configuration files you changed in this request, exactly as they \
will be checked when you finish: they are compiled and a clean Emacs is started \
with them. Call it after writing and before your final report, instead of \
running Emacs yourself; it answers Passed, or Failed with what to fix."
   nil nil #'harness-workbench--check-now :async t)
  "Lets the configuration's agent see the verdict before it hands the change over.")

(defun harness-workbench--judged (verdict)
  "Act on VERDICT, (OK . DETAIL), for the change that was being checked."
  (when (eq harness-workbench--state 'validating)
    (setq harness-workbench--verdict verdict harness-workbench--validation nil)
    (harness-workbench--set-state 'reviewing)
    (cond
     ((not (car verdict))
      (cond
       ;; A broken change is the agent's problem before it is the user's:
       ;; hand the error back and let it try again.
       ((< harness-workbench--repairs harness-workbench-repair-attempts) (harness-workbench--repair verdict))
       ;; Out of attempts.  Someone who asked to review diffs gets one;
       ;; someone who did not is not handed a diff and an elisp error to
       ;; judge — the change is undone and said so plainly.
       ((harness-workbench--confirm-p 'extension) (setq harness-workbench--repairs 0) (harness-workbench--show-diff))
       (t (harness-workbench--give-up verdict))))
     ;; What could make every keystroke wait is shown before it is in
     ;; place, not mentioned after — as a diff to apply or reject, not as
     ;; a question that a key meant for a buffer could answer.
     ((or (harness-workbench--confirm-p 'extension)
          (and harness-workbench--cautions (harness-workbench--confirm-p 'risky-code)))
      (setq harness-workbench--repairs 0)
      (harness-workbench--show-diff))
     (t (setq harness-workbench--repairs 0) (harness-workbench-apply)))))

(defun harness-workbench--repair (verdict)
  "Ask the agent to fix the change that failed validation with VERDICT."
  (cl-incf harness-workbench--repairs)
  (message "Workbench · that change cannot be applied — asking the agent to fix it (%d/%d)…"
           harness-workbench--repairs harness-workbench-repair-attempts)
  (harness-workbench--submit
   (format "Your change was not accepted:

  %s

Fix it: find the mistake in what you just edited and correct it, keeping \
the original request satisfied.  Do not start over and do not widen the \
change.  Reply with a one-line note of what was wrong." (cdr verdict))
   'silent))

(defun harness-workbench--give-up (verdict)
  "Undo the change that kept failing validation with VERDICT, and say so."
  (let ((extension harness-workbench--request))
    (setq harness-workbench--repairs 0)
    (harness-workbench--history
     'restore nil
     (lambda (_)
       (harness-workbench--reset)
       (harness-workbench--conclude "Failed" (concat "Nothing was changed: " (cdr verdict)))
       (harness-workbench--set-state 'idle)
       ;; As when an extension is applied: someone who asked for no review is
       ;; looking at the editor, and one line there says what happened.
       (when (harness-workbench--confirm-p 'extension) (display-buffer (harness-workbench--buffer)))
       (message "Workbench · validation failed — \"%s\" could not be applied (%s), so \
nothing was changed"
                (truncate-string-to-width extension 40 nil nil "…")
                (truncate-string-to-width (cdr verdict) 60 nil nil "…"))))))

(provide 'harness-workbench-pipeline)
;;; harness-workbench-pipeline.el ends here
