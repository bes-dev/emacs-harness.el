;;; emacs-ade-history.el --- Offline workspace message archive -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Explicit retention only.  Archive completed message bodies, never
;; transient progress, raw tool arguments, attachment blocks or replay.
;;; Code:

(require 'emacs-ade-state)
(require 'emacs-harness-archive)
(require 'emacs-harness-ui)
(require 'tabulated-list)

(defcustom emacs-ade-save-history nil
  "Record managed chat messages locally.  GROUPS limits capture to named groups."
  :type '(choice (const nil) (const groups) (const t)) :group 'emacs-ade)

(defun emacs-ade-history-directory ()
  "Return the local segment directory for this workspace."
  (unless emacs-ade-state-file (user-error "This workspace is ephemeral"))
  (file-name-as-directory (concat (expand-file-name emacs-ade-state-file) ".history")))

(defun emacs-ade-history-record (state text author)
  "Archive a managed chat's published TEXT by AUTHOR in STATE."
  (when (and emacs-ade-state-file emacs-ade-save-history emacs-ade--id
             (assoc emacs-ade--id emacs-ade--catalog)
             (or (eq emacs-ade-save-history t)
                 (cl-some (lambda (group) (member emacs-ade--id (cdr group))) emacs-ade--groups))
             (derived-mode-p 'emacs-harness-chat-mode)
             (or (and (eq state 'working) (equal author "You"))
                 (and (memq state '(done failed stopped)) (equal author "Agent"))))
    (emacs-harness-archive-record
     (emacs-ade-history-directory)
     (list :source emacs-ade--id :session (emacs-harness-chat-id)
           :name (or emacs-ade--alias (buffer-name)) :at (format-time-string "%F %R")
           :author author :state state :text (substring-no-properties text)))))

(defvar-local emacs-ade-history--sources nil "Selected stable chat IDs.")
(defvar-local emacs-ade-history--query "" "Current literal query.")
(defvar-local emacs-ade-history--pages nil "Stack of cursors.")
(defvar-local emacs-ade-history--next nil "Cursor for older entries.")
(defvar-local emacs-ade-history--entries nil "Current page of immutable events.")

(defun emacs-ade-history-refresh (&rest _)
  "Load one page without starting or reopening an agent."
  (interactive)
  (let ((dir (emacs-ade-history-directory))
        (ids emacs-ade-history--sources) (query emacs-ade-history--query)
        (cursor (car emacs-ade-history--pages)))
    (setq header-line-format " Loading history…" emacs-ade-history--next nil)
    (emacs-harness-ui-read-latest
     (lambda (done) (emacs-harness-archive-page dir ids query cursor done))
     (lambda (page why)
       (setq emacs-ade-history--entries (car page)
             emacs-ade-history--next (cadr page)
             tabulated-list-entries
             (cl-loop for entry in (car page) for i from 0
                      collect (list (cons (make-symbol "entry") i)
                                    (vector (plist-get entry :at) (plist-get entry :name)
                                            (plist-get entry :author)
                                            (replace-regexp-in-string
                                             "[\r\n\t]+" " "
                                             (truncate-string-to-width (seq-take (plist-get entry :text) 240) 180)))))
             header-line-format
             (emacs-harness-ui-format
              (or why (format " History · %s · page %d · %d results   %s"
                              (concat (if ids "group" "all")
                                      (unless emacs-ade-save-history " · recording off")) (1+ (length emacs-ade-history--pages))
                              (length (car page)) query))))
       (tabulated-list-print)
       (goto-char (point-min))))))

(defun emacs-ade-history-search (query)
  "Search recorded message text for QUERY, or clear with an empty query."
  (interactive "sHistory contains: ")
  (setq emacs-ade-history--pages nil emacs-ade-history--query query)
  (emacs-ade-history-refresh))

(defun emacs-ade-history-older ()
  "Load the next older page."
  (interactive)
  (unless emacs-ade-history--next (user-error "No older page"))
  (push emacs-ade-history--next emacs-ade-history--pages)
  (emacs-ade-history-refresh))

(defun emacs-ade-history-newer ()
  "Return to the previous page."
  (interactive)
  (unless emacs-ade-history--pages (user-error "Already on the first page"))
  (pop emacs-ade-history--pages)
  (emacs-ade-history-refresh))

(defun emacs-ade-history-open ()
  "Open the full local message, even when its conversation is closed."
  (interactive)
  (let* ((id (or (tabulated-list-get-id) (user-error "Select a message")))
         (entry (nth (cdr id) emacs-ade-history--entries)))
    (pop-to-buffer-same-window (generate-new-buffer "*Archived message*"))
    (insert (format "%s  ·  %s  ·  %s\n\n" (plist-get entry :at)
                    (plist-get entry :name) (plist-get entry :author))
            (plist-get entry :text))
    (goto-char (point-min))
    (set-buffer-modified-p nil)
    (special-mode)
    (visual-line-mode 1)))

(defun emacs-ade-history-group (name)
  "Filter the archive by the current membership of group NAME."
  (interactive (list (emacs-ade--choose-group)))
  (let ((members (cdr (assoc name emacs-ade--groups))))
    (unless members (user-error "Group has no members"))
    (setq emacs-ade-history--sources members emacs-ade-history--pages nil)
    (emacs-ade-history-refresh)))

(defvar emacs-ade-history-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (emacs-harness-ui-list-keys map #'emacs-harness-ui-next-row #'emacs-harness-ui-previous-row)
    (dolist (pair '(("RET" . emacs-ade-history-open) ("/" . emacs-ade-history-search)
                    ("G" . emacs-ade-history-group) ("a" . emacs-ade-history)
                    ("[" . emacs-ade-history-newer) ("]" . emacs-ade-history-older)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Keys for offline messages.")

(define-derived-mode emacs-ade-history-mode tabulated-list-mode "History"
  "Search retained messages in reverse chronological order."
  (setq tabulated-list-format [("Time" 17 nil) ("Chat" 18 nil) ("From" 7 nil) ("Text" 0 nil)]
        revert-buffer-function #'emacs-ade-history-refresh)
  (setq-local emacs-harness-ui-target #'tabulated-list-get-id
              emacs-harness-ui-actions
              (lambda ()
                (append (when (tabulated-list-get-id) '(("Open" . emacs-ade-history-open)))
                        (when emacs-ade-history--next '(("Older" . emacs-ade-history-older)))
                        (when emacs-ade-history--pages '(("Newer" . emacs-ade-history-newer)))
                        '(("Filter group" . emacs-ade-history-group)
                          ("All chats" . emacs-ade-history) ("Search" . emacs-ade-history-search)
                          ("Refresh" . revert-buffer) ("Close" . quit-window))))
              mode-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose) ("RET" "read" emacs-ade-history-open)
                 ("/" "search" emacs-ade-history-search) ("G" "group" emacs-ade-history-group)
                 ("]" "older" emacs-ade-history-older) ("q" "back" quit-window))))
  (tabulated-list-init-header))

(defun emacs-ade-history (&optional members)
  "Browse recorded messages for MEMBERS or the entire local archive."
  (interactive)
  (emacs-ade--load)
  (emacs-ade-history-directory)
  (let ((ids (delq nil (mapcar (lambda (buf)
                                 (and (buffer-live-p buf) (buffer-local-value 'emacs-ade--id buf)))
                               members))))
    (when (and members (not ids)) (user-error "No managed members in this room"))
    (select-window (emacs-harness-ui-main-window))
    (pop-to-buffer-same-window (get-buffer-create "*ADE history*"))
    (emacs-ade-history-mode)
    (setq emacs-ade-history--sources ids)
    (emacs-ade-history-refresh)))

(provide 'emacs-ade-history)
;;; emacs-ade-history.el ends here
