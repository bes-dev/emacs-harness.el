;;; harness-coauthor.el --- An AI co-author on request -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; URL: https://github.com/bes-dev/emacs-harness.el/tree/main/modules/coauthor
;; Version: 0.6.0
;; Package-Requires: ((emacs "30.1") (harness "0.3.0"))
;; Keywords: text, tools
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Ask an experienced co-author for help with an essay.
;; The thoughts and the wording are yours; it shows the way.  It works
;; through an ACP agent (`elmee --acp' or compatible).
;;
;; One key takes you to it: bind `harness-coauthor', say to C-c d.  What it does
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

(require 'harness-coauthor-agent)
(require 'harness-coauthor-notes)
(require 'harness-coauthor-text)
(require 'harness-coauthor-margin)
(require 'harness-inspect)
(require 'harness-review)

(defvar-local harness-coauthor--origin nil "Window, point and start before margin navigation.")

(defun harness-coauthor--remember ()
  "Record the source before entering its margin."
  (when (eq (current-buffer) (window-buffer (selected-window)))
    (setq harness-coauthor--origin
          (list (selected-window) (point-marker) (copy-marker (window-start))))))

(defmacro harness-coauthor--in-doc (&rest body)
  "Run BODY in the document, wherever the command was called from."
  (declare (indent 0))
  `(let ((from-list (and harness-coauthor-notes-doc
                         (not (buffer-local-value 'harness-coauthor-margin-view harness-coauthor-notes-doc))))
         (row-at-point (and harness-coauthor-notes-doc
                            (get-text-property (point) 'harness-coauthor-note))))
     (with-current-buffer (harness-coauthor-notes-doc)
       (harness-coauthor-notes-check)
       (when from-list
         (setq harness-coauthor-notes-current row-at-point))
       ;; Its cursor is where its window shows it.
       (when-let* ((win (get-buffer-window (current-buffer))))
         (goto-char (window-point win)))
       ,@body)))

(defun harness-coauthor--show (view place &optional note persist)
  "Make the margin show VIEW with its cursor at PLACE; put it on NOTE if given.
PERSIST saves the decision to disk."
  (when note
    (when (plist-get note :new) (setq persist t))
    (setq harness-coauthor-notes-current note)
    (plist-put note :new nil)
    (harness-coauthor-text-show note))
  (setq harness-coauthor-margin-view view
        harness-coauthor-margin-place place)
  (if persist (harness-coauthor-notes-changed)
    (harness-coauthor--redraw)))

(defun harness-coauthor--note ()
  "Return the note the margin is on, or signal that there is none."
  (or (car (memq harness-coauthor-notes-current (harness-coauthor-notes-open)))
      (user-error "No note here")))

(defun harness-coauthor--to-text ()
  "Go to the window of this document."
  (let ((win (car harness-coauthor--origin)))
    (if (and (window-live-p win) (eq (window-buffer win) (current-buffer)))
        (progn
          (select-window win)
          (goto-char (cadr harness-coauthor--origin))
          (set-window-start win (nth 2 harness-coauthor--origin) t))
      (pop-to-buffer (current-buffer)))
    (setq harness-coauthor--origin nil)))

;;;; Writing

(defun harness-coauthor--place ()
  "Return (BEG END WHAT) for where the cursor of this document is.
BEG is nil when the page is empty."
  (cond ((use-region-p) (list (region-beginning) (region-end) "the selection"))
        ((= (point-min) (point-max)) (list nil nil "your essay"))
        ((save-excursion (forward-line 0) (looking-at-p "[ \t]*$"))
         (list (point) (point) (format "the empty line %d" (line-number-at-pos))))
        (t (let ((range (harness-coauthor--paragraph (point))))
             (list (car range) (cdr range) "this paragraph")))))

(defun harness-coauthor-say (&optional local)
  "Write about the current passage.  With LOCAL, only allow local saving."
  (interactive)
  (harness-coauthor--in-doc
   (harness-coauthor--remember)
   (pcase-let ((`(,beg ,end ,what) (harness-coauthor--place)))
     (deactivate-mark)
     (let ((place (list (and beg (copy-marker beg)) (and end (copy-marker end t)) what)))
       (harness-coauthor--show (if local (cons 'local place) place) 'field))
     (select-window (harness-coauthor-margin-show)))))

(defun harness-coauthor-local-note ()
  "Create a local note without contacting the agent."
  (interactive)
  (if harness-coauthor-notes-doc (harness-coauthor-say t) (harness-coauthor '(16))))

(defun harness-coauthor--idle-note (note)
  "Refuse to change NOTE while it has a pending agent turn."
  (when (seq-some (lambda (turn)
                    (and turn (eq note (plist-get (harness-turn-context turn) :note))))
                  (cons harness-job harness-queue))
    (user-error "Wait for this reply or stop the request first")))

(defun harness-coauthor-edit-note (&optional choose)
  "Edit your latest message locally.  With CHOOSE, pick an earlier one."
  (interactive "P")
  (harness-coauthor--in-doc
   (when (consp harness-coauthor-margin-view) (user-error "Open a note first"))
   (let* ((note (harness-coauthor--note))
          (items (cl-loop for (who . text) in (plist-get note :messages)
                          for i from 0 when (equal who "You")
                          collect (cons (format "%d  %s" (1+ i)
                                                 (harness-coauthor-margin--one-line text 72)) i)))
          (index (if (and choose items)
                     (cdr (assoc (completing-read "Edit your message: " items nil t) items))
                   (cdar (last items))))
          (original (and index (cdr (nth index (plist-get note :messages))))))
     (harness-coauthor--idle-note note)
     (harness-coauthor--show (list 'edit (plist-get note :id) index original) 'field note))))

(defun harness-coauthor--save-local (text view)
  "Save TEXT from local composer VIEW without an agent request."
  (pcase view
    (`(local ,beg ,end ,_)
     (harness-coauthor-margin-sent)
     (harness-coauthor--show nil 'top (harness-coauthor-notes-add beg end "You" text) t))
    (`(edit ,id ,index ,original)
     (let* ((note (seq-find (lambda (n) (equal id (plist-get n :id))) (harness-coauthor-notes-open)))
            (msg (and index (nth index (plist-get note :messages)))))
       (unless note (user-error "The note is no longer available"))
       (harness-coauthor--idle-note note)
       (if index
           (progn
             (unless (equal msg (cons "You" original)) (user-error "Message changed"))
             (setcdr msg text))
         (harness-coauthor-agent--say note "You" text))
       (harness-coauthor-margin-sent)
       (harness-coauthor--show 'note 'top note t)))))

(defun harness-coauthor-delete-note ()
  "Delete the selected local thread and its drafts after confirmation."
  (interactive)
  (harness-coauthor--in-doc
   (when (consp harness-coauthor-margin-view) (user-error "Open a note first"))
   (let* ((note (harness-coauthor--note))
          (id (plist-get note :id))
          (open (harness-coauthor-notes-open))
          (i (seq-position open note #'eq))
          (next (or (nth (1+ i) open) (and (> i 0) (nth (1- i) open)))))
     (harness-coauthor--idle-note note)
     (when (yes-or-no-p (format "Delete note %d, its replies and unsent drafts? " (1+ i)))
       (harness-coauthor--idle-note note)
       (with-current-buffer (harness-coauthor-margin-buffer)
         (when (equal id harness-coauthor-margin--editing) (harness-coauthor-margin-sent))
         (setq harness-coauthor-margin--drafts
               (seq-remove (lambda (entry)
                             (let ((key (car entry)))
                               (or (equal id key)
                                   (and (eq (car-safe key) 'edit) (equal id (cadr key))))))
                           harness-coauthor-margin--drafts)))
       (when (eq note harness-coauthor-margin-expanded) (setq harness-coauthor-margin-expanded nil))
       (harness-coauthor-notes-anchor note nil nil)
       (setq harness-coauthor-notes (delq note harness-coauthor-notes)
             harness-coauthor-notes-current nil)
       (harness-coauthor--show nil 'top next t)))))

(defun harness-coauthor-history ()
  "Toggle earlier exchanges of the current thread."
  (interactive)
  (harness-coauthor--in-doc
   (unless (eq harness-coauthor-margin-view 'note) (user-error "Open a note first"))
   (let ((note (harness-coauthor--note)))
     (setq harness-coauthor-margin-expanded (unless (eq note harness-coauthor-margin-expanded) note))
     (harness-coauthor--show 'note 'top note))))

(defun harness-coauthor-reply ()
  "Go to the field under the note the margin is on, to write in it."
  (interactive)
  (harness-coauthor--in-doc
   (harness-coauthor--show (if (consp harness-coauthor-margin-view) harness-coauthor-margin-view 'note)
                   'field
                   (and (not (consp harness-coauthor-margin-view)) (harness-coauthor--note)))))

(defun harness-coauthor-toggle-field ()
  "Toggle between the reply and the note without discarding input."
  (interactive)
  (if (harness-coauthor-margin-in-field-p)
      (goto-char (point-min))
    (if harness-coauthor-margin--field
        (goto-char (point-max))
      (harness-coauthor-open))))

(defun harness-coauthor--write (text ask)
  "Put TEXT on the margin as yours; if ASK, have the co-author answer it."
  (when (string-empty-p text) (user-error "Nothing written"))
  (harness-coauthor--in-doc
    (when (and ask (eq harness-coauthor-margin-view 'note) (plist-get (harness-coauthor--note) :unresolved))
      (user-error "Resolve the passage with M-x harness-coauthor-reattach first"))
    (if (harness-coauthor-margin-local-p)
        (harness-coauthor--save-local text harness-coauthor-margin-view)
      (harness-coauthor-margin-sent)
      (pcase harness-coauthor-margin-view
        (`(,beg ,end ,_)
         (let ((note (harness-coauthor-notes-add beg end "You" text)))
           (cond (ask (harness-coauthor-agent-discuss note text)
                      (harness-coauthor--show 'note 'field note t))
                 ;; A note of your own asks nobody: you go on writing.
                 (t (harness-coauthor--show nil 'top note t)
                    (harness-coauthor--to-text)))))
        (_ (let ((note (harness-coauthor--note)))
             (harness-coauthor-agent--say note "You" text)
             (when ask (harness-coauthor-agent-discuss note text))
             (harness-coauthor--show 'note 'field note t)))))))

(defun harness-coauthor-send ()
  "Submit the field or save locally in a local composer."
  (interactive)
  (harness-coauthor--write (harness-coauthor-margin-field) t))

(defun harness-coauthor-retry ()
  "Ask again about the last unanswered message in the open note.
Confirm before sharing the saved text and current passage.  Keep the
local thread and any unsent input intact."
  (interactive)
  (harness-coauthor--in-doc
   (unless (eq harness-coauthor-margin-view 'note) (user-error "Open a note first"))
   (when (or harness-job harness-queue) (user-error "Wait for the current request"))
   (let* ((note (harness-coauthor--note))
          (last (car (last (plist-get note :messages))))
          (text (cdr last)))
     (unless (and (equal (car last) "You") (stringp text))
       (user-error "No unanswered message"))
     (when (yes-or-no-p (format "Send “%s” and the current passage to the agent? "
                                (harness-coauthor-margin--one-line text 60)))
       (unless (and (eq note (harness-coauthor--note))
                    (eq last (car (last (plist-get note :messages))))
                    (equal text (cdr last)) (not harness-job))
         (user-error "The note changed.  Check it and try again"))
       (harness-coauthor-agent-discuss note text)))))

(defun harness-coauthor-discard ()
  "Discard this unsent draft and return to the list."
  (interactive)
  (unless harness-coauthor-margin--field (user-error "No draft here"))
  (when (or (string-empty-p (harness-coauthor-margin-field))
            (yes-or-no-p "Discard unsaved input? "))
    (harness-coauthor--in-doc
     (harness-coauthor-margin-sent)
     (harness-coauthor--show nil 'top))))

(defun harness-coauthor-keep ()
  "Keep what you wrote in the field as a note of your own."
  (interactive)
  (harness-coauthor--write (harness-coauthor-margin-field) nil))

(defun harness-coauthor-pick ()
  "Pick the way the co-author numbered with the digit you pressed."
  (interactive)
  (harness-coauthor--in-doc
   (unless (eq harness-coauthor-margin-view 'note) (user-error "Open a note first"))
   (let ((last (car (last (plist-get (harness-coauthor--note) :messages)))))
     (unless (and (equal (car last) "Coauthor")
                  (string-match-p (format "^%c[.)] " last-command-event) (cdr last)))
       (user-error "No such choice in the last reply")))
   (harness-coauthor--write (string last-command-event) t)))

;;;; Going through the notes

(defun harness-coauthor-resume ()
  "Resume the last unsent note or reply in this margin."
  (interactive)
  (let ((key (caar harness-coauthor-margin--drafts)))
    (unless key (user-error "No hidden draft"))
    (harness-coauthor--in-doc
     (if (consp key)
         (if (eq (car key) 'edit)
             (let ((note (seq-find (lambda (item) (equal (plist-get item :id) (cadr key)))
                                   (harness-coauthor-notes-open))))
               (unless note (user-error "Note no longer available"))
               (harness-coauthor--show key 'field note))
           (harness-coauthor--show key 'field))
       (let ((note (seq-find (lambda (item) (equal (plist-get item :id) key))
                             harness-coauthor-notes)))
         (unless note (user-error "Note no longer available"))
         (plist-put note :done nil)
         (harness-coauthor--show 'note 'field note t))))))

(defun harness-coauthor-find ()
  "Jump to a note by its passage or messages."
  (interactive)
  (let* ((doc (harness-coauthor-notes-doc))
         (items
          (with-current-buffer doc
            (cl-loop for note in (harness-coauthor-notes-open) for n from 1
                     collect (cons (format "%d  %s  %s" n (or (plist-get note :topic) (harness-coauthor-agent-title note))
                                           (mapconcat (lambda (msg) (cdr msg))
                                                      (plist-get note :messages) " "))
                                   note)))))
    (unless items (user-error "No open notes"))
    (when-let* ((note (cdr (assoc (completing-read "Note: " items nil t) items))))
      (with-current-buffer doc
        (harness-coauthor--remember)
        (harness-coauthor--show 'note 'top note)
        (select-window (harness-coauthor-margin-show))))))

(defun harness-coauthor-reattach ()
  "Bind an unresolved note to the selected document passage or insertion point."
  (interactive)
  (when harness-coauthor-notes-doc (user-error "Select the passage in the document first"))
  (harness-coauthor-notes-check)
  (let* ((items (cl-loop for note in (harness-coauthor-notes-open) for n from 1
                         when (plist-get note :unresolved)
                         collect (cons (format "%d  %s  %s" n (harness-coauthor-agent-title note)
                                               (or (plist-get note :topic)
                                                   (cdar (plist-get note :messages)) "")) note)))
         (note (cond ((not items) (user-error "No unresolved notes"))
                     ((not (cdr items)) (cdar items))
                     (t (cdr (assoc (completing-read "Reattach: " items nil t) items)))))
         (quote (plist-get (plist-get note :unresolved) :quote))
         (beg (if (use-region-p) (region-beginning) (point)))
         (end (if (use-region-p) (region-end) (point))))
    (harness-coauthor--idle-note note)
    (unless (equal quote (buffer-substring-no-properties beg end))
      (user-error "Select the exact original quote"))
    (when (yes-or-no-p (format "Reattach %s at line %d? " (harness-coauthor-agent-title note)
                               (line-number-at-pos beg)))
      (unless (and (memq note (harness-coauthor-notes-open)) (plist-get note :unresolved)
                   (equal quote (buffer-substring-no-properties beg end)))
        (user-error "Passage or note changed.  Select the text again"))
      (harness-coauthor-notes-anchor note beg end)
      (deactivate-mark)
      (harness-coauthor--show 'note 'top note t))))

(defun harness-coauthor-visit ()
  "Visit the selected passage in its document."
  (interactive)
  (harness-coauthor--in-doc
   (let ((range (harness-coauthor-notes-range (harness-coauthor--note))))
     (unless range (user-error "This note concerns the whole draft"))
     (harness-coauthor--to-text)
     (push-mark)
     (goto-char (car range)))))


(defun harness-coauthor-next (&optional count)
  "Go COUNT notes on."
  (interactive "p")
  (setq count (or count 1))
  (let ((near (when (and harness-coauthor-notes-doc
                         (not (buffer-local-value 'harness-coauthor-margin-view harness-coauthor-notes-doc))
                         (not (get-text-property (point) 'harness-coauthor-note)))
                (if (> count 0)
                    (text-property-not-all (point) (point-max) 'harness-coauthor-note nil)
                  (let ((pos (if (and (> (point) (point-min))
                                      (get-text-property (1- (point)) 'harness-coauthor-note))
                                 (point)
                               (previous-single-property-change (point) 'harness-coauthor-note))))
                    (when (and pos (> pos (point-min))) (1- pos)))))))
    (let ((neighbor (and near (get-text-property near 'harness-coauthor-note))))
      (harness-coauthor--in-doc
       (let* ((open (harness-coauthor-notes-open))
              (index (seq-position open (or neighbor harness-coauthor-notes-current) #'eq))
              (step (if neighbor (- count (cl-signum count)) count)))
         (unless open (user-error "Nothing on the margin"))
         (let ((target (nth (if index (max 0 (min (+ index step) (1- (length open))))
                              (if (< count 0) 0 (1- (length open)))) open)))
           (if harness-coauthor-margin-view
               (harness-coauthor--show (and (eq harness-coauthor-margin-view 'note) 'note) 'top target)
             (harness-coauthor-margin-move target))))))))

(defun harness-coauthor-previous (&optional count)
  "Go COUNT notes back."
  (interactive "p")
  (harness-coauthor-next (- (or count 1))))

(defun harness-coauthor-open ()
  "Open the note the cursor of the margin is on."
  (interactive)
  (let ((note (get-text-property (point) 'harness-coauthor-note)))
    (harness-coauthor--in-doc (harness-coauthor--show 'note 'top (or note (harness-coauthor--note))))))

(defun harness-coauthor-back ()
  "Go a step back: from a note to the list, from the list to the text."
  (interactive)
  (harness-coauthor--in-doc
   (if harness-coauthor-margin-view
       (harness-coauthor--show nil 'top)
     (let ((win (get-buffer-window (harness-coauthor-margin-buffer))))
       (when win (quit-window nil win)))
     (harness-coauthor--to-text))))

(defun harness-coauthor--finish (note)
  "Mark NOTE done and put the list on the one after it."
  (let* ((open (harness-coauthor-notes-open))
         (index (seq-position open note #'eq)))
    (plist-put note :done t)
    (setq harness-coauthor-notes-current nil)
    (harness-coauthor--show nil 'top (or (nth (1+ index) open)
                                 (and (> index 0) (nth (1- index) open))) t)))

(defun harness-coauthor-accept ()
  "Make the edit the note suggests."
  (interactive)
  (harness-coauthor--in-doc
   (let ((note (harness-coauthor--note)))
     (unless (plist-get note :edit) (user-error "This note suggests no edit"))
     (harness-coauthor-text-apply note)
     (if (cdr (plist-get note :messages))
         (harness-coauthor-notes-changed)
       (harness-coauthor--finish note)))))

(defun harness-coauthor-reject ()
  "Drop the edit the note suggests."
  (interactive)
  (harness-coauthor--in-doc
   (let ((note (harness-coauthor--note)))
     (unless (plist-get note :edit) (user-error "This note suggests no edit"))
     (plist-put note :edit nil)
     (if (cdr (plist-get note :messages))
         (harness-coauthor-notes-changed)
       (harness-coauthor--finish note)))))

(defun harness-coauthor-done ()
  "Take the note off the margin."
  (interactive)
  (harness-coauthor--in-doc (harness-coauthor--finish (harness-coauthor--note))))

(defun harness-coauthor-accept-fixes ()
  "Make all the fixes proofreading suggested."
  (interactive)
  (harness-coauthor--in-doc
   (let ((skipped 0) (applied 0))
     (dolist (note (reverse (harness-coauthor-notes-open)))
       (when (and (equal (plist-get note :kind) "fix") (plist-get note :edit))
         (if (harness-coauthor-text-current-p note)
             (progn
               (harness-coauthor-text-apply note)
               (plist-put note :done t)
               (cl-incf applied))
           (cl-incf skipped))))
     (harness-tell "Applied %d · %d stale" applied skipped))
   (setq harness-coauthor-notes-current nil)
   (harness-coauthor--show nil 'top (car (harness-coauthor-notes-open)) t)))

;;;; Asking for work

(defun harness-coauthor-proofread ()
  "Proofread the selection, or the whole draft."
  (interactive)
  (harness-coauthor--in-doc
   (let ((range (harness-coauthor--selection)))
     (harness-coauthor-agent-proofread (or (car range) (point-min))
                               (or (cdr range) (point-max))
                               (if range "selection" "draft")))))

(defun harness-coauthor--selection ()
  "Return the active region or the selection captured by the composer."
  (cond ((use-region-p) (cons (region-beginning) (region-end)))
        ((and (consp harness-coauthor-margin-view)
              (equal (nth 2 harness-coauthor-margin-view) "the selection"))
         (cons (car harness-coauthor-margin-view) (cadr harness-coauthor-margin-view)))))

(defun harness-coauthor-check-materials ()
  "Check the materials once for the selection or paragraph."
  (interactive)
  (harness-coauthor--in-doc
   (let* ((selection (harness-coauthor--selection))
          (range (or selection (harness-coauthor--paragraph (point)))))
     (when (string-blank-p (buffer-substring-no-properties (car range) (cdr range)))
       (user-error "Select a passage or move into a paragraph"))
     (harness-coauthor-agent-check (car range) (cdr range)))))

(defun harness-coauthor-add-materials (directory)
  "Let the co-author read DIRECTORY too."
  (interactive "DMaterials in: ")
  (harness-coauthor--in-doc
   (setq harness-coauthor-notes-meta
         (plist-put harness-coauthor-notes-meta :materials
                    (cons (expand-file-name directory)
                          (plist-get harness-coauthor-notes-meta :materials))))
   (harness-coauthor-notes-changed)))

(defun harness-coauthor-new-session ()
  "Leave the current conversation and start fresh on the next request."
  (interactive)
  (harness-coauthor--in-doc
   (when harness-job (user-error "Stop the active request first"))
   (harness-reset)
   (setq harness-coauthor-notes-meta (plist-put harness-coauthor-notes-meta :session nil))
   (harness-tell "Next request starts a new conversation")
   (harness-coauthor-notes-changed)))

(defun harness-coauthor-save-notes ()
  "Retry saving the current document's notes."
  (interactive)
  (harness-coauthor--in-doc (harness-coauthor-notes-changed)))

(defun harness-coauthor-stop ()
  "Stop the co-author."
  (interactive)
  (harness-coauthor--in-doc (harness-stop)))

(defun harness-coauthor--paragraph (pos)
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

(defun harness-coauthor--inspect-items ()
  "Describe discussion scope without invoking the agent."
  (let* ((note (and (eq harness-coauthor-margin-view 'note) harness-coauthor-notes-current))
         (range (cond (note (harness-coauthor-notes-range note))
                      ((and (consp harness-coauthor-margin-view) (markerp (car harness-coauthor-margin-view)))
                       (cons (car harness-coauthor-margin-view) (cadr harness-coauthor-margin-view)))))
         (snapshot (harness-context :draft))
         (margin (get-buffer (format "*Coauthor: %s*" (buffer-name)))))
    (append
     (when (and margin (buffer-local-value 'harness-coauthor-margin--field margin))
       (list (harness-context-item
              :id 'input :scope (if (harness-coauthor-margin-local-p) "Local" "Draft")
              :name "Unsent annotation"
              :chars (with-current-buffer margin (- (point-max) harness-coauthor-margin--field))
              :preview (lambda () (with-current-buffer margin (harness-coauthor-margin-field))))))
     (when range
       (list (harness-context-item
              :id 'passage :scope "Discussion" :name "Selected passage"
              :chars (- (cdr range) (car range))
              :preview (lambda () (buffer-substring-no-properties (car range) (cdr range))))))
     (list
      (harness-context-item
       :id 'draft :scope "On request" :name (if snapshot "Draft at send time" "Accessible draft")
       :chars (if snapshot (length snapshot) (- (point-max) (point-min)))
       :preview (or snapshot (lambda () (buffer-substring-no-properties (point-min) (point-max)))))
      (harness-context-item
       :id 'sources :scope (if harness-coauthor-agent-allow-materials "On request" "Disabled")
       :name "Material lookup"
       :preview (if harness-coauthor-agent-allow-materials
                    (string-join (cons default-directory (plist-get harness-coauthor-notes-meta :materials)) "\n")
                  "This document disallows material lookup."))
      (harness-context-item
       :id 'local :scope "Local" :name "Personal notes"
       :preview "Local annotations are not included in the draft snapshot.")))))

(defun harness-coauthor-inspect ()
  "Inspect the current discussion's context locally."
  (interactive)
  (with-current-buffer (harness-coauthor-notes-doc) (harness-inspect-context)))

(defun harness-coauthor--review-entry (note)
  "Return a review entry for NOTE."
  (let ((lost (plist-get note :unresolved)))
    (harness-review-item
     :id (list (plist-get note :id) (if lost 'unresolved 'edit))
     :kind (if lost 'unresolved 'edit)
     :title (or (plist-get note :topic) (harness-coauthor-agent-title note))
     :detail (lambda ()
               (if lost "Select the original passage, then use M-x harness-coauthor-reattach."
                 (concat (if (harness-coauthor-text-current-p note) "Proposed replacement:\n" "Passage changed:\n")
                         (plist-get note :edit))))
     :visit (lambda ()
              (harness-coauthor--remember)
              (harness-coauthor--show 'note 'top note)
              (select-window (harness-coauthor-margin-show))))))

(defun harness-coauthor--reviews ()
  "List pending document decisions, keeping local annotations private."
  (cl-loop for note in harness-coauthor-notes
           for range = (harness-coauthor-notes-range note)
           when (and (not (plist-get note :done))
                     (or (not range) (<= (point-min) (car range) (cdr range) (point-max)))
                     (or (plist-get note :unresolved) (plist-get note :edit)))
           collect (harness-coauthor--review-entry note)))

(defun harness-coauthor--redraw ()
  "Draw the notes anew in the text and on the margin."
  (harness-coauthor-text-draw)
  (harness-coauthor-margin-refresh))

;;;###autoload
(define-minor-mode harness-coauthor-mode
  "Ask a co-author for help on demand."
  :lighter (:eval (if harness-job
                      (format " Coauthor[%s]" (harness-status))
                    " Coauthor"))
  (setq left-margin-width (if harness-coauthor-mode 4 0))
  (dolist (win (get-buffer-window-list nil nil t))
    (set-window-buffer win (current-buffer)))
  (cond
   (harness-coauthor-mode
    (add-hook 'harness-inspect-functions #'harness-coauthor--inspect-items nil t)
    (harness-review-register #'harness-coauthor--reviews)
    (add-hook 'harness-coauthor-notes-changed-hook #'harness-review-changed nil t)
    (harness-coauthor-notes-load)
    (add-hook 'kill-buffer-hook #'harness-coauthor-margin-close-log nil t)
    (add-hook 'harness-progress-hook #'harness-coauthor-margin-refresh nil t)
    (add-hook 'harness-coauthor-notes-changed-hook #'harness-coauthor--redraw nil t)
    (add-hook 'post-command-hook #'force-mode-line-update nil t)
    (harness-coauthor-text-draw)
    (harness-coauthor-margin-show))
   (t
    (remove-hook 'harness-inspect-functions #'harness-coauthor--inspect-items t)
    (remove-hook 'harness-review-functions #'harness-coauthor--reviews t)
    (remove-hook 'harness-coauthor-notes-changed-hook #'harness-review-changed t)
    (harness-review-changed)
    (setq harness-coauthor-notes-loading nil harness-coauthor-notes-after-load nil)
    (harness-coauthor-margin-close-log)
    (remove-hook 'kill-buffer-hook #'harness-coauthor-margin-close-log t)
    (remove-hook 'harness-progress-hook #'harness-coauthor-margin-refresh t)
    (remove-hook 'harness-coauthor-notes-changed-hook #'harness-coauthor--redraw t)
    (remove-hook 'post-command-hook #'force-mode-line-update t)
    (when (eq harness-owner harness-coauthor-agent-module) (harness-unbind))
    (let (harness-coauthor-notes) (harness-coauthor-text-draw))
    (when-let* ((win (get-buffer-window (format "*Coauthor: %s*" (buffer-name)))))
      (quit-window nil win)))))

;;;###autoload
(defun harness-coauthor-restore ()
  "Turn the mode on in a document that has notes; for `find-file-hook'."
  (when-let* ((file (harness-coauthor-notes--file))
              ((or (harness-store-pending-p file) (file-exists-p file))))
    (harness-coauthor-mode 1)))

;;;###autoload
(defun harness-coauthor (&optional overview)
  "Go to the co-author, with prefix OVERVIEW open the list.
With two universal prefixes, create a local-only note.
From the text: on a note, open it; anywhere else, write about the place —
the selection, the paragraph, the empty line or the empty page."
  (interactive "P")
  (if harness-coauthor-notes-doc
      (harness-coauthor--in-doc (harness-coauthor--to-text))
    (harness-coauthor--remember)
    (harness-read)
    (unless harness-coauthor-mode (harness-coauthor-mode 1))
    (if harness-coauthor-notes-loading
        (let ((source (selected-window)) (doc (current-buffer))
              (pos (point)) (tick (buffer-chars-modified-tick)))
          (setq harness-coauthor-notes-after-load
                (lambda ()
                  (when (and (eq (selected-window) source) (eq (window-buffer) doc)
                             (= pos (point)) (= tick (buffer-chars-modified-tick))
                             (not (active-minibuffer-window)))
                    (harness-coauthor overview)))))
      (harness-coauthor-notes-check)
    (let ((note (and (not (use-region-p)) (harness-coauthor-notes-at (point)))))
      (cond
       ((equal overview '(16)) (harness-coauthor-say t))
       (overview
        (harness-coauthor--show nil 'top (or note (car (harness-coauthor-notes-open))))
        (select-window (harness-coauthor-margin-show)))
       ((and (not (use-region-p))
             (with-current-buffer (harness-coauthor-margin-buffer)
               (not (string-empty-p (harness-coauthor-margin-field)))))
        (select-window (harness-coauthor-margin-show)))
       ((not note)
        (harness-coauthor-say))
       (t
        (harness-coauthor--show 'note 'top note)
        (select-window (harness-coauthor-margin-show))))))))

(let ((map harness-coauthor-margin-mode-map))
  ;; A key of one letter is a command above the field, and a letter in it.
  (pcase-dolist (`(,key . ,command)
                 '(("n" . harness-coauthor-next) ("p" . harness-coauthor-previous)
                   ("s" . harness-coauthor-find) ("o" . harness-coauthor-visit) ("b" . harness-coauthor-resume)
                   ("RET" . harness-coauthor-open) ("q" . harness-coauthor-back)
                   ("a" . harness-coauthor-accept) ("k" . harness-coauthor-reject)
                   ("r" . harness-coauthor-reply) ("R" . harness-coauthor-retry) ("TAB" . harness-coauthor-reply)
                   ("d" . harness-coauthor-done) ("c" . harness-coauthor-local-note)
                   ("e" . harness-coauthor-edit-note) ("D" . harness-coauthor-delete-note)
                   ("h" . harness-coauthor-history) ("L" . harness-coauthor-log)
                   ("P" . harness-coauthor-proofread) ("A" . harness-coauthor-accept-fixes)
                   ("w" . harness-coauthor-check-materials) ("+" . harness-coauthor-add-materials)
                   ("?" . harness-ui-choose) ("H" . harness-ui-choose) ("x" . harness-coauthor-stop)
                   ("1" . harness-coauthor-pick) ("2" . harness-coauthor-pick)
                   ("3" . harness-coauthor-pick) ("4" . harness-coauthor-pick)
                   ("5" . harness-coauthor-pick) ("6" . harness-coauthor-pick)
                   ("7" . harness-coauthor-pick) ("8" . harness-coauthor-pick)
                   ("9" . harness-coauthor-pick)))
    (keymap-set map key
                `(menu-item "" ,command
                            :filter ,(lambda (command)
                                       (unless (harness-coauthor-margin-in-field-p)
                                         command)))))
  (pcase-dolist (`(,key . ,command)
                 '(("C-n" . harness-coauthor-next) ("C-p" . harness-coauthor-previous)
                   ("<down>" . harness-coauthor-next) ("<up>" . harness-coauthor-previous)))
    (keymap-set map key
                `(menu-item "" ,command
                            :filter ,(lambda (cmd)
                                       (when (and (buffer-live-p harness-coauthor-notes-doc)
                                                  (not (buffer-local-value
                                                        'harness-coauthor-margin-view harness-coauthor-notes-doc)))
                                         cmd)))))
  (keymap-set map "C-c C-i" #'harness-coauthor-inspect)
  (keymap-set map "C-c C-a" #'harness-coauthor-log)
  (keymap-set map "C-c C-q" #'harness-coauthor-discard)
  (keymap-set map "C-a" #'harness-ui-home)
  (keymap-set map "C-c C-e" #'harness-ui-expand-draft)
  (keymap-set map "C-c C-j" #'harness-coauthor-toggle-field)
  (keymap-set map "C-c ?" #'harness-ui-choose)
  (keymap-set map "C-c C-l" #'harness-views)
  (keymap-set map "C-c C-w" #'harness-coauthor-check-materials)
  (keymap-set map "C-c C-p" #'harness-coauthor-proofread)
  (keymap-set map "C-c C-x" #'harness-coauthor-stop)
  (keymap-set map "C-c C-c" #'harness-coauthor-send)
  (keymap-set map "C-c C-n" #'harness-coauthor-keep)
  (keymap-set map "C-c C-k" #'harness-coauthor-back))

;; Reconnect existing documents on a live reload without reading note files.
(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when harness-coauthor-mode
      (add-hook 'harness-inspect-functions #'harness-coauthor--inspect-items nil t)
      (harness-review-register #'harness-coauthor--reviews)
      (add-hook 'harness-coauthor-notes-changed-hook #'harness-review-changed nil t))))

(defun harness-coauthor-unload-function ()
  "Detach document hooks and release the shared Coauthor process."
  (dolist (buf (buffer-list))
    (when (and (buffer-live-p buf) (buffer-local-value 'harness-coauthor-mode buf))
      (with-current-buffer buf (harness-coauthor-mode -1))))
  (harness-shutdown harness-coauthor-agent-module)
  nil)

(provide 'harness-coauthor)
;;; harness-coauthor.el ends here
