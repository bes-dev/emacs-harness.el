;;; harness-workbench-state.el --- What Workbench is doing and the change it holds -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; One configuration and at most one pending change.  This file keeps the
;; turn state machine, the serialized
;; Git transactions and the step that brings the session to what the files
;; now say.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'package)
(require 'harness-workbench-extension)
(require 'harness-workbench-git)
(require 'harness-workbench-live)
(require 'harness-workbench-packages)
(require 'harness)
(require 'harness-review)
(require 'harness-transcript)

(defconst harness-workbench-buffer "*Workbench chat*"
  "Name of the chat about the configuration.")

(defconst harness-workbench-diff-buffer "*Workbench review*"
  "Name of the pending-extension review buffer.")

(defvar harness-workbench--state 'idle
  "The turn state machine: `idle', `thinking', `validating' or `reviewing'.
New turns start from `idle' or `reviewing' (a refinement); `thinking'
covers an agent turn in flight; `validating' the async batch check.")

(defvar harness-workbench--request nil "Extension text of the pending turn(s), used as commit message.")

(defvar harness-workbench--verdict nil "Validation result (OK . DETAIL), or nil when unknown.")

(defvar harness-workbench--cautions nil
  "Performance risks detected during validation.")

(defvar harness-workbench--repairs 0 "Repair turns spent on the change under validation.")

(defvar harness-workbench--validation nil
  "The function that stops the validation under way, or nil.
A verdict from any other is for a change that is no longer pending.")

(defvar harness-workbench--tried nil
  "Files of the pending change that are live in this session, uncommitted.")

(defvar harness-workbench--outcome nil
  "How the last request ended, as (LABEL . FACT), or nil.
LABEL is Applied, Rejected, Failed, Answered or Undone.")

(defvar harness-workbench--recent nil
  "Requests that ended in this session, newest first, as (REQUEST LABEL . FACT).")

(defun harness-workbench--conclude (label fact)
  "Record that the request ended as LABEL with FACT to check."
  (setq harness-workbench--outcome (cons label fact)
        harness-workbench--recent (seq-take (cons (cl-list* (or harness-workbench--request "") label fact)
                                          harness-workbench--recent)
                                    9)))

(defvar harness-workbench-changed-hook nil
  "Run after the request, the configuration or a session command changes.")

(defun harness-workbench--set-state (state)
  "Move the turn machine to STATE.
Checking and Git work are published from the configuration chat, where
the turn itself already reports, so every Harness view shows them."
  (let ((was harness-workbench--state))
    (setq harness-workbench--state state)
    (when-let* ((chat (get-buffer harness-workbench-buffer)))
      (with-current-buffer chat
        (cond ((eq state 'validating) (harness-publish 'working "Validating"))
              ((eq state 'writing) (harness-publish 'working "Updating Git"))
              ((memq was '(validating writing))
               (harness-publish 'ready (if (eq state 'reviewing) "Review pending"
                                               "Ready"))))))
    (run-hooks 'harness-workbench-changed-hook)))

(defun harness-workbench--require-ready ()
  "Signal a friendly error unless a new turn may start now."
  (pcase harness-workbench--state
    ('writing (user-error "Workbench is updating Git"))
    ('thinking (user-error "Workbench is busy — wait, or M-x harness-workbench-abort"))
    ('validating (user-error "Workbench is validating the last change — a moment"))
    (_ nil)))

(defun harness-workbench--require-idle ()
  "Signal unless nothing is pending: no turn, no check, no change to review."
  (unless (eq harness-workbench--state 'idle)
    (user-error "Workbench: finish the current cycle first (state: %s)"
                harness-workbench--state)))

(defun harness-workbench--init-file ()
  "Return the init file of the configuration, or nil if it has none.
That is init.el in the root, or the file Emacs was started from when it
is kept there under another name."
  (let ((init (expand-file-name "init.el" (harness-workbench--root))))
    (cond ((file-exists-p init) init)
          ((and user-init-file
                (file-in-directory-p user-init-file (harness-workbench--root)))
           user-init-file))))

(defun harness-workbench--extension-file-p (file)
  "Return non-nil when FILE, relative to the root, is an extension file."
  (and (string-suffix-p ".el" file)
       (file-in-directory-p (expand-file-name file (harness-workbench--root))
                            harness-workbench-extension-directory)))

(defvar harness-workbench-async-history (not noninteractive)
  "Use isolated Git jobs in interactive sessions, or when testing explicitly.")

(defvar harness-workbench--history-job nil "Identity of the current serialized transaction.")

(defvar harness-workbench--history-error nil "Last failure in the current Git transaction.")

(defvar harness-workbench--review-signature nil "Digest of the last diff offered for review.")

(defun harness-workbench--history (action args success &optional failure)
  "Run ACTION with ARGS and call SUCCESS when the operation settles.
Route a worker refusal to FAILURE when supplied."
  (when harness-workbench--history-job (user-error "Workbench is already changing history"))
  (let* ((root (harness-workbench--root))
         (job (list root action harness-workbench--pre (copy-sequence harness-workbench--changed)
                    (copy-sequence harness-workbench--created) harness-workbench--review-signature args))
         (old harness-workbench--state))
    (if (not harness-workbench-async-history)
        (funcall success (harness-workbench--history-worker job))
      (setq harness-workbench--history-job job harness-workbench--history-error nil)
      (harness-workbench--set-state 'writing)
      (harness-job
       "harness-workbench-git" 'harness-workbench--history-worker job
       (lambda (value why)
         (harness-live-when-free
          (lambda ()
            (when (eq harness-workbench--history-job job)
              (setq harness-workbench--history-job nil)
              (harness-workbench--set-state (if (and why (memq action '(restore detect))) 'reviewing old))
              (condition-case err
                  (cond
                   (why (error "%s" why))
                   ((not (equal root (harness-workbench--root)))
                    (error "Configuration changed.  Check Git in %s" root))
                   (t (funcall success value)))
                ((error quit)
                 (setq harness-workbench--history-error (error-message-string err))
                 (when failure (funcall failure harness-workbench--history-error))
                 (message "Workbench · %s · %s" action harness-workbench--history-error)))))))))))

(defun harness-workbench--history-ready-to-exit ()
  "Keep normal shutdown from cutting short an in-flight Git mutation."
  (if harness-workbench--history-job (progn (message "Workbench is finishing Git work") nil) t))

(defun harness-workbench--commit (subject files)
  "Record SUBJECT for FILES and journal only a successful commit."
  (harness-workbench--history
   'commit (list subject files)
   (lambda (committed)
     (when committed
       (push (cons 'extension (car (split-string (format "workbench: %s" subject) "\n")))
             harness-journal)
       t))))

(defun harness-workbench--detect-changes (&optional done)
  "Collect the changed set and call DONE after the Git job finishes.
Batch callers without a continuation inspect their fixture synchronously."
  (let* ((chat (get-buffer harness-workbench-buffer))
         (args (list harness-workbench--pre-untracked harness-workbench-extension-directory
                     (and chat (harness-chat-touched chat))))
         (accept (lambda (result)
                   (setq harness-workbench--changed (nth 0 result) harness-workbench--created (nth 1 result))
                   (when (and chat (nth 2 result)) (harness-chat-note (nth 2 result) nil chat))
                   (when done (funcall done)))))
    (if done (harness-workbench--history 'detect args accept)
      (funcall accept (harness-workbench--git-detect (nth 2 args))))))

(defvar harness-workbench--cancel-review nil "Cancel the currently rendering diff.")

(defun harness-workbench--stop-review ()
  "Stop obsolete diff work and remove its attention marker."
  (when harness-workbench--cancel-review
    (funcall harness-workbench--cancel-review)
    (setq harness-workbench--cancel-review nil))
  (when-let* ((buf (get-buffer harness-workbench-diff-buffer)))
    (with-current-buffer buf (harness-forget))))

(defun harness-workbench--reset ()
  "Forget the pending extension's change set."
  (harness-workbench--stop-review)
  (setq harness-workbench--review-signature nil)
  (harness-review-changed)
  (setq harness-workbench--changed nil harness-workbench--created nil harness-workbench--verdict nil
        harness-workbench--tried nil
        harness-workbench--cautions nil harness-workbench--repairs 0))

(defun harness-workbench--refresh (files)
  "Bring the session to what FILES, relative to the root, now say.
An extension file is switched off and loaded again, and one that is gone is
switched off; that is exact, and needs no restart.  Any other Elisp
file is loaded — init.el last, so that what it wires up finds the fresh
definitions — and one that fails to load offers a restart."
  (let* ((root (harness-workbench--root))
         (els (cl-remove-if-not (lambda (f) (string-suffix-p ".el" f)) files))
         (extensions (cl-remove-if-not #'harness-workbench--extension-file-p els))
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
          (harness-workbench-packages-reload-shadowed))))
    (dolist (file extensions)
      (let ((path (expand-file-name file root)))
        (if (file-exists-p path)
            (harness-workbench-extension-load-file path)
          (harness-workbench-extension-forget-file path))))
    ;; Which extensions are kept off is a file like any other.
    (when (cl-some (lambda (file) (equal (file-name-nondirectory file) ".off"))
                   files)
      (harness-workbench-extension-sync))
    (dolist (file ordered)
      (when (file-exists-p (expand-file-name file root))
        (condition-case err
            (load (expand-file-name file root) nil t)
          (error (push (format "%s: %s" file (error-message-string err))
                       failed)))))
    (run-hooks 'harness-workbench-changed-hook)
    (when (and failed
               (y-or-n-p (format "Reload failed (%s) — restart Emacs? "
                                 (string-join (nreverse failed) "; "))))
      (if (fboundp 'restart-emacs) (restart-emacs)
        (message "Workbench · restart-emacs unavailable — please restart manually")))))

(provide 'harness-workbench-state)
;;; harness-workbench-state.el ends here
