;;; emacs-harness-chat-state.el --- Buffer-local conversation data and draft ownership -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Buffer-local conversation data and draft ownership.  Loaded by the application entry point.
;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'emacs-harness-acp)
(require 'emacs-harness-delivery)
(require 'emacs-harness-events)

(defcustom emacs-harness-elmee-program "elmee"
  "Path to the elmee executable."
  :type 'string :group 'emacs-harness)

(defcustom emacs-harness-elmee-args nil
  "Extra elmee arguments, for example (\"-m\" \"ollama/qwen3-coder:latest\").
Nil uses elmee's own model resolution; the model can also be switched
inside a chat with \\[emacs-harness-chat-model]."
  :type '(repeat string) :group 'emacs-harness)

(defcustom emacs-harness-chat-show-thoughts nil
  "Whether a model's reasoning is written into the chat as it arrives.
Off, the header line only says that it is thinking."
  :type 'boolean :group 'emacs-harness)

(defcustom emacs-harness-chat-wiki-roots nil
  "Directories searched for the page a [[wikilink]] in an answer names.
A link opens the first NAME.md found under any of them."
  :type '(repeat directory) :group 'emacs-harness)

(defface emacs-harness-chat-said '((t :inherit bold))
  "Face for what the person said, in the transcript."
  :group 'emacs-harness)

(defface emacs-harness-chat-accent '((t :inherit font-lock-keyword-face))
  "Face for the bar beside what the person said, and for a turn in flight."
  :group 'emacs-harness)

(defface emacs-harness-chat-tool '((t :inherit shadow))
  "Face for the line that stands for a tool call."
  :group 'emacs-harness)

(defface emacs-harness-chat-note '((t :inherit (italic shadow)))
  "Face for asides: what happened that is not the conversation itself."
  :group 'emacs-harness)

(defconst emacs-harness-chat--indent "  "
  "What every line of the transcript is set in by.
It is laid beside the text, not written into it: what is copied out of
a chat is what was said.")

(defvar-local emacs-harness-chat--agent nil "The agent process of this chat.")
(defvar-local emacs-harness-chat--session nil "The conversation this chat shows.")
(defvar-local emacs-harness-chat-group nil "Optional display group independent of the working directory.")
(defvar-local emacs-harness-chat--label nil "Display label independent of the working directory.")
(defvar-local emacs-harness-chat--directory nil "The directory this chat is about.")
(defvar-local emacs-harness-chat--preparing nil "Token for an asynchronous preflight.")
(defvar-local emacs-harness-chat--busy nil
  "The time the turn in flight started, or nil when there is none.")
(defvar-local emacs-harness-chat--clock nil "Timer redrawing the header while busy.")
(defvar-local emacs-harness-chat--said nil "What was sent from here, newest first.")
(defvar-local emacs-harness-chat--recall nil
  "How far back `emacs-harness-chat-earlier' has gone, or nil.")
(defvar-local emacs-harness-chat--thinking nil "Non-nil while the model reasons.")
(defvar-local emacs-harness-chat--compacting nil
  "Non-nil while the context is being summarized.")
(defvar-local emacs-harness-chat--children nil
  "Ids of the agents this conversation started that are still working.")
(defvar-local emacs-harness-chat--pen nil
  "Marker where the answer being written is not dressed yet, or nil.")
(defvar-local emacs-harness-chat--answer nil
  "Marker where what the agent is saying now began, or nil.")
(defvar-local emacs-harness-chat--reply nil
  "What the agent said last in the turn that is over, or nil.")
(defvar-local emacs-harness-chat--fence nil
  "Non-nil while the answer being written is inside a fenced block.")
(defvar-local emacs-harness-chat--tail nil "Marker where the transcript grows.")
(defvar-local emacs-harness-chat--input nil "Marker where the typed message begins.")
(defvar-local emacs-harness-chat--calls nil
  "Tool call id → (MARKER . CALL): its line here, and the call as it began.")
(defvar-local emacs-harness-chat--touched nil
  "Files the agent's editing tools said they wrote in the turn in flight.")
(defvar-local emacs-harness-chat--commands nil "Skills: (NAME . DESCRIPTION).")
(defvar-local emacs-harness-chat--options nil "What the session lets one choose.")
(defvar-local emacs-harness-chat--usage nil "Context in use, as (USED . SIZE).")
(defvar-local emacs-harness-chat-plan-hook nil "Hook run when the live turn publishes a plan.")

(defun emacs-harness-chat-plan (buffer)
  "Return the read-only list of plan entries from BUFFER."
  (buffer-local-value 'emacs-harness-chat--plan buffer))

(defvar-local emacs-harness-chat--plan nil "The agent's plan entries.")
(defvar-local emacs-harness-chat--title nil "What the conversation is about.")
(defvar-local emacs-harness-chat--attached nil
  "Context for the next message, as (LABEL . CONTENT-BLOCK).")
(defvar-local emacs-harness-chat--start nil
  "Function called with what was asked before a turn is sent.
It may signal an error to refuse the turn.")
(defvar emacs-harness-chat-activity-function #'ignore
  "Called with a chat and what its agent is doing, to be shown elsewhere.
That is a short line — \"thinking\", or a tool call as the transcript
has it — or nil when the turn is over.")

(defun emacs-harness-chat--activity (status)
  "Report STATUS without letting a display callback interrupt a turn."
  (with-demoted-errors "Chat observer: %S"
    (save-current-buffer
      (funcall emacs-harness-chat-activity-function (current-buffer) status))))

(defvar emacs-harness-chat-prefix "◆"
  "Prefix for a reply displayed outside the chat.")

(defvar-local emacs-harness-chat--origin nil
  "Editor location attached to the next message in this chat.")

(defvar-local emacs-harness-chat--confirm-risky nil "Optional confirmation policy for this chat.")
(defvar-local emacs-harness-chat--tools nil
  "Tools granted to this conversation when it was created.")

(defvar-local emacs-harness-chat--finish nil
  "Function called with why it stopped when a turn ends.")

(defvar emacs-harness-chat--history nil "Minibuffer history of answers to the agent.")

(defvar-local emacs-harness-chat--blocks nil "Message starts, newest first.")
(defvar-local emacs-harness-chat--draft-point nil "Cursor in the current draft.")
(defvar-local emacs-harness-chat--saved-input nil "Draft before history recall.")
(defvar-local emacs-harness-chat--drafts nil "Input and attachments by session ID.")
(defvar-local emacs-harness-chat--failure nil "Most recent failure message.")
(defvar-local emacs-harness-chat--question-token nil "Identity of the oldest question.")
(defvar-local emacs-harness-chat--questions nil "Pending questions in arrival order.")

(defvar-local emacs-harness-chat--steering nil "Corrections awaiting acknowledgement.")
(defvar-local emacs-harness-chat--recoveries nil
  "Unsent input snapshots belonging to the current session.")
(defvar-local emacs-harness-chat--delivery nil "Receipt of the current submission.")
(defvar-local emacs-harness-chat--outgoing nil "Original user draft of this submission.")

;;;; Draft editing and recovery

(defvar-local emacs-harness-chat-draft-change-hook nil
  "Local listeners for unsent input changes.")

(defun emacs-harness-chat--input-changed (beg _end _old)
  "Notify draft listeners for an input edit at BEG."
  (when (and (not inhibit-read-only) emacs-harness-chat--input
             (>= beg emacs-harness-chat--input))
    (run-hooks 'emacs-harness-chat-draft-change-hook)))

(defun emacs-harness-chat--has-input ()
  "Return non-nil if there is any text in the draft."
  (and emacs-harness-chat--input (<= emacs-harness-chat--input (buffer-size))))

(defun emacs-harness-chat--replace-input (text)
  "Replace the draft with TEXT without editing the transcript."
  (save-restriction
    (widen)
    (let ((buffer-undo-list t))
      (delete-region emacs-harness-chat--input (point-max))
      (goto-char (point-max))
      (insert text)))
  (setq buffer-undo-list nil))

(defun emacs-harness-chat--snapshot ()
  "Capture the message, its attachments and live editor origin together."
  (list (emacs-harness-chat-input-text) (copy-tree emacs-harness-chat--attached)
        emacs-harness-chat--origin))

(defun emacs-harness-chat--put-draft (draft)
  "Replace the input with DRAFT and its matching context."
  (emacs-harness-chat--replace-input (car draft))
  (setq emacs-harness-chat--attached (cadr draft)
        emacs-harness-chat--origin (nth 2 draft)
        emacs-harness-chat--draft-point nil
        emacs-harness-chat--saved-input nil
        buffer-undo-list nil)
  (force-mode-line-update))

(defvar-local emacs-harness-chat--review-token nil "Identity of the latest chat turn.")

(defvar-local emacs-harness-chat-ready-hook nil
  "Run after the current conversation has opened or resumed.")

(defvar-local emacs-harness-chat--standard nil "Whether this is a default chat.")

(defun emacs-harness-chat-attach (buffer label block)
  "Attach content BLOCK, shown as LABEL, to the next message of chat BUFFER."
  (with-current-buffer buffer
    (push (cons label block) emacs-harness-chat--attached)
    (force-mode-line-update)))

(defun emacs-harness-chat-draft (buffer text)
  "Put TEXT after the prompt of chat BUFFER, unless something is typed there."
  (with-current-buffer buffer
    (unless (emacs-harness-chat--has-input)
      (emacs-harness-chat--replace-input text))))

(defun emacs-harness-chat-id (&optional buffer)
  "Return the current ACP ID of BUFFER, or nil while opening."
  (with-current-buffer (or buffer (current-buffer))
    (when emacs-harness-chat--session
      (emacs-harness-acp-session-id emacs-harness-chat--session))))

(defun emacs-harness-chat-transcript-end ()
  "Return the accessible end of published output, excluding the draft."
  (when (and (derived-mode-p 'emacs-harness-chat-mode) emacs-harness-chat--tail)
    (min (point-max) (marker-position emacs-harness-chat--tail))))

(defun emacs-harness-chat-input-text ()
  "Return the unsent text in the current chat."
  (save-restriction
    (widen)
    (buffer-substring-no-properties emacs-harness-chat--input (point-max))))

(provide 'emacs-harness-chat-state)
;;; emacs-harness-chat-state.el ends here
