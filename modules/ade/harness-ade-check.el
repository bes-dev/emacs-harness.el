;;; harness-ade-check.el --- Check what an agent changed before it counts as done -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A turn that edited files is not done until the project's own check
;; says so.  The check runs in the chat's directory, beside the work; a
;; failure is noted in the chat and drafted as the next message, for the
;; person to send back to the agent.

;;; Code:

(require 'harness-chat)
(require 'harness-ade-state)

(defcustom harness-ade-check-command nil
  "Shell command run in a chat's directory after a turn that edited files.
Such as \"make test\".  Nil runs nothing."
  :type '(choice string (const nil)) :group 'harness-ade)

(defvar-local harness-ade-check-result nil
  "How the last check of this chat ended: `passed', `failed' or nil.")

(defun harness-ade-check-after-turn (state &rest _)
  "Check the work of the turn that ended with STATE in this chat, if it edited."
  (when (and harness-ade-check-command (eq state 'done) harness-ade--id
             (derived-mode-p 'harness-chat-mode) (harness-chat-touched (current-buffer)))
    (harness-ade-check)))

(defun harness-ade-check (&optional command)
  "Run COMMAND, or `harness-ade-check-command', for this chat; note the result."
  (interactive (list (read-shell-command "◆ Check: " harness-ade-check-command)))
  (let* ((chat (current-buffer))
         (command (or command harness-ade-check-command (user-error "No check command")))
         (output (get-buffer-create (format "*ADE check · %s*" (string-trim (buffer-name) "\\*" "\\*"))))
         (default-directory default-directory))
    (with-current-buffer output
      (let ((inhibit-read-only t)) (erase-buffer))
      (setq default-directory (buffer-local-value 'default-directory chat)))
    (make-process
     :name "harness-ade-check" :buffer output :noquery t
     :command (list shell-file-name shell-command-switch command)
     :sentinel
     (lambda (process _)
       (when (and (memq (process-status process) '(exit signal)) (buffer-live-p chat))
         (with-current-buffer chat
           (setq harness-ade-check-result
                 (if (zerop (process-exit-status process)) 'passed 'failed)))
         (if (zerop (process-exit-status process))
             (harness-chat-note (format "✓ %s\n" command) 'success chat)
           (harness-chat-note (format "✗ %s failed — %s\n" command (buffer-name output)) 'error chat)
           (harness-chat-draft
            chat (format "`%s` failed:\n```\n%s\n```\nFix it." command
                         (with-current-buffer output
                           (string-trim (buffer-substring-no-properties
                                         (max (point-min) (- (point-max) 2000)) (point-max))))))))))))

(provide 'harness-ade-check)
;;; harness-ade-check.el ends here
