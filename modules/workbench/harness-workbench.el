;;; harness-workbench.el --- Make reversible configuration changes with an AI agent -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; URL: https://github.com/bes-dev/emacs-harness.el/tree/main/modules/workbench
;; Version: 0.22.0
;; Package-Requires: ((emacs "28.1") (harness "0.3.0"))
;; Keywords: tools, convenience
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Workbench inspects the running editor, automates buffer edits and manages
;; reversible configuration extensions.  Use M-x harness-workbench-dashboard to
;; inspect local state, or M-x harness-workbench to submit a request.  An existing
;; configuration can bind harness-workbench-command-map without running setup.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'harness-workbench-extension)
(require 'harness-workbench-live)
(require 'harness)
(require 'harness-workbench-chat)
(require 'harness-ui)
(require 'harness-workbench-pipeline)
(require 'harness-workbench-undo)
(require 'harness-workbench-commands)
(require 'harness-workbench-dashboard)

(defvar harness-workbench--request-history nil "Minibuffer history for extensions.")


;;;###autoload (autoload 'harness-workbench-command-map "harness-workbench" nil t 'keymap)
(defvar harness-workbench-command-map
  (let ((map (make-sparse-keymap)))
    (define-key map "g" #'harness-workbench)
    (define-key map "c" #'harness-workbench-chat)
    (define-key map "a" #'harness-ask)
    (define-key map "t" #'harness-project-task)
    (define-key map "l" #'harness-workbench-dashboard)
    (define-key map "d" #'harness-workbench-diff)
    (define-key map "u" #'harness-workbench-undo)
    (define-key map "k" #'harness-workbench-abort)
    (define-key map "x" #'harness-workbench-run-command)
    (define-key map "p" #'harness-workbench-keep-command)
    (define-key map "r" #'harness-workbench-usage)
    (define-key map "!" #'harness-workbench-quick-command)
    (define-key map "m" #'harness-workbench-manual)
    (define-key map "v" #'harness-workbench-status)
    (define-key map "i" #'describe-symbol)
    (define-key map "K" #'describe-key)
    (define-key map "h" #'harness-workbench-history)
    (define-key map "j" #'harness-workbench-journal)
    map)
  "Keyboard commands for Workbench.")

(harness-ui-prefix
 harness-workbench-command-map "Workbench"
 '((harness-workbench . "New request") (harness-workbench-chat . "Configuration chat")
   (harness-ask . "Ask about project") (harness-project-task . "Run project task")
   (harness-workbench-status . "Diagnostics") (describe-symbol . "Inspect symbol") (describe-key . "Inspect key")
   (harness-workbench-dashboard . "Open dashboard")
   (harness-workbench-diff . "Review changes") (harness-workbench-undo . "Undo last action")
   (harness-workbench-history . "Git history") (harness-workbench-journal . "Session journal")
   (harness-workbench-abort . "Stop request") (harness-workbench-quick-command . "Run once")
   (harness-workbench-run-command . "Run again") (harness-workbench-keep-command . "Keep as extension")
   (harness-workbench-usage . "Usage") (harness-workbench-manual . "What this configuration adds"))
 '(("Configuration" harness-workbench harness-workbench-chat harness-workbench-dashboard harness-workbench-abort)
   ("Inspect" harness-workbench-status harness-workbench-usage describe-key describe-symbol harness-workbench-manual)
   ("Review" harness-workbench-diff harness-workbench-history harness-workbench-journal harness-workbench-undo)
   ("Buffer" harness-workbench-quick-command harness-workbench-run-command harness-workbench-keep-command)
   ("Project" harness-ask harness-project-task)))
(fset 'harness-workbench-command-map harness-workbench-command-map)
(add-hook 'kill-emacs-query-functions #'harness-workbench--history-ready-to-exit)

(defun harness-workbench--cleanup ()
  "End both agents and forget the conversation, on quit and Emacs exit."
  (when harness-workbench--command-agent
    (when harness-workbench--command-session (funcall harness-workbench--command-session))
    (harness-shutdown harness-workbench--command-agent)
    (setq harness-workbench--command-agent nil harness-workbench--command-session nil))
  (when-let* ((chat (get-buffer harness-workbench-buffer)))
    (kill-buffer chat))
  (setq harness-workbench--quick-target nil)
  (harness-busy 'harness-workbench-command nil)
  (harness-workbench--abandon))

(add-hook 'harness-workbench-changed-hook #'harness-workbench-dashboard-refresh)
(add-hook 'harness-activity-hook #'harness-workbench-dashboard--activity)
(setq harness-workbench-extension-used-function
      (lambda (name) (harness-workbench-ledger-record 'used (symbol-name name))))
(add-hook 'pre-command-hook #'harness-workbench-extension--note-use)
(add-hook 'harness-review-change-hook #'harness-workbench-dashboard-refresh)
(add-hook 'kill-emacs-hook #'harness-workbench--cleanup)

(defun harness-workbench--capabilities (&rest _)
  "Describe what the enabled extensions add, from what they recorded."
  (mapconcat (lambda (extension)
               (format "%s\n%s\n  %s\n" (plist-get extension :name)
                       (plist-get extension :doc)
                       (string-join (plist-get extension :effects) "\n  ")))
             (or (cl-remove-if-not (lambda (extension) (eq (plist-get extension :state) 'on))
                                   (harness-workbench-extension-list))
                 (user-error "Workbench: no enabled extensions"))
             "\n"))

(defconst harness-workbench--capabilities-tool
  (harness-tool
   "capabilities"
   "What this user's own extensions add to the editor: each enabled extension \
with the keys, commands and settings it provides. Look here before writing code \
for something the editor may already do, and run an existing command with eval."
   nil nil #'harness-workbench--capabilities)
  "Lets every Harness agent see what the person sees in the manual.")

(add-to-list 'harness-tools harness-workbench--capabilities-tool t)

(defun harness-workbench-unload-function ()
  "Detach Workbench without deleting chat drafts or reverting pending work."
  (remove-hook 'harness-workbench-changed-hook #'harness-workbench-dashboard-refresh)
  (remove-hook 'harness-activity-hook #'harness-workbench-dashboard--activity)
  (setq harness-tools (delq harness-workbench--capabilities-tool harness-tools))
  (setq harness-workbench-extension-used-function #'ignore)
  (remove-hook 'pre-command-hook #'harness-workbench-extension--note-use)
  (remove-hook 'harness-review-change-hook #'harness-workbench-dashboard-refresh)
  (harness-workbench-ledger-flush)
  (remove-hook 'kill-emacs-hook #'harness-workbench--cleanup)
  (remove-hook 'kill-emacs-query-functions #'harness-workbench--history-ready-to-exit)
  (when harness-workbench--command-session (funcall harness-workbench--command-session))
  (harness-busy 'harness-workbench-command nil)
  (when harness-workbench--command-agent (harness-shutdown harness-workbench--command-agent))
  nil)

;;;###autoload
(defun harness-workbench (request)
  "Submit REQUEST with the active region, if any.
Ask a question, change the current buffer or request a persistent
extension.  Use `harness-workbench-diff' for review and
`harness-workbench-undo' for undo."
  (interactive
   (progn
     (harness-workbench--require-ready)
     (list (string-trim (read-string "Workbench request: " nil 'harness-workbench--request-history)))))
  (when (string-empty-p request) (user-error "Empty request"))
  (harness-live-remember-place)
  (let ((where (harness-chat-location))
        (region (and (use-region-p) (harness-chat-context))))
    (when region (deactivate-mark))
    (harness-workbench--submit (concat request "\n\n" where) request region)))

;;;###autoload
(defun harness-workbench-manual ()
  "Show what the enabled extensions add, from what they recorded."
  (interactive)
  (harness-ui-preview "Workbench · Manual" (harness-workbench--capabilities)))

;;;###autoload
(defun harness-workbench-chat ()
  "Open the configuration chat with validation and Git review."
  (interactive)
  (harness-live-remember-place)
  (pop-to-buffer (harness-workbench--buffer))
  (harness-chat-focus))

;;;###autoload
(defun harness-workbench-abort ()
  "Stop the turn in flight — an extension, or a command being generated."
  (interactive)
  (cond
   (harness-workbench--command-session
    (funcall harness-workbench--command-session)
    (message "Workbench · stopping…"))
   ((and (eq harness-workbench--state 'thinking) (get-buffer harness-workbench-buffer))
    (with-current-buffer harness-workbench-buffer (harness-chat-abort)))
   (t (message "Workbench · nothing to abort"))))

;;;###autoload
(defun harness-workbench-quit ()
  "End the agents and close the workbench's chat (the config is untouched).
The next extension starts a new conversation — also the way to make the
agent re-read its charter after changing
`harness-workbench-config-root'.  The old conversation is not lost:
`harness-sessions' in the chat returns to it."
  (interactive)
  (harness-workbench--cleanup)
  (message "Workbench · session closed"))

;;;###autoload
(defun harness-workbench-panic ()
  "Stop the agents and switch every extension off, for this session only.
For when Emacs misbehaves and an extension may be why: what the extensions
changed is put back as it was, nothing on disk is touched, and
`harness-workbench-dashboard' switches them back on one at a time."
  (interactive)
  (harness-workbench--cleanup)
  (dolist (extension (harness-workbench-extension-list))
    (harness-workbench-extension-off (plist-get extension :name)))
  (message "Workbench · extensions disabled for this session · agents stopped"))

;;;; Setup

(defconst harness-workbench--bootstrap
  "(require 'harness-workbench-extension)
\(harness-workbench-extension-load)
"
  "What init.el needs in order to start a configuration made of extensions.")

(defconst harness-workbench--gitignore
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

(defconst harness-workbench--keys-extension
  ";;; harness-workbench-keys.el --- Workbench key binding -*- lexical-binding: t; -*-

\(autoload 'harness-workbench-command-map \"harness-workbench\" nil t 'keymap)

\(harness-workbench-extension harness-workbench-keys
  \"Workbench on C-c g. Use g for requests, c for chat, l for the dashboard and u for undo.\"
  (harness-workbench-key global-map \"C-c g\" 'harness-workbench-command-map))
"
  "Initial keyboard binding installed by `harness-workbench-setup'.")

;;;###autoload
(defun harness-workbench-setup ()
  "Initialize the configuration repository and load managed extensions.
Preserve existing startup files and add missing loader forms and bindings."
  (interactive)
  (harness-workbench--require-idle)
  (let* ((root (harness-workbench--root))
         (home (file-equal-p root user-emacs-directory))
         (init (or (harness-workbench--init-file)
                   (and home (expand-file-name "init.el" root))
                   (user-error "Workbench: no init.el under %s — set \
`harness-workbench-config-root' to the directory your init file is in"
                               (abbreviate-file-name root))))
         (ignore (expand-file-name ".gitignore" root))
         keys done)
    ;; An init file elsewhere means Emacs would never read the one written
    ;; here: better said now than found out at the next start.
    (when (and user-init-file (not (harness-workbench--init-file))
               (not (file-in-directory-p user-init-file root)))
      (user-error "Workbench: Emacs starts from %s, which is not under %s — move \
it there as init.el, or set `harness-workbench-config-root' to where it is"
                  (abbreviate-file-name user-init-file)
                  (abbreviate-file-name root)))
    ;; The extensions are part of the configuration, wherever that is kept.
    (unless home
      (setq harness-workbench-extension-directory (expand-file-name "workbench.d" root)))
    (setq keys (expand-file-name "harness-workbench-keys.el" harness-workbench-extension-directory))
    (make-directory harness-workbench-extension-directory t)
    (harness-workbench--history
     'init nil
     (lambda (created)
       (when created (push "a git repository" done))
       (harness-workbench--finish-setup init home keys ignore done)))))

(defun harness-workbench--finish-setup (init home keys ignore done)
  "Finish setup for INIT, HOME, KEYS and IGNORE, extending DONE."
  (let (touched)
    (unless (file-exists-p ignore)
      (write-region harness-workbench--gitignore nil ignore nil 'silent)
      (push ignore touched)
      (push "a .gitignore for what Emacs writes itself" done))
    (unless (and (file-exists-p init)
                 (with-temp-buffer
                   (insert-file-contents init)
                   (search-forward "(harness-workbench-extension-load)" nil t)))
      (with-temp-buffer
        (if (file-exists-p init)
            (insert-file-contents init)
          (insert ";;; init.el --- Emacs configuration -*- lexical-binding: t; -*-\n"))
        (goto-char (point-max))
        (insert (if (bolp) "\n" "\n\n")
                ";; Extensions applied by workbench: each a file of its own that can \
be taken back.\n"
                (if home ""
                  (format "(setq harness-workbench-extension-directory\n      (expand-file-name %S (file-name-directory load-file-name)))\n"
                          (file-relative-name harness-workbench-extension-directory (harness-workbench--root))))
                harness-workbench--bootstrap)
        (write-region nil nil init nil 'silent))
      (push init touched)
      (push (format "%s loads the extensions" (file-name-nondirectory init)) done))
    (unless (file-exists-p keys)
      (write-region harness-workbench--keys-extension nil keys nil 'silent)
      (push keys touched)
      (push "workbench on C-c g" done))
    ;; Only what setup wrote: the rest of the worktree is not its to commit.
    (when touched
      (harness-workbench--commit "setup" touched)
      (harness-workbench-extension-load-file keys))
    (message "Workbench · %s%s"
             (if done
                 (format "ready: %s" (string-join (nreverse done) ", "))
               "already set up")
             (if (executable-find harness-elmee-program)
                 " — C-c g g starts a request"
               (format " — but `%s' is not on the path: install elmee, or set \
`harness-elmee-program'" harness-elmee-program)))))

(provide 'harness-workbench)
;;; harness-workbench.el ends here
