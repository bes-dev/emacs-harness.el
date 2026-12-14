;;; workbench.el --- Make reversible configuration changes with an AI agent -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Version: 0.20.0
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
(require 'workbench-commands)
(require 'workbench-habits)
(require 'workbench-dashboard)

(defvar workbench--request-history nil "Minibuffer history for extensions.")


;;;###autoload (autoload 'workbench-command-map "workbench" nil t 'keymap)
(defvar workbench-command-map
  (let ((map (make-sparse-keymap)))
    (define-key map "g" #'workbench)
    (define-key map "c" #'workbench-chat)
    (define-key map "a" #'workbench-ask)
    (define-key map "t" #'emacs-harness-project-task)
    (define-key map "r" #'workbench-suggestions)
    (define-key map "l" #'workbench-dashboard)
    (define-key map "d" #'workbench-diff)
    (define-key map "u" #'workbench-undo)
    (define-key map "k" #'workbench-abort)
    (define-key map "s" #'workbench-create-command)
    (define-key map "x" #'workbench-run-command)
    (define-key map "!" #'workbench-quick-command)
    (define-key map "m" #'workbench-manual)
    (define-key map "~" #'workbench-runtime-mode)
    (define-key map "w" #'workbench-persist)
    (dotimes (digit 10)
      (define-key map (number-to-string digit) #'workbench-run-register))
    map)
  "Keyboard commands for Workbench.")

(define-key workbench-command-map "v" #'workbench-status)
(define-key workbench-command-map "i" #'describe-symbol)
(define-key workbench-command-map "K" #'describe-key)
(define-key workbench-command-map "h" #'workbench-history)
(define-key workbench-command-map "j" #'workbench-journal)
(define-key workbench-command-map "b" #'workbench-bind-command)
(define-key workbench-command-map "p" #'workbench-persist-command)
(emacs-harness-ui-prefix
 workbench-command-map "Workbench"
 '((workbench . "New request") (workbench-chat . "Configuration chat")
   (workbench-ask . "Ask about project") (emacs-harness-project-task . "Run project task")
   (workbench-status . "Diagnostics") (describe-symbol . "Inspect symbol") (describe-key . "Inspect key")
   (workbench-suggestions . "Suggest improvements") (workbench-dashboard . "Open dashboard")
   (workbench-diff . "Review changes") (workbench-undo . "Undo last action")
   (workbench-history . "Git history") (workbench-journal . "Session journal")
   (workbench-abort . "Stop request") (workbench-create-command . "Create command")
   (workbench-bind-command . "Assign register") (workbench-persist-command . "Persist command")
   (workbench-run-command . "Run saved command") (workbench-run-register . "Run register")
   (workbench-quick-command . "Run once") (workbench-manual . "Open manual")
   (workbench-runtime-mode . "Toggle runtime mode") (workbench-persist . "Persist runtime changes"))
 '(("Configuration" workbench workbench-chat workbench-dashboard workbench-runtime-mode workbench-persist workbench-abort)
   ("Inspect" workbench-status describe-key describe-symbol workbench-suggestions workbench-manual)
   ("Review" workbench-diff workbench-history workbench-journal workbench-undo)
   ("Commands" workbench-quick-command workbench-create-command workbench-run-command workbench-bind-command workbench-persist-command workbench-run-register)
   ("Project" workbench-ask emacs-harness-project-task)))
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
  (setq workbench--quick-target nil workbench--pending-register nil)
  (workbench--busy 'command nil)
  (workbench--abandon))

(add-hook 'workbench-changed-hook #'workbench-dashboard-refresh)
(add-hook 'kill-emacs-hook #'workbench--cleanup)
;; Drop the former single observer when upgrading an existing Emacs.
(when (eq emacs-harness-chat-activity-function #'workbench--doing)
  (setq emacs-harness-chat-activity-function #'ignore))
(add-function :after emacs-harness-chat-activity-function #'workbench--doing)

(defun workbench-unload-function ()
  "Detach Workbench without deleting chat drafts or reverting pending work."
  (remove-function emacs-harness-chat-activity-function #'workbench--doing)
  (remove-hook 'workbench-changed-hook #'workbench-dashboard-refresh)
  (remove-hook 'kill-emacs-hook #'workbench--cleanup)
  (remove-hook 'kill-emacs-query-functions #'workbench--history-ready-to-exit)
  (when workbench--command-session (funcall workbench--command-session))
  (when workbench--spinner-timer (cancel-timer workbench--spinner-timer))
  (setq workbench--spinner-timer nil workbench--working nil)
  (when (listp global-mode-string)
    (setq global-mode-string (remove workbench--indicator global-mode-string)))
  (when workbench-trail-mode (workbench-trail-mode -1))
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
(defun workbench-persist (what)
  "Persist WHAT as an extension of the configuration.
Leave WHAT empty to include the full session."
  (interactive
   (progn
     (workbench--require-ready)
     (list (string-trim
            (read-string "Persist runtime changes (RET for all): ")))))
  (let ((workbench-runtime-mode nil))
    (workbench--submit
     (concat "Make what you did in the running Emacs during this conversation \
part of the configuration: write it as extension files, one extension to a file, each \
with what I asked for as its docstring. Change nothing else."
             (if (string-empty-p what) "" (concat "\n\nOnly this: " what)))
     (if (string-empty-p what) "Keep what was done at runtime"
       (concat "Keep: " what)))))

;;;###autoload
(defun workbench-manual ()
  "Open the configuration manual."
  (interactive)
  (let ((file (expand-file-name workbench-manual-file (workbench--root))))
    (unless (file-exists-p file)
      (user-error "Workbench: no configuration manual yet"))
    (find-file file)))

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
conversation is not lost: `workbench-sessions' in the chat returns to it."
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
*.elc
*~
\\#*#
"
  "Default Git exclusions for a new configuration.")

(defconst workbench--keys-extension
  ";;; workbench-keys.el --- the first extension -*- lexical-binding: t; -*-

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
      (setq workbench-extension-directory (workbench-extension-default-directory root)))
    (setq keys (expand-file-name
                (if (file-exists-p (expand-file-name "genie-keys.el" workbench-extension-directory))
                    "genie-keys.el" "workbench-keys.el")
                workbench-extension-directory))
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
                   (or (search-forward "(workbench-extension-load)" nil t)
                       (search-forward "(genie-wish-load)" nil t))))
      (with-temp-buffer
        (if (file-exists-p init)
            (insert-file-contents init)
          (insert ";;; init.el --- grown by workbench -*- lexical-binding: t; -*-\n"))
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
