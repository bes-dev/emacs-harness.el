;;; workbench-pipeline.el --- An extension about the configuration, start to finish -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Version: 0.20.0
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
;; switched off, anything else is loaded.  `workbench-undo' is the same
;; walk backwards: the commit is dropped and the session follows.
;;
;; A turn that changes nothing is simply an answer, or something done on
;; the spot through the agent's tools; the pipeline has nothing to add.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'diff-mode)
(require 'package)
(require 'workbench-extension)
(require 'workbench-git)
(require 'workbench-live)
(require 'workbench-validate)
(require 'workbench-packages)
(require 'workbench-chat)
(require 'emacs-harness)
(require 'emacs-harness-review)
(require 'workbench-trail)

(defcustom workbench-repair-attempts 2
  "How many times a change that fails validation is handed back to the agent.
The error goes back to the agent to fix, which is where a broken change
belongs before it reaches a person.  When the attempts run out, someone
reviewing diffs is shown one; for everyone else the change is undone and
reported in plain words.  Zero disables repair."
  :type 'integer :group 'workbench)

(defcustom workbench-manual-file
  (if (and (file-exists-p (expand-file-name "GENIE.md" workbench-config-root))
           (not (file-exists-p (expand-file-name "WORKBENCH.md" workbench-config-root))))
      "GENIE.md" "WORKBENCH.md")
  "The config's user manual, relative to `workbench-config-root'.
The agent keeps it updated as the config grows: a concise reference of
the features and keybindings each extension added.  Open it with
`workbench-manual'."
  :type 'string :group 'workbench)

(defconst workbench-buffer "*Workbench chat*"
  "Name of the chat about the configuration.")

(defconst workbench-diff-buffer "*Workbench review*"
  "Name of the pending-extension review buffer.")

(defvar workbench--state 'idle
  "The turn state machine: `idle', `thinking', `validating' or `reviewing'.
New turns start from `idle' or `reviewing' (a refinement); `thinking'
covers an agent turn in flight; `validating' the async batch check.")
(defvar workbench--request nil "Extension text of the pending turn(s), used as commit message.")
(defvar workbench--verdict nil "Validation result (OK . DETAIL), or nil when unknown.")
(defvar workbench--cautions nil
  "Performance risks detected during validation.")
(defvar workbench--repairs 0 "Repair turns spent on the change under validation.")
(defvar workbench--validation nil
  "The current validation process, cancel closure, token or nil.
A verdict from any other is for a change that is no longer pending.")

;;;; What workbench is busy with

(defvar workbench--working nil
  "What workbench is busy with right now, as (WHO . DOING).
A turn and a command being generated are separate things that can both be
going on; each says so under its own name and unsays it when done.")

(defvar workbench--spinner-index 0 "Current frame of the activity animation.")
(defvar workbench--spinner-timer nil "Timer animating the mode line while workbench works.")

(defun workbench--activity ()
  "Return the animated activity string for the mode line, \"\" when quiet.
The animation is one to three trailing dots after the word, kept
deliberately ASCII: fancier spinner glyphs render as identical boxes
under fonts that lack them, which looks frozen.  The dots are padded so
the mode line does not jitter."
  (if workbench--working
      (format " Workbench · %s%-3s" (mapconcat #'cdr workbench--working ", ")
              (make-string (1+ (mod workbench--spinner-index 3)) ?.))
    ""))

;; Put straight into `global-mode-string' rather than through a variable:
;; the form calls whatever `workbench--activity' is defined right now, so a
;; hot-reloaded workbench animates without anything having to be healed.
(defconst workbench--indicator '(:eval (workbench--activity))
  "The mode-line element showing workbench activity in every buffer.")

(defun workbench--install-indicator ()
  "Put the activity indicator in `global-mode-string', once."
  (unless (listp global-mode-string)
    (setq global-mode-string (list "" global-mode-string)))
  (unless (member workbench--indicator global-mode-string)
    (setq global-mode-string (append global-mode-string (list workbench--indicator)))))

(defun workbench--busy (who doing)
  "Say that WHO is DOING something, or with DOING nil that it is done.
The mode line shows it in every buffer for exactly as long."
  (workbench-trail-step (and doing (not workbench--working)) doing)
  (setf (alist-get who workbench--working nil 'remove) doing)
  (cond
   ((and workbench--working (not workbench--spinner-timer))
    (workbench--install-indicator)
    (setq workbench--spinner-index 0
          workbench--spinner-timer
          (run-at-time 0 0.4 (lambda ()
                               (cl-incf workbench--spinner-index)
                               (force-mode-line-update t)))))
   ((and workbench--spinner-timer (not workbench--working))
    (cancel-timer workbench--spinner-timer)
    (setq workbench--spinner-timer nil)))
  (force-mode-line-update t))

(defun workbench--doing (chat what)
  "Report WHAT only for the configuration CHAT."
  (when (and what (eq chat (get-buffer workbench-buffer)))
    (workbench--busy 'turn (truncate-string-to-width what 44 nil nil "…"))))

(defvar workbench-changed-hook nil
  "Run after configuration or session command changes.")

;;;; The state machine

(defun workbench--set-state (state)
  "Move the turn machine to STATE, and show it for as long as it works."
  (setq workbench--state state)
  (workbench--busy 'turn (pcase state
                       ('thinking "thinking")
                       ('validating "validating")
                       ('writing "updating Git"))))

(defun workbench--require-ready ()
  "Signal a friendly error unless a new turn may start now."
  (pcase workbench--state
    ('writing (user-error "Workbench is updating Git"))
    ('thinking (user-error "Workbench is busy — wait, or M-x workbench-abort"))
    ('validating (user-error "Workbench is validating the last change — a moment"))
    (_ nil)))

(defun workbench--require-idle ()
  "Signal unless nothing is pending: no turn, no check, no change to review."
  (unless (eq workbench--state 'idle)
    (user-error "Workbench: finish the current cycle first (state: %s)"
                workbench--state)))

;;;; Git plumbing

(defun workbench--init-file ()
  "Return the init file of the configuration, or nil if it has none.
That is init.el in the root, or the file Emacs was started from when it
is kept there under another name."
  (let ((init (expand-file-name "init.el" (workbench--root))))
    (cond ((file-exists-p init) init)
          ((and user-init-file
                (file-in-directory-p user-init-file (workbench--root)))
           user-init-file))))

(defun workbench--extension-file-p (file)
  "Return non-nil when FILE, relative to the root, is an extension file."
  (and (string-suffix-p ".el" file)
       (file-in-directory-p (expand-file-name file (workbench--root))
                            workbench-extension-directory)))

(defvar workbench-async-history (not noninteractive)
  "Use isolated Git jobs in interactive sessions, or when testing explicitly.")

(defvar workbench--history-job nil "Identity of the current serialized transaction.")
(defvar workbench--history-error nil "Last failure in the current Git transaction.")
(defvar workbench--review-signature nil "Digest of the last diff offered for review.")

(defun workbench--history (action args success &optional failure)
  "Run ACTION with ARGS and call SUCCESS when the operation settles.
Route a worker refusal to FAILURE when supplied."
  (when workbench--history-job (user-error "Workbench is already changing history"))
  (let* ((root (workbench--root))
         (job (list root action workbench--pre (copy-sequence workbench--changed)
                    (copy-sequence workbench--created) workbench--review-signature args))
         (old workbench--state))
    (if (not workbench-async-history)
        (funcall success (workbench--history-worker job))
      (setq workbench--history-job job workbench--history-error nil)
      (workbench--set-state 'writing)
      (emacs-harness-job
       "workbench-git" 'workbench--history-worker job
       (lambda (value why)
         (emacs-harness-live-when-free
          (lambda ()
            (when (eq workbench--history-job job)
              (setq workbench--history-job nil)
              (workbench--set-state (if (and why (memq action '(restore detect))) 'reviewing old))
              (condition-case err
                  (cond
                   (why (error "%s" why))
                   ((not (equal root (workbench--root)))
                    (error "Configuration changed.  Check Git in %s" root))
                   (t (funcall success value)))
                ((error quit)
                 (setq workbench--history-error (error-message-string err))
                 (when failure (funcall failure workbench--history-error))
                 (message "Workbench · %s · %s" action workbench--history-error)))))))))))

(defun workbench--history-ready-to-exit ()
  "Keep normal shutdown from cutting short an in-flight Git mutation."
  (if workbench--history-job (progn (message "Workbench is finishing Git work") nil) t))



(defun workbench--commit (subject files)
  "Record SUBJECT for FILES and journal only a successful commit."
  (workbench--history
   'commit (list subject files)
   (lambda (committed)
     (when committed
       (push (cons 'extension (car (split-string (format "workbench: %s" subject) "\n")))
             emacs-harness-journal)
       t))))

;;;; The agent session

(defun workbench--context-prompt ()
  "Return the system-prompt addendum: the charter of the config's agent."
  (let ((root (workbench--root)))
    (format "You are Workbench, the configuration assistant for the running Emacs \
at `%s`, version %s. Choose the smallest operation that satisfies the request:
- An answer for questions. Inspect live state with describe, apropos, \
source and messages before diagnosing a problem. Do not edit anything.
- An action for a one-time edit. Use eval in the original buffer at the \
captured point or selection. Do not save files for a buffer-only request.
- An extension file for persistent behavior. Explain what will persist.
If the intended scope is ambiguous, ask before applying a change.

Write each independent extension to `%s<name>.el`. Keep definitions at the \
top level. Register every runtime change inside a workbench-extension form \
using reversible effects. For example:

    ;;; -*- lexical-binding: t; -*-
    (defun my-duplicate-line () \"Duplicate the current line.\" ...)

    (workbench-extension duplicate-line
      \"Duplicate the current line with C-c d.\"
      (workbench-key global-map \"C-c d\" #'my-duplicate-line)
      (workbench-set 'scroll-margin 3)
      (workbench-hook 'prog-mode-hook #'display-line-numbers-mode)
      (workbench-enable 'global-auto-revert-mode)
      (workbench-after 'org
        (workbench-key org-mode-map \"C-c d\" #'my-duplicate-line)))

The effects are `workbench-set', `workbench-key', `workbench-hook', `workbench-advice', \
`workbench-enable', `workbench-disable', `workbench-add' (for `add-to-list'), \
`workbench-timer' (wrapping `run-at-time' or `run-with-idle-timer') and \
`(workbench-effect WHAT DO UNDO)' for anything else. `workbench-after' defers \
effects until a library is loaded by something else: it loads nothing itself, \
so a mode or a theme that a package brings is switched on outright (calling it \
loads the package), never inside a `workbench-after' for that same package, where \
it would wait for ever. The top level of an extension file holds definitions and \
nothing else, and never one over a function that already exists. Inside \
the extension, never `setq', `global-set-key', `define-key', `add-hook', \
`advice-add' or a bare mode call: they cannot be taken back, and the \
change will be returned to you. So will a call to a function that does not \
exist: the file is compiled with the libraries it names, so `require' the \
library a function of yours calls into, or put what needs it in \
`workbench-after'. The body of an extension may run more than once in a session, so \
it must do the same thing each time. Install a package with a top-level `(use-package NAME \
:ensure t :defer t)' — or this configuration's own spelling, such as \
`:straight t' — and nothing else in it. The docstring of the extension \
is what the user asked for, in their words.

Emacs runs Lisp on the one thread that reads keys and draws the screen. \
Nothing an extension adds may wait or work for long there: no `sleep-for', no \
synchronous processes or network calls, nothing heavy on \
`post-command-hook' or the change hooks. Start a process and take its \
answer in a sentinel instead.

Engineering:
- Prefer, in order: what Emacs already does; an established, maintained \
package; code of your own, and only as much as the extension needs. Before \
writing a function, `apropos` for it: Emacs often has the command already.
- When an extension overlaps an existing one, change that file instead of adding \
a parallel one; delete what your change makes obsolete.
- What the configuration already has outside `%s' stays where it is; edit \
it in place when an extension is about it. `init.el' stays a thin bootstrap.
- Every definition gets a docstring whose first line is a full sentence.
- Keep `%s' as the user's manual of this configuration: a concise \
reference of what it offers and on which keys. Update it with every extension \
that changes something they would look up.
- Check before you write, not after: is the key free, does the option \
exist, what is its value now. An extension file goes live only once your turn has \
ended, so the tools cannot show you its effect.
- Finish with a short report in the user's language: what changed, the \
exact keys and commands, and what you considered and rejected.

Hard rules:
- Edit only files under the config root, by absolute path; never touch \
`.git/'.
- Do not run git and do not load, reload or restart Emacs: the Emacs side \
validates your edits, commits them and switches them on itself."
            root emacs-version
            (file-relative-name (file-name-as-directory workbench-extension-directory)
                                root)
            (file-relative-name (file-name-as-directory workbench-extension-directory)
                                root)
            workbench-manual-file)))

(defun workbench--agent-command ()
  "Return the argv of the config's agent: elmee, carrying the charter."
  (append (emacs-harness-chat-command)
          (list "--append-system-prompt" (workbench--context-prompt))))

(defun workbench--buffer ()
  "Return the chat about this configuration, creating it when needed.
It is an ordinary `workbench-chat' whose turns are bracketed by the
pipeline: a snapshot before, change detection and validation after."
  (let ((chat (workbench-chat-open (workbench--root) :name workbench-buffer
                                       :group "Workbench" :label "Configuration"
                                       :command (workbench--agent-command)
                                       :start #'workbench--turn-starting
                                       :finish #'workbench--turn-ended)))
    ;; An extension is judged by what Emacs becomes, not by reading its Lisp:
    ;; the files of the configuration are not put on the screen.
    (with-current-buffer chat
      (setq-local emacs-harness-follow-seconds nil))
    chat))

(defun workbench--abandon ()
  "Stop checking and forget the pending change; what it wrote stays written."
  ;; Forgotten before it is stopped: stopping it runs its sentinel, and its
  ;; verdict must find nobody waiting.
  (let ((checking workbench--validation))
    (setq workbench--validation nil)
    (cond ((functionp checking) (funcall checking))
          ((and (processp checking) (process-live-p checking)) (delete-process checking))))
  (when workbench--changed
    (message "Workbench · the pending change is left in the files: git shows it"))
  (workbench--reset)
  (workbench--set-state 'idle))

(defun workbench--emit (text &optional face)
  "Write TEXT (in FACE) into the config chat as an aside."
  (emacs-harness-chat-note text face (workbench--buffer)))

;;;; Turns

(defun workbench--turn-starting (label)
  "Open the pipeline for a turn of the config chat.
LABEL is what was asked — it becomes part of the commit message — or
the symbol `note' for a follow-up workbench sent on its own.  Called for
every turn, typed into the chat or made as an extension, before it is sent;
an error here refuses it."
  (workbench--require-ready)
  ;; An extension written where init.el does not look would be gone at restart,
  ;; and one git is told to ignore would never be noticed at all.
  (unless (and (file-directory-p workbench-extension-directory)
               (file-in-directory-p workbench-extension-directory (workbench--root)))
    (user-error "Workbench: run M-x workbench-setup first — this configuration has \
nowhere to keep extensions yet"))
  (let ((refine (or workbench--changed (eq workbench--state 'reviewing))))
    (if workbench-async-history
        (cons :defer
              (lambda (ready)
                (workbench--history
                 'snapshot (list workbench-extension-directory (and refine t))
                 (lambda (snapshot)
                   (funcall ready nil
                            (lambda ()
                              (unless refine
                                (setq workbench--pre (car snapshot)
                                      workbench--pre-untracked (cadr snapshot)
                                      workbench--created nil))
                              (workbench--begin-turn label refine))))
                 ready)))
      (when (workbench--git-p "check-ignore" "-q" workbench-extension-directory)
        (user-error "Workbench: %s is ignored by git" (abbreviate-file-name workbench-extension-directory)))
      (unless refine (workbench--snapshot))
      (workbench--begin-turn label refine))))

(defun workbench--begin-turn (label refine)
  "Begin the approved turn with LABEL, preserving the baseline for REFINE."
  (unless refine (setq workbench--request nil workbench--repairs 0))
  (unless (eq label 'note)
    (setq workbench--request (if workbench--request (concat workbench--request "; " label) label)))
  (setq workbench--review-signature nil)
  (workbench--set-state 'thinking))

;;;###autoload
(define-minor-mode workbench-runtime-mode
  "Request temporary changes to the running editor.
Use `workbench-persist' to request a permanent extension later."
  :global t :group 'workbench :lighter " WB temporary")

(defconst workbench--runtime-note
  "[Runtime only. Use eval for temporary changes to the live editor.
Do not write files, install packages or change the configuration on disk.
Explain which changes will disappear at restart.]"
  "Additional instructions for temporary changes.")

(defvar workbench--runtime nil
  "Non-nil when the turn in flight may not change the configuration.")

(defun workbench--submit (extension &optional label region)
  "Send EXTENSION with optional REGION to the config's agent.
The transcript and the commit message use LABEL instead when given; the
symbol `silent' marks a follow-up workbench asked for on its own, which
stays out of the commit message and shows as a note."
  (workbench--require-ready)
  (let ((silent (eq label 'silent)))
    (when silent (workbench--emit "↻ fixing what was not accepted\n"))
    (setq workbench--runtime workbench-runtime-mode)
    (emacs-harness-chat-submit-isolated (workbench--buffer)
                               (if workbench--runtime
                                   (concat extension "\n\n" workbench--runtime-note)
                                 extension)
                               (if silent 'note (or label extension)) (and region (list region)))
    (message "Workbench · working · M-x workbench-abort to stop")))

(defun workbench--turn-ended (stop)
  "Close the pipeline for a turn of the config chat that ended with STOP.
Not from where this is called, which is the agent's process filter:
what follows runs git, may load files and may ask a question."
  (emacs-harness-live-when-free (lambda () (workbench--finish-turn stop))))

(defun workbench--detect-changes (&optional done)
  "Collect the changed set and call DONE after the Git job finishes.
Batch callers without a continuation inspect their fixture synchronously."
  (let* ((chat (get-buffer workbench-buffer))
         (args (list workbench--pre-untracked workbench-extension-directory workbench-manual-file
                     (and chat (emacs-harness-chat-touched chat))))
         (accept (lambda (result)
                   (setq workbench--changed (nth 0 result) workbench--created (nth 1 result))
                   (when (nth 2 result) (workbench--emit (nth 2 result)))
                   (when done (funcall done)))))
    (if done (workbench--history 'detect args accept)
      (funcall accept (workbench--git-detect (nth 3 args))))))

(defun workbench--finish-turn (&optional stop)
  "End the turn in flight: detect what it changed, then validate and review.
STOP is why the turn ended; anything but a normal end means the agent
did not finish what it was doing, and what it left is held for review
rather than validated and applied.  A no-op unless a turn is actually
in flight, so late or duplicate agent events cannot re-run the pipeline."
  (when (eq workbench--state 'thinking)
    (if (not workbench-async-history)
        (workbench--after-detection stop nil)
      (workbench--detect-changes (lambda () (workbench--after-detection stop t))))))

(defun workbench--after-detection (stop detected)
  "Continue a turn after STOP with DETECTED results or detect in batch."
  (when (eq workbench--state 'thinking)
    (condition-case err
        (progn
          (unless detected (workbench--detect-changes))
          (cond
           ((null workbench--changed)
            (setq workbench--verdict nil workbench--repairs 0)
            (workbench--set-state 'idle)
            (emacs-harness-chat-say (workbench--buffer)))
           (workbench--runtime
            ;; Asked to leave the configuration alone, and it did not.
            (workbench--history
             'restore nil
             (lambda (_)
               (workbench--reset)
               (workbench--set-state 'idle)
               (message "Workbench · runtime only — the configuration was put back as it \
was; M-x workbench-persist writes down what should stay"))))
           ((not (member stop '(nil "end_turn")))
            ;; Stopped, refused or dead in the middle of an edit.  Half a
            ;; change is nobody's extension: it is neither committed nor thrown
            ;; away unasked.
            (setq workbench--verdict nil workbench--repairs 0)
            (workbench--set-state 'reviewing)
            (message "Workbench · the request did not finish — %d file(s) left \
half-changed: M-x workbench-diff shows them, M-x workbench-reject restores them"
                     (length workbench--changed)))
           (t
            (workbench--set-state 'validating)
            (message "Workbench · validating %d file(s)…" (length workbench--changed))
            (workbench--validate))))
      ;; Whatever went wrong — git refusing, say — must not leave a turn
      ;; that is over looking like one that is still going.  Nor is what
      ;; it wrote forgotten: it waits to be looked at again.
      (error
       (workbench--set-state 'reviewing)
       (message "Workbench · the request ended, but its changes could not be read (%s) — M-x workbench-diff tries again"
                (error-message-string err))))))

(defun workbench--validate ()
  "Inspect files outside the event loop, then check live names and startup."
  (let* ((root (workbench--root))
         (files (mapcar (lambda (file) (expand-file-name file root)) workbench--changed))
         (extensions (cl-loop for file in workbench--changed
                          for path = (expand-file-name file root)
                          when (and (workbench--extension-file-p file) (file-exists-p path)) collect path))
         (request (list files extensions (eq workbench-validate 'parens)))
         (token (list 'scan)))
    (setq workbench--validation token)
    (cl-labels
        ((finish (verdict)
           (emacs-harness-live-when-free
            (lambda ()
              (when (eq token workbench--validation)
                (if (equal root (workbench--root)) (workbench--judged verdict)
                  (setq workbench--validation nil)
                  (workbench--set-state 'reviewing)
                  (message "Workbench · configuration changed · review %s" root))))))
         (scanned (result why)
           (when (eq token workbench--validation)
             (pcase-let* ((`(,problems ,names ,cautions ,parens) result)
                          (conflicts (cl-loop for (name . file) in names
                                              append (workbench-validate-name name file)))
                          (errors (append problems conflicts)))
               (setq workbench--cautions cautions)
               (cond
                (why (finish (cons nil why)))
                ((not (equal root (workbench--root))) (finish '(nil . "Configuration changed")))
                (errors (finish (cons nil (string-join errors "\n  "))))
                (parens (finish parens))
                (t
                 (let ((process (workbench-validate-starts
                                 (or (workbench--init-file) (expand-file-name "init.el" root))
                                 files #'finish extensions)))
                   (when (processp process) (setq token process workbench--validation process)))))))))
      (if (not workbench-async-history)
          (scanned (workbench-validate-scan request) nil)
        (let ((cancel (emacs-harness-job "workbench-validate" 'workbench-validate-scan request #'scanned)))
          (when (and (consp token) (eq token workbench--validation))
            (setq token cancel workbench--validation cancel)))))))

(defun workbench--judged (verdict)
  "Act on VERDICT, (OK . DETAIL), for the change that was being checked."
  (when (eq workbench--state 'validating)
    (setq workbench--verdict verdict workbench--validation nil)
    (workbench--set-state 'reviewing)
    (cond
     ((not (car verdict))
      (cond
       ;; A broken change is the agent's problem before it is the user's:
       ;; hand the error back and let it try again.
       ((< workbench--repairs workbench-repair-attempts) (workbench--repair verdict))
       ;; Out of attempts.  Someone who asked to review diffs gets one;
       ;; someone who did not is not handed a diff and an elisp error to
       ;; judge — the change is undone and said so plainly.
       ((workbench--confirm-p 'extension) (setq workbench--repairs 0) (workbench--show-diff))
       (t (workbench--give-up verdict))))
     ;; What could make every keystroke wait is shown before it is in
     ;; place, not mentioned after — as a diff to apply or reject, not as
     ;; a question that a key meant for a buffer could answer.
     ((or (workbench--confirm-p 'extension)
          (and workbench--cautions (workbench--confirm-p 'risky-code)))
      (setq workbench--repairs 0)
      (workbench--show-diff))
     (t (setq workbench--repairs 0) (workbench-apply)))))

(defun workbench--repair (verdict)
  "Ask the agent to fix the change that failed validation with VERDICT."
  (cl-incf workbench--repairs)
  (message "Workbench · that change cannot be applied — asking the agent to fix it (%d/%d)…"
           workbench--repairs workbench-repair-attempts)
  (workbench--submit
   (format "Your change was not accepted:

  %s

Fix it: find the mistake in what you just edited and correct it, keeping \
the original request satisfied.  Do not start over and do not widen the \
change.  Reply with a one-line note of what was wrong." (cdr verdict))
   'silent))

(defun workbench--give-up (verdict)
  "Undo the change that kept failing validation with VERDICT, and say so."
  (let ((extension workbench--request))
    (setq workbench--repairs 0)
    (workbench--history
     'restore nil
     (lambda (_)
    (workbench--reset)
    (workbench--set-state 'idle)
    ;; As when an extension is applied: someone who asked for no review is
    ;; looking at the editor, and one line there says what happened.
    (when (workbench--confirm-p 'extension) (display-buffer (workbench--buffer)))
    (message "Workbench · validation failed — \"%s\" could not be applied (%s), so \
nothing was changed"
             (truncate-string-to-width extension 40 nil nil "…")
             (truncate-string-to-width (cdr verdict) 60 nil nil "…"))))))

;;;; Review: diff buffer, apply / reject

(defvar workbench-diff--override-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map diff-mode-shared-map)
    (define-key map "?" #'emacs-harness-ui-choose)
    (define-key map (kbd "C-c ?") #'emacs-harness-ui-choose)
    (define-key map "n" #'diff-hunk-next)
    (define-key map "p" #'diff-hunk-prev)
    (define-key map "a" #'workbench-apply)
    (define-key map "r" #'workbench-reject)
    (define-key map "q" #'quit-window)
    map)
  "Review keys; wins over `diff-mode-shared-map' in the read-only buffer.")

(emacs-harness-ui-list-keys workbench-diff--override-map #'diff-hunk-next #'diff-hunk-prev)

(define-derived-mode workbench-diff-mode diff-mode "workbench-diff"
  "Review a pending extension: \\`a' applies, \\`r' rejects."
  (setq-local header-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose) ("n" "next" diff-hunk-next)
                 ("p" "previous" diff-hunk-prev) ("a" "apply" workbench-apply)
                 ("r" "reject" workbench-reject) ("q" "back" quit-window)))
              emacs-harness-ui-target (lambda () (list workbench--state workbench--request))
              emacs-harness-ui-actions
              (lambda ()
                (append '(("Next hunk" . diff-hunk-next)
                          ("Previous hunk" . diff-hunk-prev))
                        (when (eq workbench--state 'reviewing)
                          '(("Apply extension" . workbench-apply) ("Reject extension" . workbench-reject)))
                        '(("Close" . quit-window)))))
  (emacs-harness-review-register #'workbench--review-items)
  (setq buffer-read-only t)
  (push (cons 'buffer-read-only workbench-diff--override-map)
        minor-mode-overriding-map-alist))

(defun workbench--review-items ()
  "Expose only an active, rendered review for the current configuration."
  (when (and (eq workbench--state 'reviewing) workbench--review-signature
             (eq (current-buffer) (get-buffer workbench-diff-buffer)))
    (list (emacs-harness-review-item
           :id workbench--review-signature :kind 'extension :title (or workbench--request "Review pending")
           :detail (string-join workbench--changed "\n")
           :visit (lambda () (goto-char (point-min)))))))

(defvar workbench--cancel-review nil "Cancel the currently rendering diff.")

(defun workbench--stop-review ()
  "Stop obsolete diff work and remove its attention marker."
  (when workbench--cancel-review
    (funcall workbench--cancel-review)
    (setq workbench--cancel-review nil))
  (when-let* ((buf (get-buffer workbench-diff-buffer)))
    (with-current-buffer buf (emacs-harness-forget))))

(defun workbench--show-diff (&optional select)
  "Build a review off the command loop, opening it immediately with SELECT."
  (workbench--stop-review)
  (setq workbench--review-signature nil)
  (let* ((root (workbench--root))
         (default-directory root)
         (base workbench--pre)
         (files (copy-sequence workbench--changed))
         (buf (get-buffer-create workbench-diff-buffer)))
    (with-current-buffer buf
      (special-mode)
      (setq default-directory root)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Preparing review…  q back\n"))
      (emacs-harness-publish 'working "Preparing review"))
    (when select (pop-to-buffer buf))
    (cl-labels
        ((fresh ()
           (and (buffer-live-p buf) (eq workbench--state 'reviewing)
                (equal base workbench--pre) (equal files workbench--changed)
                (equal root (workbench--root))))
         (run (args callback)
           (let ((default-directory root))
             (setq workbench--cancel-review
                   (emacs-harness-process
                    (append '("git" "diff" "--no-color" "--no-ext-diff" "--no-textconv")
                            args)
                    (lambda (status text)
                      (setq workbench--cancel-review nil)
                      (when (fresh)
                        (if (zerop status)
                            (funcall callback text)
                          (with-current-buffer buf
                            (let ((inhibit-read-only t))
                              (erase-buffer)
                              (insert "Review failed. M-x workbench-diff retries.\n" text))
                            (emacs-harness-publish 'failed "Cannot read diff"))))))))))
      (run (list "--relative" "--name-only" "-z" "HEAD" base)
           (lambda (names)
             (let ((mixed (cl-intersection files (split-string names "\0" t) :test #'equal)))
               (run (append (list "--relative" base "--") files)
                    (lambda (diff) (workbench--render-review buf mixed diff)))))))))

(defun workbench--render-review (buf mixed diff)
  "Present DIFF in BUF, noting previously edited files MIXED."
  (setq workbench--review-signature (secure-hash 'sha256 (string-trim diff)))
  (with-current-buffer buf
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert
       (propertize (format "Request · %s\n" workbench--request) 'face 'bold)
       (pcase workbench--verdict
         (`(t . ,detail) (propertize (format "✓ %s\n" detail) 'face 'success))
         (`(nil . ,detail)
          (propertize (format "✗ validation FAILED: %s\n" detail)
                      'face 'error))
         (_ (propertize "· not validated\n" 'face 'shadow)))
       (if workbench--cautions
           (propertize (format "⚠ could slow Emacs down: uses %s\n"
                               (mapconcat #'symbol-name workbench--cautions ", "))
                       'face 'warning)
         "")
       (format "files: %s\n" (string-join workbench--changed " · "))
       (if mixed
           (propertize (format "⚠ includes your earlier uncommitted edits: %s\n"
                               (string-join mixed " · "))
                       'face 'warning)
         "")
       (propertize
        "[a] apply · commit · reload    [r] reject (restore)    [q] quit\n\n"
        'face 'shadow)
       diff "\n"))
    (workbench-diff-mode)
    (goto-char (point-min))
    (emacs-harness-publish 'review (or workbench--request "Review pending")))
  (unless (get-buffer-window buf)
    (message "Workbench · ready for review · M-x workbench-diff or M-x emacs-harness-next-attention")))

(defun workbench--reset ()
  "Forget the pending extension's change set."
  (workbench--stop-review)
  (setq workbench--review-signature nil)
  (emacs-harness-review-changed)
  (setq workbench--changed nil workbench--created nil workbench--verdict nil
        workbench--cautions nil workbench--repairs 0))

(defun workbench--quit-diff ()
  "Dismiss the review window when it is showing."
  (when-let* ((window (get-buffer-window workbench-diff-buffer)))
    (quit-window nil window)))

(defun workbench--refresh (files)
  "Bring the session to what FILES, relative to the root, now say.
An extension file is switched off and loaded again, and one that is gone is
switched off; that is exact, and needs no restart.  Any other Elisp
file is loaded — init.el last, so that what it wires up finds the fresh
definitions — and one that fails to load offers a restart."
  (let* ((root (workbench--root))
         (els (cl-remove-if-not (lambda (f) (string-suffix-p ".el" f)) files))
         (extensions (cl-remove-if-not #'workbench--extension-file-p els))
         (rest (cl-set-difference els extensions :test #'equal))
         (init (member "init.el" rest))
         (ordered (append (remove "init.el" rest) (and init '("init.el"))))
         failed)
    ;; Validation ran in another Emacs: a package it installed is on disk,
    ;; and this session has to be told before an extension asks for it.
    (when (and extensions (or (bound-and-true-p package--initialized)
                          (bound-and-true-p package--activated)))
      (let ((had package-activated-list))
        (package-initialize)
        (unless (eq had package-activated-list)
          (workbench-packages-reload-shadowed))))
    (dolist (file extensions)
      (let ((path (expand-file-name file root)))
        (if (file-exists-p path)
            (workbench-extension-load-file path)
          (workbench-extension-forget-file path))))
    ;; Which extensions are kept off is a file like any other.
    (when (cl-some (lambda (file) (equal (file-name-nondirectory file) ".off"))
                   files)
      (workbench-extension-sync))
    (dolist (file ordered)
      (when (file-exists-p (expand-file-name file root))
        (condition-case err
            (load (expand-file-name file root) nil t)
          (error (push (format "%s: %s" file (error-message-string err))
                       failed)))))
    (run-hooks 'workbench-changed-hook)
    (when (and failed
               (y-or-n-p (format "Reload failed (%s) — restart Emacs? "
                                 (string-join (nreverse failed) "; "))))
      (if (fboundp 'restart-emacs) (restart-emacs)
        (message "Workbench · restart-emacs unavailable — please restart manually")))))

;;;###autoload
(defun workbench-diff ()
  "Show (or re-show) the diff of the pending change set."
  (interactive)
  (workbench--require-ready)               ; errors only while a turn is in flight
  (if (and (null workbench--changed) (eq workbench--state 'reviewing))
      (if workbench-async-history
          (workbench--detect-changes #'workbench--present-diff)
        (workbench--detect-changes)
        (workbench--present-diff))
    (workbench--present-diff)))

(defun workbench--present-diff ()
  "Display the detected change set or end an empty review."
  (unless workbench--changed
    (workbench--set-state 'idle)
    (user-error "Workbench: no pending changes"))
  (workbench--set-state 'reviewing)
  (workbench--show-diff t))

(defun workbench-apply ()
  "Commit the pending extension and make it live."
  (interactive)
  (unless (eq workbench--state 'reviewing)
    (user-error "Workbench: nothing under review (state: %s)" workbench--state))
  (unless (car-safe workbench--verdict)
    (unless (yes-or-no-p
             (format "%s — apply anyway? "
                     (if workbench--verdict
                         (format "Validation failed (%s)" (cdr workbench--verdict))
                       "The change set was not validated")))
      (user-error "Workbench: not applied")))
  (let ((subject (format "workbench: %s" workbench--request)))
    (workbench--history
     'apply (list subject)
     (lambda (_sha)
       (push (cons 'extension (car (split-string subject "\n"))) emacs-harness-journal)
       (workbench--applied)))))

(defun workbench--applied ()
  "Refresh the live configuration after Git succeeds."
  (let ((files workbench--changed)
        (extension workbench--request)
        (caution (if workbench--cautions
                     (format " · ⚠ uses %s, which can slow Emacs down"
                             (mapconcat #'symbol-name workbench--cautions ", "))
                   "")))
    (workbench--reset)
    (workbench--quit-diff)
    (workbench--set-state 'idle)
    (workbench--refresh files)
    (if (workbench--confirm-p 'extension)
        ;; The agent's report documents what was added and how to use it.
        (display-buffer (workbench--buffer))
      ;; In the frictionless flow the change is already live and the user is
      ;; looking at the editor, not at us: one line saying what happened and
      ;; how to take it back beats a window they did not ask for.
      (message "Workbench · %s · %s · M-x workbench-undo takes it back%s"
               (truncate-string-to-width extension 60 nil nil "…")
               (string-join files " · ") caution))))

(defun workbench-reject ()
  "Reject the pending change and restore the previous file contents."
  (interactive)
  (unless (eq workbench--state 'reviewing)
    (user-error "Workbench: nothing under review (state: %s)" workbench--state))
  (workbench--history
   'restore nil
   (lambda (_)
     (workbench--reset)
     (workbench--quit-diff)
     (workbench--set-state 'idle)
     (message "Workbench · extension rejected — config restored"))))

;;;; Undo — one `workbench-undo' for every kind of change

(defun workbench--undo-extension (subject &optional entry)
  "Inspect the last extension with SUBJECT and retire journal ENTRY on success."
  (workbench--history
   'inspect (list subject)
   (lambda (plan)
     (let ((head (plist-get plan :subject))
           (overlap (plist-get plan :overlap))
           (rewritten (plist-get plan :rewritten)))
       (when (or overlap (null subject) rewritten (workbench--confirm-p 'undo))
         (unless (y-or-n-p
                  (format "%s%s%sUndo \"%s\" — delete the commit entirely? "
                          (if rewritten "This commit was changed after workbench made it, so edits you had not committed before the extension cannot be given back.  " "")
                          (if subject "" "No workbench change journaled this session.  ")
                          (if overlap (format "Your later edits to %s go too.  "
                                              (string-join overlap ", ")) "")
                          head))
           (user-error "Workbench: not undone")))
       (workbench--history
        'undo (list plan)
        (lambda (files)
          (when entry (setq emacs-harness-journal (delq entry emacs-harness-journal)))
          (message "Workbench · dropped: %s" head)
          (workbench--refresh files)))))))


;;;###autoload
(defun workbench-undo ()
  "Undo the most recent workbench-made change, whatever its kind.
An applied extension is, after confirmation, deleted from history entirely
\(no commit/revert pairs in the log) and switched off in this session;
what a command, a quick command or the agent's own code did to a buffer is
undone in that buffer.  When the session journal is empty (a fresh Emacs),
offers to drop HEAD if it is a workbench commit.  `workbench-journal' previews
the stack."
  (interactive)
  (workbench--require-idle)
  (let ((entry (car emacs-harness-journal)))
    (pcase entry
      (`(cast . ,_) (emacs-harness-live-undo entry) (pop emacs-harness-journal))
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
                  (`(cast ,buf ,_ ,_ ,name)
                   (format "run  %s in %s" name
                           (if (buffer-live-p buf) (buffer-name buf)
                             "a dead buffer")))))
              emacs-harness-journal "\n"))))

(provide 'workbench-pipeline)
;;; workbench-pipeline.el ends here
