;;; workbench-state.el --- What Workbench is doing and the change it holds -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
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

;; One configuration and at most one pending change.  This file keeps the
;; turn state machine, the serialized
;; Git transactions and the step that brings the session to what the files
;; now say.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'package)
(require 'workbench-extension)
(require 'workbench-git)
(require 'workbench-live)
(require 'workbench-packages)
(require 'emacs-harness)
(require 'emacs-harness-review)
(require 'emacs-harness-transcript)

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
  "The function that stops the validation under way, or nil.
A verdict from any other is for a change that is no longer pending.")

(defvar workbench--tried nil
  "Files of the pending change that are live in this session, uncommitted.")

(defvar workbench--outcome nil
  "How the last request ended, as (LABEL . FACT), or nil.
LABEL is Applied, Rejected, Failed, Answered or Undone.")

(defvar workbench--recent nil
  "Requests that ended in this session, newest first, as (REQUEST LABEL . FACT).")

(defun workbench--conclude (label fact)
  "Record that the request ended as LABEL with FACT to check."
  (setq workbench--outcome (cons label fact)
        workbench--recent (seq-take (cons (cl-list* (or workbench--request "") label fact)
                                          workbench--recent)
                                    9)))

(defvar workbench-changed-hook nil
  "Run after the request, the configuration or a session command changes.")

(defun workbench--set-state (state)
  "Move the turn machine to STATE.
Checking and Git work are published from the configuration chat, where
the turn itself already reports, so every Harness view shows them."
  (let ((was workbench--state))
    (setq workbench--state state)
    (when-let* ((chat (get-buffer workbench-buffer)))
      (with-current-buffer chat
        (cond ((eq state 'validating) (emacs-harness-publish 'working "Validating"))
              ((eq state 'writing) (emacs-harness-publish 'working "Updating Git"))
              ((memq was '(validating writing))
               (emacs-harness-publish 'ready (if (eq state 'reviewing) "Review pending"
                                               "Ready"))))))
    (run-hooks 'workbench-changed-hook)))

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

(defun workbench--detect-changes (&optional done)
  "Collect the changed set and call DONE after the Git job finishes.
Batch callers without a continuation inspect their fixture synchronously."
  (let* ((chat (get-buffer workbench-buffer))
         (args (list workbench--pre-untracked workbench-extension-directory
                     (and chat (emacs-harness-chat-touched chat))))
         (accept (lambda (result)
                   (setq workbench--changed (nth 0 result) workbench--created (nth 1 result))
                   (when (and chat (nth 2 result)) (emacs-harness-chat-note (nth 2 result) nil chat))
                   (when done (funcall done)))))
    (if done (workbench--history 'detect args accept)
      (funcall accept (workbench--git-detect (nth 2 args))))))

(defvar workbench--cancel-review nil "Cancel the currently rendering diff.")

(defun workbench--stop-review ()
  "Stop obsolete diff work and remove its attention marker."
  (when workbench--cancel-review
    (funcall workbench--cancel-review)
    (setq workbench--cancel-review nil))
  (when-let* ((buf (get-buffer workbench-diff-buffer)))
    (with-current-buffer buf (emacs-harness-forget))))

(defun workbench--reset ()
  "Forget the pending extension's change set."
  (workbench--stop-review)
  (setq workbench--review-signature nil)
  (emacs-harness-review-changed)
  (setq workbench--changed nil workbench--created nil workbench--verdict nil
        workbench--tried nil
        workbench--cautions nil workbench--repairs 0))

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

(provide 'workbench-state)
;;; workbench-state.el ends here
