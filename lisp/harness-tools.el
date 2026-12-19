;;; harness-tools.el --- Emacs, as tools for its own agent -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Emacs documents itself: every function, option and key can be asked
;; what it is, and answers from the session that is actually running.
;; An agent that changes Emacs should ask it rather than guess, so these
;; are the questions, offered as tools (see `:tools' in harness-acp):
;;
;;   context    originating selection or line and mode
;;   look       visible windows, minibuffer and echo area
;;   describe   what a function, a variable or a key is, here and now
;;   apropos    what there is whose name matches
;;   source     how something is written
;;   messages   what Emacs has been saying
;;   eval       run Lisp in this session
;;
;;   diagnostics  current Flymake findings in the originating buffer
;;   replace_selection  replace only the requested text if still present
;;
;; Editor actions run when the minibuffer is free.  The live layer
;; records edits to the target buffer so the user can undo them.
;;
;; Every answer is bounded: what a tool says lands in a model's context.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'find-func)
(require 'harness-live)
(require 'harness-jobs)
(require 'harness-acp)

(defconst harness-tools--limit 6000
  "The most characters one answer may be.")

(defun harness-tools--clip (text)
  "Return TEXT, cut to what an answer may be."
  (setq text (harness-acp-text text))
  (if (> (length text) harness-tools--limit)
      (concat (substring text 0 harness-tools--limit) "\n[cut]")
    text))

(defun harness-tools--first-line (doc)
  "Return the first line of DOC, or the empty string."
  (car (split-string (or doc "") "\n")))

(defun harness-tools--function (symbol)
  "Describe the function SYMBOL."
  (let ((keys (and (commandp symbol)
                   (mapcar #'key-description
                           (seq-take (where-is-internal symbol) 5)))))
    (format "%s is %s%s.\n%S\n%s%s"
            symbol
            (cond ((commandp symbol) "a command")
                  ((macrop symbol) "a macro")
                  (t "a function"))
            (if-let* ((file (symbol-file symbol 'defun)))
                (format " defined in %s" (abbreviate-file-name file))
              "")
            (cons symbol (help-function-arglist symbol t))
            (if keys (format "Keys: %s\n" (string-join keys ", ")) "")
            ;; The usage line some docstrings end in says the arguments again.
            (replace-regexp-in-string
             "\n\n(fn[^\n]*)\\'" ""
             (or (ignore-errors (documentation symbol)) "Not documented.")))))

(defun harness-tools--variable (symbol)
  "Describe the variable SYMBOL."
  (format "%s is %s%s.\nValue: %s\n%s"
          symbol
          (if (custom-variable-p symbol) "a user option" "a variable")
          (if-let* ((file (symbol-file symbol 'defvar)))
              (format " defined in %s" (abbreviate-file-name file))
            "")
          (truncate-string-to-width (format "%S" (symbol-value symbol)) 400
                                    nil nil "…")
          (or (documentation-property symbol 'variable-documentation)
              "Not documented.")))

(defun harness-tools--describe (args)
  "Say what the symbol or the key named in ARGS is in this session."
  (let* ((key (plist-get args :key))
         (place (plist-get harness-live--place :buffer))
         ;; Asked of the buffer the request was made in, without going there.
         (bound (and key (with-current-buffer (if (buffer-live-p place) place
                                                (current-buffer))
                           (key-binding (kbd key)))))
         (symbol (if key bound (intern-soft (or (plist-get args :symbol) ""))))
         (said (delq nil
                     (list (and key (format "%s runs %s." key (or bound "nothing")))
                           (and symbol (symbolp symbol) (fboundp symbol)
                                (harness-tools--function symbol))
                           (and symbol (symbolp symbol) (boundp symbol)
                                (harness-tools--variable symbol))))))
    (if said
        (string-join said "\n\n")
      (format "Nothing here is called %s.  `apropos' finds what there is."
              (plist-get args :symbol)))))

(defun harness-tools--apropos (args)
  "List what is defined whose name matches the pattern in ARGS."
  (let* ((pattern (plist-get args :pattern))
         (line (lambda (kind symbol doc)
                 (format "%s %s — %s" kind symbol (harness-tools--first-line doc))))
         (found
          (append
           (mapcar (lambda (symbol)
                     (funcall line "command" symbol
                              (ignore-errors (documentation symbol t))))
                   (apropos-internal pattern #'commandp))
           (mapcar (lambda (symbol)
                     (funcall line "option" symbol
                              (documentation-property
                               symbol 'variable-documentation t)))
                   (apropos-internal pattern #'custom-variable-p))
           (mapcar (lambda (symbol)
                     (funcall line "function" symbol
                              (ignore-errors (documentation symbol t))))
                   (apropos-internal
                    pattern (lambda (symbol)
                              (and (fboundp symbol) (not (commandp symbol)))))))))
    (if found
        (string-join (cl-subseq found 0 (min 40 (length found))) "\n")
      (format "Nothing matches %s." pattern))))

(defun harness-tools--source (args)
  "Return the definition of the symbol named in ARGS, as written."
  (let* ((symbol (or (intern-soft (plist-get args :symbol))
                     (error "Nothing here is called %s" (plist-get args :symbol))))
         (file (or (symbol-file symbol 'defun) (symbol-file symbol 'defvar)
                   (error "%s is built in, or was defined without a file"
                          symbol)))
         ;; What is recorded may be the compiled file, or a bare name.
         (source (if (and (string-suffix-p ".el" file) (file-readable-p file))
                     file
                   (find-library-name (file-name-base file)))))
    (with-temp-buffer
      (insert-file-contents source)
      (set-syntax-table emacs-lisp-mode-syntax-table)
      (goto-char (point-min))
      (unless (re-search-forward
               (format "^(\\(?:cl-\\)?def[a-z-]* +%s\\_>"
                       (regexp-quote (symbol-name symbol)))
               nil t)
        (error "%s is defined in %s, but not by a form of its own"
               symbol (abbreviate-file-name source)))
      (goto-char (match-beginning 0))
      (format ";; %s\n%s" (abbreviate-file-name source)
              (buffer-substring (point) (progn (forward-sexp) (point)))))))

(defun harness-tools--messages (_args)
  "Return the last of what Emacs said, and of what it warned about."
  (cl-flet ((tail (name lines)
              (when-let* ((buffer (get-buffer name)))
                (with-current-buffer buffer
                  (save-excursion
                    (goto-char (point-max))
                    (forward-line (- lines))
                    (string-trim (buffer-substring-no-properties
                                  (point) (point-max))))))))
    (format "*Messages*\n%s%s"
            (or (tail "*Messages*" 40) "")
            (if-let* ((warnings (tail "*Warnings*" 20)))
                (format "\n\n*Warnings*\n%s" warnings)
              ""))))

(defun harness-tools--windows ()
  "Return the windows of the frame on one line, the selected one starred."
  (mapconcat (lambda (window)
               (concat (buffer-name (window-buffer window))
                       (and (eq window (selected-window)) "*")))
             (window-list nil 'no-minibuffer (frame-first-window))
             " | "))

(defun harness-tools--look (_args)
  "Say what is on the screen: each window with its text, and any question.
This is how an agent sees what its code did, and what the person sees."
  (let ((number 0))
    (concat
     (format "Frame of %d columns by %d lines.\n" (frame-width) (frame-height))
     (when-let* ((asked (active-minibuffer-window)))
       (format "The minibuffer is asking: %s\n"
               (with-current-buffer (window-buffer asked)
                 (buffer-substring-no-properties (point-min) (point-max)))))
     (when-let* ((said (current-message)))
       (format "The echo area says: %s\n" (substring-no-properties said)))
     (mapconcat
      (lambda (window)
        (with-current-buffer (window-buffer window)
          (format "\n[%d]%s %s — %s, %d columns by %d lines at column %d, \
line %d; showing lines %d to %d of %d, point on line %d\n%s"
                  (cl-incf number)
                  (if (eq window (selected-window)) " (selected)" "")
                  (buffer-name) major-mode
                  (window-total-width window) (window-total-height window)
                  (window-left-column window) (window-top-line window)
                  (line-number-at-pos (window-start window))
                  (line-number-at-pos (window-end window t))
                  (line-number-at-pos (point-max))
                  (line-number-at-pos (window-point window))
                  (truncate-string-to-width
                   (buffer-substring-no-properties (window-start window)
                                                   (window-end window t))
                   1500 nil nil "\n[cut]"))))
      (window-list nil 'no-minibuffer (frame-first-window)) ""))))

(defun harness-tools--answering (answers function)
  "Call FUNCTION, typing ANSWERS at the questions it asks, in order.
A question nothing answers is not left for the person, who did not ask
for it and may not be there: it ends the call, saying what was asked."
  (let ((asked (lambda ()
                 (if answers
                     (setq unread-command-events
                           (append
                            (listify-key-sequence
                             (if (eq (current-local-map) y-or-n-p-map)
                                 (substring (pop answers) 0 1)
                               (concat (pop answers) "\r")))
                            unread-command-events))
                   (error "The code stopped to ask “%s” and was ended there.  \
Pass `answers', what to type at each question in order, or call a function \
that takes the value as an argument" (string-trim (minibuffer-prompt)))))))
    (add-hook 'minibuffer-setup-hook asked)
    (unwind-protect (funcall function)
      (remove-hook 'minibuffer-setup-hook asked))))

(defun harness-tools--eval (args)
  "Run the Lisp in ARGS where the last request was made; return what it gave.
If the person is still where they asked, the code may move their cursor
— \"go to the end\" is a fair request.  If they have moved on in that
buffer since, their point and mark are left where they are now: the
code acts where the request was made, and nothing jumps under their hands."
  (let* ((code (plist-get args :code))
         (place harness-live--place)
         (said nil)
         (run (lambda ()
                (let ((value (cdr (harness-live-call
                                   "eval" (lambda () (harness-live-eval code))))))
                  (setq said (format "=> %S\n(ran in buffer %s" value
                                     (buffer-name)))))))
    (harness-live-screen code)
    (harness-tools--answering
     (append (plist-get args :answers) nil)
     (lambda ()
       ;; Whatever the code shows, the person stays in the window they are in.
       (save-selected-window
         (if (buffer-live-p (plist-get place :buffer))
             (with-current-buffer (plist-get place :buffer)
               (if (= (point) (plist-get place :point))
                   (harness-live-at place run)
                 (save-mark-and-excursion (harness-live-at place run))))
           (error "Origin buffer unavailable")))))
    (format "%s; the windows are now: %s)" said (harness-tools--windows))))

(cl-defun harness-tool (name description properties required function
                                   &key buffer allowed acting async (limit 6000))
  "Define an MCP tool named NAME with DESCRIPTION.
PROPERTIES and REQUIRED form the input schema.  FUNCTION accepts an
argument plist and returns text.  Run it in BUFFER, checking ALLOWED
with NAME first.  ACTING tools wait for a free minibuffer.  LIMIT caps
the reply size in characters, or nil to let the module bound it.
With ASYNC, FUNCTION accepts a second argument, a callback receiving
the text and an optional error string.  Return a function to cancel
unfinished asynchronous work, or nil."
  (list :name name :description description
        :schema (list :type "object" :properties (or properties (make-hash-table))
                      :required (vconcat required))
        :call
        (lambda (args say)
          (let* ((session harness-acp-tool-session)
                 (turn (and session (harness-acp-session-turn session)))
                 (place (if session (harness-acp-session-place session)
                          harness-live--place))
                 (active (lambda ()
                           (and (or (not buffer) (buffer-live-p buffer))
                                (or (not session)
                                    (and turn (eq turn (harness-acp-session-turn session)))))))
                 completed cancel
                 (reply (lambda (text &optional reason)
                          (unless completed
                            (setq completed t)
                            (when (and cancel session)
                              (setf (harness-acp-session-jobs session)
                                    (delq cancel (harness-acp-session-jobs session))))
                            (cond ((not (funcall active)) (funcall say "Request no longer active" t))
                                  (reason (funcall say reason t))
                                  ((not (stringp text)) (funcall say "Tool returned non-text data" t))
                                  (t (funcall say (if limit
                                                      (let ((harness-tools--limit limit))
                                                        (harness-tools--clip text))
                                                    text)))))))
                 (run (lambda ()
                        (unless (funcall active) (error "Request no longer active"))
                        (when (and allowed (not (funcall allowed name)))
                          (error "Tool unavailable for this request"))
                        (pcase (and session
                                    (harness-acp--fire session :permission
                                                       (list :kind name :title name)))
                          ('deny (error "Refused by `harness-permissions'"))
                          ('ask (unless (yes-or-no-p (format "Let the agent use %s? " name))
                                  (error "Declined by the user"))))
                        (let ((harness-live--place place)
                              (harness-acp-tool-session session)
                              (harness-confirm-risky-function
                               (or (and session (plist-get (harness-acp-session-handlers session)
                                                           :confirm-risky))
                                   harness-confirm-risky-function)))
                          (if async
                              (progn
                                (setq cancel (funcall function args reply))
                                (when (and session (not completed) (functionp cancel))
                                  (push cancel (harness-acp-session-jobs session))))
                            (funcall reply (funcall function args)))))))
            (funcall
             (if acting #'harness-live-when-free
               (lambda (thunk) (run-at-time 0 nil thunk)))
             (lambda ()
               (condition-case err
                   (if buffer (with-current-buffer buffer (funcall run)) (funcall run))
                 ((error quit) (funcall reply nil (error-message-string err))))))))))

(defun harness-tools--compute (code)
  "Evaluate trusted CODE in an isolated editor and return bounded text."
  (let ((print-length 100) (print-level 12))
    (harness-tools--clip (format "=> %S" (cdr (harness-live-eval code))))))

(defun harness-tools--evaluate (args reply)
  "Use ARGS to select a live or isolated evaluation, then invoke REPLY."
  (if (eq (plist-get args :isolated) t)
      (let ((code (plist-get args :code)))
        (harness-live-screen code)
        (harness-job "harness-tools" 'harness-tools--compute code reply))
    (funcall reply (harness-tools--eval args))))

(defun harness-tools--context (_args)
  "Describe the originating buffer, cursor, selection and local modes."
  (let* ((place harness-live--place)
         (buffer (plist-get place :buffer))
         (region (plist-get place :region)))
    (unless (buffer-live-p buffer) (error "Origin buffer unavailable"))
    (with-current-buffer buffer
      (save-excursion
        (goto-char (plist-get place :point))
        (format "%s · %s · line %d column %d · %s\n%s"
                (buffer-name) major-mode (line-number-at-pos) (current-column)
                (if buffer-read-only "read only" "editable")
                (if region (buffer-substring-no-properties (car region) (cdr region))
                  (buffer-substring-no-properties (line-beginning-position)
                                                  (line-end-position))))))))

(declare-function flymake-diagnostics "flymake" (&optional beg end))
(declare-function flymake-diagnostic-beg "flymake" (diag))
(declare-function flymake-diagnostic-type "flymake" (diag))
(declare-function flymake-diagnostic-text "flymake" (diag))

(defun harness-tools--diagnostics (_args)
  "Read existing Flymake diagnostics without starting a checker."
  (let ((buffer (plist-get harness-live--place :buffer)))
    (unless (buffer-live-p buffer) (error "Origin buffer unavailable"))
    (with-current-buffer buffer
      (unless (bound-and-true-p flymake-mode)
        (error "Flymake is disabled in this buffer"))
      (let ((findings (flymake-diagnostics (point-min) (point-max))))
        (if (null findings) "No current diagnostics"
          (mapconcat (lambda (item)
                       (format "%d %s %s"
                               (line-number-at-pos (flymake-diagnostic-beg item))
                               (flymake-diagnostic-type item)
                               (flymake-diagnostic-text item)))
                     findings "\n"))))))

(defun harness-tools--replace (args)
  "Replace the originating selection after verifying the original in ARGS."
  (let ((buffer (plist-get harness-live--place :buffer))
        (region (plist-get harness-live--place :region))
        (expected (plist-get args :expected))
        (replacement (plist-get args :replacement)))
    (unless (and (buffer-live-p buffer) region)
      (error "No live selection attached to this turn"))
    (with-current-buffer buffer
      (let ((beg (marker-position (car region))) (end (marker-position (cdr region))))
        (unless (and beg end (< beg end) (stringp replacement)
                     (equal expected (buffer-substring-no-properties beg end)))
          (error "Selection changed or original text does not match"))
        (when (eq buffer-undo-list t) (error "Undo disabled in this buffer"))
        (save-mark-and-excursion
          (harness-live-call
           "replace selection"
           (lambda ()
             (atomic-change-group
               (goto-char beg)
               (delete-region beg end)
               (insert replacement)))))
        (format "Replaced %d characters in %s" (- end beg) (buffer-name))))))

(defun harness-tools--ask (args)
  "Put the questions in ARGS to the person and return what they chose.
Each question has `:question' and `:options', each option a `:label' and
a `:description'.  Anything may be typed instead of an option."
  (let ((questions (plist-get args :questions)))
    ;; Models send the list either as it is or as JSON text of it.
    (when (stringp questions)
      (setq questions (json-parse-string questions :object-type 'plist)))
    (if noninteractive
        "Nobody is here to answer.  Make the reasonable choice and say which you made."
      (mapconcat
       (lambda (question)
         (let* ((options (mapcar (lambda (option)
                                   (cons (plist-get option :label)
                                         (plist-get option :description)))
                                 (plist-get question :options)))
                (completion-extra-properties
                 (list :annotation-function
                       (lambda (label)
                         (when-let* ((about (cdr (assoc label options))))
                           (concat "  " about)))))
                (asked (plist-get question :question)))
           (format "%s\n=> %s" asked
                   (completing-read (concat asked " ") options))))
       questions "\n\n"))))

(declare-function harness-canvas-show "harness-canvas" (owner spec))

(defun harness-tools--show (args)
  "Show ARGS on the canvas of the conversation that asked."
  (require 'harness-canvas)
  (let ((owner (and harness-acp-tool-session
                    (plist-get (harness-acp-session-handlers harness-acp-tool-session) :owner))))
    (unless (buffer-live-p owner) (error "No conversation to show it beside"))
    (harness-canvas-show owner args)))

(defconst harness-tools
  (list
   (harness-tool
    "ask_user"
    "Ask the person when the request leaves a choice that is theirs: a key \
that is already taken, two readings of what they want. Give each question two \
to four options. Find out with the other tools what they can tell you first."
    '(:questions
      (:type "array"
       :items (:type "object"
               :properties (:question (:type "string")
                            :options (:type "array"
                                      :items (:type "object"
                                              :properties (:label (:type "string")
                                                           :description (:type "string"))))))))
    '("questions") #'harness-tools--ask :acting t)
   (harness-tool
    "context" "Read the originating selection or line, mode and cursor position."
    nil nil #'harness-tools--context)
   (harness-tool
    "diagnostics" "List existing Flymake diagnostics in the originating buffer."
    nil nil #'harness-tools--diagnostics)
   (harness-tool
    "replace_selection"
    "For an explicit edit request, replace the exact originating selection once."
    '(:expected (:type "string") :replacement (:type "string"))
    '("expected" "replacement") #'harness-tools--replace :acting t)
   (harness-tool
    "describe"
    "What a function, variable or key is in the running Emacs: its \
documentation, value, keys and the file that defines it. Ask this instead \
of assuming a name or an option exists."
    '(:symbol (:type "string" :description "A function or variable name.")
              :key (:type "string" :description "A key instead, as in \"C-c d\"."))
    nil #'harness-tools--describe)
   (harness-tool
    "apropos"
    "The commands, options and functions whose names match a regexp, each \
with the first line of its documentation."
    '(:pattern (:type "string" :description "A regexp, such as \"line-number\"."))
    '("pattern") #'harness-tools--apropos)
   (harness-tool
    "source"
    "The definition of a function or variable as written in its file."
    '(:symbol (:type "string" :description "A function or variable name."))
    '("symbol") #'harness-tools--source)
   (harness-tool
    "messages"
    "The latest lines of *Messages* and *Warnings*: what Emacs just said, \
and what went wrong."
    nil nil #'harness-tools--messages)
   (harness-tool
    "look"
    "What is on the screen right now: every window with the buffer it shows, \
its place in the frame and the text visible in it, what the minibuffer is \
asking and what the echo area says. Look after you have changed what is \
shown, to see that it came out as meant."
    nil nil #'harness-tools--look)
   (harness-tool
    "eval"
    "Evaluate Emacs Lisp in the running session and return the value of the \
last form. It runs in the buffer the user asked from, at their point, with \
their region active. Use it to do something now, or to check that a change \
took effect — not to change the configuration, which is done in files."
    '(:code (:type "string" :description "One or more Lisp forms.")
            :isolated (:type "boolean" :description "Set true for CPU-heavy pure Lisp. Runs in a fresh batch Emacs without live buffers or user configuration.")
            :answers (:type "array" :items (:type "string") :description "What to \
type at each question the code asks in the minibuffer, in order. A question \
left without an answer ends the call.")
            :what (:type "string" :description "What this does, in a few plain \
words the user reads while it runs, such as \"run make check\"."))
    '("code" "what") #'harness-tools--evaluate :acting t :async t)
   (harness-tool
    "show"
    "Show the person something that stays below the conversation and changes \
in place: progress, steps, a table, Markdown or a diff. Show it again with the \
same id to update it; kind remove takes it away. Finished progress and steps \
leave by themselves. Actions are buttons that put their prompt in the \
conversation, or send it when send is true."
    '(:id (:type "string")
          :kind (:type "string" :enum ["progress" "steps" "table" "markdown" "diff" "remove"])
          :title (:type "string")
          :text (:type "string" :description "Markdown, a unified diff, or a note beside progress.")
          :done (:type "integer") :total (:type "integer")
          :steps (:type "array" :items (:type "object"
                                         :properties (:text (:type "string")
                                                      :status (:type "string" :enum ["pending" "in_progress" "completed" "failed"]))))
          :columns (:type "array" :items (:type "string"))
          :rows (:type "array" :items (:type "array" :items (:type "string")))
          :actions (:type "array" :items (:type "object"
                                           :properties (:label (:type "string")
                                                        :prompt (:type "string")
                                                        :send (:type "boolean")))))
    '("id" "kind") #'harness-tools--show))
  "What an agent may ask of, and do in, this Emacs.")

(defun harness-select-tools (&rest names)
  "Return only the built-in tools explicitly listed in NAMES."
  (mapcar (lambda (name)
            (or (cl-find name harness-tools :test #'equal
                         :key (lambda (tool) (plist-get tool :name)))
                (error "Unknown editor tool %s" name)))
          (delete-dups (copy-sequence names))))

(provide 'harness-tools)
;;; harness-tools.el ends here
