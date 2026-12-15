;;; harness-review.el --- Inspect work that needs a decision -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Consumers expose current items, never commands inferred from display text.
;; The view requests descriptions only when visible or explicitly opened.
;;; Code:

(require 'cl-lib)
(require 'harness-events)

(cl-defstruct (harness-review-item (:constructor harness-review-item))
  "One reviewable object.  ID is stable within its owning buffer.
DETAIL is text or a lazy function.  VISIT navigates in the selected source."
  id kind title detail visit)

(defvar-local harness-review-functions nil
  "Local providers of current review items.  Providers must not perform I/O.")

(defvar harness-review-change-hook nil
  "Functions to schedule redisplay when a review source changes.")

(defun harness-review-changed ()
  "Invalidate review views without opening any window."
  (run-hooks 'harness-review-change-hook))

(defun harness-review-register (provider)
  "Register PROVIDER in the current buffer."
  (add-hook 'harness-review-functions provider nil t)
  (add-hook 'kill-buffer-hook #'harness-review-changed nil t)
  (add-hook 'change-major-mode-hook #'harness-review-changed nil t)
  (harness-review-changed))

(defun harness-review-items ()
  "Collect current items in the source buffer."
  (let (items)
    (run-hook-wrapped 'harness-review-functions
                      (lambda (fn)
                        (dolist (item (funcall fn)) (push item items))
                        nil))
    (when (and (eq (car-safe harness-latest) 'failed)
               (not (cl-find 'failure items :key #'harness-review-item-kind)))
      (push (harness-review-item
             :id 'failed :kind 'failure
             :title (or (cdr harness-latest) "Request failed")) items))
    (nreverse items)))

(defun harness-review-list ()
  "Return ((BUFFER ID) . ITEM) entries for active local providers."
  (let (entries)
    (dolist (buf (buffer-list))
      (when (or (buffer-local-value 'harness-review-functions buf)
                (eq (car-safe (buffer-local-value 'harness-latest buf)) 'failed))
        (with-current-buffer buf
          (dolist (item (harness-review-items))
            (push (cons (list buf (harness-review-item-id item)) item) entries)))))
    (nreverse entries)))

(defun harness-review-resolve (key)
  "Return the object under KEY, refusing stale rows and reused buffer names."
  (let ((buf (car key)))
    (or (and (buffer-live-p buf)
             (with-current-buffer buf
               (cl-find (cadr key) (harness-review-items)
                        :key #'harness-review-item-id :test #'equal)))
        (user-error "Review no longer available.  Refresh with g"))))

(defun harness-review-visit (key)
  "Visit the owner of KEY and run its local navigation action."
  (harness-review-resolve key)
  (pop-to-buffer-same-window (car key))
  (let ((visit (harness-review-item-visit (harness-review-resolve key))))
    (when visit (funcall visit))))

(provide 'harness-review)
;;; harness-review.el ends here
