;;; harness.el --- ACP sessions and live editor tools for agent applications -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; URL: https://github.com/bes-dev/emacs-harness.el
;; Version: 0.3.0
;; Package-Requires: ((emacs "28.1"))
;; Keywords: tools, processes
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Configure one module per buffer and submit explicit requests.  Each
;; module owns a warm agent, each buffer its own ordered stream of turns.
;; Tools are opt-in.  For a full interactive client see harness-chat.

;;; Code:

(require 'harness-acp)
(autoload 'harness-tool "harness-tools")
(autoload 'harness-select-tools "harness-tools")
(autoload 'harness-live-place "harness-live")
(autoload 'harness-live-undo "harness-live")
(defvar harness-journal nil)
(require 'harness-events)
(require 'harness-jobs)
(require 'harness-permissions)
(autoload 'harness-project-task "harness-chat" nil t)
(autoload 'harness-ask "harness-chat" nil t)

(defconst harness-directory
  (file-name-directory
   (directory-file-name (file-name-directory (or load-file-name (locate-library "harness")))))
  "The checkout that holds lisp/ and the optional modules directory.")

(defconst harness-modules
  '((ade . harness-ade) (coauthor . harness-coauthor) (wiki . harness-wiki)
    (workbench . harness-workbench))
  "Bundled modules and the feature each one provides.")

;;;###autoload
(defun harness-use (module)
  "Load one bundled MODULE on demand without enabling its global modes.
Choose workbench, coauthor, wiki or ade.  Third-party packages can
require the core directly."
  (interactive
   (list (intern (completing-read "Module: " harness-modules nil t))))
  (when (and (memq module '(coauthor wiki)) (version< emacs-version "30.1"))
    (user-error "%s needs Emacs 30.1 or later" (capitalize (symbol-name module))))
  (let* ((feature (or (alist-get module harness-modules)
                      (user-error "Unknown module: %s" module)))
         (dir (expand-file-name (concat "modules/" (symbol-name module))
                                harness-directory))
         (source (expand-file-name (concat (symbol-name feature) ".el") dir)))
    (unless (file-readable-p source)
      (user-error "Module %s missing from %s" module harness-directory))
    (when-let* (((featurep feature))
                (loaded (symbol-file feature 'provide))
                ((not (file-equal-p (file-name-directory loaded) dir))))
      (user-error "Another copy of %s is already loaded.  Restart before switching" module))
    (add-to-list 'load-path dir)
    (require feature)))

(cl-defstruct (harness-module (:constructor harness-module))
  "A reusable owner of a process, independent of other modules.
COMMAND is argv or a function returning argv.  OPTIONS runs in the
calling buffer and returns ACP options.  SAVE receives a session ID.
CHANGED refreshes the module view when a request starts or ends."
  name command options save changed agent)

(defvar-local harness-owner nil "Module using this buffer.")

(defvar-local harness-session nil "The current document session.")
(defvar-local harness-queue nil "Explicit requests waiting in order.")
(defvar-local harness-job nil "The current request.")
(defvar-local harness--chunks nil "Text waiting for the next preview.")
(defvar-local harness-text "" "Answer received so far.")
(defvar-local harness--phase nil "Current stage of the active request.")
(defvar-local harness--clock nil "Progress timer for this buffer.")
(defvar-local harness--calls nil "Names of active tool calls by ID.")
(defvar-local harness-activity nil "Recent activity, newest first.")
(defvar-local harness-report nil "Last outcome reported by the module.")

(defun harness-bind (module)
  "Attach MODULE lazily to this buffer without starting an agent."
  (when (and harness-owner (not (eq module harness-owner)))
    (user-error "Already attached to %s" (harness-module-name harness-owner)))
  (setq harness-owner module)
  (add-hook 'harness-progress-hook #'harness--join -90 t)
  (add-hook 'kill-buffer-hook #'harness-reset nil t)
  (add-hook 'change-major-mode-hook #'harness-reset nil t))

(defun harness-unbind ()
  "Stop work and detach the current buffer from its module."
  (harness-reset)
  (remove-hook 'harness-progress-hook #'harness--join t)
  (remove-hook 'kill-buffer-hook #'harness-reset t)
  (remove-hook 'change-major-mode-hook #'harness-reset t)
  (harness-forget)
  (setq harness-owner nil harness-activity nil harness-report nil))

(defun harness--changed ()
  "Publish a change to the current module."
  (when-let* ((harness-owner)
              (fn (harness-module-changed harness-owner)))
    (funcall fn)))

(defun harness-agent (module)
  "Return the agent owned by MODULE, creating its lazy handle once."
  (or (harness-module-agent module)
      (let ((command (harness-module-command module)))
        (setf (harness-module-agent module)
              (harness-acp-agent
               (harness-permissions-command
                (intern (harness-module-name module))
                (if (functionp command) (funcall command) command)))))))

(cl-defstruct (harness-turn (:constructor harness--make-turn))
  prompt done what context start place)

(defun harness-event (text)
  "Record TEXT without logging the document or tool arguments."
  (push (concat (format-time-string "%H:%M:%S  ") text) harness-activity)
  (when (nthcdr 30 harness-activity)
    (setcdr (nthcdr 29 harness-activity) nil))
  (force-mode-line-update t))

(defun harness--stage (stage)
  "Display STAGE for the active turn."
  (unless (equal stage harness--phase)
    (setq harness--phase stage)
    (when harness-job
      (harness-publish
       'working (concat stage " · " (harness-turn-what harness-job))))
    (harness-event stage)))

(defun harness--tool (update)
  "Track a tool from its ACP UPDATE."
  (let* ((id (plist-get update :toolCallId))
         (status (plist-get update :status))
         (name (or (plist-get update :name)
                   (cdr (assoc id harness--calls))
                   (plist-get update :title) (plist-get update :kind) "tool"))
         (label (string-remove-prefix (concat "mcp__" (harness-module-name harness-owner) "__") name)))
    (setq harness--calls (assoc-delete-all id harness--calls))
    (if (member status '("completed" "failed" "cancelled"))
        (harness-event (concat label " · " status))
      (push (cons id label) harness--calls))
    (harness--stage (or (cdar harness--calls) "Working"))))

(defun harness--open ()
  "Open an asynchronous session bound to this buffer."
  (let ((doc (current-buffer)) session)
    (cl-flet ((guard (fn)
                (lambda (&rest args)
                  (when (buffer-live-p doc)
                    (with-current-buffer doc
                      (when (and (eq session harness-session)
                                 harness-job)
                        (apply fn args)))))))
      (setq session
            (apply #'harness-acp-open
                   (harness-agent harness-owner)
                   default-directory
                   :server-name (harness-module-name harness-owner)
                   :replay 'skip
                   :permission (let ((app (intern (harness-module-name harness-owner))))
                                 (lambda (call) (harness-permission-decide app call)))
                   :mcp-servers (harness-permission (intern (harness-module-name harness-owner)) :mcp)
                   :on-tool-update (guard #'harness--tool)
                   :on-notice (guard (lambda (_severity title) (harness--stage title)))
                   :on-compaction (guard (lambda (status)
                                           (harness--stage
                                            (if (equal status "in_progress")
                                                "Summarizing" "Working"))))
                   :on-stage (guard #'harness--stage)
                   :on-tool (guard #'harness--tool)
                   :on-text (guard (lambda (chunk)
                                     (harness--stage "Writing")
                                     (push chunk harness--chunks)))
                   :on-done (guard (lambda (reason)
                                     (harness--finish
                                      (equal reason "end_turn") reason)))
                   :on-fail (guard (lambda (why _code) (harness--finish nil why)))
                   :on-exit (guard
                             (lambda ()
                               (harness--finish
                                nil (harness-acp-exit-reason
                                     (harness-acp-session-agent session)))))
                   (when-let* ((options (harness-module-options harness-owner)))
                     (funcall options)))))))

(defun harness-context (&optional key)
  "Return the active turn's module data, or its plist value at KEY."
  (when harness-job
    (let ((data (harness-turn-context harness-job)))
      (if key (plist-get data key) data))))

(defun harness-submit (prompt done what &optional context)
  "Queue PROMPT labelled WHAT with module CONTEXT and call DONE on success."
  (unless harness-owner (user-error "Bind a module before submitting"))
  (let ((turn (harness--make-turn :prompt prompt :done done
                                        :what what :context context :place (harness-live-place))))
    (setq harness-queue (nconc harness-queue (list turn)))
    (harness-event (concat "Queued · " what))
    (harness--next)))

(defun harness--join ()
  "Join accumulated deltas only when the view or the final answer needs them."
  (when harness--chunks
    (setq harness-text
          (apply #'concat harness-text (nreverse harness--chunks))
          harness--chunks nil)))

(defun harness--next ()
  "Run the next explicit request if idle."
  (when (and (not harness-job) harness-queue)
    (setq harness-job (pop harness-queue)
          harness--phase nil)
    (setf (harness-turn-start harness-job) (float-time))
    (setq harness-stop-function #'harness-stop)
    (harness-event (harness-turn-what harness-job))
    (harness--stage (if harness-session "Working" "Connecting"))
    (let ((doc (current-buffer)) last-text last-event)
      (setq harness--clock
            (run-with-timer
             0.25 0.25
             (lambda ()
               (when (buffer-live-p doc)
                 (with-current-buffer doc
                   (when harness-job
                     (force-mode-line-update t)
                     (unless (and (not harness--chunks) (eq last-text harness-text)
                                  (eq last-event harness-activity))
                       (setq last-text harness-text
                             last-event harness-activity)
                       (run-hooks 'harness-progress-hook)))))))))
    (condition-case err
        (progn
          (unless harness-session
            (setq harness-session (harness--open)))
          (setf (harness-acp-session-place harness-session)
                (harness-turn-place harness-job))
          (harness-acp-prompt harness-session
                                    (harness-turn-prompt harness-job)))
      (error (harness--finish nil (error-message-string err)))))
  (harness--changed))

(defvar harness-progress-hook nil
  "Run while a request is active to refresh transient information.")

(defun harness--clear ()
  "Stop the progress timer and release transient request state."
  (when harness--clock (cancel-timer harness--clock))
  (setq harness-stop-function nil
        harness--clock nil harness-job nil
        harness--chunks nil harness-text "" harness--calls nil harness--phase nil))

(defun harness--finish (ok &optional reason)
  "Complete the current request with OK status or failure REASON."
  (when-let* ((job harness-job))
    (harness--join)
    (let ((doc (current-buffer)) (owner harness-owner)
          (answer (string-trim harness-text))
          (what (harness-turn-what job)))
      (harness--clear)
      (when-let* ((session harness-session)
                  (id (harness-acp-session-id session))
                  (save (harness-module-save harness-owner)))
        (funcall save id))
      (cond
       ((not ok)
        (let ((waiting (length harness-queue)))
          (setq harness-queue nil)
          (harness-reset)
          (harness-tell "Failed · %s · %s%s" what reason
                              (if (> waiting 0) (format " · %d dropped" waiting) ""))))
       ((string-empty-p answer) (harness-tell "No reply · %s" what))
       (t
        (condition-case err
            (save-current-buffer (funcall (harness-turn-done job) answer))
          (error
           (setq ok nil)
           (when (eq doc (current-buffer))
             (harness-tell "Failed · %s" (error-message-string err)))))))
      (when (and (eq doc (current-buffer)) (eq owner harness-owner)
                 (not harness-job))
        (harness-publish
         (if (and ok (not (string-empty-p answer))) 'done 'failed)
         (or harness-report what) (harness-module-name owner))
        (harness--next)))))

(defun harness-status ()
  "Describe the current request, elapsed time and queue."
  (when-let* ((job harness-job))
    (format "%s · %ds%s · %s"
            harness--phase
            (- (float-time) (harness-turn-start job))
            (if harness-queue (format " · %d queued" (length harness-queue)) "")
            (harness-turn-what job))))

(defun harness-tell (format &rest args)
  "Report FORMAT with ARGS as the last outcome."
  (let ((text (apply #'format format args)))
    (harness-event text)
    (setq harness-report (concat (format-time-string "%H:%M  ") text))))

(defun harness-reset ()
  "Invalidate this session before cancellation, including during startup."
  (let ((session harness-session)
        (busy harness-job))
    (setq harness-session nil harness-queue nil)
    (harness--clear)
    (when session
      (when busy (harness-acp-cancel session))
      (harness-acp-close session))))

(defun harness-stop ()
  "Cancel this buffer's active request and discard queued requests."
  (interactive)
  (when harness-job
    (let ((count (length harness-queue)))
      (harness-reset)
      (harness-tell "Stopped · %d queued requests discarded" count)
      (harness-publish 'stopped harness-report)
      (harness-read)
      (harness--changed))))

;;;###autoload
(defun harness-undo ()
  "Undo the latest journaled buffer action in the running Emacs."
  (interactive)
  (unless (eq (caar harness-journal) 'run)
    (user-error "No live buffer action at the top of the journal"))
  (harness-live-undo (car harness-journal))
  (pop harness-journal))

(defun harness-shutdown (module)
  "Release bound buffers before stopping the shared process of MODULE."
  (cl-check-type module harness-module)
  (dolist (buf (buffer-list))
    (when (and (buffer-live-p buf) (eq module (buffer-local-value 'harness-owner buf)))
      (with-current-buffer buf (harness-unbind))))
  (when-let* ((agent (harness-module-agent module)))
    (harness-acp-shutdown agent)
    (setf (harness-module-agent module) nil)))

(defun harness-process (command callback)
  "Run argv COMMAND asynchronously in the local working directory.
Deliver (STATUS TEXT) to CALLBACK on exit, including diagnostics.
Return a cancel closure which also suppresses late delivery.  This is
for finite text results.  Never pass untrusted agent-generated argv."
  (when (file-remote-p default-directory)
    (user-error "A local working directory is required"))
  (let ((output (generate-new-buffer " *Harness task*")) cancelled proc)
    (condition-case err
        (setq proc
              (make-process
               :name "harness-task" :command command :connection-type 'pipe
               :buffer output :noquery t :coding 'utf-8-unix
               :sentinel
               (lambda (process _event)
                 (when (and (memq (process-status process) '(exit signal))
                            (buffer-live-p output))
                   (let ((text (with-current-buffer output (buffer-string))))
                     (kill-buffer output)
                     (unless cancelled
                       (funcall callback (process-exit-status process) text)))))))
      (error (kill-buffer output) (signal (car err) (cdr err))))
    (lambda ()
      (setq cancelled t)
      (when (process-live-p proc) (delete-process proc))
      (when (buffer-live-p output) (kill-buffer output)))))

(defun harness-once (module directory prompt callback)
  "Ask MODULE in a fresh session in DIRECTORY with no editor tools.
Send PROMPT and call CALLBACK with (ANSWER FAILURE) exactly once.
Return a cancel function, or nil if the turn finished synchronously.
The agent command controls its own persistence and native tools."
  (let ((agent (harness-agent module)) session answer finished)
    (cl-labels
        ((finish (failure)
           (unless finished
             (setq finished t)
             (when session (harness-acp-close session))
             (funcall callback (unless failure (apply #'concat (nreverse answer))) failure))))
      (condition-case err
          (progn
            (setq session
                  (harness-acp-open
                   agent directory
                   :on-text (lambda (delta) (push delta answer))
                   :on-done (lambda (stop) (finish (unless (equal stop "end_turn") stop)))
                   :on-fail (lambda (reason _code) (finish reason))
                   :on-exit (lambda () (finish (or (harness-acp-stderr agent 3)
                                                   "Agent exited")))))
            (harness-acp-prompt session prompt))
        (error (finish (error-message-string err))))
      (unless finished
        (lambda ()
          (unless finished
            (harness-acp-cancel session)
            (finish "cancelled")))))))

(defvar harness-chat--session)

;;;###autoload
(defun harness-describe ()
  "Show this buffer's agent connection, available editor tools and activity."
  (interactive)
  (let* ((session (or harness-session (bound-and-true-p harness-chat--session)))
         (agent (and session (harness-acp-session-agent session)))
         (tools (and session (plist-get (harness-acp-session-handlers session) :tools)))
         (owner (if harness-owner (harness-module-name harness-owner)
                  (buffer-name)))
         (status (harness-status))
         (events harness-activity))
    (with-help-window "*Emacs Harness*"
      (princ (format "%s  ·  %s\n" owner
                     (or status (if (harness-acp-live-p agent) "Connected" "Offline"))))
      (when session
        (princ (format "Directory  %s\nSession    %s\n"
                       (harness-acp-session-directory session)
                       (or (harness-acp-session-id session) "Opening")))
        (princ (format "Editor tools  %s\n"
                       (if tools (mapconcat (lambda (tool) (plist-get tool :name)) tools ", ")
                         "None")))
        (princ (format "\nAgent capabilities\n%S\nExtensions\n%S\n"
                       (harness-acp-agent-capabilities agent)
                       (harness-acp-agent-extensions agent))))
      (when events (princ (concat "\nRecent activity\n" (string-join events "\n")))))))

;;;###autoload
(defun harness (&optional whole)
  "Open project chat with the current selection, or attach file with WHOLE."
  (interactive "P")
  (harness-ask whole))

(autoload 'harness-chat-open "harness-chat")
(autoload 'harness-sessions "harness-sessions" nil t)

(let ((demo (expand-file-name "examples/harness-ui-demo" harness-directory)))
  (when (file-readable-p (concat demo ".el"))
    (autoload 'harness-ui-demo demo nil t)))
(autoload 'harness-ui-inspect "harness-ui" nil t)

(provide 'harness)
;;; harness.el ends here
