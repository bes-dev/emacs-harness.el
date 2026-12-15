;;; harness-events.el --- Activity contract for optional clients -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Activity is local to the originating buffer.  Subscribers decide how
;; to present it.  No window creation, project discovery or retention here.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defvar harness-activity-hook nil
  "Functions taking state, summary, optional author and optional position.")
(defvar-local harness-latest nil "Last (STATE . SUMMARY) for a late subscriber.")
(defvar-local harness-answer-function nil "Interactive handler for an outstanding question.")
(defvar-local harness-reply-function nil "Function staging a quoted reply.")
(defvar-local harness-stop-function nil "Function to stop this view's active operation.")
(defvar harness-view-function nil "Optional command to list live views.")
(defvar harness-find-function nil "Optional command to search conversations.")

(defun harness-publish (state &optional summary author position)
  "Report STATE, SUMMARY, AUTHOR and POSITION in the originating buffer."
  (unless (eq state 'read)
    (setq harness-latest
          (unless (eq state 'forget)
            (cons state (and summary (substring-no-properties
                                     summary 0 (min 240 (length summary))))))))
  (run-hook-wrapped
   'harness-activity-hook
   (lambda (fn)
     (condition-case err
         (save-current-buffer (funcall fn state summary author position))
       (error (message "Harness observer failed: %s" (error-message-string err))))
     nil)))

;;;; Work in progress, for every mode line

(defvar harness-busy--work nil
  "Alist of (KEY . SUMMARY) for work in progress, newest first.")

(defun harness-busy (key summary)
  "Say that KEY is doing SUMMARY, or with SUMMARY nil that it is done.
KEY is a buffer or any value compared with `eq'.
`harness-activity-mode' shows the newest entry in every mode line."
  (unless (equal summary (alist-get key harness-busy--work))
    (setf (alist-get key harness-busy--work nil 'remove) summary)
    (force-mode-line-update t)))

(defun harness-busy--observe (state summary &rest _)
  "Track a view by its published STATE and SUMMARY."
  (unless (eq state 'read)
    (harness-busy (current-buffer) (and (eq state 'working) (or summary "Working")))))

(defun harness-busy--line ()
  "Return the newest work in progress for the mode line, or an empty string."
  (setq harness-busy--work
        (cl-remove-if (lambda (entry) (and (bufferp (car entry)) (not (buffer-live-p (car entry)))))
                      harness-busy--work))
  (pcase harness-busy--work
    ('nil "")
    (`((,key . ,summary) . ,more)
     (concat " "
             (when (bufferp key) (concat (string-trim (buffer-name key) "[ *]+" "[ *]+") " · "))
             (truncate-string-to-width (car (split-string summary "\n")) 44 nil nil "…")
             (when more (format " +%d" (length more)))))))

(defconst harness-busy--indicator '(:eval (harness-busy--line))
  "The mode line element of `harness-activity-mode'.")

;;;###autoload
(define-minor-mode harness-activity-mode
  "Show in every mode line what Harness views are working on.
It reads the activity views already publish and runs no timer."
  :global t :group 'harness
  (unless (listp global-mode-string)
    (setq global-mode-string (list "" global-mode-string)))
  (setq global-mode-string (remove harness-busy--indicator global-mode-string))
  (if harness-activity-mode
      (progn (add-hook 'harness-activity-hook #'harness-busy--observe)
             (setq global-mode-string
                   (append global-mode-string (list harness-busy--indicator))))
    (remove-hook 'harness-activity-hook #'harness-busy--observe)
    (setq harness-busy--work (cl-remove-if #'bufferp harness-busy--work
                                                 :key #'car))))

(defun harness-forget ()
  "Release observers of this buffer."
  (harness-publish 'forget))

(defun harness-read ()
  "Acknowledge this buffer without resolving pending questions."
  (harness-publish 'read))

(defun harness-views ()
  "Open the installed view switcher or use normal buffer completion."
  (interactive)
  (call-interactively (or harness-view-function #'switch-to-buffer)))

(defun harness-find ()
  "Search conversations or switch buffers."
  (interactive)
  (call-interactively (or harness-find-function #'switch-to-buffer)))

(provide 'harness-events)
;;; harness-events.el ends here
