;;; emacs-harness-chat-session.el --- ACP conversation and turn lifecycle -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; ACP conversation and turn lifecycle.  Loaded by the application entry point.
;;; Code:

(require 'emacs-harness-transcript)
(require 'emacs-harness-tools)
(require 'emacs-harness-review)

(defun emacs-harness-chat--recover (draft &optional uncertain)
  "Restore DRAFT, keeping any newer input separate.
An UNCERTAIN attempt always needs an explicit recovery action."
  (if (or uncertain emacs-harness-chat--attached (emacs-harness-chat--has-input))
      (progn
        (push draft emacs-harness-chat--recoveries)
        (emacs-harness-chat-note
         (if uncertain "Delivery unknown. Check before retrying · C-c C-u recover\n"
           "Earlier draft kept separately · C-c C-u recover\n") 'warning))
    (save-excursion (emacs-harness-chat--put-draft draft))
    (when (= (point) emacs-harness-chat--input) (goto-char (point-max)))))

(defun emacs-harness-chat-recover ()
  "Recover earlier input without sending, retaining current input for later."
  (interactive)
  (unless emacs-harness-chat--recoveries (user-error "No saved drafts in this conversation"))
  (let ((current (emacs-harness-chat--snapshot)) (old (pop emacs-harness-chat--recoveries)))
    (when (or (cadr current) (not (string-empty-p (car current))))
      (setq emacs-harness-chat--recoveries
            (append emacs-harness-chat--recoveries (list current))))
    (emacs-harness-chat--put-draft old)))

(defun emacs-harness-chat--settle (state &optional reason)
  "Finish the current submission with STATE and optional REASON."
  (let ((receipt emacs-harness-chat--delivery) (draft emacs-harness-chat--outgoing))
    (setq emacs-harness-chat--delivery nil emacs-harness-chat--outgoing nil)
    (when (and draft (memq state '(failed unknown)))
      (emacs-harness-chat--recover draft (eq state 'unknown)))
    (when receipt (emacs-harness-delivery-finish receipt state reason))))

(defun emacs-harness-chat-command ()
  "Return the argv that serves conversations: elmee in ACP mode."
  (append (list emacs-harness-elmee-program "--acp") emacs-harness-elmee-args))

(defun emacs-harness-chat-standard-p ()
  "Return non-nil for a normal chat without a custom profile."
  emacs-harness-chat--standard)

(defun emacs-harness-chat-available-p ()
  "Whether the chat can accept a new request without forwarding attachments."
  (and emacs-harness-chat--session
       (eq (emacs-harness-acp-session-state emacs-harness-chat--session) t)
       (not (emacs-harness-chat-busy-p)) (not emacs-harness-chat--attached)
       (not emacs-harness-chat--questions)))

(defun emacs-harness-chat--converse (resume)
  "Point this chat at a conversation: a new one, or the one RESUME names.
The buffer is emptied; a resumed conversation is played back into it."
  (when emacs-harness-chat--preparing (user-error "Preparation in progress"))
  (when emacs-harness-chat--session
    (setq emacs-harness-chat--recoveries
          (append emacs-harness-chat--steering emacs-harness-chat--recoveries)
          emacs-harness-chat--steering nil)
    (let ((id (emacs-harness-acp-session-id emacs-harness-chat--session)))
      (when emacs-harness-chat--input
        (let ((draft (emacs-harness-chat-input-text)))
          (setq emacs-harness-chat--drafts (assoc-delete-all id emacs-harness-chat--drafts))
          (when (or emacs-harness-chat--recoveries emacs-harness-chat--attached
                    (not (string-empty-p draft)))
            (push (list id draft emacs-harness-chat--attached emacs-harness-chat--recoveries
                        emacs-harness-chat--origin) emacs-harness-chat--drafts)))))
    (let ((old emacs-harness-chat--session))
      (setq emacs-harness-chat--session nil)
      (emacs-harness-acp-close old)))
  (setq emacs-harness-chat--recoveries nil emacs-harness-chat--origin nil)
  (emacs-harness-chat--clear (not resume))
  (when-let* ((draft (assoc resume emacs-harness-chat--drafts)))
    (setq emacs-harness-chat--drafts (assoc-delete-all resume emacs-harness-chat--drafts)
          emacs-harness-chat--attached (nth 2 draft)
          emacs-harness-chat--recoveries (nth 3 draft)
          emacs-harness-chat--origin (nth 4 draft))
    (emacs-harness-chat--replace-input (cadr draft)))
  (setq emacs-harness-chat--usage nil emacs-harness-chat--title nil)
  (let ((buffer (current-buffer)) session)
    (cl-flet ((in-chat (function)
                (lambda (&rest args)
                  (when (and (buffer-live-p buffer)
                             (eq session (buffer-local-value 'emacs-harness-chat--session buffer)))
                    (with-current-buffer buffer
                      (save-restriction (widen) (apply function args)))))))
      (setq session
            (emacs-harness-acp-open
             emacs-harness-chat--agent emacs-harness-chat--directory
             :resume resume
             ;; What the agent may ask of this Emacs, and do in it.
             :tools emacs-harness-chat--tools
             :confirm-risky emacs-harness-chat--confirm-risky
             :on-text (in-chat #'emacs-harness-chat--on-text)
             :on-thought (in-chat #'emacs-harness-chat--on-thought)
             :on-user (in-chat #'emacs-harness-chat--on-user)
             :on-tool (in-chat #'emacs-harness-chat--on-tool)
             :on-tool-update (in-chat #'emacs-harness-chat--on-tool-update)
             :on-plan (in-chat (lambda (plan)
                                 (setq emacs-harness-chat--plan plan)
                                 (run-hooks 'emacs-harness-chat-plan-hook)))
             :on-usage (in-chat (lambda (used size)
                                  (setq emacs-harness-chat--usage (cons used size))))
             :on-commands (in-chat (lambda (commands)
                                     (setq emacs-harness-chat--commands commands)))
             :on-options (in-chat (lambda (options)
                                    (setq emacs-harness-chat--options options)))
             :on-title (in-chat (lambda (title) (setq emacs-harness-chat--title title)))
             :on-notice (in-chat #'emacs-harness-chat--on-notice)
             :on-compaction (in-chat #'emacs-harness-chat--on-compaction)
             :on-child (in-chat #'emacs-harness-chat--on-child)
             :on-child-tool (in-chat #'emacs-harness-chat--on-child-tool)
             :on-ask (in-chat #'emacs-harness-chat--on-ask)
             :on-done (in-chat #'emacs-harness-chat--finish-turn)
             :on-fail (in-chat #'emacs-harness-chat--on-fail)
             :on-exit (in-chat #'emacs-harness-chat--on-exit))
            emacs-harness-chat--session session)
      ;; Metadata and replay share one guarded connection attempt.
      (condition-case err
          (emacs-harness-acp-ensure
           session
           (in-chat (lambda ()
                      (when resume
                        (emacs-harness-chat--replayed "— earlier conversation, resumed —\n"))
                      (run-hooks 'emacs-harness-chat-ready-hook))))
        (error (emacs-harness-chat--on-fail (error-message-string err) nil))))))

(defun emacs-harness-chat--shutdown ()
  "End the agent process of the chat being killed."
  (setq emacs-harness-chat--session nil emacs-harness-chat--preparing nil)
  (when emacs-harness-chat--busy
    (setq emacs-harness-chat--busy nil)
    (emacs-harness-chat--activity nil))
  (when emacs-harness-chat--delivery
    (emacs-harness-delivery-finish emacs-harness-chat--delivery 'unknown "Chat closed"))
  (emacs-harness-chat--stop-clock)
  (when emacs-harness-chat--agent
    (emacs-harness-acp-shutdown emacs-harness-chat--agent)))

(defun emacs-harness-chat--on-fail (message code)
  "Report that a request failed with MESSAGE and CODE, and end the turn."
  (setq emacs-harness-chat--failure message)
  (unless emacs-harness-chat--busy (emacs-harness-publish 'failed message))
  (emacs-harness-chat-note (format "[%s]\n" message) 'error)
  (when (eql code emacs-harness-acp-auth-required)
    (emacs-harness-chat-note "Sign in with M-x emacs-harness-login, then send it again.\n"))
  (emacs-harness-chat--finish-turn 'failed))

(defun emacs-harness-chat-reconnect (&optional force)
  "Resume ACP without resending a turn.  FORCE restarts a stalled process."
  (interactive "P")
  (let ((session emacs-harness-chat--session) (owner (current-buffer)))
    (unless session (user-error "No session here"))
    (when (and force (emacs-harness-acp-live-p emacs-harness-chat--agent))
      (unless (yes-or-no-p "Pending work may already have run.  Restart this agent? ")
        (user-error "Restart cancelled"))
      (unless (eq session emacs-harness-chat--session) (user-error "Conversation changed"))
      (emacs-harness-acp-shutdown emacs-harness-chat--agent))
    (when (or (emacs-harness-chat-busy-p) (emacs-harness-acp-session-state session))
      (user-error "Conversation is connected or opening"))
    (emacs-harness-acp-ensure
     session
     (lambda ()
       (when (and (buffer-live-p owner)
                  (eq session (buffer-local-value 'emacs-harness-chat--session owner)))
         (with-current-buffer owner
           (setq emacs-harness-chat--failure nil)
           (emacs-harness-chat-note "Reconnected · no message sent\n")
           (emacs-harness-publish 'ready "Reconnected")))))))

(defun emacs-harness-chat--on-exit ()
  "Report that the agent process died, with whatever it said last."
  (while emacs-harness-chat--steering
    (emacs-harness-chat--recover (pop emacs-harness-chat--steering) t))
  (unless emacs-harness-chat--busy
    (setq emacs-harness-chat--failure "Disconnected · C-c C-z to reconnect")
    (emacs-harness-publish 'failed emacs-harness-chat--failure))
  (when emacs-harness-chat--busy
    (setq emacs-harness-chat--failure (emacs-harness-acp-exit-reason emacs-harness-chat--agent))
    (emacs-harness-chat-note (format "[%s]\n" emacs-harness-chat--failure) 'error)
    (when-let* ((said (emacs-harness-acp-stderr emacs-harness-chat--agent)))
      (emacs-harness-chat-note (concat said "\n") 'error))
    (emacs-harness-chat--finish-turn 'exited)))

(defun emacs-harness-chat--finish-turn (stop)
  "End the turn in flight, which stopped because of STOP.
STOP is the agent's stop reason, or `failed' or `exited'."
  (when emacs-harness-chat--busy
    (let ((took (floor (float-time (time-since emacs-harness-chat--busy)))))
      (setq emacs-harness-chat--busy nil emacs-harness-chat--thinking nil
            emacs-harness-chat--compacting nil
            emacs-harness-chat--reply (and emacs-harness-chat--answer
                                           (string-trim (buffer-substring
                                                         emacs-harness-chat--answer
                                                         emacs-harness-chat--tail))))
      (emacs-harness-chat--activity nil)
      (emacs-harness-chat--stop-clock)
      (emacs-harness-chat--fresh-line)
      (when (> took 4)                  ; a quick answer needs no stopwatch
        (emacs-harness-chat-note (format "· %ds\n" took))))
    (pcase stop
      ("cancelled" (emacs-harness-chat-note "— stopped —\n"))
      ("max_turn_requests"
       (emacs-harness-chat-note "— stopped at the step limit; say “continue” to go on —\n")))
    (force-mode-line-update)
    (setq emacs-harness-stop-function nil
          emacs-harness-answer-function nil emacs-harness-chat--questions nil)
    (emacs-harness-chat--settle
     (cond ((equal stop "end_turn") 'done)
           ((equal stop "cancelled") 'cancelled)
           ((eq stop 'exited) 'unknown)
           (t 'failed))
     emacs-harness-chat--failure)
    (when (equal stop "cancelled") (emacs-harness-read))
    (emacs-harness-publish
     (cond ((equal stop "end_turn") 'done) ((equal stop "cancelled") 'stopped)
           (t 'failed))
     (or emacs-harness-chat--failure emacs-harness-chat--reply (format "%s" stop)) "Agent" emacs-harness-chat--answer)
    (emacs-harness-chat--window-history)
    (if emacs-harness-chat--finish
        (funcall emacs-harness-chat--finish stop)
      ;; Someone who went elsewhere while it worked is told what came of it.
      (unless (active-minibuffer-window)
        (if (equal stop "end_turn")
            (emacs-harness-chat-say (current-buffer))
          (message "◆ %s · %s" (buffer-name)
                   (or emacs-harness-chat--failure stop)))))))

;;;; Turns

(defun emacs-harness-chat-busy-p (&optional buffer)
  "Return non-nil while a turn is in flight in BUFFER (default: this chat)."
  (with-current-buffer (or buffer (current-buffer))
    (or emacs-harness-chat--preparing emacs-harness-chat--busy)))

(defun emacs-harness-chat-submit-isolated (buffer text shown &optional items)
  "Submit TEXT to BUFFER with label SHOWN and only the explicit ITEMS.
Each item is a (LABEL . BLOCK) pair.  Unrelated draft attachments
remain with their draft, even if preparation runs asynchronously."
  (with-current-buffer buffer
    (let ((emacs-harness-chat--attached nil))
      (dolist (item items)
        (emacs-harness-chat-attach buffer (car item) (cdr item)))
      (emacs-harness-chat-submit buffer text shown))))

(defun emacs-harness-chat-submit (buffer text &optional shown from-input)
  "Submit TEXT to BUFFER and return a delivery receipt.
SHOWN is a display label or the symbol NOTE for an internal turn.
FROM-INPUT transfers the current field and attachments as one draft."
  (with-current-buffer buffer
    (when (emacs-harness-chat-busy-p)
      (user-error "The agent is busy here — wait, or C-c C-k stops it"))
    (let* ((gate (and emacs-harness-chat--start
                      (funcall emacs-harness-chat--start (or shown text))))
           (receipt (emacs-harness-delivery-create))
           (attachments emacs-harness-chat--attached)
           (origin emacs-harness-chat--origin))
      (setq emacs-harness-chat--delivery receipt
            emacs-harness-chat--outgoing (and from-input (emacs-harness-chat--snapshot))
            emacs-harness-chat--attached nil)
      (when from-input
        (emacs-harness-chat--replace-input "")
        (setq buffer-undo-list nil emacs-harness-chat--saved-input nil
              emacs-harness-chat--draft-point nil))
      (if (eq (car-safe gate) :defer)
          (emacs-harness-chat--prepare (cdr gate) text shown attachments origin)
        (emacs-harness-chat--dispatch text shown attachments origin))
      receipt)))

(defun emacs-harness-chat--prepare (prepare text shown attachments origin)
  "Run PREPARE for TEXT and SHOWN with immutable ATTACHMENTS and ORIGIN."
  (let ((token (list 'prepare)) (chat (current-buffer)))
    (setq emacs-harness-chat--preparing token
          emacs-harness-stop-function #'emacs-harness-chat-abort)
    (emacs-harness-publish 'working "Preparing")
    (cl-labels
        ((ready (failure &optional accept)
           (when (buffer-live-p chat)
             (with-current-buffer chat
               (when (eq token emacs-harness-chat--preparing)
                 (setq emacs-harness-chat--preparing nil emacs-harness-stop-function nil)
                 (when (and accept (not failure))
                   (condition-case err (funcall accept)
                     (error (setq failure (error-message-string err)))))
                 (if failure
                     (progn
                       (emacs-harness-chat-note (concat failure "\n") 'error)
                       (emacs-harness-chat--settle 'failed failure)
                       (emacs-harness-publish 'failed failure))
                   (emacs-harness-chat--dispatch text shown attachments origin)))))))
      (setcdr token (lambda () (ready "Preparation cancelled")))
      (condition-case err (funcall prepare #'ready)
        (error (ready (error-message-string err)))))))

(defun emacs-harness-chat--dispatch (text shown attachments origin)
  "Send TEXT labelled SHOWN with its own ATTACHMENTS and ORIGIN."
    (let ((attached (reverse attachments)))
      (unless (eq shown 'note)
        (emacs-harness-chat--on-user (or shown text))
        (dolist (item attached)
          (emacs-harness-chat-note (format "📎 %s\n" (car item)))))
      (setq emacs-harness-chat--review-token (make-symbol "turn")
            emacs-harness-chat--busy (current-time) emacs-harness-chat--thinking nil
            emacs-harness-chat--failure nil emacs-harness-chat--plan nil
            emacs-harness-chat--recall nil
            emacs-harness-chat--pen nil emacs-harness-chat--fence nil
            emacs-harness-chat--answer nil emacs-harness-chat--reply nil
            emacs-harness-chat--touched nil)
      (emacs-harness-chat--activity "thinking")
      (setq emacs-harness-stop-function #'emacs-harness-chat-abort)
      (emacs-harness-publish 'working (if (stringp shown) shown text)
                                      "You" (car emacs-harness-chat--blocks))
      (emacs-harness-chat--start-clock)
      (force-mode-line-update)
      ;; A process that cannot even start — elmee not on the path — fails
      ;; here, synchronously, and must end the turn like any other failure.
      (condition-case err
          (progn
            (setf (emacs-harness-acp-session-place emacs-harness-chat--session)
                  origin)
            (emacs-harness-acp-prompt emacs-harness-chat--session
                                      (append (mapcar #'cdr attached)
                                              (list (list :type "text" :text text)))))
        (error (emacs-harness-chat--on-fail (error-message-string err) nil)))))

(defun emacs-harness-chat-send ()
  "Send what is typed after the prompt.
While a turn is in flight it does not wait: what is typed reaches that
turn as a correction, taken up at its next step."
  (interactive)
  (when (buffer-narrowed-p)
    (user-error "Widen the draft with C-x n w before sending"))
  (let ((text (string-trim (emacs-harness-chat-input-text))))
    (when (string-empty-p text) (user-error "Type a message first"))
    (if emacs-harness-chat--busy
        (progn
          (when emacs-harness-chat--attached
            (user-error "Steering is text only.  Wait to send attachments"))
          (emacs-harness-chat--steer text))
      (emacs-harness-chat-submit (current-buffer) text nil t))))

(defun emacs-harness-chat--steer (text)
  "Hand TEXT to the turn in flight, retaining its draft until acknowledged."
  (let ((buffer (current-buffer))
        (session emacs-harness-chat--session)
        (draft (emacs-harness-chat--snapshot)))
    (push draft emacs-harness-chat--steering)
    (emacs-harness-chat--put-draft (list "" nil emacs-harness-chat--origin))
    (emacs-harness-chat--on-user text)
    (cl-labels
        ((received (result reason)
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (when (and (eq session emacs-harness-chat--session)
                          (memq draft emacs-harness-chat--steering))
                 (setq emacs-harness-chat--steering (delq draft emacs-harness-chat--steering))
                 (cond
                  (reason
                   (emacs-harness-chat-note (format "[not taken: %s]\n" reason) 'error)
                   (emacs-harness-chat--recover draft))
                  ((equal (plist-get result :outcome) "promptRequired")
                   (if (emacs-harness-chat-busy-p)
                       (emacs-harness-chat--recover draft)
                     (condition-case err
                         (let ((receipt (emacs-harness-chat-submit-isolated buffer text 'note)))
                           (when (eq receipt emacs-harness-chat--delivery)
                             (setq emacs-harness-chat--outgoing draft))
                           (when (eq (emacs-harness-delivery-state receipt) 'failed)
                             (emacs-harness-chat--recover draft)))
                       (error
                        (emacs-harness-chat--recover draft)
                        (message "Steering failed: %s" (error-message-string err))))))))))))
      (condition-case err
          (emacs-harness-acp-call
           session "_session/steering"
           (list :prompt (vector (list :type "text" :text text))
                 :_meta '(:steering (:idleBehavior "promptRequired")))
           #'received)
        (error (received nil (error-message-string err)))))))

(defun emacs-harness-chat-abort ()
  "Stop the turn in flight, keeping the conversation."
  (interactive)
  (cond (emacs-harness-chat--preparing (funcall (cdr emacs-harness-chat--preparing)))
        (emacs-harness-chat--busy
         (emacs-harness-acp-cancel emacs-harness-chat--session)
         (message "◆ stopping…"))
        (t (message "◆ nothing to stop"))))

(defun emacs-harness-chat--on-ask (params reply)
  "Queue PARAMS and REPLY without stealing another buffer's input."
  (if (not emacs-harness-chat--busy)
      (emacs-harness-chat--prompt params reply)
    (unless emacs-harness-chat--questions
      (setq emacs-harness-chat--question-token (make-symbol "question")))
    (setq emacs-harness-chat--questions
          (nconc emacs-harness-chat--questions (list (cons params reply)))
          emacs-harness-answer-function #'emacs-harness-chat-answer)
    (let* ((form (plist-get (plist-get params :mode) :form))
           (fields (plist-get (plist-get form :requestedSchema) :properties))
           (first (cadr fields)))
      (emacs-harness-publish
       'waiting (or (plist-get first :description) (plist-get first :title)
                    "Question · C-c C-y to answer")))
    (force-mode-line-update)))

(defun emacs-harness-chat-answer ()
  "Answer the oldest pending question in this conversation."
  (interactive)
  (unless emacs-harness-chat--questions (user-error "No pending question"))
  (let ((question (pop emacs-harness-chat--questions))
        (turn emacs-harness-chat--busy)
        (session emacs-harness-chat--session)
        (buf (current-buffer)))
    (setq emacs-harness-chat--question-token (make-symbol "question"))
    (emacs-harness-review-changed)
    (emacs-harness-chat--prompt
     (car question)
     (lambda (answers)
       (when (and (buffer-live-p buf)
                  (eq turn (buffer-local-value 'emacs-harness-chat--busy buf))
                  (eq session (buffer-local-value 'emacs-harness-chat--session buf)))
         (with-current-buffer buf
           (unless emacs-harness-chat--questions
             (setq emacs-harness-answer-function nil)
             (emacs-harness-publish 'working "Resuming")
             (emacs-harness-read))
           (funcall (cdr question) answers)
           (force-mode-line-update)))))))

(defun emacs-harness-chat--prompt (params reply)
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
    (emacs-harness-live-when-free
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
                          nil nil nil 'emacs-harness-chat--history)))
          ((quit error) nil)))))))

(provide 'emacs-harness-chat-session)
;;; emacs-harness-chat-session.el ends here
