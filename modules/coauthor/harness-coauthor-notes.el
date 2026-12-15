;;; harness-coauthor-notes.el --- The notes on the margin of a document -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A note is a plist: who started it, the messages in it, a suggested
;; edit, and an overlay on the passage it is about.  A note with no
;; passage is about the whole draft.  This file keeps the notes of a
;; document, finds them, and saves them between sessions.

;;; Code:

(require 'cl-lib)
(require 'map)
(require 'harness-jobs)
(require 'harness-anchor)
(require 'subr-x)

(defgroup harness-coauthor nil
  "An AI co-author for your prose: margin comments and suggested edits."
  :group 'text
  :prefix "harness-coauthor-")

(defcustom harness-coauthor-directory (locate-user-emacs-file "coauthor/")
  "Where the notes of your documents are kept."
  :type 'directory
  :group 'harness-coauthor)

(defvar-local harness-coauthor-notes nil
  "The notes of this document.")

(defvar-local harness-coauthor-notes-current nil
  "The note the margin is on.")

(defvar-local harness-coauthor-notes-meta nil
  "What else is kept with the notes: :session and :materials.")

(defvar-local harness-coauthor-notes-doc nil
  "In a buffer that serves a document: that document.")

(defvar harness-coauthor-notes-changed-hook nil
  "Run in the document after its notes, or what is known of them, change.")

(defun harness-coauthor-notes-doc ()
  "Return the document this buffer is, or serves."
  (or harness-coauthor-notes-doc (current-buffer)))

(defun harness-coauthor-notes-range (note)
  "Return (BEG . END) of the passage NOTE is about, or nil for the whole draft."
  (when-let* ((ov (plist-get note :ov))
              ((overlay-buffer ov)))
    (cons (overlay-start ov) (overlay-end ov))))

(defun harness-coauthor-notes-anchor (note beg end)
  "Put NOTE on the passage from BEG to END; on the whole draft when BEG is nil."
  (when-let* ((ov (plist-get note :ov)))
    (delete-overlay ov))
  (when beg (plist-put note :unresolved nil))
  (plist-put note :ov (and beg (make-overlay beg end))))

(defun harness-coauthor-notes-add (beg end who text &rest props)
  "Add a note by WHO saying TEXT about the passage from BEG to END.
PROPS may give :kind, :edit and :new.  Return the note."
  (let ((note (list :id (secure-hash 'sha256 (format "%s-%s" (current-time) (random)))
                    :ov nil :unresolved nil :who who
                    :kind (plist-get props :kind) :topic nil
                    :messages (and text (list (cons who text)))
                    :edit (plist-get props :edit)
                    :base (and beg (plist-get props :edit)
                               (buffer-substring-no-properties beg end))
                    :done nil
                    :new (plist-get props :new))))
    (harness-coauthor-notes-anchor note beg end)
    (push note harness-coauthor-notes)
    note))

(defun harness-coauthor-notes-open ()
  "Return the notes not done yet, in the order of the text."
  (sort (seq-remove (lambda (note) (plist-get note :done)) harness-coauthor-notes)
        :key (lambda (note) (or (car (harness-coauthor-notes-range note)) 0))))

(defun harness-coauthor-notes-at (pos)
  "Return the open note at POS: the current one first.
That is a note whose passage has POS, or else one that starts on its line."
  (let* ((open (harness-coauthor-notes-open))
         (current (car (memq harness-coauthor-notes-current open)))
         (notes (cons current (remq current open)))
         (line (save-excursion (goto-char pos) (cons (pos-bol) (pos-eol)))))
    (or (seq-find (lambda (note)
                    (when-let* ((range (harness-coauthor-notes-range note)))
                      (<= (car range) pos (cdr range))))
                  notes)
        (seq-find (lambda (note)
                    (when-let* ((range (harness-coauthor-notes-range note)))
                      (<= (car line) (car range) (cdr line))))
                  (cdr notes)))))

(defun harness-coauthor-notes-find (quote &optional beg end)
  "Return (BEG . END) of QUOTE in the text between BEG and END, or nil.
Any white space in QUOTE stands for any white space in the text."
  (save-excursion
    (goto-char (or beg (point-min)))
    (when (re-search-forward
           (mapconcat #'regexp-quote (split-string quote) "[ \t\n]+") end t)
      (cons (match-beginning 0) (match-end 0)))))

(defun harness-coauthor-notes--file ()
  "Return the file the notes of this document are kept in."
  (and buffer-file-name
       (expand-file-name
        (concat (secure-hash 'sha256 (file-truename buffer-file-name)) ".notes")
        harness-coauthor-directory)))

(defvar-local harness-coauthor-notes-after-load nil "Pending explicit visit, if any.")
(defvar-local harness-coauthor-notes-loading nil "Token identifying the current read.")
(defvar-local harness-coauthor-notes-error nil "Load failure which prevents overwriting stored notes.")
(defvar-local harness-coauthor-notes-unsaved nil "Latest pending write or save error.")

(defun harness-coauthor-notes-check ()
  "Guard against overwriting a store while loading or after a read failure."
  (when harness-coauthor-notes-loading (user-error "Loading document notes"))
  (when harness-coauthor-notes-error (user-error "Notes unavailable: %s" harness-coauthor-notes-error)))

(defun harness-coauthor-notes-changed ()
  "Snapshot document notes and update the view without waiting for disk."
  (harness-coauthor-notes-check)
  (when-let* ((file (harness-coauthor-notes--file))
              (doc (current-buffer))
              (token (list 'pending))
              (data (list :meta (copy-tree harness-coauthor-notes-meta)
                          :notes (save-restriction
                                   (widen)
                                   (mapcar #'harness-coauthor-notes--saved harness-coauthor-notes)))))
    (setq harness-coauthor-notes-unsaved token)
    (harness-store-write
     file data
     (lambda (_ok err)
       (when (buffer-live-p doc)
         (with-current-buffer doc
           (when (eq token harness-coauthor-notes-unsaved)
             (setq harness-coauthor-notes-unsaved err)
             (force-mode-line-update t)))))))
  (run-hooks 'harness-coauthor-notes-changed-hook))

(defun harness-coauthor-notes--saved (note)
  "Return NOTE as it is saved: its passage as a place and a quote."
  (let ((range (harness-coauthor-notes-range note)))
    (append (or (plist-get note :unresolved)
                (and range (harness-anchor-capture (car range) (cdr range))))
            (cl-loop for key in '(:id :who :kind :topic :messages :edit :base :done :new)
                     nconc (list key (plist-get note key))))))

(defun harness-coauthor-notes-load ()
  "Restore saved notes asynchronously if still current."
  (setq harness-coauthor-notes-error nil harness-coauthor-notes-loading nil)
  (when-let* ((file (harness-coauthor-notes--file))
              ((or (harness-store-pending-p file) (file-exists-p file))))
    (let ((doc (current-buffer)) (token (list 'loading)))
      (setq harness-coauthor-notes-loading token)
      (cl-labels
          ((active () (eq token harness-coauthor-notes-loading))
           (finish (data ranges why)
             (when (active)
               (setq harness-coauthor-notes-loading nil)
               (let ((resume harness-coauthor-notes-after-load))
                 (setq harness-coauthor-notes-after-load nil)
                 (when (equal file (harness-coauthor-notes--file))
                   (condition-case err
                       (if why (setq harness-coauthor-notes-error why)
                         (harness-coauthor-notes--install data ranges))
                     (error (setq harness-coauthor-notes-error (error-message-string err))))
                   (run-hooks 'harness-coauthor-notes-changed-hook)
                   (when (and resume (not harness-coauthor-notes-error)) (funcall resume)))))))
        (harness-store-read
         file
         (lambda (data why)
           (when (buffer-live-p doc)
             (with-current-buffer doc
               (when (active)
                 (if (or why (not (plist-member data :notes)))
                     (finish data nil (or why "Invalid note file"))
                   (harness-anchor-resolve-many
                    (plist-get data :notes)
                    (lambda (ranges failure) (finish data ranges failure)) #'active)))))))))))

(defun harness-coauthor-notes--install (data &optional ranges)
  "Attach notes from DATA using precomputed RANGES when available."
  (let ((case-fold-search nil))
    (mapc (lambda (note) (harness-coauthor-notes-anchor note nil nil)) harness-coauthor-notes)
    (setq harness-coauthor-notes-current nil
          harness-coauthor-notes-meta (map-delete (plist-get data :meta) :read-along)
          harness-coauthor-notes
          (mapcar
           (lambda (saved)
             (let* ((pos (plist-get saved :pos))
                    (quote (plist-get saved :quote))
                    (note (cl-loop for key in '(:id :ov :unresolved :who :kind :topic :messages
                                                :edit :base :done :new)
                                   nconc (list key (plist-get saved key))))
                    (range (if ranges (pop ranges) (and pos (harness-anchor-resolve saved)))))
               (when (and pos (not range))
                 (plist-put note :unresolved
                            (cl-loop for key in '(:pos :quote :prefix :suffix :digest)
                                     nconc (list key (plist-get saved key)))))
               (when (and (plist-get note :edit) (not (plist-member saved :base)))
                 (plist-put note :base quote))
               (harness-coauthor-notes-anchor note (car range) (cdr range))
               note))
           (plist-get data :notes)))))

(provide 'harness-coauthor-notes)
;;; harness-coauthor-notes.el ends here
