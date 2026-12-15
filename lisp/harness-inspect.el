;;; harness-inspect.el --- Local context inventory -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Providers describe visible context and capabilities.  Opening the
;; inventory never starts a model or requests a remote transcript.
;;; Code:

(require 'cl-lib)
(require 'harness-table)

(defvar-local harness-inspect-owner nil "Optional owning buffer for a companion view.")

(defvar-local harness-inspect-functions nil
  "Local functions returning context items for this buffer.")

(cl-defstruct (harness-context-item (:constructor harness-context-item))
  "One local context entry.  PREVIEW is text or a lazy function.
REMOVE is a local action or nil.  ID must be stable and contain no content."
  id scope name chars preview remove)

(defun harness-inspect-items ()
  "Collect local context descriptions without evaluating previews."
  (let (entries)
    (run-hook-wrapped 'harness-inspect-functions
                      (lambda (fn)
                        (dolist (item (funcall fn)) (push item entries))
                        nil))
    (nreverse entries)))

(defun harness-inspect--item (id)
  "Resolve ID again before preview or removal."
  (or (cl-find id (harness-inspect-items) :key #'harness-context-item-id :test #'equal)
      (user-error "Context changed.  Press g to refresh")))

(defun harness-inspect-preview (id)
  "Show local details of ID without opening referenced paths."
  (let* ((item (harness-inspect--item id))
         (preview (harness-context-item-preview item))
         (text (if (functionp preview) (funcall preview) preview)))
    (with-help-window "*Harness context preview*"
      (princ (format "%s · %s\n\n" (harness-context-item-scope item)
                     (harness-context-item-name item)))
      (princ (substring-no-properties (or text "No local preview."))))))

(defun harness-inspect-remove (id)
  "Detach ID only when the owner explicitly permits removal."
  (let ((fn (harness-context-item-remove (harness-inspect--item id))))
    (unless fn (user-error "Informational entry.  Only explicit attachments can be detached"))
    (funcall fn)
    (force-mode-line-update t)))

(defun harness-inspect--rows ()
  "Render disclosure categories, size and names as plain text."
  (cl-loop for entry in (harness-inspect-items)
           collect
           (list (harness-context-item-id entry)
                 (vector (harness-context-item-scope entry)
                         (format "%s" (or (harness-context-item-chars entry) ""))
                         (replace-regexp-in-string
                          "[\r\n\t]" " " (harness-context-item-name entry))))))

;;;###autoload
(defun harness-inspect-context ()
  "Inspect local context and available tools for this buffer."
  (interactive)
  (let ((source (or harness-inspect-owner (current-buffer))))
    (unless (buffer-live-p source) (user-error "Source closed"))
    (with-current-buffer source
      (unless harness-inspect-functions (user-error "No context provider for this view"))
      (harness-table-open
       "Harness context" [("Scope" 12 nil) ("Chars" 8 nil) ("Item" 0 nil)]
       #'harness-inspect--rows
       '(("RET" "Preview" harness-inspect-preview)
         ("d" "Detach" harness-inspect-remove))))))

(provide 'harness-inspect)
;;; harness-inspect.el ends here
