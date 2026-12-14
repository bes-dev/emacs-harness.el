;;; emacs-harness-inspect.el --- Local context inventory -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Providers describe visible context and capabilities.  Opening the
;; inventory never starts a model or requests a remote transcript.
;;; Code:

(require 'cl-lib)
(require 'emacs-harness-table)

(defvar-local emacs-harness-inspect-owner nil "Optional owning buffer for a companion view.")

(defvar-local emacs-harness-inspect-functions nil
  "Local functions returning context items for this buffer.")

(cl-defstruct (emacs-harness-context-item (:constructor emacs-harness-context-item))
  "One local context entry.  PREVIEW is text or a lazy function.
REMOVE is a local action or nil.  ID must be stable and contain no content."
  id scope name chars preview remove)

(defun emacs-harness-inspect-items ()
  "Collect local context descriptions without evaluating previews."
  (let (entries)
    (run-hook-wrapped 'emacs-harness-inspect-functions
                      (lambda (fn)
                        (dolist (item (funcall fn)) (push item entries))
                        nil))
    (nreverse entries)))

(defun emacs-harness-inspect--item (id)
  "Resolve ID again before preview or removal."
  (or (cl-find id (emacs-harness-inspect-items) :key #'emacs-harness-context-item-id :test #'equal)
      (user-error "Context changed.  Press g to refresh")))

(defun emacs-harness-inspect-preview (id)
  "Show local details of ID without opening referenced paths."
  (let* ((item (emacs-harness-inspect--item id))
         (preview (emacs-harness-context-item-preview item))
         (text (if (functionp preview) (funcall preview) preview)))
    (with-help-window "*Harness context preview*"
      (princ (format "%s · %s\n\n" (emacs-harness-context-item-scope item)
                     (emacs-harness-context-item-name item)))
      (princ (substring-no-properties (or text "No local preview."))))))

(defun emacs-harness-inspect-remove (id)
  "Detach ID only when the owner explicitly permits removal."
  (let ((fn (emacs-harness-context-item-remove (emacs-harness-inspect--item id))))
    (unless fn (user-error "Informational entry.  Only explicit attachments can be detached"))
    (funcall fn)
    (force-mode-line-update t)))

(defun emacs-harness-inspect--rows ()
  "Render disclosure categories, size and names as plain text."
  (cl-loop for entry in (emacs-harness-inspect-items)
           collect
           (list (emacs-harness-context-item-id entry)
                 (vector (emacs-harness-context-item-scope entry)
                         (format "%s" (or (emacs-harness-context-item-chars entry) ""))
                         (replace-regexp-in-string
                          "[\r\n\t]" " " (emacs-harness-context-item-name entry))))))

;;;###autoload
(defun emacs-harness-inspect-context ()
  "Inspect local context and available tools for this buffer."
  (interactive)
  (let ((source (or emacs-harness-inspect-owner (current-buffer))))
    (unless (buffer-live-p source) (user-error "Source closed"))
    (with-current-buffer source
      (unless emacs-harness-inspect-functions (user-error "No context provider for this view"))
      (emacs-harness-table-open
       "Harness context" [("Scope" 12 nil) ("Chars" 8 nil) ("Item" 0 nil)]
       #'emacs-harness-inspect--rows
       '(("RET" "Preview" emacs-harness-inspect-preview)
         ("d" "Detach" emacs-harness-inspect-remove))))))

(provide 'emacs-harness-inspect)
;;; emacs-harness-inspect.el ends here
