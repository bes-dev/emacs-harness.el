;;; harness-ade-history.el --- Offline workspace message archive -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Explicit retention only.  Archive completed message bodies, never
;; transient progress, raw tool arguments, attachment blocks or replay.
;;; Code:

(require 'harness-ade-state)
(require 'harness-archive)
(require 'harness-ui)
(require 'tabulated-list)

(defcustom harness-ade-save-history nil
  "Record managed chat messages locally.  GROUPS limits capture to named groups."
  :type '(choice (const nil) (const groups) (const t)) :group 'harness-ade)

(defun harness-ade-history-directory ()
  "Return the local segment directory for this workspace."
  (unless harness-ade-state-file (user-error "This workspace is ephemeral"))
  (file-name-as-directory (concat (expand-file-name harness-ade-state-file) ".history")))

(defun harness-ade-history-record (state text author)
  "Archive a managed chat's published TEXT by AUTHOR in STATE."
  (when (and harness-ade-state-file harness-ade-save-history harness-ade--id
             (assoc harness-ade--id (harness-ade--field :chats))
             (or (eq harness-ade-save-history t)
                 (cl-some (lambda (group) (member harness-ade--id (cdr group))) (harness-ade--field :groups)))
             (derived-mode-p 'harness-chat-mode)
             (or (and (eq state 'working) (equal author "You"))
                 (and (memq state '(done failed stopped)) (equal author "Agent"))))
    (harness-archive-record
     (harness-ade-history-directory)
     (list :source harness-ade--id :session (harness-chat-id)
           :name (harness-ade-display-name (current-buffer)) :at (format-time-string "%F %R")
           :author author :state state :text (substring-no-properties text)))))

(defvar-local harness-ade-history--sources nil "Selected stable chat IDs.")
(defvar-local harness-ade-history--query "" "Current literal query.")
(defvar-local harness-ade-history--pages nil "Stack of cursors.")
(defvar-local harness-ade-history--next nil "Cursor for older entries.")
(defvar-local harness-ade-history--entries nil "Current page of immutable events.")

(defun harness-ade-history-refresh (&rest _)
  "Load one page without starting or reopening an agent."
  (interactive)
  (let ((dir (harness-ade-history-directory))
        (ids harness-ade-history--sources) (query harness-ade-history--query)
        (cursor (car harness-ade-history--pages)))
    (setq header-line-format " Loading history…" harness-ade-history--next nil)
    (harness-ui-read-latest
     (lambda (done) (harness-archive-page dir ids query cursor done))
     (lambda (page why)
       (setq harness-ade-history--entries (car page)
             harness-ade-history--next (cadr page)
             tabulated-list-entries
             (cl-loop for entry in (car page)
                      collect (list (plist-get entry :archive-key)
                                    (vector (plist-get entry :at) (plist-get entry :name)
                                            (plist-get entry :author)
                                            (replace-regexp-in-string
                                             "[\r\n\t]+" " "
                                             (truncate-string-to-width (seq-take (plist-get entry :text) 240) 180)))))
             header-line-format
             (harness-ui-format
              (or why (format " History · %s · page %d · %d results   %s"
                              (concat (if ids "group" "all")
                                      (unless harness-ade-save-history " · recording off")) (1+ (length harness-ade-history--pages))
                              (length (car page)) query))))
       (harness-ui-print-rows)))))

(defun harness-ade-history-search (query)
  "Search recorded message text for QUERY, or clear with an empty query."
  (interactive "sHistory contains: ")
  (setq harness-ade-history--pages nil harness-ade-history--query query)
  (harness-ade-history-refresh))

(defun harness-ade-history-older ()
  "Load the next older page."
  (interactive)
  (unless harness-ade-history--next (user-error "No older page"))
  (push harness-ade-history--next harness-ade-history--pages)
  (harness-ade-history-refresh))

(defun harness-ade-history-newer ()
  "Return to the previous page."
  (interactive)
  (unless harness-ade-history--pages (user-error "Already on the first page"))
  (pop harness-ade-history--pages)
  (harness-ade-history-refresh))

(defun harness-ade-history-open ()
  "Open the full local message, even when its conversation is closed."
  (interactive)
  (let* ((id (or (tabulated-list-get-id) (user-error "Select a message")))
         (entry (cl-find id harness-ade-history--entries :test #'equal
                         :key (lambda (item) (plist-get item :archive-key)))))
    (unless entry (user-error "Message no longer available"))
    (harness-ui-preview
     (format "%s · %s · %s" (plist-get entry :at) (plist-get entry :name)
             (plist-get entry :author))
     (plist-get entry :text))))

(defun harness-ade-history-group (name)
  "Filter the archive by the current membership of group NAME."
  (interactive (list (harness-ade--choose-group)))
  (let ((members (cdr (assoc name (harness-ade--field :groups)))))
    (unless members (user-error "Group has no members"))
    (setq harness-ade-history--sources members harness-ade-history--pages nil)
    (harness-ade-history-refresh)))

(defvar harness-ade-history-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map harness-ui-rows-mode-map)

    (dolist (pair '(("RET" . harness-ade-history-open) ("/" . harness-ade-history-search)
                    ("G" . harness-ade-history-group) ("a" . harness-ade-history)
                    ("[" . harness-ade-history-newer) ("]" . harness-ade-history-older)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Keys for offline messages.")

(define-derived-mode harness-ade-history-mode harness-ui-rows-mode "History"
  "Search retained messages in reverse chronological order."
  (setq tabulated-list-format [("Time" 17 nil) ("Chat" 18 nil) ("From" 7 nil) ("Text" 0 nil)]
        revert-buffer-function #'harness-ade-history-refresh)
  (setq-local harness-ui-actions
              (lambda ()
                (append (when (tabulated-list-get-id) '(("Open" . harness-ade-history-open)))
                        (when harness-ade-history--next '(("Older" . harness-ade-history-older)))
                        (when harness-ade-history--pages '(("Newer" . harness-ade-history-newer)))
                        '(("Filter group" . harness-ade-history-group)
                          ("All chats" . harness-ade-history) ("Search" . harness-ade-history-search)
                          ("Refresh" . revert-buffer) ("Close" . quit-window))))
              mode-line-format
              (harness-ui-bar
               '(("?" "actions" harness-ui-choose) ("RET" "read" harness-ade-history-open)
                 ("/" "search" harness-ade-history-search) ("G" "group" harness-ade-history-group)
                 ("]" "older" harness-ade-history-older) ("q" "back" quit-window))))
  (tabulated-list-init-header))

(defun harness-ade-history (&optional members)
  "Browse recorded messages for MEMBERS or the entire local archive."
  (interactive)
  (harness-ade--load)
  (harness-ade-history-directory)
  (let ((ids (delq nil (mapcar (lambda (buf)
                                 (and (buffer-live-p buf) (buffer-local-value 'harness-ade--id buf)))
                               members))))
    (when (and members (not ids)) (user-error "No managed members in this room"))
    (select-window (harness-ui-main-window))
    (pop-to-buffer-same-window (get-buffer-create "*ADE history*"))
    (harness-ade-history-mode)
    (setq harness-ade-history--sources ids)
    (harness-ade-history-refresh)))

(provide 'harness-ade-history)
;;; harness-ade-history.el ends here
