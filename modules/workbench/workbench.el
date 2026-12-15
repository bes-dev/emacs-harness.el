;;; workbench.el --- Make reversible configuration changes with an AI agent -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Version: 0.21.0
;; Package-Requires: ((emacs "28.1") (emacs-harness "0.2.0"))
;; Keywords: tools, convenience
;; URL: https://github.com/bes-dev/emacs-harness.el/tree/main/modules/workbench

;; This file is not part of GNU Emacs.

;; Licensed under the Apache License, Version 2.0 (the "License");
;; you may not use this file except in compliance with the License.
;; You may obtain a copy of the License at
;;
;;     http://www.apache.org/licenses/LICENSE-2.0
;;
;; Unless required by applicable law or agreed to in writing, software
;; distributed under the License is distributed on an "AS IS" BASIS,
;; WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
;; implied.  See the License for the specific language governing
;; permissions and limitations under the License.
;;; Commentary:
;; Workbench inspects the running editor, automates buffer edits and manages
;; reversible configuration extensions.  Use M-x workbench-dashboard to
;; inspect local state, or M-x workbench to submit a request.  An existing
;; configuration can bind workbench-command-map without running setup.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'workbench-extension)
(require 'workbench-live)
(require 'emacs-harness)
(require 'workbench-chat)
(require 'emacs-harness-ui)
(require 'workbench-pipeline)
(require 'workbench-undo)
(require 'workbench-commands)
(require 'workbench-dashboard)

(defvar workbench--request-history nil "Minibuffer history for extensions.")


;;;###autoload (autoload 'workbench-command-map "workbench" nil t 'keymap)
(defvar workbench-command-map
  (let ((map (make-sparse-keymap)))
    (define-key map "g" #'workbench)
    (define-key map "c" #'workbench-chat)
    (define-key map "a" #'emacs-harness-ask)
    (define-key map "t" #'emacs-harness-project-task)
    (define-key map "l" #'workbench-dashboard)
    (define-key map "d" #'workbench-diff)
    (define-key map "u" #'workbench-undo)
    (define-key map "k" #'workbench-abort)
    (define-key map "x" #'workbench-run-command)
    (define-key map "p" #'workbench-keep-command)
    (define-key map "r" #'workbench-usage)
    (define-key map "!" #'workbench-quick-command)
    (define-key map "m" #'workbench-manual)
    (define-key map "v" #'workbench-status)
    (define-key map "i" #'describe-symbol)
    (define-key map "K" #'describe-key)
    (define-key map "h" #'workbench-history)
    (define-key map "j" #'workbench-journal)
    map)
  "Keyboard commands for Workbench.")

(emacs-harness-ui-prefix
 workbench-command-map "Workbench"
 '((workbench . "New request") (workbench-chat . "Configuration chat")
   (emacs-harness-ask . "Ask about project") (emacs-harness-project-task . "Run project task")
   (workbench-status . "Diagnostics") (describe-symbol . "Inspect symbol") (describe-key . "Inspect key")
   (workbench-dashboard . "Open dashboard")
   (workbench-diff . "Review changes") (workbench-undo . "Undo last action")
   (workbench-history . "Git history") (workbench-journal . "Session journal")
   (workbench-abort . "Stop request") (workbench-quick-command . "Run once")
   (workbench-run-command . "Run again") (workbench-keep-command . "Keep as extension")
   (workbench-usage . "Usage") (workbench-manual . "What this configuration adds"))
 '(("Configuration" workbench workbench-chat workbench-dashboard workbench-abort)
   ("Inspect" workbench-status workbench-usage describe-key describe-symbol workbench-manual)
   ("Review" workbench-diff workbench-history workbench-journal workbench-undo)
   ("Buffer" workbench-quick-command workbench-run-command workbench-keep-command)
   ("Project" emacs-harness-ask emacs-harness-project-task)))
(fset 'workbench-command-map workbench-command-map)
(add-hook 'kill-emacs-query-functions #'workbench--history-ready-to-exit)

(defun workbench--cleanup ()
  "End both agents and forget the conversation (`workbench-quit', Emacs exit)."
  (when workbench--command-agent
    (when workbench--command-session (funcall workbench--command-session))
    (emacs-harness-shutdown workbench--command-agent)
    (setq workbench--command-agent nil workbench--command-session nil))
  (when-let* ((chat (get-buffer workbench-buffer)))
    (kill-buffer chat))
  (setq workbench--quick-target nil)
  (emacs-harness-busy 'workbench-command nil)
  (workbench--abandon))

(add-hook 'workbench-changed-hook #'workbench-dashboard-refresh)
(add-hook 'emacs-harness-activity-hook #'workbench-dashboard--activity)
(setq workbench-extension-used-function
      (lambda (name) (workbench-ledger-record 'used (symbol-name name))))
(add-hook 'pre-command-hook #'workbench-extension--note-use)
(add-hook 'emacs-harness-review-change-hook #'workbench-dashboard-refresh)
(add-hook 'kill-emacs-hook #'workbench--cleanup)

(defun workbench--capabilities (&rest _)
  "Describe what the enabled extensions add, from what they recorded."
  (mapconcat (lambda (extension)
               (format "%s\n%s\n  %s\n" (plist-get extension :name)
                       (plist-get extension :doc)
                       (string-join (plist-get extension :effects) "\n  ")))
             (or (cl-remove-if-not (lambda (extension) (eq (plist-get extension :state) 'on))
                                   (workbench-extension-list))
                 (user-error "Workbench: no enabled extensions"))
             "\n"))

(defconst workbench--capabilities-tool
  (emacs-harness-tool
   "capabilities"
   "What this user's own extensions add to the editor: each enabled extension \
with the keys, commands and settings it provides. Look here before writing code \
for something the editor may already do, and run an existing command with eval."
   nil nil #'workbench--capabilities)
  "Lets every Harness agent see what the person sees in the manual.")

(add-to-list 'emacs-harness-tools workbench--capabilities-tool t)

(defun workbench-unload-function ()
  "Detach Workbench without deleting chat drafts or reverting pending work."
  (remove-hook 'workbench-changed-hook #'workbench-dashboard-refresh)
  (remove-hook 'emacs-harness-activity-hook #'workbench-dashboard--activity)
  (setq emacs-harness-tools (delq workbench--capabilities-tool emacs-harness-tools))
  (setq workbench-extension-used-function #'ignore)
  (remove-hook 'pre-command-hook #'workbench-extension--note-use)
  (remove-hook 'emacs-harness-review-change-hook #'workbench-dashboard-refresh)
  (workbench-ledger-flush)
  (remove-hook 'kill-emacs-hook #'workbench--cleanup)
  (remove-hook 'kill-emacs-query-functions #'workbench--history-ready-to-exit)
  (when workbench--command-session (funcall workbench--command-session))
  (emacs-harness-busy 'workbench-command nil)
  (when workbench--command-agent (emacs-harness-shutdown workbench--command-agent))
  nil)

;;;###autoload
(defun workbench (request)
  "Submit REQUEST with the active region, if any.
Ask a question, change the current buffer or request a persistent
extension.  Use `workbench-diff' for review and `workbench-undo' for undo."
  (interactive
   (progn
     (workbench--require-ready)
     (list (string-trim (read-string "Workbench request: " nil 'workbench--request-history)))))
  (when (string-empty-p request) (user-error "Empty request"))
  (emacs-harness-live-remember-place)
  (let ((where (emacs-harness-chat-location))
        (region (and (use-region-p) (emacs-harness-chat-context))))
    (when region (deactivate-mark))
    (workbench--submit (concat request "\n\n" where) request region)))

;;;###autoload
(defun workbench-manual ()
  "Show what the enabled extensions add, from what they recorded."
  (interactive)
  (emacs-harness-ui-preview "Workbench · Manual" (workbench--capabilities)))

;;;###autoload
(defun workbench-chat ()
  "Open the configuration chat with validation and Git review."
  (interactive)
  (emacs-harness-live-remember-place)
  (pop-to-buffer (workbench--buffer))
  (emacs-harness-chat-focus))

;;;###autoload
(defun workbench-abort ()
  "Stop the turn in flight — an extension, or a command being generated."
  (interactive)
  (cond
   (workbench--command-session
    (funcall workbench--command-session)
    (message "Workbench · stopping…"))
   ((and (eq workbench--state 'thinking) (get-buffer workbench-buffer))
    (with-current-buffer workbench-buffer (emacs-harness-chat-abort)))
   (t (message "Workbench · nothing to abort"))))

;;;###autoload
(defun workbench-quit ()
  "End the agents and close the workbench's chat (the config is untouched).
The next extension starts a new conversation — also the way to make the
agent re-read its charter after changing `workbench-config-root'.  The old
conversation is not lost: `emacs-harness-sessions' in the chat returns to it."
  (interactive)
  (workbench--cleanup)
  (message "Workbench · session closed"))

;;;###autoload
(defun workbench-panic ()
  "Stop the agents and switch every extension off, for this session only.
For when Emacs misbehaves and an extension may be why: what the extensions
changed is put back as it was, nothing on disk is touched, and
`workbench-dashboard' switches them back on one at a time."
  (interactive)
  (workbench--cleanup)
  (dolist (extension (workbench-extension-list))
    (workbench-extension-off (plist-get extension :name)))
  (message "Workbench · extensions disabled for this session · agents stopped"))

;;;; Setup

(defconst workbench--bootstrap
  "(require 'workbench-extension)
\(workbench-extension-load)
"
  "What init.el needs in order to start a configuration made of extensions.")

(defconst workbench--gitignore
  "# What Emacs and its packages write for themselves; not configuration.
/elpa/
/eln-cache/
/straight/
/elpaca/
/auto-save-list/
/transient/
/url/
/.cache/
/tramp
/recentf
/places
/history
/savehist
/bookmarks
/projects
/network-security.data
/workbench-ledger/
*.elc
*~
\\#*#
"
  "Default Git exclusions for a new configuration.")

(defconst workbench--keys-extension
  ";;; workbench-keys.el --- Workbench key binding -*- lexical-binding: t; -*-

\(autoload 'workbench-command-map \"workbench\" nil t 'keymap)

\(workbench-extension workbench-keys
  \"Workbench on C-c g. Use g for requests, c for chat, l for the dashboard and u for undo.\"
  (workbench-key global-map \"C-c g\" 'workbench-command-map))
"
  "Initial keyboard binding installed by `workbench-setup'.")

;;;###autoload
(defun workbench-setup ()
  "Initialize the configuration repository and load managed extensions.
Preserve existing startup files and add missing loader forms and bindings."
  (interactive)
  (workbench--require-idle)
  (let* ((root (workbench--root))
         (home (file-equal-p root user-emacs-directory))
         (init (or (workbench--init-file)
                   (and home (expand-file-name "init.el" root))
                   (user-error "Workbench: no init.el under %s — set \
`workbench-config-root' to the directory your init file is in"
                               (abbreviate-file-name root))))
         (ignore (expand-file-name ".gitignore" root))
         keys done)
    ;; An init file elsewhere means Emacs would never read the one written
    ;; here: better said now than found out at the next start.
    (when (and user-init-file (not (workbench--init-file))
               (not (file-in-directory-p user-init-file root)))
      (user-error "Workbench: Emacs starts from %s, which is not under %s — move \
it there as init.el, or set `workbench-config-root' to where it is"
                  (abbreviate-file-name user-init-file)
                  (abbreviate-file-name root)))
    ;; The extensions are part of the configuration, wherever that is kept.
    (unless home
      (setq workbench-extension-directory (expand-file-name "workbench.d" root)))
    (setq keys (expand-file-name "workbench-keys.el" workbench-extension-directory))
    (make-directory workbench-extension-directory t)
    (workbench--history
     'init nil
     (lambda (created)
       (when created (push "a git repository" done))
       (workbench--finish-setup init home keys ignore done)))))

(defun workbench--finish-setup (init home keys ignore done)
  "Finish setup for INIT, HOME, KEYS and IGNORE, extending DONE."
  (let (touched)
    (unless (file-exists-p ignore)
      (write-region workbench--gitignore nil ignore nil 'silent)
      (push ignore touched)
      (push "a .gitignore for what Emacs writes itself" done))
    (unless (and (file-exists-p init)
                 (with-temp-buffer
                   (insert-file-contents init)
                   (search-forward "(workbench-extension-load)" nil t)))
      (with-temp-buffer
        (if (file-exists-p init)
            (insert-file-contents init)
          (insert ";;; init.el --- Emacs configuration -*- lexical-binding: t; -*-\n"))
        (goto-char (point-max))
        (insert (if (bolp) "\n" "\n\n")
                ";; Extensions applied by workbench: each a file of its own that can \
be taken back.\n"
                (if home ""
                  (format "(setq workbench-extension-directory\n      (expand-file-name %S (file-name-directory load-file-name)))\n"
                          (file-relative-name workbench-extension-directory (workbench--root))))
                workbench--bootstrap)
        (write-region nil nil init nil 'silent))
      (push init touched)
      (push (format "%s loads the extensions" (file-name-nondirectory init)) done))
    (unless (file-exists-p keys)
      (write-region workbench--keys-extension nil keys nil 'silent)
      (push keys touched)
      (push "workbench on C-c g" done))
    ;; Only what setup wrote: the rest of the worktree is not its to commit.
    (when touched
      (workbench--commit "setup" touched)
      (workbench-extension-load-file keys))
    (message "Workbench · %s%s"
             (if done
                 (format "ready: %s" (string-join (nreverse done) ", "))
               "already set up")
             (if (executable-find emacs-harness-elmee-program)
                 " — C-c g g starts a request"
               (format " — but `%s' is not on the path: install elmee, or set \
`emacs-harness-elmee-program'" emacs-harness-elmee-program)))))

(provide 'workbench)
;;; workbench.el ends here
