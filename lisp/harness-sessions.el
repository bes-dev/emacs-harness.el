;;; harness-sessions.el --- The conversations kept for a directory -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; `harness-sessions' lists the conversations the agent keeps for a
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
(require 'harness-chat)

(defvar-local harness-sessions--chat nil "The chat this list belongs to.")

(defvar harness-sessions-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map harness-ui-rows-mode-map)
    (define-key map (kbd "RET") #'harness-sessions-open)
    (define-key map "N" #'harness-sessions-new)
    (define-key map "r" #'harness-sessions-rename)
    (define-key map "d" #'harness-sessions-delete)
    map)
  "Keymap for `harness-sessions-mode'.")


(define-derived-mode harness-sessions-mode harness-ui-rows-mode "harness-sessions"
  "The conversations kept for one directory, newest first.
\\<harness-sessions-mode-map>\\[harness-sessions-open] returns to the one at \
point, \\[harness-sessions-new] starts a new one,
\\[harness-sessions-rename] renames one, \\[harness-sessions-delete] deletes \
one, \\[revert-buffer] reads the list again."
  (setq-local mode-line-format
              (harness-ui-bar
               '(("?" "actions" harness-ui-choose)
                 ("RET" "open" harness-sessions-open)
                 ("N" "new" harness-sessions-new)
                 ("r" "rename" harness-sessions-rename) ("q" "back" quit-window)))
              harness-ui-actions
              (lambda ()
                (append (when (tabulated-list-get-id)
                          '(("Open" . harness-sessions-open)
                            ("Rename" . harness-sessions-rename)
                            ("Delete" . harness-sessions-delete)))
                        '(("New session" . harness-sessions-new)
                          ("Refresh" . revert-buffer) ("Close" . quit-window)))))
  (setq tabulated-list-format [("When" 12 nil) ("Asked" 6 nil :right-align t)
                               ("About" 0 nil)]
        tabulated-list-padding 2)
  (add-hook 'tabulated-list-revert-hook #'harness-sessions--fetch nil t)
  (tabulated-list-init-header))

(defun harness-sessions--ago (stamp)
  "Say how long ago STAMP, an RFC 3339 time, was."
  (let ((seconds (and stamp
                      (ignore-errors
                        (float-time (time-subtract nil (date-to-time stamp)))))))
    (cond ((null seconds) "")
          ((< seconds 90) "just now")
          ((< seconds 5400) (format "%d min ago" (round seconds 60)))
          ((< seconds 129600) (format "%d h ago" (round seconds 3600)))
          (t (format "%d d ago" (round seconds 86400))))))

(defun harness-sessions--fetch ()
  "Ask the agent for this list's conversations and show them."
  (let ((chat harness-sessions--chat))
    (unless (buffer-live-p chat) (user-error "Its chat is gone"))
    (harness-ui-read-latest
     (lambda (done)
       (harness-acp-list
        (buffer-local-value 'harness-chat--agent chat)
        (buffer-local-value 'harness-chat--directory chat) done)
       nil)
     (lambda (sessions reason)
       (when (buffer-live-p chat)
         (if reason (message "◆ %s" reason)
           (let ((current (harness-chat-id chat)))
             (setq tabulated-list-entries
                   (mapcar
                    (lambda (session)
                      (let ((id (plist-get session :sessionId)))
                        (list id
                              (vector
                               (harness-sessions--ago (plist-get session :updatedAt))
                               (format "%s" (or (plist-get session :prompts) ""))
                               (concat (if (equal id current) "▸ " "")
                                       (or (plist-get session :title)
                                           "(nothing asked yet)"))))))
                    sessions))
             (harness-ui-print-rows))))))))

;;;###autoload
(defun harness-sessions ()
  "List the conversations kept for this directory, to return to one.
From a chat it is that chat's list; from anywhere else, the list of the
project you are in."
  (interactive)
  (let* ((chat (if (derived-mode-p 'harness-chat-mode)
                   (current-buffer)
                 (harness-chat-open (harness-chat-directory))))
         (list (get-buffer-create
                (format "*Harness sessions: %s*"
                        (file-name-nondirectory
                         (directory-file-name
                          (buffer-local-value 'harness-chat--directory chat)))))))
    (with-current-buffer list
      (harness-sessions-mode)
      (setq harness-sessions--chat chat)
      (harness-sessions--fetch))
    (pop-to-buffer list)))

(defun harness-sessions--idle-chat ()
  "Return this list's chat, which must not be in the middle of a turn."
  (let ((chat harness-sessions--chat))
    (unless (buffer-live-p chat) (user-error "Its chat is gone"))
    (when (harness-chat-busy-p chat)
      (user-error "The agent is busy in that chat — stop it first"))
    chat))

(defun harness-sessions-open ()
  "Return to the conversation at point.
Its chat is filled with what was said and continues from there."
  (interactive)
  (let ((id (or (tabulated-list-get-id) (user-error "No conversation here")))
        (chat (harness-sessions--idle-chat)))
    (quit-window)
    (pop-to-buffer chat)
    (unless (equal id (harness-chat-id))
      (harness-chat--converse id))
    (harness-chat-focus)))

(defun harness-sessions-new ()
  "Start a new conversation in this list's chat."
  (interactive)
  (let ((chat (harness-sessions--idle-chat)))
    (quit-window)
    (pop-to-buffer chat)
    (harness-chat-new)
    (harness-chat-focus)))

(defun harness-sessions-rename (title)
  "Call the conversation at point TITLE instead of what was first asked."
  (interactive
   (list (read-string "◆ Call this conversation: "
                      (string-remove-prefix
                       "▸ " (aref (or (tabulated-list-get-entry)
                                      (user-error "No conversation here"))
                                  2)))))
  (let ((chat harness-sessions--chat)
        (buffer (current-buffer)))
    (unless (buffer-live-p chat) (user-error "Its chat is gone"))
    (harness-acp-rename
     (buffer-local-value 'harness-chat--agent chat) (tabulated-list-get-id) title
     (lambda (refused)
       (if refused
           (message "◆ not renamed: %s" refused)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer (harness-sessions--fetch))))))))

(defun harness-sessions-delete ()
  "Delete the conversation at point, for good."
  (interactive)
  (let* ((id (or (tabulated-list-get-id) (user-error "No conversation here")))
         (chat (harness-sessions--idle-chat))
         (buffer (current-buffer)))
    (when (equal id (harness-chat-id chat))
      (user-error "That is the open conversation — start a new one first (N)"))
    (when (yes-or-no-p "Delete this conversation for good? ")
      (unless (and (eq chat (harness-sessions--idle-chat))
                   (equal id (tabulated-list-get-id))
                   (not (equal id (harness-chat-id chat))))
        (user-error "Session changed during confirmation"))
      (harness-acp-delete
       (buffer-local-value 'harness-chat--agent chat) id
       (lambda (refused)
         (if refused
             (message "◆ not deleted: %s" refused)
           (when (buffer-live-p buffer)
             (with-current-buffer buffer (harness-sessions--fetch)))))))))

(provide 'harness-sessions)
;;; harness-sessions.el ends here
