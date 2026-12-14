;;; coauthor-margin.el --- The margin: a column beside the document -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: Apache-2.0

;;; Commentary:

;; The margin is a column to the right of the document.  It shows one of
;; two things: the list of the notes, in the order of the text, or one
;; note in full, with a field under it to write in.  A note you are about
;; to write is shown the same way.  Its top line says what the co-author
;; is doing; its bottom line says what you can do now.

;;; Code:

(require 'coauthor-notes)
(require 'coauthor-text)

(require 'coauthor-agent)
(require 'emacs-harness-ui)
(require 'emacs-harness-inspect)

(defcustom coauthor-margin-width 60
  "How many columns the margin takes."
  :type 'natnum
  :group 'coauthor)

(defvar coauthor-margin-mode-map (make-sparse-keymap)
  "Keys of the margin; `coauthor' fills it.")

(defvar-local coauthor-margin-view nil
  "In a document: what its margin shows.
Nil is the list of the notes, `note' the note the margin is on, and a list
\(BEG END WHAT) a note you are about to write on the passage from BEG to
END, which is WHAT.  The local composer prefixes that list with
LOCAL.  An edit stores EDIT, the note ID, message index and original text.")

(defvar-local coauthor-margin-expanded nil "Thread displaying older messages.")
(defvar-local coauthor-margin-log-buffer nil "Activity viewer for this document.")

(defun coauthor-margin-local-p ()
  "Return non-nil for a local-only composer in the document."
  (memq (car-safe coauthor-margin-view) '(local edit)))

(defvar-local coauthor-margin-place nil
  "In a document: where the cursor of its margin goes when it is next shown.
That is `top' or `field'; nil leaves the cursor and what you wrote alone.")

(defvar-local coauthor-margin-help nil
  "Non-nil when the margin lists the rare keys.")

(defvar-local coauthor-margin--field nil
  "In a margin: where the field you write in starts, if it shows one.")

(defvar-local coauthor-margin--drafts nil "Unsent replies keyed by note ID or compose location.")
(defvar-local coauthor-margin--editing nil "Key associated with the actual input field.")
(defvar-local coauthor-margin--shade nil "Overlay marking only the input field.")

(define-derived-mode coauthor-margin-mode fundamental-mode "Coauthor"
  "The margin of a document."
  (visual-line-mode 1)
  (add-hook 'post-command-hook #'force-mode-line-update nil t)
  (setq-local emacs-harness-ui-sections
              '(("Write" coauthor-reply coauthor-local-note coauthor-edit-note coauthor-say
                 coauthor-send coauthor-keep emacs-harness-ui-expand-draft coauthor-resume)
                ("Review" coauthor-accept coauthor-reject coauthor-proofread coauthor-check-materials
                 coauthor-done coauthor-delete-note)
                ("Navigate" coauthor-find coauthor-visit coauthor-history coauthor-back))
              emacs-harness-ui-actions #'coauthor-margin-actions
              emacs-harness-ui-target
              (lambda ()
                (let ((row (get-text-property (point) 'coauthor-note)))
                  (with-current-buffer coauthor-notes-doc
                    (list (plist-get (or row coauthor-notes-current) :id)
                          coauthor-margin-view)))))
  (setq line-prefix " "
        wrap-prefix " "
        header-line-format '(:eval (emacs-harness-ui-trail (when (buffer-live-p coauthor-notes-doc)
                                                            (buffer-name coauthor-notes-doc))
                                                          (or (coauthor-margin--status) "")))
        mode-line-format '(:eval (emacs-harness-ui-format (or (coauthor-margin--keys) "")))))

(defun coauthor-margin-buffer ()
  "Return the margin of this document."
  (let ((doc (current-buffer))
        (buffer (get-buffer-create (format "*Coauthor: %s*" (buffer-name)))))
    (with-current-buffer buffer
      (unless (eq coauthor-notes-doc doc)
        (coauthor-margin-mode)
        (setq emacs-harness-inspect-owner doc coauthor-notes-doc doc
              display-line-numbers nil)))
    buffer))

(defun coauthor-margin-show ()
  "Show the margin of this document.  Return its window."
  (prog1 (or (emacs-harness-ui-display (coauthor-margin-buffer)
                                       :width coauthor-margin-width :height 10)
             (user-error "No room for the margin"))
    (coauthor-margin-refresh)))

(defun coauthor-margin-in-field-p ()
  "Return non-nil when the cursor of this margin is in the field."
  (and coauthor-margin--field (>= (point) coauthor-margin--field)))

(defun coauthor-margin-field ()
  "Return what is written in the field of this margin."
  (if coauthor-margin--field
      (string-trim (buffer-substring-no-properties coauthor-margin--field
                                                   (point-max)))
    ""))

;;;; Its top and bottom lines

(defun coauthor-margin--status ()
  "Say what the co-author is doing for the document of this margin."
  (when (buffer-live-p coauthor-notes-doc)
    (let ((field (coauthor-margin-in-field-p)))
      (with-current-buffer coauthor-notes-doc
        (cond (coauthor-notes-loading " Loading notes…")
              (coauthor-notes-error " Failed to load notes · re-enable to retry")
              ((stringp coauthor-notes-unsaved) " Notes unsaved · M-x coauthor-save-notes")
              (emacs-harness-job
               (format " %s stop · Working %ds%s" (if field "C-c C-x" "x")
                       (- (float-time) (emacs-harness-turn-start emacs-harness-job))
                       (if emacs-harness-queue (format " · %d queued" (length emacs-harness-queue)) "")))
              ((coauthor-margin-local-p) " Local note · no agent")
              ((and emacs-harness-report (not (string-search "  Answered · " emacs-harness-report)))
               (concat " " (if field "C-c C-a" "L") " log · "
                       (if (string-search "  Failed · " emacs-harness-report)
                           "Request failed" (string-trim-left emacs-harness-report "[0-9: ]+"))))
              (t (if field " Coauthor · C-c C-a log" " Coauthor · L log · ? keys")))))))

(defun coauthor-margin--key (key what)
  "Return KEY and WHAT it does, as shown in the bottom line."
  (concat (propertize key 'face 'help-key-binding) " " what))

(defun coauthor-margin--here ()
  "Say what the main key does where the cursor of this document is."
  (let ((note (coauthor-notes-at (point))))
    (cond ((use-region-p) "say about the selection, or keep a note")
          (note (format "open note %d"
                        (1+ (seq-position (coauthor-notes-open) note #'eq))))
          ((= (point-min) (point-max)) "tell what the essay is about")
          ((save-excursion (forward-line 0) (looking-at-p "[ \t]*$"))
           "ask from this empty line")
          (t "say about this paragraph, or keep a note"))))

(defun coauthor-margin--keys ()
  "Say what you can do now with the keys of this margin."
  (when (buffer-live-p coauthor-notes-doc)
    (let ((selected (mode-line-window-selected-p))
          (in-field (coauthor-margin-in-field-p)))
      (let ((width (max 1 (- (window-body-width) 3))))
        (with-current-buffer coauthor-notes-doc
          (let ((note (and (eq coauthor-margin-view 'note) coauthor-notes-current)))
            (emacs-harness-ui-hints
             width (if in-field "C-c ?" "?")
             (mapcar
              (lambda (key) (coauthor-margin--key (car key) (cdr key)))
            (cond
             ((not selected)
              `((,(substitute-command-keys "\\[coauthor]")
                 . ,(coauthor-margin--here))))
             ((and in-field (coauthor-margin-local-p))
              '(("C-c C-c" . "save locally") ("C-c C-k" . "hide")))
             (in-field
              (append (and emacs-harness-job '(("C-c C-x" . "stop")))
                      '(("C-c C-c" . "send") ("C-c C-n" . "keep")
                        ("C-c C-k" . "hide"))))
             (note
              (append (and (plist-get note :edit)
                           '(("a" . "accept") ("k" . "reject")))
                      (and (string-match-p
                            "^1\\."
                            (or (cdar (last (plist-get note :messages))) ""))
                           '(("1-9" . "pick")))
                      '(("r" . "reply") ("e" . "edit") ("D" . "delete") ("d" . "done")
                        ("q" . "list"))))
             (coauthor-margin-view '(("r" . "write") ("q" . "list")))
             (t '(("n/p" . "move") ("RET" . "open") ("c" . "local") ("e" . "edit") ("D" . "delete") ("q" . "text"))))))))))))

;;;; What it shows

(defun coauthor-margin--one-line (text width)
  "Return TEXT as one line of at most WIDTH columns."
  (truncate-string-to-width
   (string-join (split-string text) " ") width nil nil "…"))

(defun coauthor-margin--edit (note)
  "Return the line saying what edit NOTE suggests, or nil."
  (when-let* ((new (plist-get note :edit))
              (range (coauthor-notes-range note))
              (old (buffer-substring-no-properties (car range) (cdr range))))
    (propertize
     (if (not (coauthor-text-current-p note))
         "Passage changed · ask again"
       (if (< (+ (length old) (length new)) (- coauthor-margin-width 12))
           (format "✎ %s → %s" old new)
         "✎ an edit is suggested in the text"))
     'face 'coauthor-inserted)))

(defun coauthor-margin-topic (note)
  "Return the current topic of NOTE or an attributed reply excerpt."
  (or (plist-get note :topic)
      (let ((last (car (last (plist-get note :messages)))))
        (when (and (equal (car last) "Coauthor") (not (plist-get note :kind)))
          (concat "Latest · " (coauthor-margin--one-line (cdr last) 92))))))

(defun coauthor-margin--card (note number)
  "Return NOTE, the one numbered NUMBER, as a card in the list."
  (let ((current (eq note coauthor-notes-current))
        (last (car (last (plist-get note :messages))))
        (topic (coauthor-margin-topic note))
        (edit (coauthor-margin--edit note)))
    (propertize
     (string-join
      (delq nil
            (list (concat (if current "▸" " ")
                          (propertize (format "%2d " number) 'face 'coauthor-number)
                          " "
                          (propertize (or topic (coauthor-agent-title note))
                                      'face (if current 'coauthor-passage 'bold))
                          (and (plist-get note :unresolved) " · unresolved")
                          (and (plist-get note :new) " · new"))
                  (and last (or (not topic) (equal (car last) "You"))
                       (concat "     "
                               (coauthor-margin--one-line
                                (concat (car last) ": " (cdr last))
                                (- coauthor-margin-width 8))))
                  (and edit (concat "     " edit))))
      "\n")
     'coauthor-note note 'coauthor-number number)))

(defun coauthor-margin--help ()
  "Return the list of the keys you rarely need."
  (mapconcat
   (lambda (key) (concat " " (coauthor-margin--key (car key) (cdr key))))
   `(("c" . "new local note at the document cursor")
     ("e" . "edit your last message locally · C-u e choose")
     ("D" . "delete note and replies · d resolve")
     ("h" . "show or hide earlier exchanges in a note")
     ("L" . "activity log · C-c C-a in the field")
     ("R" . "retry the last unanswered message with confirmation")
     ("s" . "find by topic or message")
     ("b" . "resume a hidden draft")
     ("o" . "visit the selected passage")
     ("C-c ?" . "choose an action")
     ("P" . "proofread the selection, or the whole draft")
     ("A" . "accept all the fixes")
     ("w" . "check materials once for this passage")
     ("+" . ,(format "add materials: now this folder%s"
                     (mapconcat (lambda (dir) (concat ", " (abbreviate-file-name dir)))
                                (plist-get coauthor-notes-meta :materials) "")))
     ("x" . "stop and clear the queue (C-c C-x in the field)"))
   "\n"))

(defun coauthor-margin--list (help)
  "Return the list of the notes of this document; with HELP, the rare keys."
  (let ((open (coauthor-notes-open))
        (number 0))
    (concat
     "\n"
     (and (with-current-buffer (coauthor-margin-buffer)
            (or coauthor-margin--drafts
                (and coauthor-margin--editing (not (string-empty-p (coauthor-margin-field))))))
          "b resume draft\n")
     (cond
      (open (concat
             (propertize (format "Notes, in the order of the text: %d\n\n"
                                 (length open))
                         'face 'shadow)
             (mapconcat (lambda (note) (coauthor-margin--card note (cl-incf number)))
                        open "\n\n")))
      ((= (point-min) (point-max))
       "The page is empty.\n\nTell me what the essay is about, and I will \
offer a few ways to tell it, then a skeleton to fill in.")
      (t "Nothing on the margin yet.\n\nSelect a passage, or stand in a \
paragraph or on an empty line, and say it to me — or keep a note of your own \
there."))
     (and (or help (not open)) (concat "\n\n" (coauthor-margin--help)))
     "\n")))

(defun coauthor-margin--page (title passage messages edit)
  "Return a note in full: TITLE, PASSAGE, MESSAGES, EDIT and a word on the field."
  (concat
   "\n" (propertize title 'face 'bold) "\n\n"
   (and passage (not (string-blank-p passage))
        (not (string-prefix-p "---\n" passage))
        (concat (propertize (coauthor-margin--one-line passage 96)
                            'face 'shadow 'line-prefix " ▎ " 'wrap-prefix " ▎ ")
                "\n\n"))
   (mapconcat (lambda (message)
                (concat (propertize (car message) 'face 'bold) "\n"
                        (cdr message) "\n\n"))
              messages "")
   (and edit (concat edit "\n\n"))
   (propertize "C-c C-c send   C-c C-n keep locally\n" 'face 'shadow)))

(defun coauthor-margin--page-p ()
  "Return non-nil when one note fills the margin of this document."
  (if (eq coauthor-margin-view 'note)
      (memq coauthor-notes-current (coauthor-notes-open))
    coauthor-margin-view))

(defun coauthor-margin--text (help)
  "Return the text of the margin of this document; with HELP, the rare keys.
A view of one note ends where its field starts."
  (let* ((open (coauthor-notes-open))
         (note coauthor-notes-current)
         (range (and note (coauthor-notes-range note))))
    (cond
     ((not (coauthor-margin--page-p)) (coauthor-margin--list help))
     ((coauthor-margin-local-p)
      (concat (propertize (if (eq (car coauthor-margin-view) 'edit)
                              "Edit your note" "New local note") 'face 'bold)
              "\n\nC-c C-c save   C-c C-k hide   C-c C-q discard\n\n"))
     ((eq coauthor-margin-view 'note)
      (let* ((messages (plist-get note :messages))
             (stream (when (and (eq note (emacs-harness-context :note))
                                (not (string-empty-p emacs-harness-text)))
                       (coauthor-agent-split emacs-harness-text)))
             (topic (or (car stream) (coauthor-margin-topic note)))
             (hidden (if (eq note coauthor-margin-expanded) 0
                       (max 0 (- (length messages) (if stream 1 2))))))
        (coauthor-margin--page
         (concat (format "Note %d of %d · %s" (1+ (seq-position open note #'eq))
                         (length open) (or topic (coauthor-agent-title note)))
                 (when (plist-get note :unresolved)
                   "\nSelect the original passage in the document · M-x coauthor-reattach")
                 (cond ((> hidden 0) (format "\nh  %d earlier messages" hidden))
                       ((> (length messages) 2) "\nh  Hide earlier messages")
                       (t "")))
         (and range (/= (car range) (cdr range))
              (not (save-excursion (goto-char (car range)) (looking-at-p "---[ \t]*$")))
              (buffer-substring-no-properties (car range) (cdr range)))
         (append (nthcdr hidden messages)
                 (when (and stream (not (string-prefix-p "Topic:" (cdr stream))))
                   (list (cons "Coauthor · writing" (cdr stream)))))
         (coauthor-margin--edit note))))
     (t (pcase-let ((`(,beg ,end ,what) coauthor-margin-view))
          (coauthor-margin--page
           (concat "New note · about " what)
           (and beg (buffer-substring-no-properties beg end)) nil nil))))))

(defun coauthor-margin-close-log ()
  "Release this document's activity buffer."
  (when (buffer-live-p coauthor-margin-log-buffer)
    (kill-buffer coauthor-margin-log-buffer))
  (setq coauthor-margin-log-buffer nil))

(defun coauthor-margin--log ()
  "Refresh an existing activity viewer without selecting it."
  (when (buffer-live-p coauthor-margin-log-buffer)
    (let ((text (concat "Model · " (or coauthor-model "agent default") "\n\n"
                        (when emacs-harness-job
                          (concat (emacs-harness-status) "\n"
                                  (mapconcat (lambda (turn)
                                               (concat "Queued · " (emacs-harness-turn-what turn) "\n"))
                                             emacs-harness-queue "") "\n"))
                        (or (and emacs-harness-activity
                                 (string-join emacs-harness-activity "\n"))
                            "No activity yet."))))
      (with-current-buffer coauthor-margin-log-buffer
        (unless (equal text (buffer-string))
          (let ((inhibit-read-only t) (pos (point)))
            (erase-buffer)
            (insert text)
            (goto-char (min pos (point-max)))
            (set-buffer-modified-p nil)))))))

(defun coauthor-log ()
  "Open recent activity in a separate read-only buffer."
  (interactive)
  (let ((log (with-current-buffer (coauthor-notes-doc)
               (unless (buffer-live-p coauthor-margin-log-buffer)
                 (setq coauthor-margin-log-buffer
                       (generate-new-buffer (format "*Coauthor log: %s*" (buffer-name))))
                 (with-current-buffer coauthor-margin-log-buffer
                   (special-mode)
                   (visual-line-mode 1)
                   (setq header-line-format " Coauthor activity · newest first · q return")))
               (coauthor-margin--log)
               coauthor-margin-log-buffer)))
    (pop-to-buffer log)))

(defun coauthor-margin-sent ()
  "Forget the submitted draft in this document's margin."
  (with-current-buffer (coauthor-margin-buffer)
    (setq coauthor-margin--drafts (assoc-delete-all coauthor-margin--editing
                                                    coauthor-margin--drafts)
          coauthor-margin--editing nil)))

(defun coauthor-margin--stash ()
  "Remember a draft before changing pages."
  (when (and coauthor-margin--editing coauthor-margin--field)
    (setq coauthor-margin--drafts (assoc-delete-all coauthor-margin--editing
                                                    coauthor-margin--drafts))
    (when (or (eq (car-safe coauthor-margin--editing) 'edit)
              (< coauthor-margin--field (point-max)))
      (push (list coauthor-margin--editing
                  (buffer-substring-no-properties coauthor-margin--field (point-max))
                  (max 0 (- (point) coauthor-margin--field)))
            coauthor-margin--drafts))))

(defvar-local coauthor-margin--shown nil "Note highlighted in the rendered list.")

(defvar-local coauthor-margin--selection nil "Overlay covering the selected card.")

(defun coauthor-margin--highlight (note)
  "Highlight the whole card of NOTE in a list."
  (when coauthor-margin--selection (delete-overlay coauthor-margin--selection))
  (when-let* ((note)
              (start (text-property-any (point-min) (point-max) 'coauthor-note note)))
    (setq coauthor-margin--selection
          (make-overlay start (next-single-property-change start 'coauthor-note nil (point-max))))
    (overlay-put coauthor-margin--selection 'face 'highlight)))

(defun coauthor-margin-move (note)
  "Select NOTE in the list, updating just the two affected cards."
  (let* ((doc (current-buffer))
         (view (coauthor-margin-buffer))
         (previous (buffer-local-value 'coauthor-margin--shown view)))
    (setq coauthor-notes-current note)
    (coauthor-text-focus note)
    (coauthor-text-show note)
    (with-current-buffer view
      (let ((inhibit-read-only t) (buffer-undo-list t))
        (dolist (item (delq nil (list previous note)))
          (when-let* ((start (text-property-any (point-min) (point-max)
                                                'coauthor-note item))
                      (end (next-single-property-change start 'coauthor-note nil (point-max))))
            (goto-char start)
            (let* ((num (get-text-property start 'coauthor-number))
                   (card (with-current-buffer doc (coauthor-margin--card item num))))
              (delete-region start end)
              (insert (propertize card 'read-only t 'rear-nonsticky t))
              (when (eq item note)
                (goto-char start)
                (when-let* ((win (get-buffer-window view)))
                  (set-window-point win start))))))
        (coauthor-margin--highlight note)
        (setq coauthor-margin--shown note)
        (set-buffer-modified-p nil)))))

(defun coauthor-margin-refresh ()
  "Update the presentation without replacing a live editable suffix."
  (coauthor-margin--log)
  (when-let* ((buffer (get-buffer (format "*Coauthor: %s*" (buffer-name)))))
    (let* ((place (prog1 coauthor-margin-place (setq coauthor-margin-place nil)))
           (page (and (coauthor-margin--page-p) t))
           (help (buffer-local-value 'coauthor-margin-help buffer))
           (text (concat (coauthor-margin--text help)
                         (when (and help (eq coauthor-margin-view 'note))
                           (concat (coauthor-margin--help) "\n"))
                         (when page
                           (emacs-harness-ui-prompt
                            (cond ((coauthor-margin-local-p) "Local note")
                                  ((eq coauthor-margin-view 'note) "Reply")
                                  (t "New note"))))))
           (current coauthor-notes-current)
           (key (and page (if (consp coauthor-margin-view) coauthor-margin-view
                            (plist-get current :id)))))
      (with-current-buffer buffer
        (setq coauthor-margin--shown current)
        (let* ((field coauthor-margin--field)
               (same (and field key (equal key coauthor-margin--editing)))
               (old (point))
               (row (get-text-property old 'coauthor-note))
               (offset (and row (- old (text-property-any
                                        (point-min) (point-max) 'coauthor-note row))))
               (typing (and same (>= old field) (- old field)))
               (prefix (propertize text 'read-only t 'front-sticky t 'rear-nonsticky t)))
          (unless (and (not place) (or same (not (or page field)))
                       (equal-including-properties
                        prefix (buffer-substring (point-min) (or field (point-max)))))
            (when coauthor-margin--shade
              (delete-overlay coauthor-margin--shade)
              (setq coauthor-margin--shade nil))
            (when same (emacs-harness-ui-input field))
            (unless same
              (coauthor-margin--stash)
              (setq buffer-undo-list nil))
            (let ((saved (assoc key coauthor-margin--drafts)))
              (emacs-harness-ui-output
               (lambda ()
                 (goto-char (point-min))
                 (if same
                     (let ((old-end (marker-position field)))
                       ;; Insert first so point/mark at the field boundary follow it.
                       (insert prefix)
                       (delete-region (point) (+ (point) (1- old-end))))
                   (erase-buffer)
                   (insert prefix)
                   (setq coauthor-margin--field (and page (point-marker))
                         coauthor-margin--editing key buffer-read-only (not page))
                   (emacs-harness-ui-input coauthor-margin--field)
                   (when page
                     (insert (or (cadr saved) (and (eq (car-safe key) 'edit) (nth 3 key)) ""))))))
              (let* ((target (and (not page) (if place current row)))
                     (start (and target (text-property-any (point-min) (point-max)
                                                           'coauthor-note target)))
                     (to (cond
                          ((and typing (eq place 'field)) (+ field typing))
                          ((and page (eq place 'field))
                           (if (and (not saved) (eq (car-safe key) 'edit)) (point-max)
                             (+ coauthor-margin--field (or (nth 2 saved) 0))))
                          (start (+ start (if place 0 (or offset 0))))
                          (place (point-min))
                          (typing (+ coauthor-margin--field typing))
                          (t old))))
                (goto-char (min to (point-max)))
                (coauthor-margin--highlight (and (not page) current))
                (when place
                  (dolist (win (get-buffer-window-list buffer nil t))
                    (set-window-point win (point))))))))))
    (force-mode-line-update t)))

(defun coauthor-margin-actions ()
  "Return applicable commands for the current note, list or draft."
  (let ((field (coauthor-margin-in-field-p))
        (row (get-text-property (point) 'coauthor-note)))
    (with-current-buffer coauthor-notes-doc
      (let ((note (if (eq coauthor-margin-view 'note) coauthor-notes-current row)))
        (append
         (when emacs-harness-job '(("Stop and clear queue" . coauthor-stop)))
         '(("Inspect context" . coauthor-inspect) ("Activity log" . coauthor-log) ("Toggle key reference" . coauthor-help))
         (when (eq coauthor-margin-view 'note) '(("Toggle history" . coauthor-history)))
         (when (and (not field) (eq coauthor-margin-view 'note)
                    (not emacs-harness-job)
                    (equal (caar (last (plist-get note :messages))) "You"))
           '(("Retry last message" . coauthor-retry)))
         (when field '(("Expand draft" . emacs-harness-ui-expand-draft)
                       ("Discard draft" . coauthor-discard)))
         (if field
             (if (coauthor-margin-local-p)
                 '(("Save locally" . coauthor-keep) ("Hide draft" . coauthor-back))
               '(("Keep locally" . coauthor-keep) ("Send" . coauthor-send)
               ("Hide draft" . coauthor-back)))
           (append
            (when note
              (append (when (plist-get note :edit)
                        '(("Accept change" . coauthor-accept)
                          ("Reject change" . coauthor-reject)))
                      '(("Reply" . coauthor-reply) ("Visit passage" . coauthor-visit)
                        ("Edit locally" . coauthor-edit-note) ("Delete thread" . coauthor-delete-note)
                        ("Resolve" . coauthor-done))))
            '(("New local note" . coauthor-local-note) ("Ask about passage" . coauthor-say) ("Back" . coauthor-back))))
         '(("Find note" . coauthor-find) ("Resume draft" . coauthor-resume)
           ("Proofread" . coauthor-proofread) ("Check sources" . coauthor-check-materials)
           ("Live conversations" . emacs-harness-views)))))))

(provide 'coauthor-margin)
;;; coauthor-margin.el ends here
