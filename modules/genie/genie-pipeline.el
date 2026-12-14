;;; genie-pipeline.el --- A wish about the configuration, start to finish -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Version: 0.20.0
;; Keywords: tools, convenience
;; URL: https://github.com/bes-dev/emacs-harness.el/tree/main/modules/genie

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

;; The configuration has an agent of its own: an ordinary genie chat
;; about the directory the config lives in, carrying a charter that says
;; how this configuration is built.  This file is what brackets each of
;; its turns:
;;
;;   before   the worktree is noted, to measure the turn against
;;   after    what changed is checked — a wish that cannot be taken back
;;            and a config that no longer loads both go back to the agent
;;            to fix — then reviewed as a diff when that is asked for,
;;            committed as "genie: <wish>" and made live
;;
;; Made live means the session is brought to what the files now say:
;; a wish file is switched off and loaded again, one that is gone is
;; switched off, anything else is loaded.  `genie-undo' is the same
;; walk backwards: the commit is dropped and the session follows.
;;
;; A turn that changes nothing is simply an answer, or something done on
;; the spot through the agent's tools; the pipeline has nothing to add.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'diff-mode)
(require 'package)
(require 'genie-wish)
(require 'genie-live)
(require 'genie-validate)
(require 'genie-packages)
(require 'genie-chat)
(require 'emacs-harness)
(require 'emacs-harness-review)
(require 'genie-trail)

(defcustom genie-config-root user-emacs-directory
  "Root of the configuration the genie may edit.
Must be a git repository; `genie-setup' makes it one."
  :type 'directory :group 'genie)

(defcustom genie-repair-attempts 2
  "How many times a change that fails validation is handed back to the agent.
The error goes back to the agent to fix, which is where a broken change
belongs before it reaches a person.  When the attempts run out, someone
reviewing diffs is shown one; for everyone else the change is undone and
reported in plain words.  Zero disables repair."
  :type 'integer :group 'genie)

(defcustom genie-manual-file "GENIE.md"
  "The config's user manual, relative to `genie-config-root'.
The agent keeps it updated as the config grows: a concise reference of
the features and keybindings each wish added.  Open it with `genie-manual'."
  :type 'string :group 'genie)

(defconst genie-buffer "*genie*"
  "Name of the chat about the configuration.")

(defconst genie-diff-buffer "*genie-diff*"
  "Name of the pending-wish review buffer.")

(defvar genie--state 'idle
  "The turn state machine: `idle', `thinking', `validating' or `reviewing'.
New turns start from `idle' or `reviewing' (a refinement); `thinking'
covers an agent turn in flight; `validating' the async batch check.")
(defvar genie--wish nil "Wish text of the pending turn(s), used as commit message.")
(defvar genie--pre nil "Commit capturing the pre-wish worktree (restore point).")
(defvar genie--pre-untracked nil "Files already untracked before the wish.")
(defvar genie--changed nil "Files changed by the pending wish.")
(defvar genie--created nil "Files newly created by the pending wish.")
(defvar genie--verdict nil "Validation result (OK . DETAIL), or nil when unknown.")
(defvar genie--cautions nil
  "What the pending change does that could slow Emacs down, for a person to weigh.")
(defvar genie--repairs 0 "Repair turns spent on the change under validation.")
(defvar genie--validation nil
  "The process checking the pending change, or nil.
A verdict from any other is for a change that is no longer pending.")

;;;; What genie is busy with

(defvar genie--working nil
  "What genie is busy with right now, as (WHO . DOING).
A turn and a spell being conjured are separate things that can both be
going on; each says so under its own name and unsays it when done.")

(defvar genie--spinner-index 0 "Current frame of the activity animation.")
(defvar genie--spinner-timer nil "Timer animating the mode line while genie works.")

(defun genie--activity ()
  "Return the animated activity string for the mode line, \"\" when quiet.
The animation is one to three trailing dots after the word, kept
deliberately ASCII: fancier spinner glyphs render as identical boxes
under fonts that lack them, which looks frozen.  The dots are padded so
the mode line does not jitter."
  (if genie--working
      (format " 🧞 %s%-3s" (mapconcat #'cdr genie--working ", ")
              (make-string (1+ (mod genie--spinner-index 3)) ?.))
    ""))

;; Put straight into `global-mode-string' rather than through a variable:
;; the form calls whatever `genie--activity' is defined right now, so a
;; hot-reloaded genie animates without anything having to be healed.
(defconst genie--indicator '(:eval (genie--activity))
  "The mode-line element showing genie activity in every buffer.")

(defun genie--install-indicator ()
  "Put the activity indicator in `global-mode-string', once."
  (unless (listp global-mode-string)
    (setq global-mode-string (list "" global-mode-string)))
  (unless (member genie--indicator global-mode-string)
    (setq global-mode-string (append global-mode-string (list genie--indicator)))))

(defun genie--busy (who doing)
  "Say that WHO is DOING something, or with DOING nil that it is done.
The mode line shows it in every buffer for exactly as long."
  (genie-trail-step (and doing (not genie--working)) doing)
  (setf (alist-get who genie--working nil 'remove) doing)
  (cond
   ((and genie--working (not genie--spinner-timer))
    (genie--install-indicator)
    (setq genie--spinner-index 0
          genie--spinner-timer
          (run-at-time 0 0.4 (lambda ()
                               (cl-incf genie--spinner-index)
                               (force-mode-line-update t)))))
   ((and genie--spinner-timer (not genie--working))
    (cancel-timer genie--spinner-timer)
    (setq genie--spinner-timer nil)))
  (force-mode-line-update t))

(defvar genie--answered nil
  "A function to call once with the genie's next answer, in place of saying it.")

(defun genie--doing (chat what)
  "Show in the mode line WHAT the agent of CHAT is doing; nil when it is done.
The genie's own turn is over when the turn machine says so, which is
after validation, not when its agent stops talking."
  (let ((own (eq chat (get-buffer genie-buffer))))
    (unless (and own (not what))
      (genie--busy (if own 'turn chat)
                   (and what (truncate-string-to-width what 44 nil nil "…"))))))

(setq emacs-harness-chat-activity-function #'genie--doing)

;;;; The state machine

(defun genie--set-state (state)
  "Move the turn machine to STATE, and show it for as long as it works."
  (setq genie--state state)
  (genie--busy 'turn (pcase state
                       ('thinking "thinking")
                       ('validating "validating")
                       ('writing "updating Git"))))

(defun genie--require-ready ()
  "Signal a friendly error unless a new turn may start now."
  (pcase genie--state
    ('writing (user-error "Genie is updating Git"))
    ('thinking (user-error "Genie is busy — wait, or M-x genie-abort"))
    ('validating (user-error "Genie is validating the last change — a moment"))
    (_ nil)))

(defun genie--require-idle ()
  "Signal unless nothing is pending: no turn, no check, no change to review."
  (unless (eq genie--state 'idle)
    (user-error "Genie: finish the current cycle first (state: %s)"
                genie--state)))

;;;; Git plumbing

(defun genie--root ()
  "Return `genie-config-root' as an expanded directory name."
  (file-name-as-directory (expand-file-name genie-config-root)))

(defun genie--init-file ()
  "Return the init file of the configuration, or nil if it has none.
That is init.el in the root, or the file Emacs was started from when it
is kept there under another name."
  (let ((init (expand-file-name "init.el" (genie--root))))
    (cond ((file-exists-p init) init)
          ((and user-init-file
                (file-in-directory-p user-init-file (genie--root)))
           user-init-file))))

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

(defun genie--wish-file-p (file)
  "Return non-nil when FILE, relative to the root, is a wish file."
  (and (string-suffix-p ".el" file)
       (file-in-directory-p (expand-file-name file (genie--root))
                            genie-wish-directory)))

(defvar genie--worker-touched nil "Explicit file list from the active editor for a batch check.")
(defvar genie--worker-notice nil "Notice returned by a batch check.")

(defun genie--own (files)
  "Return those of the new FILES, relative to the root, that are the agent's.
Its to commit, and its to delete when the change is taken back.  That
is a file where wishes are kept, the manual, or one an editing tool of
the agent said it wrote.  Anything else that appeared meanwhile — a
package Emacs installed, a file it auto-saved, something you made — is
not, and is left alone."
  (let* ((root (genie--root))
         (wishes (file-relative-name (file-name-as-directory genie-wish-directory)
                                     root))
         (chat (get-buffer genie-buffer))
         ;; By the file it is, not by how its name was spelled: the agent
         ;; knows the directory by its true name.
         (touched (mapcar #'file-truename (if chat (emacs-harness-chat-touched chat) genie--worker-touched))))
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

(defun genie--detect-changes ()
  "Record in `genie--changed' and `genie--created' what changed since the snapshot.
Files the agent created are staged, which is what puts them in the diff
and lets the commit name them."
  (let* ((appeared (cl-set-difference (genie--untracked) genie--pre-untracked
                                      :test #'equal))
         (new (genie--own appeared)))
    ;; A file the agent made with a shell command looks like any other
    ;; that appeared, and is left as it is; say so rather than nothing.
    (when-let* ((others (cl-set-difference appeared new :test #'equal)))
      (genie--emit (format "%d new file(s) here are not committed, since nothing says they are the agent's: %s\n"
                           (length others)
                           (string-join (seq-take others 3) ", "))))
    (when new
      (apply #'genie--git "add" "--" new)
      (setq genie--created (cl-union genie--created new :test #'equal)))
    (setq genie--changed
          (cl-union (genie--changed-since genie--pre) new :test #'equal))))

(defun genie--pre-dirty ()
  "Return the files that were already uncommitted when the wish started."
  (genie--changed-since "HEAD" genie--pre))

(defun genie--in-commit-p (file commit)
  "Return non-nil when FILE, relative to the root, exists in COMMIT."
  (genie--git-p "cat-file" "-e" (format "%s:./%s" commit file)))

(defvar genie-async-history (not noninteractive)
  "Use isolated Git jobs in interactive sessions, or when testing explicitly.")

(defvar genie--history-job nil "Identity of the current serialized transaction.")
(defvar genie--history-error nil "Last failure in the current Git transaction.")
(defvar genie--review-signature nil "Digest of the last diff offered for review.")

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
         (pcase-let ((`(,genie--pre-untracked ,genie-wish-directory
                                            ,genie-manual-file ,genie--worker-touched) args)
                     (genie--worker-notice nil))
           (cl-letf (((symbol-function 'genie--emit)
                      (lambda (text &rest _) (setq genie--worker-notice text))))
             (genie--detect-changes))
           (list genie--changed genie--created genie--worker-notice)))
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

(defun genie--history (action args success &optional failure)
  "Run ACTION with ARGS and call SUCCESS when the operation settles.
Route a worker refusal to FAILURE when supplied."
  (when genie--history-job (user-error "Genie is already changing history"))
  (let* ((root (genie--root))
         (job (list root action genie--pre (copy-sequence genie--changed)
                    (copy-sequence genie--created) genie--review-signature args))
         (old genie--state))
    (if (not genie-async-history)
        (funcall success (genie--history-worker job))
      (setq genie--history-job job genie--history-error nil)
      (genie--set-state 'writing)
      (emacs-harness-job
       "genie-pipeline" 'genie--history-worker job
       (lambda (value why)
         (emacs-harness-live-when-free
          (lambda ()
            (when (eq genie--history-job job)
              (setq genie--history-job nil)
              (genie--set-state (if (and why (memq action '(restore detect))) 'reviewing old))
              (condition-case err
                  (cond
                   (why (error "%s" why))
                   ((not (equal root (genie--root)))
                    (error "Configuration changed.  Check Git in %s" root))
                   (t (funcall success value)))
                ((error quit)
                 (setq genie--history-error (error-message-string err))
                 (when failure (funcall failure genie--history-error))
                 (message "Genie · %s · %s" action genie--history-error)))))))))))

(defun genie--history-ready-to-exit ()
  "Keep normal shutdown from cutting short an in-flight Git mutation."
  (if genie--history-job (progn (message "Genie is finishing Git work") nil) t))

(add-hook 'kill-emacs-query-functions #'genie--history-ready-to-exit)

(defun genie--commit (subject files)
  "Record SUBJECT for FILES and journal only a successful commit."
  (genie--history
   'commit (list subject files)
   (lambda (committed)
     (when committed
       (push (cons 'wish (car (split-string (format "genie: %s" subject) "\n")))
             genie--journal)
       t))))

(defun genie--commit-now (subject files)
  "Commit FILES of the configuration as \"genie: SUBJECT\", for undo to find.
Return non-nil if there was anything to commit."
  (let ((subject (format "genie: %s" subject)))
    (apply #'genie--git-status "add" "-A" "--" files)
    (unless (apply #'genie--git-p "diff" "--cached" "--quiet" "--" files)
      (apply #'genie--git "commit" "-q" "-m" subject "--" files)
      t)))

;;;; The agent session

(defun genie--context-prompt ()
  "Return the system-prompt addendum: the charter of the config's agent."
  (let ((root (genie--root)))
    (format "You are the genie of the Emacs at `%s`, running live in Emacs \
%s. The user states a wish; you grant it in the form that fits, and say \
which form you chose:

- An answer, when they asked a question. Ask the running Emacs first \
(`describe`, `apropos`, `source`, `messages`) rather than recalling.
- An act, when they want something done now: `eval` runs Lisp in the buffer \
they asked from, at their point, with their region active. A buffer is \
not a file: act on it with `eval`, not with the shell. Nothing is written \
to disk.
- A wish file, when they want Emacs to be different from now on — \
including every time something happens, or every so often. This is the \
only form that changes the configuration.
If a wish could mean two different things, ask before granting it.

A wish file is `%s<name>.el`, one wish to a file, and it must be possible \
to take back while Emacs runs. Two unrelated things asked for at once are \
two files, so that each can be taken back alone. Definitions go at the top level; every \
change to Emacs goes inside one `genie-wish' form, through effects that \
remember the way back:

    ;;; -*- lexical-binding: t; -*-
    (defun my-duplicate-line () \"Duplicate the current line.\" ...)

    (genie-wish duplicate-line
      \"Duplicate the current line with C-c d.\"
      (genie-key global-map \"C-c d\" #'my-duplicate-line)
      (genie-set 'scroll-margin 3)
      (genie-hook 'prog-mode-hook #'display-line-numbers-mode)
      (genie-enable 'global-auto-revert-mode)
      (genie-after 'org
        (genie-key org-mode-map \"C-c d\" #'my-duplicate-line)))

The effects are `genie-set', `genie-key', `genie-hook', `genie-advice', \
`genie-enable', `genie-disable', `genie-add' (for `add-to-list'), \
`genie-timer' (wrapping `run-at-time' or `run-with-idle-timer') and \
`(genie-effect WHAT DO UNDO)' for anything else. `genie-after' defers \
effects until a library is loaded by something else: it loads nothing itself, \
so a mode or a theme that a package brings is switched on outright (calling it \
loads the package), never inside a `genie-after' for that same package, where \
it would wait for ever. The top level of a wish file holds definitions and \
nothing else, and never one over a function that already exists. Inside \
the wish, never `setq', `global-set-key', `define-key', `add-hook', \
`advice-add' or a bare mode call: they cannot be taken back, and the \
change will be returned to you. So will a call to a function that does not \
exist: the file is compiled with the libraries it names, so `require' the \
library a function of yours calls into, or put what needs it in \
`genie-after'. The body of a wish may run more than once in a session, so \
it must do the same thing each time. Install a package with a top-level `(use-package NAME \
:ensure t :defer t)' — or this configuration's own spelling, such as \
`:straight t' — and nothing else in it. The docstring of the wish \
is what the user asked for, in their words.

Emacs runs Lisp on the one thread that reads keys and draws the screen. \
Nothing a wish adds may wait or work for long there: no `sleep-for', no \
synchronous processes or network calls, nothing heavy on \
`post-command-hook' or the change hooks. Start a process and take its \
answer in a sentinel instead.

Engineering:
- Prefer, in order: what Emacs already does; an established, maintained \
package; code of your own, and only as much as the wish needs. Before \
writing a function, `apropos` for it: Emacs often has the command already.
- When a wish overlaps an existing one, change that file instead of adding \
a parallel one; delete what your change makes obsolete.
- What the configuration already has outside `%s' stays where it is; edit \
it in place when a wish is about it. `init.el' stays a thin bootstrap.
- Every definition gets a docstring whose first line is a full sentence.
- Keep `%s' as the user's manual of this configuration: a concise \
reference of what it offers and on which keys. Update it with every wish \
that changes something they would look up.
- Check before you write, not after: is the key free, does the option \
exist, what is its value now. A wish file goes live only once your turn has \
ended, so the tools cannot show you its effect.
- Finish with a short report in the user's language: what changed, the \
exact keys and commands, and what you considered and rejected.

Hard rules:
- Edit only files under the config root, by absolute path; never touch \
`.git/'.
- Do not run git and do not load, reload or restart Emacs: the Emacs side \
validates your edits, commits them and switches them on itself."
            root emacs-version
            (file-relative-name (file-name-as-directory genie-wish-directory)
                                root)
            (file-relative-name (file-name-as-directory genie-wish-directory)
                                root)
            genie-manual-file)))

(defun genie--command ()
  "Return the argv of the config's agent: elmee, carrying the charter."
  (append (emacs-harness-chat-command)
          (list "--append-system-prompt" (genie--context-prompt))))

(defun genie--buffer ()
  "Return the chat about this configuration, creating it when needed.
It is an ordinary `genie-chat' whose turns are bracketed by the
pipeline: a snapshot before, change detection and validation after."
  (let ((chat (genie-chat-open (genie--root) :name genie-buffer
                                       :command (genie--command)
                                       :start #'genie--turn-starting
                                       :finish #'genie--turn-ended)))
    ;; A wish is judged by what Emacs becomes, not by reading its Lisp:
    ;; the files of the configuration are not put on the screen.
    (with-current-buffer chat
      (setq-local genie-follow-seconds nil))
    chat))

(defun genie--abandon ()
  "Stop checking and forget the pending change; what it wrote stays written."
  ;; Forgotten before it is stopped: stopping it runs its sentinel, and its
  ;; verdict must find nobody waiting.
  (let ((checking genie--validation))
    (setq genie--validation nil)
    (when (process-live-p checking)
      (delete-process checking)))
  (when genie--changed
    (message "🧞 the pending change is left in the files: git shows it"))
  (genie--reset)
  (genie--set-state 'idle))

(defun genie--emit (text &optional face)
  "Write TEXT (in FACE) into the config chat as an aside."
  (emacs-harness-chat-note text face (genie--buffer)))

;;;; Turns

(defun genie--turn-starting (label)
  "Open the pipeline for a turn of the config chat.
LABEL is what was asked — it becomes part of the commit message — or
the symbol `note' for a follow-up genie sent on its own.  Called for
every turn, typed into the chat or made as a wish, before it is sent;
an error here refuses it."
  (genie--require-ready)
  ;; A wish written where init.el does not look would be gone at restart,
  ;; and one git is told to ignore would never be noticed at all.
  (unless (and (file-directory-p genie-wish-directory)
               (file-in-directory-p genie-wish-directory (genie--root)))
    (user-error "Genie: run M-x genie-setup first — this configuration has \
nowhere to keep wishes yet"))
  (let ((refine (or genie--changed (eq genie--state 'reviewing))))
    (if genie-async-history
        (cons :defer
              (lambda (ready)
                (genie--history
                 'snapshot (list genie-wish-directory (and refine t))
                 (lambda (snapshot)
                   (funcall ready nil
                            (lambda ()
                              (unless refine
                                (setq genie--pre (car snapshot)
                                      genie--pre-untracked (cadr snapshot)
                                      genie--created nil))
                              (genie--begin-turn label refine))))
                 ready)))
      (when (genie--git-p "check-ignore" "-q" genie-wish-directory)
        (user-error "Genie: %s is ignored by git" (abbreviate-file-name genie-wish-directory)))
      (unless refine (genie--snapshot))
      (genie--begin-turn label refine))))

(defun genie--begin-turn (label refine)
  "Begin the approved turn with LABEL, preserving the baseline for REFINE."
  (unless refine (setq genie--wish nil genie--repairs 0))
  (unless (eq label 'note)
    (setq genie--wish (if genie--wish (concat genie--wish "; " label) label)))
  (setq genie--review-signature nil)
  (genie--set-state 'thinking))

;;;###autoload
(define-minor-mode genie-runtime-mode
  "Grant wishes in the running Emacs only, leaving the configuration alone.
Nothing is written: what a wish changes is gone at the next start.
`genie-keep' has the genie write down, as wishes, what is worth
keeping.  Should the agent edit the configuration all the same, its
files are put back as they were."
  :global t :group 'genie :lighter " 🧞~")

(defconst genie--runtime-note
  "[Runtime only. The configuration is not to be edited this turn: write no \
file under the config root. Grant this in the running Emacs through `eval` — \
set the variables, bind the keys, define the functions, switch on the modes, \
and install a package it needs with `package-install`. It lasts until Emacs \
is restarted; say so in a few words. Remember what you did: I may ask you \
to keep it.]"
  "What a wish says to the agent besides the wish in `genie-runtime-mode'.")

(defvar genie--runtime nil
  "Non-nil when the turn in flight may not change the configuration.")

(defun genie--submit (wish &optional label region)
  "Send WISH with optional REGION to the config's agent.
The transcript and the commit message use LABEL instead when given; the
symbol `silent' marks a follow-up genie asked for on its own, which
stays out of the commit message and shows as a note."
  (genie--require-ready)
  (let ((silent (eq label 'silent)))
    (when silent (genie--emit "↻ fixing what was not accepted\n"))
    (setq genie--runtime genie-runtime-mode)
    (emacs-harness-chat-submit-isolated (genie--buffer)
                               (if genie--runtime
                                   (concat wish "\n\n" genie--runtime-note)
                                 wish)
                               (if silent 'note (or label wish)) (and region (list region)))
    (message "🧞 genie is working… (M-x genie-abort interrupts)")))

(defun genie--turn-ended (stop)
  "Close the pipeline for a turn of the config chat that ended with STOP.
Not from where this is called, which is the agent's process filter:
what follows runs git, may load files and may ask a question."
  (emacs-harness-live-when-free (lambda () (genie--finish-turn stop))))

(defun genie--finish-turn (&optional stop)
  "End the turn in flight: detect what it changed, then validate and review.
STOP is why the turn ended; anything but a normal end means the agent
did not finish what it was doing, and what it left is held for review
rather than validated and applied.  A no-op unless a turn is actually
in flight, so late or duplicate agent events cannot re-run the pipeline."
  (when (eq genie--state 'thinking)
    (if (not genie-async-history)
        (genie--after-detection stop nil)
      (let ((chat (get-buffer genie-buffer)))
        (genie--history
         'detect (list genie--pre-untracked genie-wish-directory genie-manual-file
                       (and chat (emacs-harness-chat-touched chat)))
         (lambda (result)
           (setq genie--changed (nth 0 result) genie--created (nth 1 result))
           (when (nth 2 result) (genie--emit (nth 2 result)))
           (genie--after-detection stop t)))))))

(defun genie--after-detection (stop detected)
  "Continue a turn after STOP with DETECTED results or detect in batch."
  (when (eq genie--state 'thinking)
    (condition-case err
        (progn
          (unless detected (genie--detect-changes))
          (cond
           ((null genie--changed)
            (setq genie--verdict nil genie--repairs 0)
            (genie--set-state 'idle)
            ;; Nothing changed, so the wish was granted as an answer or an
            ;; act, and the agent's words are the whole result.
            (if genie--answered
                (funcall (prog1 genie--answered (setq genie--answered nil))
                         (emacs-harness-chat-reply (genie--buffer)))
              (emacs-harness-chat-say (genie--buffer))))
           (genie--runtime
            ;; Asked to leave the configuration alone, and it did not.
            (genie--history
             'restore nil
             (lambda (_)
               (genie--reset)
               (genie--set-state 'idle)
               (message "🧞 runtime only — the configuration was put back as it \
was; M-x genie-keep writes down what should stay"))))
           ((not (member stop '(nil "end_turn")))
            ;; Stopped, refused or dead in the middle of an edit.  Half a
            ;; change is nobody's wish: it is neither committed nor thrown
            ;; away unasked.
            (setq genie--verdict nil genie--repairs 0)
            (genie--set-state 'reviewing)
            (message "🧞 the turn did not finish — %d file(s) left \
half-changed: M-x genie-diff shows them, M-x genie-reject restores them"
                     (length genie--changed)))
           (t
            (genie--set-state 'validating)
            (message "🧞 validating %d file(s)…" (length genie--changed))
            (genie--validate))))
      ;; Whatever went wrong — git refusing, say — must not leave a turn
      ;; that is over looking like one that is still going.  Nor is what
      ;; it wrote forgotten: it waits to be looked at again.
      (error
       (genie--set-state 'reviewing)
       (message "🧞 the turn ended, but its changes could not be read (%s) — M-x genie-diff tries again"
                (error-message-string err))))))

(defun genie--validate ()
  "Check the pending change, then act on the verdict.
A wish that could not be taken back fails before anything is loaded."
  (let* ((root (genie--root))
         (files (mapcar (lambda (file) (expand-file-name file root))
                        genie--changed))
         (wishes (cl-remove-if-not
                  #'file-exists-p
                  (mapcar (lambda (file) (expand-file-name file root))
                          (cl-remove-if-not #'genie--wish-file-p
                                            genie--changed))))
         (problems (mapcan #'genie-validate-reversible wishes))
         process)
    (setq genie--cautions (genie-validate-heavy files))
    (if problems
        (genie--judged (cons nil (string-join problems "\n  ")))
      (setq process
            (genie-validate-starts
             (or (genie--init-file) (expand-file-name "init.el" root)) files
             (lambda (verdict)
               ;; A verdict on a change that is no longer the pending one
               ;; is nobody's; and what it leads to — loading files, asking
               ;; — does not belong in a sentinel.
               (when (eq process genie--validation)
                 (emacs-harness-live-when-free
                  (lambda () (genie--judged verdict)))))
             wishes))
      (setq genie--validation process))))

(defun genie--judged (verdict)
  "Act on VERDICT, (OK . DETAIL), for the change that was being checked."
  (when (eq genie--state 'validating)
    (setq genie--verdict verdict genie--validation nil)
    (genie--set-state 'reviewing)
    (cond
     ((not (car verdict))
      (cond
       ;; A broken change is the agent's problem before it is the user's:
       ;; hand the error back and let it try again.
       ((< genie--repairs genie-repair-attempts) (genie--repair verdict))
       ;; Out of attempts.  Someone who asked to review diffs gets one;
       ;; someone who did not is not handed a diff and an elisp error to
       ;; judge — the change is undone and said so plainly.
       ((genie--confirm-p 'wish) (setq genie--repairs 0) (genie--show-diff))
       (t (genie--give-up verdict))))
     ;; What could make every keystroke wait is shown before it is in
     ;; place, not mentioned after — as a diff to apply or reject, not as
     ;; a question that a key meant for a buffer could answer.
     ((or (genie--confirm-p 'wish)
          (and genie--cautions (genie--confirm-p 'risky-code)))
      (setq genie--repairs 0)
      (genie--show-diff))
     (t (setq genie--repairs 0) (genie-apply)))))

(defun genie--repair (verdict)
  "Ask the agent to fix the change that failed validation with VERDICT."
  (cl-incf genie--repairs)
  (message "🧞 that change cannot be applied — asking the agent to fix it (%d/%d)…"
           genie--repairs genie-repair-attempts)
  (genie--submit
   (format "Your change was not accepted:

  %s

Fix it: find the mistake in what you just edited and correct it, keeping \
the original request satisfied.  Do not start over and do not widen the \
change.  Reply with a one-line note of what was wrong." (cdr verdict))
   'silent))

(defun genie--give-up (verdict)
  "Undo the change that kept failing validation with VERDICT, and say so."
  (let ((wish genie--wish))
    (setq genie--repairs 0)
    (genie--history
     'restore nil
     (lambda (_)
    (genie--reset)
    (genie--set-state 'idle)
    ;; As when a wish is applied: someone who asked for no review is
    ;; looking at the editor, and one line there says what happened.
    (when (genie--confirm-p 'wish) (display-buffer (genie--buffer)))
    (message "🧞 couldn't do it — \"%s\" could not be applied (%s), so \
nothing was changed"
             (truncate-string-to-width wish 40 nil nil "…")
             (truncate-string-to-width (cdr verdict) 60 nil nil "…"))))))

;;;; Review: diff buffer, apply / reject

(defvar genie-diff--override-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map diff-mode-shared-map)
    (define-key map "?" #'emacs-harness-ui-choose)
    (define-key map (kbd "C-c ?") #'emacs-harness-ui-choose)
    (define-key map "n" #'diff-hunk-next)
    (define-key map "p" #'diff-hunk-prev)
    (define-key map "a" #'genie-apply)
    (define-key map "r" #'genie-reject)
    (define-key map "q" #'quit-window)
    map)
  "Review keys; wins over `diff-mode-shared-map' in the read-only buffer.")

(emacs-harness-ui-list-keys genie-diff--override-map #'diff-hunk-next #'diff-hunk-prev)

(define-derived-mode genie-diff-mode diff-mode "genie-diff"
  "Review a pending wish: \\`a' applies, \\`r' rejects."
  (setq-local header-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose) ("n" "next" diff-hunk-next)
                 ("p" "previous" diff-hunk-prev) ("a" "apply" genie-apply)
                 ("r" "reject" genie-reject) ("q" "back" quit-window)))
              emacs-harness-ui-target (lambda () (list genie--state genie--wish))
              emacs-harness-ui-actions
              (lambda ()
                (append '(("Next hunk" . diff-hunk-next)
                          ("Previous hunk" . diff-hunk-prev))
                        (when (eq genie--state 'reviewing)
                          '(("Apply wish" . genie-apply) ("Reject wish" . genie-reject)))
                        '(("Close" . quit-window)))))
  (emacs-harness-review-register #'genie--review-items)
  (setq buffer-read-only t)
  (push (cons 'buffer-read-only genie-diff--override-map)
        minor-mode-overriding-map-alist))

(defun genie--review-items ()
  "Expose only an active, rendered review for the current configuration."
  (when (and (eq genie--state 'reviewing) genie--review-signature
             (eq (current-buffer) (get-buffer genie-diff-buffer)))
    (list (emacs-harness-review-item
           :id genie--review-signature :kind 'wish :title (or genie--wish "Review pending")
           :detail (string-join genie--changed "\n")
           :visit (lambda () (goto-char (point-min)))))))

(defvar genie--cancel-review nil "Cancel the currently rendering diff.")

(defun genie--stop-review ()
  "Stop obsolete diff work and remove its attention marker."
  (when genie--cancel-review
    (funcall genie--cancel-review)
    (setq genie--cancel-review nil))
  (when-let* ((buf (get-buffer genie-diff-buffer)))
    (with-current-buffer buf (emacs-harness-forget))))

(defun genie--show-diff (&optional select)
  "Build a review off the command loop, opening it immediately with SELECT."
  (genie--stop-review)
  (setq genie--review-signature nil)
  (let* ((root (genie--root))
         (default-directory root)
         (base genie--pre)
         (files (copy-sequence genie--changed))
         (buf (get-buffer-create genie-diff-buffer)))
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
           (and (buffer-live-p buf) (eq genie--state 'reviewing)
                (equal base genie--pre) (equal files genie--changed)
                (equal root (genie--root))))
         (run (args callback)
           (let ((default-directory root))
             (setq genie--cancel-review
                   (emacs-harness-process
                    (append '("git" "diff" "--no-color" "--no-ext-diff" "--no-textconv")
                            args)
                    (lambda (status text)
                      (setq genie--cancel-review nil)
                      (when (fresh)
                        (if (zerop status)
                            (funcall callback text)
                          (with-current-buffer buf
                            (let ((inhibit-read-only t))
                              (erase-buffer)
                              (insert "Review failed. M-x genie-diff retries.\n" text))
                            (emacs-harness-publish 'failed "Cannot read diff"))))))))))
      (run (list "--relative" "--name-only" "-z" "HEAD" base)
           (lambda (names)
             (let ((mixed (cl-intersection files (split-string names "\0" t) :test #'equal)))
               (run (append (list "--relative" base "--") files)
                    (lambda (diff) (genie--render-review buf mixed diff)))))))))

(defun genie--render-review (buf mixed diff)
  "Present DIFF in BUF, noting previously edited files MIXED."
  (setq genie--review-signature (secure-hash 'sha256 (string-trim diff)))
  (with-current-buffer buf
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert
       (propertize (format "🧞 wish: %s\n" genie--wish) 'face 'bold)
       (pcase genie--verdict
         (`(t . ,detail) (propertize (format "✓ %s\n" detail) 'face 'success))
         (`(nil . ,detail)
          (propertize (format "✗ validation FAILED: %s\n" detail)
                      'face 'error))
         (_ (propertize "· not validated\n" 'face 'shadow)))
       (if genie--cautions
           (propertize (format "⚠ could slow Emacs down: uses %s\n"
                               (mapconcat #'symbol-name genie--cautions ", "))
                       'face 'warning)
         "")
       (format "files: %s\n" (string-join genie--changed " · "))
       (if mixed
           (propertize (format "⚠ includes your earlier uncommitted edits: %s\n"
                               (string-join mixed " · "))
                       'face 'warning)
         "")
       (propertize
        "[a] apply · commit · reload    [r] reject (restore)    [q] quit\n\n"
        'face 'shadow)
       diff "\n"))
    (genie-diff-mode)
    (goto-char (point-min))
    (emacs-harness-publish 'review (or genie--wish "Review pending")))
  (unless (get-buffer-window buf)
    (message "Wish ready for review · M-x genie-diff or M-x emacs-harness-next-attention")))

(defun genie--reset ()
  "Forget the pending wish's change set."
  (genie--stop-review)
  (setq genie--review-signature nil)
  (emacs-harness-review-changed)
  (setq genie--changed nil genie--created nil genie--verdict nil
        genie--cautions nil genie--repairs 0))

(defun genie--quit-diff ()
  "Dismiss the review window when it is showing."
  (when-let* ((window (get-buffer-window genie-diff-buffer)))
    (quit-window nil window)))

(defun genie--refresh (files)
  "Bring the session to what FILES, relative to the root, now say.
A wish file is switched off and loaded again, and one that is gone is
switched off; that is exact, and needs no restart.  Any other Elisp
file is loaded — init.el last, so that what it wires up finds the fresh
definitions — and one that fails to load offers a restart."
  (let* ((root (genie--root))
         (els (cl-remove-if-not (lambda (f) (string-suffix-p ".el" f)) files))
         (wishes (cl-remove-if-not #'genie--wish-file-p els))
         (rest (cl-set-difference els wishes :test #'equal))
         (init (member "init.el" rest))
         (ordered (append (remove "init.el" rest) (and init '("init.el"))))
         failed)
    ;; Validation ran in another Emacs: a package it installed is on disk,
    ;; and this session has to be told before a wish asks for it.
    (when (and wishes (or (bound-and-true-p package--initialized)
                          (bound-and-true-p package--activated)))
      (let ((had package-activated-list))
        (package-initialize)
        (unless (eq had package-activated-list)
          (genie-packages-reload-shadowed))))
    (dolist (file wishes)
      (let ((path (expand-file-name file root)))
        (if (file-exists-p path)
            (genie-wish-load-file path)
          (genie-wish-forget-file path))))
    ;; Which wishes are kept off is a file like any other.
    (when (cl-some (lambda (file) (equal (file-name-nondirectory file) ".off"))
                   files)
      (genie-wish-sync))
    (dolist (file ordered)
      (when (file-exists-p (expand-file-name file root))
        (condition-case err
            (load (expand-file-name file root) nil t)
          (error (push (format "%s: %s" file (error-message-string err))
                       failed)))))
    (when (and failed
               (y-or-n-p (format "Reload failed (%s) — restart Emacs? "
                                 (string-join (nreverse failed) "; "))))
      (if (fboundp 'restart-emacs) (restart-emacs)
        (message "🧞 restart-emacs unavailable — please restart manually")))))

;;;###autoload
(defun genie-diff ()
  "Show (or re-show) the diff of the pending change set."
  (interactive)
  (genie--require-ready)               ; errors only while a turn is in flight
  (unless genie--changed
    (when (eq genie--state 'reviewing) (genie--detect-changes))
    (unless genie--changed
      (genie--set-state 'idle)
      (user-error "Genie: no pending changes")))
  (genie--set-state 'reviewing)
  (genie--show-diff t))

(defun genie-apply ()
  "Commit the pending wish and make it live."
  (interactive)
  (unless (eq genie--state 'reviewing)
    (user-error "Genie: nothing under review (state: %s)" genie--state))
  (unless (car-safe genie--verdict)
    (unless (yes-or-no-p
             (format "%s — apply anyway? "
                     (if genie--verdict
                         (format "Validation failed (%s)" (cdr genie--verdict))
                       "The change set was not validated")))
      (user-error "Genie: not applied")))
  (let ((subject (format "genie: %s" genie--wish)))
    (genie--history
     'apply (list subject)
     (lambda (_sha)
       (push (cons 'wish (car (split-string subject "\n"))) genie--journal)
       (genie--applied)))))

(defun genie--applied ()
  "Refresh the live configuration after Git succeeds."
  (let ((files genie--changed)
        (wish genie--wish)
        (caution (if genie--cautions
                     (format " · ⚠ uses %s, which can slow Emacs down"
                             (mapconcat #'symbol-name genie--cautions ", "))
                   "")))
    (genie--reset)
    (genie--quit-diff)
    (genie--set-state 'idle)
    (genie--refresh files)
    (if (genie--confirm-p 'wish)
        ;; The agent's report documents what was added and how to use it.
        (display-buffer (genie--buffer))
      ;; In the frictionless flow the change is already live and the user is
      ;; looking at the editor, not at us: one line saying what happened and
      ;; how to take it back beats a window they did not ask for.
      (message "🧞 %s · %s · M-x genie-undo takes it back%s"
               (truncate-string-to-width wish 60 nil nil "…")
               (string-join files " · ") caution))))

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

(defun genie-reject ()
  "Discard the pending wish: restore every touched file to its pre-wish state."
  (interactive)
  (unless (eq genie--state 'reviewing)
    (user-error "Genie: nothing under review (state: %s)" genie--state))
  (genie--history
   'restore nil
   (lambda (_)
     (genie--reset)
     (genie--quit-diff)
     (genie--set-state 'idle)
     (message "🧞 wish rejected — config restored"))))

;;;; Undo — one `genie-undo' for every kind of change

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

(defun genie--undo-wish (subject &optional entry)
  "Inspect the last wish with SUBJECT and retire journal ENTRY on success."
  (genie--history
   'inspect (list subject)
   (lambda (plan)
     (let ((head (plist-get plan :subject))
           (overlap (plist-get plan :overlap))
           (rewritten (plist-get plan :rewritten)))
       (when (or overlap (null subject) rewritten (genie--confirm-p 'undo))
         (unless (y-or-n-p
                  (format "%s%s%sUndo \"%s\" — delete the commit entirely? "
                          (if rewritten "This commit was changed after genie made it, so edits you had not committed before the wish cannot be given back.  " "")
                          (if subject "" "No genie change journaled this session.  ")
                          (if overlap (format "Your later edits to %s go too.  "
                                              (string-join overlap ", ")) "")
                          head))
           (user-error "Genie: not undone")))
       (genie--history
        'undo (list plan)
        (lambda (files)
          (when entry (setq genie--journal (delq entry genie--journal)))
          (message "🧞 dropped: %s" head)
          (genie--refresh files)))))))


;;;###autoload
(defun genie-undo ()
  "Undo the most recent genie-made change, whatever its kind.
An applied wish is, after confirmation, deleted from history entirely
\(no commit/revert pairs in the log) and switched off in this session;
what a spell, a cantrip or the agent's own code did to a buffer is
undone in that buffer.  When the session journal is empty (a fresh Emacs),
offers to drop HEAD if it is a genie commit.  `genie-journal' previews
the stack."
  (interactive)
  (genie--require-idle)
  (let ((entry (car genie--journal)))
    (pcase entry
      (`(cast . ,_) (emacs-harness-live-undo entry) (pop genie--journal))
      (`(wish . ,subject) (genie--undo-wish subject entry))
      (_ (genie--undo-wish nil)))))

;;;###autoload
(defun genie-journal ()
  "Show what `genie-undo' would undo, newest first."
  (interactive)
  (if (null genie--journal)
      (message "🧞 journal empty — undo would offer the last genie commit")
    (message "%s"
             (mapconcat
              (lambda (entry)
                (pcase entry
                  (`(wish . ,subject) (format "wish  %s" subject))
                  (`(cast ,buf ,_ ,_ ,name)
                   (format "cast  %s in %s" name
                           (if (buffer-live-p buf) (buffer-name buf)
                             "a dead buffer")))))
              genie--journal "\n"))))

(provide 'genie-pipeline)
;;; genie-pipeline.el ends here
