;;; emacs-harness-anchor.el --- Relocate saved passages conservatively -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Plain snapshots can cross the job boundary.  A position is authoritative
;; only for the same document contents.  Never choose the nearest duplicate.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defvar-local emacs-harness-anchor--cache nil "Content digest by accessible range and tick.")

(defun emacs-harness-anchor--digest ()
  "Hash the accessible text at most once per revision."
  (let ((key (list (buffer-chars-modified-tick) (point-min) (point-max))))
    (unless (equal key (car emacs-harness-anchor--cache))
      (setq emacs-harness-anchor--cache
            (cons key (secure-hash 'sha256 (current-buffer) (point-min) (point-max)))))
    (cdr emacs-harness-anchor--cache)))

(defun emacs-harness-anchor-capture (beg end)
  "Snapshot BEG through END, including local context for relocation."
  (list :pos beg :quote (buffer-substring-no-properties beg end)
        :prefix (buffer-substring-no-properties (max (point-min) (- beg 48)) beg)
        :suffix (buffer-substring-no-properties end (min (point-max) (+ end 48)))
        :digest (emacs-harness-anchor--digest)))

(defun emacs-harness-anchor--unique (text)
  "Return the only occurrence of TEXT, including overlapping matches."
  (unless (string-empty-p text)
    (save-excursion
      (goto-char (point-min))
      (let ((case-fold-search nil))
        (when (search-forward text nil t)
          (let ((start (- (point) (length text))))
            (goto-char (1+ start))
            (unless (search-forward text nil t) start)))))))

(defun emacs-harness-anchor-resolve (anchor)
  "Return the range of ANCHOR in this buffer, or nil if uncertain.
Legacy snapshots without context require a unique nonempty quote.
A changed insertion point requires its complete surrounding context."
  (let* ((pos (plist-get anchor :pos))
         (quote (plist-get anchor :quote))
         (left (or (plist-get anchor :prefix) ""))
         (right (or (plist-get anchor :suffix) ""))
         (digest (plist-get anchor :digest))
         (size (length quote))
         (start
          (cond
           ((and digest (equal digest (emacs-harness-anchor--digest))
                 (<= (point-min) pos (+ pos size) (point-max))
                 (equal quote (buffer-substring-no-properties pos (+ pos size))))
            pos)
           ((not digest) (emacs-harness-anchor--unique quote))
           ((when-let* ((hit (emacs-harness-anchor--unique (concat left quote right))))
              (+ hit (length left))))
           ((> size 0)
            (let* ((before (and (not (string-empty-p left))
                                (emacs-harness-anchor--unique (concat left quote))))
                   (after (and (not (string-empty-p right))
                               (emacs-harness-anchor--unique (concat quote right)))))
              (cond ((and before (not after)) (+ before (length left)))
                    ((and after (not before)) after)))))))
    (when start (cons start (+ start size)))))

(defun emacs-harness-anchor-resolve-many (anchors callback &optional current)
  "Resolve ANCHORS against a single revision in short cooperative slices.
Call CALLBACK with ordered ranges and nil, or nil and an error string.
Skip entries without a position.  Stop when CURRENT returns nil or the
buffer dies.  Restart after edits to avoid mixing revisions."
  (let ((doc (current-buffer)) (todo anchors) ranges
        (tick (buffer-chars-modified-tick)))
    (cl-labels
        ((slice ()
           (when (buffer-live-p doc)
             (with-current-buffer doc
               (when (or (not current) (funcall current))
                 (save-restriction
                   (widen)
                   (if (/= tick (buffer-chars-modified-tick))
                       (progn
                         (setq tick (buffer-chars-modified-tick) todo anchors ranges nil)
                         (run-at-time 0.1 nil #'slice))
                     (let ((deadline (+ (float-time) 0.003)) failure)
                       (condition-case err
                           (while (and todo (< (float-time) deadline))
                             (let ((item (pop todo)))
                               (push (and (plist-get item :pos)
                                          (emacs-harness-anchor-resolve item))
                                     ranges)))
                         (error (setq failure (error-message-string err))))
                       (cond (failure (funcall callback nil failure))
                             (todo (run-at-time 0.001 nil #'slice))
                             (t (funcall callback (nreverse ranges) nil)))))))))))
      (slice))))


(provide 'emacs-harness-anchor)
;;; emacs-harness-anchor.el ends here
