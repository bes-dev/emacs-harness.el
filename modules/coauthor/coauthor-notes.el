;;; coauthor-notes.el --- The notes on the margin of a document -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: Apache-2.0

;;; Commentary:

;; A note is a plist: who started it, the messages in it, a suggested
;; edit, and an overlay on the passage it is about.  A note with no
;; passage is about the whole draft.  This file keeps the notes of a
;; document, finds them, and saves them between sessions.

;;; Code:

(require 'cl-lib)
(require 'map)
(require 'emacs-harness-jobs)
(require 'emacs-harness-anchor)
(require 'subr-x)

(defgroup coauthor nil
  "An AI co-author for your prose: margin comments and suggested edits."
  :group 'text
  :prefix "coauthor-")

(defcustom coauthor-directory (locate-user-emacs-file "coauthor/")
  "Where the notes of your documents are kept."
  :type 'directory
  :group 'coauthor)

(defvar-local coauthor-notes nil
  "The notes of this document.")

(defvar-local coauthor-notes-current nil
  "The note the margin is on.")

(defvar-local coauthor-notes-meta nil
  "What else is kept with the notes: :session and :materials.")

(defvar-local coauthor-notes-doc nil
  "In a buffer that serves a document: that document.")

(defvar coauthor-notes-changed-hook nil
  "Run in the document after its notes, or what is known of them, change.")

(defun coauthor-notes-doc ()
  "Return the document this buffer is, or serves."
  (or coauthor-notes-doc (current-buffer)))

(defun coauthor-notes-range (note)
  "Return (BEG . END) of the passage NOTE is about, or nil for the whole draft."
  (when-let* ((ov (plist-get note :ov))
              ((overlay-buffer ov)))
    (cons (overlay-start ov) (overlay-end ov))))

(defun coauthor-notes-anchor (note beg end)
  "Put NOTE on the passage from BEG to END; on the whole draft when BEG is nil."
  (when-let* ((ov (plist-get note :ov)))
    (delete-overlay ov))
  (when beg (plist-put note :unresolved nil))
  (plist-put note :ov (and beg (make-overlay beg end))))

(defun coauthor-notes-add (beg end who text &rest props)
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
    (coauthor-notes-anchor note beg end)
    (push note coauthor-notes)
    note))

(defun coauthor-notes-open ()
  "Return the notes not done yet, in the order of the text."
  (sort (seq-remove (lambda (note) (plist-get note :done)) coauthor-notes)
        :key (lambda (note) (or (car (coauthor-notes-range note)) 0))))

(defun coauthor-notes-at (pos)
  "Return the open note at POS: the current one first.
That is a note whose passage has POS, or else one that starts on its line."
  (let* ((open (coauthor-notes-open))
         (current (car (memq coauthor-notes-current open)))
         (notes (cons current (remq current open)))
         (line (save-excursion (goto-char pos) (cons (pos-bol) (pos-eol)))))
    (or (seq-find (lambda (note)
                    (when-let* ((range (coauthor-notes-range note)))
                      (<= (car range) pos (cdr range))))
                  notes)
        (seq-find (lambda (note)
                    (when-let* ((range (coauthor-notes-range note)))
                      (<= (car line) (car range) (cdr line))))
                  (cdr notes)))))

(defun coauthor-notes-find (quote &optional beg end)
  "Return (BEG . END) of QUOTE in the text between BEG and END, or nil.
Any white space in QUOTE stands for any white space in the text."
  (save-excursion
    (goto-char (or beg (point-min)))
    (when (re-search-forward
           (mapconcat #'regexp-quote (split-string quote) "[ \t\n]+") end t)
      (cons (match-beginning 0) (match-end 0)))))

(defun coauthor-notes--file ()
  "Return the file the notes of this document are kept in."
  (and buffer-file-name
       (expand-file-name
        (concat (secure-hash 'sha256 (file-truename buffer-file-name)) ".notes")
        coauthor-directory)))

(defvar-local coauthor-notes-after-load nil "Pending explicit visit, if any.")
(defvar-local coauthor-notes-loading nil "Token identifying the current read.")
(defvar-local coauthor-notes-error nil "Load failure which prevents overwriting stored notes.")
(defvar-local coauthor-notes-unsaved nil "Latest pending write or save error.")

(defun coauthor-notes-check ()
  "Guard against overwriting a store while loading or after a read failure."
  (when coauthor-notes-loading (user-error "Loading document notes"))
  (when coauthor-notes-error (user-error "Notes unavailable: %s" coauthor-notes-error)))

(defun coauthor-notes-changed ()
  "Snapshot document notes and update the view without waiting for disk."
  (coauthor-notes-check)
  (when-let* ((file (coauthor-notes--file))
              (doc (current-buffer))
              (token (list 'pending))
              (data (list :meta (copy-tree coauthor-notes-meta)
                          :notes (save-restriction
                                   (widen)
                                   (mapcar #'coauthor-notes--saved coauthor-notes)))))
    (setq coauthor-notes-unsaved token)
    (emacs-harness-store-write
     file data
     (lambda (_ok err)
       (when (buffer-live-p doc)
         (with-current-buffer doc
           (when (eq token coauthor-notes-unsaved)
             (setq coauthor-notes-unsaved err)
             (force-mode-line-update t)))))))
  (run-hooks 'coauthor-notes-changed-hook))

(defun coauthor-notes--saved (note)
  "Return NOTE as it is saved: its passage as a place and a quote."
  (let ((range (coauthor-notes-range note)))
    (append (or (plist-get note :unresolved)
                (and range (emacs-harness-anchor-capture (car range) (cdr range))))
            (cl-loop for key in '(:id :who :kind :topic :messages :edit :base :done :new)
                     nconc (list key (plist-get note key))))))

(defun coauthor-notes-load ()
  "Restore saved notes asynchronously if still current."
  (setq coauthor-notes-error nil coauthor-notes-loading nil)
  (when-let* ((file (coauthor-notes--file))
              ((or (emacs-harness-store-pending-p file) (file-exists-p file))))
    (let ((doc (current-buffer)) (token (list 'loading)))
      (setq coauthor-notes-loading token)
      (cl-labels
          ((active () (eq token coauthor-notes-loading))
           (finish (data ranges why)
             (when (active)
               (setq coauthor-notes-loading nil)
               (let ((resume coauthor-notes-after-load))
                 (setq coauthor-notes-after-load nil)
                 (when (equal file (coauthor-notes--file))
                   (condition-case err
                       (if why (setq coauthor-notes-error why)
                         (coauthor-notes--install data ranges))
                     (error (setq coauthor-notes-error (error-message-string err))))
                   (run-hooks 'coauthor-notes-changed-hook)
                   (when (and resume (not coauthor-notes-error)) (funcall resume)))))))
        (emacs-harness-store-read
         file
         (lambda (data why)
           (when (buffer-live-p doc)
             (with-current-buffer doc
               (when (active)
                 (if (or why (not (plist-member data :notes)))
                     (finish data nil (or why "Invalid note file"))
                   (emacs-harness-anchor-resolve-many
                    (plist-get data :notes)
                    (lambda (ranges failure) (finish data ranges failure)) #'active)))))))))))

(defun coauthor-notes--install (data &optional ranges)
  "Attach notes from DATA using precomputed RANGES when available."
  (let ((case-fold-search nil))
    (mapc (lambda (note) (coauthor-notes-anchor note nil nil)) coauthor-notes)
    (setq coauthor-notes-current nil
          coauthor-notes-meta (map-delete (plist-get data :meta) :read-along)
          coauthor-notes
          (mapcar
           (lambda (saved)
             (let* ((pos (plist-get saved :pos))
                    (quote (plist-get saved :quote))
                    (note (cl-loop for key in '(:id :ov :unresolved :who :kind :topic :messages
                                                :edit :base :done :new)
                                   nconc (list key (plist-get saved key))))
                    (range (if ranges (pop ranges) (and pos (emacs-harness-anchor-resolve saved)))))
               (when (and pos (not range))
                 (plist-put note :unresolved
                            (cl-loop for key in '(:pos :quote :prefix :suffix :digest)
                                     nconc (list key (plist-get saved key)))))
               (when (and (plist-get note :edit) (not (plist-member saved :base)))
                 (plist-put note :base quote))
               (coauthor-notes-anchor note (car range) (cdr range))
               note))
           (plist-get data :notes)))))

(provide 'coauthor-notes)
;;; coauthor-notes.el ends here
