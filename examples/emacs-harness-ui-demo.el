;;; emacs-harness-ui-demo.el --- Offline interaction lab -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Standalone UI example, also used by the keyboard and rendering probes.
;;; Code:

(require 'emacs-harness-ui)

;;;; Offline lab

(defconst emacs-harness-ui--topics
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

(defvar-local emacs-harness-ui--expanded nil "Open row numbers.")
(defvar-local emacs-harness-ui--run nil "Active simulation timer.")
(defvar-local emacs-harness-ui--count 0 "Simulated events delivered.")
(defvar-local emacs-harness-ui--paints 0 "Number of simulated UI refreshes.")
(defvar-local emacs-harness-ui--status "Ready" "Cached single-line status.")

(defun emacs-harness-ui--header ()
  "Compose a bounded header from cached strings."
  (emacs-harness-ui-format
   (emacs-harness-ui-line (1- (window-body-width))
                          (concat " " emacs-harness-ui--status)
                          "UI lab" "offline")))

(defun emacs-harness-ui--keys ()
  "Return actions that fit the current view."
  (emacs-harness-ui-format
   (emacs-harness-ui-line (1- (window-body-width))
                          (if emacs-harness-ui--run " x stop   q close" " g run   q close")
                          "n/p" "RET fold" "i info" "?")))

(defun emacs-harness-ui--row ()
  "Return the current row index."
  (or (get-text-property (point) 'emacs-harness-row)
      (and (eobp) (1- (length emacs-harness-ui--topics)))
      (user-error "Move to a section first")))

(defun emacs-harness-ui--go (row)
  "Go to the title for ROW."
  (when-let* ((pos (text-property-any (point-min) (point-max)
                                      'emacs-harness-row row)))
    (goto-char pos)
    (forward-button 1)))

(defun emacs-harness-ui--draw (row)
  "Build the small read-only lab and focus ROW after an explicit command."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (cl-loop for (title _node detail) in emacs-harness-ui--topics
             for n from 0 for start = (point)
             for open = (memq n emacs-harness-ui--expanded)
             do (insert (propertize (format " %s %02d  " (if open "−" "+") (1+ n))
                                    'face 'shadow))
             (insert-text-button title 'action #'emacs-harness-ui--toggle-button
                                 'follow-link t 'help-echo "Show or hide details")
             (insert "\n")
             (when open
               (insert (propertize detail 'line-prefix "     " 'wrap-prefix "     ")
                       "\n"))
             (put-text-property start (point) 'emacs-harness-row n))
    (set-buffer-modified-p nil))
  (emacs-harness-ui--go row))

(defun emacs-harness-ui-next (&optional count)
  "Move COUNT sections forward."
  (interactive "p")
  (emacs-harness-ui--go (max 0 (min (1- (length emacs-harness-ui--topics))
                                    (+ (emacs-harness-ui--row) (or count 1))))))

(defun emacs-harness-ui-previous ()
  "Move one section backward."
  (interactive)
  (emacs-harness-ui-next -1))

(defun emacs-harness-ui--toggle-button (button)
  "Toggle the row containing BUTTON."
  (goto-char (button-start button))
  (emacs-harness-ui-toggle))

(defun emacs-harness-ui-toggle ()
  "Expand or collapse the current section."
  (interactive)
  (let ((row (emacs-harness-ui--row)))
    (if (memq row emacs-harness-ui--expanded)
        (setq emacs-harness-ui--expanded (delq row emacs-harness-ui--expanded))
      (push row emacs-harness-ui--expanded))
    (emacs-harness-ui--draw row)))

(defun emacs-harness-ui-info ()
  "Open the relevant Emacs Lisp manual section."
  (interactive)
  (info (concat "(elisp)" (nth 1 (nth (emacs-harness-ui--row)
                                      emacs-harness-ui--topics)))))

(defun emacs-harness-ui-stop ()
  "Stop simulation and revoke pending refreshes."
  (interactive)
  (when emacs-harness-ui--run
    (cancel-timer emacs-harness-ui--run)
    (setq emacs-harness-ui--run nil
          emacs-harness-ui--status (format "Stopped at %d" emacs-harness-ui--count))
    (emacs-harness-ui-cancel-refresh)
    (force-mode-line-update)))

(defun emacs-harness-ui--paint ()
  "Refresh only status for the simulated stream."
  (cl-incf emacs-harness-ui--paints)
  (setq emacs-harness-ui--status
        (format "%s · %d events · %d updates"
                (if emacs-harness-ui--run "Running" "Done")
                emacs-harness-ui--count emacs-harness-ui--paints))
  (force-mode-line-update))

(defun emacs-harness-ui-run ()
  "Simulate an asynchronous burst without starting an agent."
  (interactive)
  (emacs-harness-ui-stop)
  (setq emacs-harness-ui--count 0 emacs-harness-ui--paints 0
        emacs-harness-ui--status "Running")
  (let ((buf (current-buffer)) timer)
    (setq timer
          (run-at-time
           0.02 0.02
           (lambda ()
             (when (buffer-live-p buf)
               (with-current-buffer buf
                 (when (eq timer emacs-harness-ui--run)
                   (cl-incf emacs-harness-ui--count)
                   (if (< emacs-harness-ui--count 150)
                       (emacs-harness-ui-request-refresh #'emacs-harness-ui--paint 0.15)
                     (emacs-harness-ui-stop)
                     (emacs-harness-ui--paint))))))))
    (setq emacs-harness-ui--run timer))
  (force-mode-line-update))

(defun emacs-harness-ui-quit ()
  "Close the lab and cancel its timers."
  (interactive)
  (emacs-harness-ui-stop)
  (quit-window t))

(defvar emacs-harness-ui-mode-map
  (let ((map (make-sparse-keymap)))
    (dolist (pair '(("n" . emacs-harness-ui-next) ("p" . emacs-harness-ui-previous)
                    ("RET" . emacs-harness-ui-toggle) ("i" . emacs-harness-ui-info)
                    ("g" . emacs-harness-ui-run) ("x" . emacs-harness-ui-stop)
                    ("q" . emacs-harness-ui-quit) ("?" . describe-mode)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Offline lab keys.")

(define-derived-mode emacs-harness-ui-mode special-mode "UI Lab"
  "Explore live UI recipes.  No network access or changes to the source.
\\{emacs-harness-ui-mode-map}"
  (visual-line-mode 1)
  (setq-local header-line-format '(:eval (emacs-harness-ui--header))
              mode-line-format '(:eval (emacs-harness-ui--keys)))
  (add-hook 'kill-buffer-hook #'emacs-harness-ui-stop nil t)
  (add-hook 'change-major-mode-hook #'emacs-harness-ui-stop nil t))

;;;###autoload
(defun emacs-harness-ui-demo ()
  "Open the interactive UI cookbook lab.  Use n/p, RET, g, x, i and q."
  (interactive)
  (let ((buffer (get-buffer-create "*Harness UI lab*")))
    (with-current-buffer buffer
      (unless (derived-mode-p 'emacs-harness-ui-mode)
        (emacs-harness-ui-mode)
        (setq emacs-harness-ui--expanded '(0))
        (emacs-harness-ui--draw 0)))
    (let ((win (emacs-harness-ui-display buffer)))
      (unless (window-live-p win) (user-error "No window available for the UI lab"))
      (select-window win))))

(provide 'emacs-harness-ui-demo)
;;; emacs-harness-ui-demo.el ends here
