;;; emacs-harness-table.el --- Keyboard tables with stable row actions -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; The caller owns row identity, content and actions.  A table only
;; renders local data.  Async clients refresh it when new data arrives.

;;; Code:

(require 'cl-lib)
(require 'tabulated-list)
(require 'emacs-harness-ui)

(defvar-local emacs-harness-table-owner nil "Source buffer of this view.")
(defvar-local emacs-harness-table--source nil "Function producing tabulated entries.")
(defvar emacs-harness-table--jumping nil "Explicit navigation overrides automatic row tracking.")
(defvar-local emacs-harness-table--page 0 "Current zero-based table page.")
(defvar-local emacs-harness-table--count 0 "Total rows in the current snapshot.")
(defconst emacs-harness-table-page-size 250 "Maximum rendered rows per table page.")

(defun emacs-harness-table-page (step)
  "Move STEP pages, preserving the local owner and actions."
  (let ((to (+ emacs-harness-table--page step)))
    (unless (and (>= to 0) (< (* to emacs-harness-table-page-size) emacs-harness-table--count))
      (user-error "No more pages"))
    (setq emacs-harness-table--page to)
    (goto-char (point-min))
    (let ((emacs-harness-table--jumping t)) (emacs-harness-table-refresh))
    (goto-char (point-min))))

(defun emacs-harness-table-locate (id)
  "Visit ID even if the row is outside the rendered page."
  (let* ((fn emacs-harness-table--source)
         (rows (with-current-buffer emacs-harness-table-owner (funcall fn)))
         (i (cl-position id rows :key #'car :test #'equal)))
    (unless i (user-error "Row no longer available"))
    (setq emacs-harness-table--page (/ i emacs-harness-table-page-size))
    (let ((emacs-harness-table--jumping t)) (emacs-harness-table-refresh))
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal id (tabulated-list-get-id)))) (forward-line 1))))

(defvar-local emacs-harness-table--revision 0 "Number of completed refreshes in this view.")
(defvar-local emacs-harness-table--actions nil "Bound row actions for this view.")
(defvar-local emacs-harness-table--general nil "Commands available even with no rows.")
(defvar-local emacs-harness-table--views nil "Tables opened by this buffer.")

(defun emacs-harness-table--close ()
  "Release this owner's generated tables."
  (dolist (pair emacs-harness-table--views)
    (when (buffer-live-p (cdr pair))
      (with-current-buffer (cdr pair)
        (when (derived-mode-p 'emacs-harness-table-mode) (kill-buffer (current-buffer))))))
  (setq emacs-harness-table--views nil))

(defun emacs-harness-table-refresh (&rest _)
  "Read rows from the live owner without moving focus."
  (unless (buffer-live-p emacs-harness-table-owner) (user-error "Source closed"))
  (let ((fn emacs-harness-table--source)
        (id (tabulated-list-get-id))
        (line (line-number-at-pos)))
    (let* ((rows (with-current-buffer emacs-harness-table-owner (funcall fn)))
           (size emacs-harness-table-page-size)
           (i (and id (not emacs-harness-table--jumping)
                   (> (length rows) size) (cl-position id rows :key #'car :test #'equal)))
           (page (emacs-harness-ui-page rows (if i (/ i size) emacs-harness-table--page) size)))
      (setq emacs-harness-table--count (length rows)
            emacs-harness-table--page (cadr page)
            tabulated-list-entries (car page)))
    (tabulated-list-print t)
    (cl-incf emacs-harness-table--revision)
    (when (and tabulated-list-entries
               (or (not (tabulated-list-get-id))
                   (and id (not (equal id (tabulated-list-get-id))))))
      (goto-char (point-min))
      (forward-line (1- (min line (length tabulated-list-entries))))
      (unless (tabulated-list-get-id) (emacs-harness-ui-previous-row)))))

(defun emacs-harness-table-visible-p (name)
  "Return non-nil if this owner's table NAME is visible."
  (when-let* ((view (cdr (assoc name emacs-harness-table--views)))
              ((buffer-live-p view)))
    (get-buffer-window view t)))

(defun emacs-harness-table-update (name)
  "Refresh NAME in the background if the current buffer owns it."
  (let ((view (cdr (assoc name emacs-harness-table--views))))
    (when (buffer-live-p view)
      (with-current-buffer view
        (when (derived-mode-p 'emacs-harness-table-mode)
          (emacs-harness-table-refresh))))))

(defun emacs-harness-table--run (fn general)
  "Run FN after checking row identity, or pass nil for GENERAL commands."
  (let ((id (unless general (or (tabulated-list-get-id) (user-error "Choose a row"))))
        (revision emacs-harness-table--revision)
        (source emacs-harness-table--source)
        (view (current-buffer)))
    (unless (buffer-live-p emacs-harness-table-owner) (user-error "Source closed"))
    (with-current-buffer emacs-harness-table-owner
      (unless (or general (assoc id (funcall source))) (user-error "Row changed.  Press g to refresh"))
      (funcall fn id))
    (when (buffer-live-p view)
      (with-current-buffer view
        (when (and (eq source emacs-harness-table--source)
                   (= revision emacs-harness-table--revision))
          (emacs-harness-table-refresh))))))

(define-derived-mode emacs-harness-table-mode tabulated-list-mode "Harness table"
  "Inspect rows and use the local action panel."
  (setq-local emacs-harness-ui-target #'tabulated-list-get-id
              revert-buffer-function #'emacs-harness-table-refresh
              emacs-harness-ui-actions
              (lambda ()
                (append (and (tabulated-list-get-id) emacs-harness-table--actions)
                        (when (> emacs-harness-table--count emacs-harness-table-page-size)
                          (list (cons "Previous page" (key-binding "[")) (cons "Next page" (key-binding "]"))))
                        emacs-harness-table--general
                        '(("Refresh" . revert-buffer) ("Close" . quit-window)))))
  (hl-line-mode 1))

(defun emacs-harness-table-open (name columns source actions &optional same-window)
  "Open an owned read-only table NAME with COLUMNS and rows from SOURCE.
Each entry from SOURCE is (ID VECTOR) as in `tabulated-list-mode'.
Each element of ACTIONS is (KEY LABEL FUNCTION).  FUNCTION receives the
selected ID in the source buffer.  A fourth element, the symbol ALWAYS,
enables a command without a row and passes nil.  With SAME-WINDOW,
use the selected window.  Use unique stable IDs without secrets."
  (let* ((owner (current-buffer))
         (slot (assoc name emacs-harness-table--views))
         (view (or (and (buffer-live-p (cdr slot)) (cdr slot))
                   (generate-new-buffer (format "*%s · %s*" name (buffer-name))))))
    (setf (alist-get name emacs-harness-table--views nil nil #'equal) view)
    (add-hook 'kill-buffer-hook #'emacs-harness-table--close nil t)
    (add-hook 'change-major-mode-hook #'emacs-harness-table--close nil t)
    (with-current-buffer view
      (emacs-harness-table-mode)
      (setq emacs-harness-table-owner owner emacs-harness-table--source source
            tabulated-list-format (copy-tree columns t))
      (let ((map (make-sparse-keymap)) hints)
        (set-keymap-parent map emacs-harness-table-mode-map)
        (emacs-harness-ui-list-keys map #'emacs-harness-ui-next-row #'emacs-harness-ui-previous-row)
        (define-key map "[" (lambda () (interactive) (emacs-harness-table-page -1)))
        (define-key map "]" (lambda () (interactive) (emacs-harness-table-page 1)))
        (dolist (action actions)
          (let* ((key (nth 0 action)) (label (nth 1 action)) (fn (nth 2 action))
                 (general (eq (nth 3 action) 'always))
                 (cmd (lambda () (interactive) (emacs-harness-table--run fn general))))
            (define-key map (kbd key) cmd)
            (if general (push (cons label cmd) emacs-harness-table--general)
              (push (cons label cmd) emacs-harness-table--actions))
            (push (list key label cmd) hints)))
        (use-local-map map)
        (setq emacs-harness-table--actions (nreverse emacs-harness-table--actions)
              mode-line-format
              (list '(:eval (when (> emacs-harness-table--count emacs-harness-table-page-size)
                              (format " [ %d/%d ] " (1+ emacs-harness-table--page)
                                      (ceiling emacs-harness-table--count emacs-harness-table-page-size))))
                    (emacs-harness-ui-bar
                     (append '(("?" "actions" emacs-harness-ui-choose))
                       (nreverse hints) '(("g" "refresh" revert-buffer) ("q" "back" quit-window)))))))
      (tabulated-list-init-header)
      (emacs-harness-table-refresh))
    (if same-window (pop-to-buffer-same-window view) (pop-to-buffer view))
    view))

(provide 'emacs-harness-table)
;;; emacs-harness-table.el ends here
