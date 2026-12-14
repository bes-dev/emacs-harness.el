;;; emacs-harness-transcript.el --- Protected transcript and streamed output -*- lexical-binding: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Protected transcript and streamed output.  Loaded by the application entry point.
;;; Code:

(require 'emacs-harness-chat-state)
(require 'emacs-harness-ui)
(require 'emacs-harness-markdown)
(require 'emacs-harness-follow)

(defvar-local emacs-harness-chat--older nil "Hidden prefix of a long transcript.")
(defvar-local emacs-harness-chat--full nil "Keep earlier messages visible.")

(defun emacs-harness-chat--window-history ()
  "Limit redisplay to recent blocks while the reader follows the tail."
  (when (overlayp emacs-harness-chat--older) (delete-overlay emacs-harness-chat--older))
  (setq emacs-harness-chat--older nil)
  (when-let* ((cut (and (not emacs-harness-chat--full)
                        (nth 239 emacs-harness-chat--blocks)))
              ((> cut (point-min))) ((>= (point) cut))
              ((not (use-region-p)))
              ((cl-every (lambda (win) (>= (window-point win) cut))
                         (get-buffer-window-list (current-buffer) nil t))))
    (let ((ov (make-overlay (point-min) cut)))
      (setq emacs-harness-chat--older ov)
      (overlay-put ov 'invisible t)
      (overlay-put ov 'before-string (propertize "Earlier messages · C-c C-v to reveal\n" 'face 'shadow))
      (overlay-put ov 'isearch-open-invisible #'delete-overlay))))

(defun emacs-harness-chat-history-size ()
  "Toggle full transcript display, keeping all text available for search."
  (interactive)
  (setq emacs-harness-chat--full (not emacs-harness-chat--full))
  (emacs-harness-chat--window-history))

(defun emacs-harness-chat--display-name ()
  "Return the module label or the working directory's short name."
  (string-join (delq nil (list emacs-harness-chat-group
                               (or emacs-harness-chat--label
                                   (file-name-nondirectory
                                    (directory-file-name emacs-harness-chat--directory)))))
               " · "))

(defun emacs-harness-chat--clear (&optional intro)
  "Empty this chat down to its prompt, with the keys said first when INTRO."
  (emacs-harness-markdown-reset)
  (emacs-harness-forget)
  (when (overlayp emacs-harness-chat--older) (delete-overlay emacs-harness-chat--older))
  (setq emacs-harness-chat--older nil emacs-harness-chat--full nil)
  (setq emacs-harness-chat--review-token (make-symbol "conversation")
        emacs-harness-chat--failure nil emacs-harness-chat--touched nil
        emacs-harness-chat--questions nil emacs-harness-answer-function nil
        emacs-harness-chat--blocks nil emacs-harness-chat--draft-point nil
        emacs-harness-chat--saved-input nil buffer-undo-list nil)
  (let ((inhibit-read-only t) (buffer-undo-list t))
    (erase-buffer)
    (setq emacs-harness-chat--tail (point-marker)
          emacs-harness-chat--calls (make-hash-table :test #'equal)
          emacs-harness-chat--busy nil emacs-harness-chat--thinking nil
          emacs-harness-chat--compacting nil emacs-harness-chat--children nil
          emacs-harness-chat--pen nil emacs-harness-chat--fence nil
          emacs-harness-chat--plan nil emacs-harness-chat--attached nil
          emacs-harness-chat--said nil emacs-harness-chat--recall nil)
    (emacs-harness-chat--stop-clock)
    (when intro
      (emacs-harness-chat--insert
       (format "◆ %s\n" (emacs-harness-chat--display-name))
       'emacs-harness-markdown-heading)
      (emacs-harness-chat--insert
       "Write below.  C-c ? opens commands.\n" 'emacs-harness-chat-note))
    (goto-char (point-max))
    (insert (propertize (emacs-harness-ui-prompt "Message")
                        'read-only t 'rear-nonsticky t 'front-sticky t))
    (setq emacs-harness-chat--input (point-marker))
    (emacs-harness-ui-input emacs-harness-chat--input))
  (emacs-harness-publish 'ready "Ready"))

(defun emacs-harness-chat--replayed (note)
  "End the playing back of a conversation into this chat; add NOTE."
  (save-restriction
    (widen)
    (emacs-harness-chat-note note)
    (emacs-harness-chat--window-history)
    (when emacs-harness-activity-hook
      (cl-loop for (mark next) on (reverse (seq-take emacs-harness-chat--blocks 20))
               do (emacs-harness-publish
                   'ready (buffer-substring-no-properties
                           mark (min (or next emacs-harness-chat--tail) (+ mark 240)))
                   "History" mark)))))

(defun emacs-harness-chat--header ()
  "Keep the active turn and stop command visible before optional details."
  (let* ((width (max 1 (1- (window-body-width))))
         (model (plist-get (emacs-harness-chat--option "model") :currentValue))
         (plan emacs-harness-chat--plan)
         (step (cl-find "in_progress" plan :test #'equal
                        :key (lambda (item) (plist-get item :status))))
         (title (or emacs-harness-chat--title (emacs-harness-chat--display-name)))
         (subject (propertize (truncate-string-to-width
                               (car (split-string title "\n")) 48 nil nil "…")
                              'face 'bold))
         (state (when emacs-harness-chat--busy
                  (format "%s %ds"
                          (cond (emacs-harness-chat--compacting "making room")
                                (emacs-harness-chat--thinking "thinking")
                                (t "working"))
                          (floor (float-time (time-since emacs-harness-chat--busy))))))
         (primary (cond (emacs-harness-chat--preparing " Preparing · C-c C-k stop")
                        (emacs-harness-chat--questions " C-c C-y answer · Waiting")
                        (state
                         (concat (propertize " C-c C-k stop  " 'face 'help-key-binding)
                                 (propertize state 'face 'emacs-harness-chat-accent)))
                        (t (concat " ◆ " subject)))))
    (emacs-harness-ui-format
     (emacs-harness-ui-line
      width primary
      (when emacs-harness-chat--recoveries
        (format "C-c C-u recover %d" (length emacs-harness-chat--recoveries)))
      (when emacs-harness-chat--children
        (format "%d helping" (length emacs-harness-chat--children)))
      (when plan (format "plan %d/%d"
                         (cl-count "completed" plan :test #'equal
                                   :key (lambda (item) (plist-get item :status)))
                         (length plan)))
      (when emacs-harness-chat--attached
        (format "%d attached · C-c C-a" (length emacs-harness-chat--attached)))
      (and state "RET steers")
      (and step (car (split-string (or (plist-get step :content) "") "\n")))
      (when emacs-harness-chat--attached
        (mapconcat #'car emacs-harness-chat--attached ", "))
      (and state subject)
      (and model (propertize model 'face 'shadow))
      (pcase emacs-harness-chat--usage
        (`(,(and used (pred numberp)) . ,(and size (pred numberp) (pred (< 0))))
         (format "%d%% of context" (/ (* 100 used) size))))))))

(defun emacs-harness-chat--start-clock ()
  "Redraw the header every second for the length of a turn."
  (emacs-harness-chat--stop-clock)
  (let ((buffer (current-buffer)))
    (setq emacs-harness-chat--clock
          (run-at-time 1 1 (lambda ()
                             (when (get-buffer-window buffer t)
                               (force-mode-line-update t)))))))

(defun emacs-harness-chat--stop-clock ()
  "Stop redrawing the header of this chat."
  (when emacs-harness-chat--clock
    (cancel-timer emacs-harness-chat--clock)
    (setq emacs-harness-chat--clock nil)))

(defun emacs-harness-chat--option (id)
  "Return the session option called ID, a plist, or nil."
  (cl-find id emacs-harness-chat--options :test #'equal
           :key (lambda (option) (plist-get option :id))))

;;;; Writing into the transcript

(defun emacs-harness-chat--written (text face &optional prefix)
  "Return TEXT in FACE, read-only and set in, as the transcript has it.
Its lines are set in by PREFIX, by default `emacs-harness-chat--indent'."
  (let ((prefix (or prefix emacs-harness-chat--indent)))
    (apply #'propertize text 'read-only t 'front-sticky t
           'line-prefix prefix 'wrap-prefix prefix
           (and face (list 'face face)))))

(defun emacs-harness-chat--insert (text &optional face prefix)
  "Add TEXT (in FACE) to the transcript, above the prompt.
Its lines are set in by PREFIX, by default `emacs-harness-chat--indent'.  The
window keeps following the conversation unless it was scrolled away."
  (let* ((inhibit-read-only t)
         (followers (cl-remove-if-not
                     (lambda (win) (>= (window-point win) emacs-harness-chat--tail))
                     (get-buffer-window-list (current-buffer) nil t))))
    (emacs-harness-ui-output
     (lambda ()
       (save-excursion
         (goto-char emacs-harness-chat--tail)
         (insert (emacs-harness-chat--written text face prefix))
         (set-marker emacs-harness-chat--tail (point)))))
    (dolist (win followers)
      (when (and emacs-harness-chat--input (window-live-p win)
                 (eq (window-buffer win) (current-buffer))
                 (< (window-point win) emacs-harness-chat--input))
        (set-window-point win emacs-harness-chat--input)))))

(defun emacs-harness-chat--dress (&optional all)
  "Dress the lines of the answer being written that are finished.
With ALL, the line still being written too: nothing more is coming."
  (when emacs-harness-chat--pen
    (let ((inhibit-read-only t) (buffer-undo-list t))
      (save-excursion
        (goto-char emacs-harness-chat--pen)
        (while (and (< (point) emacs-harness-chat--tail)
                    (or all (save-excursion
                              (search-forward "\n" emacs-harness-chat--tail t))))
          (let ((end (min (line-end-position) emacs-harness-chat--tail)))
            (setq emacs-harness-chat--fence
                  (emacs-harness-markdown-line (point) end emacs-harness-chat--fence
                                               emacs-harness-chat--directory emacs-harness-chat--indent))
            (goto-char (min (1+ end) emacs-harness-chat--tail))))
        (set-marker emacs-harness-chat--pen (point))))))

(defun emacs-harness-chat--fresh-line ()
  "Make sure the transcript ends at the start of a line.
Whatever is written next is not the answer: the answer so far is done,
and stands apart from what follows it."
  (let ((answered emacs-harness-chat--pen))
    (emacs-harness-chat--dress t)
    (setq emacs-harness-chat--pen nil emacs-harness-chat--fence nil)
    (unless (or (= emacs-harness-chat--tail (point-min))
                (eq (char-before emacs-harness-chat--tail) ?\n))
      (emacs-harness-chat--insert "\n"))
    (when answered (emacs-harness-chat--blank-line))))

(defun emacs-harness-chat--blank-line ()
  "Make sure the transcript ends in an empty line, unless it is empty."
  (unless (or (= emacs-harness-chat--tail (point-min))
              (equal (buffer-substring (max (point-min) (- emacs-harness-chat--tail 2))
                                       emacs-harness-chat--tail)
                     "\n\n"))
    (emacs-harness-chat--insert "\n")))

(defun emacs-harness-chat-note (text &optional face buffer)
  "Write TEXT into the transcript of BUFFER (default: this chat) as an aside.
It is shown in FACE, by default the one for things that are not the
conversation itself."
  (with-current-buffer (or buffer (current-buffer))
    (emacs-harness-chat--fresh-line)
    (emacs-harness-chat--insert text (or face 'emacs-harness-chat-note))))

(defun emacs-harness-chat--on-user (text)
  "Show TEXT as something the person said."
  (push text emacs-harness-chat--said)
  (emacs-harness-chat--fresh-line)
  (emacs-harness-chat--blank-line)
  (push (copy-marker emacs-harness-chat--tail) emacs-harness-chat--blocks)
  (when emacs-harness-chat--busy
    (emacs-harness-publish 'working text "You" emacs-harness-chat--tail))
  (emacs-harness-chat--insert (concat text "\n") 'emacs-harness-chat-said
                              (propertize "▎ " 'face 'emacs-harness-chat-accent))
  (emacs-harness-chat--insert "\n"))

(defun emacs-harness-chat--on-text (delta)
  "Stream answer DELTA, swallowing the blank chunks around tool activity.
Each line is dressed as it is finished, so the answer reads as it will
read while it is still arriving."
  (let ((leading (not emacs-harness-chat--pen)))
    (setq emacs-harness-chat--thinking nil)
    (when (and leading (not (string-empty-p (string-trim delta))))
      (emacs-harness-chat--fresh-line)
      (emacs-harness-chat--blank-line)
      (push (copy-marker emacs-harness-chat--tail) emacs-harness-chat--blocks)
      (setq emacs-harness-chat--pen (copy-marker emacs-harness-chat--tail)
            emacs-harness-chat--answer (copy-marker emacs-harness-chat--tail)))
    (emacs-harness-chat--insert (if leading (string-trim-left delta) delta))
    (when (string-search "\n" delta) (emacs-harness-chat--dress))))

(defun emacs-harness-chat--on-thought (delta)
  "Note that the model is reasoning; show DELTA when that is asked for."
  (setq emacs-harness-chat--thinking t)
  (when emacs-harness-chat-show-thoughts
    (emacs-harness-chat--insert delta 'emacs-harness-chat-note)))

(defun emacs-harness-chat--on-tool (call)
  "Log tool CALL as a line that its ending will finish."
  (setq emacs-harness-chat--thinking nil)
  (when (member (plist-get call :kind) '("edit" "delete" "move"))
    (dolist (location (append (plist-get call :locations) nil))
      (cl-pushnew (plist-get location :path) emacs-harness-chat--touched :test #'equal)))
  (emacs-harness-chat--fresh-line)
  (puthash (plist-get call :toolCallId) (cons (copy-marker emacs-harness-chat--tail) call)
           emacs-harness-chat--calls)
  (let ((title (emacs-harness-chat--call-title call)))
    (when (and emacs-harness-chat--busy (not emacs-harness-chat--questions))
      (emacs-harness-publish 'working title))
    (emacs-harness-chat--activity title)
    (emacs-harness-chat--insert (format "◦ %s\n" title) 'emacs-harness-chat-tool)))

(defun emacs-harness-chat-touched (buffer)
  "Return the files the agent's editing tools wrote in the last turn of BUFFER.
Absolute names.  What a shell command wrote is not among them: only a
tool that says what it edits is taken at its word."
  (buffer-local-value 'emacs-harness-chat--touched buffer))

(defun emacs-harness-chat--call-title (call)
  "Return the line that stands for tool CALL in the transcript.
It says what is being done rather than which tool does it: a command as
typed, a file by its name here, a question to this Emacs as one."
  (let* ((title (or (plist-get call :title) (plist-get call :kind) "tool"))
         (input (plist-get call :rawInput))
         (files (mapconcat
                 (lambda (location)
                   (file-relative-name (plist-get location :path)
                                       emacs-harness-chat--directory))
                 (plist-get call :locations) ", "))
         (line (lambda (text)
                 (truncate-string-to-width
                  (or (car (split-string (format "%s" (or text "")) "\n" t "[ \t]+"))
                      "")
                  72 nil nil "…"))))
    (cond
     ((plist-get input :what) (format "λ %s" (funcall line (plist-get input :what))))
     ((string-match "\\`mcp__emacs__\\([^ ]*\\)" title)
      (format "λ %s %s" (match-string 1 title) (funcall line (cadr input))))
     ((plist-get input :command)
      (format "$ %s" (funcall line (plist-get input :command))))
     ((and (member (plist-get call :kind) '("read" "edit" "delete" "move"))
           (not (string-empty-p files)))
      (format "%s %s" (plist-get call :kind) files))
     (t (funcall line title)))))

(defun emacs-harness-chat--on-tool-update (call)
  "Mark the line of tool CALL with how it ended.
A call that failed says why under its own line: what went wrong is the
part of a tool's output worth reading without being asked."
  (when-let* ((id (plist-get call :toolCallId))
              (begun (gethash id emacs-harness-chat--calls))
              (at (car begun)))
    (let ((failed (equal (plist-get call :status) "failed"))
          (inhibit-read-only t))
      (unless failed (emacs-harness-follow (cdr begun)))
      (emacs-harness-ui-output
       (lambda ()
         (save-excursion
           (goto-char at)
           (when (looking-at "◦")
             (replace-match (emacs-harness-chat--written (if failed "✗" "✓")
                                                         (if failed 'error 'success))
                            t t))
           (when-let* ((said (and failed (emacs-harness-chat--call-output call))))
             ;; Before the line's own newline, so that the line of the call
             ;; after this one stays where its marker says it is.
             (end-of-line)
             (insert (emacs-harness-chat--written (format "\n  %s" said) 'error))))))
      (set-marker at nil)
      (remhash id emacs-harness-chat--calls))))

(defun emacs-harness-chat--call-output (call)
  "Return the last line of the output of tool CALL, or nil."
  (let* ((content (append (plist-get call :content) nil))
         (text (plist-get (plist-get (car content) :content) :text)))
    ;; Not the lines that only frame the output: an exit status, and the
    ;; tags an agent fences untrusted text with.
    (car (last (cl-remove-if
                (lambda (line)
                  (string-match-p "\\`\\(?:\\[exit status\\|</?[a-z_]+[^>]*>\\'\\)"
                                  line))
                (split-string (or text "") "\n" t))))))

(defun emacs-harness-chat--on-notice (severity title)
  "Say TITLE, something to know that is not part of the conversation.
SEVERITY is the agent's word for how much it matters."
  (emacs-harness-chat-note (format "⚠ %s\n" title)
                           (if (equal severity "error") 'error 'warning)))

(defun emacs-harness-chat--on-compaction (status)
  "Follow the context being summarized, which is now in STATUS."
  (setq emacs-harness-chat--compacting (equal status "in_progress"))
  (when (equal status "completed")
    (emacs-harness-chat-note "— earlier conversation summarized to make room —\n"))
  (force-mode-line-update))

(defun emacs-harness-chat--on-child (id title state)
  "Note that the agent ID, shown as TITLE, is now in STATE."
  (let ((working (not (equal state "idle"))))
    (unless (eq working (and (member id emacs-harness-chat--children) t))
      (setq emacs-harness-chat--children
            (if working (cons id emacs-harness-chat--children)
              (delete id emacs-harness-chat--children)))
      (emacs-harness-chat-note (format "⤷ %s %s\n" title
                                       (if working "started" "finished")))
      (force-mode-line-update))))

(defun emacs-harness-chat--on-child-tool (title call)
  "Log tool CALL of the helping agent shown as TITLE."
  (emacs-harness-chat-note (format "  ⤷ %s · %s\n" title
                                   (or (plist-get call :title) "tool"))))

(defun emacs-harness-chat-reply (buffer)
  "Return the last completed reply in BUFFER."
  (buffer-local-value 'emacs-harness-chat--reply buffer))

(defun emacs-harness-chat-say (buffer)
  "Say in the echo area what the agent of BUFFER said last.
For someone who is not looking at that chat.  A few lines are said
whole; of more, the first line and where the rest is — a window nobody
asked for is never opened."
  (let* ((prefix (buffer-local-value 'emacs-harness-chat-prefix buffer))
         (reply (buffer-local-value 'emacs-harness-chat--reply buffer))
         (lines (and reply (split-string (substring reply 0 (min (length reply)
                                                                 (1+ (* 3 (frame-width)))))
                                         "\n" t))))
    (cond ((get-buffer-window buffer))
          ((null lines) (message "%s done" prefix))
          ((and (<= (length lines) 3)
                (<= (length reply) (* 3 (frame-width)))
                (<= (string-width reply) (* 3 (frame-width))))
           (message "%s %s" prefix reply))
          (t (message "%s %s\n   … the rest is in %s" prefix
                      (truncate-string-to-width (car lines) (- (frame-width) 6)
                                                nil nil "…")
                      (buffer-name buffer))))))

(provide 'emacs-harness-transcript)
;;; emacs-harness-transcript.el ends here
