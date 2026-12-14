;;; emacs-harness-review.el --- Inspect work that needs a decision -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Consumers expose current items, never commands inferred from display text.
;; The view requests descriptions only when visible or explicitly opened.
;;; Code:

(require 'cl-lib)
(require 'emacs-harness-events)

(cl-defstruct (emacs-harness-review-item (:constructor emacs-harness-review-item))
  "One reviewable object.  ID is stable within its owning buffer.
DETAIL is text or a lazy function.  VISIT navigates in the selected source."
  id kind title detail visit)

(defvar-local emacs-harness-review-functions nil
  "Local providers of current review items.  Providers must not perform I/O.")

(defvar emacs-harness-review-change-hook nil
  "Functions to schedule redisplay when a review source changes.")

(defun emacs-harness-review-changed ()
  "Invalidate review views without opening any window."
  (run-hooks 'emacs-harness-review-change-hook))

(defun emacs-harness-review-register (provider)
  "Register PROVIDER in the current buffer."
  (add-hook 'emacs-harness-review-functions provider nil t)
  (add-hook 'kill-buffer-hook #'emacs-harness-review-changed nil t)
  (add-hook 'change-major-mode-hook #'emacs-harness-review-changed nil t)
  (emacs-harness-review-changed))

(defun emacs-harness-review-items ()
  "Collect current items in the source buffer."
  (let (items)
    (run-hook-wrapped 'emacs-harness-review-functions
                      (lambda (fn)
                        (dolist (item (funcall fn)) (push item items))
                        nil))
    (when (and (eq (car-safe emacs-harness-latest) 'failed)
               (not (cl-find 'failure items :key #'emacs-harness-review-item-kind)))
      (push (emacs-harness-review-item
             :id 'failed :kind 'failure
             :title (or (cdr emacs-harness-latest) "Request failed")) items))
    (nreverse items)))

(defun emacs-harness-review-list ()
  "Return ((BUFFER ID) . ITEM) entries for active local providers."
  (let (entries)
    (dolist (buf (buffer-list))
      (when (or (buffer-local-value 'emacs-harness-review-functions buf)
                (eq (car-safe (buffer-local-value 'emacs-harness-latest buf)) 'failed))
        (with-current-buffer buf
          (dolist (item (emacs-harness-review-items))
            (push (cons (list buf (emacs-harness-review-item-id item)) item) entries)))))
    (nreverse entries)))

(defun emacs-harness-review-resolve (key)
  "Return the object under KEY, refusing stale rows and reused buffer names."
  (let ((buf (car key)))
    (or (and (buffer-live-p buf)
             (with-current-buffer buf
               (cl-find (cadr key) (emacs-harness-review-items)
                        :key #'emacs-harness-review-item-id :test #'equal)))
        (user-error "Review no longer available.  Refresh with g"))))

(defun emacs-harness-review-visit (key)
  "Visit the owner of KEY and run its local navigation action."
  (emacs-harness-review-resolve key)
  (pop-to-buffer-same-window (car key))
  (let ((visit (emacs-harness-review-item-visit (emacs-harness-review-resolve key))))
    (when visit (funcall visit))))

(provide 'emacs-harness-review)
;;; emacs-harness-review.el ends here
