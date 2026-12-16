;;; harness-permissions.el --- What each application's agent may do -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; One setting says what the agents of every application may do.  Without
;; an entry an agent is free: it has all its tools and is asked nothing.

;;; Code:

(defcustom harness-permissions nil
  "Limits on what the agents of each application may do.
An alist of (APP . PLIST).  APP is a symbol: `chat', `ade', `workbench',
`coauthor', `wiki' or the name of another module; t stands for every
application without an entry of its own.  An application without limits
gives its agent all its tools and asks nothing.  PLIST may hold:

:tools LIST   offer the agent only the tools named, as elmee's --tools
              takes them, the editor's own as mcp__emacs__NAME
:confirm t    ask before Lisp from the agent calls one of
              `harness-risky-functions'"
  :type '(alist :key-type symbol :value-type plist) :group 'harness)

(defun harness-permission (app key)
  "Return the limit KEY set for APP, or for every application."
  (plist-get (cdr (or (assq app harness-permissions) (assq t harness-permissions))) key))

(defun harness-permissions-command (app command)
  "Return the agent's COMMAND with the tool limit of APP."
  (if-let* ((tools (harness-permission app :tools)))
      (append command (list "--tools" (string-join tools ",")))
    command))

(provide 'harness-permissions)
;;; harness-permissions.el ends here
