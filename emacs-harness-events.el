;;; emacs-harness-events.el --- Activity contract for optional clients -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Activity is local to the originating buffer.  Subscribers decide how
;; to present it.  No window creation, project discovery or retention here.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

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

;;;; Work in progress, for every mode line

(defvar emacs-harness-busy--work nil
  "Alist of (KEY . SUMMARY) for work in progress, newest first.")

(defun emacs-harness-busy (key summary)
  "Say that KEY is doing SUMMARY, or with SUMMARY nil that it is done.
KEY is a buffer or any value compared with `eq'.
`emacs-harness-activity-mode' shows the newest entry in every mode line."
  (unless (equal summary (alist-get key emacs-harness-busy--work))
    (setf (alist-get key emacs-harness-busy--work nil 'remove) summary)
    (force-mode-line-update t)))

(defun emacs-harness-busy--observe (state summary &rest _)
  "Track a view by its published STATE and SUMMARY."
  (unless (eq state 'read)
    (emacs-harness-busy (current-buffer) (and (eq state 'working) (or summary "Working")))))

(defun emacs-harness-busy--line ()
  "Return the newest work in progress for the mode line, or an empty string."
  (setq emacs-harness-busy--work
        (cl-remove-if (lambda (entry) (and (bufferp (car entry)) (not (buffer-live-p (car entry)))))
                      emacs-harness-busy--work))
  (pcase emacs-harness-busy--work
    ('nil "")
    (`((,key . ,summary) . ,more)
     (concat " "
             (when (bufferp key) (concat (string-trim (buffer-name key) "[ *]+" "[ *]+") " · "))
             (truncate-string-to-width (car (split-string summary "\n")) 44 nil nil "…")
             (when more (format " +%d" (length more)))))))

(defconst emacs-harness-busy--indicator '(:eval (emacs-harness-busy--line))
  "The mode line element of `emacs-harness-activity-mode'.")

;;;###autoload
(define-minor-mode emacs-harness-activity-mode
  "Show in every mode line what Harness views are working on.
It reads the activity views already publish and runs no timer."
  :global t :group 'emacs-harness
  (unless (listp global-mode-string)
    (setq global-mode-string (list "" global-mode-string)))
  (setq global-mode-string (remove emacs-harness-busy--indicator global-mode-string))
  (if emacs-harness-activity-mode
      (progn (add-hook 'emacs-harness-activity-hook #'emacs-harness-busy--observe)
             (setq global-mode-string
                   (append global-mode-string (list emacs-harness-busy--indicator))))
    (remove-hook 'emacs-harness-activity-hook #'emacs-harness-busy--observe)
    (setq emacs-harness-busy--work (cl-remove-if #'bufferp emacs-harness-busy--work
                                                 :key #'car))))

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
