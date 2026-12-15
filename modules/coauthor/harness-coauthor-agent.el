;;; harness-coauthor-agent.el --- The co-author -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; The co-author is one strong model with one session for each document.
;; It talks with you in the notes and proofreads.  It changes the document
;; only through its tools, which show you a tracked change.  The agent
;; sees a snapshot on request.  Typing never starts work.

;;; Code:

(eval-and-compile
  ;; Find the runtime in the same checkout.
  (unless (locate-library "harness")
    (let* ((file (or load-file-name (bound-and-true-p byte-compile-current-file)
                     buffer-file-name))
           (dir (and file (expand-file-name "../../lisp"
                                             (file-name-directory file)))))
      (when (and dir (file-readable-p (expand-file-name "harness.el" dir)))
        (add-to-list 'load-path dir)))))

(require 'harness)
(require 'harness-coauthor-notes)
(require 'harness-coauthor-text)

(defcustom harness-coauthor-model nil
  "The model of the co-author, or nil for the default of the agent."
  :type '(choice (const nil) string)
  :group 'harness-coauthor)

(defcustom harness-coauthor-effort nil
  "How deep the co-author reasons, or nil for the default of the agent."
  :type '(choice (const nil) string)
  :group 'harness-coauthor)

(defconst harness-coauthor-agent--character
  "You are the author's experienced co-author in Emacs, acting on request.  The thoughts and the wording are the \
author's.  You show the way: what to say next, what is weak, what their \
materials hold.  You do not write the text for them unless they ask.

Answer in the language of the draft.  Be brief: a note on the margin is at \
most three short sentences, plain text without Markdown; text you suggest \
for the draft follows the format of the draft, such as Markdown headings.  When you offer \
ways to go, number them 1, 2, 3, so the author can pick one by its number.  \
On an empty page, offer three ways to tell the essay; when the author picks \
one, call suggest with a skeleton: a title, the headings of the parts, and \
under each heading one line saying what must happen there.

During discussions read_draft returns the draft at send time.  The materials
tool lists available sources and reads a named source on request.  Cite
the filename when using one.  Never modify
files.  The draft changes only through suggest and note: they show the \
author a tracked change to accept or reject.  The final message of your \
turn is put on the margin as your reply.  When the author answers with a \
bare number, they pick the way you gave that number."
  "Who the co-author is.")

(defcustom harness-coauthor-acp-command
  '("elmee" "--acp" "--tools"
    "mcp__coauthor__read_draft,mcp__coauthor__note,mcp__coauthor__suggest,mcp__coauthor__materials")
  "Command argv list used to start the ACP agent process."
  :type '(repeat string)
  :group 'harness-coauthor)

(defvar harness-coauthor-agent-module
  (harness-module
   :name "coauthor" :command (lambda () harness-coauthor-acp-command)
   :options (lambda ()
              (list :config (list :model harness-coauthor-model :reasoning_effort harness-coauthor-effort)
                    :resume (plist-get harness-coauthor-notes-meta :session)
                    :system-prompt harness-coauthor-agent--character
                    :tools (harness-coauthor-agent--tools (current-buffer))))
   :save (lambda (id)
           (setq harness-coauthor-notes-meta (plist-put harness-coauthor-notes-meta :session id)))
   :changed #'harness-coauthor-notes-changed)
  "Document discussions and review requests share this agent.")

(defun harness-coauthor-agent-ask (prompt done what &optional note sources)
  "Queue PROMPT for WHAT and call DONE with the reply.
SOURCES allows a materials lookup.  Only a discussion of NOTE grants
access to the draft as it was at send."
  (harness-bind harness-coauthor-agent-module)
  (harness-submit
   prompt
   (lambda (answer)
     (funcall done answer)
     (when note (harness-tell "Answered · %s" (harness-coauthor-agent-title note))))
   what
   (list :note note :sources sources
               :target (when-let* ((range (and note (harness-coauthor-notes-range note))))
                         (buffer-substring-no-properties (car range) (cdr range)))
               :cursor (copy-marker (harness-coauthor-agent--cursor))
               :draft (when note
                        (let ((at (harness-coauthor-agent--cursor)))
                          (concat (buffer-substring-no-properties (point-min) at)
                                  "⟦cursor⟧"
                                  (buffer-substring-no-properties at (point-max))))))))

;;;; What the co-author can do to the document

(defun harness-coauthor-agent--cursor ()
  "Return where the cursor of this document is."
  (if-let* ((win (get-buffer-window (current-buffer) t)))
      (window-point win)
    (point)))

(defun harness-coauthor-agent--passage (quote)
  "Return (BEG . END) of QUOTE in the draft, or signal an error."
  (let ((case-fold-search nil))
    (save-excursion
      (goto-char (point-min))
      (unless (search-forward quote nil t)
        (error "Passage changed or missing"))
      (let ((end (point)))
        (goto-char (1+ (- end (length quote))))
        (when (search-forward quote nil t)
          (error "Ambiguous passage, quote more context"))
        (cons (- end (length quote)) end)))))

(defun harness-coauthor-agent--materials (request)
  "List or read local sources for REQUEST in a worker process."
  (pcase-let ((`(,dirs ,document ,source) request)
              (files nil))
    (cl-loop for dir in dirs for i from 1
             when (and (not (file-remote-p dir)) (file-directory-p dir))
             do (dolist (file (directory-files dir t "\\`[^.#].*\\.\\(md\\|markdown\\|txt\\|org\\)\\'"))
                  (when (and (not (file-symlink-p file)) (file-regular-p file)
                             (not (and document (file-equal-p file document))))
                    (push (cons (format "%d/%s" i (file-name-nondirectory file)) file)
                          files))))
    (if (or (null source) (equal source ""))
        (if files (mapconcat #'car files "\n") "No sources available.")
      (let ((file (or (cdr (assoc source files)) (error "Unknown source"))))
        (with-temp-buffer
          (insert-file-contents file nil 0 400000)
          (buffer-string))))))

(defvar-local harness-coauthor-agent-allow-materials t
  "Whether this document permits material lookup outside the draft.")

(defun harness-coauthor-agent--tools (doc)
  "Return the tools the co-author has on the document DOC."
  (let ((tool (lambda (name description properties required call)
                (harness-tool
                 name description properties required call
                 :buffer doc :limit nil :async (equal name "materials")
                 :allowed (lambda (id)
                            (if (equal id "materials")
                                (and harness-coauthor-agent-allow-materials
                                     (or (harness-context :note)
                                         (harness-context :sources)))
                              (harness-context :note))))))
        (text (lambda (description) (list :type "string" :description description))))
    (list
     (funcall tool "read_draft"
              "Read the draft snapshot with the cursor at send time."
              (make-hash-table) []
              (lambda (_args) (harness-context :draft)))
     (funcall tool "materials"
              "List local sources, or read the first 400000 bytes of one listed source."
              (list :source (funcall text "Exact listed ID or empty to list sources"))
              []
              (lambda (args reply)
                (let ((source (plist-get args :source)))
                  (when source (harness-event (concat "Reading · " source)))
                  (harness-job
                   "harness-coauthor-agent" 'harness-coauthor-agent--materials
                   (list (cons default-directory (plist-get harness-coauthor-notes-meta :materials))
                         buffer-file-name source)
                   reply))))
     (funcall tool "note"
              "Leave a note of your own on the margin, beside a passage."
              (list :quote (funcall text "The passage, copied exactly from the \
draft; empty for a note on the whole draft")
                    :text (funcall text "The note: at most three short sentences")
                    :replacement (funcall text "Optional: text to put in place \
of the passage, shown as a tracked change"))
              ["quote" "text"]
              (lambda (args)
                (let* ((quote (or (plist-get args :quote) ""))
                       (range (unless (string-blank-p quote)
                                (harness-coauthor-agent--passage quote))))
                  (when (and (plist-get args :replacement) (not range))
                    (error "A replacement needs the passage it replaces"))
                  (harness-coauthor-notes-add (car range) (cdr range) "Coauthor"
                                      (plist-get args :text)
                                      :edit (plist-get args :replacement) :new t)
                  (harness-coauthor-notes-changed)
                  "Noted on the margin.")))
     (funcall tool "suggest"
              "Suggest text in the note under discussion, as a tracked change \
the author accepts or rejects."
              (list :replacement (funcall text "The new text")
                    :quote (funcall text "Optional: the passage it replaces, \
copied exactly.  Without it the text replaces the passage of the note, or is \
inserted where the note is"))
              ["replacement"]
              (lambda (args)
                (let ((note (or (harness-context :note)
                                (error "No note is under discussion; use note")))
                      (quote (or (plist-get args :quote) "")))
                  (cond ((not (string-blank-p quote))
                         (let ((range (harness-coauthor-agent--passage quote)))
                           (harness-coauthor-notes-anchor note (car range) (cdr range))))
                        ((not (harness-coauthor-notes-range note))
                         (let ((at (harness-context :cursor)))
                           (when (and (equal (harness-context :draft)
                                             "⟦cursor⟧")
                                      (> (buffer-size) 0))
                             (error "The page is no longer empty"))
                           (harness-coauthor-notes-anchor note at at)))
                        (t
                         (let ((range (harness-coauthor-notes-range note)))
                           (unless (equal (harness-context :target)
                                          (buffer-substring-no-properties
                                           (car range) (cdr range)))
                             (error "The author changed this passage")))))
                  (let ((span (harness-coauthor-notes-range note)))
                    (plist-put note :base (buffer-substring-no-properties
                                           (car span) (cdr span))))
                  (plist-put note :edit (plist-get args :replacement))
                  (harness-coauthor-notes-changed)
                  "Suggested; the author sees it in the text."))))))

;;;; What you ask of them

(defun harness-coauthor-agent--say (note who text)
  "Add to NOTE the message TEXT by WHO."
  (plist-put note :messages
             (append (plist-get note :messages) (list (cons who text)))))

(defun harness-coauthor-agent--quote (text)
  "Return the first words of TEXT in quotes, to name a passage by."
  (format "“%s”" (truncate-string-to-width
                  (string-join (split-string text) " ") 24 nil nil "…")))

(defun harness-coauthor-agent-title (note)
  "Return what NOTE is about, in a few words."
  (let ((range (harness-coauthor-notes-range note)))
    (cond ((plist-get note :unresolved)
           (harness-coauthor-agent--quote (plist-get (plist-get note :unresolved) :quote)))
          ((null range) "the whole draft")
          ((= (car range) (cdr range))
           (format "line %d" (line-number-at-pos (car range))))
          (t (harness-coauthor-agent--quote
              (save-excursion
                (goto-char (car range))
                (if (and (looking-at-p "---[ \t]*$")
                         (re-search-forward "^title:[ \t]+\\(.+\\)$" (cdr range) t))
                    (match-string-no-properties 1)
                  (buffer-substring-no-properties (car range) (cdr range)))))))))

(defun harness-coauthor-agent-split (answer)
  "Split ANSWER into a short topic and the normal reply."
  (if (string-match "\\`Topic:[ \t]*\\([^\r\n]+\\)\r?\n+\\(.\\|\n\\)" answer)
      (let ((topic (string-trim (match-string 1 answer)))
            (body (string-trim (substring answer (match-beginning 2)))))
        (if (or (string-empty-p topic) (string-empty-p body)) (cons nil answer)
          (cons (truncate-string-to-width topic 140 nil nil "…") body)))
    (cons nil answer)))

(defun harness-coauthor-agent-discuss (note text)
  "Ask the co-author to answer TEXT, your last message in NOTE."
  (when (plist-get note :unresolved)
    (user-error "Select the original passage and run M-x harness-coauthor-reattach"))
  (let ((range (harness-coauthor-notes-range note)))
    (harness-coauthor-agent-ask
     (format (concat "First line of the final reply must be Topic: followed by a single "
                     "sentence in the author's language (up to 100 characters). "
                     "Summarize this thread's current decision, unresolved question or next step. "
                     "Distinguish proposals from agreement. Never claim consensus without evidence. "
                     "Then a newline and your normal answer. Keep numbered choices in the answer.\n"
                     "Previous topic for this note: %s\n"
                     "The author writes to you on the margin, in note [%s], about %s\n\n%s")
             (or (plist-get note :topic) "none")
             (plist-get note :id)
             (cond ((= (point-min) (point-max)) "the draft: the page is still empty.")
                   ((null range) "the whole draft.")
                   ((= (car range) (cdr range))
                    (format "the place at line %d, where the cursor is.  What is \
above it is written; what comes next is not yet."
                            (line-number-at-pos (car range))))
                   (t (format "this passage:\n“%s”"
                              (buffer-substring-no-properties
                               (car range) (cdr range)))))
             text)
     (lambda (answer)
       (unless (string-empty-p (or answer ""))
         (pcase-let ((`(,topic . ,reply) (harness-coauthor-agent-split answer)))
           (plist-put note :topic topic)
           (harness-coauthor-agent--say note "Coauthor" reply))
         (plist-put note :new (not (eq note harness-coauthor-notes-current)))))
     (concat "answering about " (harness-coauthor-agent-title note))
     note)))

(defun harness-coauthor-agent--json (text key)
  "Return the value of KEY in the JSON object that ends TEXT, or nil."
  (when text
    (with-temp-buffer
      (insert text)
      (when (and (search-backward (format "\"%s\"" key) nil t)
                 (search-backward "{" nil t))
        (ignore-errors
          (plist-get (json-parse-buffer :object-type 'plist :array-type 'array)
                     (intern (concat ":" key))))))))

(defun harness-coauthor-agent-proofread (beg end &optional scope)
  "Have the co-author proofread the text from BEG to END; label it SCOPE."
  (let ((snapshot (buffer-substring-no-properties beg end))
        (end (copy-marker end))
        (beg (copy-marker beg t)))
    (harness-coauthor-agent-ask
     (format "Proofread the text below; call no tools.  List errors only: \
typos, grammar, punctuation, agreement.  No advice on style.  Each original \
must be copied exactly and be as short as the error allows, whole words.  \
Answer with one JSON object and nothing else: {\"candidates\":[{\"original\":\
\"…\",\"fixed\":\"…\",\"kind\":\"typo|grammar|punctuation\"}]}; the list is \
empty when there are none.\n\n%s"
             snapshot)
     (lambda (answer)
       (let ((items (harness-coauthor-agent--json answer "candidates"))
             (count 0) (skipped 0) (case-fold-search nil))
         (unless (vectorp items) (error "Invalid proofreading response"))
         (unless (equal snapshot (buffer-substring-no-properties beg end))
           (error "Passage changed during proofreading, run P again"))
         (save-restriction
           (narrow-to-region beg end)
           (dolist (item (append items nil))
             (let* ((old (plist-get item :original))
                    (new (plist-get item :fixed))
                    (kind (plist-get item :kind))
                    (range (and (stringp old) (stringp new)
                                (not (string-blank-p old)) (not (equal old new))
                                (ignore-errors (harness-coauthor-agent--passage old)))))
               (if (not range)
                   (cl-incf skipped)
                 (pcase-let* ((`(,prefix . ,suffix) (harness-coauthor-text-common old new))
                              (from (+ (car range) prefix))
                              (to (- (cdr range) suffix)))
                   (if (seq-some
                        (lambda (note)
                          (when-let* (((plist-get note :edit))
                                      (span (harness-coauthor-notes-range note)))
                            (or (= from (car span))
                                (and (< from (cdr span)) (> to (car span))))))
                        (harness-coauthor-notes-open))
                       (cl-incf skipped)
                     (cl-incf count)
                     (harness-coauthor-notes-add
                      from to "Coauthor" (capitalize (if (stringp kind) kind "fix"))
                      :kind "fix" :new t
                      :edit (substring new prefix (- (length new) suffix)))))))))
         (harness-tell
          "%s%s" (if (and (zerop count) (zerop skipped))
                     "Proofread: nothing to fix."
                   (format "Proofread: %d to look at" count))
          (if (> skipped 0) (format " · %d skipped" skipped) ""))))
     (concat "proofreading · " (or scope "draft")))))

(defun harness-coauthor-agent-check (beg end)
  "Look for source material once for the passage between BEG and END."
  (let ((text (buffer-substring-no-properties beg end))
        (start (copy-marker beg t)) (stop (copy-marker end)))
    (harness-coauthor-agent-ask
     (concat "Use only the materials tool.  Find one concrete fact or episode "
             "that adds to this passage.  Give a short hint in its language "
             "with the exact quote and source ID.  If none, reply only NONE.\n\n" text)
     (lambda (answer)
       (cond
        ((string-equal-ignore-case answer "none")
         (harness-tell "Checked materials · nothing to add"))
        ((not (equal text (buffer-substring-no-properties start stop)))
         (harness-tell "Passage changed · check materials again"))
        (t
         (harness-coauthor-notes-add start stop "Coauthor" answer :new t)
         (harness-tell "Checked materials · new note"))))
     (concat "materials · " (harness-coauthor-agent--quote text)) nil t)))

(provide 'harness-coauthor-agent)
;;; harness-coauthor-agent.el ends here
