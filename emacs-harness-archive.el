;;; emacs-harness-archive.el --- Private, paged event storage -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Bundle plain events into immutable segments.  Each editor writes its
;; own segment, so an old snapshot cannot overwrite newer messages.
;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'emacs-harness-jobs)

(defvar emacs-harness-archive--queues (make-hash-table :test #'equal)
  "Per-directory pending events, timers and write completion callbacks.")

(defun emacs-harness-archive--segment (directory)
  "Generate a new sortable segment path under DIRECTORY."
  (expand-file-name
   (format "%s-%d-%x.eld" (format-time-string "%Y%m%d%H%M%S%N" nil t)
           (emacs-pid) (random most-positive-fixnum)) directory))

(defun emacs-harness-archive-flush (directory &optional callback)
  "Write events in DIRECTORY and run CALLBACK.
Invoke CALLBACK with nil or a failure string after pending writes."
  (let ((queue (gethash directory emacs-harness-archive--queues)))
    (if (not queue)
        (when callback (funcall callback nil))
      (when callback (push callback (aref queue 3)))
      (when (aref queue 1) (cancel-timer (aref queue 1)) (aset queue 1 nil))
      (unless (aref queue 2)
        (let ((batch (aref queue 0)))
          (aset queue 0 nil)
          (aset queue 2 t)
          (emacs-harness-store-write
           (emacs-harness-archive--segment directory) (list :version 1 :events batch)
           (lambda (_ok why)
             (aset queue 2 nil)
             (if (and (not why) (aref queue 0))
                 (emacs-harness-archive-flush directory)
               (let ((waiting (aref queue 3)))
                 (aset queue 3 nil)
                 (if why
                     (progn
                       (message "Archive write failed: %s" why)
                       (aset queue 0 (append (aref queue 0) batch)))
                   (remhash directory emacs-harness-archive--queues))
                 (dolist (fn waiting)
                   (with-demoted-errors "Archive callback: %S" (funcall fn why))))))))))))

(defun emacs-harness-archive-record (directory event)
  "Queue immutable EVENT in the local archive at DIRECTORY."
  (when (file-remote-p directory) (user-error "A local archive is required"))
  (let ((queue (or (gethash directory emacs-harness-archive--queues)
                   (puthash directory (vector nil nil nil nil) emacs-harness-archive--queues))))
    (push event (aref queue 0))
    (unless (or (aref queue 1) (aref queue 2))
      (aset queue 1 (run-at-time 0.4 nil #'emacs-harness-archive-flush directory)))))

(defun emacs-harness-archive--exit ()
  "Hand outstanding batches to the regular snapshot writer before shutdown."
  (dolist (dir (hash-table-keys emacs-harness-archive--queues))
    (emacs-harness-archive-flush dir)))

(add-hook 'kill-emacs-hook #'emacs-harness-archive--exit)

(defun emacs-harness-archive--page (request)
  "Read a filtered page for REQUEST in an isolated worker."
  (pcase-let ((`(,dir ,sources ,query ,cursor ,limit) request)
              (case-fold-search t) (rows nil) (next nil))
    (when (file-remote-p dir) (error "Remote archive"))
    (catch 'full
      (when (file-directory-p dir)
        (dolist (file (reverse (directory-files dir nil "\\`[0-9]+-[0-9]+-[0-9a-f]+\\.eld\\'")))
          (when (or (not cursor) (not (string< (car cursor) file)))
            (let* ((path (expand-file-name file dir))
                   (data (unless (file-symlink-p path) (emacs-harness-jobs--read path)))
                   (start (if (equal file (car cursor)) (cdr cursor) 0))
                   (i start))
              (when (equal (plist-get data :version) 1)
                (dolist (event (nthcdr start (plist-get data :events)))
                  (when (and (or (not sources) (member (plist-get event :source) sources))
                             (or (string-empty-p query)
                                 (string-match-p (regexp-quote query) (plist-get event :text))))
                    (if (>= (length rows) limit)
                        (progn (setq next (cons file i)) (throw 'full nil))
                      (push (cl-list* :archive-key (cons file i) event) rows)))
                  (cl-incf i))))))))
    (list (nreverse rows) next)))

(defun emacs-harness-archive-page (directory sources query cursor callback &optional limit)
  "Search DIRECTORY for QUERY from CURSOR, restricted to SOURCES or all.
Deliver (ROWS NEXT) and a failure string to CALLBACK, at most LIMIT rows.
Each returned row has an opaque :archive-key for selection across reads.
Return a cancel function which never cancels a durable write."
  (let (cancelled stop)
    (emacs-harness-archive-flush
     directory
     (lambda (why)
       (unless cancelled
         (if why (funcall callback nil why)
           (setq stop (emacs-harness-job
                       "emacs-harness-archive" 'emacs-harness-archive--page
                       (list directory sources query cursor (or limit 40)) callback))))))
    (lambda () (setq cancelled t) (when stop (funcall stop)))))

(provide 'emacs-harness-archive)
;;; emacs-harness-archive.el ends here
