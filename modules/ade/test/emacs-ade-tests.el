;;; emacs-ade-tests.el --- Keyboard journeys -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

(require 'ert)
(require 'emacs-ade)
(require 'emacs-harness-chat)
(require 'emacs-harness-sessions)

(defmacro ade-keys-with-chats (&rest body)
  "Run BODY with independent chats A and B in disposable windows."
  (declare (indent 0))
  `(save-window-excursion
     (let ((emacs-ade-state-file nil) (emacs-ade--catalog nil) (emacs-ade--groups nil)
           (emacs-ade--buffers nil)
           (emacs-ade--feed nil)
           (emacs-ade--name " *workspace test*")
           (emacs-harness-chat-activity-function #'ignore)
           (a (generate-new-buffer " *Alpha*"))
           (b (generate-new-buffer " *Beta*")))
       (unwind-protect
           (progn
             (delete-other-windows)
             (dolist (buf (list a b))
               (with-current-buffer buf
                 (emacs-harness-chat-mode)
                 (setq emacs-harness-chat--directory default-directory)
                 (emacs-harness-chat--clear)))
             (switch-to-buffer a)
             ,@body)
         (dolist (buf (list a b (get-buffer emacs-ade--name)))
           (when (buffer-live-p buf) (kill-buffer buf)))))))

(defun ade-keys-draft ()
  "Read what is typed in the current chat."
  (buffer-substring-no-properties emacs-harness-chat--input (point-max)))

(ert-deftest ade-keys-oldest-first-stable-row-and-question ()
  (ade-keys-with-chats
    (let (answer)
      (with-current-buffer b
        (setq emacs-harness-chat--busy (current-time))
        (emacs-harness-chat--on-ask
         '(:mode (:form (:requestedSchema (:properties (:scope (:title "Scope"))))))
         (lambda (value) (setq answer value))))
      (should-not answer)
      (should (eq (current-buffer) a))
      (execute-kbd-macro "draft")
      (execute-kbd-macro (kbd "C-c C-l"))
      (should (derived-mode-p 'emacs-ade-sidebar-mode))
      (should (eq (cadr (emacs-ade--item)) b))
      (with-current-buffer a (emacs-ade-report 'done "Ready"))
      (emacs-ade-refresh)
      (should (eq (cadr (emacs-ade--item)) b))
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "project"))
                ((symbol-function 'emacs-harness-live-when-free) #'funcall))
        (execute-kbd-macro "y"))
      (should (eq (current-buffer) b))
      (should (equal answer '(:scope "project")))
      (emacs-ade-next-attention)
      (should (eq (current-buffer) a))
      (should (equal (ade-keys-draft) "draft")))))

(ert-deftest ade-keys-group-review-never-broadcasts ()
  (ade-keys-with-chats
    (dolist (buf (list a b))
      (with-current-buffer buf
        (emacs-ade-report 'working (buffer-name) "You" (point))
        (emacs-ade-report 'working "Ready for review" "Agent" (point))))
    (execute-kbd-macro (kbd "C-c C-l m n m G"))
    (should (= (length emacs-ade--rows) 4))
    (execute-kbd-macro (kbd "r"))
    (should (eq (current-buffer) b))
    (should (equal (ade-keys-draft) "> Ready for review\n"))
    (with-current-buffer a (should (string-empty-p (ade-keys-draft))))
    (should-not emacs-harness-chat--busy)))

(ert-deftest ade-keys-search-stale-and-numbered-targets ()
  (ade-keys-with-chats
    (with-current-buffer b (emacs-ade-report 'done "unread" "B" 1))
    (execute-kbd-macro (kbd "C-c C-l"))
    (let ((item (emacs-ade--item)))
      (should (eq b (cadr item)))
      (kill-buffer b)
      (should-error (emacs-ade--visit item) :type 'user-error))
    (emacs-ade-refresh)
    (execute-kbd-macro "1")
    (should (eq a (current-buffer)))))

(ert-deftest ade-keys-opt-in-prefix-and-back ()
  (ade-keys-with-chats
    (let ((enabled emacs-ade-navigation-mode))
      (unwind-protect
          (progn
            (emacs-ade-navigation-mode 1)
            (execute-kbd-macro (kbd "C-c h 2"))
            (should (eq b (current-buffer)))
            (execute-kbd-macro (kbd "C-c h ["))
            (should (eq a (current-buffer)))
            (execute-kbd-macro (kbd "C-c h b"))
            (should (derived-mode-p 'emacs-ade-sidebar-mode))
            (execute-kbd-macro "q")
            (should (eq a (current-buffer))))
        (emacs-ade-navigation-mode (if enabled 1 -1))))))

(ert-deftest ade-keys-workspace-survives-rapid-fanout ()
  (ade-keys-with-chats
    (let (buffers)
      (unwind-protect
          (progn
            (dotimes (i 48)
              (let ((buf (generate-new-buffer (format " *Project %d*" i))))
                (push buf buffers)
                (with-current-buffer buf
                  (emacs-ade-report 'working "checking"))))
            (emacs-ade)
            (emacs-ade-next 24)
            (let ((selected (cadr (emacs-ade--item))))
              (dolist (buf buffers)
                (with-current-buffer buf
                  (dotimes (i 5)
                    (emacs-ade-report 'done (number-to-string i) "Agent"))))
              (should (= (length emacs-ade--feed) 200))
              (should (= (length (emacs-ade--waiting)) 48))
              (emacs-ade-refresh)
              (should (eq (cadr (emacs-ade--item)) selected))
              (should (eq (car (emacs-ade--item)) 'live))))
        (mapc #'kill-buffer buffers)))))

(defun ade-test-job (request)
  "Wait for a disposable worktree REQUEST in this test only."
  (let (finished rows failure)
    (emacs-harness-job
     "emacs-ade-worktrees" 'emacs-ade-worktrees--run request
     (lambda (value why) (setq finished t rows value failure why)))
    (with-timeout (6 (ert-fail "Worker timed out"))
      (while (not finished) (accept-process-output nil .01)))
    (if failure (error "%s" failure) rows)))

(ert-deftest ade-worktree-real-git ()
  (let* ((tmp (make-temp-file "ade-test" t))
         (root (expand-file-name "repo" tmp))
         (target (expand-file-name "feature space" tmp))
         (default-directory (file-name-as-directory root)))
    (unwind-protect
        (progn
          (make-directory root)
          (emacs-ade-worktrees--git "init" "-q")
          (emacs-ade-worktrees--git "config" "user.email" "test@example.com")
          (emacs-ade-worktrees--git "config" "user.name" "test")
          (write-region "temp.log\n" nil ".gitignore")
          (emacs-ade-worktrees--git "add" ".gitignore")
          (emacs-ade-worktrees--git "commit" "-qm" "base")
          (let* ((rows (ade-test-job (list 'create root target "agent-one")))
                 (path (caar (cdr rows)))
                 (remove (list 'remove root path "agent-one")))
            (should (= (length rows) 2))
            (should (file-equal-p path target))
            (should-error (ade-test-job (list 'remove root path "other")))
            (write-region "private" nil (expand-file-name "temp.log" target))
            (should-error (ade-test-job remove))
            (delete-file (expand-file-name "temp.log" target))
            (should (= 1 (length (ade-test-job remove))))
            (should-not (file-exists-p target))
            (should (= 2 (length (ade-test-job (list 'attach root target "agent-one")))))
            (should (= 1 (length (ade-test-job remove))))))
      (delete-directory tmp t))))

(ert-deftest ade-restore-named-group-and-broadcast ()
  (ade-keys-with-chats
    (let* ((tmp (make-temp-file "ade-state" t))
           (emacs-ade-state-file (expand-file-name "workspace.eld" tmp))
           (emacs-ade--loaded emacs-ade-state-file)
           (emacs-ade--trees nil) (emacs-ade--active-group nil)
           (emacs-ade--marks (list a b)) sent)
      (unwind-protect
          (progn
            (cl-loop for chat in (list a b) for sid in '("alpha" "bravo")
                     do (with-current-buffer chat
                          (setq emacs-harness-chat--standard t
                                emacs-harness-chat--session
                                (emacs-harness-acp-open (emacs-harness-acp-agent)
                                                        default-directory))
                          (setf (emacs-harness-acp-session-id emacs-harness-chat--session) sid
                                (emacs-harness-acp-session-state emacs-harness-chat--session) t)
                          (insert "SENSITIVE-DRAFT")))
            (emacs-ade-save-group "Pair")
            (emacs-harness-store-flush)
            (should-not (with-temp-buffer (insert-file-contents emacs-ade-state-file)
                                          (search-forward "SENSITIVE-DRAFT" nil t)))
            (setq emacs-ade--catalog nil emacs-ade--groups nil emacs-ade--loaded nil)
            (emacs-ade--load)
            (with-timeout (5 (ert-fail "No restore"))
              (while (consp emacs-ade--loaded) (accept-process-output nil .01)))
            (should (= 2 (length (cdr (assoc "Pair" emacs-ade--groups)))))
            (should (equal '("alpha" "bravo")
                           (sort (mapcar (lambda (item) (plist-get (cdr item) :session))
                                         emacs-ade--catalog)
                                 #'string-lessp)))
            (emacs-ade-compose)
            (insert "Check both")
            (cl-letf (((symbol-function 'emacs-harness-chat-submit)
                       (lambda (chat text) (push (cons chat text) sent)))
                      ((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
              (emacs-ade-send)
              (should-not sent)
              (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
                (with-current-buffer a (setq emacs-harness-chat--busy (current-time)))
                (should-error (emacs-ade-send))
                (should-not sent)
                (with-current-buffer a (setq emacs-harness-chat--busy nil))
                (emacs-ade-send)
                (should (equal (nreverse sent) (list (cons a "Check both")
                                                     (cons b "Check both")))))))
        (emacs-harness-store-flush)
        (delete-directory tmp t)))))

(ert-deftest ade-keys-compose-and-worktree-actions ()
  (with-temp-buffer
    (emacs-ade-compose-mode)
    (dolist (key '("n" "p" "q" "?" "g" "/"))
      (should (eq (key-binding key) #'self-insert-command)))
    (should (eq (key-binding (kbd "C-c ?")) #'emacs-harness-ui-choose))
    (should-not (assoc "Confirm and send to group" (emacs-harness-ui-available)))
    (setq emacs-ade--recipients '(test))
    (insert "Review")
    (should (assoc "Confirm and send to group" (emacs-harness-ui-available))))
  (with-temp-buffer
    (emacs-ade-worktrees-mode)
    (let ((emacs-ade--trees '(("/managed" . "feature"))))
      (emacs-ade-worktrees--display '(("/external" "main" nil) ("/managed" "feature" nil)))
      (goto-char (point-min))
      (should-not (assoc "Remove clean worktree" (emacs-harness-ui-available)))
      (call-interactively (key-binding (kbd "<down>")))
      (should (assoc "Remove clean worktree" (emacs-harness-ui-available)))
      (should (eq (key-binding "?") #'emacs-harness-ui-choose)))))

(ert-deftest ade-keys-project-management ()
  (ade-keys-with-chats
    (let ((emacs-ade--preferences nil))
      (dolist (buf (list a b))
        (with-current-buffer buf
          (emacs-ade--manage buf)
          (emacs-ade-report 'working "Review" "Agent" (point))))
      (emacs-ade)
      (emacs-ade-rename "Draft review")
      (should (string-search "Draft review" (buffer-string)))
      (execute-kbd-macro (kbd "P TAB"))
      (should (eq (car (emacs-ade--item)) 'folded))
      (should (= (length emacs-ade--rows) 1))
      (execute-kbd-macro (kbd "RET t"))
      (should emacs-ade--group)
      (should (= (length emacs-ade--marks) 2))
      (execute-kbd-macro "G")
      (let ((chosen (cadr (emacs-ade--item))))
        (execute-kbd-macro "A")
        (should (buffer-local-value 'emacs-ade--archived chosen))
        (should-not (memq chosen emacs-ade--marks))
        (execute-kbd-macro "v")
        (should (eq chosen (cadr (emacs-ade--item))))
        (execute-kbd-macro "A")
        (should-not (buffer-local-value 'emacs-ade--archived chosen))
        (with-current-buffer chosen (emacs-ade-report 'waiting "Question"))
        (emacs-ade-refresh)
        (execute-kbd-macro "z")
        (should-not (memq chosen (emacs-ade--waiting)))
        (execute-kbd-macro "z")
        (should (memq chosen (emacs-ade--waiting)))))))

(ert-deftest ade-files-real-git-and-delayed-diff ()
  (let* ((tmp (make-temp-file "ade-files" t))
         (default-directory (file-name-as-directory tmp))
         (file "literal [a].txt")
         (inspector (generate-new-buffer " *ade-inspector*"))
         diff)
    (save-window-excursion
      (unwind-protect
          (progn
            (emacs-ade-files--git "init" "-q")
            (write-region "first\n" nil file)
            (emacs-ade-files--git "add" ".")
            (emacs-ade-files--git "-c" "user.email=test@example.com" "-c" "user.name=test"
                                   "commit" "-qm" "initial")
            (write-region "second\n" nil file)
            (write-region "extra" nil "untracked.txt")
            (switch-to-buffer inspector)
            (emacs-ade-files-mode)
            (setq default-directory (file-name-as-directory tmp))
            (emacs-ade-files-refresh)
            (with-timeout (6 (ert-fail "Files timeout"))
              (while emacs-harness-ui--read-ticket (accept-process-output nil .01)))
            (should (equal (cdr (assoc file emacs-ade-files--paths)) " M"))
            (should (equal (cdr (assoc "untracked.txt" emacs-ade-files--paths)) "??"))
            (execute-kbd-macro (kbd "TAB"))
            (goto-char (point-min))
            (should (equal file (tabulated-list-get-id)))
            (execute-kbd-macro "d")
            (setq diff (current-buffer))
            (with-timeout (6 (ert-fail "Diff timeout"))
              (while emacs-harness-ui--read-ticket (accept-process-output nil .01)))
            (should (derived-mode-p 'diff-mode))
            (should (string-search "+second" (buffer-string)))
            (should buffer-read-only))
        (when (buffer-live-p diff) (kill-buffer diff))
        (kill-buffer inspector)
        (delete-directory tmp t)))))


(ert-deftest ade-room-addressing-and-source-identity ()
  (ade-keys-with-chats
    (let ((emacs-ade-room--views nil) sent room draft)
      (unwind-protect
          (progn
            (dolist (buf (list a b))
              (with-current-buffer buf
                (setq emacs-harness-chat--standard t
                      emacs-harness-chat--session
                      (emacs-harness-acp-open (emacs-harness-acp-agent) default-directory))
                (setf (emacs-harness-acp-session-id emacs-harness-chat--session) (buffer-name)
                      (emacs-harness-acp-session-state emacs-harness-chat--session) t)
                (emacs-ade-report 'done (concat "Reply from " (buffer-name) "\nSecond line") "Agent" 1)))
            (with-current-buffer a (setq emacs-ade--alias "reviewer"))
            (setq emacs-ade--marks (list a b))
            (emacs-ade-room)
            (setq room (current-buffer))
            (should buffer-read-only)
            (should-error (insert "unsafe"))
            (execute-kbd-macro "p")
            (should (eq b (car (emacs-ade-room--event))))
            (with-current-buffer a (emacs-ade-report 'done "Late message" "Agent" 1))
            (emacs-ade-room-refresh)
            (should (eq b (car (emacs-ade-room--event))))
            (execute-kbd-macro "r")
            (setq draft (current-buffer))
            (should (derived-mode-p 'emacs-ade-compose-mode))
            (should (string-prefix-p "@2 > Reply" (buffer-string)))
            (insert "Check this")
            (should (eq a (caaar (emacs-ade--destinations "@reviewer check"))))
            (let ((emacs-ade--addresses '("same" "same")))
              (should-error (emacs-ade--destinations "@same check")))
            (should-error (emacs-ade--destinations "missing address"))
            (should-error (emacs-ade--destinations "@1 @all unknown"))
            (should-error (emacs-ade--destinations "@3 missing"))
            (should (= 2 (length (car (emacs-ade--destinations "@all hello")))))
            (should (= 1 (length (car (emacs-ade--destinations "@1 @1 hello")))))
            (cl-letf (((symbol-function 'emacs-harness-chat-submit)
                       (lambda (chat text) (push (cons chat text) sent)))
                      ((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
              (emacs-ade-send)
              (should-not sent)
              (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
                (let ((session (buffer-local-value 'emacs-harness-chat--session b)))
                  (setf (emacs-harness-acp-session-id session) "new-session")
                  (should-error (emacs-ade-send) :type 'user-error)
                  (should-not sent)
                  (setf (emacs-harness-acp-session-id session) (buffer-name b)))
                (emacs-ade-send)
                (should (equal (mapcar #'car sent) (list b)))
                (should (string-prefix-p "> Reply" (cdar sent))))))
        (dolist (buf (list draft room))
          (when (buffer-live-p buf) (kill-buffer buf)))))))


(ert-deftest ade-message-search-large-transcript-and-private-input ()
  (ade-keys-with-chats
    (with-current-buffer a
      (emacs-harness-chat--insert (concat (make-string 32765 ?a) "RareMatch end\n"))
      (insert "RareMatch in unsent draft"))
    (with-current-buffer b
      (insert "RareMatch in another unsent draft"))
    (emacs-ade-search "RareMatch")
    (let ((results (current-buffer)))
      (unwind-protect
          (progn
            (with-timeout (4 (ert-fail "Search timeout"))
              (while emacs-harness-ui--read-ticket (accept-process-output nil .01)))
            (should (= (length tabulated-list-entries) 1))
            (should-not (string-search "unsent" (buffer-string)))
            (should buffer-read-only)
            (execute-kbd-macro (kbd "RET"))
            (should (eq a (current-buffer)))
            (should (looking-at "RareMatch")))
        (kill-buffer results)))))


(ert-deftest ade-handoff-is-reviewed-and-does-not-send ()
  (ade-keys-with-chats
    (with-current-buffer a
      (emacs-ade-report 'working "Published context" "Agent" 1)
      (insert "Private draft"))
    (with-current-buffer b
      (setq emacs-harness-chat--standard t
            emacs-harness-chat--session
            (emacs-harness-acp-open (emacs-harness-acp-agent) default-directory))
      (setf (emacs-harness-acp-session-id emacs-harness-chat--session) "dest"
            (emacs-harness-acp-session-state emacs-harness-chat--session) t))
    (emacs-ade)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_ choices &rest _) (caar choices)))
              ((symbol-function 'emacs-harness-chat-submit)
               (lambda (&rest _) (ert-fail "Unexpected submission"))))
      (execute-kbd-macro "H")
      (should (derived-mode-p 'emacs-ade-compose-mode))
      (should (eq b (caar emacs-ade--recipients)))
      (should (string-search "Published context" (buffer-string)))
      (should-not (string-search "Private draft" (buffer-string)))
      (kill-buffer (current-buffer)))))

(provide 'emacs-ade-tests)
;;; emacs-ade-tests.el ends here
