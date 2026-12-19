;;; harness-acp.el --- Agent Client Protocol client for elmee -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A client for the Agent Client Protocol (https://agentclientprotocol.com)
;; as the elmee agent serves it with `elmee --acp': JSON-RPC 2.0, one
;; message per line, over the stdio of one warm process.
;;
;; Two objects.  An *agent* is that process: started lazily, greeted
;; once, and able to hold any number of conversations.  A *session* is
;; one conversation in one directory, with the callbacks that receive
;; what the agent says in it.  Nothing here blocks: every answer arrives
;; through a callback, on Emacs's own event loop.
;;
;;   (setq agent (harness-acp-agent '("elmee" "--acp")))
;;   (setq session (harness-acp-open agent "~/project/"
;;                                 :on-text (lambda (delta) ...)
;;                                 :on-done (lambda (stop-reason) ...)))
;;   (harness-acp-prompt session "Refactor foo.el")
;;
;; The handlers a session may attach, all optional:
;;
;;   :on-text TEXT          a piece of the answer
;;   :on-thought TEXT       a piece of the model's reasoning
;;   :on-user TEXT          a past prompt, while a resumed session replays
;;   :on-tool CALL          a tool call starting (the update, as a plist)
;;   :on-tool-update CALL   that call ending
;;   :on-plan ENTRIES       the agent's plan, whenever it changes
;;   :on-usage USED SIZE    tokens in the context, and the window's size
;;   :on-commands LIST      what `/name' may be typed: (NAME . DESCRIPTION)
;;   :on-options OPTIONS    what can be chosen for the session (the model)
;;   :on-title TITLE        what the conversation is about
;;   :on-notice SEVERITY TITLE  something to know that is not the conversation
;;   :on-compaction STATUS  the context being summarized: "in_progress",
;;                          then "completed" or "failed"
;;   :on-child ID TITLE STATE   an agent this one started: "running", "idle"
;;   :on-child-tool TITLE CALL  a tool call of such a child
;;   :on-ask PARAMS REPLY   the agent asks a question; call REPLY with a
;;                          plist of answers, or nil to decline
;;   :permission CALL       `allow', `ask' or `deny' for a tool call the
;;                          agent asks leave for; asking goes to :on-ask
;;   :mcp-servers LIST      more MCP servers for the agent, as ACP has them
;;   :on-done STOP-REASON   the turn ended ("end_turn", "cancelled", ...)
;;   :on-fail MESSAGE CODE  a request was refused
;;   :on-exit               the agent process died
;;
;; Beside the handlers, `:tools' gives the agent things to call in this
;; Emacs.  Each is a plist of `:name', `:description', `:schema' (a JSON
;; schema, as a plist) and `:call', a function of the arguments and of a
;; function to answer with — a text, and non-nil when it is a failure.
;; They are served over the connection that is already there: the
;; session names Emacs as an MCP server the client itself is, so there is
;; no process to start and no port to open.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defcustom harness-acp-worker nil
  "Use the bundled Python 3 stream worker for new processes on POSIX.
It groups text deltas before Emacs allocates their JSON objects.
Other messages go through unchanged.  Requires a local Python 3."
  :type 'boolean :group 'harness)

(defun harness-acp--command (agent)
  "Compose AGENT's command line without invoking a shell."
  (let ((argv (harness-acp-agent-command agent)))
    (if (not harness-acp-worker) argv
      (let ((worker (expand-file-name "harness-worker.py"
                                      (file-name-directory
                                       (locate-library "harness-acp")))))
        (unless (and (not (memq system-type '(windows-nt ms-dos)))
                     (file-readable-p worker) (executable-find "python3"))
          (user-error "The optional ACP worker needs Python 3 and its POSIX script"))
        (append (list "python3" "-I" "-S" worker) argv)))))

(cl-defstruct (harness-acp-agent (:constructor harness-acp--make-agent) (:copier nil))
  "One agent process, and what is known about it."
  command proc
  ;; Pieces of a line still arriving, newest first.
  acc inbox incoming offset pump eof
  stderr (next-id 0) pending
  ;; nil before the handshake, `greeting' during it, t after.
  ready
  ;; Thunks waiting for the handshake.
  waiting
  ;; Open sessions, as (ID . SESSION), and the ones still being opened,
  ;; which have no id to be found by yet.
  sessions opening
  ;; Tools sessions offered, as (SERVER-ID . TOOLS), and how many sessions
  ;; have offered any, which is what keeps the ids apart.
  servers (served 0)
  ;; Agents a session started, as (ID SESSION . TITLE): each speaks under an
  ;; id of its own, and what it says belongs to the session that started it.
  children
  ;; The ways to sign in this agent offered, as the handshake listed them.
  auth-methods capabilities extensions)

(cl-defstruct (harness-acp-session (:constructor harness-acp--make-session) (:copier nil))
  "One conversation with an agent, in one directory."
  agent directory id handlers
  ;; nil before it is opened, `opening' meanwhile, t after.
  state
  ;; The id its tools are served under, when it has tools.
  server
  ;; Thunks waiting for it to open.
  waiting
  ;; A conversation to reopen instead of starting one, and whether what was
  ;; said in it should be played back through the handlers.
  resume replay generation place turn jobs)

(defconst harness-acp-auth-required -32000
  "The protocol's error code for \"sign in first\".")

;;;; The agent process

(defun harness-acp-agent (&optional command)
  "Return an agent that will run COMMAND, an argv list, when first needed."
  (harness-acp--make-agent :command (or command '("elmee" "--acp"))))

(defun harness-acp-live-p (agent)
  "Return non-nil when AGENT has a live process."
  (and agent
       (harness-acp-agent-proc agent)
       (process-live-p (harness-acp-agent-proc agent))))

(defun harness-acp-shutdown (agent)
  "End the process of AGENT.  Its sessions reopen when next used."
  (when (harness-acp-live-p agent)
    (delete-process (harness-acp-agent-proc agent))))

(defun harness-acp-stderr (agent &optional lines)
  "Return the last LINES (default 10) AGENT wrote to stderr, or nil.
Stderr is kept apart from the protocol stream, so a process that dies
at startup has a readable reason."
  (when-let* ((log (and agent (harness-acp-agent-stderr agent)))
              (text (cdr-safe log)))
    (with-temp-buffer
      (insert text)
      (forward-line (- (or lines 10)))
      (let ((tail (string-trim (buffer-substring-no-properties (point) (point-max)))))
        (unless (string-empty-p tail) tail)))))

(defun harness-acp-exit-reason (agent)
  "Describe how AGENT exited without copying diagnostics into activity logs."
  (let ((proc (harness-acp-agent-proc agent)))
    (pcase (and (processp proc) (process-status proc))
      ('signal (format "Agent terminated by signal %d" (process-exit-status proc)))
      ('exit (format "Agent exited with code %d" (process-exit-status proc)))
      (_ "Agent exited"))))

(defun harness-acp--diagnostics (log)
  "Drain stderr into bounded LOG independently of the editor's buffers."
  ;; A nil :buffer makes a new named buffer on Emacs 30.  Detach explicitly.
  (let ((pipe (make-pipe-process
               :name "harness-acp-stderr" :buffer (current-buffer)
               :noquery t :coding 'utf-8-unix :sentinel #'ignore
               :filter (lambda (_proc chunk)
                         (let ((text (concat (cdr log) chunk)))
                           (setcdr log (if (> (length text) 16384)
                                           (substring text -16384) text)))))))
    (set-process-buffer pipe nil)
    pipe))

(defvar harness-acp--ready nil "FIFO of agents with work in this event loop.")
(defvar harness-acp--timer nil "Single scheduler shared by all agents.")

(defun harness-acp--launch (log &rest options)
  "Start a process with OPTIONS and release the LOG pipe on startup failure."
  (let ((pipe (harness-acp--diagnostics log)) proc)
    (unwind-protect
        (setq proc (apply #'make-process :stderr pipe options))
      (unless proc (delete-process pipe)))))

(defun harness-acp--start (agent)
  "Start the process of AGENT and greet it."
  (setq harness-acp--ready (delq agent harness-acp--ready))
  (setf (harness-acp-agent-pump agent) nil
        (harness-acp-agent-inbox agent) nil
        (harness-acp-agent-incoming agent) nil
        (harness-acp-agent-offset agent) 0
        (harness-acp-agent-eof agent) nil)
  ;; Each process owns its tail.  A late write cannot reach a new session.
  (let ((log (cons 'stderr "")))
    (setf (harness-acp-agent-stderr agent) log)
    (setf (harness-acp-agent-acc agent) nil
          (harness-acp-agent-next-id agent) 0
          (harness-acp-agent-pending agent) nil
          (harness-acp-agent-ready agent) 'greeting
          (harness-acp-agent-proc agent)
          (harness-acp--launch log
           :name "harness-acp" :buffer nil :noquery t :connection-type 'pipe
           :coding 'utf-8-unix
           :command (harness-acp--command agent)
           :filter (lambda (proc string)
                     (when (eq proc (harness-acp-agent-proc agent))
                       (harness-acp--enqueue agent string)))
           :sentinel (lambda (proc _event)
                       (when (eq proc (harness-acp-agent-proc agent))
                         (if (harness-acp-agent-pump agent)
                             (setf (harness-acp-agent-eof agent) proc)
                           (harness-acp--sentinel agent proc))))))
    (harness-acp--request
     agent "initialize"
     ;; Saying a form can be shown is what lets the agent ask a question
     ;; instead of guessing: without it every question is cancelled unasked.
     ;; The rest is what else may be sent: none of it arrives unasked.
     '(:protocolVersion 1
                        :clientCapabilities (:elicitation (:form nil)
                                                          :session (:compaction nil :notices nil)
                                                          :subagents nil)
                        :clientInfo (:name "emacs-harness.el" :version "0.3.0"))
     (lambda (result err)
       (if err
           (harness-acp--fail-all agent (harness-acp--reason err "initialize refused"))
         (setf (harness-acp-agent-capabilities agent) (plist-get result :agentCapabilities)
               (harness-acp-agent-extensions agent) (plist-get result :_meta)
               (harness-acp-agent-auth-methods agent)
               (append (plist-get result :authMethods) nil)
               (harness-acp-agent-ready agent) t)
         (let ((waiting (nreverse (harness-acp-agent-waiting agent))))
           (setf (harness-acp-agent-waiting agent) nil)
           (mapc #'funcall waiting)))))))

(defun harness-acp--when-ready (agent thunk)
  "Call THUNK once AGENT is running and greeted, starting it if need be."
  (if (and (harness-acp-live-p agent) (eq (harness-acp-agent-ready agent) t))
      (funcall thunk)
    (push thunk (harness-acp-agent-waiting agent))
    (unless (harness-acp-live-p agent)
      (condition-case err
          (harness-acp--start agent)
        ((error quit)
         (setf (harness-acp-agent-waiting agent)
               (delq thunk (harness-acp-agent-waiting agent))
               (harness-acp-agent-ready agent) nil)
         (signal (car err) (cdr err)))))))

(defun harness-acp--end-jobs (session)
  "Revoke SESSION's deferred tools and stop its outstanding read jobs."
  (let ((jobs (harness-acp-session-jobs session)))
    (setf (harness-acp-session-jobs session) nil
          (harness-acp-session-turn session) nil)
    (dolist (cancel jobs)
      (condition-case err (funcall cancel)
        (error (message "Tool cleanup: %s" (error-message-string err)))))))

(defun harness-acp--sentinel (agent proc)
  "Tell every session of AGENT that PROC, its process, has died.
The sessions are kept: each remembers the conversation it held and
reopens it — without replaying it — the next time it is used."
  (when (and (not (process-live-p proc))
             (eq proc (harness-acp-agent-proc agent)))
    (let ((sessions (harness-acp--held agent)))
      (setf (harness-acp-agent-ready agent) nil
            (harness-acp-agent-waiting agent) nil
            (harness-acp-agent-pending agent) nil
            (harness-acp-agent-children agent) nil
            (harness-acp-agent-servers agent) nil
            (harness-acp-agent-opening agent) nil
            (harness-acp-agent-sessions agent) nil)
      (dolist (session sessions)
        (harness-acp--end-jobs session)
        (setf (harness-acp-session-resume session)
              (or (harness-acp-session-id session)
                  (harness-acp-session-resume session))
              (harness-acp-session-replay session) nil
              (harness-acp-session-turn session) nil
              (harness-acp-session-generation session) nil
              (harness-acp-session-state session) nil
              (harness-acp-session-waiting session) nil)
        (harness-acp--fire session :on-exit)))))

(defun harness-acp--held (agent)
  "Return the sessions of AGENT, both open and still being opened.
A process that dies before it answered its first request has only the
second kind, and they are the ones left waiting if nobody tells them."
  (cl-remove-duplicates
   (append (mapcar #'cdr (harness-acp-agent-sessions agent))
           (harness-acp-agent-opening agent)) :test #'eq))

(defun harness-acp--fail-all (agent message)
  "Report MESSAGE to every session waiting on AGENT."
  (let ((sessions (harness-acp--held agent)))
    (setf (harness-acp-agent-waiting agent) nil
          (harness-acp-agent-opening agent) nil)
    (dolist (session sessions)
      (unless (eq (harness-acp-session-state session) t)
        (setf (harness-acp-session-state session) nil
              (harness-acp-session-waiting session) nil))
      (harness-acp--fire session :on-fail message nil))
    (harness-acp-shutdown agent)))

;;;; The wire

(define-error 'harness-acp-encoding-error "Could not encode an ACP message")

(defun harness-acp-text (value)
  "Return VALUE as editor text, decoding UTF-8 byte strings exactly once."
  (if (multibyte-string-p value) value (decode-coding-string value 'utf-8-unix)))

(defvar harness-acp-incoming-functions nil
  "Functions of an agent and a message it sent, before it is acted on.
One that returns non-nil has dealt with the message, and nothing else
sees it: a package can serve a method of its own this way.")

(defvar harness-acp-outgoing-functions nil
  "Functions of an agent and a message about to be sent to it.
One may return a changed message, which is sent instead; nil keeps it.")

;;;###autoload
(define-minor-mode harness-acp-log-mode
  "Record every message to and from agents in the buffer *Harness ACP*."
  :global t :group 'harness
  (dolist (hook '(harness-acp-incoming-functions harness-acp-outgoing-functions))
    (if harness-acp-log-mode
        (add-hook hook #'harness-acp--log)
      (remove-hook hook #'harness-acp--log))))

(defun harness-acp--log (_agent message)
  "Append MESSAGE to the protocol log; keep it as it is."
  (with-current-buffer (get-buffer-create "*Harness ACP*")
    (save-excursion
      (goto-char (point-max))
      (insert (format-time-string "%T ")
              (condition-case nil (json-serialize message) (error "<unencodable>"))
              "\n")))
  nil)

(defun harness-acp-clean (text)
  "Return TEXT without control characters other than tab and newline.
Bidirectional overrides go too: what an agent writes cannot reorder
what is shown."
  (replace-regexp-in-string "[\0-\10\13-\37\177\u202a-\u202e\u2066-\u2069]" "" text t t))

(defun harness-acp--send (agent message)
  "Send plist MESSAGE to AGENT as one JSON line."
  (dolist (function harness-acp-outgoing-functions)
    (setq message (or (funcall function agent message) message)))
  ;; A JSON type error can carry the entire payload in its error data.
  (let ((json (condition-case nil (json-serialize message)
                (error (signal 'harness-acp-encoding-error nil)))))
    (process-send-string (harness-acp-agent-proc agent) (concat json "\n"))))

(defun harness-acp--request (agent method params handler)
  "Send METHOD with PARAMS to AGENT; HANDLER gets (RESULT ERROR)."
  (let ((id (cl-incf (harness-acp-agent-next-id agent))))
    (push (cons id handler) (harness-acp-agent-pending agent))
    (condition-case err
        (harness-acp--send agent (list :jsonrpc "2.0" :id id
                                             :method method :params params))
      (error
       (when-let* ((entry (assq id (harness-acp-agent-pending agent))))
         (setf (harness-acp-agent-pending agent)
               (delq entry (harness-acp-agent-pending agent)))
         (funcall handler nil (list :message (error-message-string err))))))))

(defun harness-acp--reason (err fallback)
  "Return the message of ERR, a JSON-RPC error plist, or FALLBACK."
  (or (plist-get err :message) fallback))

(defun harness-acp--schedule ()
  "Arrange one short processing slice for all busy agents."
  (when (and harness-acp--ready (not harness-acp--timer))
    (setq harness-acp--timer
          (run-at-time 0.001 nil #'harness-acp--tick))))

(defun harness-acp--tick ()
  "Give busy agents a fair share of a single time budget."
  (let ((deadline (+ (float-time) 0.003)))
    (unwind-protect
        (when harness-acp--ready
          ;; Always advance one agent, then yield to pending input.
          (harness-acp--drain (pop harness-acp--ready) deadline)
          (while (and harness-acp--ready (< (float-time) deadline)
                      (not (input-pending-p)))
            (harness-acp--drain (pop harness-acp--ready) deadline)))
      (setq harness-acp--timer nil)
      (harness-acp--schedule))))

(defun harness-acp--enqueue (agent chunk)
  "Queue CHUNK from AGENT without decoding it inside the filter."
  (when chunk (push chunk (harness-acp-agent-incoming agent)))
  (unless (harness-acp-agent-pump agent)
    (setf (harness-acp-agent-pump agent) t)
    (setq harness-acp--ready (nconc harness-acp--ready (list agent)))
    (harness-acp--schedule)))

(defun harness-acp--read-line (agent)
  "Consume at most one line or fragment from AGENT's pending input."
  (unless (harness-acp-agent-inbox agent)
    (setf (harness-acp-agent-inbox agent)
          (nreverse (harness-acp-agent-incoming agent))
          (harness-acp-agent-incoming agent) nil))
  (let* ((chunk (car (harness-acp-agent-inbox agent)))
         (from (or (harness-acp-agent-offset agent) 0))
         (to (string-search "\n" chunk from)))
    (push (if (and (zerop from) (or (not to) (= (1+ to) (length chunk))))
              (if to (substring chunk 0 to) chunk)
            (substring chunk from to))
          (harness-acp-agent-acc agent))
    (if (and to (< (1+ to) (length chunk)))
        (setf (harness-acp-agent-offset agent) (1+ to))
      (pop (harness-acp-agent-inbox agent))
      (setf (harness-acp-agent-offset agent) 0))
    (when to
      (let ((pieces (harness-acp-agent-acc agent)))
        (setf (harness-acp-agent-acc agent) nil)
        (ignore-errors
          (json-parse-string (if (cdr pieces) (apply #'concat (nreverse pieces)) (car pieces))
                             :object-type 'plist :null-object nil :false-object nil))))))

(defun harness-acp--deliver (agent message)
  "Dispatch MESSAGE from AGENT without losing later lines on error."
  (condition-case err
      (unless (run-hook-with-args-until-success 'harness-acp-incoming-functions agent message)
        (harness-acp--dispatch agent message))
    (error (message "Harness: agent event failed (%s)" (car err)))))

(defun harness-acp--pending-input-p (agent)
  "Whether AGENT still has input to process."
  (or (harness-acp-agent-inbox agent)
      (harness-acp-agent-incoming agent)))

(defun harness-acp--drain (agent deadline)
  "Deliver a bounded slice from AGENT up to DEADLINE, joining text deltas.
Protocol replies and tool calls are barriers.  Leave time for input and
other agents between slices.  One large message is still indivisible."
  (let ((budget 96)
        batch id parts)
    (cl-labels
        ((flush ()
           (when batch
             (let* ((params (plist-get batch :params))
                    (body (plist-get (plist-get params :update) :content)))
               (plist-put body :text (apply #'concat (nreverse parts)))
               (harness-acp--deliver agent batch)
               (setq batch nil parts nil id nil)))))
      (unwind-protect
          (while (and (harness-acp--pending-input-p agent)
                      (> budget 0) (or (= budget 96) (< (float-time) deadline)))
            (cl-decf budget)
            (when-let* ((msg (harness-acp--read-line agent)))
              (let* ((params (plist-get msg :params))
                     (update (plist-get params :update))
                     (content (plist-get update :content))
                     (text (and (equal (plist-get msg :method) "session/update")
                                (equal (plist-get update :sessionUpdate) "agent_message_chunk")
                                (equal (plist-get content :type) "text")
                                (plist-get content :text)))
                     (key (and (stringp text)
                               (cons (plist-get params :sessionId)
                                     (plist-get update :messageId)))))
                (unless (equal key id) (flush))
                (if key (progn (setq id key batch msg) (push text parts))
                  (harness-acp--deliver agent msg)))))
        (flush)
        (setf (harness-acp-agent-pump agent) nil)
        (cond ((harness-acp--pending-input-p agent)
               (harness-acp--enqueue agent nil))
              ((harness-acp-agent-eof agent)
               (harness-acp--sentinel agent (harness-acp-agent-eof agent))))))))

(defun harness-acp--dispatch (agent message)
  "Act on one MESSAGE from AGENT.
An answer settles the request it answers; a `session/update' goes to
the session it names; a question is put to that session; anything else
the agent asks for is declined, since nothing else was offered."
  (let ((id (plist-get message :id))
        (method (plist-get message :method))
        (params (plist-get message :params)))
    (cond
     ((and id (not method))
      (when-let* ((cell (assq id (harness-acp-agent-pending agent))))
        (setf (harness-acp-agent-pending agent)
              (delq cell (harness-acp-agent-pending agent)))
        (funcall (cdr cell)
                 (plist-get message :result) (plist-get message :error))))
     ((equal method "session/update")
      (let ((id (plist-get params :sessionId))
            (update (plist-get params :update)))
        (if-let* ((session (harness-acp--session agent id)))
            (harness-acp--update session update)
          ;; Not a session held here: perhaps a child of one, whose tool
          ;; calls are the part of its work worth watching.
          (when-let* ((child (cdr (assoc id (harness-acp-agent-children agent)))))
            (when (equal (plist-get update :sessionUpdate) "tool_call")
              (harness-acp--fire (car child) :on-child-tool (cdr child) update))))))
     ((and id (equal method "elicitation/create"))
      (harness-acp--ask agent id params))
     ((and id (equal method "session/request_permission"))
      (harness-acp--permit agent id params))
     ((and id (equal method "mcp/message"))
      (harness-acp--serve agent id params))
     (id
      (harness-acp--send agent (list :jsonrpc "2.0" :id id
                                           :error '(:code -32601
                                                          :message "not supported")))))))

(defun harness-acp--session (agent id)
  "Return the session of AGENT known by ID, or nil."
  (cdr (assoc id (harness-acp-agent-sessions agent))))

(defun harness-acp--ask (agent id params &optional answer)
  "Put the question in PARAMS to its session; answer request ID of AGENT.
A session with nobody to ask, or one that declines, cancels it — which
the agent takes as \"decide for yourself\", not as a failure.  ANSWER,
when given, gets the answers (or nil) instead of the agent."
  (let* ((form (plist-get (plist-get params :mode) :form))
         (session (harness-acp--session
                   agent (plist-get (plist-get form :scope) :sessionId)))
         (reply (or answer
                    (lambda (answers)
                      (harness-acp--send
                       agent
                       (list :jsonrpc "2.0" :id id
                             :result (if answers
                                         (list :action "accept" :content answers)
                                       '(:action "cancel"))))))))
    (if (and session (plist-get (harness-acp-session-handlers session) :on-ask))
        (harness-acp--fire session :on-ask params reply)
      (funcall reply nil))))

(defun harness-acp--permit (agent id params)
  "Answer request ID of AGENT for leave to make the tool call in PARAMS.
The session's `:permission' decides; without one the call is allowed.
Asking puts the agent's own options to the person as a question."
  (let* ((session (harness-acp--session agent (plist-get params :sessionId)))
         (call (plist-get params :toolCall))
         (options (append (plist-get params :options) nil))
         (pick (lambda (&rest kinds)
                 (seq-some (lambda (kind)
                             (cl-find kind options :test #'equal
                                      :key (lambda (o) (plist-get o :kind))))
                           kinds)))
         (reply (lambda (option)
                  (harness-acp--send
                   agent (list :jsonrpc "2.0" :id id
                               :result (list :outcome
                                             (if option
                                                 (list :outcome "selected"
                                                       :optionId (plist-get option :optionId))
                                               '(:outcome "cancelled"))))))))
    (pcase (and session
                (harness-acp--fire session :permission
                                   (list :kind (plist-get call :kind)
                                         :title (harness-acp-clean (or (plist-get call :title) "")))))
      ('deny (funcall reply (funcall pick "reject_once" "reject_always")))
      ('ask (harness-acp--ask
          agent nil
          (list :mode (list :form
                            (list :scope (list :sessionId (plist-get params :sessionId))
                                  :requestedSchema
                                  (list :properties
                                        (list :choice
                                              (list :description
                                                    (format "Allow: %s?" (harness-acp-clean
                                                                          (or (plist-get call :title) "a tool call")))
                                                    :enum (vconcat (mapcar (lambda (o) (plist-get o :name))
                                                                           options))))))))
          (lambda (answers)
            (funcall reply (cl-find (plist-get answers :choice) options :test #'equal
                                    :key (lambda (o) (plist-get o :name)))))))
      (_ (funcall reply (funcall pick "allow_once" "allow_always"))))))

(defvar harness-acp-tool-session nil
  "Session that owns the tool currently being scheduled.")

(defun harness-acp--serve (agent id params)
  "Answer request ID of AGENT: an MCP request, in PARAMS, for a session's tools.
Listing them and calling one are all a tool needs.  A call is answered
when the tool answers, which may be later: nothing is waited for here."
  (let* ((harness-acp-tool-session
          (cl-find (plist-get params :serverId) (harness-acp--held agent)
                   :key #'harness-acp-session-server :test #'equal))
         (tools (cdr (assoc (plist-get params :serverId)
                            (harness-acp-agent-servers agent))))
         (asked (plist-get params :params))
         (tool (cl-find (plist-get asked :name) tools :test #'equal
                        :key (lambda (tool) (plist-get tool :name))))
         (process (harness-acp-agent-proc agent))
         (answered nil)
         (answer (lambda (result)
                   (when (and (not answered)
                              (eq process (harness-acp-agent-proc agent))
                              (harness-acp-live-p agent))
                     (setq answered t)
                     (condition-case nil
                         (harness-acp--send
                          agent (list :jsonrpc "2.0" :id id :result result))
                       (harness-acp-encoding-error
                        ;; No bytes were sent. Settle this request without echoing private data.
                        (harness-acp--send
                         agent (list :jsonrpc "2.0" :id id
                                     :result '(:error (:code -32603 :message "Cannot encode tool result")))))))))
         (said (lambda (text &optional failed)
                 (funcall answer
                          `(:result (:content [(:type "text" :text ,(harness-acp-text text))]
                                              :isError ,(if failed t :false)))))))
    (pcase (plist-get params :method)
      ("tools/list"
       (funcall
        answer
        (list :result
              (list :tools
                    (vconcat
                     (mapcar (lambda (tool)
                               (list :name (plist-get tool :name)
                                     :description (plist-get tool :description)
                                     :inputSchema (plist-get tool :schema)))
                             tools))))))
      ((and "tools/call" (guard tool))
       (condition-case err
           (funcall (plist-get tool :call) (plist-get asked :arguments) said)
         (error (funcall said (error-message-string err) t))))
      (method
       (funcall answer `(:error (:code -32601 :message ,method)))))))

(defun harness-acp--update (session update)
  "Translate one `session/update' UPDATE into the handlers of SESSION."
  (let ((text (lambda () (harness-acp-clean (or (plist-get (plist-get update :content) :text) "")))))
    (pcase (plist-get update :sessionUpdate)
      ("agent_message_chunk" (harness-acp--fire session :on-text (funcall text)))
      ("agent_thought_chunk" (harness-acp--fire session :on-thought (funcall text)))
      ("user_message_chunk" (harness-acp--fire session :on-user (funcall text)))
      ("tool_call" (harness-acp--fire session :on-tool update))
      ("tool_call_update" (harness-acp--fire session :on-tool-update update))
      ("plan" (harness-acp--fire session :on-plan
                                       (append (plist-get update :entries) nil)))
      ("usage_update"
       (harness-acp--fire session :on-usage
                                (plist-get update :used) (plist-get update :size)))
      ("available_commands_update"
       (harness-acp--fire
        session :on-commands
        (mapcar (lambda (command)
                  (cons (plist-get command :name)
                        (or (plist-get command :description) "")))
                (plist-get update :availableCommands))))
      ("config_option_update"
       (harness-acp--fire session :on-options
                                (append (plist-get update :configOptions) nil)))
      ("session_info_update"
       (harness-acp--fire session :on-title (plist-get update :title)))
      ("notice"
       (harness-acp--fire session :on-notice
                                (plist-get update :severity) (plist-get update :title)))
      ("compaction_summary_chunk"
       (harness-acp--fire session :on-compaction "in_progress"))
      ("compaction_update"
       (harness-acp--fire session :on-compaction (plist-get update :status)))
      ("subagent_update" (harness-acp--child session update)))))

(defun harness-acp--child (session update)
  "Record the agent SESSION started that UPDATE is about, and tell SESSION.
The child is remembered for as long as it works, so that what it says
under its own id finds the session it belongs to."
  (let* ((agent (harness-acp-session-agent session))
         (id (plist-get update :sessionId))
         (state (plist-get (plist-get update :state) :state))
         (known (assoc id (harness-acp-agent-children agent)))
         (title (or (plist-get update :title) (cddr known) "agent")))
    (setf (harness-acp-agent-children agent)
          (delq known (harness-acp-agent-children agent)))
    (unless (equal state "idle")
      (push (cons id (cons session title)) (harness-acp-agent-children agent)))
    (harness-acp--fire session :on-child id title state)))

(defun harness-acp--fire (session key &rest args)
  "Call the KEY handler of SESSION with ARGS, when one is attached."
  (when-let* ((fn (plist-get (harness-acp-session-handlers session) key)))
    (apply fn args)))

;;;; Sessions

(defun harness-acp-open (agent directory &rest handlers)
  "Return a conversation with AGENT in DIRECTORY, with HANDLERS attached.
Nothing is started until it is first used.  Among HANDLERS (see the
commentary of this file), `:resume ID' reopens the conversation ID
names.  Use `:replay skip' to resume without replay, `:server-name'
to namespace tools, `:system-prompt' for instructions and `:config'
for the initial model and reasoning options."
  (harness-acp--make-session
   :agent agent
   :directory (directory-file-name (expand-file-name directory))
   :handlers handlers
   :resume (plist-get handlers :resume)
   :replay (and (plist-get handlers :resume)
                (not (eq (plist-get handlers :replay) 'skip)))))

(defun harness-acp-ensure (session thunk)
  "Call THUNK once SESSION is open, opening it if need be."
  (if (eq (harness-acp-session-state session) t)
      (funcall thunk)
    (push thunk (harness-acp-session-waiting session))
    (unless (harness-acp-session-state session)
      (let ((token (list 'opening)))
        (setf (harness-acp-session-generation session) token
              (harness-acp-session-state session) 'opening)
        (push session (harness-acp-agent-opening (harness-acp-session-agent session)))
        (condition-case err
            (harness-acp--when-ready
             (harness-acp-session-agent session)
             (lambda ()
               (when (eq token (harness-acp-session-generation session))
                 (harness-acp--open session))))
          ((error quit)
           (when (eq token (harness-acp-session-generation session))
             (harness-acp-close session))
           (signal (car err) (cdr err))))))))

(defun harness-acp--build-open-params (session &optional resuming)
  "Construct JSON-RPC params to open SESSION (with RESUMING session id)."
  (let* ((h (harness-acp-session-handlers session))
         (tools (plist-get h :tools))
         (sys (plist-get h :system-prompt))
         (dirs (delq nil
                     (mapcar (lambda (d)
                               (when (and (stringp d) (file-directory-p (expand-file-name d)))
                                 (directory-file-name (expand-file-name d))))
                             (plist-get h :additional-directories))))
         (mcp (vconcat (and tools
                            (list (list :type "acp" :name (or (plist-get h :server-name) "emacs")
                                        :serverId (harness-acp-session-server session))))
                       (plist-get h :mcp-servers)))
         (params (list :cwd (harness-acp-session-directory session)
                       :mcpServers mcp)))
    (when resuming
      (setq params (append params (list :sessionId resuming))))
    (when (and (stringp sys) (not (string-empty-p sys)))
      (setq params (append params
                           (list :systemPrompt
                                 (list :mode "append"
                                       :content (vector (list :type "text" :text sys)))))))
    (when dirs
      (setq params (append params (list :additionalDirectories (vconcat dirs)))))
    params))

(defun harness-acp--configure (session options thunk)
  "Set OPTIONS, a plist of config ids and values, on SESSION; then run THUNK."
  (let ((generation (harness-acp-session-generation session)))
    (cond ((null options) (funcall thunk))
          ((null (cadr options)) (harness-acp--configure session (cddr options) thunk))
          (t (harness-acp--request
              (harness-acp-session-agent session) "session/set_config_option"
              (list :sessionId (harness-acp-session-id session)
                    :configId (substring (symbol-name (car options)) 1)
                    :value (cadr options))
              (lambda (_result err)
                (when (and (eq (harness-acp-session-state session) 'opening)
                           (eq generation (harness-acp-session-generation session)))
                  (if err
                      (harness-acp--refused session err "Configuration rejected")
                    (harness-acp--configure session (cddr options) thunk)))))))))

(defun harness-acp--release (agent id)
  "Ask AGENT to release the server session ID without deleting its history."
  (when (and id (harness-acp-live-p agent)
             (plist-member (plist-get (harness-acp-agent-capabilities agent)
                                      :sessionCapabilities) :close))
    (harness-acp--request agent "session/close" (list :sessionId id) #'ignore)))

(defun harness-acp--refused (session err fallback)
  "Release SESSION and report ERR using FALLBACK when needed."
  (harness-acp-close session)
  (harness-acp--fire session :on-fail
                           (harness-acp--reason err fallback)
                           (plist-get err :code)))

(defun harness-acp--open (session)
  "Register tools and open SESSION after the handshake."
  (let* ((agent (harness-acp-session-agent session))
         (token (harness-acp-session-generation session))
         (opts (harness-acp-session-handlers session))
         (tools (plist-get opts :tools))
         (caps (harness-acp-agent-capabilities agent))
         (resume (harness-acp-session-resume session))
         (method (cond ((not resume) "session/new")
                       ((harness-acp-session-replay session) "session/load")
                       (t "session/resume"))))
    (cond
     ((and tools (not (plist-get (plist-get caps :mcpCapabilities) :acp)))
      (harness-acp--refused session nil "Agent lacks MCP over ACP"))
     (t
      (when tools
        (let ((server (format "%s-%d" (or (plist-get opts :server-name) "emacs")
                              (cl-incf (harness-acp-agent-served agent)))))
          (setf (harness-acp-session-server session) server)
          (push (cons server tools) (harness-acp-agent-servers agent))))
      (when resume
        ;; A load may replay events before returning its result.
        (setf (harness-acp-session-id session) resume)
        (push (cons resume session) (harness-acp-agent-sessions agent)))
      (harness-acp--fire session :on-stage (if resume "Resuming" "Opening"))
      (harness-acp--request
       agent method (harness-acp--build-open-params session resume)
       (lambda (result err)
         (let ((id (or resume (plist-get result :sessionId))))
           (cond
            ((not (eq token (harness-acp-session-generation session)))
             (unless (or err (harness-acp--session agent id))
               (harness-acp--release agent id)))
            ((or err (not id))
             (setf (harness-acp-session-id session) nil)
             (harness-acp--refused session err "Session open failed"))
            (t
             (unless resume
               (setf (harness-acp-session-id session) id)
               (push (cons id session) (harness-acp-agent-sessions agent)))
             (setf (harness-acp-agent-opening agent)
                   (delq session (harness-acp-agent-opening agent)))
             (when-let* ((options (plist-get result :configOptions)))
               (harness-acp--fire session :on-options (append options nil)))
             (harness-acp--fire session :on-stage "Configuring")
             (harness-acp--configure
              session (plist-get opts :config)
              (lambda ()
                (let ((waiting (nreverse (harness-acp-session-waiting session))))
                  (setf (harness-acp-session-state session) t
                        (harness-acp-session-waiting session) nil)
                  (dolist (fn waiting)
                    (when (eq token (harness-acp-session-generation session))
                      (funcall fn)))))))))))))))

(defun harness-acp-prompt (session content)
  "Send CONTENT as the next turn of SESSION.
CONTENT is a string, or a list of content blocks: plists such as
\(:type \"text\" :text ...) and (:type \"resource\" :resource ...).
The turn's end arrives at `:on-done' with why it stopped; a refusal at
`:on-fail' with the message and its code."
  (let ((blocks (if (stringp content)
                    (list (list :type "text" :text content))
                  content)))
    (harness-acp-ensure
     session
     (lambda ()
       (setf (harness-acp-session-turn session) (list 'active))
       (harness-acp--fire session :on-stage "Working")
       (let ((token (harness-acp-session-generation session)))
         (harness-acp--request
          (harness-acp-session-agent session) "session/prompt"
          (list :sessionId (harness-acp-session-id session)
                :prompt (vconcat blocks))
          (lambda (result err)
            (when (eq token (harness-acp-session-generation session))
              (harness-acp--end-jobs session)
              (if err
                  (harness-acp--fire session :on-fail
                                           (harness-acp--reason err "the prompt was refused")
                                           (plist-get err :code))
                (harness-acp--fire session :on-done
                                         (or (plist-get result :stopReason) "end_turn")))))))))))

(defun harness-acp-cancel (session)
  "Stop the turn in flight on SESSION; it then ends as \"cancelled\"."
  (harness-acp--end-jobs session)
  (when (eq (harness-acp-session-state session) 'opening)
    (harness-acp-close session)
    (harness-acp--fire session :on-done "cancelled"))
  (when (and (eq (harness-acp-session-state session) t)
             (harness-acp-live-p (harness-acp-session-agent session)))
    (harness-acp--send (harness-acp-session-agent session)
                             (list :jsonrpc "2.0" :method "session/cancel"
                                   :params (list :sessionId
                                                 (harness-acp-session-id session))))))

(defun harness-acp-close (session)
  "End SESSION.  The agent forgets it; what was said stays on disk."
  (harness-acp--end-jobs session)
  (let ((agent (harness-acp-session-agent session)))
    (unless (memq session (harness-acp-agent-opening agent))
      (harness-acp--release agent (harness-acp-session-id session)))
    (setf (harness-acp-session-state session) nil
          (harness-acp-session-turn session) nil
          (harness-acp-session-generation session) nil
          (harness-acp-session-id session) nil
          (harness-acp-agent-children agent)
          (cl-remove session (harness-acp-agent-children agent) :key #'cadr)
          (harness-acp-session-waiting session) nil
          (harness-acp-agent-opening agent)
          (delq session (harness-acp-agent-opening agent))
          (harness-acp-agent-servers agent)
          (assoc-delete-all (harness-acp-session-server session)
                            (harness-acp-agent-servers agent))
          (harness-acp-agent-sessions agent)
          (rassq-delete-all session (harness-acp-agent-sessions agent)))))

(defun harness-acp-call (session method params callback)
  "Ask METHOD of SESSION with PARAMS, a plist, opening it if need be.
CALLBACK gets the result and nil, or nil and the reason it was refused.
This is how the rest of what a session can do is reached: steering a
turn (`_session/steering'), the conversation as a tree
\(`_session/history', `_session/rewind', `_session/checkout'), and
`session/load' to have it said again."
  (harness-acp-ensure
   session
   (lambda ()
     (harness-acp--request
      (harness-acp-session-agent session) method
      (append (list :sessionId (harness-acp-session-id session)) params)
      (lambda (result err)
        (funcall callback result (and err (harness-acp--reason err "refused"))))))))

(defun harness-acp-set (session option value callback)
  "Choose VALUE for OPTION (such as \"model\") on SESSION.
CALLBACK gets nil on success, or the reason it was refused."
  (harness-acp-call session "session/set_config_option"
                          (list :configId option :value value)
                          (lambda (_result reason) (funcall callback reason))))

;;;; What an agent can be asked apart from any session

(defun harness-acp-list (agent directory callback)
  "Ask AGENT for the conversations kept for DIRECTORY, newest first.
CALLBACK gets a list of plists with `:sessionId', `:title', `:updatedAt'
and `:prompts', or nil and a reason."
  (harness-acp--when-ready
   agent
   (lambda ()
     (harness-acp--request
      agent "session/list"
      (list :cwd (directory-file-name (expand-file-name directory)))
      (lambda (result err)
        (if err
            (funcall callback nil (harness-acp--reason err "could not list"))
          (funcall
           callback
           (mapcar (lambda (session)
                     (append session
                             (list :prompts
                                   (plist-get (plist-get (plist-get session :_meta)
                                                         :elmee)
                                              :prompts))))
                   (plist-get result :sessions))
           nil)))))))

(defun harness-acp--kept (agent method params callback)
  "Ask METHOD with PARAMS of AGENT, about a conversation kept on disk.
CALLBACK gets nil, or the reason it was refused."
  (harness-acp--when-ready
   agent
   (lambda ()
     (harness-acp--request
      agent method params
      (lambda (_result err)
        (funcall callback (and err (harness-acp--reason err "refused"))))))))

(defun harness-acp-delete (agent id callback)
  "Ask AGENT to delete the conversation ID; CALLBACK gets nil or a reason."
  (harness-acp--kept agent "session/delete" (list :sessionId id) callback))

(defun harness-acp-rename (agent id title callback)
  "Ask AGENT to call the conversation ID TITLE, open or not.
CALLBACK gets nil or a reason."
  (harness-acp--kept agent "session/set_title"
                           (list :sessionId id :title title) callback))

(defun harness-acp-sign-in (agent callback)
  "Sign AGENT in by the first way it offered; CALLBACK gets nil or a reason.
The agent does the signing in itself — for elmee, a browser — and
answers when it is over."
  (harness-acp--when-ready
   agent
   (lambda ()
     (if-let* ((method (car (harness-acp-agent-auth-methods agent))))
         (harness-acp--request
          agent "authenticate" (list :methodId (plist-get method :id))
          (lambda (_result err)
            (funcall callback (and err (harness-acp--reason err "refused")))))
       (funcall callback "this agent offers no way to sign in")))))

(provide 'harness-acp)
;;; harness-acp.el ends here
