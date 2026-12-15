;;; harness-coauthor-margin.el --- The margin: a column beside the document -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; The margin is a column to the right of the document.  It shows one of
;; two things: the list of the notes, in the order of the text, or one
;; note in full, with a field under it to write in.  A note you are about
;; to write is shown the same way.  Its top line says what the co-author
;; is doing; its bottom line says what you can do now.

;;; Code:

(require 'harness-coauthor-notes)
(require 'harness-coauthor-text)

(require 'harness-coauthor-agent)
(require 'harness-ui)
(require 'harness-inspect)

(defcustom harness-coauthor-margin-width 60
  "How many columns the margin takes."
  :type 'natnum
  :group 'harness-coauthor)

(defvar harness-coauthor-margin-mode-map (make-sparse-keymap)
  "Keys of the margin; `harness-coauthor' fills it.")

(defvar-local harness-coauthor-margin-view nil
  "In a document: what its margin shows.
Nil is the list of the notes, `note' the note the margin is on, and a list
\(BEG END WHAT) a note you are about to write on the passage from BEG to
END, which is WHAT.  The local composer prefixes that list with
LOCAL.  An edit stores EDIT, the note ID, message index and original text.")

(defvar-local harness-coauthor-margin-expanded nil "Thread displaying older messages.")
(defvar-local harness-coauthor-margin-log-buffer nil "Activity viewer for this document.")

(defun harness-coauthor-margin-local-p ()
  "Return non-nil for a local-only composer in the document."
  (memq (car-safe harness-coauthor-margin-view) '(local edit)))

(defvar-local harness-coauthor-margin-place nil
  "In a document: where the cursor of its margin goes when it is next shown.
That is `top' or `field'; nil leaves the cursor and what you wrote alone.")

(defvar-local harness-coauthor-margin--field nil
  "In a margin: where the field you write in starts, if it shows one.")

(defvar-local harness-coauthor-margin--drafts nil "Unsent replies keyed by note ID or compose location.")
(defvar-local harness-coauthor-margin--editing nil "Key associated with the actual input field.")

(define-derived-mode harness-coauthor-margin-mode fundamental-mode "Coauthor"
  "The margin of a document."
  (visual-line-mode 1)
  (add-hook 'post-command-hook #'force-mode-line-update nil t)
  (setq-local harness-ui-sections
              '(("Write" harness-coauthor-reply harness-coauthor-local-note harness-coauthor-edit-note harness-coauthor-say
                 harness-coauthor-send harness-coauthor-keep harness-ui-expand-draft harness-coauthor-resume)
                ("Review" harness-coauthor-accept harness-coauthor-reject harness-coauthor-proofread harness-coauthor-check-materials
                 harness-coauthor-done harness-coauthor-delete-note)
                ("Navigate" harness-coauthor-find harness-coauthor-visit harness-coauthor-history harness-coauthor-back))
              harness-ui-actions #'harness-coauthor-margin-actions
              harness-ui-target
              (lambda ()
                (let ((row (get-text-property (point) 'harness-coauthor-note)))
                  (with-current-buffer harness-coauthor-notes-doc
                    (list (plist-get (or row harness-coauthor-notes-current) :id)
                          harness-coauthor-margin-view)))))
  (setq line-prefix " "
        wrap-prefix " "
        header-line-format '(:eval (harness-ui-trail (when (buffer-live-p harness-coauthor-notes-doc)
                                                            (buffer-name harness-coauthor-notes-doc))
                                                          (or (harness-coauthor-margin--status) "")))
        mode-line-format '(:eval (harness-ui-format (or (harness-coauthor-margin--keys) "")))))

(defun harness-coauthor-margin-buffer ()
  "Return the margin of this document."
  (let ((doc (current-buffer))
        (buffer (get-buffer-create (format "*Coauthor: %s*" (buffer-name)))))
    (with-current-buffer buffer
      (unless (eq harness-coauthor-notes-doc doc)
        (harness-coauthor-margin-mode)
        (setq harness-inspect-owner doc harness-coauthor-notes-doc doc
              display-line-numbers nil)))
    buffer))

(defun harness-coauthor-margin-show ()
  "Show the margin of this document.  Return its window."
  (prog1 (or (harness-ui-display (harness-coauthor-margin-buffer)
                                       :width harness-coauthor-margin-width :height 10)
             (user-error "No room for the margin"))
    (harness-coauthor-margin-refresh)))

(defun harness-coauthor-margin-in-field-p ()
  "Return non-nil when the cursor of this margin is in the field."
  (and harness-coauthor-margin--field (>= (point) harness-coauthor-margin--field)))

(defun harness-coauthor-margin-field ()
  "Return what is written in the field of this margin."
  (if harness-coauthor-margin--field
      (string-trim (buffer-substring-no-properties harness-coauthor-margin--field
                                                   (point-max)))
    ""))

;;;; Its top and bottom lines

(defun harness-coauthor-margin--status ()
  "Say what the co-author is doing for the document of this margin."
  (when (buffer-live-p harness-coauthor-notes-doc)
    (let ((field (harness-coauthor-margin-in-field-p)))
      (with-current-buffer harness-coauthor-notes-doc
        (cond (harness-coauthor-notes-loading " Loading notes…")
              (harness-coauthor-notes-error " Failed to load notes · re-enable to retry")
              ((stringp harness-coauthor-notes-unsaved) " Notes unsaved · M-x harness-coauthor-save-notes")
              (harness-job
               (format " %s stop · Working %ds%s" (if field "C-c C-x" "x")
                       (- (float-time) (harness-turn-start harness-job))
                       (if harness-queue (format " · %d queued" (length harness-queue)) "")))
              ((harness-coauthor-margin-local-p) " Local note · no agent")
              ((and harness-report (not (string-search "  Answered · " harness-report)))
               (concat " " (if field "C-c C-a" "L") " log · "
                       (if (string-search "  Failed · " harness-report)
                           "Request failed" (string-trim-left harness-report "[0-9: ]+"))))
              (t (if field " Coauthor · C-c C-a log" " Coauthor · L log · ? keys")))))))

(defun harness-coauthor-margin--key (key what)
  "Return KEY and WHAT it does, as shown in the bottom line."
  (concat (propertize key 'face 'help-key-binding) " " what))

(defun harness-coauthor-margin--here ()
  "Say what the main key does where the cursor of this document is."
  (let ((note (harness-coauthor-notes-at (point))))
    (cond ((use-region-p) "say about the selection, or keep a note")
          (note (format "open note %d"
                        (1+ (seq-position (harness-coauthor-notes-open) note #'eq))))
          ((= (point-min) (point-max)) "tell what the essay is about")
          ((save-excursion (forward-line 0) (looking-at-p "[ \t]*$"))
           "ask from this empty line")
          (t "say about this paragraph, or keep a note"))))

(defun harness-coauthor-margin--keys ()
  "Say what you can do now with the keys of this margin."
  (when (buffer-live-p harness-coauthor-notes-doc)
    (let ((selected (mode-line-window-selected-p))
          (in-field (harness-coauthor-margin-in-field-p)))
      (let ((width (max 1 (- (window-body-width) 3))))
        (with-current-buffer harness-coauthor-notes-doc
          (let ((note (and (eq harness-coauthor-margin-view 'note) harness-coauthor-notes-current)))
            (harness-ui-hints
             width (if in-field "C-c ?" "?")
             (mapcar
              (lambda (key) (harness-coauthor-margin--key (car key) (cdr key)))
            (cond
             ((not selected)
              `((,(substitute-command-keys "\\[harness-coauthor]")
                 . ,(harness-coauthor-margin--here))))
             ((and in-field (harness-coauthor-margin-local-p))
              '(("C-c C-c" . "save locally") ("C-c C-k" . "hide")))
             (in-field
              (append (and harness-job '(("C-c C-x" . "stop")))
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
             (harness-coauthor-margin-view '(("r" . "write") ("q" . "list")))
             (t '(("n/p" . "move") ("RET" . "open") ("c" . "local") ("e" . "edit") ("D" . "delete") ("q" . "text"))))))))))))

;;;; What it shows

(defun harness-coauthor-margin--one-line (text width)
  "Return TEXT as one line of at most WIDTH columns."
  (truncate-string-to-width
   (string-join (split-string text) " ") width nil nil "…"))

(defun harness-coauthor-margin--edit (note)
  "Return the line saying what edit NOTE suggests, or nil."
  (when-let* ((new (plist-get note :edit))
              (range (harness-coauthor-notes-range note))
              (old (buffer-substring-no-properties (car range) (cdr range))))
    (propertize
     (if (not (harness-coauthor-text-current-p note))
         "Passage changed · ask again"
       (if (< (+ (length old) (length new)) (- harness-coauthor-margin-width 12))
           (format "✎ %s → %s" old new)
         "✎ an edit is suggested in the text"))
     'face 'harness-coauthor-inserted)))

(defun harness-coauthor-margin-topic (note)
  "Return the current topic of NOTE or an attributed reply excerpt."
  (or (plist-get note :topic)
      (let ((last (car (last (plist-get note :messages)))))
        (when (and (equal (car last) "Coauthor") (not (plist-get note :kind)))
          (concat "Latest · " (harness-coauthor-margin--one-line (cdr last) 92))))))

(defun harness-coauthor-margin--card (note number)
  "Return NOTE, the one numbered NUMBER, as a card in the list."
  (let ((current (eq note harness-coauthor-notes-current))
        (last (car (last (plist-get note :messages))))
        (topic (harness-coauthor-margin-topic note))
        (edit (harness-coauthor-margin--edit note)))
    (propertize
     (string-join
      (delq nil
            (list (concat (if current "▸" " ")
                          (propertize (format "%2d " number) 'face 'harness-coauthor-number)
                          " "
                          (propertize (or topic (harness-coauthor-agent-title note))
                                      'face (if current 'harness-coauthor-passage 'bold))
                          (and (plist-get note :unresolved) " · unresolved")
                          (and (plist-get note :new) " · new"))
                  (and last (or (not topic) (equal (car last) "You"))
                       (concat "     "
                               (harness-coauthor-margin--one-line
                                (concat (car last) ": " (cdr last))
                                (- harness-coauthor-margin-width 8))))
                  (and edit (concat "     " edit))))
      "\n")
     'harness-coauthor-note note 'harness-coauthor-number number)))

(defun harness-coauthor-margin--list ()
  "Display open notes in document order."
  (let ((open (harness-coauthor-notes-open))
        (number 0))
    (concat
     "\n"
     (and (with-current-buffer (harness-coauthor-margin-buffer)
            (or harness-coauthor-margin--drafts
                (and harness-coauthor-margin--editing (not (string-empty-p (harness-coauthor-margin-field))))))
          "b resume draft\n")
     (cond
      (open (concat
             (propertize (format "Notes, in the order of the text: %d\n\n"
                                 (length open))
                         'face 'shadow)
             (mapconcat (lambda (note) (harness-coauthor-margin--card note (cl-incf number)))
                        open "\n\n")))
      ((= (point-min) (point-max))
       "The page is empty.\n\nTell me what the essay is about, and I will \
offer a few ways to tell it, then a skeleton to fill in.")
      (t "Nothing on the margin yet.\n\nSelect a passage, or stand in a \
paragraph or on an empty line, and say it to me — or keep a note of your own \
there."))
     (unless open "\n\n? actions · c local note")
     "\n")))

(defun harness-coauthor-margin--page (title passage messages edit)
  "Return a note in full: TITLE, PASSAGE, MESSAGES, EDIT and a word on the field."
  (concat
   "\n" (propertize title 'face 'bold) "\n\n"
   (and passage (not (string-blank-p passage))
        (not (string-prefix-p "---\n" passage))
        (concat (propertize (harness-coauthor-margin--one-line passage 96)
                            'face 'shadow 'line-prefix " ▎ " 'wrap-prefix " ▎ ")
                "\n\n"))
   (mapconcat (lambda (message)
                (concat (propertize (car message) 'face 'bold) "\n"
                        (cdr message) "\n\n"))
              messages "")
   (and edit (concat edit "\n\n"))
   (propertize "C-c C-c send   C-c C-n keep locally\n" 'face 'shadow)))

(defun harness-coauthor-margin--page-p ()
  "Return non-nil when one note fills the margin of this document."
  (if (eq harness-coauthor-margin-view 'note)
      (memq harness-coauthor-notes-current (harness-coauthor-notes-open))
    harness-coauthor-margin-view))

(defun harness-coauthor-margin--text ()
  "Return the read-only part of the current view."
  (let* ((open (harness-coauthor-notes-open))
         (note harness-coauthor-notes-current)
         (range (and note (harness-coauthor-notes-range note))))
    (cond
     ((not (harness-coauthor-margin--page-p)) (harness-coauthor-margin--list))
     ((harness-coauthor-margin-local-p)
      (concat (propertize (if (eq (car harness-coauthor-margin-view) 'edit)
                              "Edit your note" "New local note") 'face 'bold)
              "\n\nC-c C-c save   C-c C-k hide   C-c C-q discard\n\n"))
     ((eq harness-coauthor-margin-view 'note)
      (let* ((messages (plist-get note :messages))
             (stream (when (and (eq note (harness-context :note))
                                (not (string-empty-p harness-text)))
                       (harness-coauthor-agent-split harness-text)))
             (topic (or (car stream) (harness-coauthor-margin-topic note)))
             (hidden (if (eq note harness-coauthor-margin-expanded) 0
                       (max 0 (- (length messages) (if stream 1 2))))))
        (harness-coauthor-margin--page
         (concat (format "Note %d of %d · %s" (1+ (seq-position open note #'eq))
                         (length open) (or topic (harness-coauthor-agent-title note)))
                 (when (plist-get note :unresolved)
                   "\nSelect the original passage in the document · M-x harness-coauthor-reattach")
                 (cond ((> hidden 0) (format "\nh  %d earlier messages" hidden))
                       ((> (length messages) 2) "\nh  Hide earlier messages")
                       (t "")))
         (and range (/= (car range) (cdr range))
              (not (save-excursion (goto-char (car range)) (looking-at-p "---[ \t]*$")))
              (buffer-substring-no-properties (car range) (cdr range)))
         (append (nthcdr hidden messages)
                 (when (and stream (not (string-prefix-p "Topic:" (cdr stream))))
                   (list (cons "Coauthor · writing" (cdr stream)))))
         (harness-coauthor-margin--edit note))))
     (t (pcase-let ((`(,beg ,end ,what) harness-coauthor-margin-view))
          (harness-coauthor-margin--page
           (concat "New note · about " what)
           (and beg (buffer-substring-no-properties beg end)) nil nil))))))

(defun harness-coauthor-margin-close-log ()
  "Release this document's activity buffer."
  (when (buffer-live-p harness-coauthor-margin-log-buffer)
    (kill-buffer harness-coauthor-margin-log-buffer))
  (setq harness-coauthor-margin-log-buffer nil))

(defun harness-coauthor-margin--log ()
  "Refresh an existing activity viewer without selecting it."
  (when (buffer-live-p harness-coauthor-margin-log-buffer)
    (let ((text (concat "Model · " (or harness-coauthor-model "agent default") "\n\n"
                        (when harness-job
                          (concat (harness-status) "\n"
                                  (mapconcat (lambda (turn)
                                               (concat "Queued · " (harness-turn-what turn) "\n"))
                                             harness-queue "") "\n"))
                        (or (and harness-activity
                                 (string-join harness-activity "\n"))
                            "No activity yet."))))
      (with-current-buffer harness-coauthor-margin-log-buffer
        (unless (equal text (buffer-string))
          (let ((inhibit-read-only t) (pos (point)))
            (erase-buffer)
            (insert text)
            (goto-char (min pos (point-max)))
            (set-buffer-modified-p nil)))))))

(defun harness-coauthor-log ()
  "Open recent activity in a separate read-only buffer."
  (interactive)
  (let ((log (with-current-buffer (harness-coauthor-notes-doc)
               (unless (buffer-live-p harness-coauthor-margin-log-buffer)
                 (setq harness-coauthor-margin-log-buffer
                       (generate-new-buffer (format "*Coauthor log: %s*" (buffer-name))))
                 (with-current-buffer harness-coauthor-margin-log-buffer
                   (special-mode)
                   (visual-line-mode 1)
                   (setq header-line-format " Coauthor activity · newest first · q return")))
               (harness-coauthor-margin--log)
               harness-coauthor-margin-log-buffer)))
    (pop-to-buffer log)))

(defun harness-coauthor-margin-sent ()
  "Forget the submitted draft in this document's margin."
  (with-current-buffer (harness-coauthor-margin-buffer)
    (setq harness-coauthor-margin--drafts (assoc-delete-all harness-coauthor-margin--editing
                                                    harness-coauthor-margin--drafts)
          harness-coauthor-margin--editing nil)))

(defun harness-coauthor-margin--stash ()
  "Remember a draft before changing pages."
  (when (and harness-coauthor-margin--editing harness-coauthor-margin--field)
    (setq harness-coauthor-margin--drafts (assoc-delete-all harness-coauthor-margin--editing
                                                    harness-coauthor-margin--drafts))
    (when (or (eq (car-safe harness-coauthor-margin--editing) 'edit)
              (< harness-coauthor-margin--field (point-max)))
      (push (list harness-coauthor-margin--editing
                  (buffer-substring-no-properties harness-coauthor-margin--field (point-max))
                  (max 0 (- (point) harness-coauthor-margin--field)))
            harness-coauthor-margin--drafts))))

(defvar-local harness-coauthor-margin--shown nil "Note highlighted in the rendered list.")

(defvar-local harness-coauthor-margin--selection nil "Overlay covering the selected card.")

(defun harness-coauthor-margin--highlight (note)
  "Highlight the whole card of NOTE in a list."
  (when harness-coauthor-margin--selection (delete-overlay harness-coauthor-margin--selection))
  (when-let* ((note)
              (start (text-property-any (point-min) (point-max) 'harness-coauthor-note note)))
    (setq harness-coauthor-margin--selection
          (make-overlay start (next-single-property-change start 'harness-coauthor-note nil (point-max))))
    (overlay-put harness-coauthor-margin--selection 'face 'highlight)))

(defun harness-coauthor-margin-move (note)
  "Select NOTE in the list, updating just the two affected cards."
  (let* ((doc (current-buffer))
         (view (harness-coauthor-margin-buffer))
         (previous (buffer-local-value 'harness-coauthor-margin--shown view)))
    (setq harness-coauthor-notes-current note)
    (harness-coauthor-text-focus note)
    (harness-coauthor-text-show note)
    (with-current-buffer view
      (let ((inhibit-read-only t) (buffer-undo-list t))
        (dolist (item (delq nil (list previous note)))
          (when-let* ((start (text-property-any (point-min) (point-max)
                                                'harness-coauthor-note item))
                      (end (next-single-property-change start 'harness-coauthor-note nil (point-max))))
            (goto-char start)
            (let* ((num (get-text-property start 'harness-coauthor-number))
                   (card (with-current-buffer doc (harness-coauthor-margin--card item num))))
              (delete-region start end)
              (insert (propertize card 'read-only t 'rear-nonsticky t))
              (when (eq item note)
                (goto-char start)
                (when-let* ((win (get-buffer-window view)))
                  (set-window-point win start))))))
        (harness-coauthor-margin--highlight note)
        (setq harness-coauthor-margin--shown note)
        (set-buffer-modified-p nil)))))

(defun harness-coauthor-margin-refresh ()
  "Update the presentation without replacing a live editable suffix."
  (harness-coauthor-margin--log)
  (when-let* ((buffer (get-buffer (format "*Coauthor: %s*" (buffer-name)))))
    (let* ((place (prog1 harness-coauthor-margin-place (setq harness-coauthor-margin-place nil)))
           (page (and (harness-coauthor-margin--page-p) t))
           (text (concat (harness-coauthor-margin--text)
                         (when page
                           (harness-ui-prompt
                            (cond ((harness-coauthor-margin-local-p) "Local note")
                                  ((eq harness-coauthor-margin-view 'note) "Reply")
                                  (t "New note"))))))
           (current harness-coauthor-notes-current)
           (key (and page (if (consp harness-coauthor-margin-view) harness-coauthor-margin-view
                            (plist-get current :id)))))
      (with-current-buffer buffer
        (setq harness-coauthor-margin--shown current)
        (let* ((field harness-coauthor-margin--field)
               (same (and field key (equal key harness-coauthor-margin--editing)))
               (old (point))
               (row (get-text-property old 'harness-coauthor-note))
               (offset (and row (- old (text-property-any
                                        (point-min) (point-max) 'harness-coauthor-note row))))
               (typing (and same (>= old field) (- old field)))
               (prefix (propertize text 'read-only t 'front-sticky t 'rear-nonsticky t)))
          (unless (and (not place) (or same (not (or page field)))
                       (equal-including-properties
                        prefix (buffer-substring (point-min) (or field (point-max)))))
            (when same (harness-ui-input field))
            (unless same
              (harness-coauthor-margin--stash)
              (setq buffer-undo-list nil))
            (let ((saved (assoc key harness-coauthor-margin--drafts)))
              (harness-ui-output
               (lambda ()
                 (goto-char (point-min))
                 (if same
                     (let ((old-end (marker-position field)))
                       ;; Insert first so point/mark at the field boundary follow it.
                       (insert prefix)
                       (delete-region (point) (+ (point) (1- old-end))))
                   (erase-buffer)
                   (insert prefix)
                   (setq harness-coauthor-margin--field (and page (point-marker))
                         harness-coauthor-margin--editing key buffer-read-only (not page))
                   (harness-ui-input harness-coauthor-margin--field)
                   (when page
                     (insert (or (cadr saved) (and (eq (car-safe key) 'edit) (nth 3 key)) ""))))))
              (let* ((target (and (not page) (if place current row)))
                     (start (and target (text-property-any (point-min) (point-max)
                                                           'harness-coauthor-note target)))
                     (to (cond
                          ((and typing (eq place 'field)) (+ field typing))
                          ((and page (eq place 'field))
                           (if (and (not saved) (eq (car-safe key) 'edit)) (point-max)
                             (+ harness-coauthor-margin--field (or (nth 2 saved) 0))))
                          (start (+ start (if place 0 (or offset 0))))
                          (place (point-min))
                          (typing (+ harness-coauthor-margin--field typing))
                          (t old))))
                (goto-char (min to (point-max)))
                (harness-coauthor-margin--highlight (and (not page) current))
                (when place
                  (dolist (win (get-buffer-window-list buffer nil t))
                    (set-window-point win (point))))))))))
    (force-mode-line-update t)))

(defun harness-coauthor-margin-actions ()
  "Return applicable commands for the current note, list or draft."
  (let ((field (harness-coauthor-margin-in-field-p))
        (row (get-text-property (point) 'harness-coauthor-note)))
    (with-current-buffer harness-coauthor-notes-doc
      (let ((note (if (eq harness-coauthor-margin-view 'note) harness-coauthor-notes-current row)))
        (append
         (when harness-job '(("Stop and clear queue" . harness-coauthor-stop)))
         '(("Inspect context" . harness-coauthor-inspect) ("Activity log" . harness-coauthor-log))
         (when (eq harness-coauthor-margin-view 'note) '(("Toggle history" . harness-coauthor-history)))
         (when (and (not field) (eq harness-coauthor-margin-view 'note)
                    (not harness-job)
                    (equal (caar (last (plist-get note :messages))) "You"))
           '(("Retry last message" . harness-coauthor-retry)))
         (when field '(("Expand draft" . harness-ui-expand-draft)
                       ("Discard draft" . harness-coauthor-discard)))
         (if field
             (if (harness-coauthor-margin-local-p)
                 '(("Save locally" . harness-coauthor-keep) ("Hide draft" . harness-coauthor-back))
               '(("Keep locally" . harness-coauthor-keep) ("Send" . harness-coauthor-send)
               ("Hide draft" . harness-coauthor-back)))
           (append
            (when note
              (append (when (plist-get note :edit)
                        '(("Accept change" . harness-coauthor-accept)
                          ("Reject change" . harness-coauthor-reject)))
                      '(("Reply" . harness-coauthor-reply) ("Visit passage" . harness-coauthor-visit)
                        ("Edit locally" . harness-coauthor-edit-note) ("Delete thread" . harness-coauthor-delete-note)
                        ("Resolve" . harness-coauthor-done))))
            '(("New local note" . harness-coauthor-local-note) ("Ask about passage" . harness-coauthor-say) ("Back" . harness-coauthor-back))))
         '(("Find note" . harness-coauthor-find) ("Resume draft" . harness-coauthor-resume)
           ("Proofread" . harness-coauthor-proofread) ("Accept fixes" . harness-coauthor-accept-fixes)
           ("Check sources" . harness-coauthor-check-materials) ("Add materials" . harness-coauthor-add-materials)
           ("Live conversations" . harness-views)))))))

(provide 'harness-coauthor-margin)
;;; harness-coauthor-margin.el ends here
