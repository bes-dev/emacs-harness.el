;;; emacs-harness-composer.el --- Independent input below a live view -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Keep text, undo and point in a separate editor.  The owner supplies
;; commands and receives the draft back if the editor is killed.
;;; Code:

(require 'cl-lib)
(require 'emacs-harness-ui)

(defvar-local emacs-harness-composer-owner nil "Live view accepting this input.")
(defvar-local emacs-harness-composer--release nil "Return text to the owner.")
(defvar-local emacs-harness-composer--expanded nil "Prefer a larger working area.")
(defvar-local emacs-harness-composer--top nil "Window holding the owner.")

(defun emacs-harness-composer-source ()
  "Select the original view, preserving its reading position."
  (interactive)
  (unless (buffer-live-p emacs-harness-composer-owner) (user-error "View closed"))
  (let ((window (get-buffer-window emacs-harness-composer-owner)))
    (if window (select-window window) (pop-to-buffer emacs-harness-composer-owner))))

(defun emacs-harness-composer--release ()
  "Return the current draft once."
  (when (and emacs-harness-composer--release (buffer-live-p emacs-harness-composer-owner))
    (let ((fn emacs-harness-composer--release)
          (text (save-restriction
                  (widen)
                  (buffer-substring-no-properties (point-min) (point-max))))
          (offset (1- (point))))
      (setq emacs-harness-composer--release nil)
      (with-current-buffer emacs-harness-composer-owner (funcall fn text offset)))))

(defun emacs-harness-composer--resize ()
  "Grow to eight rows, leaving space for the owner."
  (when-let* ((win (get-buffer-window (current-buffer)))
              ((eq (window-parameter win 'harness-composer) (current-buffer)))
              ((window-live-p emacs-harness-composer--top)))
    (let* ((space (+ (window-total-height win) (window-total-height emacs-harness-composer--top)))
           (max-rows (max 4 (min 10 (- space 10))))
           (rows (cond (emacs-harness-composer--expanded (max 5 (/ space 2)))
                       ((> (buffer-size) 1600) max-rows)
                       (t (min max-rows
                               (max 4 (+ 3 (count-screen-lines (point-min) (point-max) t win)))))))
           (delta (- rows (window-total-height win))))
      (when (and (/= delta 0) (window-resizable win delta))
        (ignore-errors (window-resize win delta))))))

(defun emacs-harness-composer-expand ()
  "Toggle between automatic height and half the available space."
  (interactive)
  (setq emacs-harness-composer--expanded (not emacs-harness-composer--expanded))
  (emacs-harness-composer--resize))

(defun emacs-harness-composer--changed (&rest _)
  "Defer resizing until after input."
  (emacs-harness-ui-request-refresh #'emacs-harness-composer--resize 0.06))

(defun emacs-harness-composer--check-window ()
  "Hide a split that no longer belongs to the displayed conversation."
  (when (and emacs-harness-composer--top
             (not (eq (and (window-live-p emacs-harness-composer--top)
                           (window-buffer emacs-harness-composer--top))
                      emacs-harness-composer-owner)))
    (let ((editor (current-buffer)))
      (run-at-time
       0 nil
       (lambda ()
         (when (buffer-live-p editor)
           (with-current-buffer editor
             (when-let* ((win (get-buffer-window editor))
                         ((eq editor (window-parameter win 'harness-composer)))
                         ((not (get-buffer-window emacs-harness-composer-owner)))
                         ((not (one-window-p t))))
               (delete-window win)))))))))

(define-derived-mode emacs-harness-composer-mode text-mode "Message"
  "Write in a dedicated editor below the conversation."
  (visual-line-mode 1)
  (setq-local display-line-numbers nil truncate-lines nil)
  (add-hook 'window-configuration-change-hook #'emacs-harness-composer--check-window nil t)
  (add-hook 'after-change-functions #'emacs-harness-composer--changed nil t)
  (add-hook 'kill-buffer-hook #'emacs-harness-composer--release nil t)
  (add-hook 'change-major-mode-hook #'emacs-harness-composer--release nil t))

(defun emacs-harness-composer-create (text release)
  "Make an editor for TEXT.  RELEASE receives the draft and cursor offset."
  (let ((owner (current-buffer))
        (dir default-directory)
        (editor (generate-new-buffer (format "*Message · %s*" (buffer-name)))))
    (with-current-buffer editor
      (emacs-harness-composer-mode)
      (setq default-directory dir emacs-harness-composer-owner owner
            emacs-harness-composer--release release)
      (insert text)
      (setq buffer-undo-list nil)
      (set-buffer-modified-p nil))
    editor))

(defun emacs-harness-composer-slot (top)
  "Return an existing input split formerly paired with TOP."
  (cl-find-if
   (lambda (win)
     (let ((buf (window-buffer win)))
       (and (eq (window-parameter win 'harness-composer) buf)
            (eq top (buffer-local-value 'emacs-harness-composer--top buf)))))
   (window-list (window-frame top) 'no-minibuffer)))

(defun emacs-harness-composer-display (editor)
  "Show EDITOR under its owner, reusing an existing input window."
  (let* ((owner (buffer-local-value 'emacs-harness-composer-owner editor))
         (top (or (get-buffer-window owner) (user-error "Show the conversation first")))
         (win (or (get-buffer-window editor)
                  (emacs-harness-composer-slot top)
                  (and (not (window-parameter top 'window-side))
                       (let ((split-height-threshold 14)) (window-splittable-p top))
                       (split-window top -5 'below)))))
    (unless win (user-error "Not enough space for separate input"))
    (unless (eq (window-buffer win) editor)
      (set-window-dedicated-p win nil)
      (set-window-buffer win editor))
    (set-window-parameter win 'harness-composer editor)
    (set-window-dedicated-p win 'harness)
    (select-window win)
    (with-current-buffer editor
      (setq emacs-harness-composer--top top)
      (emacs-harness-composer--resize))
    win))

(defun emacs-harness-composer-close (editor)
  "Retire EDITOR, closing only its own split."
  (when (buffer-live-p editor)
    (dolist (win (get-buffer-window-list editor nil t))
      (when (eq editor (window-parameter win 'harness-composer))
        (set-window-dedicated-p win nil)
        (set-window-parameter win 'harness-composer nil)
        (unless (one-window-p t (window-frame win)) (delete-window win))))
    (kill-buffer editor)))

(provide 'emacs-harness-composer)
;;; emacs-harness-composer.el ends here
