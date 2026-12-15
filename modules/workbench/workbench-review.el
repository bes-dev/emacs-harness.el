;;; workbench-review.el --- Review, try, apply or reject the pending change -*- lexical-binding: t; -*-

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

;; The pending change as a diff.  It can be switched on in the running
;; session before it is committed, kept, or taken back.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'diff-mode)
(require 'workbench-state)
(require 'workbench-ledger)
(require 'emacs-harness-ui)

(defvar workbench-diff--override-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map diff-mode-shared-map)
    (define-key map "?" #'emacs-harness-ui-choose)
    (define-key map (kbd "C-c ?") #'emacs-harness-ui-choose)
    (define-key map "n" #'diff-hunk-next)
    (define-key map "p" #'diff-hunk-prev)
    (define-key map "a" #'workbench-apply)
    (define-key map "t" #'workbench-try)
    (define-key map "r" #'workbench-reject)
    (define-key map "q" #'quit-window)
    map)
  "Review keys; wins over `diff-mode-shared-map' in the read-only buffer.")

(emacs-harness-ui-list-keys workbench-diff--override-map #'diff-hunk-next #'diff-hunk-prev)

(define-derived-mode workbench-diff-mode diff-mode "workbench-diff"
  "Review a pending change: try it, apply it or reject it."
  (setq-local header-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose) ("n" "next" diff-hunk-next)
                 ("p" "previous" diff-hunk-prev) ("t" "try" workbench-try) ("a" "apply" workbench-apply)
                 ("r" "reject" workbench-reject) ("q" "back" quit-window)))
              emacs-harness-ui-target (lambda () (list workbench--state workbench--request))
              emacs-harness-ui-actions
              (lambda ()
                (append '(("Next hunk" . diff-hunk-next)
                          ("Previous hunk" . diff-hunk-prev))
                        (when (eq workbench--state 'reviewing)
                          '(("Try in this session" . workbench-try)
                            ("Apply change" . workbench-apply) ("Reject change" . workbench-reject)))
                        '(("Close" . quit-window)))))
  (emacs-harness-review-register #'workbench--review-items)
  (setq buffer-read-only t)
  (push (cons 'buffer-read-only workbench-diff--override-map)
        minor-mode-overriding-map-alist))

(defun workbench--review-items ()
  "Expose only an active, rendered review for the current configuration."
  (when (and (eq workbench--state 'reviewing) workbench--review-signature
             (eq (current-buffer) (get-buffer workbench-diff-buffer)))
    (list (emacs-harness-review-item
           :id workbench--review-signature :kind 'extension :title (or workbench--request "Review pending")
           :detail (string-join workbench--changed "\n")
           :visit (lambda () (goto-char (point-min)))))))

(defun workbench--show-diff (&optional select)
  "Build a review off the command loop, opening it immediately with SELECT."
  (workbench--stop-review)
  (setq workbench--review-signature nil)
  (let* ((root (workbench--root))
         (default-directory root)
         (base workbench--pre)
         (files (copy-sequence workbench--changed))
         (buf (get-buffer-create workbench-diff-buffer)))
    (with-current-buffer buf
      (special-mode)
      (setq default-directory root)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Preparing review…  q back\n"))
      (emacs-harness-publish 'working "Preparing review"))
    (when select (pop-to-buffer buf))
    (cl-labels
        ((fresh ()
           (and (buffer-live-p buf) (eq workbench--state 'reviewing)
                (equal base workbench--pre) (equal files workbench--changed)
                (equal root (workbench--root))))
         (run (args callback)
           (let ((default-directory root))
             (setq workbench--cancel-review
                   (emacs-harness-process
                    (append '("git" "diff" "--no-color" "--no-ext-diff" "--no-textconv")
                            args)
                    (lambda (status text)
                      (setq workbench--cancel-review nil)
                      (when (fresh)
                        (if (zerop status)
                            (funcall callback text)
                          (with-current-buffer buf
                            (let ((inhibit-read-only t))
                              (erase-buffer)
                              (insert "Review failed. M-x workbench-diff retries.\n" text))
                            (emacs-harness-publish 'failed "Cannot read diff"))))))))))
      (run (list "--relative" "--name-only" "-z" "HEAD" base)
           (lambda (names)
             (let ((mixed (cl-intersection files (split-string names "\0" t) :test #'equal)))
               (run (append (list "--relative" base "--") files)
                    (lambda (diff) (workbench--render-review buf mixed diff)))))))))

(defun workbench--render-review (buf mixed diff)
  "Present DIFF in BUF, noting previously edited files MIXED."
  (setq workbench--review-signature (secure-hash 'sha256 (string-trim diff)))
  (with-current-buffer buf
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert
       (propertize (format "Request · %s\n" workbench--request) 'face 'bold)
       (pcase workbench--verdict
         (`(t . ,detail) (propertize (format "✓ %s\n" detail) 'face 'success))
         (`(nil . ,detail)
          (propertize (format "✗ validation FAILED: %s\n" detail)
                      'face 'error))
         (_ (propertize "· not validated\n" 'face 'shadow)))
       (if workbench--cautions
           (propertize (format "⚠ could slow Emacs down: uses %s\n"
                               (mapconcat #'symbol-name workbench--cautions ", "))
                       'face 'warning)
         "")
       (format "files: %s\n" (string-join workbench--changed " · "))
       (if mixed
           (propertize (format "⚠ includes your earlier uncommitted edits: %s\n"
                               (string-join mixed " · "))
                       'face 'warning)
         "")
       (if workbench--tried
           (propertize "● live in this session, not committed\n" 'face 'success)
         "")
       "\n" diff "\n"))
    (workbench-diff-mode)
    (goto-char (point-min))
    (emacs-harness-publish 'review (or workbench--request "Review pending")))
  (unless (get-buffer-window buf)
    (message "Workbench · ready for review · M-x workbench-diff or M-x emacs-harness-next-attention")))

(defun workbench--quit-diff ()
  "Dismiss the review window when it is showing."
  (when-let* ((window (get-buffer-window workbench-diff-buffer)))
    (quit-window nil window)))

;;;###autoload
(defun workbench-diff ()
  "Show (or re-show) the diff of the pending change set."
  (interactive)
  (workbench--require-ready)               ; errors only while a turn is in flight
  (if (and (null workbench--changed) (eq workbench--state 'reviewing))
      (if workbench-async-history
          (workbench--detect-changes #'workbench--present-diff)
        (workbench--detect-changes)
        (workbench--present-diff))
    (workbench--present-diff)))

(defun workbench--present-diff ()
  "Display the detected change set or end an empty review."
  (unless workbench--changed
    (workbench--set-state 'idle)
    (user-error "Workbench: no pending changes"))
  (workbench--set-state 'reviewing)
  (workbench--show-diff t))

(defun workbench-try ()
  "Switch the pending extensions on in this session without committing them.
A change is judged by what Emacs becomes.  \\`a' then keeps it and
\\`r' takes it back, in the files and in the session."
  (interactive)
  (unless (eq workbench--state 'reviewing)
    (user-error "Workbench: nothing under review (state: %s)" workbench--state))
  (unless (car-safe workbench--verdict)
    (user-error "Workbench: only a change that passed validation can be tried"))
  (when-let* ((other (cl-remove-if #'workbench--extension-file-p
                                   (cl-remove-if-not (lambda (file) (string-suffix-p ".el" file))
                                                     workbench--changed))))
    (user-error "Workbench: only managed extensions can be tried, and this also edits %s"
                (string-join other ", ")))
  (setq workbench--tried (copy-sequence workbench--changed))
  (workbench--refresh workbench--changed)
  (workbench--show-diff)
  (message "Workbench · live in this session · a keeps it · r takes it back"))

(defun workbench-apply ()
  "Commit the pending extension and make it live."
  (interactive)
  (unless (eq workbench--state 'reviewing)
    (user-error "Workbench: nothing under review (state: %s)" workbench--state))
  (unless (car-safe workbench--verdict)
    (unless (yes-or-no-p
             (format "%s — apply anyway? "
                     (if workbench--verdict
                         (format "Validation failed (%s)" (cdr workbench--verdict))
                       "The change set was not validated")))
      (user-error "Workbench: not applied")))
  (let ((subject (format "workbench: %s" workbench--request)))
    (workbench--history
     'apply (list subject)
     (lambda (_sha)
       (push (cons 'extension (car (split-string subject "\n"))) emacs-harness-journal)
       (workbench--applied)))))

(defun workbench--applied ()
  "Refresh the live configuration after Git succeeds."
  (workbench-ledger-record 'applied)
  (let ((files workbench--changed)
        (extension workbench--request)
        (caution (if workbench--cautions
                     (format " · ⚠ uses %s, which can slow Emacs down"
                             (mapconcat #'symbol-name workbench--cautions ", "))
                   "")))
    (workbench--reset)
    (workbench--quit-diff)
    (workbench--conclude "Applied" (string-join files ", "))
    (workbench--set-state 'idle)
    (workbench--refresh files)
    (if (workbench--confirm-p 'extension)
        ;; The agent's report documents what was added and how to use it.
        (when-let* ((chat (get-buffer workbench-buffer))) (display-buffer chat))
      ;; In the frictionless flow the change is already live and the user is
      ;; looking at the editor, not at us: one line saying what happened and
      ;; how to take it back beats a window they did not ask for.
      (message "Workbench · %s · %s · M-x workbench-undo takes it back%s"
               (truncate-string-to-width extension 60 nil nil "…")
               (string-join files " · ") caution))))

(defun workbench-reject ()
  "Reject the pending change and restore the previous file contents.
What `workbench-try' switched on is switched off again."
  (interactive)
  (unless (eq workbench--state 'reviewing)
    (user-error "Workbench: nothing under review (state: %s)" workbench--state))
  (workbench--history
   'restore nil
   (lambda (_)
     (let ((tried (and workbench--tried
                       (cl-union workbench--tried workbench--changed :test #'equal))))
       (workbench-ledger-record 'rejected)
       (workbench--reset)
       (workbench--quit-diff)
       (workbench--conclude "Rejected" "Configuration restored")
       (workbench--set-state 'idle)
       (when tried (workbench--refresh tried))
       (message "Workbench · change rejected — configuration restored")))))

(provide 'workbench-review)
;;; workbench-review.el ends here
