;;; emacs-harness-chat.el --- Conversations with the elmee agent -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Keywords: tools, convenience

;; This file is not part of GNU Emacs.

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A chat buffer is one conversation with the elmee agent about one
;; directory.  What the agent says streams in above the prompt, so the
;; next message can be typed while it works; RET sends.
;;
;; `emacs-harness-ask' opens the chat for wherever you are — the project of the
;; current buffer — and hands the agent the active region, or with a
;; prefix argument the whole file, to talk about.
;;
;; Inside a chat:
;;
;;   RET        send                   C-c C-k   stop the turn
;;   C-j        newline                C-c C-n   start a new conversation
;;   M-p / M-n  earlier messages       C-c C-s   past conversations
;;   C-c C-/    pick a skill           C-c C-m   switch the model
;;   TAB        complete a /skill name C-c C-r   go back to before a message
;;                                     C-c C-b   return to a line left behind
;;
;; RET while the agent works does not wait for it: what is typed reaches
;; the turn in flight as a correction.  Going back (C-c C-r) rewinds the
;; conversation, the files, or both to before a message, and hands that
;; message back to be edited; what followed it stays, as a line C-c C-b
;; returns to.
;;
;; Skills are what the agent calls its `/name' commands: typing
;; `/review src/' sends the skill named review with those arguments.
;; The header line shows what the conversation is about, the model, how
;; full its context is and the step of the plan it is on.
;;
;; `emacs-harness-sessions' (in emacs-harness-sessions.el) lists the conversations kept
;; for a directory, newest first, to return to one (RET), start another
;; (n), rename one (r) or delete one (d).
;; A conversation is a file elmee keeps; nothing about it lives in Emacs,
;; so it is there again after a restart.
;;
;; A question the agent asks arrives in the minibuffer, with the options
;; it offered as completions.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'button)
(require 'tabulated-list)
(require 'project)
(require 'emacs-harness-acp)
(require 'emacs-harness-markdown)
(require 'emacs-harness-tools)
(require 'emacs-harness-ui)
(require 'emacs-harness-composer)
(require 'emacs-harness-delivery)
(require 'emacs-harness-table)
(require 'emacs-harness-inspect)
(require 'emacs-harness-review)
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

(defvar emacs-harness-chat-prefix "◆"
  "Prefix for a reply displayed outside the chat.")

(defvar-local emacs-harness-chat--origin nil
  "Editor location attached to the next message in this chat.")

(defvar-local emacs-harness-chat--tools nil
  "Tools granted to this conversation when it was created.")

(defvar-local emacs-harness-chat--finish nil
  "Function called with why it stopped when a turn ends.")

(autoload 'emacs-harness-sessions "emacs-harness-sessions" nil t)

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

;;;; A dedicated draft with an independent undo history

(defcustom emacs-harness-chat-input-style 'inline
  "Use inline input or split tall chat windows automatically on entry."
  :type '(choice (const inline) (const auto)) :group 'emacs-harness)

(defvar-local emacs-harness-chat--editor nil "Independent input buffer, when docked.")

(defvar-local emacs-harness-chat-draft-change-hook nil
  "Local listeners for unsent input changes in either layout.")

(defun emacs-harness-chat--input-changed (beg _end _old)
  "Notify the owning conversation about input edits at BEG."
  (when (and (not inhibit-read-only)
             (or emacs-harness-composer-owner
                 (and emacs-harness-chat--input (>= beg emacs-harness-chat--input))))
    (let ((owner (or emacs-harness-composer-owner (current-buffer))))
      (when (buffer-live-p owner)
        (with-current-buffer owner (run-hooks 'emacs-harness-chat-draft-change-hook))))))

(defun emacs-harness-chat--has-input ()
  "Return non-nil if there is any text in the active draft."
  (if (buffer-live-p emacs-harness-chat--editor)
      (> (buffer-size emacs-harness-chat--editor) 0)
    (and emacs-harness-chat--input (<= emacs-harness-chat--input (buffer-size)))))

(defun emacs-harness-chat--replace-input (text)
  "Replace the active draft with TEXT without editing the transcript."
  (let* ((docked (buffer-live-p emacs-harness-chat--editor))
         (start (unless docked emacs-harness-chat--input)))
    (with-current-buffer (if docked emacs-harness-chat--editor (current-buffer))
      (let ((buffer-undo-list t))
        (delete-region (or start (point-min)) (point-max))
        (goto-char (point-max))
        (insert text))
      (setq buffer-undo-list nil)
      (when docked (set-buffer-modified-p nil)))))

(defun emacs-harness-chat--render-input ()
  "Render the protected input boundary using the current layout."
  (let ((docked (buffer-live-p emacs-harness-chat--editor))
        (inhibit-read-only t) (buffer-undo-list t))
    (delete-region emacs-harness-chat--tail (point-max))
    (goto-char (point-max))
    (insert (propertize (if docked "\n" (emacs-harness-ui-prompt "Message"))
                        'read-only t 'rear-nonsticky t 'front-sticky t))
    (setq emacs-harness-chat--input (point-marker) buffer-read-only docked)
    (emacs-harness-ui-input (unless docked emacs-harness-chat--input))))

(defun emacs-harness-chat--inline (text offset)
  "Restore inline TEXT and cursor OFFSET when the separate editor closes."
  (setq emacs-harness-chat--editor nil)
  (widen)
  (emacs-harness-chat--render-input)
  (emacs-harness-chat--replace-input text)
  (goto-char (+ emacs-harness-chat--input offset)))

(defun emacs-harness-chat--editor-ack ()
  "Acknowledge only messages visible at the bottom of the history."
  (when-let* ((owner emacs-harness-composer-owner)
              ((buffer-live-p owner))
              (win (get-buffer-window owner)))
    (with-current-buffer owner
      (when (and (>= (window-point win) emacs-harness-chat--tail)
                 (pos-visible-in-window-p emacs-harness-chat--tail win))
        (emacs-harness-read)))))

(defun emacs-harness-chat--editor-quit ()
  "Hide the input split and the conversation without stopping work."
  (interactive)
  (let ((win (selected-window)))
    (emacs-harness-composer-source)
    (when (and (window-live-p win) (not (eq win (selected-window))))
      (delete-window win))
    (quit-window)))

(defun emacs-harness-chat--editor-source ()
  "Visit the owner of the selected draft."
  (interactive)
  (emacs-harness-composer-source)
  (when (and (>= (point) emacs-harness-chat--tail) emacs-harness-chat--blocks)
    (emacs-harness-chat-previous-block)))

(defun emacs-harness-chat--editor-header ()
  "Return a compact identity and attachment count for the draft."
  (when (buffer-live-p emacs-harness-composer-owner)
    (with-current-buffer emacs-harness-composer-owner
      (emacs-harness-ui-format
       (format " %s · %d attached · %s"
               (if emacs-harness-chat--busy "Steer" "Message")
               (length emacs-harness-chat--attached) (buffer-name))))))

(defun emacs-harness-chat--editor-capf ()
  "Complete slash commands using the associated session."
  (when (buffer-live-p emacs-harness-composer-owner)
    (let ((emacs-harness-chat--commands
           (buffer-local-value 'emacs-harness-chat--commands emacs-harness-composer-owner))
          (emacs-harness-chat--input (point-min)))
      (emacs-harness-chat--complete-skill))))

(defun emacs-harness-chat--setup-editor (owner)
  "Install local shortcuts for drafting in OWNER."
  (let ((map (make-sparse-keymap)) actions)
    (set-keymap-parent map emacs-harness-composer-mode-map)
    (pcase-dolist (`(,key ,label ,fn)
                   '(("RET" "Submit input" emacs-harness-chat-send)
                     ("C-c C-a" "Inspect context" emacs-harness-chat-context-view)
                     ("C-c C-z" "Reconnect" emacs-harness-chat-reconnect)
                     ("C-c C-v" "Toggle earlier messages" emacs-harness-chat-history-size)
                     ("C-c C-u" "Recover earlier draft" emacs-harness-chat-recover)
                     ("C-c C-k" "Stop request" emacs-harness-chat-abort)
                     ("C-c C-y" "Answer question" emacs-harness-chat-answer)
                     ("C-c C-m" "Select model" emacs-harness-chat-model)
                     ("C-c C-s" "Saved sessions" emacs-harness-sessions)
                     ("C-c C-n" "New conversation" emacs-harness-chat-new)
                     ("C-c C-r" "Rewind" emacs-harness-chat-rewind)
                     ("C-c C-b" "Switch branch" emacs-harness-chat-branches)
                     ("C-c C-/" "Complete skill" emacs-harness-chat-skill)
                     ("C-c C-f" "Visit file" emacs-harness-chat-files)
                     ("C-c C-l" "Workspace" emacs-harness-views)
                     ("C-c C-d" "Use inline input" emacs-harness-chat-toggle-input)
                     ("M-p" "Earlier input" emacs-harness-chat-earlier)
                     ("M-n" "Later input" emacs-harness-chat-later)))
      (let ((command (lambda ()
                       (interactive)
                       (unless (buffer-live-p owner) (user-error "Conversation closed"))
                       (with-current-buffer owner (call-interactively fn)))))
        (define-key map (kbd key) command)
        (push (cons label command) actions)))
    (define-key map (kbd "C-c C-e") #'emacs-harness-composer-expand)
    (define-key map (kbd "C-c i") (lookup-key map (kbd "C-c C-a")))
    (define-key map (kbd "C-c q") #'emacs-harness-chat--editor-quit)
    (define-key map (kbd "C-c C-j") #'emacs-harness-chat--editor-source)
    (add-hook 'after-change-functions #'emacs-harness-chat--input-changed nil t)
    (add-hook 'post-command-hook #'emacs-harness-chat--editor-ack nil t)
    (define-key map (kbd "C-c ?") #'emacs-harness-ui-choose)
    (define-key map (kbd "C-j") #'newline)
    (define-key map (kbd "TAB") #'completion-at-point)
    (use-local-map map)
    (add-hook 'completion-at-point-functions #'emacs-harness-chat--editor-capf nil t)
    (setq-local emacs-harness-inspect-owner owner
                emacs-harness-ui-sections
                (list (list "Message" #'emacs-harness-chat--editor-source
                            #'emacs-harness-composer-expand (lookup-key map (kbd "C-c i"))
                            (lookup-key map (kbd "C-c C-u")) (lookup-key map (kbd "RET"))
                            (lookup-key map (kbd "C-c C-k")) (lookup-key map (kbd "C-c C-y")))
                      (list "Navigate" (lookup-key map (kbd "M-p")) (lookup-key map (kbd "M-n"))
                            (lookup-key map (kbd "C-c C-l")) (lookup-key map (kbd "C-c C-f"))))
                header-line-format '(:eval (emacs-harness-chat--editor-header))
                mode-line-format
                '(:eval (emacs-harness-ui-hints
                         (max 1 (- (window-body-width) 3)) "C-c ?"
                         '("RET submit" "C-j newline" "C-c C-j history" "C-c C-a context")))
                emacs-harness-ui-target
                (lambda () (buffer-local-value 'emacs-harness-chat--session owner))
                emacs-harness-ui-actions
                (lambda ()
                  (append '(("Read history" . emacs-harness-chat--editor-source)
                            ("Toggle height" . emacs-harness-composer-expand)
                            ("Hide chat" . emacs-harness-chat--editor-quit))
                          (cl-remove-if
                           (lambda (item)
                             (pcase (car item)
                               ("Reconnect" (not (buffer-local-value 'emacs-harness-chat--failure owner)))
                               ("Toggle earlier messages"
                                (not (nth 239 (buffer-local-value 'emacs-harness-chat--blocks owner))))
                               ("Stop request" (not (emacs-harness-chat-busy-p owner)))
                               ((or "Rewind" "Switch branch")
                                (or (emacs-harness-chat-busy-p owner) (not (emacs-harness-chat-id owner))))
                               ("New conversation" (emacs-harness-chat-busy-p owner))
                               ("Submit input" (zerop (buffer-size)))
                               ("Answer question" (not (buffer-local-value 'emacs-harness-chat--questions owner)))
                               ("Recover earlier draft" (not (buffer-local-value 'emacs-harness-chat--recoveries owner)))))
                           actions))))))

(defun emacs-harness-chat--dock ()
  "Focus this chat's draft or create an independent input editor."
  (if (buffer-live-p emacs-harness-chat--editor)
      (emacs-harness-composer-display emacs-harness-chat--editor)
    (let* ((owner (current-buffer))
           (offset (max 0 (- (point) emacs-harness-chat--input)))
           (text (emacs-harness-chat-input-text))
           (editor (emacs-harness-composer-create text #'emacs-harness-chat--inline)))
      (condition-case err
          (progn
            (with-current-buffer editor
              (goto-char (+ (point-min) offset))
              (emacs-harness-chat--setup-editor owner))
            (emacs-harness-composer-display editor)
            (with-current-buffer owner
              (setq emacs-harness-chat--editor editor)
              (emacs-harness-chat--render-input)
              (setq buffer-undo-list nil)))
        (error
         (when (buffer-live-p editor)
           (with-current-buffer editor (setq emacs-harness-composer--release nil))
           (emacs-harness-composer-close editor))
         (signal (car err) (cdr err)))))))

(defun emacs-harness-chat-toggle-input ()
  "Switch between a docked input editor and a single chat window."
  (interactive)
  (when (derived-mode-p 'emacs-harness-composer-mode)
    (emacs-harness-composer-source))
  (unless (derived-mode-p 'emacs-harness-chat-mode) (user-error "Open a chat first"))
  (when (buffer-narrowed-p) (user-error "Widen the chat with C-x n w first"))
  (if (buffer-live-p emacs-harness-chat--editor)
      (progn
        (when-let* ((win (get-buffer-window (current-buffer)))) (select-window win))
        (let ((offset (with-current-buffer emacs-harness-chat--editor (1- (point)))))
          (emacs-harness-composer-close emacs-harness-chat--editor)
          (unless (buffer-live-p emacs-harness-chat--editor)
            (goto-char (+ emacs-harness-chat--input offset))))
        (setq-local emacs-harness-chat-input-style 'inline))
    (emacs-harness-chat--dock)))

(defun emacs-harness-chat-focus ()
  "Focus the input on an explicit visit, falling back to inline on small frames."
  (if (or (buffer-live-p emacs-harness-chat--editor)
          (and (eq emacs-harness-chat-input-style 'auto)
               (or (>= (window-body-height) 16)
                   (emacs-harness-composer-slot (selected-window)))))
      (condition-case nil (emacs-harness-chat--dock)
        (user-error
         (when (buffer-live-p emacs-harness-chat--editor)
           (emacs-harness-chat-toggle-input))))
    (when (emacs-harness-chat--reading-p)
      (emacs-harness-chat-input))))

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


(defun emacs-harness-chat--reading-p ()
  "Whether point is outside the editable input."
  (or (buffer-live-p emacs-harness-chat--editor)
      (and emacs-harness-chat--input (< (point) emacs-harness-chat--input))))

(defun emacs-harness-chat-input ()
  "Go to the draft without submitting it."
  (interactive)
  (if (buffer-live-p emacs-harness-chat--editor)
      (emacs-harness-chat--dock)
    (goto-char (if (and emacs-harness-chat--draft-point
                      (marker-buffer emacs-harness-chat--draft-point)
                      (>= emacs-harness-chat--draft-point emacs-harness-chat--input))
                 emacs-harness-chat--draft-point
               (point-max)))))

(defvar-local emacs-harness-chat--older nil "Hidden prefix of a long transcript.")
(defvar-local emacs-harness-chat--full nil "Keep earlier messages visible.")

(defun emacs-harness-chat--window-history ()
  "Limit redisplay to recent blocks while the reader follows the tail."
  (when (overlayp emacs-harness-chat--older) (delete-overlay emacs-harness-chat--older))
  (setq emacs-harness-chat--older nil)
  (when-let* ((cut (and (not emacs-harness-chat--full)
                        (nth 239 emacs-harness-chat--blocks)))
              ((> cut (point-min))) ((>= (point) cut))
              ((not (use-region-p)))
              ((cl-every (lambda (win) (>= (window-point win) cut))
                         (get-buffer-window-list (current-buffer) nil t))))
    (let ((ov (make-overlay (point-min) cut)))
      (setq emacs-harness-chat--older ov)
      (overlay-put ov 'invisible t)
      (overlay-put ov 'before-string (propertize "Earlier messages · C-c C-v to reveal\n" 'face 'shadow))
      (overlay-put ov 'isearch-open-invisible #'delete-overlay))))

(defun emacs-harness-chat-history-size ()
  "Toggle full transcript display, keeping all text available for search."
  (interactive)
  (setq emacs-harness-chat--full (not emacs-harness-chat--full))
  (emacs-harness-chat--window-history))

(defun emacs-harness-chat-previous-block ()
  "Visit the previous message, remembering the draft cursor."
  (interactive)
  (unless (emacs-harness-chat--reading-p)
    (setq emacs-harness-chat--draft-point (point-marker)))
  (goto-char (or (cl-find-if (lambda (m) (< m (point))) emacs-harness-chat--blocks)
                 (user-error "No earlier message")))
  (when (and (overlayp emacs-harness-chat--older) (invisible-p (point)))
    (emacs-harness-chat-history-size)))

(defun emacs-harness-chat-next-block ()
  "Visit the next message, or return to input from the last one."
  (interactive)
  (let (next)
    (catch 'found
      (dolist (m emacs-harness-chat--blocks)
        (if (> m (point)) (setq next m) (throw 'found nil))))
    (if next (goto-char next) (emacs-harness-chat-input))))

(defun emacs-harness-chat-jump ()
  "Toggle between the latest output and the draft."
  (interactive)
  (if (emacs-harness-chat--reading-p)
      (emacs-harness-chat-input)
    (emacs-harness-chat-previous-block)))

(defun emacs-harness-chat-next-link ()
  "Visit the next link in the transcript."
  (interactive)
  (forward-button 1 t))

(defun emacs-harness-chat-previous-link ()
  "Visit the previous link in the transcript."
  (interactive)
  (backward-button 1 t))

(defun emacs-harness-chat-return ()
  "Open the link at point, return to input, or send only from input."
  (interactive)
  (cond ((not (emacs-harness-chat--reading-p)) (emacs-harness-chat-send))
        ((button-at (point)) (push-button))
        (t (emacs-harness-chat-input))))

(defun emacs-harness-chat--draft-reply (quote)
  "Prepare a reply with optional QUOTE, keeping any existing input."
  (if (buffer-live-p emacs-harness-chat--editor)
      (progn
        (emacs-harness-chat--dock)
        (goto-char (point-max))
        (when quote
          (unless (bobp) (insert "\n"))
          (insert "> " quote "\n")))
    (goto-char (point-max))
    (when quote
      (unless (= (point) emacs-harness-chat--input) (insert "\n"))
      (insert "> " quote "\n"))))

(defun emacs-harness-chat-reply-here ()
  "Quote the selected passage or current transcript line in the draft."
  (interactive)
  (let* ((region (use-region-p))
         (start (if region (region-beginning) (line-beginning-position)))
         (end (if region (region-end) (line-end-position))))
    (unless (and (< start end) (<= end emacs-harness-chat--tail))
      (user-error "Select part of the transcript"))
    (deactivate-mark)
    (emacs-harness-chat--draft-reply
     (string-replace "\n" "\n> " (buffer-substring-no-properties start end)))))

(defun emacs-harness-chat-files ()
  "Choose a file link or an edited file, retaining any line number."
  (interactive)
  (let ((items (mapcar (lambda (path) (cons path path)) emacs-harness-chat--touched))
        (pos (point-min)) link)
    (while (and (setq link (next-button pos t))
                (< (button-start link) emacs-harness-chat--tail))
      (setq pos (button-end link))
      (when-let* ((file (button-get link 'file)))
        (push (cons (format "%s:%s" file (or (button-get link 'line) 1)) link) items)))
    (unless items (user-error "No linked or edited files"))
    (when-let* ((target (if (cdr items)
                            (cdr (assoc (completing-read "Visit file: " items nil t) items))
                          (cdar items))))
      (if (stringp target) (find-file-other-window target) (button-activate target)))))

(defvar-local emacs-harness-chat--review-token nil "Identity of the latest chat turn.")

(defun emacs-harness-chat--reviews ()
  "Describe questions, failed requests and file activity in this conversation."
  (append
   (when emacs-harness-chat--questions
     (let* ((question (caar emacs-harness-chat--questions))
            (form (plist-get (plist-get question :mode) :form))
            (field (cadr (plist-get (plist-get form :requestedSchema) :properties))))
       (list (emacs-harness-review-item
              :id (list 'ask emacs-harness-chat--review-token emacs-harness-chat--question-token)
              :kind 'question
              :title (or (plist-get field :title) "Agent needs input")
              :detail (or (plist-get field :description) "C-c C-y answers the oldest question.")
              :visit (lambda () (message "C-c C-y to answer"))))))
   (when emacs-harness-chat--failure
     (list (emacs-harness-review-item
            :id (cons 'failed emacs-harness-chat--review-token) :kind 'failure
            :title (truncate-string-to-width emacs-harness-chat--failure 100)
            :detail emacs-harness-chat--failure
            :visit (lambda () (goto-char emacs-harness-chat--tail)))))
   (when emacs-harness-chat--touched
     (list (emacs-harness-review-item
            :id (cons 'files emacs-harness-chat--review-token) :kind 'files
            :title (format "%d files reported by tools" (length emacs-harness-chat--touched))
            :detail (string-join emacs-harness-chat--touched "\n")
            :visit (lambda () (message "C-c C-f to inspect reported files")))))))

(defun emacs-harness-chat--actions ()
  "Return the applicable keyboard actions."
  (append
   '(("Toggle input layout" . emacs-harness-chat-toggle-input))
   '(("Inspect context" . emacs-harness-chat-context-view))
   (when (nth 239 emacs-harness-chat--blocks)
     '(("Toggle earlier messages" . emacs-harness-chat-history-size)))
   (when (and emacs-harness-chat--session
              (not (emacs-harness-acp-session-state emacs-harness-chat--session)))
     '(("Reconnect" . emacs-harness-chat-reconnect)))
   (and emacs-harness-chat--recoveries '(("Recover earlier draft" . emacs-harness-chat-recover)))
   (and emacs-harness-chat--questions '(("Answer question" . emacs-harness-chat-answer)))
   (if emacs-harness-chat--busy
       '(("Stop turn" . emacs-harness-chat-abort))
     (append '(("New conversation" . emacs-harness-chat-new))
             (when (and emacs-harness-chat--session
                        (emacs-harness-acp-session-id emacs-harness-chat--session))
               '(("Rewind" . emacs-harness-chat-rewind)
                 ("Switch branch" . emacs-harness-chat-branches)))))
   (if (emacs-harness-chat--reading-p)
       '(("Return to draft" . emacs-harness-chat-input)
         ("Quote in reply" . emacs-harness-chat-reply-here)
         ("Next message" . emacs-harness-chat-next-block)
         ("Previous message" . emacs-harness-chat-previous-block)
         ("Next link" . emacs-harness-chat-next-link))
     (append '(("Expand draft" . emacs-harness-ui-expand-draft)
               ("Read latest message" . emacs-harness-chat-jump)
               ("Insert newline" . newline)
               ("Complete skill" . emacs-harness-chat-skill)
               ("Earlier input" . emacs-harness-chat-earlier)
               ("Later input" . emacs-harness-chat-later))
             (when (and emacs-harness-chat--input (< emacs-harness-chat--input (point-max)))
               (list (cons (if emacs-harness-chat--busy "Steer turn" "Send message")
                           #'emacs-harness-chat-return)))))
   '(("Find conversation" . emacs-harness-find)
     ("Workspace" . emacs-harness-views)
     ("Files" . emacs-harness-chat-files)
     ("Saved sessions" . emacs-harness-sessions)
     ("Select model" . emacs-harness-chat-model)
     ("Close view" . quit-window))))

(defun emacs-harness-chat--keys ()
  "Show keyboard hints for the focused surface."
  (let ((reading (emacs-harness-chat--reading-p)))
    (emacs-harness-ui-format
     (emacs-harness-ui-hints
      (max 1 (- (window-body-width) 3)) (if reading "?" "C-c ?")
      (if reading '("C-c C-j input" "n/p messages" "RET open" "r quote" "TAB link")
        (append (if emacs-harness-chat--busy '("C-c C-k stop" "RET steer") '("RET send"))
                '("C-j newline" "C-c C-e expand" "C-c C-j history" "C-c C-l chats")))))))

;;;; The buffer

(defvar emacs-harness-chat-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'emacs-harness-chat-return)
    (define-key map (kbd "C-c C-j") #'emacs-harness-chat-jump)
    (define-key map (kbd "C-c C-l") #'emacs-harness-views)
    (define-key map (kbd "C-c C-f") #'emacs-harness-chat-files)
    (define-key map (kbd "C-c C-y") #'emacs-harness-chat-answer)
    (define-key map (kbd "C-c ?") #'emacs-harness-ui-choose)
    (define-key map (kbd "C-c q") #'quit-window)
    (dolist (pair '(("n" . emacs-harness-chat-next-block)
                    ("p" . emacs-harness-chat-previous-block)
                    ("r" . emacs-harness-chat-reply-here)
                    ("?" . emacs-harness-ui-choose)
                    ("q" . quit-window)
                    ("<backtab>" . emacs-harness-chat-previous-link)))
      (define-key map (kbd (car pair))
                  `(menu-item "" ,(cdr pair) :filter
                              ,(lambda (cmd) (and (emacs-harness-chat--reading-p) cmd)))))
    (define-key map (kbd "C-j") #'newline)
    (define-key map (kbd "TAB")
                `(menu-item "" completion-at-point :filter
                            ,(lambda (cmd) (if (emacs-harness-chat--reading-p)
                                               #'emacs-harness-chat-next-link cmd))))
    (define-key map (kbd "M-p") #'emacs-harness-chat-earlier)
    (define-key map (kbd "M-n") #'emacs-harness-chat-later)
    (define-key map (kbd "C-c C-k") #'emacs-harness-chat-abort)
    (define-key map (kbd "C-c C-n") #'emacs-harness-chat-new)
    (define-key map (kbd "C-c C-s") #'emacs-harness-sessions)
    (define-key map (kbd "C-c C-m") #'emacs-harness-chat-model)
    (define-key map (kbd "C-c C-/") #'emacs-harness-chat-skill)
    (define-key map (kbd "C-c C-r") #'emacs-harness-chat-rewind)
    (define-key map (kbd "C-c C-b") #'emacs-harness-chat-branches)
    map)
  "Keymap for `emacs-harness-chat-mode'.")

(define-key emacs-harness-chat-mode-map (kbd "C-c C-d") #'emacs-harness-chat-toggle-input)
(define-key emacs-harness-chat-mode-map (kbd "C-c i") #'emacs-harness-chat-context-view)
(define-key emacs-harness-chat-mode-map (kbd "C-c C-a") #'emacs-harness-chat-context-view)
(define-key emacs-harness-chat-mode-map (kbd "C-c C-v") #'emacs-harness-chat-history-size)
(define-key emacs-harness-chat-mode-map (kbd "C-c C-z") #'emacs-harness-chat-reconnect)
(define-key emacs-harness-chat-mode-map (kbd "C-c C-u") #'emacs-harness-chat-recover)
(define-key emacs-harness-chat-mode-map (kbd "C-a") #'emacs-harness-ui-home)
(define-key emacs-harness-chat-mode-map (kbd "C-c C-e") #'emacs-harness-ui-expand-draft)

(defun emacs-harness-chat--no-line-numbers ()
  "Switch line numbers off again in this chat."
  (when (bound-and-true-p display-line-numbers-mode)
    (display-line-numbers-mode -1)))

(define-derived-mode emacs-harness-chat-mode fundamental-mode "Harness"
  "A conversation with the elmee agent.
\\<emacs-harness-chat-mode-map>\\[emacs-harness-chat-send] sends what is typed after the \
prompt, \\[emacs-harness-chat-abort] stops the turn,
\\[emacs-harness-sessions] lists past conversations and \\[emacs-harness-chat-new] starts \
a new one.

Killing the buffer ends its agent process; what was said stays in the
conversation elmee keeps, and `emacs-harness-sessions' returns to it."
  (visual-line-mode 1)
  (setq-local emacs-harness-markdown-page-function #'emacs-harness-chat--open-page
              line-spacing 0.15)
  (setq-local header-line-format '(:eval (emacs-harness-chat--header))
              mode-line-format '(:eval (emacs-harness-chat--keys))
              emacs-harness-ui-sections
              '(("Message" emacs-harness-ui-expand-draft emacs-harness-chat-jump
                 emacs-harness-chat-input emacs-harness-chat-reply-here
                 emacs-harness-chat-return newline emacs-harness-chat-skill
                 emacs-harness-chat-answer emacs-harness-chat-abort)
                ("Navigate" emacs-harness-chat-next-block emacs-harness-chat-previous-block
                 emacs-harness-chat-next-link emacs-harness-chat-files emacs-harness-views
                 emacs-harness-find emacs-harness-chat-earlier emacs-harness-chat-later)
                ("Conversation" emacs-harness-chat-new emacs-harness-sessions
                 emacs-harness-chat-model emacs-harness-chat-rewind emacs-harness-chat-branches))
              emacs-harness-ui-actions #'emacs-harness-chat--actions
              emacs-harness-ui-target
              (lambda () (list emacs-harness-chat--session (emacs-harness-chat--reading-p)))
              emacs-harness-reply-function #'emacs-harness-chat--draft-reply)
  (add-hook 'emacs-harness-inspect-functions #'emacs-harness-chat--context-items nil t)
  (emacs-harness-review-register #'emacs-harness-chat--reviews)
  (add-hook 'after-change-functions #'emacs-harness-chat--input-changed nil t)
  (add-hook 'post-command-hook #'emacs-harness-chat--ack nil t)
  ;; A conversation is not a file: a wish for line numbers everywhere is
  ;; the first one most people make, and it numbered what the agent said.
  (add-hook 'display-line-numbers-mode-hook #'emacs-harness-chat--no-line-numbers nil t)
  (add-hook 'completion-at-point-functions #'emacs-harness-chat--complete-skill nil t)
  (add-hook 'change-major-mode-hook #'emacs-harness-chat--shutdown nil t)
  (add-hook 'kill-buffer-hook #'emacs-harness-chat--shutdown nil t))

(defun emacs-harness-chat-command ()
  "Return the argv that serves conversations: elmee in ACP mode."
  (append (list emacs-harness-elmee-program "--acp") emacs-harness-elmee-args))

(defvar-local emacs-harness-chat-ready-hook nil
  "Run after the current conversation has opened or resumed.")

(defvar-local emacs-harness-chat--standard nil "Whether this is a default chat.")

(defun emacs-harness-chat-standard-p ()
  "Return non-nil for a normal chat without a custom profile."
  emacs-harness-chat--standard)

(defun emacs-harness-chat-available-p ()
  "Whether the chat can accept a new request without forwarding attachments."
  (and emacs-harness-chat--session
       (eq (emacs-harness-acp-session-state emacs-harness-chat--session) t)
       (not (emacs-harness-chat-busy-p)) (not emacs-harness-chat--attached)
       (not emacs-harness-chat--questions)))

(defun emacs-harness-chat-open (directory &rest options)
  "Return the chat buffer for DIRECTORY, creating it when needed.
OPTIONS is a plist: `:name' is the buffer's name, `:command' the agent's
argv (default `emacs-harness-chat-command'), `:start' a function called before
every turn with what was asked (or the symbol `note'), free to refuse it
by signalling, and `:finish' one called with why it stopped whenever a
turn ends.  Pass `:tools nil' for a chat without editor tools.
Pass `:origin' to bind actions to an explicit editor location."
  (let* ((origin (or (plist-get options :origin)
                     (unless (or (minibufferp) (derived-mode-p 'emacs-harness-chat-mode))
                       (emacs-harness-live-place))))
         (directory (file-name-as-directory (expand-file-name directory)))
         (name (or (plist-get options :name)
                   (format "*Harness: %s*"
                           (file-name-nondirectory
                            (directory-file-name directory)))))
         (buffer (get-buffer-create name)))
    (with-current-buffer buffer
      (when (and (derived-mode-p 'emacs-harness-chat-mode)
                 (or (not (equal directory emacs-harness-chat--directory))
                     (and (plist-member options :tools)
                          (not (equal (plist-get options :tools) emacs-harness-chat--tools)))))
        (user-error "Chat already belongs to a different directory or tool set"))
      (unless (derived-mode-p 'emacs-harness-chat-mode)
        (emacs-harness-chat-mode)
        (setq emacs-harness-chat--standard
              (not (cl-some (lambda (k) (plist-member options k))
                            '(:tools :command :start :finish)))
              emacs-harness-chat--directory directory
              default-directory directory
              emacs-harness-chat--tools (if (plist-member options :tools)
                                            (plist-get options :tools)
                                          emacs-harness-tools)
              emacs-harness-chat--start (plist-get options :start)
              emacs-harness-chat--finish (plist-get options :finish)
              emacs-harness-chat--agent (emacs-harness-acp-agent
                                         (or (plist-get options :command)
                                             (emacs-harness-chat-command))))
        (emacs-harness-chat--converse (plist-get options :resume)))
      (when origin (setq emacs-harness-chat--origin origin)))
    buffer))

(defun emacs-harness-chat--clear (&optional intro)
  "Empty this chat down to its prompt, with the keys said first when INTRO."
  (emacs-harness-forget)
  (when (overlayp emacs-harness-chat--older) (delete-overlay emacs-harness-chat--older))
  (setq emacs-harness-chat--older nil emacs-harness-chat--full nil)
  (setq emacs-harness-chat--review-token (make-symbol "conversation")
        emacs-harness-chat--failure nil emacs-harness-chat--touched nil
        emacs-harness-chat--questions nil emacs-harness-answer-function nil
        emacs-harness-chat--blocks nil emacs-harness-chat--draft-point nil
        emacs-harness-chat--saved-input nil buffer-undo-list nil)
  (let ((inhibit-read-only t) (buffer-undo-list t))
    (erase-buffer)
    (setq emacs-harness-chat--tail (point-marker)
          emacs-harness-chat--calls (make-hash-table :test #'equal)
          emacs-harness-chat--busy nil emacs-harness-chat--thinking nil
          emacs-harness-chat--compacting nil emacs-harness-chat--children nil
          emacs-harness-chat--pen nil emacs-harness-chat--fence nil
          emacs-harness-chat--plan nil emacs-harness-chat--attached nil
          emacs-harness-chat--said nil emacs-harness-chat--recall nil)
    (emacs-harness-chat--stop-clock)
    (when intro
      (emacs-harness-chat--insert
       (format "◆ %s\n" (file-name-nondirectory
                         (directory-file-name emacs-harness-chat--directory)))
       'emacs-harness-markdown-heading)
      (emacs-harness-chat--insert
       "Write below.  C-c ? opens commands.\n" 'emacs-harness-chat-note))
    (emacs-harness-chat--render-input)
    (when (buffer-live-p emacs-harness-chat--editor)
      (emacs-harness-chat--replace-input "")))
  (emacs-harness-publish 'ready "Ready"))

(defun emacs-harness-chat--replayed (note)
  "End the playing back of a conversation into this chat; add NOTE."
  (emacs-harness-chat-note note)
  (goto-char (point-max))
  (emacs-harness-chat--window-history)
  (when emacs-harness-activity-hook
    (cl-loop for (mark next) on (reverse (seq-take emacs-harness-chat--blocks 20))
             do (emacs-harness-publish
                 'ready (buffer-substring-no-properties
                         mark (min (or next emacs-harness-chat--tail) (+ mark 240)))
                 "History" mark))))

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
    (emacs-harness-acp-close emacs-harness-chat--session))
  (setq emacs-harness-chat--recoveries nil emacs-harness-chat--origin nil)
  (emacs-harness-chat--clear (not resume))
  (when-let* ((draft (assoc resume emacs-harness-chat--drafts)))
    (setq emacs-harness-chat--drafts (assoc-delete-all resume emacs-harness-chat--drafts)
          emacs-harness-chat--attached (nth 2 draft)
          emacs-harness-chat--recoveries (nth 3 draft)
          emacs-harness-chat--origin (nth 4 draft))
    (emacs-harness-chat--replace-input (cadr draft)))
  (setq emacs-harness-chat--usage nil emacs-harness-chat--title nil)
  (let ((buffer (current-buffer)))
    (cl-flet ((in-chat (function)
                (lambda (&rest args)
                  (when (buffer-live-p buffer)
                    (with-current-buffer buffer (apply function args))))))
      (setq emacs-harness-chat--session
            (emacs-harness-acp-open
             emacs-harness-chat--agent emacs-harness-chat--directory
             :resume resume
             ;; What the agent may ask of this Emacs, and do in it.
             :tools emacs-harness-chat--tools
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
             :on-exit (in-chat #'emacs-harness-chat--on-exit)))))
  ;; Opened now rather than with the first message: the skills to complete
  ;; and the models to choose from are things the session says when it
  ;; opens, and a conversation nothing was said in leaves nothing behind.
  (condition-case nil
      (let ((chat (current-buffer)) (session emacs-harness-chat--session))
        (emacs-harness-acp-ensure
         session (lambda ()
                   (when (buffer-live-p chat)
                     (with-current-buffer chat
                       (when (eq emacs-harness-chat--session session)
                         (run-hooks 'emacs-harness-chat-ready-hook)))))))
    (error nil))
  (when resume
    ;; Playing back ends when the session has opened; what it wrote is
    ;; then an ordinary transcript, to be dressed like one.
    (emacs-harness-acp-ensure emacs-harness-chat--session
                              (let ((buffer (current-buffer)))
                                (lambda ()
                                  (when (buffer-live-p buffer)
                                    (with-current-buffer buffer
                                      (emacs-harness-chat--replayed
                                       "— earlier conversation, resumed —\n"))))))))

(defun emacs-harness-chat--shutdown ()
  "End the agent process of the chat being killed."
  (when (buffer-live-p emacs-harness-chat--editor)
    (let ((editor emacs-harness-chat--editor))
      (setq emacs-harness-chat--editor nil)
      (with-current-buffer editor
        (setq emacs-harness-composer--release nil)
        (if (zerop (buffer-size))
            (emacs-harness-composer-close editor)
          (dolist (win (get-buffer-window-list editor nil t))
            (set-window-dedicated-p win nil)
            (set-window-parameter win 'harness-composer nil))
          (text-mode)
          (rename-buffer (generate-new-buffer-name "*Unsent message*"))
          (setq-local header-line-format " Unsent text · conversation closed")
          (set-buffer-modified-p t)))))
  (when emacs-harness-chat--delivery
    (emacs-harness-delivery-finish emacs-harness-chat--delivery 'unknown "Chat closed"))
  (emacs-harness-chat--stop-clock)
  (when emacs-harness-chat--agent
    (emacs-harness-acp-shutdown emacs-harness-chat--agent)))

(defun emacs-harness-chat--header ()
  "Keep the active turn and stop command visible before optional details."
  (let* ((width (max 1 (1- (window-body-width))))
         (model (plist-get (emacs-harness-chat--option "model") :currentValue))
         (plan emacs-harness-chat--plan)
         (step (cl-find "in_progress" plan :test #'equal
                        :key (lambda (item) (plist-get item :status))))
         (title (or emacs-harness-chat--title
                    (file-name-nondirectory
                     (directory-file-name emacs-harness-chat--directory))))
         (subject (propertize (truncate-string-to-width
                               (car (split-string title "\n")) 48 nil nil "…")
                              'face 'bold))
         (state (when emacs-harness-chat--busy
                  (format "%s %ds"
                          (cond (emacs-harness-chat--compacting "making room")
                                (emacs-harness-chat--thinking "thinking")
                                (t "working"))
                          (floor (float-time (time-since emacs-harness-chat--busy))))))
         (primary (cond (emacs-harness-chat--preparing " Preparing · C-c C-k stop")
                        (emacs-harness-chat--questions " C-c C-y answer · Waiting")
                        (state
                         (concat (propertize " C-c C-k stop  " 'face 'help-key-binding)
                                 (propertize state 'face 'emacs-harness-chat-accent)))
                        (t (concat " ◆ " subject)))))
    (emacs-harness-ui-format
     (emacs-harness-ui-line
      width primary
      (when emacs-harness-chat--recoveries
        (format "C-c C-u recover %d" (length emacs-harness-chat--recoveries)))
      (when emacs-harness-chat--children
        (format "%d helping" (length emacs-harness-chat--children)))
      (when plan (format "plan %d/%d"
                         (cl-count "completed" plan :test #'equal
                                   :key (lambda (item) (plist-get item :status)))
                         (length plan)))
      (when emacs-harness-chat--attached
        (format "%d attached · C-c C-a" (length emacs-harness-chat--attached)))
      (and state "RET steers")
      (and step (car (split-string (or (plist-get step :content) "") "\n")))
      (when emacs-harness-chat--attached
        (mapconcat #'car emacs-harness-chat--attached ", "))
      (and state subject)
      (and model (propertize model 'face 'shadow))
      (pcase emacs-harness-chat--usage
        (`(,(and used (pred numberp)) . ,(and size (pred numberp) (pred (< 0))))
         (format "%d%% of context" (/ (* 100 used) size))))))))

(defun emacs-harness-chat--start-clock ()
  "Redraw the header every second for the length of a turn."
  (emacs-harness-chat--stop-clock)
  (let ((buffer (current-buffer)))
    (setq emacs-harness-chat--clock
          (run-at-time 1 1 (lambda ()
                             (when (get-buffer-window buffer t)
                               (force-mode-line-update t)))))))

(defun emacs-harness-chat--stop-clock ()
  "Stop redrawing the header of this chat."
  (when emacs-harness-chat--clock
    (cancel-timer emacs-harness-chat--clock)
    (setq emacs-harness-chat--clock nil)))

(defun emacs-harness-chat--option (id)
  "Return the session option called ID, a plist, or nil."
  (cl-find id emacs-harness-chat--options :test #'equal
           :key (lambda (option) (plist-get option :id))))

;;;; Writing into the transcript

(defun emacs-harness-chat--written (text face &optional prefix)
  "Return TEXT in FACE, read-only and set in, as the transcript has it.
Its lines are set in by PREFIX, by default `emacs-harness-chat--indent'."
  (let ((prefix (or prefix emacs-harness-chat--indent)))
    (apply #'propertize text 'read-only t 'front-sticky t
           'line-prefix prefix 'wrap-prefix prefix
           (and face (list 'face face)))))

(defun emacs-harness-chat--insert (text &optional face prefix)
  "Add TEXT (in FACE) to the transcript, above the prompt.
Its lines are set in by PREFIX, by default `emacs-harness-chat--indent'.  The
window keeps following the conversation unless it was scrolled away."
  (let* ((inhibit-read-only t)
         (followers (cl-remove-if-not
                     (lambda (win) (>= (window-point win) emacs-harness-chat--tail))
                     (get-buffer-window-list (current-buffer) nil t))))
    (emacs-harness-ui-output
     (lambda ()
       (save-excursion
         (goto-char emacs-harness-chat--tail)
         (insert (emacs-harness-chat--written text face prefix))
         (set-marker emacs-harness-chat--tail (point)))))
    (dolist (win followers)
      (when (and emacs-harness-chat--input (window-live-p win)
                 (eq (window-buffer win) (current-buffer))
                 (< (window-point win) emacs-harness-chat--input))
        (set-window-point win emacs-harness-chat--tail)))))

(defun emacs-harness-chat--dress (&optional all)
  "Dress the lines of the answer being written that are finished.
With ALL, the line still being written too: nothing more is coming."
  (when emacs-harness-chat--pen
    (let ((inhibit-read-only t) (buffer-undo-list t))
      (save-excursion
        (goto-char emacs-harness-chat--pen)
        (while (and (< (point) emacs-harness-chat--tail)
                    (or all (save-excursion
                              (search-forward "\n" emacs-harness-chat--tail t))))
          (let ((end (min (line-end-position) emacs-harness-chat--tail)))
            (setq emacs-harness-chat--fence
                  (emacs-harness-markdown-line (point) end emacs-harness-chat--fence
                                               emacs-harness-chat--directory emacs-harness-chat--indent))
            (goto-char (min (1+ end) emacs-harness-chat--tail))))
        (set-marker emacs-harness-chat--pen (point))))))

(defun emacs-harness-chat--fresh-line ()
  "Make sure the transcript ends at the start of a line.
Whatever is written next is not the answer: the answer so far is done,
and stands apart from what follows it."
  (let ((answered emacs-harness-chat--pen))
    (emacs-harness-chat--dress t)
    (setq emacs-harness-chat--pen nil emacs-harness-chat--fence nil)
    (unless (or (= emacs-harness-chat--tail (point-min))
                (eq (char-before emacs-harness-chat--tail) ?\n))
      (emacs-harness-chat--insert "\n"))
    (when answered (emacs-harness-chat--blank-line))))

(defun emacs-harness-chat--blank-line ()
  "Make sure the transcript ends in an empty line, unless it is empty."
  (unless (or (= emacs-harness-chat--tail (point-min))
              (equal (buffer-substring (max (point-min) (- emacs-harness-chat--tail 2))
                                       emacs-harness-chat--tail)
                     "\n\n"))
    (emacs-harness-chat--insert "\n")))

(defun emacs-harness-chat-note (text &optional face buffer)
  "Write TEXT into the transcript of BUFFER (default: this chat) as an aside.
It is shown in FACE, by default the one for things that are not the
conversation itself."
  (with-current-buffer (or buffer (current-buffer))
    (emacs-harness-chat--fresh-line)
    (emacs-harness-chat--insert text (or face 'emacs-harness-chat-note))))

(defun emacs-harness-chat--on-user (text)
  "Show TEXT as something the person said."
  (push text emacs-harness-chat--said)
  (emacs-harness-chat--fresh-line)
  (emacs-harness-chat--blank-line)
  (push (copy-marker emacs-harness-chat--tail) emacs-harness-chat--blocks)
  (when emacs-harness-chat--busy
    (emacs-harness-publish 'working text "You" emacs-harness-chat--tail))
  (emacs-harness-chat--insert (concat text "\n") 'emacs-harness-chat-said
                              (propertize "▎ " 'face 'emacs-harness-chat-accent))
  (emacs-harness-chat--insert "\n"))

(defun emacs-harness-chat--on-text (delta)
  "Stream answer DELTA, swallowing the blank chunks around tool activity.
Each line is dressed as it is finished, so the answer reads as it will
read while it is still arriving."
  (let ((leading (not emacs-harness-chat--pen)))
    (setq emacs-harness-chat--thinking nil)
    (when (and leading (not (string-empty-p (string-trim delta))))
      (emacs-harness-chat--fresh-line)
      (emacs-harness-chat--blank-line)
      (push (copy-marker emacs-harness-chat--tail) emacs-harness-chat--blocks)
      (setq emacs-harness-chat--pen (copy-marker emacs-harness-chat--tail)
            emacs-harness-chat--answer (copy-marker emacs-harness-chat--tail)))
    (emacs-harness-chat--insert (if leading (string-trim-left delta) delta))
    (when (string-search "\n" delta) (emacs-harness-chat--dress))))

(defun emacs-harness-chat--on-thought (delta)
  "Note that the model is reasoning; show DELTA when that is asked for."
  (setq emacs-harness-chat--thinking t)
  (when emacs-harness-chat-show-thoughts
    (emacs-harness-chat--insert delta 'emacs-harness-chat-note)))

(defun emacs-harness-chat--on-tool (call)
  "Log tool CALL as a line that its ending will finish."
  (setq emacs-harness-chat--thinking nil)
  (when (member (plist-get call :kind) '("edit" "delete" "move"))
    (dolist (location (append (plist-get call :locations) nil))
      (cl-pushnew (plist-get location :path) emacs-harness-chat--touched :test #'equal)))
  (emacs-harness-chat--fresh-line)
  (puthash (plist-get call :toolCallId) (cons (copy-marker emacs-harness-chat--tail) call)
           emacs-harness-chat--calls)
  (let ((title (emacs-harness-chat--call-title call)))
    (when (and emacs-harness-chat--busy (not emacs-harness-chat--questions))
      (emacs-harness-publish 'working title))
    (funcall emacs-harness-chat-activity-function (current-buffer) title)
    (emacs-harness-chat--insert (format "◦ %s\n" title) 'emacs-harness-chat-tool)))

(defun emacs-harness-chat-touched (buffer)
  "Return the files the agent's editing tools wrote in the last turn of BUFFER.
Absolute names.  What a shell command wrote is not among them: only a
tool that says what it edits is taken at its word."
  (buffer-local-value 'emacs-harness-chat--touched buffer))

(defun emacs-harness-chat--call-title (call)
  "Return the line that stands for tool CALL in the transcript.
It says what is being done rather than which tool does it: a command as
typed, a file by its name here, a question to this Emacs as one."
  (let* ((title (or (plist-get call :title) (plist-get call :kind) "tool"))
         (input (plist-get call :rawInput))
         (files (mapconcat
                 (lambda (location)
                   (file-relative-name (plist-get location :path)
                                       emacs-harness-chat--directory))
                 (plist-get call :locations) ", "))
         (line (lambda (text)
                 (truncate-string-to-width
                  (or (car (split-string (format "%s" (or text "")) "\n" t "[ \t]+"))
                      "")
                  72 nil nil "…"))))
    (cond
     ((plist-get input :what) (format "λ %s" (funcall line (plist-get input :what))))
     ((string-match "\\`mcp__emacs__\\([^ ]*\\)" title)
      (format "λ %s %s" (match-string 1 title) (funcall line (cadr input))))
     ((plist-get input :command)
      (format "$ %s" (funcall line (plist-get input :command))))
     ((and (member (plist-get call :kind) '("read" "edit" "delete" "move"))
           (not (string-empty-p files)))
      (format "%s %s" (plist-get call :kind) files))
     (t (funcall line title)))))

(defun emacs-harness-chat--on-tool-update (call)
  "Mark the line of tool CALL with how it ended.
A call that failed says why under its own line: what went wrong is the
part of a tool's output worth reading without being asked."
  (when-let* ((id (plist-get call :toolCallId))
              (begun (gethash id emacs-harness-chat--calls))
              (at (car begun)))
    (let ((failed (equal (plist-get call :status) "failed"))
          (inhibit-read-only t))
      (unless failed (emacs-harness-follow (cdr begun)))
      (emacs-harness-ui-output
       (lambda ()
         (save-excursion
           (goto-char at)
           (when (looking-at "◦")
             (replace-match (emacs-harness-chat--written (if failed "✗" "✓")
                                                         (if failed 'error 'success))
                            t t))
           (when-let* ((said (and failed (emacs-harness-chat--call-output call))))
             ;; Before the line's own newline, so that the line of the call
             ;; after this one stays where its marker says it is.
             (end-of-line)
             (insert (emacs-harness-chat--written (format "\n  %s" said) 'error))))))
      (set-marker at nil)
      (remhash id emacs-harness-chat--calls))))

(defun emacs-harness-chat--call-output (call)
  "Return the last line of the output of tool CALL, or nil."
  (let* ((content (append (plist-get call :content) nil))
         (text (plist-get (plist-get (car content) :content) :text)))
    ;; Not the lines that only frame the output: an exit status, and the
    ;; tags an agent fences untrusted text with.
    (car (last (cl-remove-if
                (lambda (line)
                  (string-match-p "\\`\\(?:\\[exit status\\|</?[a-z_]+[^>]*>\\'\\)"
                                  line))
                (split-string (or text "") "\n" t))))))

(defun emacs-harness-chat--on-notice (severity title)
  "Say TITLE, something to know that is not part of the conversation.
SEVERITY is the agent's word for how much it matters."
  (emacs-harness-chat-note (format "⚠ %s\n" title)
                           (if (equal severity "error") 'error 'warning)))

(defun emacs-harness-chat--on-compaction (status)
  "Follow the context being summarized, which is now in STATUS."
  (setq emacs-harness-chat--compacting (equal status "in_progress"))
  (when (equal status "completed")
    (emacs-harness-chat-note "— earlier conversation summarized to make room —\n"))
  (force-mode-line-update))

(defun emacs-harness-chat--on-child (id title state)
  "Note that the agent ID, shown as TITLE, is now in STATE."
  (let ((working (not (equal state "idle"))))
    (unless (eq working (and (member id emacs-harness-chat--children) t))
      (setq emacs-harness-chat--children
            (if working (cons id emacs-harness-chat--children)
              (delete id emacs-harness-chat--children)))
      (emacs-harness-chat-note (format "⤷ %s %s\n" title
                                       (if working "started" "finished")))
      (force-mode-line-update))))

(defun emacs-harness-chat--on-child-tool (title call)
  "Log tool CALL of the helping agent shown as TITLE."
  (emacs-harness-chat-note (format "  ⤷ %s · %s\n" title
                                   (or (plist-get call :title) "tool"))))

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
      (funcall emacs-harness-chat-activity-function (current-buffer) nil)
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

(defun emacs-harness-chat-reply (buffer)
  "Return the last completed reply in BUFFER."
  (buffer-local-value 'emacs-harness-chat--reply buffer))

(defun emacs-harness-chat-say (buffer)
  "Say in the echo area what the agent of BUFFER said last.
For someone who is not looking at that chat.  A few lines are said
whole; of more, the first line and where the rest is — a window nobody
asked for is never opened."
  (let* ((prefix (buffer-local-value 'emacs-harness-chat-prefix buffer))
         (reply (buffer-local-value 'emacs-harness-chat--reply buffer))
         (lines (and reply (split-string (substring reply 0 (min (length reply)
                                                                 (1+ (* 3 (frame-width)))))
                                         "\n" t))))
    (cond ((get-buffer-window buffer))
          ((null lines) (message "%s done" prefix))
          ((and (<= (length lines) 3)
                (<= (length reply) (* 3 (frame-width)))
                (<= (string-width reply) (* 3 (frame-width))))
           (message "%s %s" prefix reply))
          (t (message "%s %s\n   … the rest is in %s" prefix
                      (truncate-string-to-width (car lines) (- (frame-width) 6)
                                                nil nil "…")
                      (buffer-name buffer))))))

;;;; Pages an answer links to

(defun emacs-harness-chat--open-page (name)
  "Open the wiki page NAME, found under `emacs-harness-chat-wiki-roots'."
  (let* ((leaf (concat (file-name-nondirectory name) ".md"))
         (found (cl-some
                 (lambda (root)
                   (and (file-directory-p root)
                        (car (directory-files-recursively
                              root (concat "\\`" (regexp-quote leaf) "\\'")))))
                 emacs-harness-chat-wiki-roots)))
    (if found
        (find-file-other-window found)
      (user-error "No page %s under `emacs-harness-chat-wiki-roots'" name))))

;;;; Turns

(defun emacs-harness-chat-busy-p (&optional buffer)
  "Return non-nil while a turn is in flight in BUFFER (default: this chat)."
  (with-current-buffer (or buffer (current-buffer))
    (or emacs-harness-chat--preparing emacs-harness-chat--busy)))

(defun emacs-harness-chat-submit-isolated (buffer text shown &optional items)
  "Submit TEXT to BUFFER with label SHOWN and only the explicit ITEMS.
Each item is a (LABEL . BLOCK) pair.  Unrelated composer attachments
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
      (funcall emacs-harness-chat-activity-function (current-buffer) "thinking")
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
  (when (if (buffer-live-p emacs-harness-chat--editor)
            (with-current-buffer emacs-harness-chat--editor (buffer-narrowed-p))
          (buffer-narrowed-p))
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

(defun emacs-harness-chat-new ()
  "Start a new conversation in this chat.
The one being left stays in the list `emacs-harness-sessions' shows."
  (interactive)
  (when (emacs-harness-chat-busy-p) (user-error "The agent is busy here — stop it first"))
  (emacs-harness-chat--converse nil)
  (goto-char (point-max))
  (message "◆ a new conversation — C-c C-s returns to earlier ones"))

(defun emacs-harness-chat--recall (step)
  "Replace what is typed with the message STEP places further back."
  (let ((at (+ (or emacs-harness-chat--recall -1) step)))
    (cond ((< at 0)
           (when emacs-harness-chat--recall
             (setq emacs-harness-chat--recall nil)
             (emacs-harness-chat--replace-input (or emacs-harness-chat--saved-input ""))))
          ((nth at emacs-harness-chat--said)
           (unless emacs-harness-chat--recall
             (setq emacs-harness-chat--saved-input (emacs-harness-chat-input-text)))
           (setq emacs-harness-chat--recall at)
           (emacs-harness-chat--replace-input (nth at emacs-harness-chat--said)))
          (t (user-error "Nothing earlier was said here")))))

(defun emacs-harness-chat-earlier ()
  "Bring back the message sent before the one shown, to send it again."
  (interactive)
  (emacs-harness-chat--recall 1))

(defun emacs-harness-chat-later ()
  "Move forward in the input history."
  (interactive)
  (emacs-harness-chat--recall -1))

(defvar-local emacs-harness-chat--item-ids nil "Opaque IDs for live attachment objects.")

(defun emacs-harness-chat--context-items ()
  "Describe this conversation without requesting provider-side data."
  (unless emacs-harness-chat--item-ids
    (setq emacs-harness-chat--item-ids (make-hash-table :test #'eq :weakness 'key)))
  (append
   (cl-loop for attachment in (reverse emacs-harness-chat--attached)
            collect
            (let* ((item attachment) (block (cdr item))
                   (text (or (plist-get block :text)
                             (plist-get (plist-get block :resource) :text)))
                   (id (or (gethash item emacs-harness-chat--item-ids)
                           (puthash item (make-symbol "attachment") emacs-harness-chat--item-ids))))
              (emacs-harness-context-item
               :id id :scope (if text "Attached" "Link") :name (car item)
               :chars (and text (length text)) :preview (or text (plist-get block :uri))
               :remove (lambda ()
                         (setq emacs-harness-chat--attached (delq item emacs-harness-chat--attached))))))
   (when emacs-harness-chat--session
     (list
      (emacs-harness-context-item
       :id 'message :scope "Draft" :name "Unsent input" :preview #'emacs-harness-chat-input-text
       :chars (if (buffer-live-p emacs-harness-chat--editor)
                  (buffer-size emacs-harness-chat--editor)
                (- (point-max) emacs-harness-chat--input)))
      (emacs-harness-context-item
       :id 'directory :scope "Session" :name "Working directory"
       :preview emacs-harness-chat--directory)
      (emacs-harness-context-item
       :id 'history :scope "Session"
       :name (if (emacs-harness-chat-id) "Agent history · open" "Agent history · opening")
       :preview "The provider may retain prior turns and instructions. This local view cannot enumerate its full prompt.")))
   (when-let* ((model (plist-get (emacs-harness-chat--option "model") :currentValue)))
     (list (emacs-harness-context-item :id 'model :scope "Session" :name (format "Model · %s" model)
                                       :preview (format "Selected model: %s" model))))
   (pcase emacs-harness-chat--usage
     (`(,used . ,size)
      (list (emacs-harness-context-item
             :id 'usage :scope "Reported" :name (format "Tokens · %s of %s" used size)
             :preview "Last usage reported by the provider. Unsent input may change the next request."))))
   (when-let* ((place emacs-harness-chat--origin)
               (buffer (plist-get place :buffer)) ((buffer-live-p buffer)))
     (list (emacs-harness-context-item
            :id 'origin :scope "Origin" :name (buffer-name buffer)
            :preview "Editor location for authorized tools. This entry does not attach the buffer text.")))
   (cl-loop for tool in emacs-harness-chat--tools
            for name = (plist-get tool :name)
            when name collect
            (emacs-harness-context-item :id (cons 'tool name) :scope "Tool" :name name
                                        :preview (plist-get tool :description)))))

(defun emacs-harness-chat-context-view ()
  "Inspect local context and detach explicit items before submission."
  (interactive)
  (add-hook 'emacs-harness-inspect-functions #'emacs-harness-chat--context-items nil t)
  (emacs-harness-inspect-context))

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

(defun emacs-harness-chat-region-context (beg end)
  "Return the text between BEG and END as (LABEL . CONTENT-BLOCK).
The label and the block's address name the buffer and the lines."
  (let ((from (line-number-at-pos beg))
        (to (line-number-at-pos end)))
    (cons (format "%s:%d-%d" (buffer-name) from to)
          (list :type "resource"
                :resource
                (list :uri (format "file://%s#L%d-%d"
                                   (or (buffer-file-name) (buffer-name)) from to)
                      :text (buffer-substring-no-properties beg end))))))

(defun emacs-harness-chat-context (&optional whole)
  "Return what the person is looking at, as (LABEL . CONTENT-BLOCK), or nil.
That is the active region; or, with WHOLE, the visited file or the
directory of a Dired buffer, named for the agent to read itself."
  (let ((file (buffer-file-name)))
    (cond
     ((use-region-p)
      (emacs-harness-chat-region-context (region-beginning) (region-end)))
     ((and whole (or file (derived-mode-p 'dired-mode)))
      (let ((path (expand-file-name (or file default-directory))))
        (cons (abbreviate-file-name path)
              (list :type "resource_link" :uri (concat "file://" path)
                    :name (file-name-nondirectory
                           (directory-file-name path)))))))))

;;;; Going back

(defun emacs-harness-chat--with-tree (function)
  "Call FUNCTION in this chat with its conversation as a tree.
The tree is a plist of `:prompts', what was asked on the line the
conversation stands on, and `:branches', every line there is.  FUNCTION
runs from the event loop, free to use the minibuffer."
  (when (emacs-harness-chat-busy-p) (user-error "The agent is busy here — stop it first"))
  (let ((buffer (current-buffer)))
    (emacs-harness-acp-call
     emacs-harness-chat--session "_session/history" nil
     (lambda (tree reason)
       (run-at-time
        0 nil
        (lambda ()
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (if reason (message "◆ %s" reason) (funcall function tree))))))))))

(defun emacs-harness-chat--choose (prompt items text)
  "Read one of ITEMS with PROMPT, each shown as its TEXT, numbered."
  (let* ((number 0)
         (choices (mapcar
                   (lambda (item)
                     (cons (format "%d  %s" (cl-incf number)
                                   (car (split-string (funcall text item) "\n")))
                           item))
                   items)))
    (cdr (assoc (completing-read prompt choices nil t) choices))))

(defun emacs-harness-chat--moved (note &optional draft)
  "Show the conversation as it stands after moving in its tree.
It is said again from the start, NOTE is added, and DRAFT is put after
the prompt to be edited."
  (let ((buffer (current-buffer)))
    (when (or emacs-harness-chat--attached (emacs-harness-chat--has-input))
      (push (emacs-harness-chat--snapshot) emacs-harness-chat--recoveries))
    (emacs-harness-chat--clear)
    (emacs-harness-acp-call
     ;; Nothing is said of servers: the session is open, and one that named
     ;; different ones would be refused as a different session.
     emacs-harness-chat--session "session/load"
     (list :cwd (emacs-harness-acp-session-directory emacs-harness-chat--session))
     (lambda (_result reason)
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (emacs-harness-chat--replayed (if reason (format "[%s]\n" reason) note))
           (when draft (emacs-harness-chat-draft buffer draft))))))))

(defun emacs-harness-chat-rewind ()
  "Go back to before an earlier message of this conversation.
The conversation, the files as they were before that message's turn
changed them, or both are put back; the message returns after the
prompt to be edited and sent again.  What followed is not lost: it
stays as a line of its own, and \\[emacs-harness-chat-branches] returns to it."
  (interactive)
  (emacs-harness-chat--with-tree
   (lambda (tree)
     (let* ((asked (emacs-harness-chat--choose
                    "◆ Go back to before: "
                    (reverse (append (plist-get tree :prompts) nil))
                    (lambda (prompt) (plist-get prompt :text))))
            ;; A chat with a pipeline around its turns keeps the files
            ;; itself, and files nobody recorded cannot be put back.
            (restore (if (or emacs-harness-chat--start (not (plist-get asked :checkpoint)))
                         "conversation"
                       (nth 1 (read-multiple-choice
                               "Put back"
                               '((?e "everything" "the conversation and the files")
                                 (?c "conversation" "what was said, not the files")
                                 (?f "files" "the files, not what was said")))))))
       (emacs-harness-acp-call
        emacs-harness-chat--session "_session/rewind"
        (list :promptId (plist-get asked :id) :restore restore)
        (lambda (result reason)
          (cond (reason (message "◆ not rewound: %s" reason))
                ((plist-get result :prompt)
                 (emacs-harness-chat--moved "— back to before this message —\n"
                                            (plist-get result :prompt)))
                (t (message "◆ the files are as they were before that message")))))))))

(defun emacs-harness-chat-branches ()
  "Return to a line of this conversation that going back left behind."
  (interactive)
  (emacs-harness-chat--with-tree
   (lambda (tree)
     (if-let* ((others (cl-remove-if (lambda (line) (plist-get line :active))
                                     (append (plist-get tree :branches) nil)))
               (line (emacs-harness-chat--choose
                      "◆ Return to the line ending with: " others
                      (lambda (line) (plist-get line :last)))))
         (emacs-harness-acp-call
          emacs-harness-chat--session "_session/checkout"
          (list :leaf (plist-get line :leaf))
          (lambda (_result reason)
            (if reason
                (message "◆ not moved: %s" reason)
              (emacs-harness-chat--moved "— another line of this conversation —\n"))))
       (message "◆ this conversation has one line only")))))

;;;; Skills, the model, questions, signing in

(defun emacs-harness-chat--complete-skill ()
  "Complete a `/skill' name at the start of the message being typed."
  (when (and emacs-harness-chat--input (>= (point) emacs-harness-chat--input))
    (save-excursion
      (let ((end (point)) (commands emacs-harness-chat--commands))
        (goto-char emacs-harness-chat--input)
        (when (and (looking-at "/\\([^ \t\n]*\\)") (<= end (match-end 0)))
          (list (1+ emacs-harness-chat--input) (match-end 0)
                commands
                :annotation-function
                (lambda (name)
                  (concat "  " (cdr (assoc name commands))))
                :exit-function
                (lambda (_name status)
                  (when (eq status 'finished) (insert " ")))))))))

(defun emacs-harness-chat-skill ()
  "Pick one of the agent's skills and start a message with it."
  (interactive)
  (unless emacs-harness-chat--commands
    (user-error "No skills yet — they arrive once the conversation opens"))
  (let* ((commands emacs-harness-chat--commands)
         (completion-extra-properties
          (list :annotation-function
                (lambda (name)
                  (concat "  " (cdr (assoc name commands))))))
         (name (completing-read "◆ Skill: " emacs-harness-chat--commands nil t)))
    (let ((text (emacs-harness-chat-input-text)))
      (when (and (string-match "\\`/\\([^ \t\n]+\\) *" text)
                 (assoc (match-string 1 text) commands))
        (setq text (substring text (match-end 0))))
      (emacs-harness-chat--replace-input (concat "/" name " " text)))))

(defun emacs-harness-chat-model ()
  "Switch the model of this conversation."
  (interactive)
  (let* ((option (or (emacs-harness-chat--option "model")
                     (user-error "No models yet — send a message first")))
         (models (mapcar (lambda (choice) (plist-get choice :value))
                         (plist-get option :options)))
         (model (completing-read
                 (format "◆ Model (now %s): " (plist-get option :currentValue))
                 models nil t))
         (buffer (current-buffer)))
    (emacs-harness-acp-set
     emacs-harness-chat--session "model" model
     (lambda (refused)
       (if refused
           (message "◆ model not switched: %s" refused)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (plist-put option :currentValue model)
             (force-mode-line-update)))
         (message "◆ now on %s" model))))))

(defun emacs-harness-chat--ack ()
  "Acknowledge completions only when actually reading the tail."
  (when (and (overlayp emacs-harness-chat--older)
             (overlay-buffer emacs-harness-chat--older)
             (< (point) (overlay-end emacs-harness-chat--older)))
    (setq emacs-harness-chat--full t)
    (delete-overlay emacs-harness-chat--older))
  (when (and emacs-harness-activity-hook (not (emacs-harness-chat--reading-p))
             (eq (current-buffer) (window-buffer (selected-window))))
    (emacs-harness-read)))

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

;;;###autoload
(defun emacs-harness-login ()
  "Sign the agent in — for elmee, a browser opens for a Codex account."
  (interactive)
  (let ((agent (or emacs-harness-chat--agent
                   (user-error "Run this from a Harness chat buffer"))))
    (message "◆ signing in — look at your browser…")
    (emacs-harness-acp-sign-in
     agent
     (lambda (refused)
       (message (if refused "◆ not signed in: %s" "◆ signed in%s")
                (or refused ""))))))

;;;; Talking about where you are

(defun emacs-harness-chat-directory ()
  "Return the directory a chat started from this buffer is about."
  (if (derived-mode-p 'emacs-harness-chat-mode)
      emacs-harness-chat--directory
    (if-let* ((project (project-current)))
        (project-root project)
      default-directory)))

;;;###autoload
(defun emacs-harness-ask (&optional whole)
  "Open the chat for this project, with what you are looking at attached.
An active region is attached as it is; with prefix argument WHOLE the
visited file — or in Dired the directory — is named for the agent to
read.  What is attached goes with the next message."
  (interactive "P")
  (emacs-harness-live-remember-place)
  (let* ((item (emacs-harness-chat-context whole))
         (chat (emacs-harness-chat-open (emacs-harness-chat-directory))))
    (deactivate-mark)
    (when item (emacs-harness-chat-attach chat (car item) (cdr item)))
    (pop-to-buffer chat)
    (emacs-harness-chat-focus)))

(defun emacs-harness-chat-id (&optional buffer)
  "Return the current ACP ID of BUFFER, or nil while opening."
  (with-current-buffer (or buffer (current-buffer))
    (when emacs-harness-chat--session
      (emacs-harness-acp-session-id emacs-harness-chat--session))))

(defun emacs-harness-chat-input-text ()
  "Return the unsent text in the current chat."
  (let ((editor emacs-harness-chat--editor) (start emacs-harness-chat--input))
    (with-current-buffer (if (buffer-live-p editor) editor (current-buffer))
      (save-restriction
        (widen)
        (buffer-substring-no-properties (if (buffer-live-p editor) (point-min) start)
                                        (point-max))))))

(defun emacs-harness-chat-refresh-input ()
  "Upgrade a live conversation's input field without clearing its draft."
  (interactive)
  (when (and (derived-mode-p 'emacs-harness-chat-mode)
             emacs-harness-chat--tail emacs-harness-chat--input)
    (when (buffer-live-p emacs-harness-chat--editor)
      (let ((owner (current-buffer)))
        (with-current-buffer emacs-harness-chat--editor
          (emacs-harness-chat--setup-editor owner))))
    (add-hook 'after-change-functions #'emacs-harness-chat--input-changed nil t)
    (add-hook 'emacs-harness-inspect-functions #'emacs-harness-chat--context-items nil t)
    (emacs-harness-review-register #'emacs-harness-chat--reviews)
    (save-restriction
      (widen)
      (when (equal (buffer-substring-no-properties emacs-harness-chat--tail
                                                    emacs-harness-chat--input)
                   "\n❯ ")
        (emacs-harness-ui-output
         (lambda ()
           (save-excursion
             (goto-char emacs-harness-chat--tail)
             (insert (propertize (emacs-harness-ui-prompt "Message")
                                 'read-only t 'rear-nonsticky t 'front-sticky t))
             (delete-region (point) emacs-harness-chat--input)))))
      (emacs-harness-ui-input (unless (buffer-live-p emacs-harness-chat--editor)
                                emacs-harness-chat--input)))))

(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when (derived-mode-p 'emacs-harness-chat-mode)
      (emacs-harness-chat-refresh-input))))

(provide 'emacs-harness-chat)
;;; emacs-harness-chat.el ends here
