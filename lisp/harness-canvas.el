;;; harness-canvas.el --- What an agent shows that stays and updates -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; A conversation scrolls; some things should not.  The agent shows an
;; item on the canvas of its conversation, a buffer below it, and shows
;; it again under the same id to change it in place: progress, steps, a
;; table, Markdown or a diff.  Finished progress and steps leave after a
;; while unless kept.  Buttons on an item put a prompt in the
;; conversation, and comments on lines go back to the agent as a review.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'diff-mode)
(require 'harness-ui)
(require 'harness-markdown)

(declare-function harness-chat-draft "harness-chat-state" (buffer text))
(declare-function harness-chat-submit "harness-chat-session"
                  (buffer text &optional shown from-input))

(defcustom harness-canvas-linger 10
  "Seconds finished progress and steps stay on the canvas; nil keeps them."
  :type '(choice number (const nil)) :group 'harness)

(defvar harness-canvas-change-hook nil
  "Functions called with the owner conversation after its canvas changes.")
(defvar-local harness-canvas--owner nil "The conversation this canvas belongs to.")
(defvar-local harness-canvas--items nil "Items shown, oldest first, as (ID . SPEC).")
(defvar-local harness-canvas--notes nil "Comments not sent yet, newest first: (ID LINE TEXT).")

(defvar harness-canvas-mode-map
  (let ((map (make-sparse-keymap)))
    (dolist (binding '(("c" . harness-canvas-comment) ("C-c C-c" . harness-canvas-send-comments)
                       ("k" . harness-canvas-keep) ("x" . harness-canvas-remove)
                       ("w" . harness-markdown-copy) ("TAB" . forward-button)
                       ("<backtab>" . backward-button)))
      (define-key map (kbd (car binding)) (cdr binding)))
    map)
  "Keymap for the canvas of a conversation.")

(define-derived-mode harness-canvas-mode special-mode "Canvas"
  "What the agent of a conversation shows; it stays and updates in place.
\\{harness-canvas-mode-map}"
  (setq-local truncate-lines t
              revert-buffer-function (lambda (&rest _) (harness-canvas--draw)))
  (harness-ui-no-line-numbers))

(defun harness-canvas--name (owner)
  "Return the name of the canvas of OWNER."
  (format "*Canvas · %s*" (string-trim (buffer-name owner) "\\*" "\\*")))

(defun harness-canvas-buffer (owner)
  "Return the canvas of OWNER, a conversation buffer, making it if need be."
  (let ((name (harness-canvas--name owner)))
    (or (get-buffer name)
        (let ((canvas (get-buffer-create name)))
          (with-current-buffer canvas
            (harness-canvas-mode)
            (setq harness-canvas--owner owner))
          (with-current-buffer owner
            (add-hook 'kill-buffer-hook (lambda () (when (buffer-live-p canvas) (kill-buffer canvas)))
                      nil t))
          canvas))))

(defun harness-canvas-items (owner)
  "Return the items on the canvas of OWNER, as (ID . SPEC), oldest first."
  (when-let* ((canvas (get-buffer (harness-canvas--name owner))))
    (buffer-local-value 'harness-canvas--items canvas)))

(defun harness-canvas-insert (owner spec)
  "Insert the body of SPEC as the canvas of OWNER draws it."
  (let ((harness-canvas--owner owner)) (harness-canvas--body spec)))

(defun harness-canvas--finished-p (spec)
  "Return non-nil when SPEC is finished: full progress, or every step done."
  (pcase (plist-get spec :kind)
    ("progress" (let ((done (plist-get spec :done)) (total (plist-get spec :total)))
                  (and (numberp done) (numberp total) (>= done total))))
    ("steps" (let ((steps (append (plist-get spec :steps) nil)))
               (and steps (cl-every (lambda (step) (equal (plist-get step :status) "completed"))
                                    steps))))))

(defun harness-canvas-show (owner spec)
  "Show SPEC on the canvas of OWNER and return what the agent is told.
SPEC is a plist with `:id' and `:kind'; the same id replaces what it
showed, and the kind \"remove\" takes it away."
  (let ((canvas (harness-canvas-buffer owner))
        (id (or (plist-get spec :id) (error "An item needs an id"))))
    (with-current-buffer canvas
      (setq harness-canvas--items (assoc-delete-all id harness-canvas--items))
      (unless (equal (plist-get spec :kind) "remove")
        (setq harness-canvas--items (nconc harness-canvas--items (list (cons id spec))))
        (when (and harness-canvas-linger (harness-canvas--finished-p spec))
          (run-at-time harness-canvas-linger nil #'harness-canvas--expire canvas id spec)))
      (harness-canvas--draw))
    (when-let* ((window (get-buffer-window owner)))
      (unless (get-buffer-window canvas)
        (with-selected-window window
          (display-buffer canvas `((display-buffer-below-selected)
                                   (window-height . ,(lambda (w) (fit-window-to-buffer
                                                                  w (/ (frame-height) 3))))
                                   (inhibit-same-window . t))))))
    (format "Shown on the canvas as %s." id)))

(defun harness-canvas--expire (canvas id spec)
  "Take item ID off CANVAS unless it changed from SPEC or was kept."
  (when (buffer-live-p canvas)
    (with-current-buffer canvas
      (when (and (eq (cdr (assoc id harness-canvas--items)) spec)
                 (not (plist-get spec :kept)))
        (setq harness-canvas--items (assoc-delete-all id harness-canvas--items))
        (harness-canvas--draw)))))

(defun harness-canvas--table (columns rows)
  "Insert ROWS under COLUMNS, each a sequence of cells, in aligned columns."
  (let* ((cells (lambda (row) (mapcar (lambda (cell) (format "%s" (or cell ""))) row)))
         (all (mapcar cells (cons columns (append rows nil))))
         (widths (apply #'cl-mapcar (lambda (&rest column) (apply #'max (mapcar #'string-width column)))
                        all))
         (line (lambda (row) (string-join (cl-mapcar (lambda (cell width)
                                                       (truncate-string-to-width cell width nil ?\s))
                                                     row widths)
                                          "  "))))
    (when (and columns (> (length columns) 0))
      (insert (propertize (funcall line (car all)) 'face 'bold) "\n"
              (propertize (string-join (mapcar (lambda (w) (make-string w ?─)) widths) "  ")
                          'face 'harness-markdown-rule)
              "\n"))
    (dolist (row (if (> (length columns) 0) (cdr all) all))
      (insert (funcall line row) "\n"))))

(defun harness-canvas--body (spec)
  "Insert the body of SPEC."
  (let ((text (or (plist-get spec :text) "")))
    (pcase (plist-get spec :kind)
      ("progress"
       (let ((done (plist-get spec :done)) (total (plist-get spec :total)))
         (insert (if (and (integerp done) (integerp total) (<= 0 done total) (> total 0))
                     (harness-ui-meter done total)
                   "…")
                 (if (string-empty-p text) "" (concat "  " text)) "\n")))
      ("steps"
       (seq-doseq (step (plist-get spec :steps))
         (insert (pcase (plist-get step :status)
                   ("completed" (propertize "✓" 'face 'success))
                   ("in_progress" (propertize "▸" 'face 'warning))
                   ("failed" (propertize "✗" 'face 'error))
                   (_ (propertize "◦" 'face 'shadow)))
                 " " (or (plist-get step :text) "") "\n")))
      ("table" (harness-canvas--table (plist-get spec :columns) (plist-get spec :rows)))
      ("diff"
       (dolist (line (split-string text "\n"))
         (insert (propertize line 'face (cond ((string-prefix-p "@@" line) 'diff-hunk-header)
                                              ((string-prefix-p "+" line) 'diff-added)
                                              ((string-prefix-p "-" line) 'diff-removed)))
                 "\n")))
      (_
       (let ((start (point)) fence)
         (insert text "\n")
         (save-excursion
           (goto-char start)
           (while (< (point) (point-max))
             (setq fence (harness-markdown-line (point) (line-end-position) fence
                                                (with-current-buffer harness-canvas--owner
                                                  default-directory)
                                                ""))
             (forward-line 1))))))))

(defun harness-canvas--draw ()
  "Draw every item again, keeping point on the item it was on."
  (run-hook-with-args 'harness-canvas-change-hook harness-canvas--owner)
  (let ((inhibit-read-only t)
        (at (get-text-property (point) 'harness-canvas-id))
        (line (- (line-number-at-pos)
                 (line-number-at-pos (or (previous-single-property-change
                                          (min (1+ (point)) (point-max)) 'harness-canvas-id)
                                         (point-min))))))
    (erase-buffer)
    (pcase-dolist (`(,id . ,spec) harness-canvas--items)
      (let ((start (point)))
        (insert (propertize (or (plist-get spec :title) id) 'face 'bold) "\n")
        (harness-canvas--body spec)
        (seq-doseq (action (plist-get spec :actions))
          (insert-text-button (plist-get action :label)
                              'action (let ((prompt (plist-get action :prompt))
                                            (send (eq (plist-get action :send) t)))
                                        (lambda (_) (harness-canvas--act prompt send))))
          (insert "  "))
        (unless (bolp) (insert "\n"))
        (pcase-dolist (`(,note-id ,text ,comment) (reverse harness-canvas--notes))
          (when (equal note-id id)
            (insert (propertize (format "✎ %s — %s\n" (string-trim text) comment)
                                'face 'harness-markdown-quote))))
        (insert "\n")
        (put-text-property start (point) 'harness-canvas-id id)))
    (goto-char (or (and at (text-property-any (point-min) (point-max) 'harness-canvas-id at))
                   (point-min)))
    (when at (forward-line (max 0 line)))))

(defun harness-canvas--act (prompt send)
  "Put PROMPT in the conversation of this canvas; with SEND, send it."
  (let ((owner harness-canvas--owner))
    (unless (buffer-live-p owner) (user-error "The conversation is gone"))
    (if send
        (harness-chat-submit owner prompt)
      (harness-chat-draft owner prompt)
      (pop-to-buffer owner))))

(defun harness-canvas--item ()
  "Return the id of the item at point, or signal."
  (or (get-text-property (point) 'harness-canvas-id) (user-error "No item here")))

(defun harness-canvas-comment (comment)
  "Leave COMMENT on the line at point, for the agent to read with the others."
  (interactive (list (read-string "◆ Comment: ")))
  (push (list (harness-canvas--item)
              (buffer-substring-no-properties (line-beginning-position) (line-end-position))
              comment)
        harness-canvas--notes)
  (harness-canvas--draw))

(defun harness-canvas-send-comments ()
  "Put the comments left on this canvas in the conversation, as one review."
  (interactive)
  (unless harness-canvas--notes (user-error "No comments yet — c leaves one"))
  (let ((review (mapconcat (pcase-lambda (`(,id ,line ,comment))
                             (format "- %s, on `%s`: %s" id (string-trim line) comment))
                           (reverse harness-canvas--notes) "\n")))
    (setq harness-canvas--notes nil)
    (harness-canvas--draw)
    (harness-canvas--act (concat "Review comments:\n" review) nil)))

(defun harness-canvas-keep ()
  "Keep the item at point when it is finished."
  (interactive)
  (plist-put (cdr (assoc (harness-canvas--item) harness-canvas--items)) :kept t)
  (message "◆ kept"))

(defun harness-canvas-remove ()
  "Take the item at point off the canvas."
  (interactive)
  (setq harness-canvas--items (assoc-delete-all (harness-canvas--item) harness-canvas--items))
  (harness-canvas--draw))

(provide 'harness-canvas)
;;; harness-canvas.el ends here
