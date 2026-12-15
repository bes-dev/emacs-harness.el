;;; harness-ui-tests.el --- Offline interaction contracts -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

(require 'ert)
(require 'harness-ui-demo (expand-file-name "examples/harness-ui-demo"))
(require 'harness-graph)

(ert-deftest harness-graph-bounds-cycles-and-wide-neighborhoods ()
  (let* ((edges (lambda (id reverse)
                  (if reverse '(0) (if (= id 0) (number-sequence 1 5000) '(0)))))
         (rows (harness-graph-rows 0 #'number-to-string edges '("Out" "In") 6)))
    (should (<= (length rows) 103))
    (should (= (cl-count nil rows :key #'car) 1))
    (should (string-match-p "↻" (aref (cadr (car (last rows))) 1)))))
(require 'harness-ui)

(ert-deftest harness-ui-prioritizes-actions ()
  (should (equal (harness-ui-line 13 "x stop" "too much text" "2/5")
                 "x stop · 2/5"))
  (dolist (width '(0 1 4 25 80))
    (should (<= (string-width (harness-ui-line width "Await 字" "queued"))
                width)))
  (should (equal "75%% · %%b" (harness-ui-format "75% · %b"))))

(ert-deftest harness-ui-meter-retains-content ()
  (should (equal (substring-no-properties (harness-ui-meter 3 5))
                 "[####----] 3/5"))
  (should-error (harness-ui-meter 1 0))
  (should-error (harness-ui-meter 6 5))
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) nil)))
    (should-not (get-text-property 0 'display (harness-ui-meter 1 2)))))

(ert-deftest harness-ui-explicit-navigation ()
  (with-temp-buffer
    (harness-ui-mode)
    (harness-ui--draw 0)
    (should (derived-mode-p 'special-mode))
    (should (button-at (point)))
    (harness-ui-next 2)
    (button-activate (button-at (point)))
    (should (equal harness-ui--expanded '(2)))
    (should (= (harness-ui--row) 2))
    (should (string-match-p "real text button" (buffer-string)))
    (harness-ui-next 100)
    (should (= 4 (harness-ui--row)))
    (harness-ui-previous)
    (should (= 3 (harness-ui--row)))
    (should-error (insert "oops") :type 'buffer-read-only)
    (should-not (buffer-modified-p))))

(ert-deftest harness-ui-burst-has-one-deadline ()
  (with-temp-buffer
    (let ((origin (current-buffer)) deadline delivered)
      (dotimes (i 50)
        (let ((sample i))
          (harness-ui-request-refresh
           (lambda () (push (cons sample (current-buffer)) delivered)) 30))
        (unless deadline (setq deadline harness-ui--pending))
        (should (eq deadline harness-ui--pending)))
      (cancel-timer deadline)
      (with-temp-buffer (funcall (timer--function deadline)))
      (should (equal delivered (list (cons 49 origin))))
      (should-not harness-ui--pending))))

(ert-deftest harness-ui-cancel-and-restart ()
  (with-temp-buffer
    (harness-ui-mode)
    (harness-ui--draw 1)
    (harness-ui-run)
    (let ((old harness-ui--run) (pos (point)))
      (funcall (timer--function old))
      (should harness-ui--pending)
      (harness-ui-stop)
      (should-not harness-ui--pending)
      (harness-ui-run)
      (funcall (timer--function old))
      (should (zerop harness-ui--count))
      (setq harness-ui--count 149)
      (funcall (timer--function harness-ui--run))
      (should (string-prefix-p "Done" harness-ui--status))
      (should (= pos (point)))
      (should-not harness-ui--run)
      (should-not harness-ui--pending))))

(ert-deftest harness-ui-cleanup ()
  (dolist (cleanup '(kill-buffer fundamental-mode))
    ;; Temporary buffers can suppress kill hooks.  Test a real view.
    (let ((view (generate-new-buffer " *ui lifecycle*")) timer pending)
      (unwind-protect
          (with-current-buffer view
            (harness-ui-mode)
            (harness-ui-run)
            (setq timer harness-ui--run)
            (funcall (timer--function timer))
            (setq pending harness-ui--pending)
            (funcall cleanup))
        (when (buffer-live-p view) (kill-buffer view)))
      (should-not (memq timer timer-list))
      (should-not (memq pending timer-list)))))

(ert-deftest harness-ui-window-life ()
  (save-window-excursion
    (delete-other-windows)
    (let ((origin (selected-window)) (pos (point)) (display-buffer-alist nil))
      (unwind-protect
          (progn
            (harness-ui-demo)
            (should (derived-mode-p 'harness-ui-mode))
            (should (eq (selected-window) (harness-ui-display (current-buffer))))
            (should (= 2 (length (window-list))))
            (harness-ui-quit)
            (should (eq (selected-window) origin))
            (should (= pos (point))))
        (when (get-buffer "*Harness UI lab*") (kill-buffer "*Harness UI lab*"))))))

(ert-deftest harness-ui-respects-display-rules ()
  (save-window-excursion
    (with-temp-buffer
      (let ((view (current-buffer)) (origin (selected-window))
            (display-buffer-alist '((".*" (display-buffer-same-window)))))
        (should (eq origin (harness-ui-display view)))
        (should (eq (window-buffer origin) view))))))

(ert-deftest harness-ui-chat-keeps-stop-in-narrow-window ()
  (require 'harness-chat)
  (with-temp-buffer
    (harness-chat-mode)
    (setq harness-chat--busy (current-time)
          harness-chat--title (make-string 500 ?x))
    (cl-letf (((symbol-function 'window-body-width) (lambda (&rest _) 32)))
      (let ((line (harness-chat--header)))
        (should (<= (string-width line) 31))
        (should (string-match-p "C-c C-k stop.*working" line))))
    (setq harness-chat--busy nil harness-chat--title "100% %b")
    (should (string-match-p "100%% %%b" (harness-chat--header)))))

(ert-deftest harness-ui-obsolete-refresh-cannot-consume-successor ()
  (with-temp-buffer
    (harness-ui-request-refresh #'ignore 30)
    (let ((old harness-ui--pending) ran)
      (harness-ui-cancel-refresh)
      (harness-ui-request-refresh (lambda () (setq ran t)) 30)
      (unwind-protect
          (progn
            (funcall (timer--function old))
            (should-not ran)
            (should harness-ui--pending))
        (harness-ui-cancel-refresh)))))

(ert-deftest harness-visible-refresh-waits-for-search-and-is-revocable ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (let ((isearch-mode t) rendered)
        (harness-ui-request-refresh (lambda () (push 'first rendered)) 0 t)
        (sleep-for .02)
        (let ((resume harness-ui--pending))
          (should (functionp resume))
          (should (memq resume (default-value 'post-command-hook)))
          (harness-ui-refresh-view (current-buffer) (lambda () (push 'latest rendered)))
          (should-not rendered)
          (setq isearch-mode nil)
          (funcall resume)
          (should (equal '(latest) rendered))
          (should-not (memq resume (default-value 'post-command-hook)))
          (funcall resume)
          (should (equal '(latest) rendered)))
        (setq isearch-mode t)
        (harness-ui-request-refresh #'ignore 0 t)
        (sleep-for .02)
        (let ((resume harness-ui--pending))
          (fundamental-mode)
          (should-not (memq resume (default-value 'post-command-hook))))))))

(provide 'harness-ui-tests)
;;; harness-ui-tests.el ends here
