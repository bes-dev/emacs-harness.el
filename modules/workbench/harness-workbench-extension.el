;;; harness-workbench-extension.el --- Extensions that can be taken back -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; An extension is a piece of configuration that knows how to undo itself.
;;
;; Emacs lets any code change anything, and remembers none of it: a key
;; bound, a hook added, an option set or a function advised stays that
;; way until Emacs restarts, whatever happens to the code that did it.
;; A configuration that an agent rewrites while it runs cannot live with
;; that — taking a change back has to take it back now.
;;
;; So an extension makes its changes through a handful of functions that each
;; remember the way back:
;;
;;   (defun my-duplicate-line () ...)
;;
;;   (harness-workbench-extension duplicate-line
;;     "Duplicate the current line with C-c d."
;;     (harness-workbench-key global-map "C-c d" #'my-duplicate-line)
;;     (harness-workbench-set 'scroll-margin 3)
;;     (harness-workbench-hook 'prog-mode-hook #'display-line-numbers-mode)
;;     (harness-workbench-enable 'global-auto-revert-mode)
;;     (harness-workbench-after 'org
;;       (harness-workbench-key org-mode-map "C-c d" #'my-duplicate-line)))
;;
;; Switching the extension off (`harness-workbench-extension-off', or \\`t' in `harness-workbench-dashboard') puts
;; every one of those back as it was; switching it on runs the body
;; again.  An extension whose body signals is switched off and reported: it
;; never takes the rest of the configuration down with it.
;;
;; What an extension puts back is what was there when it was switched on.  So
;; when two extensions change the same thing — the same key, the same option
;; — they are taken back in reverse order, whichever is switched off: the
;; later one first, and switched on again once the earlier is gone.  The
;; body of an extension may therefore run more than once in a session, and
;; should do the same thing each time it does.
;;
;; The effects: `harness-workbench-set', `harness-workbench-key', `harness-workbench-hook', `harness-workbench-advice',
;; `harness-workbench-enable', `harness-workbench-disable', `harness-workbench-add', `harness-workbench-timer', and
;; `harness-workbench-effect' for anything else that has a way back.  `harness-workbench-after' defers part of a
;; extension until a library is loaded.
;;
;; Extensions live one to a file in `harness-workbench-extension-directory', and one line in
;; init.el loads them all:
;;
;;   (require 'harness-workbench-extension)
;;   (harness-workbench-extension-load)
;;
;; This file needs nothing else of workbench: a configuration made of extensions
;; starts without an agent anywhere near it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defgroup harness-workbench nil
  "Changes to the running editor and its configuration."
  :group 'tools)

(defcustom harness-workbench-config-root user-emacs-directory
  "Root of the configuration the workbench may edit.
Must be a git repository; `harness-workbench-setup' makes it one."
  :type 'directory :group 'harness-workbench)

(defcustom harness-workbench-extension-directory
  (expand-file-name "workbench.d" harness-workbench-config-root)
  "Directory of reversible configuration extensions."
  :type 'directory :group 'harness-workbench)

(cl-defstruct (harness-workbench-extension--record (:constructor harness-workbench-extension--make) (:copier nil))
  "One extension: what was asked, how it is done, and the way back."
  name doc file body
  ;; `on', `off', or `broken' with `error' saying why.
  (state 'off) error
  ;; Ways back, newest first; what each undoes, for a person to read; and
  ;; what each one changed, to tell when two extensions change the same thing.
  undo effects targets
  ;; Counts every switching on and off, so that a part deferred by one
  ;; switching-on does not run for another, or after the extension is gone.
  (generation 0))

(defvar harness-workbench-extension--all nil
  "Every extension defined so far, as (NAME . RECORD), in the order defined.")

(defvar harness-workbench-extension--on nil
  "The extensions that are switched on, in the order they were switched on.
What an extension puts back when it is switched off is what was there when it
was switched on, so extensions are taken back in the reverse of this order.")

(defvar harness-workbench-extension--current nil
  "The extension being switched on, while its body runs.")

(defun harness-workbench-extension-off-file ()
  "Return the file listing the extensions that are kept switched off."
  (expand-file-name ".off" harness-workbench-extension-directory))

(defun harness-workbench-extension-disabled ()
  "Return the names of the extensions that are kept switched off.
A file that does not hold a list of names — one a merge left its marks
in — keeps nothing off, rather than everything."
  (let ((file (harness-workbench-extension-off-file)))
    (when (file-readable-p file)
      (let ((kept (with-temp-buffer
                    (insert-file-contents file)
                    (ignore-errors (read (current-buffer))))))
        (and (listp kept) (cl-every #'symbolp kept) kept)))))

(defun harness-workbench-extension--get (name)
  "Return the record of the extension called NAME, or signal."
  (or (cdr (assq name harness-workbench-extension--all))
      (user-error "No extension called %s" name)))

;;;; Defining, and switching on and off

(defmacro harness-workbench-extension (name doc &rest body)
  "Define the extension NAME, with DOC for what was asked and BODY to make it so.
BODY changes Emacs only through the effects of this library —
`harness-workbench-set', `harness-workbench-key', `harness-workbench-hook',
`harness-workbench-advice', `harness-workbench-enable',
`harness-workbench-disable', `harness-workbench-add',
`harness-workbench-timer', `harness-workbench-effect' — so that switching
the extension off can undo each one.  The extension is switched on at
once unless it is listed as kept off."
  (declare (indent 1) (doc-string 2))
  `(harness-workbench-extension--define ',name ,doc (lambda () ,@body)))

(defvar harness-workbench-extension--owners (make-hash-table :test #'eq)
  "Commands run so far, each with the extension whose file defines it or `none'.")

(defun harness-workbench-extension--define (name doc body)
  "Record the extension NAME with DOC and BODY, replacing an earlier definition."
  (let ((old (cdr (assq name harness-workbench-extension--all)))
        (new (harness-workbench-extension--make
              :name name :doc doc :body body
              :file (when-let* ((file (or load-file-name buffer-file-name)))
                      (file-truename file)))))
    ;; A file loaded again may define its commands anew.
    (clrhash harness-workbench-extension--owners)
    (harness-workbench-extension--without
     old
     (lambda ()
       (if old
           (setf (cdr (assq name harness-workbench-extension--all)) new)
         (setq harness-workbench-extension--all (append harness-workbench-extension--all (list (cons name new)))))
       (unless (memq name (harness-workbench-extension-disabled))
         (harness-workbench-extension--switch-on new))))
    name))

(defun harness-workbench-extension--revert (extension)
  "Undo everything EXTENSION did, newest first, and leave it off.
Anything it deferred stays out from here on."
  (dolist (undo (harness-workbench-extension--record-undo extension))
    (ignore-errors (funcall undo)))
  (cl-incf (harness-workbench-extension--record-generation extension))
  (setq harness-workbench-extension--on (delq extension harness-workbench-extension--on))
  (setf (harness-workbench-extension--record-undo extension) nil
        (harness-workbench-extension--record-effects extension) nil
        (harness-workbench-extension--record-targets extension) nil
        (harness-workbench-extension--record-state extension) 'off))

(defun harness-workbench-extension--entangled (extension)
  "List later extensions overlapping the effects of EXTENSION.
In the order they were switched on, and with those that changed what
they changed in turn: each of them took as \"what was there\" something
EXTENSION, or one of the others, had put there."
  (let ((targets (harness-workbench-extension--record-targets extension))
        entangled)
    (dolist (later (cdr (memq extension harness-workbench-extension--on)) (nreverse entangled))
      (when (cl-intersection targets (harness-workbench-extension--record-targets later)
                             :test #'equal)
        (push later entangled)
        (setq targets (append (harness-workbench-extension--record-targets later) targets))))))

(defun harness-workbench-extension--without (extension function)
  "Take EXTENSION back, call FUNCTION, and leave everything else as it was.
Extensions that changed the same things after EXTENSION are taken back before
it
and switched on again after FUNCTION: only so does each put back what
was really there.  EXTENSION may be nil, when there is nothing to take back."
  (let ((entangled (and extension (harness-workbench-extension--entangled extension))))
    (mapc #'harness-workbench-extension--revert (reverse entangled))
    (when extension (harness-workbench-extension--revert extension))
    (funcall function)
    (mapc #'harness-workbench-extension--switch-on entangled)))

(defun harness-workbench-extension--next-step (err)
  "Return what to do about ERR, a signal from an extension, or an empty string."
  (pcase err
    (`(file-missing "Cannot open load file" . ,_)
     ".  No library of that name is installed: describe the function or \
variable you need to see which file defines it, and drop the `require' if \
that file is part of Emacs")
    (`(void-function ,name)
     (format ".  `%s' is not defined when the extension is switched on: \
`require' its library at the top of the file, or put this part in \
`harness-workbench-after'" name))
    (`(void-variable ,name)
     (format ".  `%s' was read as a variable.  If you meant the name itself — \
a function, hook, mode or option — put a quote before it: '%s.  If it is a \
variable of yours, define it above the extension" name name))
    (_ "")))

(defun harness-workbench-extension--run (extension body)
  "Run BODY as part of EXTENSION.
Return non-nil unless it signals, which leaves EXTENSION off and marked
broken."
  (let ((harness-workbench-extension--current extension))
    (condition-case err
        (progn (funcall body) t)
      (error
       (harness-workbench-extension--without extension #'ignore)
       (setf (harness-workbench-extension--record-state extension) 'broken
             (harness-workbench-extension--record-error extension) (error-message-string err))
       (display-warning
        'harness-workbench (format "The extension `%s'%s was switched off: %s%s"
                       (harness-workbench-extension--record-name extension)
                       (if-let* ((file (harness-workbench-extension--record-file extension)))
                           (format " in %s" (file-name-nondirectory file))
                         "")
                       (error-message-string err)
                       (harness-workbench-extension--next-step err)))
       nil))))

(defun harness-workbench-extension--switch-on (extension)
  "Switch EXTENSION on, unless it is."
  (unless (eq (harness-workbench-extension--record-state extension) 'on)
    (cl-incf (harness-workbench-extension--record-generation extension))
    (setf (harness-workbench-extension--record-error extension) nil)
    (when (harness-workbench-extension--run extension (harness-workbench-extension--record-body extension))
      (setq harness-workbench-extension--on (append harness-workbench-extension--on (list extension)))
      (setf (harness-workbench-extension--record-state extension) 'on))))

(defun harness-workbench-extension-on (name)
  "Switch the extension NAME on for this session."
  (harness-workbench-extension--switch-on (harness-workbench-extension--get name)))

(defun harness-workbench-extension-off (name)
  "Switch the extension NAME off for this session, undoing what it did."
  (harness-workbench-extension--without (harness-workbench-extension--get name) #'ignore))

(defun harness-workbench-extension-keep (name on)
  "Enable NAME if ON is non-nil, otherwise disable it.
The choice is written beside the extensions and holds in later sessions."
  (let ((disabled (remq name (harness-workbench-extension-disabled))))
    (unless on (push name disabled))
    (make-directory harness-workbench-extension-directory t)
    (with-temp-file (harness-workbench-extension-off-file)
      (prin1 (sort disabled #'string<) (current-buffer))
      (insert "\n")))
  (if on (harness-workbench-extension-on name) (harness-workbench-extension-off name)))

(defun harness-workbench-extension-sync ()
  "Switch every extension on or off, to match the list of those kept off."
  (let ((disabled (harness-workbench-extension-disabled)))
    (dolist (cell harness-workbench-extension--all)
      (if (memq (car cell) disabled)
          (harness-workbench-extension-off (car cell))
        (harness-workbench-extension-on (car cell))))))

(defun harness-workbench-extension-forget-file (file)
  "Switch off and forget every extension that FILE defined."
  (let ((file (file-truename file)))
    (dolist (cell (copy-sequence harness-workbench-extension--all))
      (when (equal (harness-workbench-extension--record-file (cdr cell)) file)
        (harness-workbench-extension--without (cdr cell) #'ignore)
        (setq harness-workbench-extension--all (delq cell harness-workbench-extension--all))))))

(defun harness-workbench-extension-load-file (file)
  "Load the extensions in FILE, replacing the ones it defined before.
A file that does not load is reported and leaves the rest alone."
  (harness-workbench-extension-forget-file file)
  (condition-case err
      (load (expand-file-name file) nil t t)
    (error
     (display-warning
      'harness-workbench (format "%s did not load: %s"
                     (file-name-nondirectory file) (error-message-string err))))))

;;;###autoload
(defun harness-workbench-extension-load ()
  "Load every extension in `harness-workbench-extension-directory', in name order.
Call this from init.el.  Each file is on its own: one that does not
load, or an extension that cannot be switched on, is reported as a warning
and the rest of the configuration starts regardless."
  (when (file-directory-p harness-workbench-extension-directory)
    (mapc #'harness-workbench-extension-load-file
          (directory-files harness-workbench-extension-directory t "\\`[^.].*\\.el\\'"))))

;;;; Effects: each change, with the way back

(defun harness-workbench-effect (what do undo &optional target)
  "Make a change by calling DO, to be taken back by calling UNDO.
WHAT is the change in a few words, for a person to read.  This is what every
other effect is made of, and the one to use for a change none of them
covers.  TARGET names the thing changed, when another extension could change
it too: any value, compared with `equal'.  Extensions that share a target
are taken back in the reverse of the order they were switched on in,
whichever of them is switched off.

It can only be called while an extension is being switched on."
  (let ((extension (or harness-workbench-extension--current
                  (error "An effect belongs in a `harness-workbench-extension': %s" what))))
    ;; The way back is noted first: a change that signals halfway is still
    ;; taken back, as far as it got.
    (push undo (harness-workbench-extension--record-undo extension))
    (push what (harness-workbench-extension--record-effects extension))
    (when target (push target (harness-workbench-extension--record-targets extension)))
    (funcall do)))

(defun harness-workbench-extension--assign (symbol value)
  "Give the option SYMBOL the VALUE, the way Customize would."
  (funcall (or (get symbol 'custom-set) #'set-default) symbol value))

(defun harness-workbench-extension--named (value function example)
  "Signal unless VALUE, the first argument of FUNCTION, is a name like EXAMPLE.
A name written without its quote arrives as what it stands for."
  (unless (and value (symbolp value))
    (error "`%s' takes a quoted name such as %s, and got a value instead: %s.  \
Put the quote before the name" function example
           (truncate-string-to-width (format "%S" value) 60 nil nil t))))

(defun harness-workbench-set (symbol value)
  "Set the option or variable SYMBOL to VALUE.
Taken back, it has the value it had.  One that had none yet gets its
standard value if it is an option.  A plain variable a library has
defined in the meantime keeps VALUE, since what the library would have
given it is not known; one nothing defined is unbound again."
  (harness-workbench-extension--named symbol 'harness-workbench-set "'fill-column")
  (let ((old (and (default-boundp symbol) (list (default-value symbol)))))
    (harness-workbench-effect
     (format "set %s to %S" symbol value)
     (lambda () (harness-workbench-extension--assign symbol value))
     (lambda ()
       (cond (old (harness-workbench-extension--assign symbol (car old)))
             ((get symbol 'standard-value)
              (harness-workbench-extension--assign
               symbol (eval (car (get symbol 'standard-value)) t)))
             ((not (special-variable-p symbol)) (makunbound symbol))))
     (list 'variable symbol))))

(defvar harness-workbench-extension-used-function #'ignore
  "Called with an extension's name each time something it provides is used.
That is a key it bound, or a command its file defines, however it is run.")

(defvar harness-workbench-extension--bound (make-hash-table :test #'eq)
  "Commands that extensions put on keys, each with its (KEYMAP . NAME) pairs.")

(defun harness-workbench-extension--owner (command)
  "Return the name of the enabled extension COMMAND comes from, or nil.
The file is looked up once for each command."
  (let ((name (or (gethash command harness-workbench-extension--owners)
                  (puthash command
                           (or (when-let* ((file (symbol-file command 'defun))
                                           (source (file-truename
                                                    (concat (file-name-sans-extension file) ".el"))))
                                 (car (cl-find source harness-workbench-extension--all :test #'equal
                                               :key (lambda (cell)
                                                      (harness-workbench-extension--record-file (cdr cell))))))
                               'none)
                           harness-workbench-extension--owners))))
    (and (not (eq name 'none))
         (eq 'on (harness-workbench-extension--record-state (cdr (assq name harness-workbench-extension--all))))
         name)))

(defun harness-workbench-extension--note-use ()
  "Report the extensions whose key or command is being run.
For a command seen before this is two hash lookups."
  (when (and this-command (symbolp this-command))
    (let ((names (when-let* ((pairs (gethash this-command harness-workbench-extension--bound))
                             (keys (this-single-command-keys)))
                   (cl-loop for (keymap . name) in pairs
                            when (eq (lookup-key keymap keys) this-command) collect name)))
          (owner (harness-workbench-extension--owner this-command)))
      (dolist (name (delete-dups (if owner (cons owner names) names)))
        (funcall harness-workbench-extension-used-function name)))))

(defun harness-workbench-key (keymap key command)
  "Bind KEY, in the syntax of `kbd', to COMMAND in KEYMAP.
Taken back, KEY is bound to what it was bound to in KEYMAP.  While the
binding stands, its use is reported to
`harness-workbench-extension-used-function'."
  (let* ((keys (kbd key))
         (old (lookup-key keymap keys))
         (pair (and harness-workbench-extension--current command (symbolp command)
                    (cons keymap (harness-workbench-extension--record-name
                                  harness-workbench-extension--current)))))
    (harness-workbench-effect
     (format "key %s runs %s" key (if (symbolp command) command "a command"))
     (lambda ()
       (define-key keymap keys command)
       (when pair (push pair (gethash command harness-workbench-extension--bound))))
     (lambda ()
       (when pair
         (unless (puthash command (delq pair (gethash command harness-workbench-extension--bound))
                          harness-workbench-extension--bound)
           (remhash command harness-workbench-extension--bound)))
       (define-key keymap keys (and (not (numberp old)) old)))
     (list 'key keymap keys))))

(defun harness-workbench-extension--buffers-in (hook)
  "Return the buffers already in the mode whose hook HOOK is, if it is one."
  (let* ((name (symbol-name hook))
         (mode (and (string-suffix-p "-mode-hook" name)
                    (intern-soft (substring name 0 -5)))))
    (when (and mode (fboundp mode))
      (cl-remove-if-not
       (lambda (buffer)
         (and (not (string-prefix-p " " (buffer-name buffer)))
              (with-current-buffer buffer
                (or (derived-mode-p mode)
                    (and (boundp mode) (symbol-value mode))))))
       (buffer-list)))))

(defun harness-workbench-hook (hook function &optional depth)
  "Add FUNCTION to HOOK, at DEPTH as for `add-hook'.
A mode's hook only runs when a buffer enters the mode, so FUNCTION is
also called now in the buffers that are already in it: the extension holds
for what is open, not only for what is opened next.  Taken back, the
function is removed unless it was there before, and where it is a
minor mode it is switched off again in exactly the buffers this extension
switched it on in — those open then and those opened since, but not
one where it was on already, or where you switched it on yourself."
  (harness-workbench-extension--named hook 'harness-workbench-hook "'text-mode-hook")
  (let* ((was (and (default-boundp hook) (memq function (default-value hook))))
         (depth (pcase depth ('nil 0) ('t 90) (_ depth)))
         (on-p (lambda () (and (symbolp function) (boundp function)
                               (symbol-value function))))
         reached
         ;; Runs just before FUNCTION wherever the hook runs, to note the
         ;; buffers in which this extension is what switches the mode on.
         (note (lambda ()
                 (unless (funcall on-p) (push (current-buffer) reached)))))
    (harness-workbench-effect
     (format "%s on %s" function hook)
     (lambda ()
       (add-hook hook function depth)
       (add-hook hook note (1- depth))
       (dolist (buffer (harness-workbench-extension--buffers-in hook))
         (with-current-buffer buffer
           (funcall note)
           (ignore-errors (funcall function)))))
     (lambda ()
       (remove-hook hook note)
       (unless was
         (remove-hook hook function)
         ;; Asked now rather than when the extension was switched on: a mode
         ;; that was only an autoload then is known to be one by now.
         (when (and (symbolp function) (memq function minor-mode-list))
           (dolist (buffer reached)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (when (funcall on-p)
                   (ignore-errors (funcall function -1)))))))))
     (list 'hook hook function))))

(defun harness-workbench-advice (symbol how function)
  "Advise SYMBOL with FUNCTION, HOW as for `advice-add'.
Taken back, the advice is removed, unless it was there before."
  (harness-workbench-extension--named symbol 'harness-workbench-advice "'find-file")
  (unless (keywordp how)
    (error "`harness-workbench-advice' takes the place as a keyword: (harness-workbench-advice \
'%s :around #'my-function), with :around, :before, :after, :override or \
:filter-return; it got %S" symbol how))
  (let ((was (advice-member-p function symbol)))
    (harness-workbench-effect
     (format "%s advised %s by %s" symbol how function)
     (lambda () (advice-add symbol how function))
     (lambda () (unless was (advice-remove symbol function)))
     (list 'advice symbol function))))

(defun harness-workbench-extension--switch (mode on)
  "Switch the minor mode MODE on when ON is non-nil, off otherwise."
  (harness-workbench-extension--named mode (if on 'harness-workbench-enable 'harness-workbench-disable)
                             "'global-auto-revert-mode")
  ;; Said in full: whoever wrote the extension reads this to put it right.
  (unless (fboundp mode)
    (error "No mode is called `%s'%s" mode
           (if (fboundp (intern-soft (format "%s-mode" mode)))
               (format " — did you mean `%s-mode'?" mode)
             "")))
  (let ((was (and (boundp mode) (symbol-value mode))))
    (harness-workbench-effect
     (format "%s %s" mode (if on "on" "off"))
     (lambda () (funcall mode (if on 1 -1)))
     (lambda () (funcall mode (if was 1 -1)))
     (list 'variable mode))))

(defun harness-workbench-enable (mode)
  "Switch the minor mode MODE on.  Taken back, the mode is as it was."
  (harness-workbench-extension--switch mode t))

(defun harness-workbench-disable (mode)
  "Switch the minor mode MODE off.  Taken back, the mode is as it was."
  (harness-workbench-extension--switch mode nil))

(defun harness-workbench-add (list-variable element &optional append)
  "Add ELEMENT to the list in LIST-VARIABLE, at the end when APPEND.
Taken back, it is removed, unless it was there before."
  (harness-workbench-extension--named list-variable 'harness-workbench-add "'auto-mode-alist")
  (let ((was (and (boundp list-variable)
                  (member element (symbol-value list-variable)))))
    (harness-workbench-effect
     (format "%S in %s" element list-variable)
     (lambda () (add-to-list list-variable element append))
     (lambda ()
       (unless was
         (set list-variable (delete element (symbol-value list-variable)))))
     (list 'element list-variable element))))

(defun harness-workbench-timer (timer)
  "Keep TIMER, as `run-at-time' or `run-with-idle-timer' returned it.
Taken back, the timer is cancelled."
  (harness-workbench-effect "a timer" #'ignore (lambda () (cancel-timer timer)))
  timer)

(defmacro harness-workbench-after (feature &rest body)
  "Run BODY, more of the extension being switched on, once FEATURE is loaded.
For effects on what a library defines — its keymaps, its options'
setters — that must wait for it.  BODY is skipped if the extension has been
switched off by then.  FEATURE is a library's name, quoted or bare."
  (declare (indent 1))
  `(harness-workbench-extension--after
    ;; A bare name is what `use-package' taught everyone to write.
    ,(if (and feature (symbolp feature))
         `(condition-case nil ,feature (void-variable ',feature))
       feature)
    (lambda () ,@body)))

(defun harness-workbench-extension--after (feature body)
  "Run BODY as part of the extension being switched on once FEATURE is loaded."
  (let* ((extension (or harness-workbench-extension--current
                   (error "`harness-workbench-after' belongs in a `harness-workbench-extension'")))
         (generation (harness-workbench-extension--record-generation extension)))
    ;; Waiting for a library that does not exist looks like success.
    (unless (or (featurep feature) (locate-library (symbol-name feature)))
      (display-warning
       'harness-workbench
       (format "The extension `%s' waits with `harness-workbench-after' for the library \
`%s', and none of that name is installed, so that part never runs.  If what it \
uses is defined already (describe it to see where), write it without \
`harness-workbench-after'" (harness-workbench-extension--record-name extension) feature)))
    (with-eval-after-load feature
      (cond
       ;; Loaded already: this is simply the next part of the body.
       ((eq extension harness-workbench-extension--current) (funcall body))
       ;; Loaded later: only if this switching-on still stands.  What it
       ;; changes it changes now, after whatever was switched on since, so
       ;; from here on this extension is the latest one.
       ((and (eq (harness-workbench-extension--record-state extension) 'on)
             (= generation (harness-workbench-extension--record-generation extension)))
        (when (harness-workbench-extension--run extension body)
          (setq harness-workbench-extension--on
                (append (delq extension harness-workbench-extension--on) (list extension)))))))))

;;;; Asking about extensions

(defun harness-workbench-extension-list ()
  "Return every extension, as a plist, in the order they were defined.
The properties are `:name', `:doc', `:file', `:state' (`on', `off' or
`broken'), `:error' and `:effects', the changes it has in place now."
  (mapcar (lambda (cell)
            (let ((extension (cdr cell)))
              (list :name (car cell)
                    :doc (harness-workbench-extension--record-doc extension)
                    :file (harness-workbench-extension--record-file extension)
                    :state (harness-workbench-extension--record-state extension)
                    :error (harness-workbench-extension--record-error extension)
                    :effects (reverse (harness-workbench-extension--record-effects extension)))))
          harness-workbench-extension--all))

(provide 'harness-workbench-extension)
;;; harness-workbench-extension.el ends here
