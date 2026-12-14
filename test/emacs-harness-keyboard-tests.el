;;; emacs-harness-keyboard-tests.el --- Keyboard journeys -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

(require 'ert)
(require 'emacs-harness)
(require 'emacs-harness-chat)
(require 'emacs-harness-sessions)

(defmacro harness-keys-with-chats (&rest body)
  "Run BODY with independent chats A and B in disposable windows."
  (declare (indent 0))
  `(save-window-excursion
     (let ((emacs-harness-activity-hook nil)
           (emacs-harness-chat-activity-function #'ignore)
           (a (generate-new-buffer " *Alpha*"))
           (b (generate-new-buffer " *Beta*")))
       (unwind-protect
           (progn
             (delete-other-windows)
             (dolist (buf (list a b))
               (with-current-buffer buf
                 (emacs-harness-chat-mode)
                 (setq emacs-harness-chat--directory default-directory)
                 (emacs-harness-chat--clear)))
             (switch-to-buffer a)
             ,@body)
         (dolist (buf (list a b))
           (when (buffer-live-p buf) (kill-buffer buf)))))))

(defun harness-keys-draft ()
  "Read what is typed in the current chat."
  (buffer-substring-no-properties emacs-harness-chat--input (point-max)))

(ert-deftest harness-keys-stream-undo-redo ()
  (harness-keys-with-chats
    (execute-kbd-macro "\u0410")
    (undo-boundary)
    (emacs-harness-chat--on-text "Reply **with accents**\n")
    (emacs-harness-chat--on-tool '(:toolCallId "x" :title "Tests"))
    (emacs-harness-chat--on-tool-update
     '(:toolCallId "x" :status "failed"
       :content [(:type "content" :content (:type "text" :text "Check line 4"))]))
    (execute-kbd-macro "\u0411")
    (undo-boundary)
    (let ((out (buffer-substring-no-properties (point-min) emacs-harness-chat--input)))
      (should (equal (harness-keys-draft) "\u0410\u0411"))
      (undo-only 2)
      (should (equal (harness-keys-draft) ""))
      (should (equal out (buffer-substring-no-properties (point-min) emacs-harness-chat--input)))
      (undo-boundary)
      (undo-redo 1)
      (should (equal (harness-keys-draft) "\u0410\u0411")))))

(ert-deftest harness-keys-read-link-return-draft ()
  (harness-keys-with-chats
    (emacs-harness-chat--on-user "Explain")
    (emacs-harness-chat--on-text "See https://example.org/a and https://example.org/b\n")
    (execute-kbd-macro "npqrx?123")
    (execute-kbd-macro (kbd "C-b C-c C-j"))
    (should (looking-at "See"))
    (execute-kbd-macro (kbd "p"))
    (should (looking-at "Explain"))
    (execute-kbd-macro (kbd "n TAB"))
    (should (button-at (point)))
    (let (url)
      (cl-letf (((symbol-function 'browse-url) (lambda (target &rest _) (setq url target))))
        (execute-kbd-macro (kbd "RET")))
      (should (string-prefix-p "https://example.org/a" url)))
    (execute-kbd-macro (kbd "C-c C-j"))
    (should (= (point) (1- (point-max))))
    (execute-kbd-macro (kbd "M-p M-n"))
    (should (equal (harness-keys-draft) "npqrx?123"))
    (execute-kbd-macro (kbd "C-c C-j RET"))
    (should (equal (harness-keys-draft) "npqrx?123"))))

(ert-deftest harness-keys-acp-slice-preserves-barriers ()
  (let* ((agent (emacs-harness-acp-agent))
         (events nil)
         (session (emacs-harness-acp-open
                   agent default-directory
                   :on-text (lambda (s) (push s events))
                   :on-tool (lambda (_) (push 'tool events)))))
    (push (cons "s" session) (emacs-harness-acp-agent-sessions agent))
    (dolist (chunk '("first" "second" nil "last"))
      (let ((line (concat
                   (json-serialize
                    (list :method "session/update" :params
                          (list :sessionId "s" :update
                                (if chunk
                                    (list :sessionUpdate "agent_message_chunk"
                                          :content (list :type "text" :text chunk))
                                  '(:sessionUpdate "tool_call"))))) "\n")))
        (emacs-harness-acp--enqueue agent (substring line 0 7))
        (emacs-harness-acp--enqueue agent (substring line 7))))
    (should-not events)
    (with-timeout (2 (ert-fail "Input stuck"))
      (while (emacs-harness-acp-agent-pump agent) (accept-process-output nil .01)))
    (should (equal (nreverse events) '("firstsecond" tool "last")))))

(ert-deftest harness-keys-hidden-draft-per-session ()
  (harness-keys-with-chats
    (cl-letf (((symbol-function 'emacs-harness-acp-ensure)
               (lambda (_session _callback) nil)))
      (setq emacs-harness-chat--agent (emacs-harness-acp-agent)
            emacs-harness-chat--session
            (emacs-harness-acp-open (emacs-harness-acp-agent) default-directory))
      (setf (emacs-harness-acp-session-id emacs-harness-chat--session) "before")
      (execute-kbd-macro "unfinished")
      (emacs-harness-chat-attach a "A" '(:type "text" :text "A"))
      (emacs-harness-chat--converse nil)
      (should (string-empty-p (harness-keys-draft)))
      (should-not emacs-harness-chat--attached)
      (emacs-harness-chat--converse "before")
      (should (equal "unfinished" (harness-keys-draft)))
      (should (equal "A" (caar emacs-harness-chat--attached))))))

(ert-deftest harness-keys-action-picker-preserves-text ()
  (harness-keys-with-chats
    (emacs-harness-chat--on-user "earlier")
    (execute-kbd-macro "draft")
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt entries &rest _)
                 (should (assoc "Read latest message" entries))
                 (should-not (assoc "Stop turn" entries))
                 "Read latest message")))
      (execute-kbd-macro (kbd "C-c ?")))
    (should (looking-at "earlier"))
    (execute-kbd-macro (kbd "RET"))
    (should (equal "draft" (harness-keys-draft)))))

(ert-deftest harness-keys-long-stream-stays-in-reading-mode ()
  (harness-keys-with-chats
    (emacs-harness-chat--on-user "Start")
    (execute-kbd-macro "draft")
    (execute-kbd-macro (kbd "C-c C-j"))
    (let ((pos (point)))
      (dotimes (i 80)
        (emacs-harness-chat--on-text (format "Item %d **complete**\n" i)))
      (should (= (point) pos))
      (should (looking-at "Start"))
      (should (equal "draft" (harness-keys-draft))))))

(provide 'emacs-harness-keyboard-tests)
;;; emacs-harness-keyboard-tests.el ends here
