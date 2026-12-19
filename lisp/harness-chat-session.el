;;; harness-chat-session.el --- ACP conversation and turn lifecycle -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; ACP conversation and turn lifecycle.  Loaded by the application entry point.
;;; Code:

(require 'harness-transcript)
(require 'harness-tools)
(require 'harness-review)

(defun harness-chat--recover (draft &optional uncertain)
  "Restore DRAFT, keeping any newer input separate.
An UNCERTAIN attempt always needs an explicit recovery action."
  (if (or uncertain harness-chat--attached (harness-chat--has-input))
      (progn
        (push draft harness-chat--recoveries)
        (harness-chat-note
         (if uncertain "Delivery unknown. Check before retrying · C-c C-u recover\n"
           "Earlier draft kept separately · C-c C-u recover\n") 'warning))
    (save-excursion (harness-chat--put-draft draft))
    (when (= (point) harness-chat--input) (goto-char (point-max)))))

(defun harness-chat-recover ()
  "Recover earlier input without sending, retaining current input for later."
  (interactive)
  (unless harness-chat--recoveries (user-error "No saved drafts in this conversation"))
  (let ((current (harness-chat--snapshot)) (old (pop harness-chat--recoveries)))
    (when (or (cadr current) (not (string-empty-p (car current))))
      (setq harness-chat--recoveries
            (append harness-chat--recoveries (list current))))
    (harness-chat--put-draft old)))

(defun harness-chat--settle (state &optional reason)
  "Finish the current submission with STATE and optional REASON."
  (let ((receipt harness-chat--delivery) (draft harness-chat--outgoing))
    (setq harness-chat--delivery nil harness-chat--outgoing nil)
    (when (and draft (memq state '(failed unknown)))
      (harness-chat--recover draft (eq state 'unknown)))
    (when receipt (harness-delivery-finish receipt state reason))))

(defun harness-chat-command ()
  "Return the argv that serves conversations: elmee in ACP mode."
  (append (list harness-elmee-program "--acp") harness-elmee-args))

(defun harness-chat-standard-p ()
  "Return non-nil for a normal chat without a custom profile."
  harness-chat--standard)

(defun harness-chat-available-p ()
  "Whether the chat can accept a new request without forwarding attachments."
  (and harness-chat--session
       (eq (harness-acp-session-state harness-chat--session) t)
       (not (harness-chat-busy-p)) (not harness-chat--attached)
       (not harness-chat--questions)))

(defun harness-chat--converse (resume)
  "Point this chat at a conversation: a new one, or the one RESUME names.
The buffer is emptied; a resumed conversation is played back into it."
  (when harness-chat--preparing (user-error "Preparation in progress"))
  (when harness-chat--session
    (setq harness-chat--recoveries
          (append harness-chat--steering harness-chat--recoveries)
          harness-chat--steering nil)
    (let ((id (harness-acp-session-id harness-chat--session)))
      (when harness-chat--input
        (let ((draft (harness-chat-input-text)))
          (setq harness-chat--drafts (assoc-delete-all id harness-chat--drafts))
          (when (or harness-chat--recoveries harness-chat--attached
                    (not (string-empty-p draft)))
            (push (list id draft harness-chat--attached harness-chat--recoveries
                        harness-chat--origin) harness-chat--drafts)))))
    (let ((old harness-chat--session))
      (setq harness-chat--session nil)
      (harness-acp-close old)))
  (setq harness-chat--recoveries nil harness-chat--origin nil)
  (harness-chat--clear (not resume))
  (when-let* ((draft (assoc resume harness-chat--drafts)))
    (setq harness-chat--drafts (assoc-delete-all resume harness-chat--drafts)
          harness-chat--attached (nth 2 draft)
          harness-chat--recoveries (nth 3 draft)
          harness-chat--origin (nth 4 draft))
    (harness-chat--replace-input (cadr draft)))
  (setq harness-chat--usage nil harness-chat--title nil)
  (let ((buffer (current-buffer)) session)
    (cl-flet ((in-chat (function)
                (lambda (&rest args)
                  (when (and (buffer-live-p buffer)
                             (eq session (buffer-local-value 'harness-chat--session buffer)))
                    (with-current-buffer buffer
                      (save-restriction (widen) (apply function args)))))))
      (setq session
            (harness-acp-open
             harness-chat--agent harness-chat--directory
             :resume resume
             ;; What the agent may ask of this Emacs, and do in it.
             :tools harness-chat--tools
             :owner buffer
             :confirm-risky (let ((app harness-chat--app))
                              (lambda () (harness-permission app :confirm)))
             :permission (in-chat (lambda (call)
                                    (harness-permission-decide
                                     harness-chat--app call harness-chat--trusted)))
             :mcp-servers (harness-permission harness-chat--app :mcp)
             :on-text (in-chat #'harness-chat--on-text)
             :on-thought (in-chat #'harness-chat--on-thought)
             :on-user (in-chat #'harness-chat--on-user)
             :on-tool (in-chat #'harness-chat--on-tool)
             :on-tool-update (in-chat #'harness-chat--on-tool-update)
             :on-plan (in-chat (lambda (plan)
                                 (setq harness-chat--plan plan)
                                 (run-hooks 'harness-chat-plan-hook)))
             :on-usage (in-chat (lambda (used size)
                                  (setq harness-chat--usage (cons used size))))
             :on-commands (in-chat (lambda (commands)
                                     (setq harness-chat--commands commands)))
             :on-options (in-chat (lambda (options)
                                    (setq harness-chat--options options)))
             :on-title (in-chat (lambda (title) (setq harness-chat--title title)))
             :on-notice (in-chat #'harness-chat--on-notice)
             :on-compaction (in-chat #'harness-chat--on-compaction)
             :on-child (in-chat #'harness-chat--on-child)
             :on-child-tool (in-chat #'harness-chat--on-child-tool)
             :on-ask (in-chat #'harness-chat--on-ask)
             :on-done (in-chat #'harness-chat--finish-turn)
             :on-fail (in-chat #'harness-chat--on-fail)
             :on-exit (in-chat #'harness-chat--on-exit))
            harness-chat--session session)
      ;; Metadata and replay share one guarded connection attempt.
      (condition-case err
          (harness-acp-ensure
           session
           (in-chat (lambda ()
                      (when resume
                        (harness-chat--replayed "— earlier conversation, resumed —\n"))
                      (run-hooks 'harness-chat-ready-hook))))
        (error (harness-chat--on-fail (error-message-string err) nil))))))

(defun harness-chat--shutdown ()
  "End the agent process of the chat being killed."
  (setq harness-chat--session nil harness-chat--preparing nil)
  (when harness-chat--busy
    (setq harness-chat--busy nil)
    (harness-chat--activity nil))
  (when harness-chat--delivery
    (harness-delivery-finish harness-chat--delivery 'unknown "Chat closed"))
  (harness-chat--stop-clock)
  (when harness-chat--agent
    (harness-acp-shutdown harness-chat--agent)))

(defun harness-chat--on-fail (message code)
  "Report that a request failed with MESSAGE and CODE, and end the turn."
  (setq harness-chat--failure message)
  (unless harness-chat--busy (harness-publish 'failed message))
  (harness-chat-note (format "[%s]\n" message) 'error)
  (when (eql code harness-acp-auth-required)
    (harness-chat-note "Sign in with M-x harness-login, then send it again.\n"))
  (harness-chat--finish-turn 'failed))

(defun harness-chat-reconnect (&optional force)
  "Resume ACP without resending a turn.  FORCE restarts a stalled process."
  (interactive "P")
  (let ((session harness-chat--session) (owner (current-buffer)))
    (unless session (user-error "No session here"))
    (when (and force (harness-acp-live-p harness-chat--agent))
      (unless (yes-or-no-p "Pending work may already have run.  Restart this agent? ")
        (user-error "Restart cancelled"))
      (unless (eq session harness-chat--session) (user-error "Conversation changed"))
      (harness-acp-shutdown harness-chat--agent))
    (when (or (harness-chat-busy-p) (harness-acp-session-state session))
      (user-error "Conversation is connected or opening"))
    (harness-acp-ensure
     session
     (lambda ()
       (when (and (buffer-live-p owner)
                  (eq session (buffer-local-value 'harness-chat--session owner)))
         (with-current-buffer owner
           (setq harness-chat--failure nil)
           (harness-chat-note "Reconnected · no message sent\n")
           (harness-publish 'ready "Reconnected")))))))

(defun harness-chat--on-exit ()
  "Report that the agent process died, with whatever it said last."
  (while harness-chat--steering
    (harness-chat--recover (pop harness-chat--steering) t))
  (unless harness-chat--busy
    (setq harness-chat--failure "Disconnected · C-c C-z to reconnect")
    (harness-publish 'failed harness-chat--failure))
  (when harness-chat--busy
    (setq harness-chat--failure (harness-acp-exit-reason harness-chat--agent))
    (harness-chat-note (format "[%s]\n" harness-chat--failure) 'error)
    (when-let* ((said (harness-acp-stderr harness-chat--agent)))
      (harness-chat-note (concat said "\n") 'error))
    (harness-chat--finish-turn 'exited)))

(defun harness-chat--finish-turn (stop)
  "End the turn in flight, which stopped because of STOP.
STOP is the agent's stop reason, or `failed' or `exited'."
  (when harness-chat--busy
    (let ((took (floor (float-time (time-since harness-chat--busy)))))
      (setq harness-chat--busy nil harness-chat--thinking nil
            harness-chat--compacting nil
            harness-chat--reply (and harness-chat--answer
                                           (string-trim (buffer-substring
                                                         harness-chat--answer
                                                         harness-chat--tail))))
      (harness-chat--activity nil)
      (harness-chat--stop-clock)
      (harness-chat--fresh-line)
      (when (> took 4)                  ; a quick answer needs no stopwatch
        (harness-chat-note
         (format "· %ds%s\n" took
                 (pcase harness-chat--usage
                   (`(,(and used (pred numberp)) . ,(pred numberp))
                    (format " · %s tokens in context" (file-size-human-readable used 'si))))))))
    (pcase stop
      ("cancelled" (harness-chat-note "— stopped —\n"))
      ("max_turn_requests"
       (harness-chat-note "— stopped at the step limit; say “continue” to go on —\n")))
    (force-mode-line-update)
    (setq harness-stop-function nil
          harness-answer-function nil harness-chat--questions nil)
    (harness-chat--settle
     (cond ((equal stop "end_turn") 'done)
           ((equal stop "cancelled") 'cancelled)
           ((eq stop 'exited) 'unknown)
           (t 'failed))
     harness-chat--failure)
    (when (equal stop "cancelled") (harness-read))
    (harness-publish
     (cond ((equal stop "end_turn") 'done) ((equal stop "cancelled") 'stopped)
           (t 'failed))
     (or harness-chat--failure harness-chat--reply (format "%s" stop)) "Agent" harness-chat--answer)
    (harness-chat--window-history)
    (if harness-chat--finish
        (funcall harness-chat--finish stop)
      ;; Someone who went elsewhere while it worked is told what came of it.
      (unless (active-minibuffer-window)
        (if (equal stop "end_turn")
            (harness-chat-say (current-buffer))
          (message "◆ %s · %s" (buffer-name)
                   (or harness-chat--failure stop)))))))

;;;; Turns

(defun harness-chat-busy-p (&optional buffer)
  "Return non-nil while a turn is in flight in BUFFER (default: this chat)."
  (with-current-buffer (or buffer (current-buffer))
    (or harness-chat--preparing harness-chat--busy)))

(defun harness-chat-submit-isolated (buffer text shown &optional items)
  "Submit TEXT to BUFFER with label SHOWN and only the explicit ITEMS.
Each item is a (LABEL . BLOCK) pair.  Unrelated draft attachments
remain with their draft, even if preparation runs asynchronously."
  (with-current-buffer buffer
    (let ((harness-chat--attached nil))
      (dolist (item items)
        (harness-chat-attach buffer (car item) (cdr item)))
      (harness-chat-submit buffer text shown))))

(defun harness-chat-submit (buffer text &optional shown from-input)
  "Submit TEXT to BUFFER and return a delivery receipt.
SHOWN is a display label or the symbol NOTE for an internal turn.
FROM-INPUT transfers the current field and attachments as one draft."
  (with-current-buffer buffer
    (when (harness-chat-busy-p)
      (user-error "The agent is busy here — wait, or C-c C-k stops it"))
    (let* ((gate (and harness-chat--start
                      (funcall harness-chat--start (or shown text))))
           (receipt (harness-delivery-create))
           (attachments harness-chat--attached)
           (origin harness-chat--origin))
      (setq harness-chat--delivery receipt
            harness-chat--outgoing (and from-input (harness-chat--snapshot))
            harness-chat--attached nil)
      (when from-input
        (harness-chat--replace-input "")
        (setq buffer-undo-list nil harness-chat--saved-input nil
              harness-chat--draft-point nil))
      (if (eq (car-safe gate) :defer)
          (harness-chat--prepare (cdr gate) text shown attachments origin)
        (harness-chat--dispatch text shown attachments origin))
      receipt)))

(defun harness-chat--prepare (prepare text shown attachments origin)
  "Run PREPARE for TEXT and SHOWN with immutable ATTACHMENTS and ORIGIN."
  (let ((token (list 'prepare)) (chat (current-buffer)))
    (setq harness-chat--preparing token
          harness-stop-function #'harness-chat-abort)
    (harness-publish 'working "Preparing")
    (cl-labels
        ((ready (failure &optional accept)
           (when (buffer-live-p chat)
             (with-current-buffer chat
               (when (eq token harness-chat--preparing)
                 (setq harness-chat--preparing nil harness-stop-function nil)
                 (when (and accept (not failure))
                   (condition-case err (funcall accept)
                     (error (setq failure (error-message-string err)))))
                 (if failure
                     (progn
                       (harness-chat-note (concat failure "\n") 'error)
                       (harness-chat--settle 'failed failure)
                       (harness-publish 'failed failure))
                   (harness-chat--dispatch text shown attachments origin)))))))
      (setcdr token (lambda () (ready "Preparation cancelled")))
      (condition-case err (funcall prepare #'ready)
        (error (ready (error-message-string err)))))))

(defun harness-chat--dispatch (text shown attachments origin)
  "Send TEXT labelled SHOWN with its own ATTACHMENTS and ORIGIN."
    (let ((attached (reverse attachments)))
      (unless (eq shown 'note)
        (harness-chat--on-user (or shown text))
        (dolist (item attached)
          (harness-chat-note (format "📎 %s\n" (car item)))))
      (setq harness-chat--review-token (make-symbol "turn")
            harness-chat--busy (current-time) harness-chat--thinking nil
            harness-chat--failure nil harness-chat--plan nil
            harness-chat--recall nil
            harness-chat--pen nil harness-chat--fence nil
            harness-chat--answer nil harness-chat--reply nil
            harness-chat--touched nil)
      (harness-chat--activity "thinking")
      (setq harness-stop-function #'harness-chat-abort)
      (harness-publish 'working (if (stringp shown) shown text)
                                      "You" (car harness-chat--blocks))
      (harness-chat--start-clock)
      (force-mode-line-update)
      ;; A process that cannot even start — elmee not on the path — fails
      ;; here, synchronously, and must end the turn like any other failure.
      (condition-case err
          (progn
            (setf (harness-acp-session-place harness-chat--session)
                  origin)
            (harness-acp-prompt harness-chat--session
                                      (append (mapcar #'cdr attached)
                                              (list (list :type "text" :text text)))))
        (error (harness-chat--on-fail (error-message-string err) nil)))))

(defun harness-chat-send ()
  "Send what is typed after the prompt.
While a turn is in flight it does not wait: what is typed reaches that
turn as a correction, taken up at its next step."
  (interactive)
  (when (buffer-narrowed-p)
    (user-error "Widen the draft with C-x n w before sending"))
  (let ((text (string-trim (harness-chat-input-text))))
    (when (string-empty-p text) (user-error "Type a message first"))
    (if harness-chat--busy
        (progn
          (when harness-chat--attached
            (user-error "Steering is text only.  Wait to send attachments"))
          (harness-chat--steer text))
      (harness-chat-submit (current-buffer) text nil t))))

(defun harness-chat--steer (text)
  "Hand TEXT to the turn in flight, retaining its draft until acknowledged."
  (let ((buffer (current-buffer))
        (session harness-chat--session)
        (draft (harness-chat--snapshot)))
    (push draft harness-chat--steering)
    (harness-chat--put-draft (list "" nil harness-chat--origin))
    (harness-chat--on-user text)
    (cl-labels
        ((received (result reason)
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (when (and (eq session harness-chat--session)
                          (memq draft harness-chat--steering))
                 (setq harness-chat--steering (delq draft harness-chat--steering))
                 (cond
                  (reason
                   (harness-chat-note (format "[not taken: %s]\n" reason) 'error)
                   (harness-chat--recover draft))
                  ((equal (plist-get result :outcome) "promptRequired")
                   (if (harness-chat-busy-p)
                       (harness-chat--recover draft)
                     (condition-case err
                         (let ((receipt (harness-chat-submit-isolated buffer text 'note)))
                           (when (eq receipt harness-chat--delivery)
                             (setq harness-chat--outgoing draft))
                           (when (eq (harness-delivery-state receipt) 'failed)
                             (harness-chat--recover draft)))
                       (error
                        (harness-chat--recover draft)
                        (message "Steering failed: %s" (error-message-string err))))))))))))
      (condition-case err
          (harness-acp-call
           session "_session/steering"
           (list :prompt (vector (list :type "text" :text text))
                 :_meta '(:steering (:idleBehavior "promptRequired")))
           #'received)
        (error (received nil (error-message-string err)))))))

(defun harness-chat-abort ()
  "Stop the turn in flight, keeping the conversation."
  (interactive)
  (cond (harness-chat--preparing (funcall (cdr harness-chat--preparing)))
        (harness-chat--busy
         (harness-acp-cancel harness-chat--session)
         (message "◆ stopping…"))
        (t (message "◆ nothing to stop"))))

(defun harness-chat--on-ask (params reply)
  "Queue PARAMS and REPLY without stealing another buffer's input."
  (if (not harness-chat--busy)
      (harness-chat--prompt params reply)
    (unless harness-chat--questions
      (setq harness-chat--question-token (make-symbol "question")))
    (setq harness-chat--questions
          (nconc harness-chat--questions (list (cons params reply)))
          harness-answer-function #'harness-chat-answer)
    (let* ((form (plist-get (plist-get params :mode) :form))
           (fields (plist-get (plist-get form :requestedSchema) :properties))
           (first (cadr fields)))
      (harness-publish
       'waiting (or (plist-get first :description) (plist-get first :title)
                    "Question · C-c C-y to answer")))
    (force-mode-line-update)))

(defun harness-chat-answer ()
  "Answer the oldest pending question in this conversation."
  (interactive)
  (unless harness-chat--questions (user-error "No pending question"))
  (let ((question (pop harness-chat--questions))
        (turn harness-chat--busy)
        (session harness-chat--session)
        (buf (current-buffer)))
    (setq harness-chat--question-token (make-symbol "question"))
    (harness-review-changed)
    (harness-chat--prompt
     (car question)
     (lambda (answers)
       (when (and (buffer-live-p buf)
                  (eq turn (buffer-local-value 'harness-chat--busy buf))
                  (eq session (buffer-local-value 'harness-chat--session buf)))
         (with-current-buffer buf
           (unless harness-chat--questions
             (setq harness-answer-function nil)
             (harness-publish 'working "Resuming")
             (harness-read))
           (funcall (cdr question) answers)
           (force-mode-line-update)))))))

(defun harness-chat--prompt (params reply)
  "Put the agent's question in PARAMS to the person; answer through REPLY.
Each field of the form is asked in the minibuffer, with the options the
agent offered as completions and anything else accepted as typed.
Quitting declines the whole question."
  (let ((fields (plist-get (plist-get (plist-get (plist-get params :mode) :form)
                                      :requestedSchema)
                           :properties)))
    ;; Asked from the event loop rather than from the process filter that
    ;; delivered it, and once no other minibuffer is in the way.  Whatever
    ;; happens, the agent is answered: it is waiting.
    (harness-live-when-free
     (lambda ()
       (funcall
        reply
        (condition-case nil
            (cl-loop
             for (key field) on fields by #'cddr
             nconc (list key
                         (completing-read
                          (format "◆ %s " (or (plist-get field :description)
                                              (plist-get field :title)
                                              "Answer:"))
                          (append (plist-get field :enum) nil)
                          nil nil nil 'harness-chat--history)))
          ((quit error) nil)))))))

(provide 'harness-chat-session)
;;; harness-chat-session.el ends here
