;;; emacs-harness.el --- ACP and live editor tools for Emacs modules -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; URL: https://github.com/bes-dev/emacs-harness.el
;; Keywords: tools, processes
;; Version: 0.2.0
;; Package-Requires: ((emacs "28.1"))
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Configure one module per buffer and submit explicit requests.  Each
;; module owns a warm agent, each buffer its own ordered stream of turns.
;; Tools are opt-in.  For a full interactive client see emacs-harness-chat.

;;; Code:

(require 'emacs-harness-acp)
(autoload 'emacs-harness-tool "emacs-harness-tools")
(autoload 'emacs-harness-select-tools "emacs-harness-tools")
(autoload 'emacs-harness-live-place "emacs-harness-live")
(autoload 'emacs-harness-live-undo "emacs-harness-live")
(defvar emacs-harness-journal nil)
(require 'emacs-harness-events)
(require 'emacs-harness-jobs)
(autoload 'emacs-harness-project-task "emacs-harness-chat" nil t)
(autoload 'emacs-harness-ask "emacs-harness-chat" nil t)

(defconst emacs-harness-directory
  (file-name-directory (or load-file-name (locate-library "emacs-harness")))
  "Location of this installation, including the optional modules directory.")

;;;###autoload
(defun emacs-harness-use (module)
  "Load one bundled MODULE on demand without enabling its global modes.
Choose workbench, coauthor, wiki or ade.  Third-party packages can
require the core directly."
  (interactive
   (list (intern (completing-read "Module: " '("ade" "coauthor" "workbench" "wiki") nil t))))
  (let* ((legacy (eq module 'genie))
         (module (if legacy 'workbench module))
         (feature (pcase module
                    ('ade 'emacs-ade)
                    ('coauthor
                     (when (version< emacs-version "30.1")
                       (user-error "Coauthor needs Emacs 30.1 or later"))
                     'coauthor)
                    ('wiki
                     (when (version< emacs-version "30.1")
                       (user-error "Wiki needs Emacs 30.1 or later"))
                     'harness-wiki)
                    ('workbench 'workbench)
                    (_ (user-error "Unknown module: %s" module))))
         (dir (expand-file-name (concat "modules/" (symbol-name module))
                                emacs-harness-directory))
         (source (expand-file-name (concat (symbol-name feature) ".el") dir)))
    (unless (file-readable-p source)
      (user-error "Module %s missing from %s" module emacs-harness-directory))
    (when-let* (((featurep feature))
                (loaded (symbol-file feature 'provide))
                ((not (file-equal-p (file-name-directory loaded) dir))))
      (user-error "Another copy of %s is already loaded.  Restart before switching" module))
    (add-to-list 'load-path dir)
    (if legacy (require 'genie) (require feature))))

(cl-defstruct (emacs-harness-module (:constructor emacs-harness-module))
  "A reusable owner of a process, independent of other modules.
COMMAND is argv or a function returning argv.  OPTIONS runs in the
calling buffer and returns ACP options.  SAVE receives a session ID.
CHANGED refreshes the module view when a request starts or ends."
  name command options save changed agent)

(defvar-local emacs-harness-owner nil "Module using this buffer.")

(defvar-local emacs-harness-session nil "The current document session.")
(defvar-local emacs-harness-queue nil "Explicit requests waiting in order.")
(defvar-local emacs-harness-job nil "The current request.")
(defvar-local emacs-harness--chunks nil "Text waiting for the next preview.")
(defvar-local emacs-harness-text "" "Answer received so far.")
(defvar-local emacs-harness--phase nil "Current stage of the active request.")
(defvar-local emacs-harness--clock nil "Progress timer for this buffer.")
(defvar-local emacs-harness--calls nil "Names of active tool calls by ID.")
(defvar-local emacs-harness-activity nil "Recent activity, newest first.")
(defvar-local emacs-harness-report nil "Last outcome reported by the module.")

(defun emacs-harness-bind (module)
  "Attach MODULE lazily to this buffer without starting an agent."
  (when (and emacs-harness-owner (not (eq module emacs-harness-owner)))
    (user-error "Already attached to %s" (emacs-harness-module-name emacs-harness-owner)))
  (setq emacs-harness-owner module)
  (add-hook 'emacs-harness-progress-hook #'emacs-harness--join -90 t)
  (add-hook 'kill-buffer-hook #'emacs-harness-reset nil t)
  (add-hook 'change-major-mode-hook #'emacs-harness-reset nil t))

(defun emacs-harness-unbind ()
  "Stop work and detach the current buffer from its module."
  (emacs-harness-reset)
  (remove-hook 'emacs-harness-progress-hook #'emacs-harness--join t)
  (remove-hook 'kill-buffer-hook #'emacs-harness-reset t)
  (remove-hook 'change-major-mode-hook #'emacs-harness-reset t)
  (emacs-harness-forget)
  (setq emacs-harness-owner nil emacs-harness-activity nil emacs-harness-report nil))

(defun emacs-harness--changed ()
  "Publish a change to the current module."
  (when-let* ((emacs-harness-owner)
              (fn (emacs-harness-module-changed emacs-harness-owner)))
    (funcall fn)))

(defun emacs-harness-agent (module)
  "Return the agent owned by MODULE, creating its lazy handle once."
  (or (emacs-harness-module-agent module)
      (let ((command (emacs-harness-module-command module)))
        (setf (emacs-harness-module-agent module)
              (emacs-harness-acp-agent
               (if (functionp command) (funcall command) command))))))

(cl-defstruct (emacs-harness-turn (:constructor emacs-harness--make-turn))
  prompt done what context start place)

(defun emacs-harness-event (text)
  "Record TEXT without logging the document or tool arguments."
  (push (concat (format-time-string "%H:%M:%S  ") text) emacs-harness-activity)
  (when (nthcdr 30 emacs-harness-activity)
    (setcdr (nthcdr 29 emacs-harness-activity) nil))
  (force-mode-line-update t))

(defun emacs-harness--stage (stage)
  "Display STAGE for the active turn."
  (unless (equal stage emacs-harness--phase)
    (setq emacs-harness--phase stage)
    (when emacs-harness-job
      (emacs-harness-publish
       'working (concat stage " · " (emacs-harness-turn-what emacs-harness-job))))
    (emacs-harness-event stage)))

(defun emacs-harness--tool (update)
  "Track a tool from its ACP UPDATE."
  (let* ((id (plist-get update :toolCallId))
         (status (plist-get update :status))
         (name (or (plist-get update :name)
                   (cdr (assoc id emacs-harness--calls))
                   (plist-get update :title) (plist-get update :kind) "tool"))
         (label (string-remove-prefix (concat "mcp__" (emacs-harness-module-name emacs-harness-owner) "__") name)))
    (setq emacs-harness--calls (assoc-delete-all id emacs-harness--calls))
    (if (member status '("completed" "failed" "cancelled"))
        (emacs-harness-event (concat label " · " status))
      (push (cons id label) emacs-harness--calls))
    (emacs-harness--stage (or (cdar emacs-harness--calls) "Working"))))

(defun emacs-harness--open ()
  "Open an asynchronous session bound to this buffer."
  (let ((doc (current-buffer)) session)
    (cl-flet ((guard (fn)
                (lambda (&rest args)
                  (when (buffer-live-p doc)
                    (with-current-buffer doc
                      (when (and (eq session emacs-harness-session)
                                 emacs-harness-job)
                        (apply fn args)))))))
      (setq session
            (apply #'emacs-harness-acp-open
                   (emacs-harness-agent emacs-harness-owner)
                   default-directory
                   :server-name (emacs-harness-module-name emacs-harness-owner)
                   :replay 'skip
                   :on-tool-update (guard #'emacs-harness--tool)
                   :on-notice (guard (lambda (_severity title) (emacs-harness--stage title)))
                   :on-compaction (guard (lambda (status)
                                           (emacs-harness--stage
                                            (if (equal status "in_progress")
                                                "Summarizing" "Working"))))
                   :on-stage (guard #'emacs-harness--stage)
                   :on-tool (guard #'emacs-harness--tool)
                   :on-text (guard (lambda (chunk)
                                     (emacs-harness--stage "Writing")
                                     (push chunk emacs-harness--chunks)))
                   :on-done (guard (lambda (reason)
                                     (emacs-harness--finish
                                      (equal reason "end_turn") reason)))
                   :on-fail (guard (lambda (why _code) (emacs-harness--finish nil why)))
                   :on-exit (guard
                             (lambda ()
                               (emacs-harness--finish
                                nil (emacs-harness-acp-exit-reason
                                     (emacs-harness-acp-session-agent session)))))
                   (when-let* ((options (emacs-harness-module-options emacs-harness-owner)))
                     (funcall options)))))))

(defun emacs-harness-context (&optional key)
  "Return the active turn's module data, or its plist value at KEY."
  (when emacs-harness-job
    (let ((data (emacs-harness-turn-context emacs-harness-job)))
      (if key (plist-get data key) data))))

(defun emacs-harness-submit (prompt done what &optional context)
  "Queue PROMPT labelled WHAT with module CONTEXT and call DONE on success."
  (unless emacs-harness-owner (user-error "Bind a module before submitting"))
  (let ((turn (emacs-harness--make-turn :prompt prompt :done done
                                        :what what :context context :place (emacs-harness-live-place))))
    (setq emacs-harness-queue (nconc emacs-harness-queue (list turn)))
    (emacs-harness-event (concat "Queued · " what))
    (emacs-harness--next)))

(defun emacs-harness--join ()
  "Join accumulated deltas only when the view or the final answer needs them."
  (when emacs-harness--chunks
    (setq emacs-harness-text
          (apply #'concat emacs-harness-text (nreverse emacs-harness--chunks))
          emacs-harness--chunks nil)))

(defun emacs-harness--next ()
  "Run the next explicit request if idle."
  (when (and (not emacs-harness-job) emacs-harness-queue)
    (setq emacs-harness-job (pop emacs-harness-queue)
          emacs-harness--phase nil)
    (setf (emacs-harness-turn-start emacs-harness-job) (float-time))
    (setq emacs-harness-stop-function #'emacs-harness-stop)
    (emacs-harness-event (emacs-harness-turn-what emacs-harness-job))
    (emacs-harness--stage (if emacs-harness-session "Working" "Connecting"))
    (let ((doc (current-buffer)) last-text last-event)
      (setq emacs-harness--clock
            (run-with-timer
             0.25 0.25
             (lambda ()
               (when (buffer-live-p doc)
                 (with-current-buffer doc
                   (when emacs-harness-job
                     (force-mode-line-update t)
                     (unless (and (not emacs-harness--chunks) (eq last-text emacs-harness-text)
                                  (eq last-event emacs-harness-activity))
                       (setq last-text emacs-harness-text
                             last-event emacs-harness-activity)
                       (run-hooks 'emacs-harness-progress-hook)))))))))
    (condition-case err
        (progn
          (unless emacs-harness-session
            (setq emacs-harness-session (emacs-harness--open)))
          (setf (emacs-harness-acp-session-place emacs-harness-session)
                (emacs-harness-turn-place emacs-harness-job))
          (emacs-harness-acp-prompt emacs-harness-session
                                    (emacs-harness-turn-prompt emacs-harness-job)))
      (error (emacs-harness--finish nil (error-message-string err)))))
  (emacs-harness--changed))

(defvar emacs-harness-progress-hook nil
  "Run while a request is active to refresh transient information.")

(defun emacs-harness--clear ()
  "Stop the progress timer and release transient request state."
  (when emacs-harness--clock (cancel-timer emacs-harness--clock))
  (setq emacs-harness-stop-function nil
        emacs-harness--clock nil emacs-harness-job nil
        emacs-harness--chunks nil emacs-harness-text "" emacs-harness--calls nil emacs-harness--phase nil))

(defun emacs-harness--finish (ok &optional reason)
  "Complete the current request with OK status or failure REASON."
  (when-let* ((job emacs-harness-job))
    (emacs-harness--join)
    (let ((doc (current-buffer)) (owner emacs-harness-owner)
          (answer (string-trim emacs-harness-text))
          (what (emacs-harness-turn-what job)))
      (emacs-harness--clear)
      (when-let* ((session emacs-harness-session)
                  (id (emacs-harness-acp-session-id session))
                  (save (emacs-harness-module-save emacs-harness-owner)))
        (funcall save id))
      (cond
       ((not ok)
        (let ((waiting (length emacs-harness-queue)))
          (setq emacs-harness-queue nil)
          (emacs-harness-reset)
          (emacs-harness-tell "Failed · %s · %s%s" what reason
                              (if (> waiting 0) (format " · %d dropped" waiting) ""))))
       ((string-empty-p answer) (emacs-harness-tell "No reply · %s" what))
       (t
        (condition-case err
            (save-current-buffer (funcall (emacs-harness-turn-done job) answer))
          (error
           (setq ok nil)
           (when (eq doc (current-buffer))
             (emacs-harness-tell "Failed · %s" (error-message-string err)))))))
      (when (and (eq doc (current-buffer)) (eq owner emacs-harness-owner)
                 (not emacs-harness-job))
        (emacs-harness-publish
         (if (and ok (not (string-empty-p answer))) 'done 'failed)
         (or emacs-harness-report what) (emacs-harness-module-name owner))
        (emacs-harness--next)))))

(defun emacs-harness-status ()
  "Describe the current request, elapsed time and queue."
  (when-let* ((job emacs-harness-job))
    (format "%s · %ds%s · %s"
            emacs-harness--phase
            (- (float-time) (emacs-harness-turn-start job))
            (if emacs-harness-queue (format " · %d queued" (length emacs-harness-queue)) "")
            (emacs-harness-turn-what job))))

(defun emacs-harness-tell (format &rest args)
  "Report FORMAT with ARGS as the last outcome."
  (let ((text (apply #'format format args)))
    (emacs-harness-event text)
    (setq emacs-harness-report (concat (format-time-string "%H:%M  ") text))))

(defun emacs-harness-reset ()
  "Invalidate this session before cancellation, including during startup."
  (let ((session emacs-harness-session)
        (busy emacs-harness-job))
    (setq emacs-harness-session nil emacs-harness-queue nil)
    (emacs-harness--clear)
    (when session
      (when busy (emacs-harness-acp-cancel session))
      (emacs-harness-acp-close session))))

(defun emacs-harness-stop ()
  "Cancel this buffer's active request and discard queued requests."
  (interactive)
  (when emacs-harness-job
    (let ((count (length emacs-harness-queue)))
      (emacs-harness-reset)
      (emacs-harness-tell "Stopped · %d queued requests discarded" count)
      (emacs-harness-publish 'stopped emacs-harness-report)
      (emacs-harness-read)
      (emacs-harness--changed))))

;;;###autoload
(defun emacs-harness-undo ()
  "Undo the latest journaled buffer action in the running Emacs."
  (interactive)
  (unless (eq (caar emacs-harness-journal) 'cast)
    (user-error "No live buffer action at the top of the journal"))
  (emacs-harness-live-undo (car emacs-harness-journal))
  (pop emacs-harness-journal))

(defun emacs-harness-shutdown (module)
  "Release bound buffers before stopping the shared process of MODULE."
  (cl-check-type module emacs-harness-module)
  (dolist (buf (buffer-list))
    (when (and (buffer-live-p buf) (eq module (buffer-local-value 'emacs-harness-owner buf)))
      (with-current-buffer buf (emacs-harness-unbind))))
  (when-let* ((agent (emacs-harness-module-agent module)))
    (emacs-harness-acp-shutdown agent)
    (setf (emacs-harness-module-agent module) nil)))

(defun emacs-harness-process (command callback)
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

(defun emacs-harness-once (module directory prompt callback)
  "Ask MODULE in a fresh session in DIRECTORY with no editor tools.
Send PROMPT and call CALLBACK with (ANSWER FAILURE) exactly once.
Return a cancel function, or nil if the turn finished synchronously.
The agent command controls its own persistence and native tools."
  (let ((agent (emacs-harness-agent module)) session answer finished)
    (cl-labels
        ((finish (failure)
           (unless finished
             (setq finished t)
             (when session (emacs-harness-acp-close session))
             (funcall callback (unless failure (apply #'concat (nreverse answer))) failure))))
      (condition-case err
          (progn
            (setq session
                  (emacs-harness-acp-open
                   agent directory
                   :on-text (lambda (delta) (push delta answer))
                   :on-done (lambda (stop) (finish (unless (equal stop "end_turn") stop)))
                   :on-fail (lambda (reason _code) (finish reason))
                   :on-exit (lambda () (finish (or (emacs-harness-acp-stderr agent 3)
                                                   "Agent exited")))))
            (emacs-harness-acp-prompt session prompt))
        (error (finish (error-message-string err))))
      (unless finished
        (lambda ()
          (unless finished
            (emacs-harness-acp-cancel session)
            (finish "cancelled")))))))

(defvar emacs-harness-chat--session)

;;;###autoload
(defun emacs-harness-describe ()
  "Show this buffer's agent connection, available editor tools and activity."
  (interactive)
  (let* ((session (or emacs-harness-session (bound-and-true-p emacs-harness-chat--session)))
         (agent (and session (emacs-harness-acp-session-agent session)))
         (tools (and session (plist-get (emacs-harness-acp-session-handlers session) :tools)))
         (owner (if emacs-harness-owner (emacs-harness-module-name emacs-harness-owner)
                  (buffer-name)))
         (status (emacs-harness-status))
         (events emacs-harness-activity))
    (with-help-window "*Emacs Harness*"
      (princ (format "%s  ·  %s\n" owner
                     (or status (if (emacs-harness-acp-live-p agent) "Connected" "Offline"))))
      (when session
        (princ (format "Directory  %s\nSession    %s\n"
                       (emacs-harness-acp-session-directory session)
                       (or (emacs-harness-acp-session-id session) "Opening")))
        (princ (format "Editor tools  %s\n"
                       (if tools (mapconcat (lambda (tool) (plist-get tool :name)) tools ", ")
                         "None")))
        (princ (format "\nAgent capabilities\n%S\nExtensions\n%S\n"
                       (emacs-harness-acp-agent-capabilities agent)
                       (emacs-harness-acp-agent-extensions agent))))
      (when events (princ (concat "\nRecent activity\n" (string-join events "\n")))))))

;;;###autoload
(defun emacs-harness (&optional whole)
  "Open project chat with the current selection, or attach file with WHOLE."
  (interactive "P")
  (emacs-harness-ask whole))

(autoload 'emacs-harness-chat-open "emacs-harness-chat")
(autoload 'emacs-harness-sessions "emacs-harness-sessions" nil t)

(when (file-readable-p (expand-file-name "examples/emacs-harness-ui-demo.el" emacs-harness-directory))
  (autoload 'emacs-harness-ui-demo "examples/emacs-harness-ui-demo" nil t))
(autoload 'emacs-harness-ui-inspect "emacs-harness-ui" nil t)

(provide 'emacs-harness)
;;; emacs-harness.el ends here
