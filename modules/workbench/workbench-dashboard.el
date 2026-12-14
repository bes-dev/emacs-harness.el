;;; workbench-dashboard.el --- The extensions this Emacs was applied -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Version: 0.20.0
;; Keywords: convenience, tools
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
;; One local view for installed extensions and session commands.  Opening
;; this view never starts an agent or runs Git.
;;; Code:

(require 'workbench-commands)
(require 'emacs-harness-ui)

(declare-function workbench "workbench" (request))
(declare-function workbench-chat "workbench" ())
(declare-function workbench-abort "workbench" ())

(defvar-local workbench-dashboard--commands nil "Show session commands.")
(defvar-local workbench-dashboard--origin nil "Original editor location.")
(defvar-local workbench-dashboard--snapshot nil "Extensions shown at last refresh.")

(defun workbench-status ()
  "Inspect local configuration, validation state and failed extensions."
  (interactive)
  (let* ((extensions (workbench-extension-list))
         (failed (seq-filter (lambda (item) (eq (plist-get item :state) 'broken)) extensions)))
    (emacs-harness-ui-preview
     "Workbench · Diagnostics"
     (concat
      (format "Configuration   %s\nExtensions      %s\nManual          %s\n"
              (abbreviate-file-name (workbench--root))
              (abbreviate-file-name workbench-extension-directory) workbench-manual-file)
      (format "\nMode            %s\nValidation      %s\nConfirm         %s\n"
              (if workbench-runtime-mode "Temporary" "Persistent")
              (or workbench-validate "disabled")
              (if workbench-confirm (mapconcat #'symbol-name workbench-confirm ", ") "none"))
      (format "\nRequest         %s\nCommand         %s\n"
              workbench--state (if workbench--command-session "generating" "idle"))
      (when workbench--history-error (format "Git error       %s\n" workbench--history-error))
      (when workbench--changed (concat "Changed files   " (string-join workbench--changed ", ") "\n"))
      (when workbench--verdict
        (format "Last check      %s\n" (if (car workbench--verdict) "passed" (cdr workbench--verdict))))
      (format "\n%d managed extensions · %d failed\n" (length extensions) (length failed))
      (mapconcat (lambda (item) (format "%s · %s" (plist-get item :name)
                                        (plist-get item :error))) failed "\n")))))

(defun workbench-history (&optional file)
  "Browse recent configuration commits, optionally limited to FILE."
  (interactive)
  (emacs-harness-ui-process-view
   "*Workbench history*" (workbench--root)
   (append '("git" "--no-pager" "log" "-40" "--date=short" "--format=%ad  %h  %s" "--")
           (list (if file (file-relative-name file (workbench--root)) ".")))))

(defun workbench-dashboard-history ()
  "Show Git history for the selected extension."
  (interactive)
  (workbench-history (plist-get (workbench-dashboard--extension) :file)))

(defun workbench-dashboard--actions ()
  "Return commands available in this view."
  (append
   (when (tabulated-list-get-id)
     (if workbench-dashboard--commands
         '(("Preview code" . workbench-dashboard-effects)
           ("Run in original buffer" . workbench-dashboard-run)
           ("Assign register" . workbench-dashboard-bind)
           ("Persist command" . workbench-dashboard-persist))
       '(("Open source" . workbench-dashboard-visit)
         ("Inspect effects" . workbench-dashboard-effects)
         ("File history" . workbench-dashboard-history)
         ("Toggle" . workbench-dashboard-toggle)
         ("Delete extension" . workbench-dashboard-forget))))
   (list (cons (if workbench-dashboard--commands "Show extensions" "Show commands")
               #'workbench-dashboard-switch))
   (when (or workbench--command-session (eq workbench--state 'thinking)) '(("Stop request" . workbench-abort)))
   '(("New request" . workbench) ("Configuration chat" . workbench-chat)
     ("Create command" . workbench-create-command) ("Review changes" . workbench-diff)
     ("Diagnostics" . workbench-status) ("Session journal" . workbench-journal) ("Git history" . workbench-history)
     ("Undo last action" . workbench-undo) ("Refresh" . revert-buffer)
     ("Close" . quit-window))))

(defvar workbench-dashboard-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map emacs-harness-ui-rows-mode-map)
    (dolist (entry '(("RET" . workbench-dashboard-visit) ("SPC" . workbench-dashboard-effects)
                     ("TAB" . workbench-dashboard-switch) ("t" . workbench-dashboard-toggle)
                     ("e" . workbench-dashboard-effects) ("D" . workbench-dashboard-forget)
                     ("l" . workbench-dashboard-history) ("h" . workbench-history)
                     ("v" . workbench-status) ("j" . workbench-journal) ("d" . workbench-diff) ("u" . workbench-undo)
                     ("s" . workbench-create-command) ("b" . workbench-dashboard-bind)
                     ("x" . workbench-dashboard-run) ("P" . workbench-dashboard-persist)
                     ("w" . workbench) ("N" . workbench) ("c" . workbench-chat)
                     ("k" . workbench-abort)))
      (define-key map (kbd (car entry)) (cdr entry)))
    map)
  "Keyboard controls for the Workbench dashboard.")

(define-derived-mode workbench-dashboard-mode emacs-harness-ui-rows-mode "Workbench"
  "Inspect extensions and generated commands.  TAB switches views."
  (setq-local emacs-harness-ui-actions #'workbench-dashboard--actions
              emacs-harness-ui-sections
              '(("Extensions" workbench-dashboard-visit workbench-dashboard-effects
                 workbench-dashboard-toggle workbench-dashboard-history workbench-dashboard-forget)
                ("Commands" workbench-create-command workbench-dashboard-run
                 workbench-dashboard-bind workbench-dashboard-persist)
                ("Review" workbench-status workbench-diff workbench-journal workbench-history workbench-undo))
              tabulated-list-padding 1
              tabulated-list-format [("State" 10 nil) ("Extension" 23 t) ("Description" 0 nil)])
  (add-hook 'tabulated-list-revert-hook #'workbench-dashboard--fill nil t)
  (tabulated-list-init-header))

(defun workbench-dashboard--command-row (pair)
  "Render the command and its registers from PAIR."
  (let* ((entry (cdr pair))
         (keys (cl-loop for (digit . saved) in workbench--registers
                        when (eq entry saved) collect (char-to-string digit))))
    (list entry
          (vector (if keys (string-join keys " ") "–")
                  (number-to-string (gethash entry workbench--runs 0))
                  (string-remove-prefix "workbench-cmd/" (car pair))))))

(defun workbench-dashboard--extension-row (extension)
  "Render EXTENSION with a readable status on color and monochrome displays."
  (let ((name (plist-get extension :name)))
    (list name
          (vector (pcase (plist-get extension :state)
                    ('on (propertize "Enabled" 'face 'success))
                    ('broken (propertize "Failed" 'face 'error))
                    (_ (propertize "Disabled" 'face 'shadow)))
                  (symbol-name name)
                  (car (split-string (or (plist-get extension :error)
                                         (plist-get extension :doc) "") "\n"))))))

(defun workbench-dashboard--fill ()
  "Refresh both counts and the selected local view."
  (setq workbench-dashboard--snapshot (workbench-extension-list)
        tabulated-list-entries
        (if workbench-dashboard--commands
            (mapcar #'workbench-dashboard--command-row (workbench--command-labels))
          (mapcar #'workbench-dashboard--extension-row workbench-dashboard--snapshot)))
  (setq-local mode-line-format
              (emacs-harness-ui-bar
               (append '(("?" "actions" emacs-harness-ui-choose))
                       (if workbench-dashboard--commands
                           '(("TAB" "extensions" workbench-dashboard-switch)
                             ("SPC" "code" workbench-dashboard-effects)
                             ("x" "run" workbench-dashboard-run)
                             ("b" "bind" workbench-dashboard-bind)
                             ("P" "persist" workbench-dashboard-persist))
                         '(("TAB" "commands" workbench-dashboard-switch)
                           ("SPC" "effects" workbench-dashboard-effects)
                           ("t" "toggle" workbench-dashboard-toggle)
                           ("N" "new" workbench)))
                       '(("d" "diff" workbench-diff) ("u" "undo" workbench-undo)
                         ("q" "back" quit-window)))))
  (setq-local tabulated-list-format
              (if workbench-dashboard--commands
                  [("Register" 10 nil) ("Runs" 6 nil) ("Session command" 0 t)]
                [("State" 10 nil) ("Extension" 23 t) ("Description" 0 nil)]))
  (tabulated-list-init-header)
  (let ((enabled (cl-count 'on workbench-dashboard--snapshot
                           :key (lambda (item) (plist-get item :state)))))
    (setq-local header-line-format
                (list :eval
                      (list 'emacs-harness-ui-trail "Workbench"
                            (if workbench-dashboard--commands
                                (format "Session commands · %d" (length workbench--commands))
                              (format "Extensions · %d/%d enabled" enabled
                                      (length workbench-dashboard--snapshot)))
                            '(if workbench-runtime-mode "Temporary" "Configuration")
                            '(capitalize (symbol-name workbench--state)))))))

(defun workbench-dashboard-refresh ()
  "Update an open dashboard without selecting its window."
  (when-let* ((dashboard (get-buffer "*Workbench*")))
    (with-current-buffer dashboard
      (when (derived-mode-p 'workbench-dashboard-mode)
        (workbench-dashboard--fill)
        (emacs-harness-ui-print-rows)))))

(defun workbench-dashboard--hint ()
  "Say how to fill the selected view when it has no rows."
  (unless tabulated-list-entries
    (message (if workbench-dashboard--commands "No commands yet.  Press s to create one"
               "No extensions yet.  Press N for a request or ? for actions"))))

(defun workbench-dashboard-switch ()
  "Switch between extensions and commands without changing the source buffer."
  (interactive)
  (setq workbench-dashboard--commands (not workbench-dashboard--commands)
        tabulated-list-sort-key nil)
  (workbench-dashboard--fill)
  (tabulated-list-print)
  (goto-char (point-min))
  (workbench-dashboard--hint))

;;;###autoload
(defun workbench-dashboard ()
  "Browse reversible extensions and commands from this session."
  (interactive)
  (let ((origin (unless (derived-mode-p 'workbench-dashboard-mode)
                  (emacs-harness-live-place))))
    (pop-to-buffer (get-buffer-create "*Workbench*"))
    (unless (derived-mode-p 'workbench-dashboard-mode) (workbench-dashboard-mode))
    (when origin (setq workbench-dashboard--origin origin))
    (workbench-dashboard--fill)
    (emacs-harness-ui-print-rows)
    (workbench-dashboard--hint)))

(defun workbench-dashboard--command ()
  "Resolve the current command by identity, even after redefinition."
  (let ((entry (tabulated-list-get-id)))
    (unless (and workbench-dashboard--commands entry (memq entry workbench--commands))
      (user-error "Select a session command"))
    entry))

(defun workbench-dashboard-run ()
  "Run the selected command in the buffer that opened the dashboard."
  (interactive)
  (let ((entry (workbench-dashboard--command))
        (buffer (plist-get workbench-dashboard--origin :buffer)))
    (unless (buffer-live-p buffer) (user-error "Original buffer closed"))
    (unless (yes-or-no-p (format "Run %s in %s? " (workbench--command-name entry)
                                 (buffer-name buffer)))
      (user-error "Cancelled"))
    (emacs-harness-live-at workbench-dashboard--origin (lambda () (workbench--run entry)))
    (revert-buffer)))

(defun workbench-dashboard-bind ()
  "Assign the selected command to a digit register."
  (interactive)
  (let ((entry (workbench-dashboard--command)))
    (workbench--bind-register (workbench--read-register "Register (0-9): ") entry)
    (revert-buffer)))

(defun workbench-dashboard-persist ()
  "Request a persistent extension for the selected command."
  (interactive)
  (let ((workbench--current-command (workbench-dashboard--command)))
    (workbench-persist-command)))

(defun workbench-dashboard--extension ()
  "Return the extension at point, as `workbench-extension-list' gives it now."
  (when workbench-dashboard--commands (user-error "Select the Extensions view first"))
  (let ((name (or (tabulated-list-get-id) (user-error "No extension here"))))
    (let* ((key (lambda (extension) (plist-get extension :name)))
           (shown (cl-find name workbench-dashboard--snapshot :key key))
           (live (cl-find name (workbench-extension-list) :key key)))
      (unless (and live (equal shown live))
        (user-error "Extension changed or disappeared.  Press g to refresh"))
      live)))

(defun workbench-dashboard-visit ()
  "Open the file of the extension at point."
  (interactive)
  (if workbench-dashboard--commands (workbench-dashboard-effects)
    (find-file (plist-get (workbench-dashboard--extension) :file))))

(defun workbench-dashboard-toggle ()
  "Switch the extension at point off, or back on, and keep it so."
  (interactive)
  (workbench--require-idle)
  (let* ((extension (workbench-dashboard--extension))
         (name (plist-get extension :name))
         (on (not (eq (plist-get extension :state) 'on))))
    (workbench-extension-keep name on)
    (workbench--commit (format "switch %s %s" name (if on "on" "off"))
                   (list (workbench-extension-off-file)))
    (revert-buffer)
    ;; What it is now, not what was asked for: an extension that signals when it
    ;; is switched on is not on.
    (message "Workbench · %s"
             (pcase (plist-get (workbench-dashboard--extension) :state)
               ('on (format "%s is on" name))
               ('broken (format "%s could not be switched on: %s" name
                                (plist-get (workbench-dashboard--extension) :error)))
               (_ (format "%s is off — what it changed is as it was" name))))))

(defun workbench-dashboard-effects ()
  "Preview command source or the active effects of an extension."
  (interactive)
  (if workbench-dashboard--commands
      (emacs-harness-ui-preview "Command source"
                                (workbench--command-code (workbench-dashboard--command)))
    (let* ((extension (workbench-dashboard--extension))
           (name (plist-get extension :name))
           (affected (workbench-extension--entangled (workbench-extension--get name))))
      (emacs-harness-ui-preview
       "Extension details"
       (concat (format "%s · %s\n%s\n\n" name (plist-get extension :state)
                       (plist-get extension :doc))
               (when-let* ((why (plist-get extension :error))) (concat "Error · " why "\n\n"))
               (if-let* ((effects (plist-get extension :effects)))
                   (concat "Active effects\n  " (string-join effects "\n  ") "\n")
                 "No active effects.\n")
               (when affected
                 (concat "\nReapplied after a toggle\n  "
                         (mapconcat (lambda (item)
                                      (symbol-name (workbench-extension--record-name item)))
                                    affected "\n  ") "\n"))
               (when-let* ((file (plist-get extension :file)))
                 (concat "\n" (abbreviate-file-name file))))))))

(defun workbench-dashboard-forget ()
  "Forget the extension at point for good: switch it off and delete its file."
  (interactive)
  (let* ((extension (workbench-dashboard--extension))
         (file (plist-get extension :file)))
    (workbench--require-idle)
    (unless (and (stringp file) (not (file-remote-p file))
                 (file-in-directory-p file workbench-extension-directory)
                 (file-regular-p file) (not (file-symlink-p file)))
      (user-error "Only a managed extension file can be deleted here"))
    (let ((before (file-attributes file)))
      (when (yes-or-no-p (format "Forget %s and delete %s? "
                                 (plist-get extension :name) (abbreviate-file-name file)))
        (workbench--require-idle)
        (unless (and (equal extension (workbench-dashboard--extension))
                     (equal before (file-attributes file))
                     (= 1 (cl-count file (workbench-extension-list) :test #'equal
                                    :key (lambda (item) (plist-get item :file))))
                     (not (when-let* ((buf (find-buffer-visiting file))) (buffer-modified-p buf))))
          (user-error "Extension file changed, has unsaved edits or defines several extensions"))
        (delete-file file)
        (workbench-extension-forget-file file)
        (workbench--commit (format "forget %s" (plist-get extension :name)) (list file))
        (revert-buffer)))))

(provide 'workbench-dashboard)
;;; workbench-dashboard.el ends here
