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
;; The Workbench panel: one view beside your work.  On top, the request in
;; flight as stages with a fact to check at each, and the latest quick
;; command.  Below, managed extensions and the other Lisp files this
;; session loaded from the configuration root.  It follows the request
;; without taking focus.  Opening it never starts an agent or runs Git.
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
(declare-function workbench-try "workbench-review" ())
(declare-function workbench-abort "workbench" ())

(declare-function workbench-usage "workbench-ledger" ())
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
  "Return commands available on the card at point."
  (append
   (pcase (workbench-dashboard--id)
     ('(change)
      (append '(("Open" . workbench-dashboard-visit) ("Details" . workbench-dashboard-effects))
              (when (eq workbench--state 'reviewing)
                '(("Try in this session" . workbench-dashboard-toggle)
                  ("Apply change" . workbench-apply) ("Reject change" . workbench-reject)))))
     ('(command) '(("Run again" . workbench-dashboard-visit)
                   ("Show code" . workbench-dashboard-effects)
                   ("Keep as extension" . workbench-keep-command)))
     ((pred stringp) '(("Open file" . workbench-dashboard-visit)
                       ("File history" . workbench-dashboard-history)
                       ("Adopt as extensions" . workbench-dashboard-adopt)))
     ((or 'nil (pred consp)) nil)
     (_ '(("Open source" . workbench-dashboard-visit)
          ("Inspect effects" . workbench-dashboard-effects)
          ("File history" . workbench-dashboard-history)
          ("Toggle" . workbench-dashboard-toggle)
          ("Delete extension" . workbench-dashboard-forget))))
   (when (or workbench--command-session (eq workbench--state 'thinking)) '(("Stop request" . workbench-abort)))
   '(("New request" . workbench-dashboard-request) ("Quick command" . workbench-dashboard-quick)
     ("Configuration chat" . workbench-chat)
     ("Review changes" . workbench-diff) ("Manual" . workbench-manual)
     ("Diagnostics" . workbench-status) ("Usage" . workbench-usage)
     ("Session journal" . workbench-journal) ("Git history" . workbench-history)
     ("Undo last action" . workbench-undo) ("Fold section" . workbench-dashboard-fold)
     ("Refresh" . revert-buffer) ("Close" . quit-window))))

;;;; Cards

(defvar-local workbench-dashboard--rows nil
  "Selectable cards in display order, as (POSITION . ID).
ID is (change), (command), (usage), an extension's name, a file relative
to the configuration root, or a pair whose car is `section', `review',
`editor' or `earlier'.")

(defvar-local workbench-dashboard--folded nil "Sections shown as their heading only.")

(defconst workbench-dashboard--editor
  '((modes . "Global modes") (keys . "On every key") (timers . "Timers")
    (packages . "Packages"))
  "What the panel can list of the running editor, with a title for each.")

(defvar-local workbench-dashboard--usage nil
  "Ledger totals as (MODEL LOCAL . USES), or nil until the ledger is read.
USES is an alist of (EXTENSION-NAME . COUNT).")

(defvar-local workbench-dashboard--summaries nil
  "Alist of (FILE . SUMMARY) read from file headers since the last reload.")

(defun workbench-dashboard--id ()
  "Return the identity of the card at point."
  (get-text-property (point) 'workbench-row))

(defun workbench-dashboard--one-line (text)
  "Return TEXT as one line of a few hundred characters at most."
  (truncate-string-to-width (string-join (split-string (or text "")) " ") 240 nil nil "…"))

(defun workbench-dashboard--card (id title &rest lines)
  "Insert the card ID: TITLE, then the non-nil LINES under it.
Long text wraps under where it starts instead of leaving the window."
  (let ((start (point)))
    (insert "   " (propertize title 'wrap-prefix "   ") "\n")
    (dolist (line lines)
      (when line
        (insert "     " (if (get-text-property 0 'wrap-prefix line) line
                          (propertize line 'wrap-prefix "     "))
                "\n")))
    (put-text-property start (point) 'workbench-row id)
    (push (cons start id) workbench-dashboard--rows)))

(defun workbench-dashboard--heading (title)
  "Insert TITLE above cards that are always shown."
  (insert "\n " (propertize title 'face 'emacs-harness-ui-heading) "\n"))

(defun workbench-dashboard--section (key title detail)
  "Insert the heading of section KEY as TITLE and DETAIL.
Return non-nil when its cards are to be shown."
  (let ((open (not (memq key workbench-dashboard--folded)))
        (start (point)))
    (insert "\n " (propertize (concat (if open "▾ " "▸ ") title) 'face 'emacs-harness-ui-heading)
            (propertize (concat " · " detail) 'face 'shadow) "\n")
    (put-text-property (1+ start) (point) 'workbench-row (cons 'section key))
    (push (cons (1+ start) (cons 'section key)) workbench-dashboard--rows)
    open))

(defun workbench-dashboard--step (mark label fact face)
  "Return one stage of a request: MARK and LABEL in FACE, then a FACT to check."
  (propertize (concat (propertize (format "%s %-10s" mark label) 'face face)
                      (workbench-dashboard--one-line fact))
              'wrap-prefix (make-string 17 ?\s)))

(defun workbench-dashboard--steps ()
  "Return the stages of the request in flight, the pending change or its end."
  (let* ((count (length workbench--changed))
         (drafted (workbench-dashboard--step
                   "✓" "Drafted"
                   (format "%d file%s · %s" count (if (= count 1) "" "s")
                           (mapconcat #'file-name-nondirectory workbench--changed ", "))
                   'success))
         (chat (get-buffer workbench-buffer))
         (doing (and chat (buffer-local-value 'emacs-harness-latest chat))))
    (pcase workbench--state
      ('thinking
       (list (workbench-dashboard--step
              "●" "Working" (or (and (eq (car-safe doing) 'working) (cdr doing))
                                "The agent is drafting")
              'warning)))
      ('validating
       (list drafted
             (workbench-dashboard--step
              "●" "Checking" (if (eq workbench-validate 'batch) "Starting a clean Emacs…"
                               "Reading the files…")
              'warning)))
      ('writing (list (workbench-dashboard--step "●" "Saving" "Updating Git" 'warning)))
      ('reviewing
       (list drafted
             (pcase workbench--verdict
               (`(t . ,detail) (workbench-dashboard--step "✓" "Checked" detail 'success))
               (`(nil . ,detail) (workbench-dashboard--step "✗" "Failed" detail 'error))
               (_ (workbench-dashboard--step "·" "Unchecked" "Not validated" 'shadow)))
             (when workbench--cautions
               (workbench-dashboard--step
                "!" "Caution" (format "%s can slow every key"
                                      (mapconcat #'symbol-name workbench--cautions ", "))
                'warning))
             (if workbench--tried
                 (workbench-dashboard--step "●" "Live" "On in this session, not committed"
                                            'warning)
               (workbench-dashboard--step "●" "Review" "Waiting for your decision" 'warning))))
      (_ (pcase workbench--outcome
           (`(,label . ,fact)
            (list (pcase label
                    ("Failed" (workbench-dashboard--step "✗" label fact 'error))
                    ((or "Applied" "Answered")
                     (workbench-dashboard--step "✓" label fact 'success))
                    (_ (workbench-dashboard--step "·" label fact 'shadow))))))))))

(defun workbench-dashboard--insert-change ()
  "Insert the request as one card: what was asked, then a fact for each stage."
  (when-let* ((steps (workbench-dashboard--steps)))
    (workbench-dashboard--heading (pcase workbench--state
                                    ('reviewing "Needs you") ('idle "Last request")
                                    (_ "In progress")))
    (apply #'workbench-dashboard--card '(change)
           (propertize (workbench-dashboard--one-line (or workbench--request "Request"))
                       'face 'bold)
           steps)))

(defun workbench-dashboard--insert-command ()
  "Insert the quick command being generated or ready to run again."
  (when (or workbench--command-session workbench--current-command)
    (workbench-dashboard--heading "Quick command")
    (if workbench--command-session
        (workbench-dashboard--card
         '(command) (propertize "Generating a command" 'face 'bold)
         (workbench-dashboard--step "●" "Working" "It runs in your buffer when ready" 'warning))
      (workbench-dashboard--card
       '(command) (propertize (symbol-name (car workbench--current-command)) 'face 'bold)
       (propertize "Ready to run again in your buffer" 'face 'shadow)))))

(defun workbench-dashboard--insert-extension (extension)
  "Insert EXTENSION: its state, name, keys and use, then what it is for."
  (let* ((name (plist-get extension :name))
         (state (plist-get extension :state))
         (keys (cl-loop for effect in (plist-get extension :effects)
                        when (string-match "\\`key \\(.+?\\) runs " effect)
                        collect (match-string 1 effect)))
         (uses (cdr (assoc (symbol-name name) (cddr workbench-dashboard--usage)))))
    (workbench-dashboard--card
     name
     (concat (pcase state
               ('on (propertize "●" 'face 'success))
               ('broken (propertize "✗" 'face 'error))
               (_ (propertize "○" 'face 'shadow)))
             " " (propertize (symbol-name name) 'face (if (eq state 'on) 'bold 'shadow))
             (propertize (concat (pcase state ('on "") ('broken " · failed") (_ " · off"))
                                 (if keys (concat " · " (string-join keys " ")) "")
                                 (if uses (format " · used %d×" uses) ""))
                         'face 'shadow))
     (if-let* ((why (plist-get extension :error)))
         (propertize (workbench-dashboard--one-line why) 'face 'error)
       (propertize (workbench-dashboard--one-line (plist-get extension :doc)) 'face 'shadow)))))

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

(defun workbench-dashboard--file-summary (file)
  "Return the summary from the first line of FILE, read once per reload."
  (cdr (or (assoc file workbench-dashboard--summaries)
           (car (push (cons file
                            (with-temp-buffer
                              (insert-file-contents (expand-file-name file (workbench--root))
                                                    nil 0 200)
                              (if (looking-at ";+ *[^ \n]+ --- \\([^\n]*?\\)\\(?: *-\\*-.*\\)?$")
                                  (match-string 1) "")))
                      workbench-dashboard--summaries)))))

(defun workbench-dashboard--reviews ()
  "Return what waits for a decision in other Harness views.
Each is ((BUFFER ID) . ITEM), without the change Workbench itself shows."
  (cl-remove (get-buffer workbench-diff-buffer) (emacs-harness-review-list) :key #'caar))

(defun workbench-dashboard--insert-reviews ()
  "Insert decisions that wait in other Harness views."
  (when-let* ((reviews (workbench-dashboard--reviews)))
    (workbench-dashboard--heading "Also waiting")
    (pcase-dolist (`(,key . ,item) reviews)
      (workbench-dashboard--card
       (cons 'review key)
       (propertize (workbench-dashboard--one-line (emacs-harness-review-item-title item))
                   'face 'bold)
       (propertize (format "%s · %s" (buffer-name (car key))
                           (emacs-harness-review-item-kind item))
                   'face 'shadow)))))

(defun workbench-dashboard--in-effect (kind)
  "Return what of KIND is in effect in this Emacs, as symbols or strings.
KIND is one of the keys of `workbench-dashboard--editor'."
  (pcase kind
    ('modes (copy-sequence global-minor-modes))
    ('keys (remq t (append (default-value 'pre-command-hook)
                           (default-value 'post-command-hook))))
    ('timers (delete-dups (mapcar (lambda (timer)
                                    (let ((function (timer--function timer)))
                                      (if (symbolp function) function "an unnamed function")))
                                  (append timer-list timer-idle-list))))
    ('packages
     (let ((root (workbench--root)) names)
       (dolist (entry load-history (sort (delete-dups names) #'string<))
         (when-let* ((file (car entry))
                     ((stringp file))
                     ((not (file-in-directory-p file lisp-directory)))
                     ((not (file-in-directory-p file root)))
                     ;; The init file is the configuration, not a package.
                     ((not (equal (file-name-directory file)
                                  (expand-file-name user-emacs-directory)))))
           (push (file-name-nondirectory (directory-file-name (file-name-directory file)))
                 names)))))))

(defun workbench-dashboard--origin (symbol)
  "Say where SYMBOL is defined: a configuration file, a package or Emacs."
  (let ((file (symbol-file symbol)))
    (cond ((or (null file) (file-in-directory-p file lisp-directory)) "Emacs")
          ((file-in-directory-p file (workbench--root))
           (file-relative-name (concat (file-name-sans-extension file) ".el") (workbench--root)))
          (t (file-name-nondirectory (directory-file-name (file-name-directory file)))))))

(defun workbench-dashboard--in-effect-detail (kind)
  "List what of KIND is in effect, each with where it is defined."
  (concat
   (if (eq kind 'packages) "Loaded from outside Emacs and the configuration.\n\n"
     "Name, then where it is defined.\n\n")
   (mapconcat (lambda (name)
                (if (symbolp name)
                    (format "%-36s %s" name (workbench-dashboard--origin name))
                  name))
              (workbench-dashboard--in-effect kind) "\n")
   "\n"))

(defun workbench-dashboard--insert-emacs ()
  "Insert what is in effect in the editor, whoever switched it on."
  (when (workbench-dashboard--section
         'editor "Emacs now"
         (let ((modes (length (workbench-dashboard--in-effect 'modes))))
           (format "%d mode%s · %d on every key" modes (if (= modes 1) "" "s")
                   (length (workbench-dashboard--in-effect 'keys)))))
    (pcase-dolist (`(,kind . ,title) workbench-dashboard--editor)
      (let ((names (workbench-dashboard--in-effect kind)))
        (workbench-dashboard--card
         (cons 'editor kind)
         (concat (propertize title 'face 'bold)
                 (propertize (format " · %d" (length names)) 'face 'shadow))
         (when names
           (propertize (concat (mapconcat (lambda (name) (format "%s" name))
                                          (seq-take names 4) ", ")
                               (when (nthcdr 4 names) ", …"))
                       'face 'shadow)))))))

(defun workbench-dashboard--earlier ()
  "Return the requests that ended before the one on the first card."
  (if (and (eq workbench--state 'idle) workbench--outcome)
      (cdr workbench--recent)
    workbench--recent))

(defun workbench-dashboard--insert-earlier ()
  "Insert how earlier requests of this session ended."
  (when-let* ((earlier (workbench-dashboard--earlier))
              ((workbench-dashboard--section
                'earlier "Earlier" (format "%d in this session" (length earlier)))))
    (cl-loop for (request label . fact) in earlier
             for index from 0
             do (workbench-dashboard--card
                 (cons 'earlier index)
                 (workbench-dashboard--one-line request)
                 (workbench-dashboard--step
                  (pcase label ("Failed" "✗") ((or "Applied" "Answered") "✓") (_ "·"))
                  label fact (if (equal label "Failed") 'error 'shadow))))))

(defun workbench-dashboard--insert-usage ()
  "Insert how much of the recorded work needed no model."
  (pcase workbench-dashboard--usage
    ((and `(,model ,local . ,_) (guard (> (+ model local) 0)))
     (workbench-dashboard--heading "Without a model")
     (workbench-dashboard--card
      '(usage)
      (concat (emacs-harness-ui-meter local (+ model local)
                                      (get-buffer-window (current-buffer) t))
              (propertize " actions" 'face 'shadow))))))

(defun workbench-dashboard--draw ()
  "Render the panel from local state.
The cursor stays on its card and the window where it was scrolled."
  (let* ((window (get-buffer-window (current-buffer) t))
         (id (workbench-dashboard--id))
         (index (cl-position id workbench-dashboard--rows :key #'cdr :test #'equal))
         (top (and window (get-text-property (min (window-start window) (point-max))
                                             'workbench-row)))
         (files (workbench-dashboard--files))
         (inhibit-read-only t))
    (setq workbench-dashboard--snapshot (workbench-extension-list)
          workbench-dashboard--rows nil)
    (erase-buffer)
    (workbench-dashboard--insert-change)
    (workbench-dashboard--insert-reviews)
    (workbench-dashboard--insert-command)
    (when (workbench-dashboard--section
           'extensions "Extensions"
           (if workbench-dashboard--snapshot
               (format "%d of %d on"
                       (cl-count 'on workbench-dashboard--snapshot
                                 :key (lambda (item) (plist-get item :state)))
                       (length workbench-dashboard--snapshot))
             "none yet"))
      (if workbench-dashboard--snapshot
          (mapc #'workbench-dashboard--insert-extension workbench-dashboard--snapshot)
        (insert (propertize (concat "   Press N and say what Emacs should do."
                                    (when files "\n   Or press A on a file below to adopt it.")
                                    "\n")
                            'face 'shadow))))
    (when (and files
               (workbench-dashboard--section
                'files "Files" (format "%d not reversible yet" (length files))))
      (dolist (file files)
        (let ((summary (workbench-dashboard--file-summary file)))
          (workbench-dashboard--card
           file file (unless (string-empty-p summary) (propertize summary 'face 'shadow))))))
    (workbench-dashboard--insert-emacs)
    (workbench-dashboard--insert-earlier)
    (workbench-dashboard--insert-usage)
    (setq workbench-dashboard--rows (nreverse workbench-dashboard--rows))
    (let ((position (or (car (rassoc id workbench-dashboard--rows))
                        (car (nth (min (or index 0) (1- (length workbench-dashboard--rows)))
                                  workbench-dashboard--rows))
                        (point-min))))
      (goto-char position)
      (when window
        (set-window-point window position)
        (when-let* ((start (car (rassoc top workbench-dashboard--rows))))
          (set-window-start window start t))))
    (set-buffer-modified-p nil)))

(defun workbench-dashboard--reload (&rest _)
  "Draw now from local state, then add usage once the ledger has been read."
  (setq workbench-dashboard--summaries nil)
  (workbench-dashboard--draw)
  (when workbench-ledger-directory
    (workbench-ledger-read
     (lambda (rows _why)
       (setq workbench-dashboard--usage
             (cl-list* (workbench-ledger--sum rows workbench-ledger--model)
                       (workbench-ledger--sum rows workbench-ledger--local)
                       (workbench-ledger--sum rows '(used)
                                              (lambda (row) (plist-get row :text)))))
       (workbench-dashboard--draw)))))

(defun workbench-dashboard-refresh ()
  "Update a visible panel without selecting it.
A closed panel stays closed and shows the latest state when reopened."
  (emacs-harness-ui-refresh-view (get-buffer "*Workbench*") #'workbench-dashboard--draw
                                 'workbench-dashboard-mode))

(defun workbench-dashboard--activity (&rest _)
  "Follow what the configuration chat reports while its agent works."
  (when (equal (buffer-name) workbench-buffer) (workbench-dashboard-refresh)))

;;;; Moving and folding

(defun workbench-dashboard-next (&optional count)
  "Move COUNT cards forward."
  (interactive "p")
  (let* ((rows workbench-dashboard--rows)
         (index (cl-position (workbench-dashboard--id) rows :key #'cdr :test #'equal)))
    (when rows
      (goto-char (car (nth (if index
                               (max 0 (min (1- (length rows)) (+ index (or count 1))))
                             0)
                           rows))))))

(defun workbench-dashboard-previous ()
  "Move to the previous card."
  (interactive)
  (workbench-dashboard-next -1))

(defun workbench-dashboard-fold ()
  "Fold or unfold the section of the card at point."
  (interactive)
  (let ((key (pcase (workbench-dashboard--id)
               (`(section . ,key) key)
               (`(editor . ,_) 'editor)
               (`(earlier . ,_) 'earlier)
               ((pred stringp) 'files)
               ((and id (pred symbolp)) (ignore id) 'extensions)
               (_ (user-error "Nothing to fold here")))))
    (setq workbench-dashboard--folded
          (if (memq key workbench-dashboard--folded)
              (delq key workbench-dashboard--folded)
            (cons key workbench-dashboard--folded)))
    (workbench-dashboard--draw)
    (goto-char (car (rassoc (cons 'section key) workbench-dashboard--rows)))))

;;;; What is shown around the cards

(defun workbench-dashboard--header ()
  "Say where the request is, then what else wants attention."
  (let ((failed (cl-count 'broken workbench-dashboard--snapshot
                          :key (lambda (item) (plist-get item :state)))))
    (emacs-harness-ui-format
     (emacs-harness-ui-line
      (1- (window-body-width))
      (concat " Workbench · "
              (pcase workbench--state
                ('thinking "Working") ('validating "Checking") ('writing "Saving")
                ('reviewing "Needs you") (_ "Ready")))
      (when (> failed 0) (format "%d failed" failed))))))

(defun workbench-dashboard--keys ()
  "Return the keys that matter now, fitted to the window.
What the request waits for comes first wherever the cursor is, then
what the card at point offers."
  (let ((id (workbench-dashboard--id)))
    (emacs-harness-ui-format
     (emacs-harness-ui-hints
      (max 1 (- (window-body-width) 3)) "?"
      (mapcar
       (lambda (key) (concat (propertize (car key) 'face 'help-key-binding) " " (cdr key)))
       (append
        (pcase workbench--state
          ('reviewing '(("d" . "diff") ("a" . "apply") ("r" . "reject")))
          ('idle nil)
          (_ '(("k" . "stop") ("c" . "chat"))))
        (pcase id
          ('(change)
           (append (when (eq workbench--state 'reviewing) '(("t" . "try")))
                   (when (equal (car workbench--outcome) "Applied") '(("u" . "undo")))
                   '(("SPC" . "details"))))
          ('(command) '(("RET" . "run") ("p" . "keep") ("SPC" . "code")))
          ('(usage) '(("RET" . "report")))
          (`(review . ,_) '(("RET" . "go to it")))
          (`(editor . ,_) '(("RET" . "list") ("TAB" . "fold")))
          (`(earlier . ,_) '(("TAB" . "fold")))
          (`(section . ,_) '(("TAB" . "fold")))
          ((pred stringp) '(("RET" . "open") ("A" . "adopt") ("l" . "history")))
          ('nil nil)
          (_ `(("RET" . "source") ("SPC" . "effects")
               ("t" . ,(if (eq 'on (plist-get (cl-find id workbench-dashboard--snapshot
                                                       :key (lambda (item)
                                                              (plist-get item :name)))
                                              :state))
                           "off" "on"))
               ("l" . "history"))))
        '(("N" . "new request") ("/" . "search") ("q" . "close"))))))))

(defvar workbench-dashboard-mode-map
  (let ((map (make-sparse-keymap)))
    (emacs-harness-ui-list-keys map #'workbench-dashboard-next #'workbench-dashboard-previous)
    (dolist (entry '(("RET" . workbench-dashboard-visit) ("SPC" . workbench-dashboard-effects)
                     ("TAB" . workbench-dashboard-fold) ("/" . isearch-forward)
                     ("t" . workbench-dashboard-toggle) ("A" . workbench-dashboard-adopt)
                     ("D" . workbench-dashboard-forget)
                     ("a" . workbench-apply) ("r" . workbench-reject)
                     ("l" . workbench-dashboard-history) ("h" . workbench-history)
                     ("v" . workbench-status) ("m" . workbench-manual) ("s" . workbench-usage)
                     ("j" . workbench-journal) ("d" . workbench-diff) ("u" . workbench-undo)
                     ("N" . workbench-dashboard-request) ("!" . workbench-dashboard-quick)
                     ("x" . workbench-dashboard-run) ("p" . workbench-keep-command)
                     ("c" . workbench-chat) ("k" . workbench-abort)))
      (define-key map (kbd (car entry)) (cdr entry)))
    map)
  "Keyboard controls for the Workbench panel.")

(define-derived-mode workbench-dashboard-mode special-mode "Workbench"
  "Follow a configuration request and inspect what the configuration loads.
\\{workbench-dashboard-mode-map}"
  (setq-local emacs-harness-ui-actions #'workbench-dashboard--actions
              emacs-harness-ui-target #'workbench-dashboard--id
              emacs-harness-ui-sections
              '(("Card" workbench-dashboard-visit workbench-dashboard-effects
                 workbench-dashboard-toggle workbench-apply workbench-reject
                 workbench-keep-command workbench-dashboard-adopt
                 workbench-dashboard-history workbench-dashboard-forget)
                ("Ask" workbench-dashboard-request workbench-dashboard-quick workbench-chat
                 workbench-abort)
                ("Review" workbench-diff workbench-undo workbench-status workbench-manual
                 workbench-usage workbench-journal workbench-history))
              word-wrap t
              ;; What is not about the configuration starts folded.
              workbench-dashboard--folded (list 'editor 'earlier)
              revert-buffer-function #'workbench-dashboard--reload
              header-line-format '(:eval (workbench-dashboard--header))
              mode-line-format '(:eval (workbench-dashboard--keys)))
  (emacs-harness-ui-no-line-numbers)
  (hl-line-mode 1))

;;;###autoload
(defun workbench-dashboard ()
  "Show the Workbench panel beside your work, or leave it when already there.
It follows requests, reviews and quick commands and lists reversible
extensions with the rest of the loaded configuration."
  (interactive)
  (if (derived-mode-p 'workbench-dashboard-mode)
      (quit-window)
    (let* ((view (get-buffer-create "*Workbench*"))
           (window (emacs-harness-ui-display view :width 58 :height 14)))
      (if (window-live-p window) (select-window window) (pop-to-buffer-same-window view))
      ;; Also a panel left by an older version of this file starts afresh.
      (unless (eq revert-buffer-function #'workbench-dashboard--reload)
        (workbench-dashboard-mode))
      ;; Opening starts at the top, where what needs you is.
      (goto-char (point-min))
      (workbench-dashboard--reload))))

(defun workbench-dashboard--main (command)
  "Run COMMAND from the ordinary work area, so that it acts on your buffer."
  (when (window-parameter (selected-window) 'window-side)
    (select-window (emacs-harness-ui-main-window)))
  (call-interactively command))

(defun workbench-dashboard-request ()
  "Send a request about the buffer you are working in."
  (interactive)
  (workbench-dashboard--main #'workbench))

(defun workbench-dashboard-quick ()
  "Generate a command and run it in the buffer you are working in."
  (interactive)
  (workbench-dashboard--main #'workbench-quick-command))

(defun workbench-dashboard-run ()
  "Run the latest quick command again in the buffer you are working in."
  (interactive)
  (workbench-dashboard--main #'workbench-run-command))

(defun workbench-dashboard--extension ()
  "Return the extension at point, as `workbench-extension-list' gives it now."
  (let ((name (workbench-dashboard--id)))
    (unless (and name (symbolp name))
      (user-error "Move to an extension first"))
    (let* ((key (lambda (extension) (plist-get extension :name)))
           (shown (cl-find name workbench-dashboard--snapshot :key key))
           (live (cl-find name (workbench-extension-list) :key key)))
      (unless (and live (equal shown live))
        (user-error "Extension changed or disappeared.  Press g to refresh"))
      live)))

(defun workbench-dashboard--file ()
  "Return the absolute file of the row at point."
  (let ((id (workbench-dashboard--id)))
    (if (stringp id) (expand-file-name id (workbench--root))
      (plist-get (workbench-dashboard--extension) :file))))

(defun workbench-dashboard-visit ()
  "Open what the card at point is about, in the work area.
A change opens its review or the chat, a command runs again, a heading
folds its section and an extension or a file opens its source."
  (interactive)
  (pcase (workbench-dashboard--id)
    ('(change) (if (eq workbench--state 'reviewing) (workbench-diff) (workbench-chat)))
    ('(command) (workbench-dashboard-run))
    ('(usage) (workbench-usage))
    (`(section . ,_) (workbench-dashboard-fold))
    (`(review . ,key)
     (when (window-parameter (selected-window) 'window-side)
       (select-window (emacs-harness-ui-main-window)))
     (emacs-harness-review-visit key))
    (`(editor . ,kind)
     (emacs-harness-ui-preview (alist-get kind workbench-dashboard--editor)
                               (workbench-dashboard--in-effect-detail kind)))
    (`(earlier . ,index)
     (pcase-let ((`(,request ,label . ,fact) (nth index (workbench-dashboard--earlier))))
       (emacs-harness-ui-preview "Earlier request"
                                 (format "Request\n  %s\n\n%s\n  %s\n" request label fact))))
    (_ (let ((file (workbench-dashboard--file)))
         (when (window-parameter (selected-window) 'window-side)
           (select-window (emacs-harness-ui-main-window)))
         (find-file file)))))

(defun workbench-dashboard-adopt ()
  "Ask the agent to rewrite the file at point as reversible extensions.
The result goes through the usual validation and review."
  (interactive)
  (let ((file (workbench-dashboard--id)))
    (unless (stringp file) (user-error "Move to a file under Files first"))
    (workbench (format "Move the configuration in `%s' into managed extensions, \
one independent concern to a file.  Keep the behavior identical, remove what you \
move from `%s' and leave there what cannot be expressed through reversible effects."
                       file file))))

(defun workbench-dashboard-toggle ()
  "Switch the extension at point off, or back on, and keep it so.
On a pending change, try it in this session instead."
  (interactive)
  (if (equal (workbench-dashboard--id) '(change))
      (workbench-try)
    (workbench-dashboard--toggle-extension)))

(defun workbench-dashboard--toggle-extension ()
  "Switch the extension at point off, or back on, and keep it so."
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

(defun workbench-dashboard--change-detail ()
  "Describe the request, its files and its check in full."
  (concat (format "Request\n  %s\n" (or workbench--request "none"))
          (when workbench--changed
            (concat "\nFiles\n  " (string-join workbench--changed "\n  ") "\n"))
          (pcase workbench--verdict
            (`(,ok . ,detail) (format "\nValidation %s\n  %s\n" (if ok "passed" "failed") detail)))
          (when workbench--cautions
            (format "\nCould slow Emacs down\n  uses %s\n"
                    (mapconcat #'symbol-name workbench--cautions ", ")))
          (when workbench--tried "\nLive in this session, not committed.\n")
          (pcase workbench--outcome
            (`(,label . ,fact) (format "\n%s\n  %s\n" label fact)))))

(defun workbench-dashboard-effects ()
  "Preview the card at point in full.
A change shows its request, files and check, a command its code and an
extension its active effects."
  (interactive)
  (pcase (workbench-dashboard--id)
    ('(change) (emacs-harness-ui-preview "Change" (workbench-dashboard--change-detail)))
    ('(command)
     (emacs-harness-ui-preview "Quick command"
                               (or (nth 2 workbench--current-command) "Still being generated.\n")))
    ((or '(usage) `(section . ,_) `(review . ,_) `(editor . ,_) `(earlier . ,_))
     (workbench-dashboard-visit))
    (_ (workbench-dashboard--extension-effects))))

(defun workbench-dashboard--extension-effects ()
  "Preview the active effects of the extension at point."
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
