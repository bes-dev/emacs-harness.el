;;; emacs-ade-outbox.el --- Addressed drafts and per-recipient delivery -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Addressed drafts and per-recipient delivery.  Loaded by the application entry point.
;;; Code:

(require 'emacs-ade-state)
(require 'emacs-harness-delivery)
(require 'emacs-harness-review)
(require 'emacs-harness-table)

(defvar emacs-ade-delivery-change-hook nil "Run in a draft when a delivery changes.")
(defvar-local emacs-ade-checkpoint--copy nil "Original recovery record for a text-only draft.")
(defvar-local emacs-ade--recipients nil "Frozen buffer and session identities for this draft.")

(defvar-local emacs-ade--addresses nil "Frozen aliases matching recipient numbers.")
(defvar-local emacs-ade--addressed nil "Require explicit addressing in this draft.")
(defvar-local emacs-ade--deliveries nil "Recipient identities and delivery receipts.")
(defvar-local emacs-ade--sent-tick nil "Revision submitted for this draft.")
(defvar-local emacs-ade--draft-header nil "Original recipient header.")

(defun emacs-ade--destinations (text)
  "Return (TARGETS . BODY) for the leading addresses of TEXT."
  (if (not emacs-ade--addressed) (cons emacs-ade--recipients text)
    (let ((case-fold-search nil) targets all)
      (while (string-match "\\`@\\([^ \t\n]+\\)\\(?:[ \t\n]+\\|\\'\\)" text)
        (let ((token (match-string 1 text)))
          (setq text (substring text (match-end 0)))
          (cond
           ((equal token "all") (setq all t))
           ((string-match-p "\\`[1-9][0-9]*\\'" token)
            (let ((n (string-to-number token)))
              (unless (<= n (length emacs-ade--recipients)) (user-error "Unknown recipient @%s" token))
              (cl-pushnew (nth (1- n) emacs-ade--recipients) targets)))
           (t
            (unless (= 1 (cl-count token emacs-ade--addresses :test #'equal))
              (user-error "Unknown or ambiguous @%s.  Use C-c C-t" token))
            (cl-pushnew (nth (cl-position token emacs-ade--addresses :test #'equal)
                             emacs-ade--recipients) targets)))))
      (when (and all targets) (user-error "Use @all on its own"))
      (unless (or all targets) (user-error "Start with @1, @2 or @all"))
      (cons (if all emacs-ade--recipients (nreverse targets)) text))))

(defun emacs-ade-address ()
  "Insert a numbered recipient from the complete list."
  (interactive)
  (unless emacs-ade--addressed (user-error "This is a fixed group draft"))
  (let* ((choices (cl-loop for (buf _) in emacs-ade--recipients for i from 1
                           collect (cons (format "@%d  %s" i (emacs-ade-display-name buf)) i)))
         (choice (completing-read "Add recipient: " choices nil t)))
    (let ((address (format "@%d " (or (cdr (assoc choice choices))
                                      (user-error "Pick a recipient"))))
          (pos (point)))
      (goto-char (point-min))
      (insert address)
      (goto-char (+ pos (length address))))))

(defun emacs-ade--outcome (target)
  "Return the current state of TARGET for this draft."
  (when-let* ((receipt (cdr (assoc target emacs-ade--deliveries))))
    (emacs-harness-delivery-state receipt)))

(defun emacs-ade--outbox-rows ()
  "Summarize in-memory drafts without displaying message bodies."
  (cl-loop for buf in (buffer-list)
           when (and (eq (buffer-local-value 'major-mode buf) 'emacs-ade-compose-mode)
                     (or (buffer-local-value 'emacs-ade--recipients buf)
                         (and (local-variable-p 'emacs-ade-checkpoint--copy buf)
                              (buffer-local-value 'emacs-ade-checkpoint--copy buf))))
           collect
           (with-current-buffer buf
             (let* ((states (mapcar (lambda (pair) (emacs-harness-delivery-state (cdr pair)))
                                    emacs-ade--deliveries))
                    (pending (cl-count 'pending states))
                    (check (- (length states) pending (cl-count 'done states))))
               (list buf
                     (vector (cond ((> check 0) (format "%d to check" check))
                                   ((> pending 0) (format "%d pending" pending))
                                   ((bound-and-true-p emacs-ade-checkpoint--copy) "Copy only")
                                   (t "Draft"))
                             (buffer-name)
                             (mapconcat (lambda (pair) (emacs-ade-display-name (car pair)))
                                        (or (mapcar #'car emacs-ade--deliveries)
                                            emacs-ade--recipients) ", ")))))))

(defun emacs-ade-outbox ()
  "Browse pending group deliveries and hidden drafts in this editor."
  (interactive)
  (emacs-harness-table-open
   "ADE outbox" [("State" 14 t) ("Draft" 28 t) ("Recipients" 0 nil)]
   #'emacs-ade--outbox-rows
   '(("RET" "Open draft" pop-to-buffer)
     ("s" "Delivery status" emacs-ade--inspect-delivery))))

(defun emacs-ade--inspect-delivery (draft)
  "Inspect the delivery attempts for DRAFT."
  (with-current-buffer draft (emacs-ade-delivery-status)))


(defun emacs-ade-delivery-status ()
  "Show each recipient's current delivery outcome."
  (interactive)
  (unless emacs-ade--deliveries (user-error "No submission yet"))
  (let ((entries emacs-ade--deliveries))
    (emacs-harness-table-open
   "ADE delivery" [("Outcome" 12 nil) ("Chat" 25 nil) ("Details" 0 nil)]
   (lambda ()
     (cl-loop for (target . receipt) in entries
              collect
              (list target (vector
                            (symbol-name (emacs-harness-delivery-state receipt))
                            (emacs-ade-display-name (car target))
                            (replace-regexp-in-string
                             "[\r\n]+" " "
                             (or (emacs-harness-delivery-reason receipt) ""))))))
   '(("RET" "Visit" emacs-ade-visit-recipient)))))

(defun emacs-ade-visit-recipient (target)
  "Visit the original chat for TARGET if still available."
  (unless (and (buffer-live-p (car target))
               (equal (cadr target) (emacs-harness-chat-id (car target))))
    (user-error "Conversation closed or changed"))
  (pop-to-buffer (car target)))

(defun emacs-ade--delivery-update (draft)
  "Update DRAFT without selecting it or deleting later edits."
  (when (buffer-live-p draft)
    (with-current-buffer draft
      (let* ((states (mapcar (lambda (entry) (emacs-harness-delivery-state (cdr entry)))
                             emacs-ade--deliveries))
             (count (length states))
             (done (cl-count 'done states))
             (pending (cl-count 'pending states))
             (check (- count done pending)))
        (setq header-line-format
              (format " %d/%d done · %d pending · %d to check · C-c C-s status"
                      done count pending check))
        (run-hooks 'emacs-ade-delivery-change-hook)
        (emacs-harness-review-changed)
        (emacs-harness-table-update "ADE delivery")
        (force-mode-line-update)
        (when (and (> count 0) (= done count))
          (setq emacs-ade--deliveries nil header-line-format emacs-ade--draft-header)
          (when (= emacs-ade--sent-tick (buffer-chars-modified-tick))
            (set-buffer-modified-p nil)
            (if (or (get-buffer-window draft t)
                    (emacs-harness-table-visible-p "ADE delivery"))
                (progn (erase-buffer) (set-buffer-modified-p nil))
              (kill-buffer draft))))))))

(defun emacs-ade-send ()
  "Confirm submission.  Keep the draft until every recipient finishes."
  (interactive)
  (let* ((parsed (emacs-ade--destinations
                  (string-trim (buffer-substring-no-properties (point-min) (point-max)))))
         (text (cdr parsed))
         (targets (seq-remove (lambda (target)
                                (memq (emacs-ade--outcome target) '(done pending)))
                              (car parsed)))
         (draft (current-buffer))
         (tick (buffer-chars-modified-tick))
         (uncertain (seq-some (lambda (target) (eq (emacs-ade--outcome target) 'unknown)) targets)))
    (when (string-blank-p text) (user-error "Empty message"))
    (unless targets (user-error "No remaining recipients"))
    (when (and emacs-ade--deliveries
               (not (equal (mapcar #'car emacs-ade--deliveries) (car parsed))))
      (user-error "Recipients changed.  Start a separate draft for a different group"))
    (cl-labels ((check (target)
                  (unless (equal target (emacs-ade--recipient (car target)))
                    (user-error "Destination changed.  Reopen this draft"))))
      (mapc #'check targets)
      (when (yes-or-no-p
             (format "%sSend to %s? "
                     (if uncertain "Delivery unknown. This may repeat work. " "")
                     (mapconcat (lambda (target) (emacs-ade-display-name (car target))) targets ", ")))
        (unless (= tick (buffer-chars-modified-tick)) (user-error "Draft changed.  Review again"))
        (mapc #'check targets)
        (unless emacs-ade--deliveries
          (setq emacs-ade--draft-header header-line-format
                emacs-ade--deliveries
                (mapcar (lambda (target) (cons target (emacs-harness-delivery-create)))
                        (car parsed))))
        (setq emacs-ade--sent-tick tick)
        (dolist (target targets)
          (let ((receipt
                 (condition-case err
                     (progn
                       (check target)
                       (emacs-harness-chat-submit (car target) text))
                   (error (emacs-harness-delivery-finish
                           (emacs-harness-delivery-create) 'failed (error-message-string err))))))
            (setcdr (assoc target emacs-ade--deliveries) receipt)))
        (let ((problem (seq-some (lambda (target)
                                   (memq (emacs-ade--outcome target) '(failed cancelled unknown)))
                                 targets)))
          (unless problem (quit-window nil (selected-window)))
          (dolist (entry (buffer-local-value 'emacs-ade--deliveries draft))
            (let ((receipt (cdr entry)))
              (when (and (member (car entry) targets)
                         (eq (emacs-harness-delivery-state receipt) 'pending))
                (emacs-harness-delivery-watch
                 receipt (lambda (_) (emacs-ade--delivery-update draft))))))
          (emacs-ade--delivery-update draft)
          (when problem (message "Delivery incomplete. Draft retained · C-c C-s status")))))))

(defvar emacs-ade-compose-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'emacs-ade-send)
    (define-key map (kbd "C-c C-k") #'quit-window)
    map)
  "Keys for group drafts.")

(define-key emacs-ade-compose-mode-map (kbd "C-c C-s") #'emacs-ade-delivery-status)
(define-key emacs-ade-compose-mode-map (kbd "C-c C-t") #'emacs-ade-address)
(define-key emacs-ade-compose-mode-map (kbd "C-c ?") #'emacs-harness-ui-choose)

(defun emacs-ade--delivery-reviews ()
  "Expose unsuccessful group deliveries for inspection."
  (cl-loop for (target . receipt) in emacs-ade--deliveries
           for state = (emacs-harness-delivery-state receipt)
           when (memq state '(failed cancelled unknown))
           collect (emacs-harness-review-item
                    :id (list emacs-ade--sent-tick target state) :kind 'delivery
                    :title (format "%s · %s" (emacs-ade-display-name (car target)) state)
                    :detail (emacs-harness-delivery-reason receipt)
                    :visit (lambda () (message "C-c C-s to inspect delivery outcomes")))))

(define-derived-mode emacs-ade-compose-mode text-mode "Group draft"
  "Prepare a message for explicit, confirmed recipients."
  (emacs-harness-review-register #'emacs-ade--delivery-reviews)
  (setq-local mode-line-format
              '(:eval (emacs-harness-ui-hints
                       (max 1 (- (window-body-width) 3)) "C-c ?"
                       (append '("C-c C-c confirm" "C-c C-k hide")
                               (when emacs-ade--addressed '("C-c C-t address")))))
              emacs-harness-ui-actions
              (lambda ()
                (append (when emacs-ade--deliveries '(("Delivery status" . emacs-ade-delivery-status)))
                        (when emacs-ade--addressed '(("Add recipient" . emacs-ade-address)))
                        (when (and emacs-ade--recipients (not (string-blank-p (buffer-string))))
                          '(("Confirm and send to group" . emacs-ade-send)))
                        '(("Hide draft" . quit-window)))))
  (visual-line-mode 1))

(defun emacs-ade-compose ()
  "Write to the marked chats in a dedicated draft."
  (interactive)
  (unless emacs-ade--marks (user-error "Mark recipients with m"))
  (let* ((targets (mapcar #'emacs-ade--recipient emacs-ade--marks))
         (names (mapconcat (lambda (target) (emacs-ade-display-name (car target))) targets ", "))
         (name (format "*ADE draft: %s*" names))
         (buf (or (seq-find
                   (lambda (candidate)
                     (with-current-buffer candidate
                       (and (derived-mode-p 'emacs-ade-compose-mode)
                            (string-prefix-p "*ADE draft: " (buffer-name))
                            (equal emacs-ade--recipients targets))))
                   (buffer-list))
                  (generate-new-buffer name))))
    (with-current-buffer buf
      (unless (derived-mode-p 'emacs-ade-compose-mode) (emacs-ade-compose-mode))
      (when (and emacs-ade--recipients (not (equal emacs-ade--recipients targets)))
        (user-error "A draft for different sessions is still open"))
      (setq emacs-ade--recipients targets)
      (unless emacs-ade--deliveries
        (setq-local header-line-format
                    (emacs-harness-ui-format (concat " C-c ? actions · C-c C-c send · C-c C-k hide · " names)))))
    (pop-to-buffer buf)))

(provide 'emacs-ade-outbox)
;;; emacs-ade-outbox.el ends here
