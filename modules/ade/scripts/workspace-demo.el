;;; workspace-demo.el --- Synthetic keyboard lab -*- lexical-binding: t; no-byte-compile: t; -*-
;; SPDX-License-Identifier: MIT
(unless (getenv "LAB_RUN") (error "Launch through workspace-demo.py"))
(require 'harness-ade)
(require 'harness-chat)
(setq harness-ade-state-file nil)
(global-set-key (kbd "C-c a") harness-ade-map)
(advice-add 'harness-chat-command :override
            (lambda () (list (getenv "LAB_PYTHON") (getenv "LAB_SCRIPT") "--peer" "Docs")))
(defun harness-demo-start ()
  (let ((source (get-buffer-create "*Keyboard lab*")))
    (switch-to-buffer source)
    (insert "LOCAL LAB     4 fixtures · no model · disposable files\n\n"
            "C-c a b    Open or focus the workspace\n"
            "C-c a a    Visit the oldest waiting conversation\n"
            "C-c C-y    Answer the API question (try parser)\n"
            "C-c C-f    Visit a linked file\n"
            "C-c a k    Search messages and projects\n"
            "C-c a 1-4  Jump directly to a conversation\n"
            "m / G      Mark chats / see group feed in the sidebar\n"
            "r          Quote in the sender's chat. RET sends to the local fixture.\n"
            "C-x C-c    End this disposable Emacs session\n")
    (goto-char (point-min))
    (special-mode)
    (dolist (item '(("Billing" "API" "Find the rounding error")
                    ("Billing" "Tests" "Run regression tests")
                    ("Handbook" "Docs" "Check the upgrade instructions")
                    ("Handbook" "Build" "Build the handbook")))
      (let ((chat (harness-chat-open
                   (expand-file-name (car item) (getenv "LAB_RUN"))
                   :name (format "*%s*" (cadr item)) :tools nil
                   :command (list (getenv "LAB_PYTHON") (getenv "LAB_SCRIPT")
                                  "--peer" (cadr item)))))
        (harness-ade--manage chat)
        (harness-chat-submit chat (nth 2 item))))
    (harness-ade)))
(run-at-time 0.3 nil #'harness-demo-start)

(defun harness-demo-check ()
  "Verify four live fixtures from inside the isolated display."
  (condition-case err
      (progn
        (unless (and (eq (buffer-local-value 'harness-ade--state
                                             (get-buffer "*API*")) 'waiting)
                     (eq (buffer-local-value 'harness-ade--state
                                             (get-buffer "*Build*")) 'failed)
                     (eq (buffer-local-value 'harness-ade--state
                                             (get-buffer "*Docs*")) 'done))
          (error "Fixtures not ready"))
        (when (derived-mode-p 'harness-ade-sidebar-mode) (execute-kbd-macro "q"))
        (execute-kbd-macro (kbd "C-c a v"))
        (cl-assert (string-search "Question" (buffer-string)))
        (cl-assert (string-search "Failure" (buffer-string)))
        (execute-kbd-macro (kbd "RET"))
        (cl-assert (equal (buffer-name) "*API*"))
        (execute-kbd-macro (kbd "C-c a 1"))
        (cl-assert (derived-mode-p 'harness-chat-mode))
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "parser"))
                  ((symbol-function 'harness-live-when-free) #'funcall))
          (execute-kbd-macro (kbd "C-c C-y")))
        (with-current-buffer "*API*"
          (with-timeout (3 (error "No reply"))
            (while harness-chat--busy (accept-process-output nil .01)))
          (cl-assert (string-match-p "Scope: parser" harness-chat--reply)))
        (execute-kbd-macro (kbd "C-c C-f"))
        (cl-assert (equal (buffer-name) "price.py"))
        (cl-assert (= (line-number-at-pos) 3))
        (execute-kbd-macro (kbd "C-c a 2"))
        (execute-kbd-macro "qnp123")
        (execute-kbd-macro (kbd "C-c C-k"))
        (with-current-buffer "*Tests*"
          (with-timeout (3 (error "No cancellation"))
            (while harness-chat--busy (accept-process-output nil .01)))
          (cl-assert (equal (harness-chat-input-text) "qnp123")))
        (execute-kbd-macro (kbd "C-c a 3 C-c C-j r"))
        (cl-assert (string-match-p "> The migration guide" (buffer-string)))
        (execute-kbd-macro (kbd "C-c a t"))
        (cl-assert (and (derived-mode-p 'harness-ade-room-mode) buffer-read-only))
        (cl-assert (string-search "migration guide" (buffer-string)))
        (execute-kbd-macro "w")
        (cl-assert (derived-mode-p 'harness-ade-compose-mode))
        (execute-kbd-macro "@1 Unsent")
        (execute-kbd-macro (kbd "C-c C-k w"))
        (cl-assert (equal (buffer-string) "@1 Unsent"))
        (with-temp-file (getenv "LAB_RESULT")
          (prin1 (list :ok t :backend window-system :width (frame-width)) (current-buffer)))
        (kill-emacs 0))
    (error
     (with-temp-file (getenv "LAB_RESULT") (prin1 err (current-buffer)))
     (kill-emacs 1))))

(when (getenv "LAB_RESULT")
  (run-at-time 3 nil #'harness-demo-check))
