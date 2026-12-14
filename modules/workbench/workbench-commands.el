;;; workbench-commands.el --- Commands generated for the session -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Version: 0.20.0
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

;; A command generated on request and evaluated directly
;; into the running session.  Nothing touches disk and nothing is
;; committed, so a command costs one short answer from a model that is
;; given no tools and no history — which is what keeps it quick on a
;; local one.
;;
;;   `workbench-quick-command'  generate a command and run it at once, right where
;;                    it was asked for
;;   `workbench-create-command'    generate one to run later: on `workbench-run-command', or on
;;                    one of ten digit registers (`workbench-run-register')
;;   `workbench-persist-command'  make the current command an extension, so it stays
;;
;; What a command does to a buffer `workbench-undo' takes back, and code that
;; reaches outside buffers is screened first (see workbench-live).  A command
;; run for the third time says how to keep it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'workbench-live)
(require 'emacs-harness)
(require 'workbench-pipeline)

(declare-function workbench "workbench" (extension))

(defvar workbench--command-agent nil "The bare agent that generates commands, or nil.")
(defvar workbench--command-session nil "The generation in flight, or nil.")
(defvar workbench--command-history nil "Minibuffer history for commands and one-off commands.")
(defvar workbench--current-command nil "The current generated command entry, or nil.")
(defvar workbench--commands nil
  "Command entries (NAME FUNCTION CODE) generated this session, newest first.
FUNCTION is the captured function object, immune to later redefinitions
of NAME by a newer command.")
(defvar workbench--registers nil "Alist of (DIGIT-CHAR . COMMAND-ENTRY) registers.")
(defvar workbench--pending-register nil "Register chosen for the command being generated.")
(defvar workbench--quick-target nil "Where the pending quick command lands.")
(defvar workbench--runs (make-hash-table :test #'eq)
  "How many times each command entry has been run.")

;;;; Commands

(defun workbench--command-name (entry) "NAME of command ENTRY." (nth 0 entry))
(defun workbench--command-fn (entry) "Function object of command ENTRY." (nth 1 entry))
(defun workbench--command-code (entry) "Source code of command ENTRY." (nth 2 entry))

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
     (when (and (fboundp name)
                (not (eq (symbol-function name) (cadr (assq name workbench--commands)))))
       (error "Refusing to overwrite an existing function"))
     (let ((fn (eval `(lambda ,args ,@body) t)))
       (unless (commandp fn) (error "Expected an interactive command"))
       (defalias name fn)))
    (_ (error "Expected one command definition and no other forms"))))

(defun workbench--run (entry)
  "Run saved command ENTRY here, journaling its edits for `workbench-undo'.
A command run for the third time is worth more than a session: say how
to keep it."
  (let ((name (workbench--command-name entry)))
    (prog1 (emacs-harness-live-call
            name (lambda () (call-interactively (workbench--command-fn entry))))
      (when (= (cl-incf (gethash entry workbench--runs 0)) 3)
        (message "Workbench · %s used three times · M-x workbench-persist-command to persist"
                 name)))))

(defun workbench--read-register (prompt &optional allow-skip)
  "Read a command register digit with PROMPT; RET skips when ALLOW-SKIP."
  (let ((char (read-char prompt)))
    (cond ((and allow-skip (memq char '(?\r ?\n))) nil)
          ((<= ?0 char ?9) char)
          (t (user-error "Workbench: a register is a digit 0-9")))))

(defun workbench--bind-register (digit entry)
  "Store command ENTRY in register DIGIT (a character), reporting evictions."
  (when-let* ((old (alist-get digit workbench--registers)))
    (unless (eq old entry)
      (message "Workbench · register %c: %s evicted" digit (workbench--command-name old))))
  (setf (alist-get digit workbench--registers) entry))

(defun workbench--command-labels ()
  "Return an alist of unique display label to command entry, newest first.
An older command whose name a newer one reused is labeled NAME<2>, NAME<3>…"
  (let ((seen (make-hash-table :test 'eq)) acc)
    (dolist (entry workbench--commands (nreverse acc))
      (let* ((name (workbench--command-name entry))
             (n (cl-incf (gethash name seen 0)))
             (label (if (= n 1) (symbol-name name) (format "%s<%d>" name n))))
        (push (cons label entry) acc)))))

(defun workbench--store-command (answer &optional run-now)
  "Screen, evaluate and store the interactive command in ANSWER.
Risky calls (see `emacs-harness-risky-functions') need confirmation before
anything is evaluated.  With RUN-NOW (a quick command), immediately invoke
the command where it was asked from."
  (condition-case err
      (let ((code (string-trim (workbench--extract-elisp answer))))
        (let ((emacs-harness-confirm-risky-function #'workbench--confirm-code))
          (emacs-harness-live-screen code))
        (let* ((fn (workbench--eval-command code))
               (entry (list fn (symbol-function fn) code)))
          (push entry workbench--commands)
          (setq workbench--current-command entry)
          (when workbench--pending-register
            (workbench--bind-register workbench--pending-register entry))
          (run-hooks 'workbench-changed-hook)
          (if run-now
              (workbench--run-at-target entry)
            (message "Workbench · command ready: %s — run with M-x workbench-run-command%s" fn
                     (if workbench--pending-register
                         (format " or register %c" workbench--pending-register)
                       "")))))
    (error (message "Workbench · command failed: %s" (error-message-string err))))
  (setq workbench--pending-register nil workbench--quick-target nil))

(defun workbench--generator-argv ()
  "Return the argument list for command generation.
A command is one function written from one request, so its agent carries
no tools, no history and a one-line prompt: what reaches the model is
the request and little else, which is what makes a quick command quick on a
local model."
  (append (list emacs-harness-elmee-program "--acp" "--no-session" "--tools" ""
                "--system-prompt"
                (format "You write Emacs Lisp for Emacs %s. Reply with code \
only." emacs-version))
          emacs-harness-elmee-args))

(defun workbench--command-require-ready ()
  "Signal unless a command may be generated now: one at a time."
  (when workbench--command-session
    (user-error "Command generation in progress.  Use M-x workbench-abort to stop")))

(defun workbench--command-log (label answer)
  "Note the command asked for as LABEL, and ANSWER, in the workbench's chat.
Only if that chat is open: a command is not a reason to start its agent."
  (when (get-buffer workbench-buffer)
    (workbench--emit (format "%s\n%s\n" label (string-trim answer)))))

(defun workbench--generate (prompt label &optional run-now)
  "Ask the command agent for the command PROMPT describes.
LABEL names the request in the transcript.  The answer is learnt as a
command and, with RUN-NOW, invoked where it was asked from.  Each
generation is a conversation of its own, closed when it answers."
  (workbench--command-require-ready)
  (unless workbench--command-agent
    (setq workbench--command-agent
          (emacs-harness-module :name "command" :command #'workbench--generator-argv)))
  (workbench--busy 'command "generating command")
  ;; Keep ownership through deferred delivery.  A late response cannot
  ;; reuse a later request's target or digit.
  (let (cancel owner)
    (cl-labels ((finish ()
                  (setq workbench--command-session nil
                        workbench--pending-register nil workbench--quick-target nil)
                  (workbench--busy 'command nil)))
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
                          (workbench--command-log label answer)
                          (workbench--store-command answer run-now))
                      (when (eq owner workbench--command-session) (finish))))))))))))

(defun workbench--command-prompt (request &optional context)
  "Return the prompt asking the agent to generate a command for REQUEST.
CONTEXT, when given, is a sentence about where the command will run."
  (format "Reply with ONLY one Emacs Lisp code block containing a single \
interactive `defun' (a command) implementing: %s

This is pure code generation — do NOT edit, create or run anything.%s

The command must be self-contained (built-ins and already-loaded \
libraries only), safe under lexical binding, named \
`workbench-cmd/<short-name>' and carry a docstring in the user's language. \
No commentary outside the code block."
          request (if context (concat "  " context) "")))

;;;###autoload
(defun workbench-create-command (request &optional register)
  "Generate a session command for REQUEST and optionally assign REGISTER.
Use `workbench-run-command' to run it and `workbench-persist-command'
to request a persistent extension."
  (interactive
   (progn
     (workbench--command-require-ready)
     (list (string-trim (read-string "Create command: "
                                     nil 'workbench--command-history))
           (workbench--read-register "Register (0-9, RET to skip): " t))))
  (when (string-empty-p request) (user-error "Empty command"))
  (setq workbench--pending-register register)
  (workbench--generate (workbench--command-prompt
                   request "Operate on the active region when that is the \
natural reading of the request.")
                  (format "command: %s" request)))

(defun workbench--run-at-target (entry)
  "Run quick command ENTRY in the buffer (and on the region) it was asked from."
  (let ((target workbench--quick-target)
        (name (workbench--command-name entry)))
    (setq workbench--quick-target nil)
    (if (not (buffer-live-p (plist-get target :buffer)))
        (message "Workbench · %s saved, but its buffer is gone — run it manually" name)
      (emacs-harness-live-at
       target
       (lambda ()
         (let ((journal emacs-harness-journal) (said (current-message)))
           (workbench--run entry)
           ;; Whatever the quick command itself said keeps the echo area; workbench
           ;; only adds the undo hint, and only when there is an effect.
           (message "%s%s"
                    (if (equal (current-message) said)
                        (format "Workbench · %s" name) ; it said nothing of its own
                      (current-message))
                    (if (eq emacs-harness-journal journal)
                        ""              ; nothing to undo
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
   (workbench--command-prompt
    request
    (format "It runs IMMEDIATELY in the buffer it was asked from — major \
mode `%s', %s."
            major-mode
            (if (use-region-p)
                (format "an active region of %d characters (take its bounds \
with (interactive \"r\"))"
                        (- (region-end) (region-beginning)))
              "no active region — act at point or on the whole buffer, \
whichever the request implies")))
   (format "quick command: %s" request)
   t))

;;;###autoload
(defun workbench-run-command (&optional pick)
  "Invoke the current generated command; with prefix arg PICK, choose among them."
  (interactive "P")
  (when pick
    (unless workbench--commands (user-error "Workbench: no commands generated yet"))
    (let* ((cands (mapcar (lambda (labeled)
                            (let ((reg (car (rassq (cdr labeled)
                                                   workbench--registers))))
                              (cons (if reg
                                        (format "%s  [%c]" (car labeled) reg)
                                      (car labeled))
                                    (cdr labeled))))
                          (workbench--command-labels)))
           (choice (completing-read "Run: " (mapcar #'car cands) nil t)))
      (setq workbench--current-command (cdr (assoc choice cands)))))
  (unless workbench--current-command
    (user-error "Workbench: no current command — generate one with M-x workbench-create-command"))
  (workbench--run workbench--current-command))

;;;###autoload
(defun workbench-run-register (&optional digit)
  "Run the command stored in register DIGIT.
Interactively the register is the digit key that invoked the command, so
binding this to \\`C-c g 1' .. \\`C-c g 0' gives ten programmable keys."
  (interactive)
  (let* ((digit (or digit last-command-event))
         (entry (and (characterp digit) (alist-get digit workbench--registers))))
    (unless (characterp digit)
      (user-error "Workbench: bind this command to keys ending in a digit"))
    (unless entry
      (user-error "Workbench: register %c is empty — fill it with M-x workbench-create-command"
                  digit))
    (workbench--run entry)))

;;;###autoload
(defun workbench-bind-command ()
  "Put one of this session's commands (default the current one) into a register."
  (interactive)
  (unless workbench--commands (user-error "Workbench: no commands generated yet"))
  (let* ((labels (workbench--command-labels))
         (default (car (rassq workbench--current-command labels)))
         (choice (completing-read (format-prompt "Command to bind" default)
                                  (mapcar #'car labels) nil t nil nil default))
         (entry (cdr (assoc choice labels)))
         (digit (workbench--read-register "Workbench · Register (0-9): ")))
    (workbench--bind-register digit entry)
    (message "Workbench · register %c ← %s" digit (workbench--command-name entry))))

;;;###autoload
(defun workbench-persist-command ()
  "Turn the current command into an extension, so that it stays."
  (interactive)
  (unless workbench--current-command (user-error "Workbench: no command to keep"))
  (let ((workbench-runtime-mode nil))
    (workbench (format "Save the following command as a persistent extension. Check for key conflicts before binding it.\n\n```elisp\n%s\n```"
                       (workbench--command-code workbench--current-command)))))

(provide 'workbench-commands)
;;; workbench-commands.el ends here
