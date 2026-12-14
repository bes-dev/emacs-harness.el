;;; emacs-harness-ui-tests.el --- Offline interaction contracts -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

(require 'ert)
(require 'emacs-harness-ui-demo "examples/emacs-harness-ui-demo")
(require 'emacs-harness-graph)

(ert-deftest harness-graph-bounds-cycles-and-wide-neighborhoods ()
  (let* ((edges (lambda (id reverse)
                  (if reverse '(0) (if (= id 0) (number-sequence 1 5000) '(0)))))
         (rows (emacs-harness-graph-rows 0 #'number-to-string edges '("Out" "In") 6)))
    (should (<= (length rows) 103))
    (should (= (cl-count nil rows :key #'car) 1))
    (should (string-match-p "↻" (aref (cadr (car (last rows))) 1)))))
(require 'emacs-harness-ui)

(ert-deftest emacs-harness-ui-prioritizes-actions ()
  (should (equal (emacs-harness-ui-line 13 "x stop" "too much text" "2/5")
                 "x stop · 2/5"))
  (dolist (width '(0 1 4 25 80))
    (should (<= (string-width (emacs-harness-ui-line width "Await 字" "queued"))
                width)))
  (should (equal "75%% · %%b" (emacs-harness-ui-format "75% · %b"))))

(ert-deftest emacs-harness-ui-meter-retains-content ()
  (should (equal (substring-no-properties (emacs-harness-ui-meter 3 5))
                 "[####----] 3/5"))
  (should-error (emacs-harness-ui-meter 1 0))
  (should-error (emacs-harness-ui-meter 6 5))
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) nil)))
    (should-not (get-text-property 0 'display (emacs-harness-ui-meter 1 2)))))

(ert-deftest emacs-harness-ui-explicit-navigation ()
  (with-temp-buffer
    (emacs-harness-ui-mode)
    (emacs-harness-ui--draw 0)
    (should (derived-mode-p 'special-mode))
    (should (button-at (point)))
    (emacs-harness-ui-next 2)
    (button-activate (button-at (point)))
    (should (equal emacs-harness-ui--expanded '(2)))
    (should (= (emacs-harness-ui--row) 2))
    (should (string-match-p "real text button" (buffer-string)))
    (emacs-harness-ui-next 100)
    (should (= 4 (emacs-harness-ui--row)))
    (emacs-harness-ui-previous)
    (should (= 3 (emacs-harness-ui--row)))
    (should-error (insert "oops") :type 'buffer-read-only)
    (should-not (buffer-modified-p))))

(ert-deftest emacs-harness-ui-burst-has-one-deadline ()
  (with-temp-buffer
    (let ((origin (current-buffer)) deadline delivered)
      (dotimes (i 50)
        (let ((sample i))
          (emacs-harness-ui-request-refresh
           (lambda () (push (cons sample (current-buffer)) delivered)) 30))
        (unless deadline (setq deadline emacs-harness-ui--pending))
        (should (eq deadline emacs-harness-ui--pending)))
      (cancel-timer deadline)
      (with-temp-buffer (funcall (timer--function deadline)))
      (should (equal delivered (list (cons 49 origin))))
      (should-not emacs-harness-ui--pending))))

(ert-deftest emacs-harness-ui-cancel-and-restart ()
  (with-temp-buffer
    (emacs-harness-ui-mode)
    (emacs-harness-ui--draw 1)
    (emacs-harness-ui-run)
    (let ((old emacs-harness-ui--run) (pos (point)))
      (funcall (timer--function old))
      (should emacs-harness-ui--pending)
      (emacs-harness-ui-stop)
      (should-not emacs-harness-ui--pending)
      (emacs-harness-ui-run)
      (funcall (timer--function old))
      (should (zerop emacs-harness-ui--count))
      (setq emacs-harness-ui--count 149)
      (funcall (timer--function emacs-harness-ui--run))
      (should (string-prefix-p "Done" emacs-harness-ui--status))
      (should (= pos (point)))
      (should-not emacs-harness-ui--run)
      (should-not emacs-harness-ui--pending))))

(ert-deftest emacs-harness-ui-cleanup ()
  (dolist (cleanup '(kill-buffer fundamental-mode))
    ;; Temporary buffers can suppress kill hooks.  Test a real view.
    (let ((view (generate-new-buffer " *ui lifecycle*")) timer pending)
      (unwind-protect
          (with-current-buffer view
            (emacs-harness-ui-mode)
            (emacs-harness-ui-run)
            (setq timer emacs-harness-ui--run)
            (funcall (timer--function timer))
            (setq pending emacs-harness-ui--pending)
            (funcall cleanup))
        (when (buffer-live-p view) (kill-buffer view)))
      (should-not (memq timer timer-list))
      (should-not (memq pending timer-list)))))

(ert-deftest emacs-harness-ui-window-life ()
  (save-window-excursion
    (delete-other-windows)
    (let ((origin (selected-window)) (pos (point)) (display-buffer-alist nil))
      (unwind-protect
          (progn
            (emacs-harness-ui-demo)
            (should (derived-mode-p 'emacs-harness-ui-mode))
            (should (eq (selected-window) (emacs-harness-ui-display (current-buffer))))
            (should (= 2 (length (window-list))))
            (emacs-harness-ui-quit)
            (should (eq (selected-window) origin))
            (should (= pos (point))))
        (when (get-buffer "*Harness UI lab*") (kill-buffer "*Harness UI lab*"))))))

(ert-deftest emacs-harness-ui-respects-display-rules ()
  (save-window-excursion
    (with-temp-buffer
      (let ((view (current-buffer)) (origin (selected-window))
            (display-buffer-alist '((".*" (display-buffer-same-window)))))
        (should (eq origin (emacs-harness-ui-display view)))
        (should (eq (window-buffer origin) view))))))

(ert-deftest emacs-harness-ui-chat-keeps-stop-in-narrow-window ()
  (require 'emacs-harness-chat)
  (with-temp-buffer
    (emacs-harness-chat-mode)
    (setq emacs-harness-chat--busy (current-time)
          emacs-harness-chat--title (make-string 500 ?x))
    (cl-letf (((symbol-function 'window-body-width) (lambda (&rest _) 32)))
      (let ((line (emacs-harness-chat--header)))
        (should (<= (string-width line) 31))
        (should (string-match-p "C-c C-k stop.*working" line))))
    (setq emacs-harness-chat--busy nil emacs-harness-chat--title "100% %b")
    (should (string-match-p "100%% %%b" (emacs-harness-chat--header)))))

(ert-deftest emacs-harness-ui-obsolete-refresh-cannot-consume-successor ()
  (with-temp-buffer
    (emacs-harness-ui-request-refresh #'ignore 30)
    (let ((old emacs-harness-ui--pending) ran)
      (emacs-harness-ui-cancel-refresh)
      (emacs-harness-ui-request-refresh (lambda () (setq ran t)) 30)
      (unwind-protect
          (progn
            (funcall (timer--function old))
            (should-not ran)
            (should emacs-harness-ui--pending))
        (emacs-harness-ui-cancel-refresh)))))

(ert-deftest harness-visible-refresh-waits-for-search-and-is-revocable ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (let ((isearch-mode t) rendered)
        (emacs-harness-ui-request-refresh (lambda () (push 'first rendered)) 0 t)
        (sleep-for .02)
        (let ((resume emacs-harness-ui--pending))
          (should (functionp resume))
          (should (memq resume (default-value 'post-command-hook)))
          (emacs-harness-ui-refresh-view (current-buffer) (lambda () (push 'latest rendered)))
          (should-not rendered)
          (setq isearch-mode nil)
          (funcall resume)
          (should (equal '(latest) rendered))
          (should-not (memq resume (default-value 'post-command-hook)))
          (funcall resume)
          (should (equal '(latest) rendered)))
        (setq isearch-mode t)
        (emacs-harness-ui-request-refresh #'ignore 0 t)
        (sleep-for .02)
        (let ((resume emacs-harness-ui--pending))
          (fundamental-mode)
          (should-not (memq resume (default-value 'post-command-hook))))))))

(provide 'emacs-harness-ui-tests)
;;; emacs-harness-ui-tests.el ends here
