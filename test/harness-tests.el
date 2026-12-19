;;; harness-tests.el --- Protocol, lifecycle and tool tests -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

(require 'ert)
(require 'harness)

(defun harness-tests--filter (agent string)
  "Replay STRING from AGENT synchronously for a protocol test."
  (push string (harness-acp-agent-incoming agent))
  (while (harness-acp--pending-input-p agent)
    (when-let* ((msg (harness-acp--read-line agent)))
      (harness-acp--deliver agent msg))))

(defmacro harness-tests--with-agent (agent sent &rest body)
  "Run BODY with AGENT bound to an agent whose wire is captured in SENT.
No process is started: what would be written to it is pushed onto SENT,
newest first, and `harness-tests--say' plays the agent's side."
  (declare (indent 2))
  `(let ((,agent (harness-acp-agent '("true"))) (,sent nil))
     (cl-letf (((symbol-function 'harness-acp--start)
                (lambda (agent)
                  (setf (harness-acp-agent-ready agent) 'greeting
                        (harness-acp-agent-next-id agent) 0)
                  (harness-acp--request
                   agent "initialize" nil
                   (lambda (result _err)
                     (setf (harness-acp-agent-capabilities agent)
                           '(:mcpCapabilities (:acp t) :sessionCapabilities (:close nil))
                           (harness-acp-agent-auth-methods agent)
                           (append (plist-get result :authMethods) nil)
                           (harness-acp-agent-ready agent) t)
                     (mapc #'funcall
                           (prog1 (nreverse (harness-acp-agent-waiting agent))
                             (setf (harness-acp-agent-waiting agent) nil)))))))
               ((symbol-function 'harness-acp-live-p)
                (lambda (agent) (harness-acp-agent-ready agent)))
               ((symbol-function 'harness-acp--send)
                (lambda (_agent message) (push message ,sent))))
       ,@body)))


(defun harness-tests--say (agent &rest messages)
  "Feed MESSAGES, plists, to AGENT as lines the agent process wrote."
  (dolist (message messages)
    (harness-tests--filter agent (concat (json-serialize message) "\n"))))


(defun harness-tests--answer (agent id result)
  "Answer request ID of AGENT with RESULT."
  (harness-tests--say agent (list :jsonrpc "2.0" :id id :result result)))


(defun harness-tests--update (agent session &rest update)
  "Send AGENT a `session/update' for SESSION carrying UPDATE."
  (harness-tests--say agent (list :jsonrpc "2.0" :method "session/update"
                                :params (list :sessionId session
                                              :update update))))


(ert-deftest harness-acp-diagnostics-survive-buffer-cleanup ()
  (let* ((agent (harness-acp-agent
                 '("sh" "-c" "read hello; read go; printf 'first\\nlast\\n' >&2; exit 23")))
         (harness-acp-worker nil))
    (harness-acp--start agent)
    (let ((proc (harness-acp-agent-proc agent)))
      (unwind-protect
          (progn
            (should-not (bufferp (harness-acp-agent-stderr agent)))
            (process-send-string proc "continue\n")
            (with-timeout (4 (ert-fail "No diagnostic"))
              (while (or (process-live-p proc) (not (harness-acp-stderr agent)))
                (accept-process-output nil .01)))
            (should (equal "last" (harness-acp-stderr agent 1)))
            (should (equal "Agent exited with code 23" (harness-acp-exit-reason agent))))
        (harness-acp-shutdown agent)))))

(ert-deftest harness-acp-bounded-stderr-is-not-a-process-buffer ()
  (let* ((log (cons 'stderr "")) (pipe (harness-acp--diagnostics log)))
    (unwind-protect
        (progn
          (should-not (process-buffer pipe))
          (funcall (process-filter pipe) pipe (make-string 30000 ?a))
          (funcall (process-filter pipe) pipe "end")
          (should (= (length (cdr log)) 16384))
          (should (string-suffix-p "end" (cdr log))))
      (delete-process pipe))))

(ert-deftest harness-acp-line-framing ()
  "JSON lines split across arbitrary chunks are reassembled, UTF-8 and all."
  (harness-tests--with-agent agent sent
    (let* ((texts nil)
           (session (harness-acp-open agent "/tmp"
                                    :on-text (lambda (s) (push s texts))))
           (line (concat (json-serialize
                          '(:jsonrpc "2.0" :method "session/update"
                            :params (:sessionId "s"
                                     :update (:sessionUpdate "agent_message_chunk"
                                              :content (:type "text"
                                                        :text "héllo!")))))
                         "\n")))
      (push (cons "s" session) (harness-acp-agent-sessions agent))
      (harness-tests--filter agent (substring line 0 40))
      (harness-tests--filter agent (substring line 40 55))
      (harness-tests--filter agent (substring line 55))
      (harness-tests--filter agent line)
      (should (equal texts '("héllo!" "héllo!"))))))


(ert-deftest harness-acp-handshake-and-turn ()
  "The whole cycle: greeting, a session, a queued prompt, a streamed turn."
  (harness-tests--with-agent agent sent
    (let* ((log nil)
           (session
            (harness-acp-open
             agent "/tmp/project/"
             :on-text (lambda (s) (push (cons 'text s) log))
             :on-tool (lambda (call) (push (cons 'tool (plist-get call :title)) log))
             :on-tool-update (lambda (call)
                               (push (cons 'ended (plist-get call :status)) log))
             :on-plan (lambda (entries) (push (cons 'plan (length entries)) log))
             :on-usage (lambda (used size) (push (list 'usage used size) log))
             :on-commands (lambda (commands) (push (cons 'commands commands) log))
             :on-options (lambda (options)
                           (push (cons 'options (length options)) log))
             :on-done (lambda (stop) (push (cons 'done stop) log)))))
      ;; nothing is started until the first prompt, which then waits
      (should-not sent)
      (harness-acp-prompt session "make it so")
      (should (equal (plist-get (car sent) :method) "initialize"))
      (harness-tests--answer agent 1 '(:protocolVersion 1))
      (should (equal (plist-get (car sent) :method) "session/new"))
      (should (equal (plist-get (plist-get (car sent) :params) :cwd)
                     "/tmp/project"))
      (harness-tests--answer
       agent 2 '(:sessionId "/s.jsonl"
                 :configOptions [(:id "model" :currentValue "m1")]))
      ;; the session is open: the queued prompt goes out under its id
      (let ((params (plist-get (car sent) :params)))
        (should (equal (plist-get (car sent) :method) "session/prompt"))
        (should (equal (plist-get params :sessionId) "/s.jsonl"))
        (should (equal (plist-get (aref (plist-get params :prompt) 0) :text)
                       "make it so")))
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "available_commands_update"
                           :availableCommands [(:name "pdf" :description "read PDFs")])
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "plan"
                           :entries [(:content "a" :status "pending")])
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "tool_call"
                           :toolCallId "1" :title "apply_patch init.el")
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "tool_call_update"
                           :toolCallId "1" :status "completed")
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "agent_message_chunk"
                           :content '(:type "text" :text "done"))
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "usage_update"
                           :used 100 :size 1000)
      ;; an update for a session nobody here holds is dropped, not an error
      (harness-tests--update agent "/other.jsonl" :sessionUpdate "agent_message_chunk"
                           :content '(:type "text" :text "not ours"))
      (harness-tests--answer agent 3 '(:stopReason "end_turn"))
      (should (equal (nreverse log)
                     '((options . 1) (commands ("pdf" . "read PDFs")) (plan . 1)
                       (tool . "apply_patch init.el") (ended . "completed")
                       (text . "done") (usage 100 1000) (done . "end_turn")))))))


(ert-deftest harness-acp-refusals-carry-their-code ()
  "A refused prompt reaches `:on-fail' with its code — which is how
\"sign in first\" is told from any other failure."
  (harness-tests--with-agent agent sent
    (let* ((failed nil)
           (session (harness-acp-open agent "/tmp"
                                    :on-fail (lambda (message code)
                                               (setq failed (cons message code))))))
      (harness-acp-prompt session "hi")
      (harness-tests--answer agent 1 nil)
      (harness-tests--answer agent 2 '(:sessionId "s"))
      (harness-tests--say agent '(:jsonrpc "2.0" :id 3
                                :error (:code -32000 :message "sign-in required")))
      (should (equal failed (cons "sign-in required" harness-acp-auth-required))))))


(ert-deftest harness-acp-resume-is-findable-before-it-answers ()
  "A resumed conversation is played back before `session/load' is answered."
  (harness-tests--with-agent agent sent
    (let* ((said nil)
           (session (harness-acp-open agent "/tmp" :resume "/old.jsonl"
                                    :on-user (lambda (text) (push text said)))))
      (harness-acp-ensure session #'ignore)
      (harness-tests--answer agent 1 nil)
      (should (equal (plist-get (car sent) :method) "session/load"))
      (should (equal (plist-get (plist-get (car sent) :params) :sessionId)
                     "/old.jsonl"))
      (harness-tests--update agent "/old.jsonl" :sessionUpdate "user_message_chunk"
                           :content '(:type "text" :text "earlier"))
      (should (equal said '("earlier")))
      (harness-tests--answer agent 2 nil)
      (should (eq (harness-acp-session-state session) t)))))


(ert-deftest harness-acp-a-dead-agent-is-reopened-where-it-left-off ()
  "After the process dies a session reopens its conversation, unreplayed."
  (harness-tests--with-agent agent sent
    (let* ((exited nil)
           (session (harness-acp-open agent "/tmp"
                                    :on-exit (lambda () (setq exited t)))))
      (harness-acp-ensure session #'ignore)
      (harness-tests--answer agent 1 nil)
      (harness-tests--answer agent 2 '(:sessionId "/s.jsonl"))
      (let ((proc (start-process "harness-tests-true" nil "true")))
        (setf (harness-acp-agent-proc agent) proc)
        (while (process-live-p proc) (accept-process-output proc 0.1))
        (harness-acp--sentinel agent proc))
      (should exited)
      (should-not (harness-acp-session-state session))
      (harness-acp-prompt session "still there?")
      (harness-tests--answer agent 1 nil)
      (should (equal (plist-get (car sent) :method) "session/resume"))
      (should (equal (plist-get (plist-get (car sent) :params) :sessionId)
                     "/s.jsonl")))))


(ert-deftest harness-acp-questions-are-answered-or-declined ()
  "A question goes to the session it names; with nobody to ask it is cancelled."
  (harness-tests--with-agent agent sent
    (let* ((session (harness-acp-open
                     agent "/tmp"
                     :on-ask (lambda (_params reply)
                               (funcall reply '(:q0 "This file")))))
           (ask (lambda (id scope)
                  (harness-tests--say
                   agent
                   (list :jsonrpc "2.0" :id id :method "elicitation/create"
                         :params (list :mode (list :form (list :scope scope))))))))
      (push (cons "s" session) (harness-acp-agent-sessions agent))
      (funcall ask "q-1" '(:sessionId "s"))
      (should (equal (plist-get (car sent) :id) "q-1"))
      (should (equal (plist-get (car sent) :result)
                     '(:action "accept" :content (:q0 "This file"))))
      (funcall ask "q-2" '(:sessionId "nobody"))
      (should (equal (plist-get (plist-get (car sent) :result) :action) "cancel"))
      ;; anything else the agent asks for was never offered
      (harness-tests--say agent '(:jsonrpc "2.0" :id "f-1" :method "fs/read_text_file"))
      (should (= (plist-get (plist-get (car sent) :error) :code) -32601)))))


(ert-deftest harness-acp-tool-calls-are-allowed-refused-or-asked ()
  "Leave for a tool call follows the session's decision; nothing decided allows."
  (harness-tests--with-agent agent sent
    (let* ((decision 'allow)
           (session (harness-acp-open
                     agent "/tmp"
                     :permission (lambda (_call) decision)
                     :on-ask (lambda (params reply)
                               (should (string-search
                                        "rm x" (format "%S" params)))
                               (funcall reply '(:choice "Reject")))))
           (options [(:optionId "y" :name "Allow" :kind "allow_once")
                     (:optionId "n" :name "Reject" :kind "reject_once")])
           (permit (lambda (session-id)
                     (harness-tests--say
                      agent (list :jsonrpc "2.0" :id "p" :method "session/request_permission"
                                  :params (list :sessionId session-id :options options
                                                :toolCall '(:kind "execute" :title "rm x"))))
                     (plist-get (plist-get (plist-get (car sent) :result) :outcome) :optionId))))
      (push (cons "s" session) (harness-acp-agent-sessions agent))
      (should (equal (funcall permit "s") "y"))
      (setq decision 'deny)
      (should (equal (funcall permit "s") "n"))
      (setq decision 'ask)
      (should (equal (funcall permit "s") "n"))
      (should (equal (funcall permit "nobody") "y")))))

(ert-deftest harness-permission-rules ()
  "Kinds and titles match; denial wins; trust only skips asking."
  (let ((harness-permissions '((chat :deny ("rm -rf") :ask (execute eval)))))
    (should (eq (harness-permission-decide 'chat '(:kind "execute" :title "rm -rf /")) 'deny))
    (should (eq (harness-permission-decide 'chat '(:kind "execute" :title "ls")) 'ask))
    (should (eq (harness-permission-decide 'chat '(:kind "execute" :title "ls") t) 'allow))
    (should (eq (harness-permission-decide 'chat '(:kind "eval" :title "eval")) 'ask))
    (should (eq (harness-permission-decide 'chat '(:kind "read" :title "a")) 'allow))
    (should (eq (harness-permission-decide 'wiki '(:kind "execute" :title "rm -rf /")) 'allow))))

(ert-deftest harness-acp-hooks-clean-text-and-more-servers ()
  "Packages can claim and rewrite messages; agent text loses control characters."
  (should (equal (harness-acp-clean "a\u202eb\ec\td\n") "abc\td\n"))
  (let* ((seen nil)
         (harness-acp-incoming-functions
          (list (lambda (_agent message) (push message seen) (equal (plist-get message :method) "x/own")))))
    (harness-tests--with-agent agent sent
      (harness-tests--say agent '(:jsonrpc "2.0" :id "o" :method "x/own"))
      (should-not sent)
      (should seen)))
  (let ((session (harness-acp-open (harness-acp-agent) "/tmp"
                                   :mcp-servers '((:name "extra" :command "x" :args [] :env [])))))
    (should (equal (plist-get (aref (plist-get (harness-acp--build-open-params session) :mcpServers) 0)
                              :name)
                   "extra"))))

(ert-deftest harness-acp-what-is-not-the-conversation-has-handlers-too ()
  "Notices, compactions and the agents a session started reach its handlers."
  (harness-tests--with-agent agent sent
    (let* ((log nil)
           (session
            (harness-acp-open
             agent "/tmp/project/"
             :on-notice (lambda (severity title) (push (list severity title) log))
             :on-compaction (lambda (status) (push status log))
             :on-child (lambda (id title state) (push (list id title state) log))
             :on-child-tool (lambda (title call)
                              (push (list title (plist-get call :title)) log)))))
      (harness-acp-ensure session #'ignore)
      (harness-tests--answer agent 1 '(:protocolVersion 1))
      (harness-tests--answer agent 2 '(:sessionId "/s.jsonl"))
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "notice"
                           :severity "warning" :title "skipping MCP server x")
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "compaction_summary_chunk"
                           :compactionId "c" :content '(:type "text" :text "so far"))
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "compaction_update"
                           :compactionId "c" :status "completed")
      ;; a child speaks under its own id, and is heard only once announced
      (harness-tests--update agent "/child.jsonl" :sessionUpdate "tool_call"
                           :toolCallId "0" :title "too early")
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "subagent_update"
                           :sessionId "/child.jsonl" :title "helper"
                           :state '(:state "running"))
      (harness-tests--update agent "/child.jsonl" :sessionUpdate "tool_call"
                           :toolCallId "1" :title "exec make")
      (harness-tests--update agent "/child.jsonl" :sessionUpdate "agent_message_chunk"
                           :content '(:type "text" :text "its own words"))
      (harness-tests--update agent "/s.jsonl" :sessionUpdate "subagent_update"
                           :sessionId "/child.jsonl" :state '(:state "idle"))
      (should (equal (nreverse log)
                     '(("warning" "skipping MCP server x")
                       "in_progress" "completed"
                       ("/child.jsonl" "helper" "running")
                       ("helper" "exec make")
                       ("/child.jsonl" "helper" "idle"))))
      (should-not (harness-acp-agent-children agent)))))


(ert-deftest harness-acp-call-names-its-session-and-says-why-not ()
  "Anything else asked of a session carries its id; a refusal is a reason."
  (harness-tests--with-agent agent sent
    (let ((session (harness-acp-open agent "/tmp/project/")) got)
      (harness-acp-call session "_session/rewind" '(:promptId 3)
                      (lambda (result reason) (push (list result reason) got)))
      (harness-tests--answer agent 1 '(:protocolVersion 1))
      (harness-tests--answer agent 2 '(:sessionId "/s.jsonl"))
      (should (equal (plist-get (car sent) :params)
                     '(:sessionId "/s.jsonl" :promptId 3)))
      (harness-tests--answer agent 3 '(:prompt "again"))
      (harness-acp-rename agent "/old.jsonl" "notes" (lambda (reason) (push reason got)))
      (should (equal (plist-get (car sent) :method) "session/set_title"))
      (harness-tests--say agent '(:jsonrpc "2.0" :id 4 :error (:code -32602 :message "no session")))
      (should (equal got '("no session" ((:prompt "again") nil)))))))


(ert-deftest harness-acp-serves-emacs-as-tools-over-the-connection ()
  "A session with tools names Emacs as its server, lists them and calls them."
  (harness-tests--with-agent agent sent
    (let* ((tool (list :name "echo" :description "Say it back."
                       :schema '(:type "object")
                       :call (lambda (args say)
                               (if (plist-get args :fail)
                                   (error "Would not")
                                 (funcall say (plist-get args :text))))))
           (session (harness-acp-open agent "/tmp/project/" :tools (list tool))))
      (harness-acp-ensure session #'ignore)
      (harness-tests--answer agent 1 '(:protocolVersion 1))
      (should (equal (plist-get (plist-get (car sent) :params) :mcpServers)
                     [(:type "acp" :name "emacs" :serverId "emacs-1")]))
      (cl-flet ((ask (id method params)
                  (harness-tests--say
                   agent (list :jsonrpc "2.0" :id id :method "mcp/message"
                               :params (list :serverId "emacs-1" :requestId "r"
                                             :method method :params params)))
                  (plist-get (car sent) :result)))
        (should (equal (plist-get (aref (plist-get (plist-get (ask "a" "tools/list" nil)
                                                               :result)
                                                    :tools)
                                         0)
                                   :name)
                       "echo"))
        (let ((said (plist-get (ask "b" "tools/call"
                                    '(:name "echo" :arguments (:text "hello")))
                               :result)))
          (should (equal (plist-get (aref (plist-get said :content) 0) :text)
                         "hello"))
          (should (eq (plist-get said :isError) :false)))
        (should (eq (plist-get (plist-get (ask "c" "tools/call"
                                               '(:name "echo" :arguments (:fail t)))
                                          :result)
                               :isError)
                    t))
        (should (plist-get (ask "d" "tools/call" '(:name "nope")) :error))))))


(ert-deftest harness-acp-a-long-line-in-pieces-is-one-message ()
  "Pieces with no newline are only kept; the line is read once it ends."
  (harness-tests--with-agent agent sent
    (let (got)
      (cl-letf (((symbol-function 'harness-acp--dispatch)
                 (lambda (_agent message) (push message got))))
        (harness-tests--filter agent "{\"a\":")
        (harness-tests--filter agent "\"")
        (harness-tests--filter agent (make-string 5000 ?x))
        (should-not got)
        (harness-tests--filter agent "\"}\n{\"b\":1}\n{\"c\"")
        (should (= (length got) 2))
        (should (= (length (plist-get (cadr got) :a)) 5000))
        (harness-tests--filter agent ":2}\n")
        (should (equal (car got) '(:c 2)))))))


(ert-deftest harness-acp-an-agent-that-dies-at-once-says-so ()
  "A process gone before its first answer still ends the turn waiting on it."
  (let* ((agent (harness-acp-agent '("true"))) exited
         (session (harness-acp-open agent "/tmp/project/"
                                  :on-exit (lambda () (setq exited t)))))
    (cl-letf (((symbol-function 'harness-acp--start)
               (lambda (agent) (setf (harness-acp-agent-proc agent) 'dead)))
              ((symbol-function 'process-live-p) (lambda (_) nil)))
      (harness-acp-prompt session "hello")
      (should (eq (harness-acp-session-state session) 'opening))
      (harness-acp--sentinel agent 'dead))
    (should exited)
    (should-not (harness-acp-session-state session)) ; free to be opened again
    (should-not (harness-acp-agent-opening agent))))


(ert-deftest harness-acp-one-handler-failing-does-not-cost-the-next-line ()
  "Lines that arrive together are each delivered, whatever one of them does."
  (harness-tests--with-agent agent sent
    (let (got)
      (cl-letf (((symbol-function 'harness-acp--dispatch)
                 (lambda (_agent message)
                   (push (plist-get message :n) got)
                   (when (= (plist-get message :n) 1) (error "Handler broke"))))
                (inhibit-message t))
        (harness-tests--filter agent "{\"n\":1}\n{\"n\":2}\n{\"n\":3}\n"))
      (should (equal got '(3 2 1))))))


(ert-deftest harness-test-stop-while-opening ()
  (let* ((agent (harness-acp-agent))
         (session (harness-acp-open agent default-directory))
         ready calls)
    (cl-letf (((symbol-function 'harness-acp--when-ready)
               (lambda (_ thunk) (setq ready thunk)))
              ((symbol-function 'harness-acp--request)
               (lambda (_ method &rest _) (push method calls))))
      (harness-acp-prompt session "Once")
      (harness-acp-close session)
      (funcall ready)
      (should-not calls))))


(ert-deftest harness-test-stop-after-open-sent ()
  (let* ((agent (harness-acp-agent))
         (session (harness-acp-open agent default-directory))
         callback calls)
    (setf (harness-acp-agent-capabilities agent) '(:sessionCapabilities (:close nil)))
    (cl-letf (((symbol-function 'harness-acp--when-ready)
               (lambda (_ thunk) (funcall thunk)))
              ((symbol-function 'harness-acp-live-p) (lambda (_) t))
              ((symbol-function 'harness-acp--request)
               (lambda (_ method _params cb) (setq callback cb) (push method calls))))
      (harness-acp-prompt session "Once")
      (harness-acp-close session)
      (funcall callback '(:sessionId "late") nil)
      (should (equal calls '("session/close" "session/new")))
      (should-not (harness-acp-agent-sessions agent)))))


(ert-deftest harness-two-buffers-one-agent ()
  "A tool sees its own originating selection, even after switching buffers."
  (harness-tests--with-agent agent sent
    (let ((module (harness-module
                   :name "review" :agent agent
                   :options (lambda () (list :tools (harness-select-tools "context")))))
          (a (generate-new-buffer " *first*")) (b (generate-new-buffer " *second*"))
          (transient-mark-mode t))
      (unwind-protect
          (progn
            (cl-loop for buffer in (list a b) for word in '("alpha" "bravo")
                     for sid in '("a" "b") for n from 1
                     do (with-current-buffer buffer
                          (insert word " extra")
                          (goto-char 1)
                          (push-mark 6 t t)
                          (harness-bind module)
                          (harness-submit word #'ignore "read")
                          (when (= n 1) (harness-tests--answer agent 1 nil))
                          (harness-tests--answer agent (* n 2) (list :sessionId sid))
                          (deactivate-mark)
                          (goto-char (point-max))))
            (should (= (length (harness-acp-agent-sessions agent)) 2))
            (dotimes (i 2)
              (harness-acp--serve
               agent (format "tool-%s" i)
               (list :serverId (format "review-%s" (1+ i)) :method "tools/call"
                     :params '(:name "context"))))
            (with-timeout (2 (ert-fail "No tool results"))
              (while (< (cl-count-if (lambda (m) (plist-get m :result)) sent) 2)
                (accept-process-output nil .01)))
            (dotimes (i 2)
              (let* ((message (cl-find (format "tool-%s" i) sent :test #'equal
                                       :key (lambda (m) (plist-get m :id))))
                     (result (plist-get (plist-get message :result) :result))
                     (text (plist-get (aref (plist-get result :content) 0) :text)))
                (should (string-suffix-p (if (zerop i) "alpha" "bravo") text))))
            (kill-buffer a)
            (should (= 1 (length (harness-acp-agent-servers agent))))
            (should (buffer-local-value 'harness-job b)))
        (when (buffer-live-p a) (kill-buffer a))
        (kill-buffer b)))))

(ert-deftest harness-cancel-revokes-deferred-action ()
  (harness-tests--with-agent agent sent
    (let* (ran scheduled
           (tool (harness-tool "act" "Edit" nil nil
                                     (lambda (_) (setq ran t) "ok") :acting t))
           (session (harness-acp-open agent "/tmp" :tools (list tool))))
      (harness-acp-prompt session "work")
      (harness-tests--answer agent 1 nil)
      (harness-tests--answer agent 2 '(:sessionId "live"))
      (cl-letf (((symbol-function 'harness-live-when-free)
                 (lambda (fn) (setq scheduled fn))))
        (harness-acp--serve
         agent "call" '(:serverId "emacs-1" :method "tools/call" :params (:name "act"))))
      (harness-acp-cancel session)
      (funcall scheduled)
      (should-not ran)
      (should (eq t (plist-get (plist-get (plist-get (car sent) :result) :result)
                               :isError))))))

(ert-deftest harness-once-cancel-during-handshake ()
  (harness-tests--with-agent agent sent
    (let* (answers
           (module (harness-module :name "one" :agent agent))
           (cancel (harness-once module "/tmp" "hi"
                                       (lambda (text err) (push (list text err) answers)))))
      (funcall cancel)
      (funcall cancel)
      (harness-tests--answer agent 1 nil)
      (should (= 1 (length sent)))
      (should (equal answers '((nil "cancelled")))))))

(ert-deftest harness-tools-are-explicit ()
  (should-not (harness-select-tools))
  (should-error (harness-select-tools "misspelled"))
  (should (equal (mapcar (lambda (t1) (plist-get t1 :name))
                         (harness-select-tools "context" "describe"))
                 '("context" "describe"))))

(ert-deftest harness-requires-reverse-transport-for-tools ()
  (harness-tests--with-agent agent sent
    (let ((harness-acp-tool-session nil) failure)
      (setf (harness-acp-agent-ready agent) t
            (harness-acp-agent-capabilities agent) '(:mcpCapabilities (:http t)))
      (harness-acp-prompt
       (harness-acp-open agent "/tmp"
                               :tools (harness-select-tools "context")
                               :on-fail (lambda (why _) (setq failure why)))
       "hi")
      (should-not sent)
      (should (string-match-p "MCP over ACP" failure))
      (should-not (harness-acp-agent-servers agent)))))

(ert-deftest harness-config-before-submit ()
  (harness-tests--with-agent agent sent
    (let* (failure
           (session (harness-acp-open
                     agent "/tmp" :config '(:model "x" :reasoning_effort "low")
                     :resume "saved" :replay 'skip :system-prompt "edit"
                     :on-fail (lambda (why _) (setq failure why)))))
      (harness-acp-prompt session "test")
      (harness-tests--answer agent 1 nil)
      (should (equal (plist-get (car sent) :method) "session/resume"))
      (should (plist-get (plist-get (car sent) :params) :systemPrompt))
      (harness-tests--answer agent 2 nil)
      (should (equal (plist-get (plist-get (car sent) :params) :configId) "model"))
      (harness-tests--say agent '(:id 3 :error (:code -1 :message "Unavailable")))
      (should (equal failure "Unavailable"))
      (should-not (seq-some (lambda (m) (equal (plist-get m :method) "session/prompt")) sent))
      (should-not (harness-acp-agent-sessions agent)))))

(ert-deftest harness-selection-edit-and-undo ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "one two")
    (goto-char 4)
    (push-mark 1 t t)
    (let* ((transient-mark-mode t)
           (harness-journal nil)
           (harness-follow-seconds nil)
           (harness-live--place (harness-live-place)))
      (deactivate-mark)
      (goto-char (point-max))
      (should-error (harness-tools--replace '(:expected "gone" :replacement "a")))
      (harness-tools--replace '(:expected "one" :replacement "ONE"))
      (should (equal (buffer-string) "ONE two"))
      (should (= (point) (point-max)))
      (should-error (harness-tools--replace '(:expected "one" :replacement "again")))
      (harness-undo)
      (should (equal (buffer-string) "one two"))
      (should-not harness-journal))))

(ert-deftest harness-chat-rejects-grant-mismatch ()
  (require 'harness-chat)
  (cl-letf (((symbol-function 'harness-acp--start) #'ignore))
    (let* ((name " *tool-boundary*")
           (chat (harness-chat-open default-directory :name name)))
      (unwind-protect
          (should-error (harness-chat-open default-directory :name name :tools nil)
                        :type 'user-error)
        (kill-buffer chat)))))

(ert-deftest harness-done-may-release-owner ()
  (with-temp-buffer
    (let ((owner (harness-module :name "outside")))
      (harness-bind owner)
      (setq harness-text "answer"
            harness-job
            (harness--make-turn :what "Probe"
                                      :done (lambda (_) (harness-shutdown owner))))
      (harness--finish t)
      (should-not harness-owner)
      (should-not harness-latest)
      (should-not harness-job))))

(ert-deftest harness-tool-encoding-failure-is-private-and-answered-once ()
  (let ((agent (harness-acp-agent '("true"))) pending sent
        (serialize (symbol-function 'json-serialize))
        (secret (make-string 12000 ?z)))
    (setf (harness-acp-agent-servers agent)
          (list (list "fixture" (list :name "search"
                                      :call (lambda (_args done) (setq pending done))))))
    (cl-letf (((symbol-function 'harness-acp-live-p) (lambda (_) t))
              ((symbol-function 'process-send-string) (lambda (_proc text) (push text sent)))
              ((symbol-function 'json-serialize)
               (lambda (packet)
                 (if (plist-get (plist-get packet :result) :result)
                     (signal 'wrong-type-argument (list 'json-value-p secret))
                   (funcall serialize packet)))))
      (harness-acp--serve agent 77
                               '(:serverId "fixture" :method "tools/call" :params (:name "search")))
      (funcall pending secret)
      (funcall pending "duplicate")
      (should (= 1 (length sent)))
      (should (< (length (car sent)) 200))
      (let ((packet (json-parse-string (car sent) :object-type 'plist)))
        (should (= (plist-get packet :id) 77))
        (should (= (plist-get (plist-get (plist-get packet :result) :error) :code) -32603))))))

(ert-deftest harness-event-error-does-not-echo-data ()
  (let ((secret "PRIVATE-TOOL-PAYLOAD") shown)
    (cl-letf (((symbol-function 'harness-acp--dispatch)
               (lambda (&rest _) (signal 'wrong-type-argument (list 'json-value-p secret))))
              ((symbol-function 'message)
               (lambda (fmt &rest args) (setq shown (apply #'format fmt args)))))
      (harness-acp--deliver nil nil)
      (should (string-match-p "wrong-type-argument" shown))
      (should-not (string-search secret shown)))))

(ert-deftest harness-permissions-limit-one-application ()
  "Without an entry an agent is free; an entry narrows its own application."
  (let ((harness-permissions nil))
    (should (equal (harness-permissions-command 'chat '("elmee" "--acp")) '("elmee" "--acp")))
    (should-not (harness-permission 'chat :confirm)))
  (let ((harness-permissions '((wiki :tools ("a" "b")) (t :confirm t))))
    (should (equal (harness-permissions-command 'wiki '("elmee")) '("elmee" "--tools" "a,b")))
    (should-not (harness-permission 'wiki :confirm))
    (should (harness-permission 'chat :confirm))
    (should (equal (harness-permissions-command 'chat '("elmee")) '("elmee")))))

(provide 'harness-tests)
;;; harness-tests.el ends here
