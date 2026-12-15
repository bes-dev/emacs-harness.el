;;; harness-delivery.el --- Explicit outcomes for asynchronous submissions -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A receipt carries no prompt or credentials.  Returning from a transport
;; call does not establish that the agent completed a turn.

;;; Code:

(require 'cl-lib)

(cl-defstruct (harness-delivery (:constructor harness-delivery-create))
  "One attempted submission.  Observers are called only on settlement."
  (state 'pending) reason observers)

(defun harness-delivery-watch (receipt callback)
  "Notify CALLBACK once when RECEIPT settles, including synchronous failures."
  (if (eq (harness-delivery-state receipt) 'pending)
      (push callback (harness-delivery-observers receipt))
    (funcall callback receipt)))

(defun harness-delivery-finish (receipt state &optional reason)
  "Settle RECEIPT once with STATE and optional REASON.
STATE is done, failed, cancelled or unknown.  An interrupted transport
cannot tell us if the remote operation took effect."
  (unless (memq state '(done failed cancelled unknown)) (error "Invalid outcome"))
  (when (eq (harness-delivery-state receipt) 'pending)
    (let ((callbacks (harness-delivery-observers receipt)))
      (setf (harness-delivery-state receipt) state
            (harness-delivery-reason receipt) reason
            (harness-delivery-observers receipt) nil)
      (dolist (fn (reverse callbacks))
        (with-demoted-errors "Delivery observer: %S" (funcall fn receipt)))))
  receipt)

(provide 'harness-delivery)
;;; harness-delivery.el ends here
