;;; genie-lamp.el --- The wishes this Emacs was granted -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov

;; Author: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Maintainer: Sergei Belousov <3617413+bes-dev@users.noreply.github.com>
;; Version: 0.20.0
;; Keywords: convenience, tools
;; URL: https://github.com/bes-dev/emacs-harness.el/tree/main/modules/genie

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

;; `genie-lamp' lists the wishes this Emacs is made of, as `list-packages'
;; lists its packages: what was asked, whether it is on, and — one key
;; away — exactly what it changed.
;;
;;   RET  the wish's file          t  switch it off, or back on
;;   e    what it has changed      d  forget it for good
;;   w    make a new wish          g  read the list again
;;
;; Switching a wish off takes back every change it made, now, and keeps
;; it off in later sessions.  Like everything else genie does to the
;; configuration it is one commit, and `genie-undo' takes it back.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'genie-wish)
(require 'genie-pipeline)

(declare-function genie "genie" (wish))

(defvar genie-lamp-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'genie-lamp-visit)
    (define-key map "n" #'next-line)
    (define-key map "p" #'previous-line)
    (define-key map "?" #'emacs-harness-ui-choose)
    (define-key map (kbd "C-c ?") #'emacs-harness-ui-choose)
    (define-key map "t" #'genie-lamp-toggle)
    (define-key map "e" #'genie-lamp-effects)
    (define-key map "d" #'genie-lamp-forget)
    (define-key map "w" #'genie)
    map)
  "Keymap for `genie-lamp-mode'.")

(define-key genie-lamp-mode-map (kbd "SPC") #'genie-lamp-effects)
(define-key genie-lamp-mode-map "N" #'genie)
(emacs-harness-ui-list-keys genie-lamp-mode-map #'emacs-harness-ui-next-row #'emacs-harness-ui-previous-row)

(define-derived-mode genie-lamp-mode tabulated-list-mode "genie-lamp"
  "The wishes this Emacs was granted.
\\<genie-lamp-mode-map>\\[genie-lamp-toggle] switches the wish at point off \
or back on, \\[genie-lamp-effects] shows what it changed,
\\[genie-lamp-visit] opens its file, \\[genie-lamp-forget] forgets it for \
good, \\[genie] makes a new one."
  (setq-local mode-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose)
                 ("RET" "visit" genie-lamp-visit) ("t" "toggle" genie-lamp-toggle)
                 ("e" "effects" genie-lamp-effects) ("N" "new" genie) ("q" "back" quit-window)))
              emacs-harness-ui-sections
              '(("Wishes" genie genie-lamp-visit genie-lamp-toggle genie-lamp-effects genie-lamp-forget))
              emacs-harness-ui-target #'tabulated-list-get-id
              emacs-harness-ui-actions
              (lambda ()
                (append (when (tabulated-list-get-id)
                          '(("Visit wish" . genie-lamp-visit)
                            ("Toggle" . genie-lamp-toggle)
                            ("Effects" . genie-lamp-effects)
                            ("Forget" . genie-lamp-forget)))
                        '(("New wish" . genie) ("Refresh" . revert-buffer)
                          ("Close" . quit-window)))))
  (setq tabulated-list-format [("" 1 nil) ("Wish" 24 t) ("What was asked" 0 nil)]
        tabulated-list-padding 2)
  (add-hook 'tabulated-list-revert-hook #'genie-lamp--fill nil t)
  (tabulated-list-init-header))

(defvar-local genie-lamp--snapshot nil "Wishes represented by the displayed rows.")

(defun genie-lamp--fill ()
  "Read the wishes into the list."
  (setq genie-lamp--snapshot (genie-wish-list)
        tabulated-list-entries
        (mapcar
         (lambda (wish)
           (list (plist-get wish :name)
                 (vector
                  (pcase (plist-get wish :state)
                    ('on (propertize "●" 'face 'success))
                    ('broken (propertize "✗" 'face 'error))
                    (_ (propertize "○" 'face 'shadow)))
                  (symbol-name (plist-get wish :name))
                  (concat (car (split-string (plist-get wish :doc) "\n"))
                          (if-let* ((why (plist-get wish :error)))
                              (propertize (format "  — %s" why) 'face 'error)
                            "")))))
         genie-lamp--snapshot)))

;;;###autoload
(defun genie-lamp ()
  "List the wishes this Emacs was granted, to look into one or take it back."
  (interactive)
  (with-current-buffer (get-buffer-create "*genie lamp*")
    (genie-lamp-mode)
    (genie-lamp--fill)
    (tabulated-list-print t)
    (pop-to-buffer (current-buffer))
    (unless tabulated-list-entries (message "No wishes yet.  N creates one, ? shows actions"))))

(defun genie-lamp--wish ()
  "Return the wish at point, as `genie-wish-list' gives it now."
  (let ((name (or (tabulated-list-get-id) (user-error "No wish here"))))
    (let* ((key (lambda (wish) (plist-get wish :name)))
           (shown (cl-find name genie-lamp--snapshot :key key))
           (live (cl-find name (genie-wish-list) :key key)))
      (unless (and live (equal shown live))
        (user-error "Wish changed or disappeared.  Press g to refresh"))
      live)))

(defun genie-lamp-visit ()
  "Open the file of the wish at point."
  (interactive)
  (find-file (plist-get (genie-lamp--wish) :file)))

(defun genie-lamp-toggle ()
  "Switch the wish at point off, or back on, and keep it so."
  (interactive)
  (genie--require-idle)
  (let* ((wish (genie-lamp--wish))
         (name (plist-get wish :name))
         (on (not (eq (plist-get wish :state) 'on))))
    (genie-wish-keep name on)
    (genie--commit (format "switch %s %s" name (if on "on" "off"))
                   (list (genie-wish-off-file)))
    (revert-buffer)
    ;; What it is now, not what was asked for: a wish that signals when it
    ;; is switched on is not on.
    (message "🧞 %s"
             (pcase (plist-get (genie-lamp--wish) :state)
               ('on (format "%s is on" name))
               ('broken (format "%s could not be switched on: %s" name
                                (plist-get (genie-lamp--wish) :error)))
               (_ (format "%s is off — what it changed is as it was" name))))))

(defun genie-lamp-effects ()
  "Show what the wish at point has changed in this Emacs."
  (interactive)
  (let ((wish (genie-lamp--wish)))
    (emacs-harness-ui-preview "Wish effects"
     (with-output-to-string
      (princ (format "%s is %s.\n\n%s\n\n"
                     (plist-get wish :name)
                     (pcase (plist-get wish :state)
                       ('broken (format "switched off, because it signalled: %s"
                                        (plist-get wish :error)))
                       (state state))
                     (plist-get wish :doc)))
      (princ (if-let* ((effects (plist-get wish :effects)))
                 (format "What it has in place:\n%s\n"
                         (mapconcat (lambda (effect) (concat "  " effect))
                                    effects "\n"))
               "It has nothing in place.\n"))
      (princ (format "\nIt is written in %s"
                     (abbreviate-file-name (plist-get wish :file))))))))

(defun genie-lamp-forget ()
  "Forget the wish at point for good: switch it off and delete its file."
  (interactive)
  (let* ((wish (genie-lamp--wish))
         (file (plist-get wish :file)))
    (genie--require-idle)
    (unless (and (stringp file) (not (file-remote-p file))
                 (file-in-directory-p file genie-wish-directory)
                 (file-regular-p file) (not (file-symlink-p file)))
      (user-error "Only a managed wish file can be deleted here"))
    (let ((before (file-attributes file)))
      (when (yes-or-no-p (format "Forget %s and delete %s? "
                                 (plist-get wish :name) (abbreviate-file-name file)))
        (genie--require-idle)
        (unless (and (equal wish (genie-lamp--wish))
                     (equal before (file-attributes file))
                     (= 1 (cl-count file (genie-wish-list) :test #'equal
                                    :key (lambda (item) (plist-get item :file))))
                     (not (when-let* ((buf (find-buffer-visiting file))) (buffer-modified-p buf))))
          (user-error "Wish file changed, has unsaved edits or defines several wishes"))
        (delete-file file)
        (genie-wish-forget-file file)
        (genie--commit (format "forget %s" (plist-get wish :name)) (list file))
        (revert-buffer)))))

(provide 'genie-lamp)
;;; genie-lamp.el ends here
