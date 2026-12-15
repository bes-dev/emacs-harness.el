;;; harness-workbench-validate.el --- Whether a change to the configuration may be applied -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Sergei Belousov

;; SPDX-License-Identifier: MIT

;;; Commentary:

;; Two questions are put to a change before it is applied, in this order.
;;
;; Can it be taken back?  An extension file may define what it likes, but what
;; it changes it must change through the effects of harness-workbench-extension, inside a
;; `harness-workbench-extension' form.  `harness-workbench-validate-reversible' reads the file for what
;; does not: anything at the top level that is not a definition, a
;; definition over a function that already exists, and inside an extension any
;; `setq', `add-hook', `define-key' and their kin that leave no way back.  It reads code, so it is a strong hint rather than
;; a proof — but what it names is always worth naming.
;;
;; Does the configuration still start?  `harness-workbench-validate-starts' loads
;; init.el in another Emacs, made as much like this one as a batch Emacs
;; can be: the same `user-emacs-directory', the same early-init.el, the
;; packages activated if they are here.  Another process, so that
;; installing a package or a loop that never ends costs this one nothing.
;; With everything loaded — and the libraries the extension names — that Emacs
;; also compiles the extension files, for the one thing loading does not show:
;; a function called that does not exist.  A model writes those in
;; good faith, and they would only be found on the day the code runs.
;;
;; `harness-workbench-validate-heavy' answers a third question nobody is refused
;; over: what in the change could make Emacs's one thread wait.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'harness-workbench-extension)
(require 'harness-workbench-live)

(defcustom harness-workbench-validate 'batch
  "How a change is checked to still start: `batch', `parens', or nil.
`batch' loads init.el in another Emacs; `parens' only checks that the
changed files balance; nil checks nothing."
  :type '(choice (const batch) (const parens) (const nil))
  :group 'harness-workbench)

(defcustom harness-workbench-validate-timeout 120
  "Seconds the batch validation subprocess may say nothing before it is killed.
An extension that adds packages makes the validation install them, which
takes as long as it takes and reports as it goes; what is stopped is a
start that hangs."
  :type 'integer :group 'harness-workbench)

;;;; Can it be taken back?

(defconst harness-workbench-validate--irreversible
  (cl-loop for (effect . functions) in
           '((harness-workbench-key global-set-key local-set-key global-unset-key define-key
                        keymap-set keymap-global-set keymap-unset bind-key)
             (harness-workbench-hook add-hook)
             (harness-workbench-advice advice-add)
             (harness-workbench-set set set-default customize-set-variable custom-set-variables)
             (harness-workbench-add add-to-list push)
             (harness-workbench-effect remove-hook advice-remove setenv put fset defalias
                           load load-theme set-face-attribute custom-set-faces)
             (harness-workbench-timer run-at-time run-with-timer run-with-idle-timer))
           append (mapcar (lambda (fn) (cons fn effect)) functions))
  "Ways to change Emacs that leave no way back, and the effect to use instead.")

(defconst harness-workbench-validate--setters '(setq setq-default setq-local setopt setf)
  "Forms that give places values, pair by pair.")

(defconst harness-workbench-validate--binders
  '(let let* dolist dotimes when-let when-let* if-let if-let* and-let*)
  "Forms whose first argument names variables their body may freely set.")

(defconst harness-workbench-validate--inert-keywords
  '(:ensure :straight :elpaca :defer :demand :commands :vc :pin :load-path
    :after :if :when :unless :requires :no-require :autoload :functions
    :defines :disabled)
  "Allowed package declaration keywords in extension files.")

(defun harness-workbench-validate--bound (form)
  "Return the variables local to the body of FORM, one of the binders."
  (let ((spec (cadr form)))
    (if (memq (car form) '(dolist dotimes))
        (list (car-safe spec))
      (delq nil (mapcar (lambda (binding)
                          (cond ((symbolp binding) binding)
                                ((cdr-safe binding) (car binding))))
                        (and (listp spec) spec))))))

(defun harness-workbench-validate--in-extension (form local statement)
  "Return what FORM, inside an extension, does that could not be taken back.
LOCAL are the variables bound around it, which it may change as it
likes.  STATEMENT is non-nil when FORM stands on its own in the extension's
body, rather than being an argument to something."
  (pcase form
    ;; Code that is only written here, to be run by something else: a
    ;; function is its own business, and an effect's arguments are data.
    (`(,(or 'quote 'function 'defun 'cl-defun 'harness-workbench-effect 'harness-workbench-timer
            'harness-workbench-set 'harness-workbench-key 'harness-workbench-hook 'harness-workbench-advice 'harness-workbench-add
            'harness-workbench-enable 'harness-workbench-disable)
       . ,_)
     nil)
    ;; A function written where it is called — for `mapc', say — runs here.
    (`(lambda ,args . ,body)
     (cl-loop for inner in body when (consp inner)
              append (harness-workbench-validate--in-extension
                      inner (append (and (listp args) args) local) nil)))
    (`(,(and head (guard (memq head harness-workbench-validate--setters))) . ,pairs)
     (cl-loop for (place value) on pairs by #'cddr
              unless (memq place local)
              collect (format "`%s' of `%s' cannot be taken back — use \
`harness-workbench-set'" head place)
              append (and (consp value)
                          (harness-workbench-validate--in-extension value local nil))))
    ;; What is done to something made here is nobody else's to take back.
    (`(,(or 'push 'define-key 'keymap-set 'add-to-list 'put) . ,args)
     (unless (or (memq (car args) local) (memq (cadr args) local))
       (list (format "`%s' cannot be taken back — use `%s'" (car form)
                     (cdr (assq (car form) harness-workbench-validate--irreversible))))))
    (`(,(or 'funcall 'apply) (function ,called) . ,args)
     (harness-workbench-validate--in-extension (cons called args) local nil))
    (`(,(and head (guard (assq head harness-workbench-validate--irreversible))) . ,_)
     (list (format "`%s' cannot be taken back — use `%s'"
                   head (cdr (assq head harness-workbench-validate--irreversible)))))
    (`(,(and head (pred symbolp)
             (guard (string-suffix-p "-mode" (symbol-name head))))
       . ,args)
     ;; Switching a mode, as against asking whether it is on.
     (when (or (numberp (car args)) (and statement (null (cdr args))))
       (list (format "`(%s …)' cannot be taken back — use `harness-workbench-enable' or \
`harness-workbench-disable'" head))))
    (`(,head . ,args)
     (let ((local (if (memq head harness-workbench-validate--binders)
                      (append (harness-workbench-validate--bound form) local)
                    local))
           ;; The body of a form that only groups or guards stands as the
           ;; form does; what comes before the body — a name, a condition,
           ;; the bindings — is an argument like any other.
           (before (and statement
                        (cdr (assq head '((harness-workbench-extension . 2) (progn . 0)
                                          (harness-workbench-after . 1) (when . 1)
                                          (unless . 1) (let . 1) (let* . 1)
                                          (dolist . 1) (dotimes . 1)))))))
       (cl-loop for arg in (and (proper-list-p args) args)
                for position from 0
                when (consp arg)
                append (harness-workbench-validate--in-extension
                        arg local (and before (>= position before))))))))

(defun harness-workbench-validate--defines-p (head)
  "Return non-nil when a form whose first symbol is HEAD is a definition.
By its name: `defun', `cl-defmethod', `define-minor-mode',
`defvar-keymap', `easy-menu-define' and `transient-define-prefix' all
say what they are."
  (and (symbolp head)
       (or (memq head '(require autoload declare-function provide put))
           (and (not (assq head harness-workbench-validate--irreversible)) ; `define-key'
                (string-match-p "\\`\\(?:cl-\\)?def\\|define"
                                (symbol-name head))))))

(defun harness-workbench-validate-name (name file)
  "Check NAME against definitions live in this editor outside FILE."
  (when (and (symbolp name) (fboundp name)
             (not (equal (symbol-file name 'defun) file)))
    (list (format "`%s' is already a function here: redefining it cannot \
be taken back — give yours another name, or use `harness-workbench-advice'" name))))

(defvar harness-workbench-validate--check-name #'harness-workbench-validate-name
  "Report a live conflict or collect names for a later check.")

(defun harness-workbench-validate--at-top (form &optional file)
  "Return what FORM, at the top level of the extension FILE, should not be doing."
  (pcase form
    (`(use-package ,name . ,rest)
     (when-let* ((acting (cl-set-difference (cl-remove-if-not #'keywordp rest)
                                            harness-workbench-validate--inert-keywords)))
       (list (format "`use-package %s' with %s: in an extension file it only installs \
— make the changes with effects" name (mapconcat #'symbol-name acting " ")))))
    (`(harness-workbench-extension . ,_) (harness-workbench-validate--in-extension form nil t))
    (`(,(or 'progn 'eval-when-compile 'eval-and-compile) . ,body)
     (mapcan (lambda (inner) (harness-workbench-validate--at-top inner file))
             (cl-remove-if-not #'consp body)))
    ;; Defining over what is already there is a change like any other,
    ;; and one that nothing remembers the way back from.
    (`(,(or 'defun 'defalias 'defmacro 'cl-defun 'fset)
       ,(or `(quote ,name) name) . ,_)
     (funcall harness-workbench-validate--check-name name file))
    (`(,(and head (guard (harness-workbench-validate--defines-p head))) . ,_) nil)
    (`(,head . ,_)
     (list (format "`%s' at the top level runs whenever the file loads and \
cannot be taken back — put it in the `harness-workbench-extension', through an effect"
                   head)))))

(defun harness-workbench-validate--forms (file)
  "Return the forms in FILE, as far as it can be read."
  (with-temp-buffer
    (insert-file-contents file)
    (let (forms)
      (condition-case nil
          (while t
            (push (read (current-buffer)) forms))
        (error nil))
      (nreverse forms))))

(defun harness-workbench-validate--waits-for-itself (form installed)
  "Return what in FORM waits for a package in INSTALLED that only it would load.
`harness-workbench-after' loads nothing.  A theme or a mode that a package
this very file installs brings is what would load that package, so inside
a `harness-workbench-after' for it the extension is applied and nothing
ever happens."
  (pcase form
    (`(harness-workbench-after ',(and library (guard (memq library installed))) . ,body)
     (let (found)
       (cl-labels ((walk (inner)
                     (pcase inner
                       (`(load-theme . ,_) (push "the theme" found))
                       (`(harness-workbench-enable ',(and mode (guard (string-prefix-p
                                                           (symbol-name library)
                                                           (symbol-name mode))))
                                       . ,_)
                        (push (format "`%s'" mode) found))
                       ((pred proper-list-p) (mapc #'walk inner)))))
         (walk body))
       (mapcar (lambda (what)
                 (format "`harness-workbench-after %s' waits for %s to be loaded, and %s is what would load it — switch it on outright, outside `harness-workbench-after'"
                         library library what))
               (nreverse found))))
    ((pred proper-list-p)
     (mapcan (lambda (inner) (harness-workbench-validate--waits-for-itself inner installed))
             (cl-remove-if-not #'consp form)))))

(defun harness-workbench-validate-reversible (file)
  "Return why the extensions in FILE could not be applied as written, as strings.
That is what could not be taken back, and what would never take effect."
  (let ((forms (cl-remove-if-not #'consp (harness-workbench-validate--forms file))))
    (nconc
     (mapcan (lambda (form) (harness-workbench-validate--at-top form (file-truename file)))
             forms)
     (harness-workbench-validate--waits-for-itself
      forms (cl-loop for form in forms
                     when (eq (car form) 'use-package) collect (cadr form))))))

;;;; What could make Emacs wait?

(defconst harness-workbench-validate--heavy
  '(post-command-hook pre-command-hook after-change-functions
    before-change-functions window-scroll-functions
    window-configuration-change-hook sleep-for sit-for
    url-retrieve-synchronously accept-process-output)
  "What makes the one thread Emacs has wait, or work on every keystroke.")

(defun harness-workbench-validate-heavy (files)
  "Return whatever in the Elisp of FILES could slow every keystroke."
  (cl-remove-duplicates
   (mapcan (lambda (file)
             (when (and (string-suffix-p ".el" file) (file-exists-p file))
               (harness-live-mentions (with-temp-buffer
                                  (insert-file-contents file)
                                  (buffer-string))
                                harness-workbench-validate--heavy)))
           files)))

;;;; Does it still start?

(defun harness-workbench-validate--parens (files)
  "Check each of FILES for balanced brackets; return (OK . DETAIL)."
  (catch 'bad
    (dolist (file files '(t . "parens OK"))
      (when (and (string-suffix-p ".el" file) (file-exists-p file))
        (with-temp-buffer
          (insert-file-contents file)
          (delay-mode-hooks (emacs-lisp-mode))
          (condition-case err (check-parens)
            (error (throw 'bad
                          (cons nil (format "%s:%d: %s"
                                            (file-name-nondirectory file)
                                            (line-number-at-pos)
                                            (error-message-string err)))))))))))

(defun harness-workbench-validate-scan (request)
  "Read changed Lisp files from REQUEST, deferring live names to the editor."
  (pcase-let ((`(,files ,extensions ,parens ,weighed) request)
              (definitions nil))
    (let ((harness-workbench-validate--check-name
           (lambda (name file)
             (when (symbolp name) (push (cons name file) definitions))
             nil)))
      (list (mapcan #'harness-workbench-validate-reversible extensions)
            definitions (harness-workbench-validate-heavy weighed)
            (when parens (harness-workbench-validate--parens files))))))

(defun harness-workbench-validate--like-here ()
  "Return a form to make a batch Emacs resemble this one before init.el.
A batch Emacs reads no init file, so nothing has told it where the
configuration lives, run early-init.el, or put the installed packages
on the load path — and a configuration is entitled to all three."
  (let ((early (expand-file-name (locate-user-emacs-file "early-init.el"))))
    `(progn
       (setq user-emacs-directory ,user-emacs-directory)
       ;; This is the Emacs that installs what an extension asks for.
       (require 'harness-workbench-packages)
       (harness-workbench-packages-settle-installs)
       ,@(when (file-readable-p early) `((load ,early nil t)))
       ;; Emacs activates packages at startup without calling them
       ;; initialized, so either is the sign that this session has them.
       ,@(when (or (bound-and-true-p package--initialized)
                   (bound-and-true-p package--activated))
           `((setq package-user-dir ,(bound-and-true-p package-user-dir))
             (package-activate-all))))))

(defun harness-workbench-validate--features (files)
  "Return the libraries the extensions in FILES say they use.
Named in a `require', wherever it stands, or waited for with
`harness-workbench-after': code that calls into a library has said so one way or
the other, and what it calls is only missing if it is missing then."
  (let (features)
    (cl-labels ((walk (form)
                  (pcase form
                    ;; `harness-workbench-after' also takes the name bare.
                    ((or `(,(or 'require 'harness-workbench-after) (quote ,feature) . ,rest)
                         `(harness-workbench-after ,(and (pred symbolp) (pred identity) feature) . ,rest))
                     (cl-pushnew feature features)
                     (mapc #'walk rest))
                    ((pred consp)
                     (when (proper-list-p form) (mapc #'walk form))))))
      (dolist (file files) (mapc #'walk (harness-workbench-validate--forms file))))
    features))

(defun harness-workbench-validate--compiled (files)
  "Return a form that compiles FILES for what they call that does not exist.
The libraries they name are loaded first.  What the compiler has to say
of each file is printed on a line of its own, marked, and nothing else
of the compiling is kept."
  `(progn
     (require 'bytecomp)
     (dolist (feature ',(harness-workbench-validate--features files))
       (require feature nil t))
     (dolist (file ',files)
       (let* ((output (make-temp-file "harness-workbench-validate" nil ".elc"))
              (byte-compile-dest-file-function (lambda (_) output))
              (byte-compile-warnings '(unresolved callargs))
              (byte-compile-log-warning-function
               (lambda (said &rest _)
                 (message "harness-workbench-undefined: %s: %s"
                          (file-name-nondirectory file) said))))
         (unwind-protect (byte-compile-file file)
           (delete-file output))))))

(defun harness-workbench-validate--refusal (output)
  "Return why the change that printed OUTPUT in the other Emacs is refused.
That is an extension switched off for signalling, a package that could not be
installed, or what an extension file calls that does not exist; nil when there
is none of them."
  (let (said (start 0))
    ;; `use-package' turns a failed install into a warning and carries on,
    ;; so the start looks clean and the extension does nothing.
    (while (string-match "^\\(?:Warning (harness-workbench)\\|Error (use-package)\\): \\(.*\\)"
                         output start)
      (setq start (match-end 0))
      (cl-pushnew (match-string 1 output) said :test #'equal))
    (setq start 0)
    (while (string-match "^harness-workbench-undefined: \\(.*\\)" output start)
      (setq start (match-end 0))
      (cl-pushnew (match-string 1 output) said :test #'equal))
    (and said (string-join (nreverse said) "\n  "))))

(defun harness-workbench-validate-starts (init files callback &optional extensions)
  "Check the configuration for starting; CALLBACK gets (OK . DETAIL).
INIT is its init file and FILES are the ones that changed; EXTENSIONS are
the extension files among them, which are also compiled to find what they
name that does not exist.  How it is checked is `harness-workbench-validate'.

With `batch', an extension that was switched off for signalling counts as a
failure, since that is what would greet the next start; a run over
`harness-workbench-validate-timeout' seconds is killed and reported as a
timeout rather than as a failure of the change.
Return the process doing the checking, or nil when it is already done."
  (pcase harness-workbench-validate
    ('parens (funcall callback (harness-workbench-validate--parens files)) nil)
    ('batch
     (let* ((buf (generate-new-buffer " *harness-workbench-validate*"))
            (proc
             (make-process
              :name "harness-workbench-validate" :buffer buf :noquery t
              :command
              (list (expand-file-name invocation-name invocation-directory)
                    "--batch"
                    ;; Wherever this workbench was loaded from, so a config that
                    ;; relies on a package manager to find it finds it here.
                    "-L" (file-name-directory (locate-library "harness"))
                    "-L" (file-name-directory (locate-library "harness-workbench-extension"))
                    "--eval" (prin1-to-string (harness-workbench-validate--like-here))
                    "-l" init
                    "--eval" (prin1-to-string
                              (harness-workbench-validate--compiled extensions)))
              :sentinel
              (lambda (proc _event)
                (unless (process-live-p proc)
                  (let* ((out (with-current-buffer buf
                                (string-trim (buffer-string))))
                         (refused (harness-workbench-validate--refusal out))
                         (ok (and (zerop (process-exit-status proc))
                                  (not refused))))
                    (kill-buffer buf)
                    (funcall
                     callback
                     (cons ok
                           (cond
                            (ok "the config starts cleanly")
                            ((process-get proc 'harness-workbench--timeout)
                             (format "validation said nothing for %ss and was \
stopped — see `harness-workbench-validate-timeout'" harness-workbench-validate-timeout))
                            (t (truncate-string-to-width
                                (or refused
                                    (car (last (split-string out "\n" t)))
                                    "batch load failed")
                                600)))))))))))
       ;; Silence is what is timed, not the run: packages being installed
       ;; say so line by line, and one killed half unpacked stays broken.
       (let ((said 0) (since (float-time)) timer)
         (setq timer
               (run-at-time
                2 2 (lambda ()
                      (cond
                       ((not (process-live-p proc)) (cancel-timer timer))
                       ((/= said (buffer-chars-modified-tick buf))
                        (setq said (buffer-chars-modified-tick buf)
                              since (float-time)))
                       ((> (- (float-time) since) harness-workbench-validate-timeout)
                        (process-put proc 'harness-workbench--timeout t)
                        (kill-process proc)))))))
       proc))
    (_ (funcall callback '(t . "validation skipped")) nil)))

(provide 'harness-workbench-validate)
;;; harness-workbench-validate.el ends here
