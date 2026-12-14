;;; coauthor-tests.el --- Tests for coauthor -*- lexical-binding: t; -*-

;;; Commentary:

;; The agent is replaced by a list of the prompts it was sent; a test
;; answers them by hand.

;;; Code:

(require 'ert)
(require 'coauthor)

(defvar coauthor-test-prompts nil
  "The prompts sent to the agent, newest first.")

(defmacro coauthor-test-with-doc (text &rest body)
  "Run BODY in a document holding TEXT, shown in a window, with a fake agent."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "coauthor-test" t))
          (coauthor-directory (expand-file-name "state/" dir))
          (coauthor-test-prompts nil))
     (cl-letf (((symbol-function 'emacs-harness-acp-prompt)
                (lambda (_session text) (push text coauthor-test-prompts)))
               ((symbol-function 'emacs-harness-acp-cancel) #'ignore))
       (unwind-protect
           (with-current-buffer (find-file-noselect (expand-file-name "essay.md" dir))
             (insert ,text)
             (delete-other-windows)
             (switch-to-buffer (current-buffer))
             (coauthor-mode 1)
             ,@body)
         (emacs-harness-store-flush)
         (delete-directory dir t)))))

(defun coauthor-test-answer (text)
  "Finish the turn going on in this document with the answer TEXT."
  (setq emacs-harness-text text)
  (emacs-harness--finish t))

(defun coauthor-test-write (text how)
  "Write TEXT in the field of the margin and end it with the command HOW."
  (save-current-buffer
    (set-buffer (coauthor-margin-buffer))
    (should (coauthor-margin-in-field-p))
    (insert text)
    (funcall how)))

(defun coauthor-test-margin ()
  "Return what the margin of this document shows."
  (coauthor-margin-show)
  (with-current-buffer (coauthor-margin-buffer)
    (buffer-substring-no-properties (point-min) (point-max))))

(defun coauthor-test-tool (name &rest args)
  "Call the tool NAME of the co-author with ARGS; return what it answers."
  (let ((tool (seq-find (lambda (tool) (equal (plist-get tool :name) name))
                        (coauthor-agent--tools (current-buffer))))
        answer failure)
    (funcall (plist-get tool :call) args
             (lambda (text &optional err) (setq answer text failure err)))
    (with-timeout (2 (error "Tool timed out"))
      (while (not answer) (accept-process-output nil .01)))
    (when failure (error "%s" answer))
    answer))

(ert-deftest coauthor-test-empty-page-to-skeleton ()
  (coauthor-test-with-doc ""
    (should (string-match-p "The page is empty" (coauthor-test-margin)))
    (should (equal (coauthor-margin--here) "tell what the essay is about"))
    (coauthor)
    (set-buffer (coauthor-notes-doc))
    (should (string-match-p "New note · about your essay" (coauthor-test-margin)))
    (coauthor-test-write "About margins." #'coauthor-send)
    (should (string-match-p "the page is still empty" (car coauthor-test-prompts)))
    ;; What was sent is a note, open, and the field under it is empty again.
    (should (string-match-p "Note 1 of 1 · the whole draft\n\nYou\nAbout margins."
                            (coauthor-test-margin)))
    (should (equal (with-current-buffer (coauthor-margin-buffer)
                     (coauthor-margin-field))
                   ""))
    (coauthor-test-answer "1. From a failure\n2. From a scene")
    (should (string-match-p "2. From a scene" (coauthor-test-margin)))
    ;; A digit picks a way; the skeleton comes as an edit to accept.
    (let ((last-command-event ?2)) (coauthor-pick))
    (should (string-suffix-p "\n\n2" (car coauthor-test-prompts)))
    (coauthor-test-tool "suggest" :replacement "# Margins\n\n## One\n")
    (coauthor-test-answer "A skeleton.")
    (should (equal (buffer-string) ""))
    (coauthor-accept)
    (should (equal (buffer-string) "# Margins\n\n## One\n"))))

(ert-deftest coauthor-test-own-note-then-ask ()
  (coauthor-test-with-doc "One.\n\nTwo is here.\n"
    (goto-char (point-min))
    (should (equal (coauthor-margin--here) "say about this paragraph, or keep a note"))
    (coauthor)
    (set-buffer (coauthor-notes-doc))
    (coauthor-test-write "Needs an example." #'coauthor-keep)
    ;; A note of your own asks nobody, and you are back in the text.
    (should-not coauthor-test-prompts)
    (should (eq (current-buffer) (window-buffer (selected-window))))
    (let ((note (car coauthor-notes)))
      (should (equal (coauthor-notes-range note) '(1 . 5)))
      (should (equal (coauthor-margin--here) "open note 1"))
      ;; The margin lists it; the cursor in the text does not open it.
      (should (string-match-p "▸ 1  “One.”\n +You: Needs an example."
                              (coauthor-test-margin)))
      ;; On the note the key opens it; a reply sent asks the co-author.
      (coauthor)
      (set-buffer (coauthor-notes-doc))
      (should (eq (window-buffer (selected-window)) (coauthor-margin-buffer)))
      (should (string-match-p "Note 1 of 1 · “One.”" (coauthor-test-margin)))
      (with-current-buffer (coauthor-margin-buffer)
        (should-not (coauthor-margin-in-field-p)))
      (coauthor-reply)
      (coauthor-test-write "Which one?" #'coauthor-send)
      (should (string-match-p "this passage:\n“One\\.”\n\nWhich one\\?"
                              (car coauthor-test-prompts)))
      (should (string-match-p "answering about “One.”" (emacs-harness-status)))
      ;; What you are writing stays when the answer comes.
      (coauthor-reply)
      (with-current-buffer (coauthor-margin-buffer) (insert "And"))
      (coauthor-test-tool "suggest" :replacement "One, as in 1.")
      (coauthor-test-answer "Take the first.")
      (should (equal (cdr (car (last (plist-get note :messages)))) "Take the first."))
      (should (string-match-p "Take the first\\.\n\n✎ One\\. → One, as in 1\\."
                              (coauthor-test-margin)))
      (with-current-buffer (coauthor-margin-buffer)
        (should (equal (coauthor-margin-field) "And"))
        (should (coauthor-margin-in-field-p)))
      (coauthor-accept)
      (should (string-prefix-p "One, as in 1.\n" (buffer-string)))
      ;; A note with a discussion stays until you say it is done; the
      ;; way back is to the list, then to the text.
      (should (memq note (coauthor-notes-open)))
      (with-current-buffer (coauthor-margin-buffer) (coauthor-back))
      (should-not coauthor-margin-view)
      (coauthor-done)
      (should-not (coauthor-notes-open)))))

(ert-deftest coauthor-test-notes-survive-a-restart ()
  (coauthor-test-with-doc "One.\n\nTwo is here.\n"
    (coauthor-notes-add 7 10 "You" "Hm")
    (coauthor-notes-changed)
    (goto-char (point-min))
    (insert "Zero. ")
    (setq coauthor-notes nil)
    (coauthor-notes-load)
    (pcase-let ((`(,beg . ,end) (coauthor-notes-range (car coauthor-notes))))
      (should (equal (buffer-substring beg end) "Two")))))

(ert-deftest coauthor-test-proofread-shows-fixes-in-the-text ()
  (coauthor-test-with-doc "They was simple tools.\n\nIt work.\n"
    (coauthor-proofread)
    (should (string-match-p "proofreading" (emacs-harness-status)))
    (coauthor-test-answer
     "Done.\n{\"candidates\":[{\"original\":\"They was\",\"fixed\":\
\"They were\",\"kind\":\"grammar\"},{\"original\":\"nowhere\",\"fixed\":\"x\"},\
{\"original\":\"was simple\",\"fixed\":\"was simpler\",\"kind\":\"typo\"}]}")
    (should (= (length (coauthor-notes-open)) 2))
    (should (string-match-p "Proofread: 2 to look at" (coauthor-test-margin)))
    (should (string-match-p "“was” · new\n +Coauthor: Grammar\n +✎ was → were"
                            (coauthor-test-margin)))
    ;; Only the word that changes is struck out.
    (let ((mark (seq-find (lambda (ov)
                            (equal (overlay-get ov 'after-string) "were"))
                          coauthor-text--marks)))
      (should (equal (buffer-substring (overlay-start mark) (overlay-end mark)) "was"))
      (should (equal (substring-no-properties (overlay-get mark 'after-string)) "were")))
    ;; Fixes that were found sharing a word do not undo each other.
    (coauthor-accept-fixes)
    (should (string-prefix-p "They were simpler tools." (buffer-string)))
    (should-not (coauthor-notes-open))))

(ert-deftest coauthor-test-typing-never-prompts ()
  (coauthor-test-with-doc ""
    (setq coauthor-notes-meta '(:read-along t :materials nil))
    (coauthor-notes-changed)
    (coauthor-mode -1)
    (coauthor-restore)
    (should-not (plist-get coauthor-notes-meta :read-along))
    (insert (make-string 120 ?a) ".\n\n")
    (insert "More.")
    (save-buffer)
    (should-not coauthor-test-prompts)
    (should-not emacs-harness--clock)
    (should-not emacs-harness-session)))

(ert-deftest coauthor-test-document-can-deny-materials ()
  (coauthor-test-with-doc "Draft."
    (setq-local coauthor-agent-allow-materials nil)
    (write-region "Private" nil "private.md")
    (coauthor-agent-discuss (coauthor-notes-add 1 6 "You" "Ask") "Ask")
    (should (string-search "Draft." (coauthor-test-tool "read_draft")))
    (should-error (coauthor-test-tool "materials"))
    (should-error (coauthor-test-tool "materials" :source "1/private.md"))
    (coauthor-test-answer "Done")))

(ert-deftest coauthor-test-materials-once ()
  (coauthor-test-with-doc "First line.\nSecond line.\n\nNext."
    (write-region "A source." nil "n.md")
    (goto-char 2)
    (coauthor-check-materials)
    (should (string-suffix-p "First line.\nSecond line." (car coauthor-test-prompts)))
    (should (equal "1/n.md" (coauthor-test-tool "materials")))
    (should (equal "A source." (coauthor-test-tool "materials" :source "1/n.md")))
    (should-error (coauthor-test-tool "materials" :source "../other"))
    (should-error (coauthor-test-tool "read_draft"))
    (coauthor-test-answer "See n.md")
    (should (equal (coauthor-notes-range (car coauthor-notes)) '(1 . 25)))
    (goto-char (point-max))
    (insert "\n\nSomething else.")
    (should (= (length coauthor-test-prompts) 1))
    (coauthor-check-materials)
    (coauthor-test-answer "NONE")
    (should (string-match-p "nothing to add" (coauthor-test-margin)))
    (should-not emacs-harness--clock)))

(ert-deftest coauthor-test-stream-and-queue ()
  (coauthor-test-with-doc "Draft."
    (coauthor-notes-add nil nil "You" "PERSONAL")
    (let ((note (coauthor-notes-add 1 6 "You" "Ask")))
      (coauthor--show 'note 'top note)
      (coauthor-agent-discuss note "Ask")
      (coauthor-proofread)
      (should (= 1 (length coauthor-test-prompts)))
      (should (string-match-p "1 queued" (emacs-harness-status)))
      (goto-char (point-max))
      (insert "New text")
      (should (equal "⟦cursor⟧Draft." (coauthor-test-tool "read_draft")))
      (emacs-harness-acp--update emacs-harness-session
                            '(:sessionUpdate "tool_call" :toolCallId "1" :name "read_draft"))
      (should (string-match-p "read_draft" (emacs-harness-status)))
      (emacs-harness-acp--update emacs-harness-session
                            '(:sessionUpdate "tool_call_update" :toolCallId "1" :status "completed"))
      (should (string-match-p "completed" (string-join emacs-harness-activity)))
      (coauthor-reply)
      (with-current-buffer (coauthor-margin-buffer) (insert "Keep this"))
      (emacs-harness-acp--fire emacs-harness-session :on-text "Partial answer")
      (run-hooks 'emacs-harness-progress-hook)
      (should (string-match-p "Partial answer" (coauthor-test-margin)))
      (with-current-buffer (coauthor-margin-buffer)
        (should (equal (coauthor-margin-field) "Keep this")))
      (emacs-harness-acp--fire emacs-harness-session :on-done "end_turn")
      (should (= 2 (length coauthor-test-prompts)))
      (should (string-suffix-p "Draft." (car coauthor-test-prompts)))
      (coauthor-test-answer "bad response")
      (should (string-match-p "Invalid proofreading" (coauthor-test-margin)))
      (should-not emacs-harness--clock))))

(ert-deftest coauthor-test-stop-is-final ()
  (coauthor-test-with-doc "Draft."
    (coauthor-proofread)
    (coauthor-check-materials)
    (let ((old emacs-harness-session))
      (coauthor-stop)
      (should-not emacs-harness--clock)
      (should-not emacs-harness-queue)
      (should (string-match-p "Stopped" (coauthor-test-margin)))
      (coauthor-proofread)
      (emacs-harness-acp--fire old :on-text "late")
      (emacs-harness-acp--fire old :on-done "end_turn")
      (should (equal emacs-harness-text ""))
      (should emacs-harness-job)
      (coauthor-test-answer "{\"candidates\":[]}")
      (should (string-match-p "nothing to fix" emacs-harness-report))
      (should-not emacs-harness--clock))))

(ert-deftest coauthor-test-editing-during-request ()
  (coauthor-test-with-doc "First.\n\nSecond."
    (let ((note (coauthor-notes-add 1 6 "You" "ask")))
      (coauthor-agent-discuss note "ask")
      (goto-char 3)
      (insert "change")
      (should-error (coauthor-test-tool "suggest" :replacement "New"))
      (coauthor-test-answer "Reply")
      (should-not (plist-get note :edit))
      (coauthor-proofread)
      (insert "more")
      (coauthor-test-answer "{\"candidates\":[]}")
      (should (string-match-p "Passage changed" emacs-harness-report)))))

(ert-deftest coauthor-test-no-stale-or-ambiguous-fixes ()
  (coauthor-test-with-doc "Word. Word."
    (coauthor-proofread)
    (coauthor-test-answer "{\"candidates\":[{\"original\":\"Word\",\"fixed\":\"More\"}]}")
    (should-not (coauthor-notes-open))
    (should (string-match-p "1 skipped" emacs-harness-report))
    (let ((fix (coauthor-notes-add 1 5 "Coauthor" "typo" :kind "fix" :edit "More")))
      (goto-char 2)
      (insert "x")
      (coauthor-accept-fixes)
      (should (equal "Wxord. Word." (buffer-string)))
      (should (memq fix (coauthor-notes-open))))))

(ert-deftest coauthor-test-selection-from-composer ()
  (coauthor-test-with-doc "One. Two."
    (let ((transient-mark-mode t))
      (goto-char 1)
      (push-mark 5 nil t)
      (coauthor-say)
      (with-current-buffer (coauthor-margin-buffer)
        (insert "Pending")
        (coauthor-proofread))
      (should (string-suffix-p "One." (car coauthor-test-prompts)))
      (coauthor-test-answer "{\"candidates\":[]}")
      (with-current-buffer (coauthor-margin-buffer)
        (should (equal (coauthor-margin-field) "Pending"))))))

(ert-deftest coauthor-test-keyboard-return-and-draft ()
  (coauthor-test-with-doc "Start!.\n\nContinue on.\n\nClose."
    (let ((doc (current-buffer))
          (origin (selected-window)))
      (coauthor-notes-add 1 7 "You" "A")
      (coauthor-notes-add 10 20 "You" "B")
      (goto-char (point-max))
      (let ((where (point)))
        (coauthor t)
        (set-buffer (window-buffer (selected-window)))
        (execute-kbd-macro (kbd "n RET r"))
        (execute-kbd-macro "npqax?123 \u0416")
        (should (equal "npqax?123 \u0416" (coauthor-margin-field)))
        (execute-kbd-macro (kbd "C-c C-k"))
        (should-not (buffer-local-value 'coauthor-margin-view doc))
        (execute-kbd-macro "b")
        (should (equal "npqax?123 \u0416" (coauthor-margin-field)))
        (execute-kbd-macro (kbd "C-c C-j q q"))
        (should (eq (selected-window) origin))
        (should (eq (current-buffer) doc))
        (should (= (point) where))
        (should-not coauthor-test-prompts)))))

(ert-deftest coauthor-test-keyboard-batch-review ()
  (coauthor-test-with-doc "One.\n\nTwo.\n\nThree."
    (let ((doc (current-buffer)))
      (coauthor-notes-add 1 4 "Coauthor" "first" :kind "fix" :edit "ONE")
      (coauthor-notes-add 7 10 "Coauthor" "second" :kind "fix" :edit "TWO")
      (coauthor-notes-add 13 18 "Coauthor" "third" :kind "fix" :edit "THREE")
      (goto-char 2)
      (coauthor t)
      (set-buffer (window-buffer (selected-window)))
      (execute-kbd-macro "akaq")
      (should (eq (current-buffer) doc))
      (should (equal "ONE.\n\nTwo.\n\nTHREE." (buffer-string)))
      (should-not (coauthor-notes-open)))))

(ert-deftest coauthor-test-keyboard-stream-undo ()
  (coauthor-test-with-doc "One."
    (let ((doc (current-buffer)))
      (coauthor)
      (set-buffer (window-buffer (selected-window)))
      (execute-kbd-macro "Question")
      (execute-kbd-macro (kbd "C-c C-c r"))
      (execute-kbd-macro "\u0410")
      (undo-boundary)
      (with-current-buffer doc (coauthor-test-answer "Reply"))
      (execute-kbd-macro "\u0411")
      (undo-boundary)
      (should (equal "\u0410\u0411" (coauthor-margin-field)))
      (undo-only 2)
      (should (string-empty-p (coauthor-margin-field)))
      (should (string-match-p "Reply" (buffer-string)))
      (undo-boundary)
      (undo-redo 1)
      (should (equal "\u0410\u0411" (coauthor-margin-field))))))

(provide 'coauthor-tests)
;;; coauthor-tests.el ends here
