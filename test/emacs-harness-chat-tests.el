;;; emacs-harness-chat-tests.el --- Chat, follow and live session behavior -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; The transcript, steering, sessions, followed edits and code run in the
;; live session.  No network and no real agent.

;;; Code:

(require 'ert)
(require 'emacs-harness)
(require 'emacs-harness-chat)
(require 'emacs-harness-sessions)
(require 'emacs-harness-tools)
(require 'emacs-harness-follow)
(require 'emacs-harness-live)
(require 'emacs-harness-markdown)

(defmacro emacs-harness-chat-tests--with-chat (&rest body)
  "Run BODY in a fresh chat buffer about a throwaway directory.
No agent is started, and what would wait for the event loop runs at once."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'emacs-harness-acp--start) #'ignore)
             ((symbol-function 'emacs-harness-live-when-free) #'funcall))
     (let* ((directory (make-temp-file "emacs-harness-tests-chat" t))
            (chat (emacs-harness-chat-open directory :name " *emacs-harness-tests-chat*")))
       (unwind-protect
           (with-current-buffer chat ,@body)
         (kill-buffer chat)
         (delete-directory directory t)))))

(ert-deftest emacs-harness-chat-transcript-grows-above-what-is-being-typed ()
  "Output lands above the prompt, so a half-typed message is left alone."
  (emacs-harness-chat-tests--with-chat
    (goto-char (point-max))
    (insert "half a thought")
    (emacs-harness-chat--on-user "first")
    (setq emacs-harness-chat--busy (current-time))
    (emacs-harness-chat--on-text "an ")
    (emacs-harness-chat--on-text "answer")
    (should (equal (buffer-substring-no-properties emacs-harness-chat--input (point-max))
                   "half a thought"))
    (should (string-match-p "\nfirst\n\nan answer\n── Message  \n❯ half a thought\\'"
                            (buffer-string)))
    ;; the transcript cannot be typed into; the message can
    (should-error (progn (goto-char (point-min)) (insert "x")))
    (goto-char (point-max))
    (insert "!")))

(ert-deftest emacs-harness-chat-tool-lines-say-how-they-ended ()
  "A tool call is one line, marked when it ends, with the reason if it failed."
  (emacs-harness-chat-tests--with-chat
    (emacs-harness-chat--on-tool '(:toolCallId "1" :title "read init.el"))
    (emacs-harness-chat--on-tool '(:toolCallId "2" :title "exec make"))
    (emacs-harness-chat--on-tool-update '(:toolCallId "1" :status "completed"))
    (emacs-harness-chat--on-tool-update
     '(:toolCallId "2" :status "failed"
       :content [(:type "content"
                  :content (:type "text" :text "make: *** no rule\n[exit status: 2]"))]))
    (should (string-match-p "✓ read init.el\n✗ exec make\n  make: \\*\\*\\* no rule\n"
                            (buffer-string)))))

(ert-deftest emacs-harness-chat-dresses-an-answer-as-it-arrives ()
  "Each finished line is dressed where it stands; the words are left alone."
  (emacs-harness-chat-tests--with-chat
    (let* ((file (expand-file-name "notes.md" directory))
           (said (format "See %s:3 and [[notes]], not /no/such/file; \
docs at https://example.com/docs." file))
           (answer (concat "# Result\n" said "\n- **done** with `make`\n"
                           "```elisp\n(+ 1 2)\n```\nlast")))
      (with-temp-file file (insert "a\nb\nc\n"))
      (setq emacs-harness-chat--busy (current-time))
      ;; in pieces that respect no line, as a model sends them
      (dolist (piece (seq-partition answer 7))
        (emacs-harness-chat--on-text piece))
      (cl-flet ((at (text) (goto-char (point-min)) (search-forward text)
                    (match-beginning 0)))
        ;; what was written is all still there
        (should (string-search answer (buffer-string)))
        ;; and it reads as what it means
        (should (get-text-property (at "# ") 'invisible))
        (should (eq (get-text-property (at "Result") 'face)
                    'emacs-harness-markdown-heading))
        (should (get-text-property (at "**done") 'invisible))
        (should (memq 'bold (ensure-list (get-text-property (at "done") 'face))))
        (should (get-text-property (at "- **") 'display))
        (should (memq 'emacs-harness-markdown-code
                      (ensure-list (get-text-property (at "make") 'face))))
        (should (equal (get-text-property (at "```elisp") 'display) "elisp"))
        (should (string-match-p "│" (get-text-property (at "(+ 1 2)") 'line-prefix)))
        (with-timeout (6 (ert-fail "Local file link did not resolve"))
          (while (not (button-at (at "notes.md"))) (accept-process-output nil .01)))
        (should (equal (button-get (button-at (at "notes.md")) 'file) file))
        (should (= (button-get (button-at (at "notes.md")) 'line) 3))
        (should (equal (button-get (button-at (at "[[notes")) 'page) "notes"))
        (should-not (button-at (at "/no/such")))
        (should (equal (button-get (button-at (at "example.com")) 'url)
                       "https://example.com/docs")))
      (let ((emacs-harness-chat-wiki-roots (list directory)))
        (cl-letf (((symbol-function 'find-file-other-window)
                   (lambda (found) (should (equal found file)))))
          (emacs-harness-chat--open-page "notes"))))))

(ert-deftest emacs-harness-chat-a-tool-call-reads-as-what-is-done ()
  "A command as typed, a file by its name here, a question to Emacs as one."
  (emacs-harness-chat-tests--with-chat
    (let ((there (expand-file-name "src/a.el" directory)))
      (should (equal (emacs-harness-chat--call-title
                      '(:title "exec make test" :kind "execute"
                        :rawInput (:command "make test\necho done")))
                     "$ make test"))
      (should (equal (emacs-harness-chat--call-title
                      `(:title "apply_patch" :kind "edit"
                        :locations [(:path ,there)]))
                     "edit src/a.el"))
      (should (equal (emacs-harness-chat--call-title
                      '(:title "mcp__emacs__describe" :kind "other"
                        :rawInput (:key "C-c d")))
                     "λ describe C-c d"))
      (should (equal (emacs-harness-chat--call-title '(:title "web_search emacs"))
                     "web_search emacs")))))

(ert-deftest emacs-harness-chat-what-the-agent-is-at-is-told-to-whoever-shows-it ()
  "A turn says it thinks, each tool call says what it does, the end says nil."
  (emacs-harness-chat-tests--with-chat
    (let* (told
           (emacs-harness-chat-activity-function
            (lambda (buffer what) (push (cons (eq buffer chat) what) told))))
      (setq emacs-harness-chat--busy (current-time))
      (emacs-harness-chat--on-tool '(:toolCallId "1" :title "exec make test" :kind "execute"
                             :rawInput (:command "make test")))
      (emacs-harness-chat--finish-turn "end_turn")
      (should (equal told '((t) (t . "$ make test")))))))

(ert-deftest emacs-harness-chat-an-answer-is-said-and-no-window-is-opened-for-it ()
  "A short answer is said whole; of a long one, its first line and where it is."
  (emacs-harness-chat-tests--with-chat
    (let (said shown)
      (cl-letf (((symbol-function 'message)
                 (lambda (format &rest args) (setq said (apply #'format format args))))
                ((symbol-function 'display-buffer)
                 (lambda (buffer &rest _) (setq shown buffer))))
        (setq emacs-harness-chat--busy (current-time))
        (emacs-harness-chat--on-text "It is `/search`: p95 is 3403 ms.")
        (emacs-harness-chat--finish-turn "end_turn")
        (should (equal said "◆ It is `/search`: p95 is 3403 ms."))
        (setq emacs-harness-chat--busy (current-time) emacs-harness-chat--pen nil)
        (emacs-harness-chat--on-text "one\ntwo\nthree\nfour\nfive")
        (emacs-harness-chat--finish-turn "end_turn")
        (should (string-prefix-p "◆ one\n" said))
        (should (string-search (buffer-name chat) said))
        (should-not shown)))))

(ert-deftest emacs-harness-chat-earlier-messages-come-back-to-be-sent-again ()
  "M-p walks back through what was said here; M-n returns to the blank."
  (emacs-harness-chat-tests--with-chat
    (emacs-harness-chat--on-user "first")
    (emacs-harness-chat--on-user "second")
    (cl-flet ((typed () (buffer-substring-no-properties emacs-harness-chat--input
                                                        (point-max))))
      (emacs-harness-chat-earlier)
      (should (equal (typed) "second"))
      (emacs-harness-chat-earlier)
      (should (equal (typed) "first"))
      (should-error (emacs-harness-chat-earlier) :type 'user-error)
      (emacs-harness-chat-later)
      (should (equal (typed) "second"))
      (emacs-harness-chat-later)
      (should (equal (typed) "")))))

(ert-deftest emacs-harness-chat-a-skill-name-completes-at-the-start-of-a-message ()
  "`/name' is completed from what the agent offers, and only up front."
  (emacs-harness-chat-tests--with-chat
    (setq emacs-harness-chat--commands '(("pdf" . "read PDFs") ("goal" . "set a goal")))
    (goto-char (point-max))
    (insert "/pd")
    (pcase-let ((`(,beg ,end ,table . ,_) (emacs-harness-chat--complete-skill)))
      (should (equal (buffer-substring beg end) "pd"))
      (should (equal (all-completions "pd" table) '("pdf"))))
    (insert "f some.pdf")
    (should-not (emacs-harness-chat--complete-skill))))

(ert-deftest emacs-harness-chat-questions-go-to-the-minibuffer ()
  "Each field of the agent's question is asked; quitting declines them all."
  (emacs-harness-chat-tests--with-chat
    (let* ((answers 'unanswered)
           (params '(:mode (:form (:requestedSchema
                                   (:properties
                                    (:q0 (:title "Scope" :description "How far?"
                                          :enum ["This file" "Whole crate"])
                                     :q1 (:title "Tests" :enum ["yes" "no"])))))))
           (reply (lambda (given) (setq answers given))))
      (cl-letf (((symbol-function 'run-at-time)
                 (lambda (_time _repeat function) (funcall function)))
                ((symbol-function 'completing-read)
                 (lambda (_prompt choices &rest _) (cadr choices))))
        (emacs-harness-chat--on-ask params reply))
      (should (equal answers '(:q0 "Whole crate" :q1 "no")))
      (cl-letf (((symbol-function 'run-at-time)
                 (lambda (_time _repeat function) (funcall function)))
                ((symbol-function 'completing-read)
                 (lambda (&rest _) (signal 'quit nil))))
        (emacs-harness-chat--on-ask params reply))
      (should-not answers))))

(ert-deftest emacs-harness-chat-what-is-typed-during-a-turn-steers-it ()
  "RET while the agent works corrects the turn in flight instead of waiting."
  (emacs-harness-chat-tests--with-chat
    (let (called submitted)
      (cl-letf (((symbol-function 'emacs-harness-acp-call)
                 (lambda (_session method params callback)
                   (push (list method params) called)
                   (funcall callback '(:outcome "injected") nil)))
                ((symbol-function 'emacs-harness-acp-prompt)
                 (lambda (_session blocks) (setq submitted blocks))))
        (setq emacs-harness-chat--busy (current-time))
        (goto-char (point-max))
        (insert "not that file")
        (emacs-harness-chat-send)
        (should (equal (caar called) "_session/steering"))
        (should (equal (plist-get (aref (plist-get (cadar called) :prompt) 0) :text)
                       "not that file"))
        (should (string-match-p "\nnot that file\n" (buffer-string)))
        (should (= emacs-harness-chat--input (point-max)))
        (should-not submitted)
        ;; a turn that ended in the meantime gets it as its next prompt
        (cl-letf (((symbol-function 'emacs-harness-acp-call)
                   (lambda (_session _method _params callback)
                     (setq emacs-harness-chat--busy nil)
                     (funcall callback '(:outcome "promptRequired") nil))))
          (insert "and then this")
          (emacs-harness-chat-send)
          (should (equal (plist-get (car submitted) :text) "and then this")))))))

(ert-deftest emacs-harness-chat-going-back-returns-the-message-to-be-edited ()
  "A rewind says the conversation again and puts the message after the prompt."
  (emacs-harness-chat-tests--with-chat
    (let (called)
      (cl-letf (((symbol-function 'emacs-harness-acp-call)
                 (lambda (_session method params callback)
                   (push (list method params) called)
                   (pcase method
                     ("_session/history"
                      (funcall callback
                               '(:prompts [(:id 1 :text "first" :checkpoint t)
                                           (:id 4 :text "second" :checkpoint t)])
                               nil))
                     ("_session/rewind" (funcall callback '(:prompt "second") nil))
                     ("session/load"
                      (emacs-harness-chat--on-user "first")
                      (funcall callback nil nil)))))
                ((symbol-function 'run-at-time)
                 (lambda (_time _repeat function &rest args) (apply function args)))
                ((symbol-function 'completing-read)
                 (lambda (_prompt choices &rest _) (caar choices)))
                ((symbol-function 'read-multiple-choice)
                 (lambda (&rest _) '(?c "conversation"))))
        (emacs-harness-chat--on-user "first")
        (emacs-harness-chat--on-user "second")
        (emacs-harness-chat-rewind)
        ;; the newest message is offered first, and is the one gone back to
        (should (equal (cadr (assoc "_session/rewind" called))
                       '(:promptId 4 :restore "conversation")))
        (should (equal (buffer-substring-no-properties emacs-harness-chat--input (point-max))
                       "second"))
        (should (string-match-p "\\`first\n" (buffer-string)))
        (should-not (string-match-p "\nsecond\n" (buffer-string)))
        (should (string-match-p "back to before this message" (buffer-string)))))))

(ert-deftest emacs-harness-chat-says-what-happens-beside-the-conversation ()
  "A helper's work, a compaction and a notice are asides in the transcript."
  (emacs-harness-chat-tests--with-chat
    (emacs-harness-chat--on-child "/c.jsonl" "helper" "running")
    (emacs-harness-chat--on-child "/c.jsonl" "helper" "running")
    (emacs-harness-chat--on-child-tool "helper" '(:title "exec make"))
    (should (string-match-p "1 helping" (emacs-harness-chat--header)))
    (emacs-harness-chat--on-child "/c.jsonl" "helper" "idle")
    (setq emacs-harness-chat--busy (current-time))
    (emacs-harness-chat--on-compaction "in_progress")
    (should (string-match-p "making room" (emacs-harness-chat--header)))
    (emacs-harness-chat--on-compaction "completed")
    (emacs-harness-chat--on-notice "warning" "skipping MCP server x")
    (should-not (string-match-p "helping\\|making room" (emacs-harness-chat--header)))
    (should (string-match-p
             "⤷ helper started\n  ⤷ helper · exec make\n⤷ helper finished\n— earlier conversation summarized to make room —\n⚠ skipping MCP server x\n"
             (buffer-string)))))

(ert-deftest emacs-harness-sessions-say-how-long-ago ()
  "The list tells age the way a person would, and survives a missing date."
  (let ((ago (lambda (seconds)
               (emacs-harness-sessions--ago
                (format-time-string "%FT%TZ" (time-subtract nil seconds) t)))))
    (should (equal (funcall ago 5) "just now"))
    (should (equal (funcall ago 600) "10 min ago"))
    (should (equal (funcall ago 7200) "2 h ago"))
    (should (equal (funcall ago 259200) "3 d ago"))
    (should (equal (emacs-harness-sessions--ago nil) ""))))

(ert-deftest emacs-harness-tools-a-question-nobody-answers-ends-the-code ()
  "A question the code asks is typed the answer passed for it, and ends the code without one."
  (let ((ask (lambda () (run-hooks 'minibuffer-setup-hook)))
        unread-command-events)
    (cl-letf (((symbol-function 'minibuffer-prompt) (lambda () "Project: ")))
      (emacs-harness-tools--answering '("dashboard") ask)
      (should (equal unread-command-events (listify-key-sequence "dashboard\r")))
      (should (string-match-p
               "stopped to ask “Project:”"
               (cadr (should-error (emacs-harness-tools--answering nil ask)))))
      (should-not (memq 'emacs-harness-tools--answering minibuffer-setup-hook)))))

(ert-deftest emacs-harness-follow-closing-its-window-leaves-one-where-one-is ()
  "The window opened to show a change closes without selecting another."
  (require 'emacs-harness-follow)
  (let ((file (make-temp-file "emacs-harness-follow" nil ".txt" "one\ntwo\n"))
        (emacs-harness-follow-seconds 60))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (emacs-harness-follow--show (list :type "diff" :path file
                                    :oldText "one\n2" :newText "one\ntwo"))
          (let* ((buffer (find-buffer-visiting file))
                 (shown (get-buffer-window buffer))
                 (elsewhere (split-window (selected-window) nil t)))
            (select-window elsewhere)
            (with-current-buffer buffer
              (emacs-harness-follow--dim (car (overlays-in (point-min) (point-max)))
                                 shown))
            (should-not (window-live-p shown))
            (should (eq (selected-window) elsewhere))
            (kill-buffer buffer)))
      (delete-file file))))

(ert-deftest emacs-harness-follow-lights-only-the-lines-a-hunk-changed ()
  "The context a hunk carries around its change is not lit; a new file is, whole."
  (require 'emacs-harness-follow)
  (should (equal (emacs-harness-follow--changed "a\nb\nc" "a\nB\nB2\nc") '(1 . 2)))
  (should (equal (emacs-harness-follow--changed nil "x\ny") '(0 . 2)))
  (should (equal (emacs-harness-follow--changed "a\nb\nc" "a\nc") '(1 . 0))))

(ert-deftest emacs-harness-follow-shows-an-edit-without-taking-the-window-one-is-in ()
  "The edited file appears in another window, at the change, with it lit."
  (require 'emacs-harness-follow)
  (let ((file (make-temp-file "emacs-harness-follow" nil ".txt" "one\ntwo\nthree\n"))
        (emacs-harness-follow-seconds 60))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (let ((mine (selected-window)))
            (emacs-harness-follow--show (list :type "diff" :path file
                                      :oldText "one\n2\nthree"
                                      :newText "one\ntwo\nthree"))
            (let ((buffer (find-buffer-visiting file)))
              (should (eq (selected-window) mine))
              (should (get-buffer-window buffer))
              (with-current-buffer buffer
                (let ((lit (car (overlays-in (point-min) (point-max)))))
                  (should (equal (buffer-substring (overlay-start lit)
                                                   (overlay-end lit))
                                 "two\n"))))
              (kill-buffer buffer))))
      (delete-file file))))

(ert-deftest emacs-harness-chat-line-numbers-everywhere-stay-out-of-a-chat ()
  "Switching line numbers on globally does not number a conversation."
  (with-temp-buffer
    (emacs-harness-chat-mode)
    (unwind-protect
        (progn (global-display-line-numbers-mode 1)
               (should-not display-line-numbers))
      (global-display-line-numbers-mode -1))))

(ert-deftest emacs-harness-live-waits-for-a-free-minibuffer-without-spinning ()
  "One timer looks again every half second; what waited runs in the order it came."
  (let ((emacs-harness-live--waiting nil) (emacs-harness-live--timer nil)
        scheduled ran (busy t))
    (cl-letf (((symbol-function 'active-minibuffer-window) (lambda () busy))
              ((symbol-function 'run-at-time)
               (lambda (time _repeat function &rest args)
                 (push (cons time (lambda () (apply function args))) scheduled))))
      (emacs-harness-live-when-free (lambda () (push 'first ran)))
      (emacs-harness-live-when-free (lambda () (push 'second ran)))
      (should (equal (mapcar #'car scheduled) '(0))) ; one timer for both
      (funcall (cdr (pop scheduled)))    ; busy: looked at again, later
      (should (equal (mapcar #'car scheduled) '(0.5)))
      (funcall (cdr (pop scheduled)))
      (should (equal (mapcar #'car scheduled) '(0.5)))
      (should-not ran)
      (setq busy nil)
      (funcall (cdr (pop scheduled)))
      (should (equal ran '(second first)))
      (should-not scheduled))))

(ert-deftest emacs-harness-chat-a-message-that-is-refused-stays-typed ()
  "Sent first and cleared after."
  (emacs-harness-chat-tests--with-chat
    (setq emacs-harness-chat--start (lambda (_) (user-error "Not now")))
    (goto-char (point-max))
    (insert "do not lose me")
    (should-error (emacs-harness-chat-send) :type 'user-error)
    (should (equal (buffer-substring-no-properties emacs-harness-chat--input (point-max))
                   "do not lose me"))))

(ert-deftest emacs-harness-chat-a-failed-call-does-not-take-the-next-ones-line ()
  "Two calls in flight each end on their own line."
  (emacs-harness-chat-tests--with-chat
    (emacs-harness-chat--on-tool '(:toolCallId "a" :title "first"))
    (emacs-harness-chat--on-tool '(:toolCallId "b" :title "second"))
    (emacs-harness-chat--on-tool-update
     '(:toolCallId "a" :status "failed"
       :content [(:type "content" :content (:type "text" :text "it broke"))]))
    (emacs-harness-chat--on-tool-update '(:toolCallId "b" :status "completed"))
    (should (string-match-p "✗ first\n  it broke\n✓ second\n" (buffer-string)))
    (should (zerop (hash-table-count emacs-harness-chat--calls)))))

(ert-deftest emacs-harness-chat-going-back-does-not-rename-the-sessions-servers ()
  "Saying the conversation again must not look like opening a different one."
  (emacs-harness-chat-tests--with-chat
    (let (asked)
      (cl-letf (((symbol-function 'emacs-harness-acp-call)
                 (lambda (_session method params _callback)
                   (push (cons method params) asked))))
        (emacs-harness-chat--moved "moved\n"))
      (should (equal (caar asked) "session/load"))
      (should-not (plist-member (cdar asked) :mcpServers)))))

(ert-deftest emacs-harness-markdown-emphasis-is-not-arithmetic ()
  "Two asterisks inside code, or inside a word, are what was typed."
  (with-temp-buffer
    (cl-flet ((shown (line)
                (erase-buffer) (insert line)
                (emacs-harness-markdown-line (point-min) (point-max) nil "/" "")
                (let ((seen ""))
                  (dotimes (i (- (point-max) (point-min)) seen)
                    (unless (get-text-property (+ (point-min) i) 'invisible)
                      (setq seen (concat seen (string (char-after (+ (point-min) i))))))))))
      (should (equal (shown "2**10 is 1024 and 3**5") "2**10 is 1024 and 3**5"))
      (should (equal (shown "`x**2 + y**2` here") "x**2 + y**2 here"))
      (should (equal (shown "def f(**kwargs): pass **more") "def f(**kwargs): pass **more"))
      (should (equal (shown "**a** and **b**, done") "a and b, done")))))

(ert-deftest emacs-harness-activity-mode-shows-published-work ()
  "The mode line follows what views publish, and forgets what ended or died."
  (let ((emacs-harness-busy--work nil) (emacs-harness-activity-hook nil)
        (global-mode-string '("")) (emacs-harness-activity-mode nil))
    (unwind-protect
        (progn
          (emacs-harness-activity-mode 1)
          (should (equal (emacs-harness-busy--line) ""))
          (with-temp-buffer
            (rename-buffer "*Probe chat*" t)
            (emacs-harness-publish 'working "Reading init.el\nmore")
            (should (equal (emacs-harness-busy--line) " Probe chat · Reading init.el"))
            (emacs-harness-busy 'job "Indexing")
            (should (equal (emacs-harness-busy--line) " Indexing +1"))
            (emacs-harness-publish 'read)
            (should (= 2 (length emacs-harness-busy--work)))
            (emacs-harness-busy 'job nil)
            (emacs-harness-publish 'ready "Ready")
            (should (equal (emacs-harness-busy--line) ""))
            (emacs-harness-publish 'working "Again"))
          ;; The buffer is gone without saying so.
          (should (equal (emacs-harness-busy--line) ""))
          (should (member emacs-harness-busy--indicator global-mode-string)))
      (emacs-harness-activity-mode -1))
    (should-not (member emacs-harness-busy--indicator global-mode-string))
    (should-not emacs-harness-activity-hook)))

(ert-deftest emacs-harness-tools-ask-puts-a-choice-to-the-person ()
  "The question tool takes the list as data or as JSON text, and says when nobody is there."
  (let ((questions [(:question "Which key?"
                     :options [(:label "Replace" :description "Take C-c w.")
                               (:label "Another" :description "Keep it.")])])
        asked)
    (should (string-search "Nobody is here"
                           (emacs-harness-tools--ask (list :questions questions))))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (prompt collection &rest _)
                 (setq asked (list prompt (mapcar #'car collection)))
                 "Replace")))
      (let ((noninteractive nil))
        (should (equal (emacs-harness-tools--ask (list :questions questions))
                       "Which key?\n=> Replace"))
        (should (equal asked '("Which key? " ("Replace" "Another"))))
        (should (equal (emacs-harness-tools--ask
                        (list :questions (json-serialize questions)))
                       "Which key?\n=> Replace"))))
    (should (assoc "ask_user" (mapcar (lambda (tool) (list (plist-get tool :name)))
                                      emacs-harness-tools)))))

(provide 'emacs-harness-chat-tests)
;;; emacs-harness-chat-tests.el ends here
