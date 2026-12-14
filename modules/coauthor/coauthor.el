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

(defun coauthor-say ()
  "Write about where the cursor is: to the co-author, or as a note of your own."
  (interactive)
  (coauthor--in-doc
   (coauthor--remember)
   (pcase-let ((`(,beg ,end ,what) (coauthor--place)))
     (deactivate-mark)
     (coauthor--show (list (and beg (copy-marker beg))
                           (and end (copy-marker end t)) what)
                     'field)
     (select-window (coauthor-margin-show)))))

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
   (coauthor-margin-sent)
   (pcase coauthor-margin-view
     (`(,beg ,end ,_)
      (let ((note (coauthor-notes-add beg end "You" text)))
        (cond (ask (coauthor-agent-discuss note text)
                   (coauthor--show 'note 'top note t))
              ;; A note of your own asks nobody: you go on writing.
              (t (coauthor--show nil 'top note t)
                 (coauthor--to-text)))))
     (_ (let ((note (coauthor--note)))
          (coauthor-agent--say note "You" text)
          (when ask (coauthor-agent-discuss note text))
          (coauthor--show 'note 'top note t))))))

(defun coauthor-send ()
  "Say what you wrote in the field to the co-author."
  (interactive)
  (coauthor--write (coauthor-margin-field) t))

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
         (coauthor--show key 'field)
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
                     collect (cons (format "%d  %s  %s" n (coauthor-agent-title note)
                                           (mapconcat (lambda (msg) (cdr msg))
                                                      (plist-get note :messages) " "))
                                   note)))))
    (unless items (user-error "No open notes"))
    (when-let* ((note (cdr (assoc (completing-read "Note: " items nil t) items))))
      (with-current-buffer doc
        (coauthor--remember)
        (coauthor--show 'note 'top note)
        (select-window (coauthor-margin-show))))))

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
  (coauthor--in-doc
   (let* ((open (coauthor-notes-open))
          (index (seq-position open coauthor-notes-current #'eq)))
     (unless open (user-error "Nothing on the margin"))
     (let ((target (nth (if index (max 0 (min (+ index count) (1- (length open)))) 0)
                        open)))
       (if coauthor-margin-view
           (coauthor--show (and (eq coauthor-margin-view 'note) 'note) 'top target)
         (coauthor-margin-move target))))))

(defun coauthor-previous (&optional count)
  "Go COUNT notes back."
  (interactive "p")
  (coauthor-next (- count)))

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

(defun coauthor-help ()
  "Show or hide the rare keys."
  (interactive)
  (setq coauthor-margin-help (not coauthor-margin-help))
  (coauthor--in-doc (coauthor-margin-refresh)))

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
    (coauthor-notes-load)
    (add-hook 'emacs-harness-progress-hook #'coauthor-margin-refresh nil t)
    (add-hook 'coauthor-notes-changed-hook #'coauthor--redraw nil t)
    (add-hook 'post-command-hook #'force-mode-line-update nil t)
    (coauthor-text-draw)
    (coauthor-margin-show))
   (t
    (setq coauthor-notes-loading nil coauthor-notes-after-load nil)
    (remove-hook 'emacs-harness-progress-hook #'coauthor-margin-refresh t)
    (remove-hook 'coauthor-notes-changed-hook #'coauthor--redraw t)
    (remove-hook 'post-command-hook #'force-mode-line-update t)
    (emacs-harness-unbind)
    (let (coauthor-notes) (coauthor-text-draw))
    (when-let* ((win (get-buffer-window (format "*Coauthor: %s*" (buffer-name)))))
      (delete-window win)))))

;;;###autoload
(defun coauthor-restore ()
  "Turn the mode on in a document that has notes; for `find-file-hook'."
  (when-let* ((file (coauthor-notes--file))
              ((or (emacs-harness-store-pending-p file) (file-exists-p file))))
    (coauthor-mode 1)))

;;;###autoload
(defun coauthor (&optional overview)
  "Go to the co-author, with prefix OVERVIEW open the list.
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
                   ("r" . coauthor-reply) ("TAB" . coauthor-reply)
                   ("d" . coauthor-done) ("c" . coauthor-say)
                   ("P" . coauthor-proofread) ("A" . coauthor-accept-fixes)
                   ("w" . coauthor-check-materials) ("+" . coauthor-add-materials)
                   ("?" . coauthor-help) ("x" . coauthor-stop)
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
  (keymap-set map "C-c C-j" #'coauthor-toggle-field)
  (keymap-set map "C-c ?" #'emacs-harness-ui-choose)
  (keymap-set map "C-c C-l" #'emacs-harness-views)
  (keymap-set map "C-c C-w" #'coauthor-check-materials)
  (keymap-set map "C-c C-p" #'coauthor-proofread)
  (keymap-set map "C-c C-x" #'coauthor-stop)
  (keymap-set map "C-c C-c" #'coauthor-send)
  (keymap-set map "C-c C-n" #'coauthor-keep)
  (keymap-set map "C-c C-k" #'coauthor-back))

(provide 'coauthor)
;;; coauthor.el ends here
