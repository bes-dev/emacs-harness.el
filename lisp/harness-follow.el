;;; harness-follow.el --- See what the agent changes, as it changes it -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; An agent edits files on disk, where nobody is looking.  This brings
;; each edit to the screen: the file is shown in a window that is not the
;; one being worked in, at the place that changed, with the new lines
;; lit.  After `harness-follow-seconds' the light goes out, and a window
;; that was opened only to show the change goes with it.

;;; Code:

(require 'cl-lib)
(require 'seq)

(defgroup harness nil
  "ACP sessions and live Emacs tools."
  :group 'tools)
(require 'subr-x)

(defcustom harness-follow-seconds 12
  "For how long a change the agent made stays lit, or nil not to show any."
  :type '(choice (const :tag "Do not follow" nil) number) :group 'harness)

(defface harness-follow '((t :inherit diff-added :extend t))
  "Lines the agent has just written."
  :group 'harness)

(defun harness-follow--changed (old new)
  "Return (SKIP . COUNT): where in the text NEW the lines not in OLD are.
A hunk carries context around what it changes; the context is what OLD
and NEW share at both ends."
  (let* ((old (split-string (or old "") "\n"))
         (new (split-string new "\n"))
         (most (min (length old) (length new)))
         (head 0) (tail 0))
    (while (and (< head most) (equal (nth head old) (nth head new)))
      (cl-incf head))
    (while (and (< (+ head tail) most)
                (equal (nth (- (length old) tail 1) old)
                       (nth (- (length new) tail 1) new)))
      (cl-incf tail))
    (cons head (- (length new) head tail))))

(defun harness-follow--dim (overlay window)
  "Put out OVERLAY, and close WINDOW if it was opened to show it."
  (let ((buffer (overlay-buffer overlay)))
    (delete-overlay overlay)
    (when (and (window-live-p window) (eq (window-buffer window) buffer)
               (not (eq window (selected-window))))
      ;; Quitting a window selects the one that was selected when it was
      ;; opened — out from under someone typing in the minibuffer by now.
      (save-selected-window (quit-restore-window window)))))

(defun harness-follow-light (beg end &optional window)
  "Light what the agent wrote between BEG and END in this buffer.
WINDOW, when it was opened to show it, closes when the light goes out."
  (when harness-follow-seconds
    (let ((overlay (make-overlay beg end)))
      (overlay-put overlay 'face 'harness-follow)
      (run-at-time harness-follow-seconds nil #'harness-follow--dim
                   overlay window))))

(defvar harness-follow--queue nil "Hunks waiting to be shown, oldest first.")
(defvar harness-follow--timer nil "The timer that shows the next hunk.")

(defun harness-follow (call)
  "Show what the finished edit CALL changed: each file, its new lines lit.
One hunk at a time, so that a change to several files is seen in each."
  (when harness-follow-seconds
    (setq harness-follow--queue
          (append harness-follow--queue
                  (seq-filter (lambda (part) (equal (plist-get part :type) "diff"))
                              (plist-get call :content))))
    (when (and harness-follow--queue (not harness-follow--timer))
      (setq harness-follow--timer
            (run-with-idle-timer 0.1 nil #'harness-follow--next)))))

(defun harness-follow--next ()
  "Show the hunk that has waited longest; come back for the one after it."
  (setq harness-follow--timer nil)
  (when-let* ((diff (pop harness-follow--queue)))
    (harness-follow--show diff)
    (setq harness-follow--timer (run-at-time 1.5 nil #'harness-follow--next))))

(defun harness-follow--show (diff)
  "Bring the hunk DIFF to the screen.
The window the person is in is never taken, and their point never moved."
  (when-let* ((path (plist-get diff :path))
              ((not (file-remote-p path)))
              ((file-exists-p path))
              (buffer (or (find-buffer-visiting path)
                          (find-file-noselect path t))))
    (with-current-buffer buffer
      (unless (or (buffer-modified-p) (verify-visited-file-modtime))
        (revert-buffer t t t))
      (save-excursion
        (goto-char (point-min))
        (when (search-forward (plist-get diff :newText) nil t)
          (pcase-let* ((start (match-beginning 0)) ; showing it loses the match
                       (`(,skip . ,count)
                        (harness-follow--changed (plist-get diff :oldText)
                                                       (plist-get diff :newText)))
                       (opened (not (get-buffer-window buffer)))
                       (window (display-buffer buffer)))
            (goto-char start)
            (forward-line skip)
            (unless (eq window (selected-window))
              (set-window-point window (point)))
            (harness-follow-light (point) (line-beginning-position (1+ count))
                                        (and opened window))))))))

(provide 'harness-follow)
;;; harness-follow.el ends here
