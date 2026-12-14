;;; emacs-harness-sessions.el --- The conversations kept for a directory -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Keywords: tools, convenience

;; This file is not part of GNU Emacs.

;; SPDX-License-Identifier: MIT
;;; Commentary:

;; `emacs-harness-sessions' lists the conversations the agent keeps for a
;; directory, newest first: when each was last spoken in, how much was
;; asked, and what about.
;;
;;   RET  return to it      N  start a new one
;;   r    give it a name    d  delete it, for good
;;
;; A conversation is a file elmee keeps; nothing about it lives in Emacs,
;; so the list is the same after a restart.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'emacs-harness-chat)

(defvar-local emacs-harness-sessions--chat nil "The chat this list belongs to.")

(defvar emacs-harness-sessions-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'emacs-harness-sessions-open)
    (define-key map "n" #'next-line)
    (define-key map "p" #'previous-line)
    (define-key map "N" #'emacs-harness-sessions-new)
    (define-key map "?" #'emacs-harness-ui-choose)
    (define-key map (kbd "C-c ?") #'emacs-harness-ui-choose)
    (define-key map "r" #'emacs-harness-sessions-rename)
    (define-key map "d" #'emacs-harness-sessions-delete)
    map)
  "Keymap for `emacs-harness-sessions-mode'.")

(emacs-harness-ui-list-keys emacs-harness-sessions-mode-map #'emacs-harness-ui-next-row #'emacs-harness-ui-previous-row)

(define-derived-mode emacs-harness-sessions-mode tabulated-list-mode "emacs-harness-sessions"
  "The conversations kept for one directory, newest first.
\\<emacs-harness-sessions-mode-map>\\[emacs-harness-sessions-open] returns to the one at \
point, \\[emacs-harness-sessions-new] starts a new one,
\\[emacs-harness-sessions-rename] renames one, \\[emacs-harness-sessions-delete] deletes \
one, \\[revert-buffer] reads the list again."
  (setq-local mode-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose)
                 ("RET" "open" emacs-harness-sessions-open)
                 ("N" "new" emacs-harness-sessions-new)
                 ("r" "rename" emacs-harness-sessions-rename) ("q" "back" quit-window)))
              emacs-harness-ui-target #'tabulated-list-get-id
              emacs-harness-ui-actions
              (lambda ()
                (append (when (tabulated-list-get-id)
                          '(("Open" . emacs-harness-sessions-open)
                            ("Rename" . emacs-harness-sessions-rename)
                            ("Delete" . emacs-harness-sessions-delete)))
                        '(("New session" . emacs-harness-sessions-new)
                          ("Refresh" . revert-buffer) ("Close" . quit-window)))))
  (setq tabulated-list-format [("When" 12 nil) ("Asked" 6 nil :right-align t)
                               ("About" 0 nil)]
        tabulated-list-padding 2)
  (add-hook 'tabulated-list-revert-hook #'emacs-harness-sessions--fetch nil t)
  (tabulated-list-init-header))

(defun emacs-harness-sessions--ago (stamp)
  "Say how long ago STAMP, an RFC 3339 time, was."
  (let ((seconds (and stamp
                      (ignore-errors
                        (float-time (time-subtract nil (date-to-time stamp)))))))
    (cond ((null seconds) "")
          ((< seconds 90) "just now")
          ((< seconds 5400) (format "%d min ago" (round seconds 60)))
          ((< seconds 129600) (format "%d h ago" (round seconds 3600)))
          (t (format "%d d ago" (round seconds 86400))))))

(defun emacs-harness-sessions--fetch ()
  "Ask the agent for this list's conversations and show them."
  (let ((chat emacs-harness-sessions--chat))
    (unless (buffer-live-p chat) (user-error "Its chat is gone"))
    (emacs-harness-ui-read-latest
     (lambda (done)
       (emacs-harness-acp-list
        (buffer-local-value 'emacs-harness-chat--agent chat)
        (buffer-local-value 'emacs-harness-chat--directory chat) done)
       nil)
     (lambda (sessions reason)
       (when (buffer-live-p chat)
         (if reason (message "◆ %s" reason)
           (let ((current (emacs-harness-acp-session-id
                           (buffer-local-value 'emacs-harness-chat--session chat))))
             (setq tabulated-list-entries
                   (mapcar
                    (lambda (session)
                      (let ((id (plist-get session :sessionId)))
                        (list id
                              (vector
                               (emacs-harness-sessions--ago (plist-get session :updatedAt))
                               (format "%s" (or (plist-get session :prompts) ""))
                               (concat (if (equal id current) "▸ " "")
                                       (or (plist-get session :title)
                                           "(nothing asked yet)"))))))
                    sessions))
             (tabulated-list-print t))))))))

;;;###autoload
(defun emacs-harness-sessions ()
  "List the conversations kept for this directory, to return to one.
From a chat it is that chat's list; from anywhere else, the list of the
project you are in."
  (interactive)
  (let* ((chat (if (derived-mode-p 'emacs-harness-chat-mode)
                   (current-buffer)
                 (emacs-harness-chat-open (emacs-harness-chat-directory))))
         (list (get-buffer-create
                (format "*Harness sessions: %s*"
                        (file-name-nondirectory
                         (directory-file-name
                          (buffer-local-value 'emacs-harness-chat--directory chat)))))))
    (with-current-buffer list
      (emacs-harness-sessions-mode)
      (setq emacs-harness-sessions--chat chat)
      (emacs-harness-sessions--fetch))
    (pop-to-buffer list)
    (message "RET returns to one · N starts a new one · r renames · d deletes · g refreshes · q closes")))

(defun emacs-harness-sessions--idle-chat ()
  "Return this list's chat, which must not be in the middle of a turn."
  (let ((chat emacs-harness-sessions--chat))
    (unless (buffer-live-p chat) (user-error "Its chat is gone"))
    (when (emacs-harness-chat-busy-p chat)
      (user-error "The agent is busy in that chat — stop it first"))
    chat))

(defun emacs-harness-sessions-open ()
  "Return to the conversation at point.
Its chat is filled with what was said and continues from there."
  (interactive)
  (let ((id (or (tabulated-list-get-id) (user-error "No conversation here")))
        (chat (emacs-harness-sessions--idle-chat)))
    (quit-window)
    (pop-to-buffer chat)
    (unless (equal id (emacs-harness-acp-session-id emacs-harness-chat--session))
      (emacs-harness-chat--converse id))
    (emacs-harness-chat-focus)))

(defun emacs-harness-sessions-new ()
  "Start a new conversation in this list's chat."
  (interactive)
  (let ((chat (emacs-harness-sessions--idle-chat)))
    (quit-window)
    (pop-to-buffer chat)
    (emacs-harness-chat-new)
    (emacs-harness-chat-focus)))

(defun emacs-harness-sessions-rename (title)
  "Call the conversation at point TITLE instead of what was first asked."
  (interactive
   (list (read-string "◆ Call this conversation: "
                      (string-remove-prefix
                       "▸ " (aref (or (tabulated-list-get-entry)
                                      (user-error "No conversation here"))
                                  2)))))
  (let ((chat emacs-harness-sessions--chat)
        (buffer (current-buffer)))
    (unless (buffer-live-p chat) (user-error "Its chat is gone"))
    (emacs-harness-acp-rename
     (buffer-local-value 'emacs-harness-chat--agent chat) (tabulated-list-get-id) title
     (lambda (refused)
       (if refused
           (message "◆ not renamed: %s" refused)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer (emacs-harness-sessions--fetch))))))))

(defun emacs-harness-sessions-delete ()
  "Delete the conversation at point, for good."
  (interactive)
  (let* ((id (or (tabulated-list-get-id) (user-error "No conversation here")))
         (chat (emacs-harness-sessions--idle-chat))
         (buffer (current-buffer)))
    (when (equal id (emacs-harness-acp-session-id
                     (buffer-local-value 'emacs-harness-chat--session chat)))
      (user-error "That is the open conversation — start a new one first (N)"))
    (when (yes-or-no-p "Delete this conversation for good? ")
      (emacs-harness-acp-delete
       (buffer-local-value 'emacs-harness-chat--agent chat) id
       (lambda (refused)
         (if refused
             (message "◆ not deleted: %s" refused)
           (when (buffer-live-p buffer)
             (with-current-buffer buffer (emacs-harness-sessions--fetch)))))))))

(provide 'emacs-harness-sessions)
;;; emacs-harness-sessions.el ends here
