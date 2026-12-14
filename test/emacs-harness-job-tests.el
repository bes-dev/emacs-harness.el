;;; emacs-harness-job-tests.el --- Isolated workers and durable data -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

(require 'ert)
(require 'emacs-harness)
(require 'emacs-harness-tools)

(ert-deftest harness-jobs-heavy-lisp-does-not-own-the-ui ()
  (let ((beats 0) answer failure done)
    (let ((timer (run-at-time 0 .01 (lambda () (cl-incf beats)))))
      (unwind-protect
          (progn
            (emacs-harness-job
             "emacs-harness-tools" 'emacs-harness-tools--compute
             "(let ((until (+ (float-time) 0.2))) (while (< (float-time) until) (sqrt 7)) 42)"
             (lambda (value why) (setq answer value failure why done t)))
            (should-not done)
            (with-timeout (6 (ert-fail "No worker response"))
              (while (not done) (accept-process-output nil .01)))
            (should-not failure)
            (should (equal "=> 42" answer))
            (should (> beats 4)))
        (cancel-timer timer)))))

(ert-deftest harness-jobs-store-latest-wins ()
  (let* ((tmp (make-temp-file "harness-store" t))
         (file (expand-file-name "state" tmp))
         (data (list "Журнал\n42" (make-string 70000 ?я))) delivered)
    (unwind-protect
        (progn
          (dotimes (index 15) (emacs-harness-store-write file (list index)))
          (emacs-harness-store-write file data)
          (emacs-harness-store-read file (lambda (result _err) (setq delivered result)))
          (should (equal delivered data))
          (emacs-harness-store-flush)
          (should (equal data (emacs-harness-jobs--read file)))
          (should (zerop (logand #o077 (file-modes file))))
          (should-not (emacs-harness-store-pending-p file)))
      (delete-directory tmp t))))

(ert-deftest harness-jobs-cancel-isolated-tool ()
  (let* ((session (emacs-harness-acp-open (emacs-harness-acp-agent) default-directory))
         (emacs-harness-acp-tool-session session)
         (tool (car (emacs-harness-select-tools "eval")))
         replied)
    (setf (emacs-harness-acp-session-turn session) (list 'active))
    (cl-letf (((symbol-function 'emacs-harness-live-when-free) #'funcall))
      (funcall (plist-get tool :call) '(:isolated t :code "(sleep-for 3)")
               (lambda (&rest _) (setq replied t))))
    (should (emacs-harness-acp-session-jobs session))
    (emacs-harness-acp-cancel session)
    (should-not (emacs-harness-acp-session-jobs session))
    (should-not replied)))

(ert-deftest harness-jobs-observer-errors-are-local ()
  (with-temp-buffer
    (let* (seen
           (emacs-harness-activity-hook
            (list (lambda (&rest _) (error "bad view"))
                  (lambda (state &rest _) (setq seen state)))))
      (emacs-harness-publish 'working "phase")
      (should (eq seen 'working))
      (emacs-harness-forget)
      (should-not emacs-harness-latest))))

(provide 'emacs-harness-job-tests)
;;; emacs-harness-job-tests.el ends here
