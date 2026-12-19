;;; harness-permissions.el --- What each application's agent may do -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; One setting says what the agents of every application may do and use.
;; Without an entry an agent is free: it has all its tools and is asked
;; nothing.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defcustom harness-permissions nil
  "What the agents of each application may do and use.
An alist of (APP . PLIST).  APP is a symbol: `chat', `ade', `workbench',
`coauthor', `wiki' or the name of another module; t stands for every
application without an entry of its own.  An application without an
entry gives its agent all its tools and asks nothing.  PLIST may hold:

:tools LIST   offer the agent only the tools named, as elmee's --tools
              takes them, the editor's own as mcp__emacs__NAME
:deny RULES   refuse the calls RULES match
:ask RULES    ask before the calls RULES match, unless the chat is
              trusted (\\[harness-chat-trust]); t asks before every call
:confirm t    ask before Lisp from the agent calls one of
              `harness-risky-functions'
:mcp SERVERS  more MCP servers for the agent, each a plist in the form
              ACP gives them, such as
              (:name \"chiasmus\" :command \"npx\"
               :args [\"-y\" \"chiasmus\"] :env [])

A rule is a symbol, which matches a call of that kind (`execute', `edit',
`delete', `move', `fetch', ...) or an editor tool of that name (`eval'),
or a string, a regexp matched against what the call says it does.
`:deny' wins over `:ask'."
  :type '(alist :key-type symbol :value-type plist) :group 'harness)

(defun harness-permission (app key)
  "Return the limit KEY set for APP, or for every application."
  (plist-get (cdr (or (assq app harness-permissions) (assq t harness-permissions))) key))

(defun harness-permissions-command (app command)
  "Return the agent's COMMAND with the tool limit of APP."
  (if-let* ((tools (harness-permission app :tools)))
      (append command (list "--tools" (string-join tools ",")))
    command))

(defun harness-permission-decide (app call &optional trusted)
  "Return `allow', `ask' or `deny' for CALL, a plist of :kind and :title, in APP.
TRUSTED turns asking into allowing; nothing turns a denial around."
  (cl-flet ((matches (rules)
              (or (eq rules t)
                  (seq-some (lambda (rule)
                              (if (symbolp rule)
                                  (equal (symbol-name rule) (plist-get call :kind))
                                (string-match-p rule (or (plist-get call :title) ""))))
                            rules))))
    (cond ((matches (harness-permission app :deny)) 'deny)
          ((and (not trusted) (matches (harness-permission app :ask))) 'ask)
          (t 'allow))))

(provide 'harness-permissions)
;;; harness-permissions.el ends here
