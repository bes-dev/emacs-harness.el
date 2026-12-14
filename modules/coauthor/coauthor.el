;;; coauthor.el --- An AI co-author on request -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: Apache-2.0

;; Author: Sergei Belousov
;; Version: 0.5.0
;; Package-Requires: ((emacs "30.1") (emacs-harness "0.2.0"))
;; Keywords: text, tools
;; URL: https://github.com/bes-dev/emacs-harness.el/tree/main/modules/coauthor

;;; Commentary:

;; Ask an experienced co-author for help with an essay.
;; The thoughts and the wording are yours; it shows the way.  It works
;; through an ACP agent (`elmee --acp' or compatible).
;;
;; One key takes you to it: bind `coauthor', say to C-c d.  What it does
;; depends on where your cursor is, and the margin, a column beside the
;; text, always says which:
;;
;;   on an empty page    tell what the essay is about; the co-author offers
;;                       ways to tell it, then a skeleton
;;   on a selection, in a paragraph, on an empty line
;;                       write about that place — to the co-author
;;                       (C-c C-c) or as a note of your own (C-c C-n)
;;   on a note           open it: reply, accept or reject its edit
;;
;; The margin lists the notes; RET opens one, q goes a step back.  The
;; co-author answers in the note and suggests text as a tracked change in
;; the document.  P proofreads and w checks materials once on request.

;;; Code:

(require 'coauthor-agent)
(require 'coauthor-notes)
(require 'coauthor-text)
(require 'coauthor-margin)
(require 'emacs-harness-inspect)
(require 'emacs-harness-review)

(defvar-local coauthor--origin nil "Window, point and start before margin navigation.")

(defun coauthor--remember ()
  "Record the source before entering its margin."
  (when (eq (current-buffer) (window-buffer (selected-window)))
    (setq coauthor--origin
          (list (selected-window) (point-marker) (copy-marker (window-start))))))

(defmacro coauthor--in-doc (&rest body)
  "Run BODY in the document, wherever the command was called from."
  (declare (indent 0))
  `(let ((from-list (and coauthor-notes-doc
                         (not (buffer-local-value 'coauthor-margin-view coauthor-notes-doc))))
         (row-at-point (and coauthor-notes-doc
                            (get-text-property (point) 'coauthor-note))))
     (with-current-buffer (coauthor-notes-doc)
       (coauthor-notes-check)
       (when from-list
         (setq coauthor-notes-current row-at-point))
       ;; Its cursor is where its window shows it.
       (when-let* ((win (get-buffer-window (current-buffer))))
         (goto-char (window-point win)))
       ,@body)))

(defun coauthor--show (view place &optional note persist)
  "Make the margin show VIEW with its cursor at PLACE; put it on NOTE if given.
PERSIST saves the decision to disk."
  (when note
    (when (plist-get note :new) (setq persist t))
    (setq coauthor-notes-current note)
    (plist-put note :new nil)
    (coauthor-text-show note))
  (setq coauthor-margin-view view
        coauthor-margin-place place)
  (if persist (coauthor-notes-changed)
    (coauthor--redraw)))

(defun coauthor--note ()
  "Return the note the margin is on, or signal that there is none."
  (or (car (memq coauthor-notes-current (coauthor-notes-open)))
      (user-error "No note here")))

(defun coauthor--to-text ()
  "Go to the window of this document."
  (let ((win (car coauthor--origin)))
    (if (and (window-live-p win) (eq (window-buffer win) (current-buffer)))
        (progn
          (select-window win)
          (goto-char (cadr coauthor--origin))
          (set-window-start win (nth 2 coauthor--origin) t))
      (pop-to-buffer (current-buffer)))
    (setq coauthor--origin nil)))

;;;; Writing

(defun coauthor--place ()
  "Return (BEG END WHAT) for where the cursor of this document is.
BEG is nil when the page is empty."
  (cond ((use-region-p) (list (region-beginning) (region-end) "the selection"))
        ((= (point-min) (point-max)) (list nil nil "your essay"))
        ((save-excursion (forward-line 0) (looking-at-p "[ \t]*$"))
         (list (point) (point) (format "the empty line %d" (line-number-at-pos))))
        (t (let ((range (coauthor--paragraph (point))))
             (list (car range) (cdr range) "this paragraph")))))

(defun coauthor-say (&optional local)
  "Write about the current passage.  With LOCAL, only allow local saving."
  (interactive)
  (coauthor--in-doc
   (coauthor--remember)
   (pcase-let ((`(,beg ,end ,what) (coauthor--place)))
     (deactivate-mark)
     (let ((place (list (and beg (copy-marker beg)) (and end (copy-marker end t)) what)))
       (coauthor--show (if local (cons 'local place) place) 'field))
     (select-window (coauthor-margin-show)))))

(defun coauthor-local-note ()
  "Create a local note without contacting the agent."
  (interactive)
  (if coauthor-notes-doc (coauthor-say t) (coauthor '(16))))

(defun coauthor--idle-note (note)
  "Refuse to change NOTE while it has a pending agent turn."
  (when (seq-some (lambda (turn)
                    (and turn (eq note (plist-get (emacs-harness-turn-context turn) :note))))
                  (cons emacs-harness-job emacs-harness-queue))
    (user-error "Wait for this reply or stop the request first")))

(defun coauthor-edit-note (&optional choose)
  "Edit your latest message locally.  With CHOOSE, pick an earlier one."
  (interactive "P")
  (coauthor--in-doc
   (when (consp coauthor-margin-view) (user-error "Open a note first"))
   (let* ((note (coauthor--note))
          (items (cl-loop for (who . text) in (plist-get note :messages)
                          for i from 0 when (equal who "You")
                          collect (cons (format "%d  %s" (1+ i)
                                                 (coauthor-margin--one-line text 72)) i)))
          (index (if (and choose items)
                     (cdr (assoc (completing-read "Edit your message: " items nil t) items))
                   (cdar (last items))))
          (original (and index (cdr (nth index (plist-get note :messages))))))
     (coauthor--idle-note note)
     (coauthor--show (list 'edit (plist-get note :id) index original) 'field note))))

(defun coauthor--save-local (text view)
  "Save TEXT from local composer VIEW without an agent request."
  (pcase view
    (`(local ,beg ,end ,_)
     (coauthor-margin-sent)
     (coauthor--show nil 'top (coauthor-notes-add beg end "You" text) t))
    (`(edit ,id ,index ,original)
     (let* ((note (seq-find (lambda (n) (equal id (plist-get n :id))) (coauthor-notes-open)))
            (msg (and index (nth index (plist-get note :messages)))))
       (unless note (user-error "The note is no longer available"))
       (coauthor--idle-note note)
       (if index
           (progn
             (unless (equal msg (cons "You" original)) (user-error "Message changed"))
             (setcdr msg text))
         (coauthor-agent--say note "You" text))
       (coauthor-margin-sent)
       (coauthor--show 'note 'top note t)))))

(defun coauthor-delete-note ()
  "Delete the selected local thread and its drafts after confirmation."
  (interactive)
  (coauthor--in-doc
   (when (consp coauthor-margin-view) (user-error "Open a note first"))
   (let* ((note (coauthor--note))
          (id (plist-get note :id))
          (open (coauthor-notes-open))
          (i (seq-position open note #'eq))
          (next (or (nth (1+ i) open) (and (> i 0) (nth (1- i) open)))))
     (coauthor--idle-note note)
     (when (yes-or-no-p (format "Delete note %d, its replies and unsent drafts? " (1+ i)))
       (coauthor--idle-note note)
       (with-current-buffer (coauthor-margin-buffer)
         (when (equal id coauthor-margin--editing) (coauthor-margin-sent))
         (setq coauthor-margin--drafts
               (seq-remove (lambda (entry)
                             (let ((key (car entry)))
                               (or (equal id key)
                                   (and (eq (car-safe key) 'edit) (equal id (cadr key))))))
                           coauthor-margin--drafts)))
       (when (eq note coauthor-margin-expanded) (setq coauthor-margin-expanded nil))
       (coauthor-notes-anchor note nil nil)
       (setq coauthor-notes (delq note coauthor-notes)
             coauthor-notes-current nil)
       (coauthor--show nil 'top next t)))))

(defun coauthor-history ()
  "Toggle earlier exchanges of the current thread."
  (interactive)
  (coauthor--in-doc
   (unless (eq coauthor-margin-view 'note) (user-error "Open a note first"))
   (let ((note (coauthor--note)))
     (setq coauthor-margin-expanded (unless (eq note coauthor-margin-expanded) note))
     (coauthor--show 'note 'top note))))

(defun coauthor-reply ()
  "Go to the field under the note the margin is on, to write in it."
  (interactive)
  (coauthor--in-doc
   (coauthor--show (if (consp coauthor-margin-view) coauthor-margin-view 'note)
                   'field
                   (and (not (consp coauthor-margin-view)) (coauthor--note)))))

(defun coauthor-toggle-field ()
  "Toggle between the reply and the note without discarding input."
  (interactive)
  (if (coauthor-margin-in-field-p)
      (goto-char (point-min))
    (if coauthor-margin--field
        (goto-char (point-max))
      (coauthor-open))))

(defun coauthor--write (text ask)
  "Put TEXT on the margin as yours; if ASK, have the co-author answer it."
  (when (string-empty-p text) (user-error "Nothing written"))
  (coauthor--in-doc
    (when (and ask (eq coauthor-margin-view 'note) (plist-get (coauthor--note) :unresolved))
      (user-error "Resolve the passage with M-x coauthor-reattach first"))
    (if (coauthor-margin-local-p)
        (coauthor--save-local text coauthor-margin-view)
      (coauthor-margin-sent)
      (pcase coauthor-margin-view
        (`(,beg ,end ,_)
         (let ((note (coauthor-notes-add beg end "You" text)))
           (cond (ask (coauthor-agent-discuss note text)
                      (coauthor--show 'note 'field note t))
                 ;; A note of your own asks nobody: you go on writing.
                 (t (coauthor--show nil 'top note t)
                    (coauthor--to-text)))))
        (_ (let ((note (coauthor--note)))
             (coauthor-agent--say note "You" text)
             (when ask (coauthor-agent-discuss note text))
             (coauthor--show 'note 'field note t)))))))

(defun coauthor-send ()
  "Submit the field or save locally in a local composer."
  (interactive)
  (coauthor--write (coauthor-margin-field) t))

(defun coauthor-retry ()
  "Ask again about the last unanswered message in the open note.
Confirm before sharing the saved text and current passage.  Keep the
local thread and any unsent input intact."
  (interactive)
  (coauthor--in-doc
   (unless (eq coauthor-margin-view 'note) (user-error "Open a note first"))
   (when (or emacs-harness-job emacs-harness-queue) (user-error "Wait for the current request"))
   (let* ((note (coauthor--note))
          (last (car (last (plist-get note :messages))))
          (text (cdr last)))
     (unless (and (equal (car last) "You") (stringp text))
       (user-error "No unanswered message"))
     (when (yes-or-no-p (format "Send “%s” and the current passage to the agent? "
                                (coauthor-margin--one-line text 60)))
       (unless (and (eq note (coauthor--note))
                    (eq last (car (last (plist-get note :messages))))
                    (equal text (cdr last)) (not emacs-harness-job))
         (user-error "The note changed.  Check it and try again"))
       (coauthor-agent-discuss note text)))))

(defun coauthor-discard ()
  "Discard this unsent draft and return to the list."
  (interactive)
  (unless coauthor-margin--field (user-error "No draft here"))
  (when (or (string-empty-p (coauthor-margin-field))
            (yes-or-no-p "Discard unsaved input? "))
    (coauthor--in-doc
     (coauthor-margin-sent)
     (coauthor--show nil 'top))))

(defun coauthor-keep ()
  "Keep what you wrote in the field as a note of your own."
  (interactive)
  (coauthor--write (coauthor-margin-field) nil))

(defun coauthor-pick ()
  "Pick the way the co-author numbered with the digit you pressed."
  (interactive)
  (coauthor--in-doc
   (unless (eq coauthor-margin-view 'note) (user-error "Open a note first"))
   (let ((last (car (last (plist-get (coauthor--note) :messages)))))
     (unless (and (equal (car last) "Coauthor")
                  (string-match-p (format "^%c[.)] " last-command-event) (cdr last)))
       (user-error "No such choice in the last reply")))
   (coauthor--write (string last-command-event) t)))

;;;; Going through the notes

(defun coauthor-resume ()
  "Resume the last unsent note or reply in this margin."
  (interactive)
  (let ((key (caar coauthor-margin--drafts)))
    (unless key (user-error "No hidden draft"))
    (coauthor--in-doc
     (if (consp key)
         (if (eq (car key) 'edit)
             (let ((note (seq-find (lambda (item) (equal (plist-get item :id) (cadr key)))
                                   (coauthor-notes-open))))
               (unless note (user-error "Note no longer available"))
               (coauthor--show key 'field note))
           (coauthor--show key 'field))
       (let ((note (seq-find (lambda (item) (equal (plist-get item :id) key))
                             coauthor-notes)))
         (unless note (user-error "Note no longer available"))
         (plist-put note :done nil)
         (coauthor--show 'note 'field note t))))))

(defun coauthor-find ()
  "Jump to a note by its passage or messages."
  (interactive)
  (let* ((doc (coauthor-notes-doc))
         (items
          (with-current-buffer doc
            (cl-loop for note in (coauthor-notes-open) for n from 1
                     collect (cons (format "%d  %s  %s" n (or (plist-get note :topic) (coauthor-agent-title note))
                                           (mapconcat (lambda (msg) (cdr msg))
                                                      (plist-get note :messages) " "))
                                   note)))))
    (unless items (user-error "No open notes"))
    (when-let* ((note (cdr (assoc (completing-read "Note: " items nil t) items))))
      (with-current-buffer doc
        (coauthor--remember)
        (coauthor--show 'note 'top note)
        (select-window (coauthor-margin-show))))))

(defun coauthor-reattach ()
  "Bind an unresolved note to the selected document passage or insertion point."
  (interactive)
  (when coauthor-notes-doc (user-error "Select the passage in the document first"))
  (coauthor-notes-check)
  (let* ((items (cl-loop for note in (coauthor-notes-open) for n from 1
                         when (plist-get note :unresolved)
                         collect (cons (format "%d  %s  %s" n (coauthor-agent-title note)
                                               (or (plist-get note :topic)
                                                   (cdar (plist-get note :messages)) "")) note)))
         (note (cond ((not items) (user-error "No unresolved notes"))
                     ((not (cdr items)) (cdar items))
                     (t (cdr (assoc (completing-read "Reattach: " items nil t) items)))))
         (quote (plist-get (plist-get note :unresolved) :quote))
         (beg (if (use-region-p) (region-beginning) (point)))
         (end (if (use-region-p) (region-end) (point))))
    (coauthor--idle-note note)
    (unless (equal quote (buffer-substring-no-properties beg end))
      (user-error "Select the exact original quote"))
    (when (yes-or-no-p (format "Reattach %s at line %d? " (coauthor-agent-title note)
                               (line-number-at-pos beg)))
      (unless (and (memq note (coauthor-notes-open)) (plist-get note :unresolved)
                   (equal quote (buffer-substring-no-properties beg end)))
        (user-error "Passage or note changed.  Select the text again"))
      (coauthor-notes-anchor note beg end)
      (deactivate-mark)
      (coauthor--show 'note 'top note t))))

(defun coauthor-visit ()
  "Visit the selected passage in its document."
  (interactive)
  (coauthor--in-doc
   (let ((range (coauthor-notes-range (coauthor--note))))
     (unless range (user-error "This note concerns the whole draft"))
     (coauthor--to-text)
     (push-mark)
     (goto-char (car range)))))


(defun coauthor-next (&optional count)
  "Go COUNT notes on."
  (interactive "p")
  (setq count (or count 1))
  (let ((near (when (and coauthor-notes-doc
                         (not (buffer-local-value 'coauthor-margin-view coauthor-notes-doc))
                         (not (get-text-property (point) 'coauthor-note)))
                (if (> count 0)
                    (text-property-not-all (point) (point-max) 'coauthor-note nil)
                  (let ((pos (if (and (> (point) (point-min))
                                      (get-text-property (1- (point)) 'coauthor-note))
                                 (point)
                               (previous-single-property-change (point) 'coauthor-note))))
                    (when (and pos (> pos (point-min))) (1- pos)))))))
    (let ((neighbor (and near (get-text-property near 'coauthor-note))))
      (coauthor--in-doc
       (let* ((open (coauthor-notes-open))
              (index (seq-position open (or neighbor coauthor-notes-current) #'eq))
              (step (if neighbor (- count (cl-signum count)) count)))
         (unless open (user-error "Nothing on the margin"))
         (let ((target (nth (if index (max 0 (min (+ index step) (1- (length open))))
                              (if (< count 0) 0 (1- (length open)))) open)))
           (if coauthor-margin-view
               (coauthor--show (and (eq coauthor-margin-view 'note) 'note) 'top target)
             (coauthor-margin-move target))))))))

(defun coauthor-previous (&optional count)
  "Go COUNT notes back."
  (interactive "p")
  (coauthor-next (- (or count 1))))

(defun coauthor-open ()
  "Open the note the cursor of the margin is on."
  (interactive)
  (let ((note (get-text-property (point) 'coauthor-note)))
    (coauthor--in-doc (coauthor--show 'note 'top (or note (coauthor--note))))))

(defun coauthor-back ()
  "Go a step back: from a note to the list, from the list to the text."
  (interactive)
  (coauthor--in-doc
   (if coauthor-margin-view
       (coauthor--show nil 'top)
     (let ((win (get-buffer-window (coauthor-margin-buffer))))
       (when win (quit-window nil win)))
     (coauthor--to-text))))

(defun coauthor--finish (note)
  "Mark NOTE done and put the list on the one after it."
  (let* ((open (coauthor-notes-open))
         (index (seq-position open note #'eq)))
    (plist-put note :done t)
    (setq coauthor-notes-current nil)
    (coauthor--show nil 'top (or (nth (1+ index) open)
                                 (and (> index 0) (nth (1- index) open))) t)))

(defun coauthor-accept ()
  "Make the edit the note suggests."
  (interactive)
  (coauthor--in-doc
   (let ((note (coauthor--note)))
     (unless (plist-get note :edit) (user-error "This note suggests no edit"))
     (coauthor-text-apply note)
     (if (cdr (plist-get note :messages))
         (coauthor-notes-changed)
       (coauthor--finish note)))))

(defun coauthor-reject ()
  "Drop the edit the note suggests."
  (interactive)
  (coauthor--in-doc
   (let ((note (coauthor--note)))
     (unless (plist-get note :edit) (user-error "This note suggests no edit"))
     (plist-put note :edit nil)
     (if (cdr (plist-get note :messages))
         (coauthor-notes-changed)
       (coauthor--finish note)))))

(defun coauthor-done ()
  "Take the note off the margin."
  (interactive)
  (coauthor--in-doc (coauthor--finish (coauthor--note))))

(defun coauthor-accept-fixes ()
  "Make all the fixes proofreading suggested."
  (interactive)
  (coauthor--in-doc
   (let ((skipped 0) (applied 0))
     (dolist (note (reverse (coauthor-notes-open)))
       (when (and (equal (plist-get note :kind) "fix") (plist-get note :edit))
         (if (coauthor-text-current-p note)
             (progn
               (coauthor-text-apply note)
               (plist-put note :done t)
               (cl-incf applied))
           (cl-incf skipped))))
     (emacs-harness-tell "Applied %d · %d stale" applied skipped))
   (setq coauthor-notes-current nil)
   (coauthor--show nil 'top (car (coauthor-notes-open)) t)))

;;;; Asking for work

(defun coauthor-proofread ()
  "Proofread the selection, or the whole draft."
  (interactive)
  (coauthor--in-doc
   (let ((range (coauthor--selection)))
     (coauthor-agent-proofread (or (car range) (point-min))
                               (or (cdr range) (point-max))
                               (if range "selection" "draft")))))

(defun coauthor--selection ()
  "Return the active region or the selection captured by the composer."
  (cond ((use-region-p) (cons (region-beginning) (region-end)))
        ((and (consp coauthor-margin-view)
              (equal (nth 2 coauthor-margin-view) "the selection"))
         (cons (car coauthor-margin-view) (cadr coauthor-margin-view)))))

(defun coauthor-check-materials ()
  "Check the materials once for the selection or paragraph."
  (interactive)
  (coauthor--in-doc
   (let* ((selection (coauthor--selection))
          (range (or selection (coauthor--paragraph (point)))))
     (when (string-blank-p (buffer-substring-no-properties (car range) (cdr range)))
       (user-error "Select a passage or move into a paragraph"))
     (coauthor-agent-check (car range) (cdr range)))))

(defun coauthor-add-materials (directory)
  "Let the co-author read DIRECTORY too."
  (interactive "DMaterials in: ")
  (coauthor--in-doc
   (setq coauthor-notes-meta
         (plist-put coauthor-notes-meta :materials
                    (cons (expand-file-name directory)
                          (plist-get coauthor-notes-meta :materials))))
   (coauthor-notes-changed)))

(defun coauthor-new-session ()
  "Leave the current conversation and start fresh on the next request."
  (interactive)
  (coauthor--in-doc
   (when emacs-harness-job (user-error "Stop the active request first"))
   (emacs-harness-reset)
   (setq coauthor-notes-meta (plist-put coauthor-notes-meta :session nil))
   (emacs-harness-tell "Next request starts a new conversation")
   (coauthor-notes-changed)))

(defun coauthor-save-notes ()
  "Retry saving the current document's notes."
  (interactive)
  (coauthor--in-doc (coauthor-notes-changed)))

(defun coauthor-stop ()
  "Stop the co-author."
  (interactive)
  (coauthor--in-doc (emacs-harness-stop)))

(defun coauthor--paragraph (pos)
  "Return (BEG . END) of the paragraph at POS."
  (save-excursion
    (goto-char pos)
    (cons (progn (skip-chars-backward "^\n")
                 (while (and (not (bobp))
                             (save-excursion (forward-line -1)
                                             (not (looking-at-p "[ \t]*$"))))
                   (forward-line -1))
                 (point))
          (progn (goto-char pos)
                 (while (and (progn (end-of-line) (not (eobp)))
                             (save-excursion (forward-line 1)
                                             (not (looking-at-p "[ \t]*$"))))
                   (forward-line 1))
                 (point)))))

;;;; The mode and the key

(defun coauthor--inspect-items ()
  "Describe discussion scope without invoking the agent."
  (let* ((note (and (eq coauthor-margin-view 'note) coauthor-notes-current))
         (range (cond (note (coauthor-notes-range note))
                      ((and (consp coauthor-margin-view) (markerp (car coauthor-margin-view)))
                       (cons (car coauthor-margin-view) (cadr coauthor-margin-view)))))
         (snapshot (emacs-harness-context :draft))
         (margin (get-buffer (format "*Coauthor: %s*" (buffer-name)))))
    (append
     (when (and margin (buffer-local-value 'coauthor-margin--field margin))
       (list (emacs-harness-context-item
              :id 'input :scope (if (coauthor-margin-local-p) "Local" "Draft")
              :name "Unsent annotation"
              :chars (with-current-buffer margin (- (point-max) coauthor-margin--field))
              :preview (lambda () (with-current-buffer margin (coauthor-margin-field))))))
     (when range
       (list (emacs-harness-context-item
              :id 'passage :scope "Discussion" :name "Selected passage"
              :chars (- (cdr range) (car range))
              :preview (lambda () (buffer-substring-no-properties (car range) (cdr range))))))
     (list
      (emacs-harness-context-item
       :id 'draft :scope "On request" :name (if snapshot "Draft at send time" "Accessible draft")
       :chars (if snapshot (length snapshot) (- (point-max) (point-min)))
       :preview (or snapshot (lambda () (buffer-substring-no-properties (point-min) (point-max)))))
      (emacs-harness-context-item
       :id 'sources :scope (if coauthor-agent-allow-materials "On request" "Disabled")
       :name "Material lookup"
       :preview (if coauthor-agent-allow-materials
                    (string-join (cons default-directory (plist-get coauthor-notes-meta :materials)) "\n")
                  "This document disallows material lookup."))
      (emacs-harness-context-item
       :id 'local :scope "Local" :name "Personal notes"
       :preview "Local annotations are not included in the draft snapshot.")))))

(defun coauthor-inspect ()
  "Inspect the current discussion's context locally."
  (interactive)
  (with-current-buffer (coauthor-notes-doc) (emacs-harness-inspect-context)))

(defun coauthor--review-entry (note)
  "Return a review entry for NOTE."
  (let ((lost (plist-get note :unresolved)))
    (emacs-harness-review-item
     :id (list (plist-get note :id) (if lost 'unresolved 'edit))
     :kind (if lost 'unresolved 'edit)
     :title (or (plist-get note :topic) (coauthor-agent-title note))
     :detail (lambda ()
               (if lost "Select the original passage, then use M-x coauthor-reattach."
                 (concat (if (coauthor-text-current-p note) "Proposed replacement:\n" "Passage changed:\n")
                         (plist-get note :edit))))
     :visit (lambda ()
              (coauthor--remember)
              (coauthor--show 'note 'top note)
              (select-window (coauthor-margin-show))))))

(defun coauthor--reviews ()
  "List pending document decisions, keeping local annotations private."
  (cl-loop for note in coauthor-notes
           for range = (coauthor-notes-range note)
           when (and (not (plist-get note :done))
                     (or (not range) (<= (point-min) (car range) (cdr range) (point-max)))
                     (or (plist-get note :unresolved) (plist-get note :edit)))
           collect (coauthor--review-entry note)))

(defun coauthor--redraw ()
  "Draw the notes anew in the text and on the margin."
  (coauthor-text-draw)
  (coauthor-margin-refresh))

;;;###autoload
(define-minor-mode coauthor-mode
  "Ask a co-author for help on demand."
  :lighter (:eval (if emacs-harness-job
                      (format " Coauthor[%s]" (emacs-harness-status))
                    " Coauthor"))
  (setq left-margin-width (if coauthor-mode 4 0))
  (dolist (win (get-buffer-window-list nil nil t))
    (set-window-buffer win (current-buffer)))
  (cond
   (coauthor-mode
    (add-hook 'emacs-harness-inspect-functions #'coauthor--inspect-items nil t)
    (emacs-harness-review-register #'coauthor--reviews)
    (add-hook 'coauthor-notes-changed-hook #'emacs-harness-review-changed nil t)
    (coauthor-notes-load)
    (add-hook 'kill-buffer-hook #'coauthor-margin-close-log nil t)
    (add-hook 'emacs-harness-progress-hook #'coauthor-margin-refresh nil t)
    (add-hook 'coauthor-notes-changed-hook #'coauthor--redraw nil t)
    (add-hook 'post-command-hook #'force-mode-line-update nil t)
    (coauthor-text-draw)
    (coauthor-margin-show))
   (t
    (remove-hook 'emacs-harness-inspect-functions #'coauthor--inspect-items t)
    (remove-hook 'emacs-harness-review-functions #'coauthor--reviews t)
    (remove-hook 'coauthor-notes-changed-hook #'emacs-harness-review-changed t)
    (emacs-harness-review-changed)
    (setq coauthor-notes-loading nil coauthor-notes-after-load nil)
    (coauthor-margin-close-log)
    (remove-hook 'kill-buffer-hook #'coauthor-margin-close-log t)
    (remove-hook 'emacs-harness-progress-hook #'coauthor-margin-refresh t)
    (remove-hook 'coauthor-notes-changed-hook #'coauthor--redraw t)
    (remove-hook 'post-command-hook #'force-mode-line-update t)
    (when (eq emacs-harness-owner coauthor-agent-module) (emacs-harness-unbind))
    (let (coauthor-notes) (coauthor-text-draw))
    (when-let* ((win (get-buffer-window (format "*Coauthor: %s*" (buffer-name)))))
      (quit-window nil win)))))

;;;###autoload
(defun coauthor-restore ()
  "Turn the mode on in a document that has notes; for `find-file-hook'."
  (when-let* ((file (coauthor-notes--file))
              ((or (emacs-harness-store-pending-p file) (file-exists-p file))))
    (coauthor-mode 1)))

;;;###autoload
(defun coauthor (&optional overview)
  "Go to the co-author, with prefix OVERVIEW open the list.
With two universal prefixes, create a local-only note.
From the text: on a note, open it; anywhere else, write about the place —
the selection, the paragraph, the empty line or the empty page."
  (interactive "P")
  (if coauthor-notes-doc
      (coauthor--in-doc (coauthor--to-text))
    (coauthor--remember)
    (emacs-harness-read)
    (unless coauthor-mode (coauthor-mode 1))
    (if coauthor-notes-loading
        (let ((source (selected-window)) (doc (current-buffer))
              (pos (point)) (tick (buffer-chars-modified-tick)))
          (setq coauthor-notes-after-load
                (lambda ()
                  (when (and (eq (selected-window) source) (eq (window-buffer) doc)
                             (= pos (point)) (= tick (buffer-chars-modified-tick))
                             (not (active-minibuffer-window)))
                    (coauthor overview)))))
      (coauthor-notes-check)
    (let ((note (and (not (use-region-p)) (coauthor-notes-at (point)))))
      (cond
       ((equal overview '(16)) (coauthor-say t))
       (overview
        (coauthor--show nil 'top (or note (car (coauthor-notes-open))))
        (select-window (coauthor-margin-show)))
       ((and (not (use-region-p))
             (with-current-buffer (coauthor-margin-buffer)
               (not (string-empty-p (coauthor-margin-field)))))
        (select-window (coauthor-margin-show)))
       ((not note)
        (coauthor-say))
       (t
        (coauthor--show 'note 'top note)
        (select-window (coauthor-margin-show))))))))

(let ((map coauthor-margin-mode-map))
  ;; A key of one letter is a command above the field, and a letter in it.
  (pcase-dolist (`(,key . ,command)
                 '(("n" . coauthor-next) ("p" . coauthor-previous)
                   ("s" . coauthor-find) ("o" . coauthor-visit) ("b" . coauthor-resume)
                   ("RET" . coauthor-open) ("q" . coauthor-back)
                   ("a" . coauthor-accept) ("k" . coauthor-reject)
                   ("r" . coauthor-reply) ("R" . coauthor-retry) ("TAB" . coauthor-reply)
                   ("d" . coauthor-done) ("c" . coauthor-local-note)
                   ("e" . coauthor-edit-note) ("D" . coauthor-delete-note)
                   ("h" . coauthor-history) ("L" . coauthor-log)
                   ("P" . coauthor-proofread) ("A" . coauthor-accept-fixes)
                   ("w" . coauthor-check-materials) ("+" . coauthor-add-materials)
                   ("?" . emacs-harness-ui-choose) ("H" . emacs-harness-ui-choose) ("x" . coauthor-stop)
                   ("1" . coauthor-pick) ("2" . coauthor-pick)
                   ("3" . coauthor-pick) ("4" . coauthor-pick)
                   ("5" . coauthor-pick) ("6" . coauthor-pick)
                   ("7" . coauthor-pick) ("8" . coauthor-pick)
                   ("9" . coauthor-pick)))
    (keymap-set map key
                `(menu-item "" ,command
                            :filter ,(lambda (command)
                                       (unless (coauthor-margin-in-field-p)
                                         command)))))
  (pcase-dolist (`(,key . ,command)
                 '(("C-n" . coauthor-next) ("C-p" . coauthor-previous)
                   ("<down>" . coauthor-next) ("<up>" . coauthor-previous)))
    (keymap-set map key
                `(menu-item "" ,command
                            :filter ,(lambda (cmd)
                                       (when (and (buffer-live-p coauthor-notes-doc)
                                                  (not (buffer-local-value
                                                        'coauthor-margin-view coauthor-notes-doc)))
                                         cmd)))))
  (keymap-set map "C-c i" #'coauthor-inspect)
  (keymap-set map "C-c C-a" #'coauthor-log)
  (keymap-set map "C-c C-q" #'coauthor-discard)
  (keymap-set map "C-a" #'emacs-harness-ui-home)
  (keymap-set map "C-c C-e" #'emacs-harness-ui-expand-draft)
  (keymap-set map "C-c C-j" #'coauthor-toggle-field)
  (keymap-set map "C-c ?" #'emacs-harness-ui-choose)
  (keymap-set map "C-c C-l" #'emacs-harness-views)
  (keymap-set map "C-c C-w" #'coauthor-check-materials)
  (keymap-set map "C-c C-p" #'coauthor-proofread)
  (keymap-set map "C-c C-x" #'coauthor-stop)
  (keymap-set map "C-c C-c" #'coauthor-send)
  (keymap-set map "C-c C-n" #'coauthor-keep)
  (keymap-set map "C-c C-k" #'coauthor-back))

;; Reconnect existing documents on a live reload without reading note files.
(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when coauthor-mode
      (add-hook 'emacs-harness-inspect-functions #'coauthor--inspect-items nil t)
      (emacs-harness-review-register #'coauthor--reviews)
      (add-hook 'coauthor-notes-changed-hook #'emacs-harness-review-changed nil t))))

(defun coauthor-unload-function ()
  "Detach document hooks and release the shared Coauthor process."
  (dolist (buf (buffer-list))
    (when (and (buffer-live-p buf) (buffer-local-value 'coauthor-mode buf))
      (with-current-buffer buf (coauthor-mode -1))))
  (emacs-harness-shutdown coauthor-agent-module)
  nil)

(provide 'coauthor)
;;; coauthor.el ends here
