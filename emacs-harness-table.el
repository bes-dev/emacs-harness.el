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
  (let ((fn emacs-harness-table--source))
    (setq tabulated-list-entries (with-current-buffer emacs-harness-table-owner (funcall fn)))
    (tabulated-list-print t)
    (unless (or (tabulated-list-get-id) (null tabulated-list-entries)) (goto-char (point-min)))))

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
        (source emacs-harness-table--source)
        (view (current-buffer)))
    (unless (buffer-live-p emacs-harness-table-owner) (user-error "Source closed"))
    (with-current-buffer emacs-harness-table-owner
      (unless (or general (assoc id (funcall source))) (user-error "Row changed.  Press g to refresh"))
      (funcall fn id))
    (when (buffer-live-p view)
      (with-current-buffer view (emacs-harness-table-refresh)))))

(define-derived-mode emacs-harness-table-mode tabulated-list-mode "Harness table"
  "Inspect rows and use the local action panel."
  (setq-local emacs-harness-ui-target #'tabulated-list-get-id
              revert-buffer-function #'emacs-harness-table-refresh
              emacs-harness-ui-actions
              (lambda ()
                (append (and (tabulated-list-get-id) emacs-harness-table--actions)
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
              (emacs-harness-ui-bar
               (append '(("?" "actions" emacs-harness-ui-choose))
                       (nreverse hints) '(("g" "refresh" revert-buffer) ("q" "back" quit-window))))))
      (tabulated-list-init-header)
      (emacs-harness-table-refresh))
    (if same-window (pop-to-buffer-same-window view) (pop-to-buffer view))
    view))

(provide 'emacs-harness-table)
;;; emacs-harness-table.el ends here
