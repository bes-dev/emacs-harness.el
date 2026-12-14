;;; ui-probe.el --- Measure a disposable Emacs instance -*- lexical-binding: t; no-byte-compile: t; -*-
;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;; Invoke from a separate Emacs -Q using the cookbook's probe command.
(require 'emacs-harness-ui)
(require 'emacs-harness-ui-demo "examples/emacs-harness-ui-demo")
(require 'benchmark)

(defun harness-probe--time (action)
  "Measure 50 invocations of ACTION over disposable read-only output."
  (garbage-collect)
  (car (benchmark-run 50 (funcall action))))

(defun harness-probe--bench ()
  "Compare text operations only, without drawing to a display."
  (with-temp-buffer
    (buffer-disable-undo)
    (let ((body (apply #'concat (make-list 4000 "Note about this passage.\n"))))
      (insert "A\n" body)
      (list :characters (buffer-size)
            :rebuild (harness-probe--time
                      (lambda () (erase-buffer) (insert "B\n" body)))
            :patch (harness-probe--time
                    (lambda () (goto-char 1) (delete-char 1) (insert "C")))))))

(defun harness-probe--child ()
  "Test creation of a hidden child and restore the chosen frame."
  (when (display-graphic-p)
    (let ((parent (selected-frame)) child)
      (unwind-protect
          (condition-case err
              (progn
                (setq child
                      (make-frame `((parent-frame . ,parent) (visibility . nil)
                                    (no-accept-focus . t) (minibuffer . nil)
                                    (width . 20) (height . 4))))
                (list :attached (eq (frame-parent child) parent)
                      :same-selection (eq (selected-frame) parent)))
            (error (error-message-string err)))
        (when (and child (frame-live-p child)) (delete-frame child))
        (select-frame parent)))))

(defun harness-probe-start (output finish)
  "Write display observations to absolute OUTPUT and run FINISH."
  (unless (and (file-name-absolute-p output) (not (file-exists-p output)))
    (user-error "Choose a new absolute output path"))
  (let* ((data (emacs-harness-ui-capabilities))
         (meter (emacs-harness-ui-meter 3 5))
         (graphic (get-text-property 0 'display meter))
         (origin (selected-window))
         (before (window-point origin))
         (child (harness-probe--child)))
    (setq data (append data
                       (list :version emacs-version :child child
                             :meter (and graphic (image-size graphic t))
                             :bench (harness-probe--bench))))
    (emacs-harness-ui-demo)
    (emacs-harness-ui-next)
    (emacs-harness-ui-toggle)
    (let ((view (current-buffer))
          (pos (point)))
      (setq data (append data
                         (list :side (window-parameter nil 'window-side)
                               :source-width (window-body-width origin)
                               :panel-width (window-body-width)
                               :header (substring-no-properties
                                        (format-mode-line header-line-format))
                               :actions (substring-no-properties
                                         (format-mode-line mode-line-format)))))
      (emacs-harness-ui-run)
      (run-at-time
       3.6 nil
       (lambda ()
         (with-current-buffer view
           (setq data (append data
                              (list :events emacs-harness-ui--count
                                    :updates emacs-harness-ui--paints
                                    :idle (not (or emacs-harness-ui--run
                                                   emacs-harness-ui--pending))
                                    :stable (= pos (point)))))
           (emacs-harness-ui-quit))
         (setq data (append data
                            (list :returned (and (eq (selected-window) origin)
                                                 (= (window-point origin) before)))))
         (with-temp-file output (prin1 data (current-buffer)))
         (funcall finish))))))

(provide 'harness-ui-probe)
;;; ui-probe.el ends here
