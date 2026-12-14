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
(require 'emacs-harness-chat-session)
(require 'emacs-harness-table)
(require 'emacs-harness-inspect)
(require 'emacs-harness-review)

(autoload 'emacs-harness-sessions "emacs-harness-sessions" nil t)

(defun emacs-harness-chat-focus ()
  "Return from history to the draft, preserving an existing insertion point."
  (when (emacs-harness-chat--reading-p) (emacs-harness-chat-input)))

(defun emacs-harness-chat--reading-p ()
  "Whether point is outside the editable input."
  (and emacs-harness-chat--input (< (point) emacs-harness-chat--input)))

(defun emacs-harness-chat-input ()
  "Go to the draft without submitting it."
  (interactive)
  (goto-char (if (and emacs-harness-chat--draft-point
                      (marker-buffer emacs-harness-chat--draft-point)
                      (>= emacs-harness-chat--draft-point emacs-harness-chat--input))
                 emacs-harness-chat--draft-point
               (point-max))))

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
  (goto-char (point-max))
  (when quote
    (unless (= (point) emacs-harness-chat--input) (insert "\n"))
    (insert "> " quote "\n")))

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
  ;; A conversation is not a file: a request for line numbers everywhere is
  ;; the first one most people make, and it numbered what the agent said.
  (add-hook 'display-line-numbers-mode-hook #'emacs-harness-chat--no-line-numbers nil t)
  (add-hook 'completion-at-point-functions #'emacs-harness-chat--complete-skill nil t)
  (add-hook 'change-major-mode-hook #'emacs-harness-chat--shutdown nil t)
  (add-hook 'kill-buffer-hook #'emacs-harness-chat--shutdown nil t))

(defun emacs-harness-chat-name (&optional buffer)
  "Return the human label of BUFFER, falling back to its buffer name."
  (with-current-buffer (or buffer (current-buffer))
    (or emacs-harness-chat--label (buffer-name))))

(defun emacs-harness-chat-open (directory &rest options)
  "Return the chat buffer for DIRECTORY, creating it when needed.
OPTIONS is a plist: `:name' is the buffer's name, `:command' the agent's
argv (default `emacs-harness-chat-command'), `:start' a function called before
every turn with what was asked (or the symbol `note'), free to refuse it
by signalling, and `:finish' one called with why it stopped whenever a
turn ends.  Pass `:tools nil' for a chat without editor tools.
Use `:label' for the display name, `:group' for a display group,
`:origin' for the editor location and
`:confirm-risky' for a local confirmation policy for Lisp tools."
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
                            '(:tools :command :start :finish :confirm-risky)))
              emacs-harness-chat-group (plist-get options :group)
              emacs-harness-chat--label (plist-get options :label)
              emacs-harness-chat--directory directory
              default-directory directory
              emacs-harness-chat--tools (if (plist-member options :tools)
                                            (plist-get options :tools)
                                          emacs-harness-tools)
              emacs-harness-chat--confirm-risky (plist-get options :confirm-risky)
              emacs-harness-chat--start (plist-get options :start)
              emacs-harness-chat--finish (plist-get options :finish)
              emacs-harness-chat--agent (emacs-harness-acp-agent
                                         (or (plist-get options :command)
                                             (emacs-harness-chat-command))))
        (emacs-harness-chat--converse (plist-get options :resume)))
      (when (plist-member options :group)
        (setq emacs-harness-chat-group (plist-get options :group)))
      (when (plist-member options :label)
        (setq emacs-harness-chat--label (plist-get options :label)))
      (when origin (setq emacs-harness-chat--origin origin)))
    buffer))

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
       :chars (- (1+ (buffer-size)) emacs-harness-chat--input))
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
                commands :exclusive 'no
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

(defvar emacs-harness-project-task-history nil "History of project tasks.")

(defconst emacs-harness-chat--project-guidance
  "Prefer native Emacs commands for visible results. Use compile for builds, \
rgrep for searches, Dired for directories and vc-diff for changes. Do not \
block the editor waiting for subprocesses. Preserve the active window and \
summarize the result briefly."
  "Default guidance for a background project task.")

(defun emacs-harness-chat-location ()
  "Say where the person is, for an agent that will act there."
  (format "[Asked from the buffer %s — %s%s, line %d%s.]"
          (buffer-name) major-mode
          (if buffer-file-name
              (format ", visiting %s" (abbreviate-file-name buffer-file-name))
            "")
          (line-number-at-pos)
          (if (use-region-p) ", with the attached region active" "")))

;;;###autoload
(defun emacs-harness-project-task (task)
  "Submit TASK to the project chat without selecting its window.
Include the active region and preserve the chat draft and attachments."
  (interactive
   (list (string-trim (read-string "Project task: " nil 'emacs-harness-project-task-history))))
  (when (string-empty-p task) (user-error "Empty task"))
  (emacs-harness-live-remember-place)
  (let ((item (emacs-harness-chat-context))
        (origin (emacs-harness-chat-location))
        (chat (emacs-harness-chat-open (emacs-harness-chat-directory))))
    (deactivate-mark)
    (emacs-harness-chat-submit-isolated
     chat (concat task "\n\n" origin "\n\n" emacs-harness-chat--project-guidance)
     task (and item (list item)))))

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

(defun emacs-harness-chat-refresh-input ()
  "Upgrade a live conversation's input field without clearing its draft."
  (interactive)
  (when (and (derived-mode-p 'emacs-harness-chat-mode)
             emacs-harness-chat--tail emacs-harness-chat--input)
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
      (emacs-harness-ui-input emacs-harness-chat--input))))

(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when (derived-mode-p 'emacs-harness-chat-mode)
      (emacs-harness-chat-refresh-input))))

(provide 'emacs-harness-chat)
;;; emacs-harness-chat.el ends here
