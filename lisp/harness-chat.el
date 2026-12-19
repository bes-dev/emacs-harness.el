;;; harness-chat.el --- Conversations with the elmee agent -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A chat buffer is one conversation with the elmee agent about one
;; directory.  What the agent says streams in above the prompt, so the
;; next message can be typed while it works; RET sends.
;;
;; `harness-ask' opens the chat for wherever you are — the project of the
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
;; `harness-sessions' (in harness-sessions.el) lists the conversations kept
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
(require 'harness-chat-session)
(require 'harness-table)
(require 'harness-inspect)
(require 'harness-review)

(autoload 'harness-sessions "harness-sessions" nil t)

(defun harness-chat-focus ()
  "Return from history to the draft, preserving an existing insertion point."
  (when (harness-chat--reading-p) (harness-chat-input)))

(defun harness-chat--reading-p ()
  "Whether point is outside the editable input."
  (and harness-chat--input (< (point) harness-chat--input)))

(defun harness-chat-input ()
  "Go to the draft without submitting it."
  (interactive)
  (goto-char (if (and harness-chat--draft-point
                      (marker-buffer harness-chat--draft-point)
                      (>= harness-chat--draft-point harness-chat--input))
                 harness-chat--draft-point
               (point-max))))

(defun harness-chat-previous-block ()
  "Visit the previous message, remembering the draft cursor."
  (interactive)
  (unless (harness-chat--reading-p)
    (setq harness-chat--draft-point (point-marker)))
  (goto-char (or (cl-find-if (lambda (m) (< m (point))) harness-chat--blocks)
                 (user-error "No earlier message")))
  (when (and (overlayp harness-chat--older) (invisible-p (point)))
    (harness-chat-history-size)))

(defun harness-chat-next-block ()
  "Visit the next message, or return to input from the last one."
  (interactive)
  (let (next)
    (catch 'found
      (dolist (m harness-chat--blocks)
        (if (> m (point)) (setq next m) (throw 'found nil))))
    (if next (goto-char next) (harness-chat-input))))

(defun harness-chat-jump ()
  "Toggle between the latest output and the draft."
  (interactive)
  (if (harness-chat--reading-p)
      (harness-chat-input)
    (harness-chat-previous-block)))

(defun harness-chat-next-link ()
  "Visit the next link in the transcript."
  (interactive)
  (forward-button 1 t))

(defun harness-chat-previous-link ()
  "Visit the previous link in the transcript."
  (interactive)
  (backward-button 1 t))

(defun harness-chat-return ()
  "Open the link at point, return to input, or send only from input."
  (interactive)
  (cond ((not (harness-chat--reading-p)) (harness-chat-send))
        ((button-at (point)) (push-button))
        (t (harness-chat-input))))

(defun harness-chat--draft-reply (quote)
  "Prepare a reply with optional QUOTE, keeping any existing input."
  (goto-char (point-max))
  (when quote
    (unless (= (point) harness-chat--input) (insert "\n"))
    (insert "> " quote "\n")))

(defun harness-chat-reply-here ()
  "Quote the selected passage or current transcript line in the draft."
  (interactive)
  (let* ((region (use-region-p))
         (start (if region (region-beginning) (line-beginning-position)))
         (end (if region (region-end) (line-end-position))))
    (unless (and (< start end) (<= end harness-chat--tail))
      (user-error "Select part of the transcript"))
    (deactivate-mark)
    (harness-chat--draft-reply
     (string-replace "\n" "\n> " (buffer-substring-no-properties start end)))))

(defun harness-chat-files ()
  "Choose a file link or an edited file, retaining any line number."
  (interactive)
  (let ((items (mapcar (lambda (path) (cons path path)) harness-chat--touched))
        (pos (point-min)) link)
    (while (and (setq link (next-button pos t))
                (< (button-start link) harness-chat--tail))
      (setq pos (button-end link))
      (when-let* ((file (button-get link 'file)))
        (push (cons (format "%s:%s" file (or (button-get link 'line) 1)) link) items)))
    (unless items (user-error "No linked or edited files"))
    (when-let* ((target (if (cdr items)
                            (cdr (assoc (completing-read "Visit file: " items nil t) items))
                          (cdar items))))
      (if (stringp target) (find-file-other-window target) (button-activate target)))))

(defun harness-chat--reviews ()
  "Describe questions, failed requests and file activity in this conversation."
  (append
   (when harness-chat--questions
     (let* ((question (caar harness-chat--questions))
            (form (plist-get (plist-get question :mode) :form))
            (field (cadr (plist-get (plist-get form :requestedSchema) :properties))))
       (list (harness-review-item
              :id (list 'ask harness-chat--review-token harness-chat--question-token)
              :kind 'question
              :title (or (plist-get field :title) "Agent needs input")
              :detail (or (plist-get field :description) "C-c C-y answers the oldest question.")
              :visit (lambda () (message "C-c C-y to answer"))))))
   (when harness-chat--failure
     (list (harness-review-item
            :id (cons 'failed harness-chat--review-token) :kind 'failure
            :title (truncate-string-to-width harness-chat--failure 100)
            :detail harness-chat--failure
            :visit (lambda () (goto-char harness-chat--tail)))))
   (when harness-chat--touched
     (list (harness-review-item
            :id (cons 'files harness-chat--review-token) :kind 'files
            :title (format "%d files reported by tools" (length harness-chat--touched))
            :detail (string-join harness-chat--touched "\n")
            :visit (lambda () (message "C-c C-f to inspect reported files")))))))

(defun harness-chat--actions ()
  "Return the applicable keyboard actions."
  (append
   '(("Inspect context" . harness-chat-context-view))
   (when (nth 239 harness-chat--blocks)
     '(("Toggle earlier messages" . harness-chat-history-size)))
   (when (and harness-chat--session
              (not (harness-acp-session-state harness-chat--session)))
     '(("Reconnect" . harness-chat-reconnect)))
   (and harness-chat--recoveries '(("Recover earlier draft" . harness-chat-recover)))
   (and harness-chat--questions '(("Answer question" . harness-chat-answer)))
   (if harness-chat--busy
       '(("Stop turn" . harness-chat-abort))
     (append '(("New conversation" . harness-chat-new))
             (when (and harness-chat--session
                        (harness-acp-session-id harness-chat--session))
               '(("Rewind" . harness-chat-rewind)
                 ("Switch branch" . harness-chat-branches)))))
   (if (harness-chat--reading-p)
       '(("Return to draft" . harness-chat-input)
         ("Quote in reply" . harness-chat-reply-here)
         ("Next message" . harness-chat-next-block)
         ("Previous message" . harness-chat-previous-block)
         ("Next link" . harness-chat-next-link))
     (append '(("Expand draft" . harness-ui-expand-draft)
               ("Read latest message" . harness-chat-jump)
               ("Insert newline" . newline)
               ("Complete skill" . harness-chat-skill)
               ("Earlier input" . harness-chat-earlier)
               ("Later input" . harness-chat-later))
             (when (and harness-chat--input (< harness-chat--input (point-max)))
               (list (cons (if harness-chat--busy "Steer turn" "Send message")
                           #'harness-chat-return)))))
   '(("Find conversation" . harness-find)
     ("Workspace" . harness-views)
     ("Files" . harness-chat-files)
     ("Saved sessions" . harness-sessions)
     ("Select model" . harness-chat-model)
     ("Close view" . quit-window))))

(defun harness-chat--keys ()
  "Show keyboard hints for the focused surface."
  (let ((reading (harness-chat--reading-p)))
    (harness-ui-format
     (harness-ui-hints
      (max 1 (- (window-body-width) 3)) (if reading "?" "C-c ?")
      (if reading '("C-c C-j input" "n/p messages" "RET open" "r quote" "TAB link")
        (append (if harness-chat--busy '("C-c C-k stop" "RET steer") '("RET send"))
                '("C-c C-m model" "C-j newline" "C-c C-e expand" "C-c C-j history"
                  "C-c C-l chats")))))))

;;;; The buffer

(defvar harness-chat-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'harness-chat-return)
    (define-key map (kbd "C-c C-j") #'harness-chat-jump)
    (define-key map (kbd "C-c C-l") #'harness-views)
    (define-key map (kbd "C-c C-f") #'harness-chat-files)
    (define-key map (kbd "C-c C-y") #'harness-chat-answer)
    (define-key map (kbd "C-c ?") #'harness-ui-choose)
    (define-key map (kbd "C-c C-q") #'quit-window)
    (dolist (pair '(("n" . harness-chat-next-block)
                    ("p" . harness-chat-previous-block)
                    ("r" . harness-chat-reply-here)
                    ("?" . harness-ui-choose)
                    ("q" . quit-window)
                    ("<backtab>" . harness-chat-previous-link)))
      (define-key map (kbd (car pair))
                  `(menu-item "" ,(cdr pair) :filter
                              ,(lambda (cmd) (and (harness-chat--reading-p) cmd)))))
    (define-key map (kbd "C-j") #'newline)
    (define-key map (kbd "TAB")
                `(menu-item "" completion-at-point :filter
                            ,(lambda (cmd) (if (harness-chat--reading-p)
                                               #'harness-chat-next-link cmd))))
    (define-key map (kbd "M-p") #'harness-chat-earlier)
    (define-key map (kbd "M-n") #'harness-chat-later)
    (define-key map (kbd "C-c C-k") #'harness-chat-abort)
    (define-key map (kbd "C-c C-n") #'harness-chat-new)
    (define-key map (kbd "C-c C-s") #'harness-sessions)
    (define-key map (kbd "C-c C-m") #'harness-chat-model)
    (define-key map (kbd "C-c C-t") #'harness-chat-trust)
    (define-key map (kbd "M-w") #'harness-markdown-copy)
    (define-key map (kbd "C-c C-/") #'harness-chat-skill)
    (define-key map (kbd "C-c C-r") #'harness-chat-rewind)
    (define-key map (kbd "C-c C-b") #'harness-chat-branches)
    map)
  "Keymap for `harness-chat-mode'.")

(define-key harness-chat-mode-map (kbd "C-c C-i") #'harness-chat-context-view)
(define-key harness-chat-mode-map (kbd "C-c C-a") #'harness-chat-context-view)
(define-key harness-chat-mode-map (kbd "C-c C-v") #'harness-chat-history-size)
(define-key harness-chat-mode-map (kbd "C-c C-z") #'harness-chat-reconnect)
(define-key harness-chat-mode-map (kbd "C-c C-u") #'harness-chat-recover)
(define-key harness-chat-mode-map (kbd "C-a") #'harness-ui-home)
(define-key harness-chat-mode-map (kbd "C-c C-e") #'harness-ui-expand-draft)

(define-derived-mode harness-chat-mode fundamental-mode "Harness"
  "A conversation with the elmee agent.
\\<harness-chat-mode-map>\\[harness-chat-send] sends what is typed after the \
prompt, \\[harness-chat-abort] stops the turn,
\\[harness-sessions] lists past conversations and \\[harness-chat-new] starts \
a new one.

Killing the buffer ends its agent process; what was said stays in the
conversation elmee keeps, and `harness-sessions' returns to it."
  (visual-line-mode 1)
  (setq-local harness-markdown-page-function #'harness-chat--open-page
              line-spacing 0.15)
  (setq-local header-line-format '(:eval (harness-chat--header))
              mode-line-format '(:eval (harness-chat--keys))
              harness-ui-sections
              '(("Message" harness-ui-expand-draft harness-chat-jump
                 harness-chat-input harness-chat-reply-here
                 harness-chat-return newline harness-chat-skill
                 harness-chat-answer harness-chat-abort)
                ("Navigate" harness-chat-next-block harness-chat-previous-block
                 harness-chat-next-link harness-chat-files harness-views
                 harness-find harness-chat-earlier harness-chat-later)
                ("Conversation" harness-chat-new harness-sessions
                 harness-chat-model harness-chat-rewind harness-chat-branches))
              harness-ui-actions #'harness-chat--actions
              harness-ui-target
              (lambda () (list harness-chat--session (harness-chat--reading-p)))
              harness-reply-function #'harness-chat--draft-reply)
  (add-hook 'harness-inspect-functions #'harness-chat--context-items nil t)
  (harness-review-register #'harness-chat--reviews)
  (add-hook 'after-change-functions #'harness-chat--input-changed nil t)
  (add-hook 'post-command-hook #'harness-chat--ack nil t)
  (when (fboundp 'yank-media-handler)
    (yank-media-handler "image/.*" #'harness-chat--yank-image))
  ;; A conversation is not a file: a request for line numbers everywhere is
  ;; the first one most people make, and it numbered what the agent said.
  (harness-ui-no-line-numbers)
  (add-hook 'completion-at-point-functions #'harness-chat--complete-skill nil t)
  (add-hook 'change-major-mode-hook #'harness-chat--shutdown nil t)
  (add-hook 'kill-buffer-hook #'harness-chat--shutdown nil t))

(defun harness-chat-name (&optional buffer)
  "Return the human label of BUFFER, falling back to its buffer name."
  (with-current-buffer (or buffer (current-buffer))
    (or harness-chat--label (buffer-name))))

(defun harness-chat-open (directory &rest options)
  "Return the chat buffer for DIRECTORY, creating it when needed.
OPTIONS is a plist: `:name' is the buffer's name, `:command' the agent's
argv (default `harness-chat-command'), `:start' a function called before
every turn with what was asked (or the symbol `note'), free to refuse it
by signalling, and `:finish' one called with why it stopped whenever a
turn ends.  Pass `:tools nil' for a chat without editor tools.
Use `:label' for the display name, `:group' for a display group,
`:origin' for the editor location and `:app' for the application whose
`harness-permissions' apply (default `chat')."
  (let* ((origin (or (plist-get options :origin)
                     (unless (or (minibufferp) (derived-mode-p 'harness-chat-mode))
                       (harness-live-place))))
         (directory (file-name-as-directory (expand-file-name directory)))
         (name (or (plist-get options :name)
                   (format "*Harness: %s*"
                           (file-name-nondirectory
                            (directory-file-name directory)))))
         (buffer (get-buffer-create name)))
    (with-current-buffer buffer
      (when (and (derived-mode-p 'harness-chat-mode)
                 (or (not (equal directory harness-chat--directory))
                     (and (plist-member options :tools)
                          (not (equal (plist-get options :tools) harness-chat--tools)))))
        (user-error "Chat already belongs to a different directory or tool set"))
      (unless (derived-mode-p 'harness-chat-mode)
        (harness-chat-mode)
        (setq harness-chat--standard
              (not (cl-some (lambda (k) (plist-member options k))
                            '(:tools :command :start :finish)))
              harness-chat-group (plist-get options :group)
              harness-chat--label (plist-get options :label)
              harness-chat--directory directory
              default-directory directory
              harness-chat--tools (if (plist-member options :tools)
                                            (plist-get options :tools)
                                          harness-tools)
              harness-chat--app (or (plist-get options :app) 'chat)
              harness-chat--start (plist-get options :start)
              harness-chat--finish (plist-get options :finish)
              harness-chat--agent (harness-acp-agent
                                         (harness-permissions-command
                                          harness-chat--app
                                          (or (plist-get options :command)
                                              (harness-chat-command)))))
        (harness-chat--converse (plist-get options :resume)))
      (when (plist-member options :group)
        (setq harness-chat-group (plist-get options :group)))
      (when (plist-member options :label)
        (setq harness-chat--label (plist-get options :label)))
      (when origin (setq harness-chat--origin origin)))
    buffer))

;;;; Pages an answer links to

(defun harness-chat--open-page (name)
  "Open the wiki page NAME, found under `harness-chat-wiki-roots'."
  (let* ((leaf (concat (file-name-nondirectory name) ".md"))
         (found (cl-some
                 (lambda (root)
                   (and (file-directory-p root)
                        (car (directory-files-recursively
                              root (concat "\\`" (regexp-quote leaf) "\\'")))))
                 harness-chat-wiki-roots)))
    (if found
        (find-file-other-window found)
      (user-error "No page %s under `harness-chat-wiki-roots'" name))))

(defun harness-chat-new ()
  "Start a new conversation in this chat.
The one being left stays in the list `harness-sessions' shows."
  (interactive)
  (when (harness-chat-busy-p) (user-error "The agent is busy here — stop it first"))
  (harness-chat--converse nil)
  (goto-char (point-max))
  (message "◆ a new conversation — C-c C-s returns to earlier ones"))

(defun harness-chat--recall (step)
  "Replace what is typed with the message STEP places further back."
  (let ((at (+ (or harness-chat--recall -1) step)))
    (cond ((< at 0)
           (when harness-chat--recall
             (setq harness-chat--recall nil)
             (harness-chat--replace-input (or harness-chat--saved-input ""))))
          ((nth at harness-chat--said)
           (unless harness-chat--recall
             (setq harness-chat--saved-input (harness-chat-input-text)))
           (setq harness-chat--recall at)
           (harness-chat--replace-input (nth at harness-chat--said)))
          (t (user-error "Nothing earlier was said here")))))

(defun harness-chat-earlier ()
  "Bring back the message sent before the one shown, to send it again."
  (interactive)
  (harness-chat--recall 1))

(defun harness-chat-later ()
  "Move forward in the input history."
  (interactive)
  (harness-chat--recall -1))

(defvar-local harness-chat--item-ids nil "Opaque IDs for live attachment objects.")

(defun harness-chat--context-items ()
  "Describe this conversation without requesting provider-side data."
  (unless harness-chat--item-ids
    (setq harness-chat--item-ids (make-hash-table :test #'eq :weakness 'key)))
  (append
   (cl-loop for attachment in (reverse harness-chat--attached)
            collect
            (let* ((item attachment) (block (cdr item))
                   (text (or (plist-get block :text)
                             (plist-get (plist-get block :resource) :text)))
                   (id (or (gethash item harness-chat--item-ids)
                           (puthash item (make-symbol "attachment") harness-chat--item-ids))))
              (harness-context-item
               :id id :scope (if text "Attached" "Link") :name (car item)
               :chars (and text (length text)) :preview (or text (plist-get block :uri))
               :remove (lambda ()
                         (setq harness-chat--attached (delq item harness-chat--attached))))))
   (when harness-chat--session
     (list
      (harness-context-item
       :id 'message :scope "Draft" :name "Unsent input" :preview #'harness-chat-input-text
       :chars (- (1+ (buffer-size)) harness-chat--input))
      (harness-context-item
       :id 'directory :scope "Session" :name "Working directory"
       :preview harness-chat--directory)
      (harness-context-item
       :id 'history :scope "Session"
       :name (if (harness-chat-id) "Agent history · open" "Agent history · opening")
       :preview "The provider may retain prior turns and instructions. This local view cannot enumerate its full prompt.")))
   (when-let* ((model (plist-get (harness-chat--option "model") :currentValue)))
     (list (harness-context-item :id 'model :scope "Session" :name (format "Model · %s" model)
                                       :preview (format "Selected model: %s" model))))
   (pcase harness-chat--usage
     (`(,used . ,size)
      (list (harness-context-item
             :id 'usage :scope "Reported" :name (format "Tokens · %s of %s" used size)
             :preview "Last usage reported by the provider. Unsent input may change the next request."))))
   (when-let* ((place harness-chat--origin)
               (buffer (plist-get place :buffer)) ((buffer-live-p buffer)))
     (list (harness-context-item
            :id 'origin :scope "Origin" :name (buffer-name buffer)
            :preview "Editor location for authorized tools. This entry does not attach the buffer text.")))
   (cl-loop for tool in harness-chat--tools
            for name = (plist-get tool :name)
            when name collect
            (harness-context-item :id (cons 'tool name) :scope "Tool" :name name
                                        :preview (plist-get tool :description)))))

(defun harness-chat-context-view ()
  "Inspect local context and detach explicit items before submission."
  (interactive)
  (add-hook 'harness-inspect-functions #'harness-chat--context-items nil t)
  (harness-inspect-context))

(defun harness-chat-region-context (beg end)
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

(defun harness-chat-context (&optional whole)
  "Return what the person is looking at, as (LABEL . CONTENT-BLOCK), or nil.
That is the active region; or, with WHOLE, the visited file or the
directory of a Dired buffer, named for the agent to read itself."
  (let ((file (buffer-file-name)))
    (cond
     ((use-region-p)
      (harness-chat-region-context (region-beginning) (region-end)))
     ((and whole (or file (derived-mode-p 'dired-mode)))
      (let ((path (expand-file-name (or file default-directory))))
        (cons (abbreviate-file-name path)
              (list :type "resource_link" :uri (concat "file://" path)
                    :name (file-name-nondirectory
                           (directory-file-name path)))))))))

;;;; Going back

(defun harness-chat--with-tree (function)
  "Call FUNCTION in this chat with its conversation as a tree.
The tree is a plist of `:prompts', what was asked on the line the
conversation stands on, and `:branches', every line there is.  FUNCTION
runs from the event loop, free to use the minibuffer."
  (when (harness-chat-busy-p) (user-error "The agent is busy here — stop it first"))
  (let ((buffer (current-buffer)))
    (harness-acp-call
     harness-chat--session "_session/history" nil
     (lambda (tree reason)
       (run-at-time
        0 nil
        (lambda ()
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (if reason (message "◆ %s" reason) (funcall function tree))))))))))

(defun harness-chat--choose (prompt items text)
  "Read one of ITEMS with PROMPT, each shown as its TEXT, numbered."
  (let* ((number 0)
         (choices (mapcar
                   (lambda (item)
                     (cons (format "%d  %s" (cl-incf number)
                                   (car (split-string (funcall text item) "\n")))
                           item))
                   items)))
    (cdr (assoc (completing-read prompt choices nil t) choices))))

(defun harness-chat--moved (note &optional draft)
  "Show the conversation as it stands after moving in its tree.
It is said again from the start, NOTE is added, and DRAFT is put after
the prompt to be edited."
  (let ((buffer (current-buffer)))
    (when (or harness-chat--attached (harness-chat--has-input))
      (push (harness-chat--snapshot) harness-chat--recoveries))
    (harness-chat--clear)
    (harness-acp-call
     ;; Nothing is said of servers: the session is open, and one that named
     ;; different ones would be refused as a different session.
     harness-chat--session "session/load"
     (list :cwd (harness-acp-session-directory harness-chat--session))
     (lambda (_result reason)
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (harness-chat--replayed (if reason (format "[%s]\n" reason) note))
           (when draft (harness-chat-draft buffer draft))))))))

(defun harness-chat-rewind ()
  "Go back to before an earlier message of this conversation.
The conversation, the files as they were before that message's turn
changed them, or both are put back; the message returns after the
prompt to be edited and sent again.  What followed is not lost: it
stays as a line of its own, and \\[harness-chat-branches] returns to it."
  (interactive)
  (harness-chat--with-tree
   (lambda (tree)
     (let* ((asked (harness-chat--choose
                    "◆ Go back to before: "
                    (reverse (append (plist-get tree :prompts) nil))
                    (lambda (prompt) (plist-get prompt :text))))
            ;; A chat with a pipeline around its turns keeps the files
            ;; itself, and files nobody recorded cannot be put back.
            (restore (if (or harness-chat--start (not (plist-get asked :checkpoint)))
                         "conversation"
                       (nth 1 (read-multiple-choice
                               "Put back"
                               '((?e "everything" "the conversation and the files")
                                 (?c "conversation" "what was said, not the files")
                                 (?f "files" "the files, not what was said")))))))
       (harness-acp-call
        harness-chat--session "_session/rewind"
        (list :promptId (plist-get asked :id) :restore restore)
        (lambda (result reason)
          (cond (reason (message "◆ not rewound: %s" reason))
                ((plist-get result :prompt)
                 (harness-chat--moved "— back to before this message —\n"
                                            (plist-get result :prompt)))
                (t (message "◆ the files are as they were before that message")))))))))

(defun harness-chat-branches ()
  "Return to a line of this conversation that going back left behind."
  (interactive)
  (harness-chat--with-tree
   (lambda (tree)
     (if-let* ((others (cl-remove-if (lambda (line) (plist-get line :active))
                                     (append (plist-get tree :branches) nil)))
               (line (harness-chat--choose
                      "◆ Return to the line ending with: " others
                      (lambda (line) (plist-get line :last)))))
         (harness-acp-call
          harness-chat--session "_session/checkout"
          (list :leaf (plist-get line :leaf))
          (lambda (_result reason)
            (if reason
                (message "◆ not moved: %s" reason)
              (harness-chat--moved "— another line of this conversation —\n"))))
       (message "◆ this conversation has one line only")))))

;;;; Skills, the model, questions, signing in

(defun harness-chat--complete-skill ()
  "Complete a `/skill' name at the start of the message being typed."
  (when (and harness-chat--input (>= (point) harness-chat--input))
    (save-excursion
      (let ((end (point)) (commands harness-chat--commands))
        (goto-char harness-chat--input)
        (when (and (looking-at "/\\([^ \t\n]*\\)") (<= end (match-end 0)))
          (list (1+ harness-chat--input) (match-end 0)
                commands :exclusive 'no
                :annotation-function
                (lambda (name)
                  (concat "  " (cdr (assoc name commands))))
                :exit-function
                (lambda (_name status)
                  (when (eq status 'finished) (insert " ")))))))))

(defun harness-chat-skill ()
  "Pick one of the agent's skills and start a message with it."
  (interactive)
  (unless harness-chat--commands
    (user-error "No skills yet — they arrive once the conversation opens"))
  (let* ((commands harness-chat--commands)
         (completion-extra-properties
          (list :annotation-function
                (lambda (name)
                  (concat "  " (cdr (assoc name commands))))))
         (name (completing-read "◆ Skill: " harness-chat--commands nil t)))
    (let ((text (harness-chat-input-text)))
      (when (and (string-match "\\`/\\([^ \t\n]+\\) *" text)
                 (assoc (match-string 1 text) commands))
        (setq text (substring text (match-end 0))))
      (harness-chat--replace-input (concat "/" name " " text)))))

(defun harness-chat-trust ()
  "Allow what this chat would ask about, or ask again; refusals stay."
  (interactive)
  (setq harness-chat--trusted (not harness-chat--trusted))
  (force-mode-line-update)
  (message "◆ %s" (if harness-chat--trusted "trusted: calls go ahead unasked"
                    "calls are asked about again")))

(defun harness-chat--yank-image (type image)
  "Attach IMAGE, data of MIME TYPE from the clipboard, to the next message."
  (harness-chat-attach (current-buffer) (format "Image (%s)" type)
                       (list :type "image" :mimeType (symbol-name type)
                             :data (base64-encode-string image t))))

(defun harness-chat-model ()
  "Switch the model of this conversation."
  (interactive)
  (let* ((option (or (harness-chat--option "model")
                     (user-error "No models yet — send a message first")))
         (models (mapcar (lambda (choice) (plist-get choice :value))
                         (plist-get option :options)))
         (model (completing-read
                 (format "◆ Model (now %s): " (plist-get option :currentValue))
                 models nil t))
         (buffer (current-buffer)))
    (harness-acp-set
     harness-chat--session "model" model
     (lambda (refused)
       (if refused
           (message "◆ model not switched: %s" refused)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (plist-put option :currentValue model)
             (force-mode-line-update)))
         (message "◆ now on %s" model))))))

(defun harness-chat--ack ()
  "Acknowledge completions only when actually reading the tail."
  (when (and (overlayp harness-chat--older)
             (overlay-buffer harness-chat--older)
             (< (point) (overlay-end harness-chat--older)))
    (setq harness-chat--full t)
    (delete-overlay harness-chat--older))
  (when (and harness-activity-hook (not (harness-chat--reading-p))
             (eq (current-buffer) (window-buffer (selected-window))))
    (harness-read)))

;;;###autoload
(defun harness-login ()
  "Sign the agent in — for elmee, a browser opens for a Codex account."
  (interactive)
  (let ((agent (or harness-chat--agent
                   (user-error "Run this from a Harness chat buffer"))))
    (message "◆ signing in — look at your browser…")
    (harness-acp-sign-in
     agent
     (lambda (refused)
       (message (if refused "◆ not signed in: %s" "◆ signed in%s")
                (or refused ""))))))

;;;; Talking about where you are

(defun harness-chat-directory ()
  "Return the directory a chat started from this buffer is about."
  (if (derived-mode-p 'harness-chat-mode)
      harness-chat--directory
    (if-let* ((project (project-current)))
        (project-root project)
      default-directory)))

(defvar harness-project-task-history nil "History of project tasks.")

(defconst harness-chat--project-guidance
  "Prefer native Emacs commands for visible results. Use compile for builds, \
rgrep for searches, Dired for directories and vc-diff for changes. Do not \
block the editor waiting for subprocesses. Preserve the active window and \
summarize the result briefly."
  "Default guidance for a background project task.")

(defun harness-chat-location ()
  "Say where the person is, for an agent that will act there."
  (format "[Asked from the buffer %s — %s%s, line %d%s.]"
          (buffer-name) major-mode
          (if buffer-file-name
              (format ", visiting %s" (abbreviate-file-name buffer-file-name))
            "")
          (line-number-at-pos)
          (if (use-region-p) ", with the attached region active" "")))

;;;###autoload
(defun harness-project-task (task)
  "Submit TASK to the project chat without selecting its window.
Include the active region and preserve the chat draft and attachments."
  (interactive
   (list (string-trim (read-string "Project task: " nil 'harness-project-task-history))))
  (when (string-empty-p task) (user-error "Empty task"))
  (harness-live-remember-place)
  (let ((item (harness-chat-context))
        (origin (harness-chat-location))
        (chat (harness-chat-open (harness-chat-directory))))
    (deactivate-mark)
    (harness-chat-submit-isolated
     chat (concat task "\n\n" origin "\n\n" harness-chat--project-guidance)
     task (and item (list item)))))

;;;###autoload
(defun harness-ask (&optional whole)
  "Open the chat for this project, with what you are looking at attached.
An active region is attached as it is; with prefix argument WHOLE the
visited file — or in Dired the directory — is named for the agent to
read.  What is attached goes with the next message."
  (interactive "P")
  (harness-live-remember-place)
  (let* ((item (harness-chat-context whole))
         (chat (harness-chat-open (harness-chat-directory))))
    (deactivate-mark)
    (when item (harness-chat-attach chat (car item) (cdr item)))
    (pop-to-buffer chat)
    (harness-chat-focus)))

(defun harness-chat-refresh-input ()
  "Upgrade a live conversation's input field without clearing its draft."
  (interactive)
  (when (and (derived-mode-p 'harness-chat-mode)
             harness-chat--tail harness-chat--input)
    (add-hook 'after-change-functions #'harness-chat--input-changed nil t)
    (add-hook 'harness-inspect-functions #'harness-chat--context-items nil t)
    (harness-review-register #'harness-chat--reviews)
    (save-restriction
      (widen)
      (when (equal (buffer-substring-no-properties harness-chat--tail
                                                    harness-chat--input)
                   "\n❯ ")
        (harness-ui-output
         (lambda ()
           (save-excursion
             (goto-char harness-chat--tail)
             (insert (propertize (harness-ui-prompt "Message")
                                 'read-only t 'rear-nonsticky t 'front-sticky t))
             (delete-region (point) harness-chat--input)))))
      (harness-ui-input harness-chat--input))))

(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when (derived-mode-p 'harness-chat-mode)
      (harness-chat-refresh-input))))

(provide 'harness-chat)
;;; harness-chat.el ends here
