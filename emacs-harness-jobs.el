;;; emacs-harness-jobs.el --- Isolated finite Lisp jobs and atomic files -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; One clean batch Emacs per job.  Allow only trusted installed entry
;; points.  The wire carries ordinary Lisp data, never code to evaluate.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defvar emacs-harness-jobs--writes (make-hash-table :test #'equal)
  "One active and at most one newer snapshot per destination.")

(defun emacs-harness-jobs--print (value)
  "Serialize plain VALUE as a single line."
  (let ((print-length nil) (print-level nil) (print-escape-newlines t)
        (print-escape-control-characters t) (print-circle nil))
    (prin1-to-string value)))

(defun emacs-harness-jobs--main ()
  "Run a trusted worker entry point inside a disposable batch editor."
  (let ((coding-system-for-read 'utf-8-unix)
        (coding-system-for-write 'utf-8-unix))
    (princ
     (condition-case err
         (pcase-let* ((`(,fn ,data) (read (read-string "")))
                      (standard-output #'ignore)
                      (result (funcall fn data)))
           (emacs-harness-jobs--print (list :ok result)))
       (error (emacs-harness-jobs--print (list :error (error-message-string err))))))))

(defun emacs-harness-job (library function data callback)
  "Run FUNCTION from trusted LIBRARY on DATA in a new batch Emacs.
Pass CALLBACK the result and nil, or nil and a failure string.  Use
only plain data.  This isolates computation from redisplay, not from
the user's operating system.  Return a cancellation function for reads.
Do not cancel processes that are already mutating persistent state."
  (let* ((lib (or (locate-library library) (error "Missing library %s" library)))
         (core (locate-library "emacs-harness-jobs"))
         (default-directory (file-name-as-directory temporary-file-directory))
         (args (list (expand-file-name invocation-name invocation-directory)
                     "-Q" "--batch" "-L" (file-name-directory core)
                     "-L" (file-name-directory lib)
                     "-l" core "-l" lib "-f" "emacs-harness-jobs--main"))
         (payload (concat (emacs-harness-jobs--print (list function data)) "\n"))
         (output (generate-new-buffer " *Harness result*"))
         (errors (generate-new-buffer " *Harness errors*"))
         (start 0) timer proc finished)
    (cl-labels
        ((finish (value reason)
           (unless finished
             (setq finished t)
             (when timer (cancel-timer timer))
             (dolist (buf (list output errors))
               (when (buffer-live-p buf) (kill-buffer buf)))
             (when callback (funcall callback value reason))))
         (send-part ()
           (when (and (not finished) (process-live-p proc))
             (condition-case err
                 (let ((end (min (+ start 32768) (length payload))))
                   (process-send-string proc (substring payload start end))
                   (setq start end)
                   (if (= end (length payload))
                       (progn (setq payload nil) (process-send-eof proc))
                     (setq timer (run-at-time 0.001 nil #'send-part))))
               (error (finish nil (error-message-string err))))))
         (receive (child event)
           (when (and (not finished) (memq (process-status child) '(exit signal)))
             (let ((answer (and (zerop (process-exit-status child))
                                (with-current-buffer output
                                  (goto-char (point-min))
                                  (ignore-errors (read (current-buffer)))))))
               (pcase answer
                 (`(:ok ,value) (finish value nil))
                 (`(:error ,why) (finish nil why))
                 (_ (finish nil (with-current-buffer errors
                                  (if (zerop (buffer-size)) (string-trim event)
                                    (string-trim (buffer-string)))))))))))
      (condition-case err
          (progn
            (setq proc (make-process :name "harness-job" :command args
                                     :connection-type 'pipe :coding 'utf-8-unix
                                     :buffer output :stderr errors :noquery t
                                     :sentinel #'receive))
            (send-part))
        (error (finish nil (error-message-string err))))
      (lambda ()
        (unless finished
          (setq callback nil)
          (when (process-live-p proc) (delete-process proc))
          (finish nil nil))))))

(defun emacs-harness-jobs--write (request)
  "Replace the file in REQUEST atomically from a private temporary file."
  (pcase-let* ((`(,file ,data) request)
               (dir (file-name-directory file)))
    (make-directory dir t)
    (let ((tmp (make-temp-file (expand-file-name ".harness-" dir)))
          (coding-system-for-write 'utf-8-unix))
      (unwind-protect
          (progn
            (with-temp-file tmp (insert (emacs-harness-jobs--print data) "\n"))
            (rename-file tmp file t)
            (setq tmp nil)
            t)
        (when tmp (delete-file tmp))))))

(defun emacs-harness-jobs--read (file)
  "Read one data object from FILE, or nil for a missing file."
  (when (file-exists-p file)
    (with-temp-buffer
      (insert-file-contents file)
      (read (current-buffer)))))

(defun emacs-harness-jobs--start-write (file)
  "Write the most recent snapshot of FILE."
  (let ((entry (gethash file emacs-harness-jobs--writes)))
    (emacs-harness-job
     "emacs-harness-jobs" 'emacs-harness-jobs--write (list file (car entry))
     (lambda (ok why)
       (if (not (eq entry (gethash file emacs-harness-jobs--writes)))
           (emacs-harness-jobs--start-write file)
         (remhash file emacs-harness-jobs--writes)
         (dolist (cb (reverse (cdr entry)))
           (with-demoted-errors "Save callback: %S" (funcall cb ok why)))
         (when why (message "Cannot save %s: %s" file why)))))))

(defun emacs-harness-store-write (file data &optional callback)
  "Queue immutable DATA for local FILE; notify CALLBACK after the last write.
Intermediate versions can be superseded.  CALLBACK takes (OK ERROR)."
  (setq file (expand-file-name file))
  (when (file-remote-p file) (user-error "A local store is required"))
  (let* ((last (gethash file emacs-harness-jobs--writes))
         (callbacks (cdr last)))
    (when callback (push callback callbacks))
    (puthash file (cons data callbacks) emacs-harness-jobs--writes)
    (unless last (emacs-harness-jobs--start-write file))))

(defun emacs-harness-store-pending-p (file)
  "Return non-nil while FILE has a local write in flight."
  (gethash (expand-file-name file) emacs-harness-jobs--writes))

(defun emacs-harness-store-read (file callback)
  "Read local FILE asynchronously, including a pending write, via CALLBACK."
  (setq file (expand-file-name file))
  (when (file-remote-p file) (user-error "A local store is required"))
  (if-let* ((entry (gethash file emacs-harness-jobs--writes)))
      (funcall callback (car entry) nil)
    (emacs-harness-job "emacs-harness-jobs" 'emacs-harness-jobs--read file callback)))

(defun emacs-harness-store-flush ()
  "Wait for durable snapshots on shutdown, with a bounded deadline."
  (let ((until (+ (float-time) 5)))
    (while (and (> (hash-table-count emacs-harness-jobs--writes) 0)
                (< (float-time) until))
      (accept-process-output nil 0.02))
    (when (> (hash-table-count emacs-harness-jobs--writes) 0)
      (message "Harness still has pending saves"))))

(add-hook 'kill-emacs-hook #'emacs-harness-store-flush)

(provide 'emacs-harness-jobs)
;;; emacs-harness-jobs.el ends here
