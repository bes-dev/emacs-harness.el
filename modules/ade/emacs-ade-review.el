;;; emacs-ade-review.el --- Shared workspace review queue -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Only local providers contribute.  Navigation never accepts an edit,
;; executes a wish, replies to a question or retries a failed request.
;;; Code:

(require 'emacs-harness-review)
(require 'emacs-harness-table)
(require 'emacs-harness-inspect)
(require 'emacs-harness-composer)
(require 'emacs-ade-state)
(declare-function emacs-ade--item "emacs-ade" ())
(declare-function emacs-ade--target "emacs-ade" (item &optional project))

(defvar emacs-ade-review--owner nil "Stable table owner for the review queue.")
(defvar emacs-ade-review--view nil "Live review table.")
(defvar emacs-ade-review--kind nil "Optional category filter.")

(defun emacs-ade-review--rank (item)
  "Return the priority of ITEM."
  (or (cl-position (emacs-harness-review-item-kind (cdr item))
                   '(question unresolved failure delivery task wish edit files))
      10))

(defun emacs-ade-review--rows ()
  "Collect current decisions without reading files or contacting an agent."
  (let ((entries (cl-stable-sort (emacs-harness-review-list) #'< :key #'emacs-ade-review--rank)))
    (cl-loop for (key . item) in entries
             for kind = (emacs-harness-review-item-kind item)
             when (or (not emacs-ade-review--kind) (eq kind emacs-ade-review--kind))
             collect (list key
                           (vector (capitalize (symbol-name kind)) (buffer-name (car key))
                                   (replace-regexp-in-string
                                    "[\n\r\t]+" " " (emacs-harness-review-item-title item)))))))

(defun emacs-ade-review-preview (key)
  "Show a description for KEY without acting on it."
  (let* ((entry (emacs-harness-review-resolve key))
         (detail (emacs-harness-review-item-detail entry))
         (text (if (functionp detail) (with-current-buffer (car key) (funcall detail)) detail)))
    (with-help-window "*Review details*"
      (princ (format "%s · %s\n\n%s\n\n%s" (emacs-harness-review-item-kind entry)
                     (buffer-name (car key)) (emacs-harness-review-item-title entry)
                     (or text "Open the source for details."))))))

(defun emacs-ade-review-filter (&optional _)
  "Choose which kinds of decisions to show."
  (interactive)
  (let* ((kinds (delete-dups (mapcar (lambda (entry)
                                       (symbol-name (emacs-harness-review-item-kind (cdr entry))))
                                     (emacs-harness-review-list))))
         (choice (completing-read "Review category: " (cons "all" kinds) nil t)))
    (setq emacs-ade-review--kind (unless (equal choice "all") (intern-soft choice)))
    (when (buffer-live-p emacs-ade-review--view)
      (with-current-buffer emacs-ade-review--view (emacs-harness-table-refresh)))))

(defun emacs-ade-review--refresh ()
  "Keep a stable reading position during selection and search."
  (if (or (active-minibuffer-window) (use-region-p) (bound-and-true-p isearch-mode))
      (add-hook 'post-command-hook #'emacs-ade-review--refresh nil t)
    (remove-hook 'post-command-hook #'emacs-ade-review--refresh t)
    (emacs-harness-table-refresh)))

(defun emacs-ade-review-notify ()
  "Schedule one refresh for a visible queue."
  (when (and (buffer-live-p emacs-ade-review--view)
             (get-buffer-window emacs-ade-review--view t))
    (with-current-buffer emacs-ade-review--view
      (when (derived-mode-p 'emacs-harness-table-mode)
        (emacs-harness-ui-request-refresh #'emacs-ade-review--refresh 0.1)))))

(defun emacs-ade-review ()
  "Open the review queue in the main work area."
  (interactive)
  (emacs-ade--load)
  (unless (buffer-live-p emacs-ade-review--owner)
    (setq emacs-ade-review--owner (generate-new-buffer " *ADE review owner*")))
  (setq emacs-ade-review--kind nil)
  (select-window (emacs-harness-ui-main-window))
  (with-current-buffer emacs-ade-review--owner
    (setq emacs-ade-review--view
          (emacs-harness-table-open
           "Review" [("Decision" 12 t) ("Source" 22 t) ("Summary" 0 t)]
           #'emacs-ade-review--rows
           '(("RET" "Open" emacs-harness-review-visit)
             ("SPC" "Preview" emacs-ade-review-preview)
             ("f" "Filter" emacs-ade-review-filter always))
           t)))
  (with-current-buffer emacs-ade-review--view
    (setq-local mode-name "Review"
                emacs-harness-ui-sections
                '(("Navigate" emacs-harness-ui-next-row emacs-harness-ui-previous-row quit-window))
                header-line-format
                '(:eval (format " Review   %d  ·  %s   ·  f filter   g refresh"
                                (length tabulated-list-entries) (or emacs-ade-review--kind "all"))))))

(defun emacs-ade-inspect ()
  "Inspect context for the selected conversation or current view."
  (interactive)
  (let ((source (cond ((derived-mode-p 'emacs-harness-composer-mode)
                       emacs-harness-composer-owner)
                      ((emacs-ade--item) (emacs-ade--target (emacs-ade--item)))
                      (t (current-buffer)))))
    (unless (buffer-live-p source) (user-error "Conversation closed"))
    (with-current-buffer source
      (if (derived-mode-p 'emacs-harness-chat-mode)
          (emacs-harness-chat-context-view)
        (emacs-harness-inspect-context)))))

(add-hook 'emacs-harness-review-change-hook #'emacs-ade-review-notify)

(provide 'emacs-ade-review)
;;; emacs-ade-review.el ends here
