;;; emacs-harness-events.el --- Activity contract for optional clients -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Activity is local to the originating buffer.  Subscribers decide how
;; to present it.  No window creation, project discovery or retention here.

;;; Code:

(defvar emacs-harness-activity-hook nil
  "Functions taking state, summary, optional author and optional position.")
(defvar-local emacs-harness-latest nil "Last (STATE . SUMMARY) for a late subscriber.")
(defvar-local emacs-harness-answer-function nil "Interactive handler for an outstanding question.")
(defvar-local emacs-harness-reply-function nil "Function staging a quoted reply.")
(defvar-local emacs-harness-stop-function nil "Function to stop this view's active operation.")
(defvar emacs-harness-view-function nil "Optional command to list live views.")
(defvar emacs-harness-find-function nil "Optional command to search conversations.")

(defun emacs-harness-publish (state &optional summary author position)
  "Report STATE, SUMMARY, AUTHOR and POSITION in the originating buffer."
  (unless (eq state 'read)
    (setq emacs-harness-latest
          (unless (eq state 'forget)
            (cons state (and summary (substring-no-properties
                                     summary 0 (min 240 (length summary))))))))
  (run-hook-wrapped
   'emacs-harness-activity-hook
   (lambda (fn)
     (condition-case err
         (save-current-buffer (funcall fn state summary author position))
       (error (message "Harness observer failed: %s" (error-message-string err))))
     nil)))

(defun emacs-harness-forget ()
  "Release observers of this buffer."
  (emacs-harness-publish 'forget))

(defun emacs-harness-read ()
  "Acknowledge this buffer without resolving pending questions."
  (emacs-harness-publish 'read))

(defun emacs-harness-views ()
  "Open the installed view switcher or use normal buffer completion."
  (interactive)
  (call-interactively (or emacs-harness-view-function #'switch-to-buffer)))

(defun emacs-harness-find ()
  "Search conversations or switch buffers."
  (interactive)
  (call-interactively (or emacs-harness-find-function #'switch-to-buffer)))

(provide 'emacs-harness-events)
;;; emacs-harness-events.el ends here
