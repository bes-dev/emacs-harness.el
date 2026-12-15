;;; harness-workbench-commands.el --- Commands generated for the session -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A quick command is one function generated from one request and run
;; where it was asked for.  Nothing touches disk and nothing is committed,
;; so it costs one short answer from a model that is given no tools and
;; no history.
;;
;;   `harness-workbench-quick-command'  generate a command and run it at once
;;   `harness-workbench-run-command'    run the latest one again
;;   `harness-workbench-keep-command'   ask for it as a persistent extension
;;
;; What a command does to a buffer `harness-workbench-undo' takes back, and code
;; that reaches outside buffers is screened first (see harness-workbench-live).

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'harness-workbench-live)
(require 'harness)
(require 'harness-workbench-pipeline)
(require 'harness-workbench-ledger)

(declare-function harness-workbench "harness-workbench" (request))

(defvar harness-workbench--command-agent nil "The bare agent that generates commands, or nil.")
(defvar harness-workbench--command-session nil "The generation in flight, or nil.")
(defvar harness-workbench--command-history nil "Minibuffer history for quick commands.")
(defvar harness-workbench--current-command nil
  "The latest generated command as (NAME FUNCTION CODE), or nil.")
(defvar harness-workbench--quick-target nil "Where the pending quick command lands.")

(defun harness-workbench--extract-elisp (text)
  "Return the first fenced code block in TEXT, or TEXT itself."
  (if (string-match "```[a-z-]*\n\\(\\(?:.\\|\n\\)*?\\)```" text)
      (match-string 1 text)
    text))

(defun harness-workbench--eval-command (code)
  "Install a single interactive Workbench command from CODE."
  (pcase (harness-live-read-forms code)
    (`((defun ,name ,args . ,body))
     (unless (and (symbolp name) (string-prefix-p "harness-workbench-cmd/" (symbol-name name))
                  (listp args) (proper-list-p body))
       (error "Expected a harness-workbench-cmd/ definition"))
     (when (and (fboundp name) (not (eq name (car harness-workbench--current-command))))
       (error "Refusing to overwrite an existing function"))
     (let ((fn (eval `(lambda ,args ,@body) t)))
       (unless (commandp fn) (error "Expected an interactive command"))
       (defalias name fn)))
    (_ (error "Expected one command definition and no other forms"))))

(defun harness-workbench--run (entry)
  "Run command ENTRY here, journaling its edits for `harness-workbench-undo'."
  (harness-live-call
   (car entry) (lambda () (call-interactively (nth 1 entry)))))

(defun harness-workbench--store-command (answer)
  "Screen and evaluate the command in ANSWER, then run it where it was asked.
Risky calls (see `harness-risky-functions') need confirmation before
anything is evaluated."
  (condition-case err
      (let ((code (string-trim (harness-workbench--extract-elisp answer))))
        (let ((harness-confirm-risky-function #'harness-workbench--confirm-code))
          (harness-live-screen code))
        (let ((name (harness-workbench--eval-command code)))
          (setq harness-workbench--current-command (list name (symbol-function name) code))
          (harness-workbench-ledger-record 'generated (symbol-name name))
          (harness-workbench--run-at-target harness-workbench--current-command)))
    (error (message "Workbench · command failed: %s" (error-message-string err))))
  (setq harness-workbench--quick-target nil))

(defun harness-workbench--generator-argv ()
  "Return the argument list for command generation.
The agent carries no tools, no history and a one-line prompt, which is
what makes a quick command quick on a local model."
  (append (list harness-elmee-program "--acp" "--no-session" "--tools" ""
                "--system-prompt"
                (format "You write Emacs Lisp for Emacs %s. Reply with code \
only." emacs-version))
          harness-elmee-args))

(defun harness-workbench--command-require-ready ()
  "Signal unless a command may be generated now: one at a time."
  (when harness-workbench--command-session
    (user-error "Command generation in progress.  Use M-x harness-workbench-abort to stop")))

(defun harness-workbench--generate (prompt label)
  "Ask the command agent for the command PROMPT describes and run it.
LABEL names the request in the transcript.  Each generation is a
conversation of its own, closed when it answers."
  (harness-workbench--command-require-ready)
  (unless harness-workbench--command-agent
    (setq harness-workbench--command-agent
          (harness-module :name "command" :command #'harness-workbench--generator-argv)))
  (harness-busy 'harness-workbench-command "Workbench · generating command")
  ;; Keep ownership through deferred delivery.  A late response cannot
  ;; reuse a later request's target.
  (let (cancel owner)
    (cl-labels ((finish ()
                  (setq harness-workbench--command-session nil harness-workbench--quick-target nil)
                  (harness-busy 'harness-workbench-command nil)
                  (run-hooks 'harness-workbench-changed-hook)))
      (setq owner (lambda ()
                    (when (eq owner harness-workbench--command-session)
                      (finish)
                      (when cancel (funcall cancel))))
            harness-workbench--command-session owner
            cancel
            (harness-once
             harness-workbench--command-agent (harness-workbench--root) prompt
             (lambda (answer failure)
               (harness-live-when-free
                (lambda ()
                  (when (eq owner harness-workbench--command-session)
                    (unwind-protect
                        (if failure (message "Workbench · command failed: %s" failure)
                          ;; Only if the chat is open: a command is not a
                          ;; reason to start its agent.
                          (when (get-buffer harness-workbench-buffer)
                            (harness-workbench--emit (format "%s\n%s\n" label (string-trim answer))))
                          (harness-workbench--store-command answer))
                      (when (eq owner harness-workbench--command-session) (finish)))))))))
      (run-hooks 'harness-workbench-changed-hook))))

(defun harness-workbench--run-at-target (entry)
  "Run quick command ENTRY in the buffer (and on the region) it was asked from."
  (let ((target harness-workbench--quick-target)
        (name (car entry)))
    (setq harness-workbench--quick-target nil)
    (if (not (buffer-live-p (plist-get target :buffer)))
        (message "Workbench · %s is ready, but its buffer is gone — M-x harness-workbench-run-command runs it" name)
      (harness-live-at
       target
       (lambda ()
         (let ((journal harness-journal) (said (current-message)))
           (harness-workbench--run entry)
           ;; Whatever the command itself said keeps the echo area; harness-workbench
           ;; only adds the undo hint, and only when there is an effect.
           (message "%s%s"
                    (if (equal (current-message) said)
                        (format "Workbench · %s" name)
                      (current-message))
                    (if (eq harness-journal journal)
                        ""
                      " — M-x harness-workbench-undo reverts it"))))))))

;;;###autoload
(defun harness-workbench-quick-command (request)
  "Generate and execute REQUEST in the original buffer.
The active region is captured before submission.  Use `harness-workbench-undo'
for recorded edits or `harness-workbench-run-command' to repeat the command."
  (interactive
   (progn
     (harness-workbench--command-require-ready)
     (list (string-trim (read-string "Run once: "
                                     nil 'harness-workbench--command-history)))))
  (when (string-empty-p request) (user-error "Empty quick command"))
  (setq harness-workbench--quick-target (harness-live-place))
  (harness-workbench--generate
   (format "Reply with ONLY one Emacs Lisp code block containing a single \
interactive `defun' (a command) implementing: %s

This is pure code generation — do NOT edit, create or run anything.  \
It runs IMMEDIATELY in the buffer it was asked from — major mode `%s', %s.

The command must be self-contained (built-ins and already-loaded \
libraries only), safe under lexical binding, named \
`harness-workbench-cmd/<short-name>' and carry a docstring in the user's language. \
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
(defun harness-workbench-run-command ()
  "Run the latest quick command again, here."
  (interactive)
  (unless harness-workbench--current-command
    (user-error "Workbench: no command yet — generate one with M-x harness-workbench-quick-command"))
  (harness-workbench-ledger-record 'rerun (symbol-name (car harness-workbench--current-command)))
  (harness-workbench--run harness-workbench--current-command))

;;;###autoload
(defun harness-workbench-keep-command ()
  "Ask for the latest quick command as a persistent extension.
This is how something a model wrote once becomes part of the editor."
  (interactive)
  (unless harness-workbench--current-command
    (user-error "Workbench: no command yet — generate one with M-x harness-workbench-quick-command"))
  (harness-workbench-ledger-record 'kept (symbol-name (car harness-workbench--current-command)))
  (harness-workbench (format "Save the following command as a persistent extension under a \
name of its own.  Check for key conflicts before binding it.\n\n```elisp\n%s\n```"
                     (nth 2 harness-workbench--current-command))))

(provide 'harness-workbench-commands)
;;; harness-workbench-commands.el ends here
