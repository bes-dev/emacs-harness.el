;;; harness-workbench-review.el --- Review, try, apply or reject the pending change -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; The pending change as a diff.  It can be switched on in the running
;; session before it is committed, kept, or taken back.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'diff-mode)
(require 'harness-workbench-state)
(require 'harness-workbench-ledger)
(require 'harness-ui)

(defvar harness-workbench-diff--override-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map diff-mode-shared-map)
    (define-key map "?" #'harness-ui-choose)
    (define-key map (kbd "C-c ?") #'harness-ui-choose)
    (define-key map "n" #'diff-hunk-next)
    (define-key map "p" #'diff-hunk-prev)
    (define-key map "a" #'harness-workbench-apply)
    (define-key map "t" #'harness-workbench-try)
    (define-key map "r" #'harness-workbench-reject)
    (define-key map "q" #'quit-window)
    map)
  "Review keys; wins over `diff-mode-shared-map' in the read-only buffer.")

(harness-ui-list-keys harness-workbench-diff--override-map #'diff-hunk-next #'diff-hunk-prev)

(define-derived-mode harness-workbench-diff-mode diff-mode "harness-workbench-diff"
  "Review a pending change: try it, apply it or reject it."
  (setq-local header-line-format
              (harness-ui-bar
               '(("?" "actions" harness-ui-choose) ("n" "next" diff-hunk-next)
                 ("p" "previous" diff-hunk-prev) ("t" "try" harness-workbench-try) ("a" "apply" harness-workbench-apply)
                 ("r" "reject" harness-workbench-reject) ("q" "back" quit-window)))
              harness-ui-target (lambda () (list harness-workbench--state harness-workbench--request))
              harness-ui-actions
              (lambda ()
                (append '(("Next hunk" . diff-hunk-next)
                          ("Previous hunk" . diff-hunk-prev))
                        (when (eq harness-workbench--state 'reviewing)
                          '(("Try in this session" . harness-workbench-try)
                            ("Apply change" . harness-workbench-apply) ("Reject change" . harness-workbench-reject)))
                        '(("Close" . quit-window)))))
  (harness-review-register #'harness-workbench--review-items)
  (setq buffer-read-only t)
  (push (cons 'buffer-read-only harness-workbench-diff--override-map)
        minor-mode-overriding-map-alist))

(defun harness-workbench--review-items ()
  "Expose only an active, rendered review for the current configuration."
  (when (and (eq harness-workbench--state 'reviewing) harness-workbench--review-signature
             (eq (current-buffer) (get-buffer harness-workbench-diff-buffer)))
    (list (harness-review-item
           :id harness-workbench--review-signature :kind 'extension :title (or harness-workbench--request "Review pending")
           :detail (string-join harness-workbench--changed "\n")
           :visit (lambda () (goto-char (point-min)))))))

(defun harness-workbench--show-diff (&optional select)
  "Build a review off the command loop, opening it immediately with SELECT."
  (harness-workbench--stop-review)
  (setq harness-workbench--review-signature nil)
  (let* ((root (harness-workbench--root))
         (default-directory root)
         (base harness-workbench--pre)
         (files (copy-sequence harness-workbench--changed))
         (buf (get-buffer-create harness-workbench-diff-buffer)))
    (with-current-buffer buf
      (special-mode)
      (setq default-directory root)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Preparing review…  q back\n"))
      (harness-publish 'working "Preparing review"))
    (when select (pop-to-buffer buf))
    (cl-labels
        ((fresh ()
           (and (buffer-live-p buf) (eq harness-workbench--state 'reviewing)
                (equal base harness-workbench--pre) (equal files harness-workbench--changed)
                (equal root (harness-workbench--root))))
         (run (args callback)
           (let ((default-directory root))
             (setq harness-workbench--cancel-review
                   (harness-process
                    (append '("git" "diff" "--no-color" "--no-ext-diff" "--no-textconv")
                            args)
                    (lambda (status text)
                      (setq harness-workbench--cancel-review nil)
                      (when (fresh)
                        (if (zerop status)
                            (funcall callback text)
                          (with-current-buffer buf
                            (let ((inhibit-read-only t))
                              (erase-buffer)
                              (insert "Review failed. M-x harness-workbench-diff retries.\n" text))
                            (harness-publish 'failed "Cannot read diff"))))))))))
      (run (list "--relative" "--name-only" "-z" "HEAD" base)
           (lambda (names)
             (let ((mixed (cl-intersection files (split-string names "\0" t) :test #'equal)))
               (run (append (list "--relative" base "--") files)
                    (lambda (diff) (harness-workbench--render-review buf mixed diff)))))))))

(defun harness-workbench--render-review (buf mixed diff)
  "Present DIFF in BUF, noting previously edited files MIXED."
  (setq harness-workbench--review-signature (secure-hash 'sha256 (string-trim diff)))
  (with-current-buffer buf
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert
       (propertize (format "Request · %s\n" harness-workbench--request) 'face 'bold)
       (pcase harness-workbench--verdict
         (`(t . ,detail) (propertize (format "✓ %s\n" detail) 'face 'success))
         (`(nil . ,detail)
          (propertize (format "✗ validation FAILED: %s\n" detail)
                      'face 'error))
         (_ (propertize "· not validated\n" 'face 'shadow)))
       (if harness-workbench--cautions
           (propertize (format "⚠ could slow Emacs down: uses %s\n"
                               (mapconcat #'symbol-name harness-workbench--cautions ", "))
                       'face 'warning)
         "")
       (format "files: %s\n" (string-join harness-workbench--changed " · "))
       (if mixed
           (propertize (format "⚠ includes your earlier uncommitted edits: %s\n"
                               (string-join mixed " · "))
                       'face 'warning)
         "")
       (if harness-workbench--tried
           (propertize "● live in this session, not committed\n" 'face 'success)
         "")
       "\n" diff "\n"))
    (harness-workbench-diff-mode)
    (goto-char (point-min))
    (harness-publish 'review (or harness-workbench--request "Review pending")))
  (unless (get-buffer-window buf)
    (message "Workbench · ready for review · M-x harness-workbench-diff or M-x harness-next-attention")))

(defun harness-workbench--quit-diff ()
  "Dismiss the review window when it is showing."
  (when-let* ((window (get-buffer-window harness-workbench-diff-buffer)))
    (quit-window nil window)))

;;;###autoload
(defun harness-workbench-diff ()
  "Show (or re-show) the diff of the pending change set."
  (interactive)
  (harness-workbench--require-ready)               ; errors only while a turn is in flight
  (if (and (null harness-workbench--changed) (eq harness-workbench--state 'reviewing))
      (if harness-workbench-async-history
          (harness-workbench--detect-changes #'harness-workbench--present-diff)
        (harness-workbench--detect-changes)
        (harness-workbench--present-diff))
    (harness-workbench--present-diff)))

(defun harness-workbench--present-diff ()
  "Display the detected change set or end an empty review."
  (unless harness-workbench--changed
    (harness-workbench--set-state 'idle)
    (user-error "Workbench: no pending changes"))
  (harness-workbench--set-state 'reviewing)
  (harness-workbench--show-diff t))

(defun harness-workbench-try ()
  "Switch the pending extensions on in this session without committing them.
A change is judged by what Emacs becomes.  \\`a' then keeps it and
\\`r' takes it back, in the files and in the session."
  (interactive)
  (unless (eq harness-workbench--state 'reviewing)
    (user-error "Workbench: nothing under review (state: %s)" harness-workbench--state))
  (unless (car-safe harness-workbench--verdict)
    (user-error "Workbench: only a change that passed validation can be tried"))
  (when-let* ((other (cl-remove-if #'harness-workbench--extension-file-p
                                   (cl-remove-if-not (lambda (file) (string-suffix-p ".el" file))
                                                     harness-workbench--changed))))
    (user-error "Workbench: only managed extensions can be tried, and this also edits %s"
                (string-join other ", ")))
  (setq harness-workbench--tried (copy-sequence harness-workbench--changed))
  (harness-workbench--refresh harness-workbench--changed)
  (harness-workbench--show-diff)
  (message "Workbench · live in this session · a keeps it · r takes it back"))

(defun harness-workbench-apply ()
  "Commit the pending extension and make it live."
  (interactive)
  (unless (eq harness-workbench--state 'reviewing)
    (user-error "Workbench: nothing under review (state: %s)" harness-workbench--state))
  (unless (car-safe harness-workbench--verdict)
    (unless (yes-or-no-p
             (format "%s — apply anyway? "
                     (if harness-workbench--verdict
                         (format "Validation failed (%s)" (cdr harness-workbench--verdict))
                       "The change set was not validated")))
      (user-error "Workbench: not applied")))
  (let ((subject (format "workbench: %s" harness-workbench--request)))
    (harness-workbench--history
     'apply (list subject)
     (lambda (_sha)
       (push (cons 'extension (car (split-string subject "\n"))) harness-journal)
       (harness-workbench--applied)))))

(defun harness-workbench--applied ()
  "Refresh the live configuration after Git succeeds."
  (harness-workbench-ledger-record 'applied)
  (let ((files harness-workbench--changed)
        (extension harness-workbench--request)
        (caution (if harness-workbench--cautions
                     (format " · ⚠ uses %s, which can slow Emacs down"
                             (mapconcat #'symbol-name harness-workbench--cautions ", "))
                   "")))
    (harness-workbench--reset)
    (harness-workbench--quit-diff)
    (harness-workbench--conclude "Applied" (string-join files ", "))
    (harness-workbench--set-state 'idle)
    (harness-workbench--refresh files)
    (if (harness-workbench--confirm-p 'extension)
        ;; The agent's report documents what was added and how to use it.
        (when-let* ((chat (get-buffer harness-workbench-buffer))) (display-buffer chat))
      ;; In the frictionless flow the change is already live and the user is
      ;; looking at the editor, not at us: one line saying what happened and
      ;; how to take it back beats a window they did not ask for.
      (message "Workbench · %s · %s · M-x harness-workbench-undo takes it back%s"
               (truncate-string-to-width extension 60 nil nil "…")
               (string-join files " · ") caution))))

(defun harness-workbench-reject ()
  "Reject the pending change and restore the previous file contents.
What `harness-workbench-try' switched on is switched off again."
  (interactive)
  (unless (eq harness-workbench--state 'reviewing)
    (user-error "Workbench: nothing under review (state: %s)" harness-workbench--state))
  (harness-workbench--history
   'restore nil
   (lambda (_)
     (let ((tried (and harness-workbench--tried
                       (cl-union harness-workbench--tried harness-workbench--changed :test #'equal))))
       (harness-workbench-ledger-record 'rejected)
       (harness-workbench--reset)
       (harness-workbench--quit-diff)
       (harness-workbench--conclude "Rejected" "Configuration restored")
       (harness-workbench--set-state 'idle)
       (when tried (harness-workbench--refresh tried))
       (message "Workbench · change rejected — configuration restored")))))

(provide 'harness-workbench-review)
;;; harness-workbench-review.el ends here
