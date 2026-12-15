;;; workbench-commands.el --- Commands generated for the session -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Keywords: convenience, tools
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

;; A quick command is one function generated from one request and run
;; where it was asked for.  Nothing touches disk and nothing is committed,
;; so it costs one short answer from a model that is given no tools and
;; no history.
;;
;;   `workbench-quick-command'  generate a command and run it at once
;;   `workbench-run-command'    run the latest one again
;;   `workbench-keep-command'   ask for it as a persistent extension
;;
;; What a command does to a buffer `workbench-undo' takes back, and code
;; that reaches outside buffers is screened first (see workbench-live).

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'workbench-live)
(require 'emacs-harness)
(require 'workbench-pipeline)
(require 'workbench-ledger)

(declare-function workbench "workbench" (request))

(defvar workbench--command-agent nil "The bare agent that generates commands, or nil.")
(defvar workbench--command-session nil "The generation in flight, or nil.")
(defvar workbench--command-history nil "Minibuffer history for quick commands.")
(defvar workbench--current-command nil
  "The latest generated command as (NAME FUNCTION CODE), or nil.")
(defvar workbench--quick-target nil "Where the pending quick command lands.")

(defun workbench--extract-elisp (text)
  "Return the first fenced code block in TEXT, or TEXT itself."
  (if (string-match "```[a-z-]*\n\\(\\(?:.\\|\n\\)*?\\)```" text)
      (match-string 1 text)
    text))

(defun workbench--eval-command (code)
  "Install a single interactive Workbench command from CODE."
  (pcase (emacs-harness-live-read-forms code)
    (`((defun ,name ,args . ,body))
     (unless (and (symbolp name) (string-prefix-p "workbench-cmd/" (symbol-name name))
                  (listp args) (proper-list-p body))
       (error "Expected a workbench-cmd/ definition"))
     (when (and (fboundp name) (not (eq name (car workbench--current-command))))
       (error "Refusing to overwrite an existing function"))
     (let ((fn (eval `(lambda ,args ,@body) t)))
       (unless (commandp fn) (error "Expected an interactive command"))
       (defalias name fn)))
    (_ (error "Expected one command definition and no other forms"))))

(defun workbench--run (entry)
  "Run command ENTRY here, journaling its edits for `workbench-undo'."
  (emacs-harness-live-call
   (car entry) (lambda () (call-interactively (nth 1 entry)))))

(defun workbench--store-command (answer)
  "Screen and evaluate the command in ANSWER, then run it where it was asked.
Risky calls (see `emacs-harness-risky-functions') need confirmation before
anything is evaluated."
  (condition-case err
      (let ((code (string-trim (workbench--extract-elisp answer))))
        (let ((emacs-harness-confirm-risky-function #'workbench--confirm-code))
          (emacs-harness-live-screen code))
        (let ((name (workbench--eval-command code)))
          (setq workbench--current-command (list name (symbol-function name) code))
          (workbench-ledger-record 'generated (symbol-name name))
          (workbench--run-at-target workbench--current-command)))
    (error (message "Workbench · command failed: %s" (error-message-string err))))
  (setq workbench--quick-target nil))

(defun workbench--generator-argv ()
  "Return the argument list for command generation.
The agent carries no tools, no history and a one-line prompt, which is
what makes a quick command quick on a local model."
  (append (list emacs-harness-elmee-program "--acp" "--no-session" "--tools" ""
                "--system-prompt"
                (format "You write Emacs Lisp for Emacs %s. Reply with code \
only." emacs-version))
          emacs-harness-elmee-args))

(defun workbench--command-require-ready ()
  "Signal unless a command may be generated now: one at a time."
  (when workbench--command-session
    (user-error "Command generation in progress.  Use M-x workbench-abort to stop")))

(defun workbench--generate (prompt label)
  "Ask the command agent for the command PROMPT describes and run it.
LABEL names the request in the transcript.  Each generation is a
conversation of its own, closed when it answers."
  (workbench--command-require-ready)
  (unless workbench--command-agent
    (setq workbench--command-agent
          (emacs-harness-module :name "command" :command #'workbench--generator-argv)))
  (emacs-harness-busy 'workbench-command "Workbench · generating command")
  ;; Keep ownership through deferred delivery.  A late response cannot
  ;; reuse a later request's target.
  (let (cancel owner)
    (cl-labels ((finish ()
                  (setq workbench--command-session nil workbench--quick-target nil)
                  (emacs-harness-busy 'workbench-command nil)
                  (run-hooks 'workbench-changed-hook)))
      (setq owner (lambda ()
                    (when (eq owner workbench--command-session)
                      (finish)
                      (when cancel (funcall cancel))))
            workbench--command-session owner
            cancel
            (emacs-harness-once
             workbench--command-agent (workbench--root) prompt
             (lambda (answer failure)
               (emacs-harness-live-when-free
                (lambda ()
                  (when (eq owner workbench--command-session)
                    (unwind-protect
                        (if failure (message "Workbench · command failed: %s" failure)
                          ;; Only if the chat is open: a command is not a
                          ;; reason to start its agent.
                          (when (get-buffer workbench-buffer)
                            (workbench--emit (format "%s\n%s\n" label (string-trim answer))))
                          (workbench--store-command answer))
                      (when (eq owner workbench--command-session) (finish)))))))))
      (run-hooks 'workbench-changed-hook))))

(defun workbench--run-at-target (entry)
  "Run quick command ENTRY in the buffer (and on the region) it was asked from."
  (let ((target workbench--quick-target)
        (name (car entry)))
    (setq workbench--quick-target nil)
    (if (not (buffer-live-p (plist-get target :buffer)))
        (message "Workbench · %s is ready, but its buffer is gone — M-x workbench-run-command runs it" name)
      (emacs-harness-live-at
       target
       (lambda ()
         (let ((journal emacs-harness-journal) (said (current-message)))
           (workbench--run entry)
           ;; Whatever the command itself said keeps the echo area; workbench
           ;; only adds the undo hint, and only when there is an effect.
           (message "%s%s"
                    (if (equal (current-message) said)
                        (format "Workbench · %s" name)
                      (current-message))
                    (if (eq emacs-harness-journal journal)
                        ""
                      " — M-x workbench-undo reverts it"))))))))

;;;###autoload
(defun workbench-quick-command (request)
  "Generate and execute REQUEST in the original buffer.
The active region is captured before submission.  Use `workbench-undo'
for recorded edits or `workbench-run-command' to repeat the command."
  (interactive
   (progn
     (workbench--command-require-ready)
     (list (string-trim (read-string "Run once: "
                                     nil 'workbench--command-history)))))
  (when (string-empty-p request) (user-error "Empty quick command"))
  (setq workbench--quick-target (emacs-harness-live-place))
  (workbench--generate
   (format "Reply with ONLY one Emacs Lisp code block containing a single \
interactive `defun' (a command) implementing: %s

This is pure code generation — do NOT edit, create or run anything.  \
It runs IMMEDIATELY in the buffer it was asked from — major mode `%s', %s.

The command must be self-contained (built-ins and already-loaded \
libraries only), safe under lexical binding, named \
`workbench-cmd/<short-name>' and carry a docstring in the user's language. \
No commentary outside the code block."
           request major-mode
           (if (use-region-p)
               (format "an active region of %d characters (take its bounds \
with (interactive \"r\"))"
                       (- (region-end) (region-beginning)))
             "no active region — act at point or on the whole buffer, \
whichever the request implies"))
   (format "quick command: %s" request)))

;;;###autoload
(defun workbench-run-command ()
  "Run the latest quick command again, here."
  (interactive)
  (unless workbench--current-command
    (user-error "Workbench: no command yet — generate one with M-x workbench-quick-command"))
  (workbench-ledger-record 'rerun (symbol-name (car workbench--current-command)))
  (workbench--run workbench--current-command))

;;;###autoload
(defun workbench-keep-command ()
  "Ask for the latest quick command as a persistent extension.
This is how something a model wrote once becomes part of the editor."
  (interactive)
  (unless workbench--current-command
    (user-error "Workbench: no command yet — generate one with M-x workbench-quick-command"))
  (workbench-ledger-record 'kept (symbol-name (car workbench--current-command)))
  (workbench (format "Save the following command as a persistent extension under a \
name of its own.  Check for key conflicts before binding it.\n\n```elisp\n%s\n```"
                     (nth 2 workbench--current-command))))

(provide 'workbench-commands)
;;; workbench-commands.el ends here
