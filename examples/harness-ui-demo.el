;;; harness-ui-demo.el --- Offline interaction lab -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Standalone UI example, also used by the keyboard and rendering probes.
;;; Code:

(require 'harness-ui)

;;;; Offline lab

(defconst harness-ui--topics
  '(("Display a panel" "Side Windows"
     "Try a narrow frame. Reopen this lab to compare bottom and right placement. Press q to return.")
    ("Keep the reading position" "Window Point"
     "Press g, then read another section. Updates change the status without moving point.")
    ("Make actions discoverable" "Buttons"
     "The title is a real text button. RET or mouse-2 toggles its details. Press i for Info.")
    ("Keep the text useful" "Display Property"
     "Use C-s or copy a title. The words are real text. Only their appearance depends on the theme.")
    ("Batch updates" "Timers"
     "Press g to schedule a simulated burst. Press x before it ends. No agent or files are involved."))
  "Title, manual node and experiment for each row.")

(defvar-local harness-ui--expanded nil "Open row numbers.")
(defvar-local harness-ui--run nil "Active simulation timer.")
(defvar-local harness-ui--count 0 "Simulated events delivered.")
(defvar-local harness-ui--paints 0 "Number of simulated UI refreshes.")
(defvar-local harness-ui--status "Ready" "Cached single-line status.")

(defun harness-ui--header ()
  "Compose a bounded header from cached strings."
  (harness-ui-format
   (harness-ui-line (1- (window-body-width))
                          (concat " " harness-ui--status)
                          "UI lab" "offline")))

(defun harness-ui--keys ()
  "Return actions that fit the current view."
  (harness-ui-format
   (harness-ui-line (1- (window-body-width))
                          (if harness-ui--run " x stop   q close" " g run   q close")
                          "n/p" "RET fold" "i info" "?")))

(defun harness-ui--row ()
  "Return the current row index."
  (or (get-text-property (point) 'harness-row)
      (and (eobp) (1- (length harness-ui--topics)))
      (user-error "Move to a section first")))

(defun harness-ui--go (row)
  "Go to the title for ROW."
  (when-let* ((pos (text-property-any (point-min) (point-max)
                                      'harness-row row)))
    (goto-char pos)
    (forward-button 1)))

(defun harness-ui--draw (row)
  "Build the small read-only lab and focus ROW after an explicit command."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (cl-loop for (title _node detail) in harness-ui--topics
             for n from 0 for start = (point)
             for open = (memq n harness-ui--expanded)
             do (insert (propertize (format " %s %02d  " (if open "−" "+") (1+ n))
                                    'face 'shadow))
             (insert-text-button title 'action #'harness-ui--toggle-button
                                 'follow-link t 'help-echo "Show or hide details")
             (insert "\n")
             (when open
               (insert (propertize detail 'line-prefix "     " 'wrap-prefix "     ")
                       "\n"))
             (put-text-property start (point) 'harness-row n))
    (set-buffer-modified-p nil))
  (harness-ui--go row))

(defun harness-ui-next (&optional count)
  "Move COUNT sections forward."
  (interactive "p")
  (harness-ui--go (max 0 (min (1- (length harness-ui--topics))
                                    (+ (harness-ui--row) (or count 1))))))

(defun harness-ui-previous ()
  "Move one section backward."
  (interactive)
  (harness-ui-next -1))

(defun harness-ui--toggle-button (button)
  "Toggle the row containing BUTTON."
  (goto-char (button-start button))
  (harness-ui-toggle))

(defun harness-ui-toggle ()
  "Expand or collapse the current section."
  (interactive)
  (let ((row (harness-ui--row)))
    (if (memq row harness-ui--expanded)
        (setq harness-ui--expanded (delq row harness-ui--expanded))
      (push row harness-ui--expanded))
    (harness-ui--draw row)))

(defun harness-ui-info ()
  "Open the relevant Emacs Lisp manual section."
  (interactive)
  (info (concat "(elisp)" (nth 1 (nth (harness-ui--row)
                                      harness-ui--topics)))))

(defun harness-ui-stop ()
  "Stop simulation and revoke pending refreshes."
  (interactive)
  (when harness-ui--run
    (cancel-timer harness-ui--run)
    (setq harness-ui--run nil
          harness-ui--status (format "Stopped at %d" harness-ui--count))
    (harness-ui-cancel-refresh)
    (force-mode-line-update)))

(defun harness-ui--paint ()
  "Refresh only status for the simulated stream."
  (cl-incf harness-ui--paints)
  (setq harness-ui--status
        (format "%s · %d events · %d updates"
                (if harness-ui--run "Running" "Done")
                harness-ui--count harness-ui--paints))
  (force-mode-line-update))

(defun harness-ui-run ()
  "Simulate an asynchronous burst without starting an agent."
  (interactive)
  (harness-ui-stop)
  (setq harness-ui--count 0 harness-ui--paints 0
        harness-ui--status "Running")
  (let ((buf (current-buffer)) timer)
    (setq timer
          (run-at-time
           0.02 0.02
           (lambda ()
             (when (buffer-live-p buf)
               (with-current-buffer buf
                 (when (eq timer harness-ui--run)
                   (cl-incf harness-ui--count)
                   (if (< harness-ui--count 150)
                       (harness-ui-request-refresh #'harness-ui--paint 0.15)
                     (harness-ui-stop)
                     (harness-ui--paint))))))))
    (setq harness-ui--run timer))
  (force-mode-line-update))

(defun harness-ui-quit ()
  "Close the lab and cancel its timers."
  (interactive)
  (harness-ui-stop)
  (quit-window t))

(defvar harness-ui-mode-map
  (let ((map (make-sparse-keymap)))
    (dolist (pair '(("n" . harness-ui-next) ("p" . harness-ui-previous)
                    ("RET" . harness-ui-toggle) ("i" . harness-ui-info)
                    ("g" . harness-ui-run) ("x" . harness-ui-stop)
                    ("q" . harness-ui-quit) ("?" . describe-mode)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Offline lab keys.")

(define-derived-mode harness-ui-mode special-mode "UI Lab"
  "Explore live UI recipes.  No network access or changes to the source.
\\{harness-ui-mode-map}"
  (visual-line-mode 1)
  (setq-local header-line-format '(:eval (harness-ui--header))
              mode-line-format '(:eval (harness-ui--keys)))
  (add-hook 'kill-buffer-hook #'harness-ui-stop nil t)
  (add-hook 'change-major-mode-hook #'harness-ui-stop nil t))

;;;###autoload
(defun harness-ui-demo ()
  "Open the interactive UI cookbook lab.  Use n/p, RET, g, x, i and q."
  (interactive)
  (let ((buffer (get-buffer-create "*Harness UI lab*")))
    (with-current-buffer buffer
      (unless (derived-mode-p 'harness-ui-mode)
        (harness-ui-mode)
        (setq harness-ui--expanded '(0))
        (harness-ui--draw 0)))
    (let ((win (harness-ui-display buffer)))
      (unless (window-live-p win) (user-error "No window available for the UI lab"))
      (select-window win))))

(provide 'harness-ui-demo)
;;; harness-ui-demo.el ends here
