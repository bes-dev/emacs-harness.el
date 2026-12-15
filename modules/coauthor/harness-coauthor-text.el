;;; harness-coauthor-text.el --- Notes and suggested edits drawn in the text -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Draws what the margin holds in the document itself: the number of each
;; note beside its passage, and a suggested edit as a tracked change.

;;; Code:

(require 'harness-coauthor-notes)

(defface harness-coauthor-number '((t :inverse-video t :weight bold))
  "The number of a note."
  :group 'harness-coauthor)

(defface harness-coauthor-passage '((t :inherit secondary-selection))
  "The passage of the note the margin is on."
  :group 'harness-coauthor)

(defface harness-coauthor-deleted '((t :inherit diff-removed :strike-through t))
  "Text a suggested edit takes away."
  :group 'harness-coauthor)

(defface harness-coauthor-inserted '((t :inherit diff-added))
  "Text a suggested edit puts in."
  :group 'harness-coauthor)

(defvar-local harness-coauthor-text--marks nil
  "The overlays `harness-coauthor-text-draw' made.")

(defvar-local harness-coauthor-text--focus nil "Highlight for the current note only.")

(defun harness-coauthor-text-focus (note)
  "Move the one active highlight to NOTE without rebuilding edit overlays."
  (when harness-coauthor-text--focus (delete-overlay harness-coauthor-text--focus))
  (setq harness-coauthor-text--focus nil)
  (when-let* ((range (harness-coauthor-notes-range note)))
    (setq harness-coauthor-text--focus (make-overlay (car range) (cdr range)))
    (overlay-put harness-coauthor-text--focus 'face 'harness-coauthor-passage)))

(defun harness-coauthor-text-common (old new)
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

(defun harness-coauthor-text-draw ()
  "Draw the open notes of this document in its text."
  (harness-coauthor-text-focus (and harness-coauthor-notes harness-coauthor-notes-current))
  (mapc #'delete-overlay harness-coauthor-text--marks)
  (setq harness-coauthor-text--marks nil)
  (let ((mark (lambda (beg end &rest props)
                (let ((ov (make-overlay beg end)))
                  (while props (overlay-put ov (pop props) (pop props)))
                  (push ov harness-coauthor-text--marks))))
        (number 0))
    (dolist (note (harness-coauthor-notes-open))
      (cl-incf number)
      (pcase-let ((`(,beg . ,end) (harness-coauthor-notes-range note)))
        (when beg
          (funcall mark beg beg 'before-string
                   (propertize " " 'display
                               `((margin left-margin)
                                 ,(propertize (format "%2d " number)
                                              'face 'harness-coauthor-number))))
          (when-let* ((new (plist-get note :edit)))
            (pcase-let ((`(,prefix . ,suffix)
                         (harness-coauthor-text-common
                          (buffer-substring-no-properties beg end) new)))
              (funcall mark (+ beg prefix) (- end suffix)
                       'face 'harness-coauthor-deleted
                       'after-string
                       (propertize (substring new prefix (- (length new) suffix))
                                   'face 'harness-coauthor-inserted)))))))))

(defun harness-coauthor-text-current-p (note)
  "Return non-nil if NOTE still targets the text it proposed replacing."
  (when-let* ((range (harness-coauthor-notes-range note)))
    (equal (plist-get note :base)
           (buffer-substring-no-properties (car range) (cdr range)))))

(defun harness-coauthor-text-apply (note)
  "Make the edit NOTE suggests."
  (unless (harness-coauthor-text-current-p note)
    (user-error "Passage changed, ask again before accepting"))
  (pcase-let* ((`(,beg . ,end) (harness-coauthor-notes-range note))
               (new (plist-get note :edit))
               (`(,prefix . ,suffix)
                (harness-coauthor-text-common (buffer-substring-no-properties beg end) new)))
    ;; Only what differs is touched, so other notes keep their passages.
    (save-excursion
      (goto-char (+ beg prefix))
      (delete-region (point) (- end suffix))
      (insert (substring new prefix (- (length new) suffix)))
      (harness-coauthor-notes-anchor note beg (+ (point) suffix)))
    (plist-put note :edit nil)))

(defun harness-coauthor-text-show (note)
  "Show the passage of NOTE in the window of this document."
  (when-let* ((range (harness-coauthor-notes-range note))
              (win (get-buffer-window (current-buffer))))
    (set-window-point win (car range))
    (unless (pos-visible-in-window-p (car range) win)
      (with-selected-window win (recenter)))))

(provide 'harness-coauthor-text)
;;; harness-coauthor-text.el ends here
