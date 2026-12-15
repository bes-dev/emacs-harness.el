;;; harness-ade-outbox.el --- Addressed drafts and per-recipient delivery -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Addressed drafts and per-recipient delivery.  Loaded by the application entry point.
;;; Code:

(require 'harness-ade-state)
(require 'harness-delivery)
(require 'harness-review)
(require 'harness-table)

(defvar harness-ade-delivery-change-hook nil "Run in a draft when a delivery changes.")
(defvar-local harness-ade-checkpoint--copy nil "Original recovery record for a text-only draft.")
(defvar-local harness-ade--recipients nil "Frozen buffer and session identities for this draft.")

(defvar-local harness-ade--addresses nil "Frozen aliases matching recipient numbers.")
(defvar-local harness-ade--addressed nil "Require explicit addressing in this draft.")
(defvar-local harness-ade--deliveries nil "Recipient identities and delivery receipts.")
(defvar-local harness-ade--sent-tick nil "Revision submitted for this draft.")
(defvar-local harness-ade--draft-header nil "Original recipient header.")

(defun harness-ade--destinations (text)
  "Return (TARGETS . BODY) for the leading addresses of TEXT."
  (if (not harness-ade--addressed) (cons harness-ade--recipients text)
    (let ((case-fold-search nil) targets all)
      (while (string-match "\\`@\\([^ \t\n]+\\)\\(?:[ \t\n]+\\|\\'\\)" text)
        (let ((token (match-string 1 text)))
          (setq text (substring text (match-end 0)))
          (cond
           ((equal token "all") (setq all t))
           ((string-match-p "\\`[1-9][0-9]*\\'" token)
            (let ((n (string-to-number token)))
              (unless (<= n (length harness-ade--recipients)) (user-error "Unknown recipient @%s" token))
              (cl-pushnew (nth (1- n) harness-ade--recipients) targets)))
           (t
            (unless (= 1 (cl-count token harness-ade--addresses :test #'equal))
              (user-error "Unknown or ambiguous @%s.  Use C-c C-t" token))
            (cl-pushnew (nth (cl-position token harness-ade--addresses :test #'equal)
                             harness-ade--recipients) targets)))))
      (when (and all targets) (user-error "Use @all on its own"))
      (unless (or all targets) (user-error "Start with @1, @2 or @all"))
      (cons (if all harness-ade--recipients (nreverse targets)) text))))

(defun harness-ade-address ()
  "Insert a numbered recipient from the complete list."
  (interactive)
  (unless harness-ade--addressed (user-error "This is a fixed group draft"))
  (let* ((choices (cl-loop for (buf _) in harness-ade--recipients for i from 1
                           collect (cons (format "@%d  %s" i (harness-ade-display-name buf)) i)))
         (choice (completing-read "Add recipient: " choices nil t)))
    (let ((address (format "@%d " (or (cdr (assoc choice choices))
                                      (user-error "Pick a recipient"))))
          (pos (point)))
      (goto-char (point-min))
      (insert address)
      (goto-char (+ pos (length address))))))

(defun harness-ade--outcome (target)
  "Return the current state of TARGET for this draft."
  (when-let* ((receipt (cdr (assoc target harness-ade--deliveries))))
    (harness-delivery-state receipt)))

(defun harness-ade--outbox-rows ()
  "Summarize in-memory drafts without displaying message bodies."
  (cl-loop for buf in (buffer-list)
           when (and (eq (buffer-local-value 'major-mode buf) 'harness-ade-compose-mode)
                     (or (buffer-local-value 'harness-ade--recipients buf)
                         (and (local-variable-p 'harness-ade-checkpoint--copy buf)
                              (buffer-local-value 'harness-ade-checkpoint--copy buf))))
           collect
           (with-current-buffer buf
             (let* ((states (mapcar (lambda (pair) (harness-delivery-state (cdr pair)))
                                    harness-ade--deliveries))
                    (pending (cl-count 'pending states))
                    (check (- (length states) pending (cl-count 'done states))))
               (list buf
                     (vector (cond ((> check 0) (format "%d to check" check))
                                   ((> pending 0) (format "%d pending" pending))
                                   ((bound-and-true-p harness-ade-checkpoint--copy) "Copy only")
                                   (t "Draft"))
                             (buffer-name)
                             (mapconcat (lambda (pair) (harness-ade-display-name (car pair)))
                                        (or (mapcar #'car harness-ade--deliveries)
                                            harness-ade--recipients) ", ")))))))

(defun harness-ade-outbox ()
  "Browse pending group deliveries and hidden drafts in this editor."
  (interactive)
  (harness-table-open
   "ADE outbox" [("State" 14 t) ("Draft" 28 t) ("Recipients" 0 nil)]
   #'harness-ade--outbox-rows
   '(("RET" "Open draft" pop-to-buffer)
     ("s" "Delivery status" harness-ade--inspect-delivery))))

(defun harness-ade--inspect-delivery (draft)
  "Inspect the delivery attempts for DRAFT."
  (with-current-buffer draft (harness-ade-delivery-status)))


(defun harness-ade-delivery-status ()
  "Show each recipient's current delivery outcome."
  (interactive)
  (unless harness-ade--deliveries (user-error "No submission yet"))
  (let ((entries harness-ade--deliveries))
    (harness-table-open
   "ADE delivery" [("Outcome" 12 nil) ("Chat" 25 nil) ("Details" 0 nil)]
   (lambda ()
     (cl-loop for (target . receipt) in entries
              collect
              (list target (vector
                            (symbol-name (harness-delivery-state receipt))
                            (harness-ade-display-name (car target))
                            (replace-regexp-in-string
                             "[\r\n]+" " "
                             (or (harness-delivery-reason receipt) ""))))))
   '(("RET" "Visit" harness-ade-visit-recipient)))))

(defun harness-ade-visit-recipient (target)
  "Visit the original chat for TARGET if still available."
  (unless (and (buffer-live-p (car target))
               (equal (cadr target) (harness-chat-id (car target))))
    (user-error "Conversation closed or changed"))
  (pop-to-buffer (car target)))

(defun harness-ade--delivery-update (draft)
  "Update DRAFT without selecting it or deleting later edits."
  (when (buffer-live-p draft)
    (with-current-buffer draft
      (let* ((states (mapcar (lambda (entry) (harness-delivery-state (cdr entry)))
                             harness-ade--deliveries))
             (count (length states))
             (done (cl-count 'done states))
             (pending (cl-count 'pending states))
             (check (- count done pending)))
        (setq header-line-format
              (format " %d/%d done · %d pending · %d to check · C-c C-s status"
                      done count pending check))
        (run-hooks 'harness-ade-delivery-change-hook)
        (harness-review-changed)
        (harness-table-update "ADE delivery")
        (force-mode-line-update)
        (when (and (> count 0) (= done count))
          (setq harness-ade--deliveries nil header-line-format harness-ade--draft-header)
          (when (= harness-ade--sent-tick (buffer-chars-modified-tick))
            (set-buffer-modified-p nil)
            (if (or (get-buffer-window draft t)
                    (harness-table-visible-p "ADE delivery"))
                (progn (erase-buffer) (set-buffer-modified-p nil))
              (kill-buffer draft))))))))

(defun harness-ade-send ()
  "Confirm submission.  Keep the draft until every recipient finishes."
  (interactive)
  (let* ((parsed (harness-ade--destinations
                  (string-trim (buffer-substring-no-properties (point-min) (point-max)))))
         (text (cdr parsed))
         (targets (seq-remove (lambda (target)
                                (memq (harness-ade--outcome target) '(done pending)))
                              (car parsed)))
         (draft (current-buffer))
         (tick (buffer-chars-modified-tick))
         (uncertain (seq-some (lambda (target) (eq (harness-ade--outcome target) 'unknown)) targets)))
    (when (string-blank-p text) (user-error "Empty message"))
    (unless targets (user-error "No remaining recipients"))
    (when (and harness-ade--deliveries
               (not (equal (mapcar #'car harness-ade--deliveries) (car parsed))))
      (user-error "Recipients changed.  Start a separate draft for a different group"))
    (cl-labels ((check (target)
                  (unless (equal target (harness-ade--recipient (car target)))
                    (user-error "Destination changed.  Reopen this draft"))))
      (mapc #'check targets)
      (when (yes-or-no-p
             (format "%sSend to %s? "
                     (if uncertain "Delivery unknown. This may repeat work. " "")
                     (mapconcat (lambda (target) (harness-ade-display-name (car target))) targets ", ")))
        (unless (= tick (buffer-chars-modified-tick)) (user-error "Draft changed.  Review again"))
        (mapc #'check targets)
        (unless harness-ade--deliveries
          (setq harness-ade--draft-header header-line-format
                harness-ade--deliveries
                (mapcar (lambda (target) (cons target (harness-delivery-create)))
                        (car parsed))))
        (setq harness-ade--sent-tick tick)
        (dolist (target targets)
          (let ((receipt
                 (condition-case err
                     (progn
                       (check target)
                       (harness-chat-submit (car target) text))
                   (error (harness-delivery-finish
                           (harness-delivery-create) 'failed (error-message-string err))))))
            (setcdr (assoc target harness-ade--deliveries) receipt)))
        (let ((problem (seq-some (lambda (target)
                                   (memq (harness-ade--outcome target) '(failed cancelled unknown)))
                                 targets)))
          (unless problem (quit-window nil (selected-window)))
          (dolist (entry (buffer-local-value 'harness-ade--deliveries draft))
            (let ((receipt (cdr entry)))
              (when (and (member (car entry) targets)
                         (eq (harness-delivery-state receipt) 'pending))
                (harness-delivery-watch
                 receipt (lambda (_) (harness-ade--delivery-update draft))))))
          (harness-ade--delivery-update draft)
          (when problem (message "Delivery incomplete. Draft retained · C-c C-s status")))))))

(defvar harness-ade-compose-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'harness-ade-send)
    (define-key map (kbd "C-c C-k") #'quit-window)
    map)
  "Keys for group drafts.")

(define-key harness-ade-compose-mode-map (kbd "C-c C-s") #'harness-ade-delivery-status)
(define-key harness-ade-compose-mode-map (kbd "C-c C-t") #'harness-ade-address)
(define-key harness-ade-compose-mode-map (kbd "C-c ?") #'harness-ui-choose)

(defun harness-ade--delivery-reviews ()
  "Expose unsuccessful group deliveries for inspection."
  (cl-loop for (target . receipt) in harness-ade--deliveries
           for state = (harness-delivery-state receipt)
           when (memq state '(failed cancelled unknown))
           collect (harness-review-item
                    :id (list harness-ade--sent-tick target state) :kind 'delivery
                    :title (format "%s · %s" (harness-ade-display-name (car target)) state)
                    :detail (harness-delivery-reason receipt)
                    :visit (lambda () (message "C-c C-s to inspect delivery outcomes")))))

(define-derived-mode harness-ade-compose-mode text-mode "Group draft"
  "Prepare a message for explicit, confirmed recipients."
  (harness-review-register #'harness-ade--delivery-reviews)
  (setq-local mode-line-format
              '(:eval (harness-ui-hints
                       (max 1 (- (window-body-width) 3)) "C-c ?"
                       (append '("C-c C-c confirm" "C-c C-k hide")
                               (when harness-ade--addressed '("C-c C-t address")))))
              harness-ui-actions
              (lambda ()
                (append (when harness-ade--deliveries '(("Delivery status" . harness-ade-delivery-status)))
                        (when harness-ade--addressed '(("Add recipient" . harness-ade-address)))
                        (when (and harness-ade--recipients (not (string-blank-p (buffer-string))))
                          '(("Confirm and send to group" . harness-ade-send)))
                        '(("Hide draft" . quit-window)))))
  (visual-line-mode 1))

(defun harness-ade-compose ()
  "Write to the marked chats in a dedicated draft."
  (interactive)
  (unless harness-ade--marks (user-error "Mark recipients with m"))
  (let* ((targets (mapcar #'harness-ade--recipient harness-ade--marks))
         (names (mapconcat (lambda (target) (harness-ade-display-name (car target))) targets ", "))
         (name (format "*ADE draft: %s*" names))
         (buf (or (seq-find
                   (lambda (candidate)
                     (with-current-buffer candidate
                       (and (derived-mode-p 'harness-ade-compose-mode)
                            (string-prefix-p "*ADE draft: " (buffer-name))
                            (equal harness-ade--recipients targets))))
                   (buffer-list))
                  (generate-new-buffer name))))
    (with-current-buffer buf
      (unless (derived-mode-p 'harness-ade-compose-mode) (harness-ade-compose-mode))
      (when (and harness-ade--recipients (not (equal harness-ade--recipients targets)))
        (user-error "A draft for different sessions is still open"))
      (setq harness-ade--recipients targets)
      (unless harness-ade--deliveries
        (setq-local header-line-format
                    (harness-ui-format (concat " C-c ? actions · C-c C-c send · C-c C-k hide · " names)))))
    (pop-to-buffer buf)))

(provide 'harness-ade-outbox)
;;; harness-ade-outbox.el ends here
