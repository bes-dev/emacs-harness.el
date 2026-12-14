;;; emacs-harness-live.el --- Running conjured code in the live session -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Keywords: lisp, tools

;; This file is not part of GNU Emacs.

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Code a model wrote, run in the Emacs a person is working in.  Four
;; things make that something one can live with, and they are all here:
;;
;; - It is screened first: code that reaches for processes, the network,
;;   file deletion or Emacs's own lifetime is named.  The confirmation
;;   function decides whether approval is required.
;;
;; - It runs when Emacs is free.  Lisp runs on one thread, the one that
;;   reads keys and draws the screen, so code run from a process filter
;;   freezes the editor and cannot even be interrupted there.
;;   `emacs-harness-live-when-free' runs it from the event loop instead, after
;;   any minibuffer in use is done, where C-g stops it like any command.
;;
;; - It runs where it was asked for: `emacs-harness-live-place' remembers the
;;   buffer, the point and the region, and `emacs-harness-live-at' goes back.
;;
;; - What it did to a buffer can be taken back: `emacs-harness-live-call' notes
;;   the edits in the journal `emacs-harness-live-undo' pops.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'emacs-harness-follow)

(defcustom emacs-harness-risky-functions
  '(shell-command shell-command-to-string async-shell-command
                  shell-command-on-region call-process call-process-region
                  call-process-shell-command process-file process-file-shell-command
                  process-lines start-process start-process-shell-command
                  start-file-process start-file-process-shell-command make-process
                  make-serial-process make-network-process open-network-stream
                  eshell-command compile term-exec
                  url-retrieve url-retrieve-synchronously url-copy-file
                  url-insert-file-contents browse-url
                  delete-file delete-directory move-file-to-trash rename-file copy-file
                  write-region write-file with-temp-file append-to-file
                  make-pipe-process set-file-modes dired-delete-file
                  kill-emacs save-buffers-kill-emacs restart-emacs server-eval-at)
  "Functions conjured code may only call after explicit confirmation.
Code run in the live session is meant to act on buffers; anything
reaching processes, the network, the file system or Emacs's lifetime is
named before it is evaluated.

This is a courtesy, not a sandbox.  The code is read for these names,
and Lisp has more ways to reach a function than naming it; the agent
that wrote the code can also run a shell command without asking Emacs
at all.  What the list buys is that code which says what it does is
asked about when it does something you may not have meant."
  :type '(repeat symbol) :group 'emacs-harness)

(defvar emacs-harness-confirm-risky-function (lambda () t)
  "Function returning non-nil to confirm risky calls in live code.")

;;;; Screening and evaluating

(defun emacs-harness-live-read-forms (code &optional partial)
  "Read all of CODE before evaluation.  Allow PARTIAL input only for linting."
  (with-temp-buffer
    (set-syntax-table emacs-lisp-mode-syntax-table)
    (insert code)
    (goto-char (point-min))
    (let ((read-circle nil) forms)
      (condition-case err
          (while (progn (forward-comment (buffer-size)) (not (eobp)))
            (push (read (current-buffer)) forms))
        (error (unless partial (signal (car err) (cdr err)))))
      (nreverse forms))))

(defun emacs-harness-live-mentions (code symbols)
  "Return those of SYMBOLS that CODE, a string of Lisp, mentions."
  (let (found)
    (cl-labels ((walk (node)
                  (while (consp node) (walk (car node)) (setq node (cdr node)))
                  (cond ((vectorp node) (mapc #'walk node))
                        ((memq node symbols) (cl-pushnew node found)))))
      (mapc #'walk (emacs-harness-live-read-forms code t)))
    (nreverse found)))

(defun emacs-harness-live-screen (code)
  "Signal unless CODE may run, after naming whatever risky it reaches for.
When confirmation is enabled, ask first.  Otherwise,
the calls are still named in the echo area."
  (when-let* ((risky (emacs-harness-live-mentions code emacs-harness-risky-functions))
              (named (mapconcat #'symbol-name risky ", ")))
    (if (funcall emacs-harness-confirm-risky-function)
        (unless (yes-or-no-p (format "⚠ The conjured code calls %s — allow? "
                                     named))
          (error "Declined by the user: the code calls %s" named))
      (message "⚠ conjured code calls %s" named))))

(defun emacs-harness-live-eval (code)
  "Evaluate every form in CODE; return the forms and the last value.
The answer is (FORMS . VALUE).  Quitting is an error like any other
here, so that code a person interrupted is reported rather than lost."
  (let ((forms (emacs-harness-live-read-forms code)) value)
    (condition-case nil
        ;; A timer runs with quitting held off; here it must not be.
        (let ((inhibit-quit nil))
          (dolist (form forms)
            (setq value (eval form t))))
      (quit (error "Interrupted with C-g")))
    (cons forms value)))

(defvar emacs-harness-live--waiting nil
  "What is waiting for Emacs to be free, oldest first.")

(defvar emacs-harness-live--timer nil
  "The timer that will look again, while anything is waiting.")

(defun emacs-harness-live--busy-p ()
  "Return non-nil while a person is in the middle of something."
  (or (active-minibuffer-window) executing-kbd-macro))

(defun emacs-harness-live--drain ()
  "Run what is waiting, in the order it came, for as long as Emacs is free."
  (setq emacs-harness-live--timer nil)
  (while (and emacs-harness-live--waiting (not (emacs-harness-live--busy-p)))
    ;; A timer runs with quitting held off.  Nothing run from here may be
    ;; something a person cannot stop.
    (condition-case err
        (let ((inhibit-quit nil))
          (funcall (pop emacs-harness-live--waiting)))
      (quit (message "◆ interrupted"))
      (error (message "◆ %s" (error-message-string err)))))
  (when emacs-harness-live--waiting
    (setq emacs-harness-live--timer (run-at-time 0.5 nil #'emacs-harness-live--drain))))

(defun emacs-harness-live-when-free (function)
  "Call FUNCTION from the event loop, once no minibuffer is in use.
Never from the caller's own stack: what asks for code to be run is a
process filter, where it would hold up the whole editor and could not
be interrupted.  What is asked for first runs first, and a person can
interrupt it like any command."
  (setq emacs-harness-live--waiting (append emacs-harness-live--waiting (list function)))
  (unless emacs-harness-live--timer
    (setq emacs-harness-live--timer (run-at-time 0 nil #'emacs-harness-live--drain))))

;;;; Where it was asked for

(defvar emacs-harness-live--place nil
  "Where the last request was made, as `emacs-harness-live-place' returned it.")

(defun emacs-harness-live-place ()
  "Return where the person is: the buffer, the point, and the region if active."
  (list :buffer (current-buffer)
        :point (point-marker)
        :region (when (use-region-p)
                  (cons (copy-marker (region-beginning))
                        (copy-marker (region-end))))))

(defun emacs-harness-live-remember-place ()
  "Note where the person is, for code they are about to ask for.
A chat is where one asks, not what one asks about, so it is not noted."
  (unless (or (minibufferp) (derived-mode-p 'emacs-harness-chat-mode))
    (setq emacs-harness-live--place (emacs-harness-live-place))))

(defun emacs-harness-live-at (place function)
  "Call FUNCTION in the buffer of PLACE, at its point, its region active.
Signal when that buffer is gone."
  (let ((buffer (plist-get place :buffer))
        (region (plist-get place :region)))
    (unless (buffer-live-p buffer)
      (error "The buffer it was asked in is gone"))
    (with-current-buffer buffer
      (if region
          (progn (goto-char (cdr region))
                 (push-mark (car region) t t))
        (goto-char (plist-get place :point)))
      (funcall function))))

;;;; The journal of what was done to buffers

(defvar emacs-harness-journal nil
  "Live changes, newest first.  Pass a cast entry to `emacs-harness-live-undo'.")

(defun emacs-harness-live-call (name function)
  "Call FUNCTION, journaling as NAME what it does to the current buffer.
What it wrote there is lit for a while, to be seen."
  (let* ((buf (current-buffer)) pre from to
         (span (lambda (beg end _)
                 (setq from (min beg (or from beg)) to (max end (or to end))))))
    (undo-boundary)
    (setq pre buffer-undo-list)
    (add-hook 'after-change-functions span nil t)
    (unwind-protect (funcall function)
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (remove-hook 'after-change-functions span t)
          (when from (emacs-harness-follow-light from (min to (point-max))))
          (undo-boundary)
          (unless (or (eq buffer-undo-list t) (eq buffer-undo-list pre))
            (push (list 'cast buf pre buffer-undo-list name)
                  emacs-harness-journal)))))))

(defun emacs-harness--undo-prefix (list tail)
  "Return the entries of undo LIST that precede TAIL, or nil if TAIL is gone."
  (let (acc)
    (while (and list (not (eq list tail)))
      (push (car list) acc)
      (setq list (cdr list)))
    (and list (nreverse acc))))

(defun emacs-harness-live-undo (entry)
  "Undo the buffer effect recorded in the journal's cast ENTRY.
Robust against an undo history that has aged: when garbage collection
has truncated the recorded tail away but the buffer is untouched since
the cast, the cast's changes are still the head of the list and are
undone whole; a history rebuilt from scratch (a buffer revert) means
the effect is already gone, which is reported instead of erroring."
  (pcase-let ((`(cast ,buf ,pre ,post ,name) entry))
    (if (not (buffer-live-p buf))
        (message "◆ %s's buffer is gone — nothing left to undo there" name)
      (with-current-buffer buf
        (let ((entries (emacs-harness--undo-prefix buffer-undo-list pre)))
          (cond
           (entries                     ; the recorded tail is still in place
            (when (and (not (eq buffer-undo-list post))
                       (not (y-or-n-p
                             (format "Edits made after %s revert too — continue? "
                                     name))))
              (user-error "Not undone"))
            (primitive-undo (1+ (cl-count nil entries)) entries)
            (message "◆ undone: %s in %s" name (buffer-name)))
           ((eq buffer-undo-list post)  ; untouched since; older history GC'd
            (primitive-undo (1+ (cl-count nil buffer-undo-list))
                            buffer-undo-list)
            (message "◆ undone: %s in %s" name (buffer-name)))
           (t                           ; rebuilt from scratch — revert did it
            (message "◆ %s: %s's undo history was rebuilt (reverted?) — the \
effect is already gone; C-/ if not" name (buffer-name)))))))))

(provide 'emacs-harness-live)
;;; emacs-harness-live.el ends here
