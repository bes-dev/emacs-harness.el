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

(ert-deftest harness-menu-extension-and-stale-row ()
  (with-temp-buffer
    (let ((selected 1) called)
      (setq-local emacs-harness-ui-target (lambda () selected)
                  emacs-harness-ui-actions (lambda () '(("Default" . beginning-of-buffer))))
      (add-hook 'emacs-harness-ui-action-functions
                (lambda () (list (cons "Extension" (lambda () (interactive) (setq called t)))))
                nil t)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_ items &rest _)
                   (should (assoc "Default" items))
                   (should (assoc "Extension" items))
                   (setq selected 2)
                   "Extension")))
        (should-error (emacs-harness-ui-choose) :type 'user-error)
        (should-not called)))))

(ert-deftest harness-menu-direct-key-and-rebinding ()
  (with-temp-buffer
    (let ((map (make-sparse-keymap)) picked)
      (cl-letf (((symbol-function 'harness-test-register)
                 (lambda () (interactive) (setq picked last-command-event)))
                ((symbol-function 'read-char-choice) (lambda (_ keys &rest _)
                                                        (should (memq ?7 keys)) ?7))
                ((symbol-function 'completing-read)
                 (lambda (_ items &rest _)
                   (should (= (length items) 2))
                   (should (assoc "Move" items))
                   "Register")))
        (define-key map "j" #'forward-char)
        (define-key map "3" #'harness-test-register)
        (define-key map "7" #'harness-test-register)
        (emacs-harness-ui-prefix map "Test" '((forward-char . "Move")
                                               (harness-test-register . "Register")))
        (define-key map "j" nil)
        (define-key map "f" #'forward-char)
        (should (eq (lookup-key map "f") #'forward-char))
        (call-interactively (lookup-key map "?"))
        (should (= picked ?7))))))

(ert-deftest harness-table-menu-and-boundaries ()
  (harness-keys-with-chats
    (emacs-harness-sessions-mode)
    (should-not (assoc "Delete" (emacs-harness-ui-available)))
    (setq tabulated-list-entries '(("1" ["a" "2" "first"]) ("2" ["b" "3" "next"])))
    (tabulated-list-print)
    (goto-char (point-min))
    (execute-kbd-macro (kbd "C-n n <down>"))
    (should (equal "2" (tabulated-list-get-id)))
    (execute-kbd-macro (kbd "<up> p C-p"))
    (should (equal "1" (tabulated-list-get-id)))
    (should (assoc "Rename" (emacs-harness-ui-available)))))

(ert-deftest harness-first-draft-survives-saved-session-switch ()
  (harness-keys-with-chats
    (cl-letf (((symbol-function 'emacs-harness-acp-ensure) (lambda (&rest _) nil)))
      (setq emacs-harness-chat--agent (emacs-harness-acp-agent))
      (emacs-harness-chat--converse nil)
      (execute-kbd-macro "npq?")
      (emacs-harness-chat-attach a "private" '(:type "text" :text "note"))
      (emacs-harness-chat--converse "old")
      (should-not emacs-harness-chat--attached)
      (setf (emacs-harness-acp-session-id emacs-harness-chat--session) "old")
      (emacs-harness-chat--converse nil)
      (should (equal "npq?" (harness-keys-draft)))
      (should (equal "private" (caar emacs-harness-chat--attached))))))

(ert-deftest harness-session-list-ignores-late-results ()
  (harness-keys-with-chats
    (let (pending)
      (setq emacs-harness-chat--agent (emacs-harness-acp-agent)
            emacs-harness-chat--session (emacs-harness-acp-open emacs-harness-chat--agent default-directory))
      (with-current-buffer b
        (emacs-harness-sessions-mode)
        (setq emacs-harness-sessions--chat a)
        (cl-letf (((symbol-function 'emacs-harness-acp-list)
                   (lambda (_agent _dir receive) (push receive pending))))
          (emacs-harness-sessions--fetch)
          (emacs-harness-sessions--fetch)
          (funcall (car pending) '((:sessionId "recent" :title "new")) nil)
          (funcall (cadr pending) '((:sessionId "obsolete" :title "old")) nil)
          (should (equal (caar tabulated-list-entries) "recent")))))))

(ert-deftest harness-ui-latest-read-is-scoped-to-view ()
  (let ((view (generate-new-buffer " *async view*")) callbacks cancelled delivered)
    (cl-labels ((start (done) (push done callbacks) (lambda () (push done cancelled)))
                (receive (value) (push (cons (current-buffer) value) delivered)))
      (with-current-buffer view
        (emacs-harness-ui-read-latest #'start #'receive)
        (emacs-harness-ui-read-latest #'start #'receive))
      (funcall (cadr callbacks) 'late)
      (funcall (car callbacks) 'current)
      (funcall (car callbacks) 'duplicate)
      (should (equal delivered (list (cons view 'current))))
      (with-current-buffer view (emacs-harness-ui-read-latest #'start #'receive))
      (kill-buffer view)
      (funcall (car callbacks) 'dead)
      (should (= (length cancelled) 2))
      (should (= (length delivered) 1)))))

(provide 'emacs-harness-keyboard-tests)
;;; emacs-harness-keyboard-tests.el ends here
