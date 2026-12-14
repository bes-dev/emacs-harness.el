;;; emacs-harness-delivery.el --- Explicit outcomes for asynchronous submissions -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; A receipt carries no prompt or credentials.  Returning from a transport
;; call does not establish that the agent completed a turn.

;;; Code:

(require 'cl-lib)

(cl-defstruct (emacs-harness-delivery (:constructor emacs-harness-delivery-create))
  "One attempted submission.  Observers are called only on settlement."
  (state 'pending) reason observers)

(defun emacs-harness-delivery-watch (receipt callback)
  "Notify CALLBACK once when RECEIPT settles, including synchronous failures."
  (if (eq (emacs-harness-delivery-state receipt) 'pending)
      (push callback (emacs-harness-delivery-observers receipt))
    (funcall callback receipt)))

(defun emacs-harness-delivery-finish (receipt state &optional reason)
  "Settle RECEIPT once with STATE and optional REASON.
STATE is done, failed, cancelled or unknown.  An interrupted transport
cannot tell us if the remote operation took effect."
  (unless (memq state '(done failed cancelled unknown)) (error "Invalid outcome"))
  (when (eq (emacs-harness-delivery-state receipt) 'pending)
    (let ((callbacks (emacs-harness-delivery-observers receipt)))
      (setf (emacs-harness-delivery-state receipt) state
            (emacs-harness-delivery-reason receipt) reason
            (emacs-harness-delivery-observers receipt) nil)
      (dolist (fn (reverse callbacks))
        (with-demoted-errors "Delivery observer: %S" (funcall fn receipt)))))
  receipt)

(provide 'emacs-harness-delivery)
;;; emacs-harness-delivery.el ends here
