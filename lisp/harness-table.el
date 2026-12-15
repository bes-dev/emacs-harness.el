;;; harness-table.el --- Keyboard tables with stable row actions -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; The caller owns row identity, content and actions.  A table only
;; renders local data.  Async clients refresh it when new data arrives.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'harness-ui)

(defvar-local harness-table-owner nil "Source buffer of this view.")
(defvar-local harness-table--source nil "Function producing tabulated entries.")
(defvar harness-table--jumping nil "Explicit navigation overrides automatic row tracking.")
(defvar-local harness-table--page 0 "Current zero-based table page.")
(defvar-local harness-table--count 0 "Total rows in the current snapshot.")
(defconst harness-table-page-size 250 "Maximum rendered rows per table page.")

(defun harness-table-page (step)
  "Move STEP pages, preserving the local owner and actions."
  (let ((to (+ harness-table--page step)))
    (unless (and (>= to 0) (< (* to harness-table-page-size) harness-table--count))
      (user-error "No more pages"))
    (setq harness-table--page to)
    (goto-char (point-min))
    (let ((harness-table--jumping t)) (harness-table-refresh))
    (goto-char (point-min))))

(defun harness-table-locate (id)
  "Visit ID even if the row is outside the rendered page."
  (let* ((fn harness-table--source)
         (rows (with-current-buffer harness-table-owner (funcall fn)))
         (i (cl-position id rows :key #'car :test #'equal)))
    (unless i (user-error "Row no longer available"))
    (setq harness-table--page (/ i harness-table-page-size))
    (let ((harness-table--jumping t)) (harness-table-refresh))
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal id (tabulated-list-get-id)))) (forward-line 1))))

(defvar-local harness-table--revision 0 "Number of completed refreshes in this view.")
(defvar-local harness-table--actions nil "Bound row actions for this view.")
(defvar-local harness-table--general nil "Commands available even with no rows.")
(defvar-local harness-table--views nil "Tables opened by this buffer.")

(defun harness-table--close ()
  "Release this owner's generated tables."
  (dolist (pair harness-table--views)
    (when (buffer-live-p (cdr pair))
      (with-current-buffer (cdr pair)
        (when (derived-mode-p 'harness-table-mode) (kill-buffer (current-buffer))))))
  (setq harness-table--views nil))

(defun harness-table-refresh (&rest _)
  "Read rows from the live owner without moving focus."
  (unless (buffer-live-p harness-table-owner) (user-error "Source closed"))
  (let ((fn harness-table--source)
        (id (tabulated-list-get-id)))
    (let* ((rows (with-current-buffer harness-table-owner (funcall fn)))
           (size harness-table-page-size)
           (i (and id (not harness-table--jumping)
                   (> (length rows) size) (cl-position id rows :key #'car :test #'equal)))
           (page (harness-ui-page rows (if i (/ i size) harness-table--page) size)))
      (setq harness-table--count (length rows)
            harness-table--page (cadr page)
            tabulated-list-entries (car page)))
    (harness-ui-print-rows)
    (cl-incf harness-table--revision)))

(defun harness-table-visible-p (name)
  "Return non-nil if this owner's table NAME is visible."
  (when-let* ((view (cdr (assoc name harness-table--views)))
              ((buffer-live-p view)))
    (get-buffer-window view t)))

(defun harness-table-update (name)
  "Refresh NAME in the background if the current buffer owns it."
  (let ((view (cdr (assoc name harness-table--views))))
    (when (buffer-live-p view)
      (with-current-buffer view
        (when (derived-mode-p 'harness-table-mode)
          (harness-table-refresh))))))

(defun harness-table--run (fn general)
  "Run FN after checking row identity, or pass nil for GENERAL commands."
  (let ((id (unless general (or (tabulated-list-get-id) (user-error "Choose a row"))))
        (revision harness-table--revision)
        (source harness-table--source)
        (view (current-buffer)))
    (unless (buffer-live-p harness-table-owner) (user-error "Source closed"))
    (with-current-buffer harness-table-owner
      (unless (or general (assoc id (funcall source))) (user-error "Row changed.  Press g to refresh"))
      (funcall fn id))
    (when (buffer-live-p view)
      (with-current-buffer view
        (when (and (eq source harness-table--source)
                   (= revision harness-table--revision))
          (harness-table-refresh))))))

(define-derived-mode harness-table-mode harness-ui-rows-mode "Harness table"
  "Inspect rows and use the local action panel."
  (setq-local revert-buffer-function #'harness-table-refresh
              harness-ui-actions
              (lambda ()
                (append (and (tabulated-list-get-id) harness-table--actions)
                        (when (> harness-table--count harness-table-page-size)
                          (list (cons "Previous page" (key-binding "[")) (cons "Next page" (key-binding "]"))))
                        harness-table--general
                        '(("Refresh" . revert-buffer) ("Close" . quit-window))))))

(defun harness-table-open (name columns source actions &optional same-window)
  "Open an owned read-only table NAME with COLUMNS and rows from SOURCE.
Each entry from SOURCE is (ID VECTOR) as in `tabulated-list-mode'.
Each element of ACTIONS is (KEY LABEL FUNCTION).  FUNCTION receives the
selected ID in the source buffer.  A fourth element, the symbol ALWAYS,
enables a command without a row and passes nil.  With SAME-WINDOW,
use the selected window.  Use unique stable IDs without secrets."
  (let* ((owner (current-buffer))
         (slot (assoc name harness-table--views))
         (view (or (and (buffer-live-p (cdr slot)) (cdr slot))
                   (generate-new-buffer (format "*%s · %s*" name (buffer-name))))))
    (setf (alist-get name harness-table--views nil nil #'equal) view)
    (add-hook 'kill-buffer-hook #'harness-table--close nil t)
    (add-hook 'change-major-mode-hook #'harness-table--close nil t)
    (with-current-buffer view
      (harness-table-mode)
      (setq harness-table-owner owner harness-table--source source
            tabulated-list-format (copy-tree columns t))
      (let ((map (make-sparse-keymap)) hints)
        (set-keymap-parent map harness-table-mode-map)
        (define-key map "[" (lambda () (interactive) (harness-table-page -1)))
        (define-key map "]" (lambda () (interactive) (harness-table-page 1)))
        (dolist (action actions)
          (let* ((key (nth 0 action)) (label (nth 1 action)) (fn (nth 2 action))
                 (general (eq (nth 3 action) 'always))
                 (cmd (lambda () (interactive) (harness-table--run fn general))))
            (define-key map (kbd key) cmd)
            (if general (push (cons label cmd) harness-table--general)
              (push (cons label cmd) harness-table--actions))
            (push (list key label cmd) hints)))
        (use-local-map map)
        (setq harness-table--actions (nreverse harness-table--actions)
              mode-line-format
              (list '(:eval (when (> harness-table--count harness-table-page-size)
                              (format " [ %d/%d ] " (1+ harness-table--page)
                                      (ceiling harness-table--count harness-table-page-size))))
                    (harness-ui-bar
                     (append '(("?" "actions" harness-ui-choose))
                       (nreverse hints) '(("g" "refresh" revert-buffer) ("q" "back" quit-window)))))))
      (tabulated-list-init-header)
      (harness-table-refresh))
    (if same-window (pop-to-buffer-same-window view) (pop-to-buffer view))
    view))

(provide 'harness-table)
;;; harness-table.el ends here
