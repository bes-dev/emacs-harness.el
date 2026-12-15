;;; workbench-dashboard.el --- The extensions this Emacs was applied -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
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
;; One local view of the configuration: managed extensions first, then the
;; other Lisp files this session loaded from the configuration root.
;; Opening it never starts an agent or runs Git.
;;; Code:

(require 'workbench-pipeline)
(require 'workbench-undo)
(require 'workbench-commands)
(require 'emacs-harness)
(require 'emacs-harness-ui)
(require 'emacs-harness-review)
(require 'emacs-harness-tools)

(declare-function workbench "workbench" (request))
(declare-function workbench-chat "workbench" ())
(declare-function workbench-abort "workbench" ())

(defvar-local workbench-dashboard--snapshot nil "Extensions shown at last refresh.")

(defun workbench-dashboard--overlaps ()
  "Return lines naming enabled extensions that change the same thing."
  (cl-loop for extension in workbench-extension--on
           for later = (workbench-extension--entangled extension)
           when later
           collect (format "%s ↔ %s" (workbench-extension--record-name extension)
                           (mapconcat (lambda (item)
                                        (symbol-name (workbench-extension--record-name item)))
                                      later ", "))))

(defun workbench-status ()
  "Inspect the editor and the configuration without an agent.
Startup time, work done on every key, loaded modules, what agents may
use, reviews pending in any module, failed or overlapping extensions,
recent warnings and the state of the pending change."
  (interactive)
  (let* ((extensions (workbench-extension-list))
         (failed (seq-filter (lambda (item) (eq (plist-get item :state) 'broken)) extensions))
         (overlaps (workbench-dashboard--overlaps))
         (reviews (emacs-harness-review-list))
         (warnings (when-let* ((buffer (get-buffer "*Warnings*")))
                     (with-current-buffer buffer
                       (seq-take (nreverse (split-string (buffer-string) "\n" t)) 5)))))
    (emacs-harness-ui-preview
     "Workbench · Diagnostics"
     (concat
      (format "Startup         %s\nEvery key       %d on post-command-hook · %d on pre-command-hook\n"
              (emacs-init-time)
              (length (remq t (default-value 'post-command-hook)))
              (length (remq t (default-value 'pre-command-hook))))
      (format "\nModules         %s\nAgent tools     %s\n"
              (mapconcat #'symbol-name
                         (cl-loop for (name . feature) in emacs-harness-modules
                                  when (featurep feature) collect name)
                         ", ")
              (mapconcat (lambda (tool) (plist-get tool :name)) emacs-harness-tools ", "))
      (when reviews
        (concat "Pending review  "
                (mapconcat (lambda (entry)
                             (format "%s · %s" (buffer-name (caar entry))
                                     (emacs-harness-review-item-title (cdr entry))))
                           reviews "\n                ")
                "\n"))
      (format "\nConfiguration   %s\nExtensions      %s\nValidation      %s\nConfirm         %s\n"
              (abbreviate-file-name (workbench--root))
              (abbreviate-file-name workbench-extension-directory)
              (or workbench-validate "disabled")
              (if workbench-confirm (mapconcat #'symbol-name workbench-confirm ", ") "none"))
      (format "\nRequest         %s\n" workbench--state)
      (when workbench--history-error (format "Git error       %s\n" workbench--history-error))
      (when workbench--changed (concat "Changed files   " (string-join workbench--changed ", ") "\n"))
      (when workbench--verdict
        (format "Last check      %s\n" (if (car workbench--verdict) "passed" (cdr workbench--verdict))))
      (format "\n%d managed extensions · %d failed\n" (length extensions) (length failed))
      (mapconcat (lambda (item) (format "  %s · %s\n" (plist-get item :name)
                                        (plist-get item :error))) failed "")
      (when overlaps (concat "\nOverlapping extensions\n  " (string-join overlaps "\n  ") "\n"))
      (when warnings (concat "\nRecent warnings\n  " (string-join warnings "\n  ") "\n"))))))

(defun workbench-history (&optional file)
  "Browse recent configuration commits, optionally limited to FILE."
  (interactive)
  (emacs-harness-ui-process-view
   "*Workbench history*" (workbench--root)
   (append '("git" "--no-pager" "log" "-40" "--date=short" "--format=%ad  %h  %s" "--")
           (list (if file (file-relative-name file (workbench--root)) ".")))))

(defun workbench-dashboard-history ()
  "Show Git history for the file of the row at point."
  (interactive)
  (workbench-history (workbench-dashboard--file)))

(defun workbench-dashboard--actions ()
  "Return commands available on the row at point."
  (append
   (pcase (tabulated-list-get-id)
     ((pred stringp) '(("Open file" . workbench-dashboard-visit)
                       ("File history" . workbench-dashboard-history)
                       ("Adopt as extensions" . workbench-dashboard-adopt)))
     ('nil nil)
     (_ '(("Open source" . workbench-dashboard-visit)
          ("Inspect effects" . workbench-dashboard-effects)
          ("File history" . workbench-dashboard-history)
          ("Toggle" . workbench-dashboard-toggle)
          ("Delete extension" . workbench-dashboard-forget))))
   (when (or workbench--command-session (eq workbench--state 'thinking)) '(("Stop request" . workbench-abort)))
   '(("New request" . workbench) ("Configuration chat" . workbench-chat)
     ("Review changes" . workbench-diff) ("Manual" . workbench-manual)
     ("Diagnostics" . workbench-status) ("Session journal" . workbench-journal) ("Git history" . workbench-history)
     ("Undo last action" . workbench-undo) ("Refresh" . revert-buffer)
     ("Close" . quit-window))))

(defvar workbench-dashboard-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map emacs-harness-ui-rows-mode-map)
    (dolist (entry '(("RET" . workbench-dashboard-visit) ("SPC" . workbench-dashboard-effects)
                     ("t" . workbench-dashboard-toggle) ("A" . workbench-dashboard-adopt)
                     ("D" . workbench-dashboard-forget)
                     ("l" . workbench-dashboard-history) ("h" . workbench-history)
                     ("v" . workbench-status) ("m" . workbench-manual)
                     ("j" . workbench-journal) ("d" . workbench-diff) ("u" . workbench-undo)
                     ("N" . workbench) ("c" . workbench-chat) ("k" . workbench-abort)))
      (define-key map (kbd (car entry)) (cdr entry)))
    map)
  "Keyboard controls for the Workbench dashboard.")

(define-derived-mode workbench-dashboard-mode emacs-harness-ui-rows-mode "Workbench"
  "Inspect the configuration: managed extensions and other loaded files."
  (setq-local emacs-harness-ui-actions #'workbench-dashboard--actions
              emacs-harness-ui-sections
              '(("Row" workbench-dashboard-visit workbench-dashboard-effects
                 workbench-dashboard-toggle workbench-dashboard-adopt
                 workbench-dashboard-history workbench-dashboard-forget)
                ("Review" workbench-status workbench-manual workbench-diff
                 workbench-journal workbench-history workbench-undo))
              tabulated-list-padding 1
              tabulated-list-format [("State" 10 nil) ("Name" 32 t) ("Description" 0 nil)]
              mode-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose) ("SPC" "effects" workbench-dashboard-effects)
                 ("t" "toggle" workbench-dashboard-toggle) ("A" "adopt" workbench-dashboard-adopt)
                 ("N" "new" workbench) ("d" "diff" workbench-diff) ("u" "undo" workbench-undo)
                 ("q" "back" quit-window))))
  (add-hook 'tabulated-list-revert-hook #'workbench-dashboard--fill nil t)
  (tabulated-list-init-header))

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

(defun workbench-dashboard--files ()
  "Return the unmanaged Lisp files this session loaded from the configuration.
Relative to the root, without the managed extensions."
  (let ((root (workbench--root)) files)
    (dolist (entry load-history (sort (delete-dups files) #'string<))
      (when-let* ((file (car entry))
                  ((stringp file))
                  (source (concat (file-name-sans-extension file) ".el"))
                  ((file-in-directory-p source root))
                  ((file-exists-p source))
                  ((not (file-in-directory-p source workbench-extension-directory))))
        (push (file-relative-name source root) files)))))

(defun workbench-dashboard--file-row (file)
  "Render unmanaged FILE with the summary from its first line."
  (list file
        (vector (propertize "File" 'face 'shadow) file
                (with-temp-buffer
                  (insert-file-contents (expand-file-name file (workbench--root)) nil 0 200)
                  (if (looking-at ";+ *[^ \n]+ --- \\([^\n]*?\\)\\(?: *-\\*-.*\\)?$")
                      (match-string 1) "")))))

(defun workbench-dashboard--fill ()
  "Refresh the rows and the counts above them."
  (setq workbench-dashboard--snapshot (workbench-extension-list)
        tabulated-list-entries
        (append (mapcar #'workbench-dashboard--extension-row workbench-dashboard--snapshot)
                (mapcar #'workbench-dashboard--file-row (workbench-dashboard--files))))
  (let ((enabled (cl-count 'on workbench-dashboard--snapshot
                           :key (lambda (item) (plist-get item :state)))))
    (setq-local header-line-format
                (list :eval
                      (list 'emacs-harness-ui-trail "Workbench"
                            (format "Extensions · %d/%d enabled" enabled
                                    (length workbench-dashboard--snapshot))
                            '(capitalize (symbol-name workbench--state)))))))

(defun workbench-dashboard-refresh ()
  "Update an open dashboard without selecting its window."
  (when-let* ((dashboard (get-buffer "*Workbench*")))
    (with-current-buffer dashboard
      (when (derived-mode-p 'workbench-dashboard-mode)
        (workbench-dashboard--fill)
        (emacs-harness-ui-print-rows)))))

;;;###autoload
(defun workbench-dashboard ()
  "Browse reversible extensions and the rest of the loaded configuration."
  (interactive)
  (pop-to-buffer (get-buffer-create "*Workbench*"))
  (unless (derived-mode-p 'workbench-dashboard-mode) (workbench-dashboard-mode))
  (workbench-dashboard--fill)
  (emacs-harness-ui-print-rows)
  (unless workbench-dashboard--snapshot
    (message "No extensions yet.  Press N for a request or A on a file to adopt it")))

(defun workbench-dashboard--extension ()
  "Return the extension at point, as `workbench-extension-list' gives it now."
  (let ((name (tabulated-list-get-id)))
    (unless (and name (symbolp name))
      (user-error "Not a managed extension.  Press A on a file to adopt it"))
    (let* ((key (lambda (extension) (plist-get extension :name)))
           (shown (cl-find name workbench-dashboard--snapshot :key key))
           (live (cl-find name (workbench-extension-list) :key key)))
      (unless (and live (equal shown live))
        (user-error "Extension changed or disappeared.  Press g to refresh"))
      live)))

(defun workbench-dashboard--file ()
  "Return the absolute file of the row at point."
  (let ((id (or (tabulated-list-get-id) (user-error "No row here"))))
    (if (stringp id) (expand-file-name id (workbench--root))
      (plist-get (workbench-dashboard--extension) :file))))

(defun workbench-dashboard-visit ()
  "Open the file of the row at point."
  (interactive)
  (find-file (workbench-dashboard--file)))

(defun workbench-dashboard-adopt ()
  "Ask the agent to rewrite the file at point as reversible extensions.
The result goes through the usual validation and review."
  (interactive)
  (let ((file (tabulated-list-get-id)))
    (unless (stringp file) (user-error "Select an unmanaged file"))
    (workbench (format "Move the configuration in `%s' into managed extensions, \
one independent concern to a file.  Keep the behavior identical, remove what you \
move from `%s' and leave there what cannot be expressed through reversible effects."
                       file file))))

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
  "Preview the active effects of the extension at point."
  (interactive)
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
               (concat "\n" (abbreviate-file-name file)))))))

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
