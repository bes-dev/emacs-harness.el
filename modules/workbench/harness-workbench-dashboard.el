;;; harness-workbench-dashboard.el --- The extensions this Emacs was applied -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; The Workbench panel: one view beside your work.  On top, the request in
;; flight as stages with a fact to check at each, and the latest quick
;; command.  Below, managed extensions and the other Lisp files this
;; session loaded from the configuration root.  It follows the request
;; without taking focus.  Opening it never starts an agent or runs Git.
;;; Code:

(require 'harness-workbench-pipeline)
(require 'harness-workbench-undo)
(require 'harness-workbench-commands)
(require 'harness)
(require 'harness-ui)
(require 'harness-review)
(require 'harness-tools)

(declare-function harness-workbench "harness-workbench" (request))
(declare-function harness-workbench-chat "harness-workbench" ())
(declare-function harness-workbench-try "harness-workbench-review" ())
(declare-function harness-workbench-abort "harness-workbench" ())

(declare-function harness-workbench-usage "harness-workbench-ledger" ())
(defvar-local harness-workbench-dashboard--snapshot nil "Extensions shown at last refresh.")

(defun harness-workbench-dashboard--overlaps ()
  "Return lines naming enabled extensions that change the same thing."
  (cl-loop for extension in harness-workbench-extension--on
           for later = (harness-workbench-extension--entangled extension)
           when later
           collect (format "%s ↔ %s" (harness-workbench-extension--record-name extension)
                           (mapconcat (lambda (item)
                                        (symbol-name (harness-workbench-extension--record-name item)))
                                      later ", "))))

(defun harness-workbench-status ()
  "Inspect the editor and the configuration without an agent.
Startup time, work done on every key, loaded modules, what agents may
use, reviews pending in any module, failed or overlapping extensions,
recent warnings and the state of the pending change."
  (interactive)
  (let* ((extensions (harness-workbench-extension-list))
         (failed (seq-filter (lambda (item) (eq (plist-get item :state) 'broken)) extensions))
         (overlaps (harness-workbench-dashboard--overlaps))
         (reviews (harness-review-list))
         (warnings (when-let* ((buffer (get-buffer "*Warnings*")))
                     (with-current-buffer buffer
                       (seq-take (nreverse (split-string (buffer-string) "\n" t)) 5)))))
    (harness-ui-preview
     "Workbench · Diagnostics"
     (concat
      (format "Startup         %s\nEvery key       %d on post-command-hook · %d on pre-command-hook\n"
              (emacs-init-time)
              (length (remq t (default-value 'post-command-hook)))
              (length (remq t (default-value 'pre-command-hook))))
      (format "\nModules         %s\nAgent tools     %s\n"
              (mapconcat #'symbol-name
                         (cl-loop for (name . feature) in harness-modules
                                  when (featurep feature) collect name)
                         ", ")
              (mapconcat (lambda (tool) (plist-get tool :name)) harness-tools ", "))
      (when reviews
        (concat "Pending review  "
                (mapconcat (lambda (entry)
                             (format "%s · %s" (buffer-name (caar entry))
                                     (harness-review-item-title (cdr entry))))
                           reviews "\n                ")
                "\n"))
      (format "\nConfiguration   %s\nExtensions      %s\nValidation      %s\nConfirm         %s\n"
              (abbreviate-file-name (harness-workbench--root))
              (abbreviate-file-name harness-workbench-extension-directory)
              (or harness-workbench-validate "disabled")
              (if harness-workbench-confirm (mapconcat #'symbol-name harness-workbench-confirm ", ") "none"))
      (format "\nRequest         %s\n" harness-workbench--state)
      (when harness-workbench--history-error (format "Git error       %s\n" harness-workbench--history-error))
      (when harness-workbench--changed (concat "Changed files   " (string-join harness-workbench--changed ", ") "\n"))
      (when harness-workbench--verdict
        (format "Last check      %s\n" (if (car harness-workbench--verdict) "passed" (cdr harness-workbench--verdict))))
      (format "\n%d managed extensions · %d failed\n" (length extensions) (length failed))
      (mapconcat (lambda (item) (format "  %s · %s\n" (plist-get item :name)
                                        (plist-get item :error))) failed "")
      (when overlaps (concat "\nOverlapping extensions\n  " (string-join overlaps "\n  ") "\n"))
      (when warnings (concat "\nRecent warnings\n  " (string-join warnings "\n  ") "\n"))))))

(defun harness-workbench-history (&optional file)
  "Browse recent configuration commits, optionally limited to FILE."
  (interactive)
  (harness-ui-process-view
   "*Workbench history*" (harness-workbench--root)
   (append '("git" "--no-pager" "log" "-40" "--date=short" "--format=%ad  %h  %s" "--")
           (list (if file (file-relative-name file (harness-workbench--root)) ".")))))

(defun harness-workbench-dashboard-history ()
  "Show Git history for the file of the row at point."
  (interactive)
  (harness-workbench-history (harness-workbench-dashboard--file)))

(defun harness-workbench-dashboard--actions ()
  "Return commands available on the card at point."
  (append
   (pcase (harness-workbench-dashboard--id)
     ('(change)
      (append '(("Open" . harness-workbench-dashboard-visit) ("Details" . harness-workbench-dashboard-effects))
              (when (eq harness-workbench--state 'reviewing)
                '(("Try in this session" . harness-workbench-dashboard-toggle)
                  ("Apply change" . harness-workbench-apply) ("Reject change" . harness-workbench-reject)))))
     ('(command) '(("Run again" . harness-workbench-dashboard-visit)
                   ("Show code" . harness-workbench-dashboard-effects)
                   ("Keep as extension" . harness-workbench-keep-command)))
     ((pred stringp) '(("Open file" . harness-workbench-dashboard-visit)
                       ("File history" . harness-workbench-dashboard-history)
                       ("Adopt as extensions" . harness-workbench-dashboard-adopt)))
     ((or 'nil (pred consp)) nil)
     (_ '(("Open source" . harness-workbench-dashboard-visit)
          ("Inspect effects" . harness-workbench-dashboard-effects)
          ("File history" . harness-workbench-dashboard-history)
          ("Toggle" . harness-workbench-dashboard-toggle)
          ("Delete extension" . harness-workbench-dashboard-forget))))
   (when (or harness-workbench--command-session (eq harness-workbench--state 'thinking)) '(("Stop request" . harness-workbench-abort)))
   '(("New request" . harness-workbench-dashboard-request) ("Quick command" . harness-workbench-dashboard-quick)
     ("Configuration chat" . harness-workbench-chat)
     ("Review changes" . harness-workbench-diff) ("Manual" . harness-workbench-manual)
     ("Diagnostics" . harness-workbench-status) ("Usage" . harness-workbench-usage)
     ("Session journal" . harness-workbench-journal) ("Git history" . harness-workbench-history)
     ("Undo last action" . harness-workbench-undo) ("Fold section" . harness-workbench-dashboard-fold)
     ("Refresh" . revert-buffer) ("Close" . quit-window))))

;;;; Cards

(defvar-local harness-workbench-dashboard--rows nil
  "Selectable cards in display order, as (POSITION . ID).
ID is (change), (command), (usage), an extension's name, a file relative
to the configuration root, or a pair whose car is `section', `review',
`editor' or `earlier'.")

(defvar-local harness-workbench-dashboard--folded nil "Sections shown as their heading only.")

(defconst harness-workbench-dashboard--editor
  '((modes . "Global modes") (keys . "On every key") (timers . "Timers")
    (packages . "Packages"))
  "What the panel can list of the running editor, with a title for each.")

(defvar-local harness-workbench-dashboard--usage nil
  "Ledger totals as (MODEL LOCAL . USES), or nil until the ledger is read.
USES is an alist of (EXTENSION-NAME . COUNT).")

(defvar-local harness-workbench-dashboard--summaries nil
  "Alist of (FILE . SUMMARY) read from file headers since the last reload.")

(defun harness-workbench-dashboard--id ()
  "Return the identity of the card at point."
  (get-text-property (point) 'harness-workbench-row))

(defun harness-workbench-dashboard--one-line (text)
  "Return TEXT as one line of a few hundred characters at most."
  (truncate-string-to-width (string-join (split-string (or text "")) " ") 240 nil nil "…"))

(defun harness-workbench-dashboard--card (id title &rest lines)
  "Insert the card ID: TITLE, then the non-nil LINES under it.
Long text wraps under where it starts instead of leaving the window."
  (let ((start (point)))
    (insert "   " (propertize title 'wrap-prefix "   ") "\n")
    (dolist (line lines)
      (when line
        (insert "     " (if (get-text-property 0 'wrap-prefix line) line
                          (propertize line 'wrap-prefix "     "))
                "\n")))
    (put-text-property start (point) 'harness-workbench-row id)
    (push (cons start id) harness-workbench-dashboard--rows)))

(defun harness-workbench-dashboard--heading (title)
  "Insert TITLE above cards that are always shown."
  (insert "\n " (propertize title 'face 'harness-ui-heading) "\n"))

(defun harness-workbench-dashboard--section (key title detail)
  "Insert the heading of section KEY as TITLE and DETAIL.
Return non-nil when its cards are to be shown."
  (let ((open (not (memq key harness-workbench-dashboard--folded)))
        (start (point)))
    (insert "\n " (propertize (concat (if open "▾ " "▸ ") title) 'face 'harness-ui-heading)
            (propertize (concat " · " detail) 'face 'shadow) "\n")
    (put-text-property (1+ start) (point) 'harness-workbench-row (cons 'section key))
    (push (cons (1+ start) (cons 'section key)) harness-workbench-dashboard--rows)
    open))

(defun harness-workbench-dashboard--step (mark label fact face)
  "Return one stage of a request: MARK and LABEL in FACE, then a FACT to check."
  (propertize (concat (propertize (format "%s %-10s" mark label) 'face face)
                      (harness-workbench-dashboard--one-line fact))
              'wrap-prefix (make-string 17 ?\s)))

(defun harness-workbench-dashboard--steps ()
  "Return the stages of the request in flight, the pending change or its end."
  (let* ((count (length harness-workbench--changed))
         (drafted (harness-workbench-dashboard--step
                   "✓" "Drafted"
                   (format "%d file%s · %s" count (if (= count 1) "" "s")
                           (mapconcat #'file-name-nondirectory harness-workbench--changed ", "))
                   'success))
         (chat (get-buffer harness-workbench-buffer))
         (doing (and chat (buffer-local-value 'harness-latest chat))))
    (pcase harness-workbench--state
      ('thinking
       (list (harness-workbench-dashboard--step
              "●" "Working" (or (and (eq (car-safe doing) 'working) (cdr doing))
                                "The agent is drafting")
              'warning)))
      ('validating
       (list drafted
             (harness-workbench-dashboard--step
              "●" "Checking" (if (eq harness-workbench-validate 'batch) "Starting a clean Emacs…"
                               "Reading the files…")
              'warning)))
      ('writing (list (harness-workbench-dashboard--step "●" "Saving" "Updating Git" 'warning)))
      ('reviewing
       (list drafted
             (pcase harness-workbench--verdict
               (`(t . ,detail) (harness-workbench-dashboard--step "✓" "Checked" detail 'success))
               (`(nil . ,detail) (harness-workbench-dashboard--step "✗" "Failed" detail 'error))
               (_ (harness-workbench-dashboard--step "·" "Unchecked" "Not validated" 'shadow)))
             (when harness-workbench--cautions
               (harness-workbench-dashboard--step
                "!" "Caution" (format "%s can slow every key"
                                      (mapconcat #'symbol-name harness-workbench--cautions ", "))
                'warning))
             (if harness-workbench--tried
                 (harness-workbench-dashboard--step "●" "Live" "On in this session, not committed"
                                            'warning)
               (harness-workbench-dashboard--step "●" "Review" "Waiting for your decision" 'warning))))
      (_ (pcase harness-workbench--outcome
           (`(,label . ,fact)
            (list (pcase label
                    ("Failed" (harness-workbench-dashboard--step "✗" label fact 'error))
                    ((or "Applied" "Answered")
                     (harness-workbench-dashboard--step "✓" label fact 'success))
                    (_ (harness-workbench-dashboard--step "·" label fact 'shadow))))))))))

(defun harness-workbench-dashboard--insert-change ()
  "Insert the request as one card: what was asked, then a fact for each stage."
  (when-let* ((steps (harness-workbench-dashboard--steps)))
    (harness-workbench-dashboard--heading (pcase harness-workbench--state
                                    ('reviewing "Needs you") ('idle "Last request")
                                    (_ "In progress")))
    (apply #'harness-workbench-dashboard--card '(change)
           (propertize (harness-workbench-dashboard--one-line (or harness-workbench--request "Request"))
                       'face 'bold)
           steps)))

(defun harness-workbench-dashboard--insert-command ()
  "Insert the quick command being generated or ready to run again."
  (when (or harness-workbench--command-session harness-workbench--current-command)
    (harness-workbench-dashboard--heading "Quick command")
    (if harness-workbench--command-session
        (harness-workbench-dashboard--card
         '(command) (propertize "Generating a command" 'face 'bold)
         (harness-workbench-dashboard--step "●" "Working" "It runs in your buffer when ready" 'warning))
      (harness-workbench-dashboard--card
       '(command) (propertize (symbol-name (car harness-workbench--current-command)) 'face 'bold)
       (propertize "Ready to run again in your buffer" 'face 'shadow)))))

(defun harness-workbench-dashboard--insert-extension (extension)
  "Insert EXTENSION: its state, name, keys and use, then what it is for."
  (let* ((name (plist-get extension :name))
         (state (plist-get extension :state))
         (keys (cl-loop for effect in (plist-get extension :effects)
                        when (string-match "\\`key \\(.+?\\) runs " effect)
                        collect (match-string 1 effect)))
         (uses (cdr (assoc (symbol-name name) (cddr harness-workbench-dashboard--usage)))))
    (harness-workbench-dashboard--card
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
         (propertize (harness-workbench-dashboard--one-line why) 'face 'error)
       (propertize (harness-workbench-dashboard--one-line (plist-get extension :doc)) 'face 'shadow)))))

(defun harness-workbench-dashboard--files ()
  "Return the unmanaged Lisp files this session loaded from the configuration.
Relative to the root, without the managed extensions."
  (let ((root (harness-workbench--root)) files)
    (dolist (entry load-history (sort (delete-dups files) #'string<))
      (when-let* ((file (car entry))
                  ((stringp file))
                  (source (concat (file-name-sans-extension file) ".el"))
                  ((file-in-directory-p source root))
                  ((file-exists-p source))
                  ((not (file-in-directory-p source harness-workbench-extension-directory))))
        (push (file-relative-name source root) files)))))

(defun harness-workbench-dashboard--file-summary (file)
  "Return the summary from the first line of FILE, read once per reload."
  (cdr (or (assoc file harness-workbench-dashboard--summaries)
           (car (push (cons file
                            (with-temp-buffer
                              (insert-file-contents (expand-file-name file (harness-workbench--root))
                                                    nil 0 200)
                              (if (looking-at ";+ *[^ \n]+ --- \\([^\n]*?\\)\\(?: *-\\*-.*\\)?$")
                                  (match-string 1) "")))
                      harness-workbench-dashboard--summaries)))))

(defun harness-workbench-dashboard--reviews ()
  "Return what waits for a decision in other Harness views.
Each is ((BUFFER ID) . ITEM), without the change Workbench itself shows."
  (cl-remove (get-buffer harness-workbench-diff-buffer) (harness-review-list) :key #'caar))

(defun harness-workbench-dashboard--insert-reviews ()
  "Insert decisions that wait in other Harness views."
  (when-let* ((reviews (harness-workbench-dashboard--reviews)))
    (harness-workbench-dashboard--heading "Also waiting")
    (pcase-dolist (`(,key . ,item) reviews)
      (harness-workbench-dashboard--card
       (cons 'review key)
       (propertize (harness-workbench-dashboard--one-line (harness-review-item-title item))
                   'face 'bold)
       (propertize (format "%s · %s" (buffer-name (car key))
                           (harness-review-item-kind item))
                   'face 'shadow)))))

(defun harness-workbench-dashboard--in-effect (kind)
  "Return what of KIND is in effect in this Emacs, as symbols or strings.
KIND is one of the keys of `harness-workbench-dashboard--editor'."
  (pcase kind
    ('modes (copy-sequence global-minor-modes))
    ('keys (remq t (append (default-value 'pre-command-hook)
                           (default-value 'post-command-hook))))
    ('timers (delete-dups (mapcar (lambda (timer)
                                    (let ((function (timer--function timer)))
                                      (if (symbolp function) function "an unnamed function")))
                                  (append timer-list timer-idle-list))))
    ('packages
     (let ((root (harness-workbench--root)) names)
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

(defun harness-workbench-dashboard--origin (symbol)
  "Say where SYMBOL is defined: a configuration file, a package or Emacs."
  (let ((file (symbol-file symbol)))
    (cond ((or (null file) (file-in-directory-p file lisp-directory)) "Emacs")
          ((file-in-directory-p file (harness-workbench--root))
           (file-relative-name (concat (file-name-sans-extension file) ".el") (harness-workbench--root)))
          (t (file-name-nondirectory (directory-file-name (file-name-directory file)))))))

(defun harness-workbench-dashboard--in-effect-detail (kind)
  "List what of KIND is in effect, each with where it is defined."
  (concat
   (if (eq kind 'packages) "Loaded from outside Emacs and the configuration.\n\n"
     "Name, then where it is defined.\n\n")
   (mapconcat (lambda (name)
                (if (symbolp name)
                    (format "%-36s %s" name (harness-workbench-dashboard--origin name))
                  name))
              (harness-workbench-dashboard--in-effect kind) "\n")
   "\n"))

(defun harness-workbench-dashboard--insert-emacs ()
  "Insert what is in effect in the editor, whoever switched it on."
  (when (harness-workbench-dashboard--section
         'editor "Emacs now"
         (let ((modes (length (harness-workbench-dashboard--in-effect 'modes))))
           (format "%d mode%s · %d on every key" modes (if (= modes 1) "" "s")
                   (length (harness-workbench-dashboard--in-effect 'keys)))))
    (pcase-dolist (`(,kind . ,title) harness-workbench-dashboard--editor)
      (let ((names (harness-workbench-dashboard--in-effect kind)))
        (harness-workbench-dashboard--card
         (cons 'editor kind)
         (concat (propertize title 'face 'bold)
                 (propertize (format " · %d" (length names)) 'face 'shadow))
         (when names
           (propertize (concat (mapconcat (lambda (name) (format "%s" name))
                                          (seq-take names 4) ", ")
                               (when (nthcdr 4 names) ", …"))
                       'face 'shadow)))))))

(defun harness-workbench-dashboard--earlier ()
  "Return the requests that ended before the one on the first card."
  (if (and (eq harness-workbench--state 'idle) harness-workbench--outcome)
      (cdr harness-workbench--recent)
    harness-workbench--recent))

(defun harness-workbench-dashboard--insert-earlier ()
  "Insert how earlier requests of this session ended."
  (when-let* ((earlier (harness-workbench-dashboard--earlier))
              ((harness-workbench-dashboard--section
                'earlier "Earlier" (format "%d in this session" (length earlier)))))
    (cl-loop for (request label . fact) in earlier
             for index from 0
             do (harness-workbench-dashboard--card
                 (cons 'earlier index)
                 (harness-workbench-dashboard--one-line request)
                 (harness-workbench-dashboard--step
                  (pcase label ("Failed" "✗") ((or "Applied" "Answered") "✓") (_ "·"))
                  label fact (if (equal label "Failed") 'error 'shadow))))))

(defun harness-workbench-dashboard--insert-usage ()
  "Insert how much of the recorded work needed no model."
  (pcase harness-workbench-dashboard--usage
    ((and `(,model ,local . ,_) (guard (> (+ model local) 0)))
     (harness-workbench-dashboard--heading "Without a model")
     (harness-workbench-dashboard--card
      '(usage)
      (concat (harness-ui-meter local (+ model local)
                                      (get-buffer-window (current-buffer) t))
              (propertize " actions" 'face 'shadow))))))

(defun harness-workbench-dashboard--draw ()
  "Render the panel from local state.
The cursor stays on its card and the window where it was scrolled."
  (let* ((window (get-buffer-window (current-buffer) t))
         (id (harness-workbench-dashboard--id))
         (index (cl-position id harness-workbench-dashboard--rows :key #'cdr :test #'equal))
         (top (and window (get-text-property (min (window-start window) (point-max))
                                             'harness-workbench-row)))
         (files (harness-workbench-dashboard--files))
         (inhibit-read-only t))
    (setq harness-workbench-dashboard--snapshot (harness-workbench-extension-list)
          harness-workbench-dashboard--rows nil)
    (erase-buffer)
    (harness-workbench-dashboard--insert-change)
    (harness-workbench-dashboard--insert-reviews)
    (harness-workbench-dashboard--insert-command)
    (when (harness-workbench-dashboard--section
           'extensions "Extensions"
           (if harness-workbench-dashboard--snapshot
               (format "%d of %d on"
                       (cl-count 'on harness-workbench-dashboard--snapshot
                                 :key (lambda (item) (plist-get item :state)))
                       (length harness-workbench-dashboard--snapshot))
             "none yet"))
      (if harness-workbench-dashboard--snapshot
          (mapc #'harness-workbench-dashboard--insert-extension harness-workbench-dashboard--snapshot)
        (insert (propertize (concat "   Press N and say what Emacs should do."
                                    (when files "\n   Or press A on a file below to adopt it.")
                                    "\n")
                            'face 'shadow))))
    (when (and files
               (harness-workbench-dashboard--section
                'files "Files" (format "%d not reversible yet" (length files))))
      (dolist (file files)
        (let ((summary (harness-workbench-dashboard--file-summary file)))
          (harness-workbench-dashboard--card
           file file (unless (string-empty-p summary) (propertize summary 'face 'shadow))))))
    (harness-workbench-dashboard--insert-emacs)
    (harness-workbench-dashboard--insert-earlier)
    (harness-workbench-dashboard--insert-usage)
    (setq harness-workbench-dashboard--rows (nreverse harness-workbench-dashboard--rows))
    (let ((position (or (car (rassoc id harness-workbench-dashboard--rows))
                        (car (nth (min (or index 0) (1- (length harness-workbench-dashboard--rows)))
                                  harness-workbench-dashboard--rows))
                        (point-min))))
      (goto-char position)
      (when window
        (set-window-point window position)
        (when-let* ((start (car (rassoc top harness-workbench-dashboard--rows))))
          (set-window-start window start t))))
    (set-buffer-modified-p nil)))

(defun harness-workbench-dashboard--reload (&rest _)
  "Draw now from local state, then add usage once the ledger has been read."
  (setq harness-workbench-dashboard--summaries nil)
  (harness-workbench-dashboard--draw)
  (when harness-workbench-ledger-directory
    (harness-workbench-ledger-read
     (lambda (rows _why)
       (setq harness-workbench-dashboard--usage
             (cl-list* (harness-workbench-ledger--sum rows harness-workbench-ledger--model)
                       (harness-workbench-ledger--sum rows harness-workbench-ledger--local)
                       (harness-workbench-ledger--sum rows '(used)
                                              (lambda (row) (plist-get row :text)))))
       (harness-workbench-dashboard--draw)))))

(defun harness-workbench-dashboard-refresh ()
  "Update a visible panel without selecting it.
A closed panel stays closed and shows the latest state when reopened."
  (harness-ui-refresh-view (get-buffer "*Workbench*") #'harness-workbench-dashboard--draw
                                 'harness-workbench-dashboard-mode))

(defun harness-workbench-dashboard--activity (&rest _)
  "Follow what the configuration chat reports while its agent works."
  (when (equal (buffer-name) harness-workbench-buffer) (harness-workbench-dashboard-refresh)))

;;;; Moving and folding

(defun harness-workbench-dashboard-next (&optional count)
  "Move COUNT cards forward."
  (interactive "p")
  (let* ((rows harness-workbench-dashboard--rows)
         (index (cl-position (harness-workbench-dashboard--id) rows :key #'cdr :test #'equal)))
    (when rows
      (goto-char (car (nth (if index
                               (max 0 (min (1- (length rows)) (+ index (or count 1))))
                             0)
                           rows))))))

(defun harness-workbench-dashboard-previous ()
  "Move to the previous card."
  (interactive)
  (harness-workbench-dashboard-next -1))

(defun harness-workbench-dashboard-fold ()
  "Fold or unfold the section of the card at point."
  (interactive)
  (let ((key (pcase (harness-workbench-dashboard--id)
               (`(section . ,key) key)
               (`(editor . ,_) 'editor)
               (`(earlier . ,_) 'earlier)
               ((pred stringp) 'files)
               ((and id (pred symbolp)) (ignore id) 'extensions)
               (_ (user-error "Nothing to fold here")))))
    (setq harness-workbench-dashboard--folded
          (if (memq key harness-workbench-dashboard--folded)
              (delq key harness-workbench-dashboard--folded)
            (cons key harness-workbench-dashboard--folded)))
    (harness-workbench-dashboard--draw)
    (goto-char (car (rassoc (cons 'section key) harness-workbench-dashboard--rows)))))

;;;; What is shown around the cards

(defun harness-workbench-dashboard--header ()
  "Say where the request is, then what else wants attention."
  (let ((failed (cl-count 'broken harness-workbench-dashboard--snapshot
                          :key (lambda (item) (plist-get item :state)))))
    (harness-ui-format
     (harness-ui-line
      (1- (window-body-width))
      (concat " Workbench · "
              (pcase harness-workbench--state
                ('thinking "Working") ('validating "Checking") ('writing "Saving")
                ('reviewing "Needs you") (_ "Ready")))
      (when (> failed 0) (format "%d failed" failed))))))

(defun harness-workbench-dashboard--keys ()
  "Return the keys that matter now, fitted to the window.
What the request waits for comes first wherever the cursor is, then
what the card at point offers."
  (let ((id (harness-workbench-dashboard--id)))
    (harness-ui-format
     (harness-ui-hints
      (max 1 (- (window-body-width) 3)) "?"
      (mapcar
       (lambda (key) (concat (propertize (car key) 'face 'help-key-binding) " " (cdr key)))
       (append
        (pcase harness-workbench--state
          ('reviewing '(("d" . "diff") ("a" . "apply") ("r" . "reject")))
          ('idle nil)
          (_ '(("k" . "stop") ("c" . "chat"))))
        (pcase id
          ('(change)
           (append (when (eq harness-workbench--state 'reviewing) '(("t" . "try")))
                   (when (equal (car harness-workbench--outcome) "Applied") '(("u" . "undo")))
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
               ("t" . ,(if (eq 'on (plist-get (cl-find id harness-workbench-dashboard--snapshot
                                                       :key (lambda (item)
                                                              (plist-get item :name)))
                                              :state))
                           "off" "on"))
               ("l" . "history"))))
        '(("N" . "new request") ("/" . "search") ("q" . "close"))))))))

(defvar harness-workbench-dashboard-mode-map
  (let ((map (make-sparse-keymap)))
    (harness-ui-list-keys map #'harness-workbench-dashboard-next #'harness-workbench-dashboard-previous)
    (dolist (entry '(("RET" . harness-workbench-dashboard-visit) ("SPC" . harness-workbench-dashboard-effects)
                     ("TAB" . harness-workbench-dashboard-fold) ("/" . isearch-forward)
                     ("t" . harness-workbench-dashboard-toggle) ("A" . harness-workbench-dashboard-adopt)
                     ("D" . harness-workbench-dashboard-forget)
                     ("a" . harness-workbench-apply) ("r" . harness-workbench-reject)
                     ("l" . harness-workbench-dashboard-history) ("h" . harness-workbench-history)
                     ("v" . harness-workbench-status) ("m" . harness-workbench-manual) ("s" . harness-workbench-usage)
                     ("j" . harness-workbench-journal) ("d" . harness-workbench-diff) ("u" . harness-workbench-undo)
                     ("N" . harness-workbench-dashboard-request) ("!" . harness-workbench-dashboard-quick)
                     ("x" . harness-workbench-dashboard-run) ("p" . harness-workbench-keep-command)
                     ("c" . harness-workbench-chat) ("k" . harness-workbench-abort)))
      (define-key map (kbd (car entry)) (cdr entry)))
    map)
  "Keyboard controls for the Workbench panel.")

(define-derived-mode harness-workbench-dashboard-mode special-mode "Workbench"
  "Follow a configuration request and inspect what the configuration loads.
\\{harness-workbench-dashboard-mode-map}"
  (setq-local harness-ui-actions #'harness-workbench-dashboard--actions
              harness-ui-target #'harness-workbench-dashboard--id
              harness-ui-sections
              '(("Card" harness-workbench-dashboard-visit harness-workbench-dashboard-effects
                 harness-workbench-dashboard-toggle harness-workbench-apply harness-workbench-reject
                 harness-workbench-keep-command harness-workbench-dashboard-adopt
                 harness-workbench-dashboard-history harness-workbench-dashboard-forget)
                ("Ask" harness-workbench-dashboard-request harness-workbench-dashboard-quick harness-workbench-chat
                 harness-workbench-abort)
                ("Review" harness-workbench-diff harness-workbench-undo harness-workbench-status harness-workbench-manual
                 harness-workbench-usage harness-workbench-journal harness-workbench-history))
              word-wrap t
              ;; What is not about the configuration starts folded.
              harness-workbench-dashboard--folded (list 'editor 'earlier)
              revert-buffer-function #'harness-workbench-dashboard--reload
              header-line-format '(:eval (harness-workbench-dashboard--header))
              mode-line-format '(:eval (harness-workbench-dashboard--keys)))
  (harness-ui-no-line-numbers)
  (hl-line-mode 1))

;;;###autoload
(defun harness-workbench-dashboard ()
  "Show the Workbench panel beside your work, or leave it when already there.
It follows requests, reviews and quick commands and lists reversible
extensions with the rest of the loaded configuration."
  (interactive)
  (if (derived-mode-p 'harness-workbench-dashboard-mode)
      (quit-window)
    (let* ((view (get-buffer-create "*Workbench*"))
           (window (harness-ui-display view :width 58 :height 14)))
      (if (window-live-p window) (select-window window) (pop-to-buffer-same-window view))
      ;; Also a panel left by an older version of this file starts afresh.
      (unless (eq revert-buffer-function #'harness-workbench-dashboard--reload)
        (harness-workbench-dashboard-mode))
      ;; Opening starts at the top, where what needs you is.
      (goto-char (point-min))
      (harness-workbench-dashboard--reload))))

(defun harness-workbench-dashboard--main (command)
  "Run COMMAND from the ordinary work area, so that it acts on your buffer."
  (when (window-parameter (selected-window) 'window-side)
    (select-window (harness-ui-main-window)))
  (call-interactively command))

(defun harness-workbench-dashboard-request ()
  "Send a request about the buffer you are working in."
  (interactive)
  (harness-workbench-dashboard--main #'harness-workbench))

(defun harness-workbench-dashboard-quick ()
  "Generate a command and run it in the buffer you are working in."
  (interactive)
  (harness-workbench-dashboard--main #'harness-workbench-quick-command))

(defun harness-workbench-dashboard-run ()
  "Run the latest quick command again in the buffer you are working in."
  (interactive)
  (harness-workbench-dashboard--main #'harness-workbench-run-command))

(defun harness-workbench-dashboard--extension ()
  "Return the extension at point as it is now."
  (let ((name (harness-workbench-dashboard--id)))
    (unless (and name (symbolp name))
      (user-error "Move to an extension first"))
    (let* ((key (lambda (extension) (plist-get extension :name)))
           (shown (cl-find name harness-workbench-dashboard--snapshot :key key))
           (live (cl-find name (harness-workbench-extension-list) :key key)))
      (unless (and live (equal shown live))
        (user-error "Extension changed or disappeared.  Press g to refresh"))
      live)))

(defun harness-workbench-dashboard--file ()
  "Return the absolute file of the row at point."
  (let ((id (harness-workbench-dashboard--id)))
    (if (stringp id) (expand-file-name id (harness-workbench--root))
      (plist-get (harness-workbench-dashboard--extension) :file))))

(defun harness-workbench-dashboard-visit ()
  "Open what the card at point is about, in the work area.
A change opens its review or the chat, a command runs again, a heading
folds its section and an extension or a file opens its source."
  (interactive)
  (pcase (harness-workbench-dashboard--id)
    ('(change) (if (eq harness-workbench--state 'reviewing) (harness-workbench-diff) (harness-workbench-chat)))
    ('(command) (harness-workbench-dashboard-run))
    ('(usage) (harness-workbench-usage))
    (`(section . ,_) (harness-workbench-dashboard-fold))
    (`(review . ,key)
     (when (window-parameter (selected-window) 'window-side)
       (select-window (harness-ui-main-window)))
     (harness-review-visit key))
    (`(editor . ,kind)
     (harness-ui-preview (alist-get kind harness-workbench-dashboard--editor)
                               (harness-workbench-dashboard--in-effect-detail kind)))
    (`(earlier . ,index)
     (pcase-let ((`(,request ,label . ,fact) (nth index (harness-workbench-dashboard--earlier))))
       (harness-ui-preview "Earlier request"
                                 (format "Request\n  %s\n\n%s\n  %s\n" request label fact))))
    (_ (let ((file (harness-workbench-dashboard--file)))
         (when (window-parameter (selected-window) 'window-side)
           (select-window (harness-ui-main-window)))
         (find-file file)))))

(defun harness-workbench-dashboard-adopt ()
  "Ask the agent to rewrite the file at point as reversible extensions.
The result goes through the usual validation and review."
  (interactive)
  (let ((file (harness-workbench-dashboard--id)))
    (unless (stringp file) (user-error "Move to a file under Files first"))
    (harness-workbench (format "Move the configuration in `%s' into managed extensions, \
one independent concern to a file.  Keep the behavior identical, remove what you \
move from `%s' and leave there what cannot be expressed through reversible effects."
                       file file))))

(defun harness-workbench-dashboard-toggle ()
  "Switch the extension at point off, or back on, and keep it so.
On a pending change, try it in this session instead."
  (interactive)
  (if (equal (harness-workbench-dashboard--id) '(change))
      (harness-workbench-try)
    (harness-workbench-dashboard--toggle-extension)))

(defun harness-workbench-dashboard--toggle-extension ()
  "Switch the extension at point off, or back on, and keep it so."
  (harness-workbench--require-idle)
  (let* ((extension (harness-workbench-dashboard--extension))
         (name (plist-get extension :name))
         (on (not (eq (plist-get extension :state) 'on))))
    (harness-workbench-extension-keep name on)
    (harness-workbench--commit (format "switch %s %s" name (if on "on" "off"))
                   (list (harness-workbench-extension-off-file)))
    (revert-buffer)
    ;; What it is now, not what was asked for: an extension that signals when it
    ;; is switched on is not on.
    (message "Workbench · %s"
             (pcase (plist-get (harness-workbench-dashboard--extension) :state)
               ('on (format "%s is on" name))
               ('broken (format "%s could not be switched on: %s" name
                                (plist-get (harness-workbench-dashboard--extension) :error)))
               (_ (format "%s is off — what it changed is as it was" name))))))

(defun harness-workbench-dashboard--change-detail ()
  "Describe the request, its files and its check in full."
  (concat (format "Request\n  %s\n" (or harness-workbench--request "none"))
          (when harness-workbench--changed
            (concat "\nFiles\n  " (string-join harness-workbench--changed "\n  ") "\n"))
          (pcase harness-workbench--verdict
            (`(,ok . ,detail) (format "\nValidation %s\n  %s\n" (if ok "passed" "failed") detail)))
          (when harness-workbench--cautions
            (format "\nCould slow Emacs down\n  uses %s\n"
                    (mapconcat #'symbol-name harness-workbench--cautions ", ")))
          (when harness-workbench--tried "\nLive in this session, not committed.\n")
          (pcase harness-workbench--outcome
            (`(,label . ,fact) (format "\n%s\n  %s\n" label fact)))))

(defun harness-workbench-dashboard-effects ()
  "Preview the card at point in full.
A change shows its request, files and check, a command its code and an
extension its active effects."
  (interactive)
  (pcase (harness-workbench-dashboard--id)
    ('(change) (harness-ui-preview "Change" (harness-workbench-dashboard--change-detail)))
    ('(command)
     (harness-ui-preview "Quick command"
                               (or (nth 2 harness-workbench--current-command) "Still being generated.\n")))
    ((or '(usage) `(section . ,_) `(review . ,_) `(editor . ,_) `(earlier . ,_))
     (harness-workbench-dashboard-visit))
    (_ (harness-workbench-dashboard--extension-effects))))

(defun harness-workbench-dashboard--extension-effects ()
  "Preview the active effects of the extension at point."
  (let* ((extension (harness-workbench-dashboard--extension))
         (name (plist-get extension :name))
         (affected (harness-workbench-extension--entangled (harness-workbench-extension--get name))))
    (harness-ui-preview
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
                                    (symbol-name (harness-workbench-extension--record-name item)))
                                  affected "\n  ") "\n"))
             (when-let* ((file (plist-get extension :file)))
               (concat "\n" (abbreviate-file-name file)))))))

(defun harness-workbench-dashboard-forget ()
  "Forget the extension at point for good: switch it off and delete its file."
  (interactive)
  (let* ((extension (harness-workbench-dashboard--extension))
         (file (plist-get extension :file)))
    (harness-workbench--require-idle)
    (unless (and (stringp file) (not (file-remote-p file))
                 (file-in-directory-p file harness-workbench-extension-directory)
                 (file-regular-p file) (not (file-symlink-p file)))
      (user-error "Only a managed extension file can be deleted here"))
    (let ((before (file-attributes file)))
      (when (yes-or-no-p (format "Forget %s and delete %s? "
                                 (plist-get extension :name) (abbreviate-file-name file)))
        (harness-workbench--require-idle)
        (unless (and (equal extension (harness-workbench-dashboard--extension))
                     (equal before (file-attributes file))
                     (= 1 (cl-count file (harness-workbench-extension-list) :test #'equal
                                    :key (lambda (item) (plist-get item :file))))
                     (not (when-let* ((buf (find-buffer-visiting file))) (buffer-modified-p buf))))
          (user-error "Extension file changed, has unsaved edits or defines several extensions"))
        (delete-file file)
        (harness-workbench-extension-forget-file file)
        (harness-workbench--commit (format "forget %s" (plist-get extension :name)) (list file))
        (revert-buffer)))))

(provide 'harness-workbench-dashboard)
;;; harness-workbench-dashboard.el ends here
