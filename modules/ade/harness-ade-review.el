;;; harness-ade-review.el --- Shared workspace review queue -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Only local providers contribute.  Navigation never accepts an edit,
;; applies an extension, replies to a question or retries a failed request.
;;; Code:

(require 'harness-review)
(require 'harness-table)
(require 'harness-inspect)
(require 'harness-ade-state)
(declare-function harness-ade--item "harness-ade" ())
(declare-function harness-ade--target "harness-ade" (item &optional project))

(defvar harness-ade-review--owner nil "Stable table owner for the review queue.")
(defvar harness-ade-review--view nil "Live review table.")
(defvar harness-ade-review--kind nil "Optional category filter.")

(defun harness-ade-review--rank (item)
  "Return the priority of ITEM."
  (or (cl-position (harness-review-item-kind (cdr item))
                   '(question unresolved failure delivery task extension edit files))
      10))

(defun harness-ade-review--rows ()
  "Collect current decisions without reading files or contacting an agent."
  (let ((entries (cl-stable-sort (harness-review-list) #'< :key #'harness-ade-review--rank)))
    (cl-loop for (key . item) in entries
             for kind = (harness-review-item-kind item)
             when (or (not harness-ade-review--kind) (eq kind harness-ade-review--kind))
             collect (list key
                           (vector (capitalize (symbol-name kind)) (harness-ade-display-name (car key))
                                   (replace-regexp-in-string
                                    "[\n\r\t]+" " " (harness-review-item-title item)))))))

(defun harness-ade-review-preview (key)
  "Show a description for KEY without acting on it."
  (let* ((entry (harness-review-resolve key))
         (detail (harness-review-item-detail entry))
         (text (if (functionp detail) (with-current-buffer (car key) (funcall detail)) detail)))
    (harness-ui-preview "Review"
      (format "%s · %s\n\n%s\n\n%s" (harness-review-item-kind entry)
                     (harness-ade-display-name (car key)) (harness-review-item-title entry)
                     (or text "Open the source for details.")))))

(defun harness-ade-review-filter (&optional _)
  "Choose which kinds of decisions to show."
  (interactive)
  (let* ((kinds (delete-dups (mapcar (lambda (entry)
                                       (symbol-name (harness-review-item-kind (cdr entry))))
                                     (harness-review-list))))
         (choice (completing-read "Review category: " (cons "all" kinds) nil t)))
    (setq harness-ade-review--kind (unless (equal choice "all") (intern-soft choice)))
    (when (buffer-live-p harness-ade-review--view)
      (with-current-buffer harness-ade-review--view (harness-table-refresh)))))

(defun harness-ade-review-notify ()
  "Schedule one refresh for a visible queue."
  (harness-ui-refresh-view harness-ade-review--view #'harness-table-refresh 'harness-table-mode))

(defun harness-ade-review ()
  "Open the review queue in the main work area."
  (interactive)
  (harness-ade--load)
  (unless (buffer-live-p harness-ade-review--owner)
    (setq harness-ade-review--owner (generate-new-buffer " *ADE review owner*")))
  (setq harness-ade-review--kind nil)
  (select-window (harness-ui-main-window))
  (with-current-buffer harness-ade-review--owner
    (setq harness-ade-review--view
          (harness-table-open
           "Review" [("Decision" 12 t) ("Source" 22 t) ("Summary" 0 t)]
           #'harness-ade-review--rows
           '(("RET" "Open" harness-review-visit)
             ("SPC" "Preview" harness-ade-review-preview)
             ("f" "Filter" harness-ade-review-filter always))
           t)))
  (with-current-buffer harness-ade-review--view
    (setq-local mode-name "Review"
                harness-ui-sections
                '(("Navigate" harness-ui-next-row harness-ui-previous-row quit-window))
                header-line-format
                '(:eval (format " Review   %d  ·  %s   ·  f filter   g refresh"
                                (length tabulated-list-entries) (or harness-ade-review--kind "all"))))))

(defun harness-ade-inspect ()
  "Inspect context for the selected conversation or current view."
  (interactive)
  (let ((source (if-let* ((item (harness-ade--item)))
                    (harness-ade--target item)
                  (current-buffer))))
    (unless (buffer-live-p source) (user-error "Conversation closed"))
    (with-current-buffer source
      (if (derived-mode-p 'harness-chat-mode)
          (harness-chat-context-view)
        (harness-inspect-context)))))

(provide 'harness-ade-review)
;;; harness-ade-review.el ends here
