;;; workbench-trail.el --- The steps the agent is taking, along the top -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Version: 0.20.0
;; Keywords: lisp, tools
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

;; The mode line says what the agent is doing this second.  The trail
;; says how it got there: every step of the turn in order, the finished
;; ones ticked, in the tab bar — one line across the top of the frame,
;; and no window of its own.  `workbench-trail-mode' switches it on; a frame
;; with a single tab gives the trail the whole bar.

;;; Code:

(require 'tab-bar)

(defvar workbench-trail--steps nil "The steps of the latest turn, newest first.")
(defvar workbench-trail--over t "Non-nil once the latest step has ended too.")

(defvar workbench-trail--format nil "What `tab-bar-format' was before the trail.")

(defun workbench-trail-step (fresh what)
  "Add WHAT to the trail; with WHAT nil, the step under way has ended.
FRESH non-nil begins a new trail."
  (when fresh (setq workbench-trail--steps nil))
  ;; Thinking is a step only until there is something done to show for it.
  (when (equal (car workbench-trail--steps) "thinking") (pop workbench-trail--steps))
  (when what (push what workbench-trail--steps))
  (setq workbench-trail--over (not what))
  (force-mode-line-update t))

(defun workbench-trail ()
  "Return the trail as an item of `tab-bar-format'.
When it is longer than the frame is wide, its beginning gives way."
  (let* ((now (and (not workbench-trail--over) (car workbench-trail--steps)))
         (line (mapconcat
                (lambda (step)
                  ;; Faces of their own: a theme may paint the bar's text
                  ;; in the colour of the bar.
                  (if (eq step now)
                      (propertize (concat "◦ " step) 'face '(bold default))
                    (concat (propertize "✓ " 'face 'success)
                            (propertize step 'face 'shadow))))
                (reverse workbench-trail--steps) "  ›  "))
         (room (- (frame-width) 5))
         (over (- (string-width line) room)))
    `((workbench-trail menu-item
                   ,(concat " Workbench · " (if (> over 0)
                                      (concat "…" (truncate-string-to-width line (+ room over) (1+ over)))
                                    line))
                   ignore))))

;;;###autoload
(define-minor-mode workbench-trail-mode
  "Show the steps of the agent's turn in the tab bar."
  :global t :group 'workbench
  (if workbench-trail-mode
      (progn (setq workbench-trail--format tab-bar-format
                   tab-bar-format (if (cdr (tab-bar-tabs))
                                      (append tab-bar-format '(workbench-trail))
                                    '(workbench-trail)))
             (tab-bar-mode 1))
    (setq tab-bar-format workbench-trail--format)
    (force-mode-line-update t)))

(provide 'workbench-trail)
;;; workbench-trail.el ends here
