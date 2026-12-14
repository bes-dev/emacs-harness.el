;;; emacs-harness-composer.el --- Migrate old live chats on source reload -*- lexical-binding: t; no-byte-compile: t; -*-
;; SPDX-License-Identifier: MIT

;; Old sessions reload this path before loading the new chat definitions.
;; Use their own release callback once.  Fresh sessions never load this file.
(when (and (featurep 'emacs-harness-composer) (fboundp 'emacs-harness-chat-toggle-input))
  ;; Restoring the pre-reload window configuration would reset point.
  (run-at-time
   0 nil
   (lambda ()
     (save-selected-window
       (dolist (chat (buffer-list))
         (with-current-buffer chat
           (when (and (derived-mode-p 'emacs-harness-chat-mode)
                      (buffer-live-p (bound-and-true-p emacs-harness-chat--editor)))
             (save-restriction
               (widen)
               (emacs-harness-chat-toggle-input))))))))
  (when (eq (lookup-key emacs-harness-chat-mode-map (kbd "C-c C-d"))
            #'emacs-harness-chat-toggle-input)
    (define-key emacs-harness-chat-mode-map (kbd "C-c C-d") nil)))

;;; emacs-harness-composer.el ends here
