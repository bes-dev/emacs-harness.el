;;; coauthor-text.el --- Notes and suggested edits drawn in the text -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: Apache-2.0

;;; Commentary:

;; Draws what the margin holds in the document itself: the number of each
;; note beside its passage, and a suggested edit as a tracked change.

;;; Code:

(require 'coauthor-notes)

(defface coauthor-number '((t :inverse-video t :weight bold))
  "The number of a note."
  :group 'coauthor)

(defface coauthor-passage '((t :inherit secondary-selection))
  "The passage of the note the margin is on."
  :group 'coauthor)

(defface coauthor-deleted '((t :inherit diff-removed :strike-through t))
  "Text a suggested edit takes away."
  :group 'coauthor)

(defface coauthor-inserted '((t :inherit diff-added))
  "Text a suggested edit puts in."
  :group 'coauthor)

(defvar-local coauthor-text--marks nil
  "The overlays `coauthor-text-draw' made.")

(defvar-local coauthor-text--focus nil "Highlight for the current note only.")

(defun coauthor-text-focus (note)
  "Move the one active highlight to NOTE without rebuilding edit overlays."
  (when coauthor-text--focus (delete-overlay coauthor-text--focus))
  (setq coauthor-text--focus nil)
  (when-let* ((range (coauthor-notes-range note)))
    (setq coauthor-text--focus (make-overlay (car range) (cdr range)))
    (overlay-put coauthor-text--focus 'face 'coauthor-passage)))

(defun coauthor-text-common (old new)
  "Return (PREFIX . SUFFIX): how much OLD and NEW share, in whole words."
  (let* ((space (lambda (char) (memq char '(?\s ?\t ?\n))))
         (prefix (or (cl-mismatch old new) (min (length old) (length new))))
         (prefix (progn
                   (while (and (> prefix 0)
                               (not (funcall space (aref old (1- prefix)))))
                     (cl-decf prefix))
                   prefix))
         (most (- (min (length old) (length new)) prefix))
         (suffix 0))
    (while (and (< suffix most)
                (eq (aref old (- (length old) suffix 1))
                    (aref new (- (length new) suffix 1))))
      (cl-incf suffix))
    (while (and (> suffix 0)
                (not (funcall space (aref old (- (length old) suffix)))))
      (cl-decf suffix))
    (cons prefix suffix)))

(defun coauthor-text-draw ()
  "Draw the open notes of this document in its text."
  (coauthor-text-focus (and coauthor-notes coauthor-notes-current))
  (mapc #'delete-overlay coauthor-text--marks)
  (setq coauthor-text--marks nil)
  (let ((mark (lambda (beg end &rest props)
                (let ((ov (make-overlay beg end)))
                  (while props (overlay-put ov (pop props) (pop props)))
                  (push ov coauthor-text--marks))))
        (number 0))
    (dolist (note (coauthor-notes-open))
      (cl-incf number)
      (pcase-let ((`(,beg . ,end) (coauthor-notes-range note)))
        (when beg
          (funcall mark beg beg 'before-string
                   (propertize " " 'display
                               `((margin left-margin)
                                 ,(propertize (format "%2d " number)
                                              'face 'coauthor-number))))
          (when-let* ((new (plist-get note :edit)))
            (pcase-let ((`(,prefix . ,suffix)
                         (coauthor-text-common
                          (buffer-substring-no-properties beg end) new)))
              (funcall mark (+ beg prefix) (- end suffix)
                       'face 'coauthor-deleted
                       'after-string
                       (propertize (substring new prefix (- (length new) suffix))
                                   'face 'coauthor-inserted)))))))))

(defun coauthor-text-current-p (note)
  "Return non-nil if NOTE still targets the text it proposed replacing."
  (when-let* ((range (coauthor-notes-range note)))
    (equal (plist-get note :base)
           (buffer-substring-no-properties (car range) (cdr range)))))

(defun coauthor-text-apply (note)
  "Make the edit NOTE suggests."
  (unless (coauthor-text-current-p note)
    (user-error "Passage changed, ask again before accepting"))
  (pcase-let* ((`(,beg . ,end) (coauthor-notes-range note))
               (new (plist-get note :edit))
               (`(,prefix . ,suffix)
                (coauthor-text-common (buffer-substring-no-properties beg end) new)))
    ;; Only what differs is touched, so other notes keep their passages.
    (save-excursion
      (goto-char (+ beg prefix))
      (delete-region (point) (- end suffix))
      (insert (substring new prefix (- (length new) suffix)))
      (coauthor-notes-anchor note beg (+ (point) suffix)))
    (plist-put note :edit nil)))

(defun coauthor-text-show (note)
  "Show the passage of NOTE in the window of this document."
  (when-let* ((range (coauthor-notes-range note))
              (win (get-buffer-window (current-buffer))))
    (set-window-point win (car range))
    (unless (pos-visible-in-window-p (car range) win)
      (with-selected-window win (recenter)))))

(provide 'coauthor-text)
;;; coauthor-text.el ends here
