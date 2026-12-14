;;; harness-wiki-tests.el --- Disposable vault scenarios -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

(require 'ert)
(require 'harness-wiki-chat)

(defmacro wiki-test (&rest body)
  (declare (indent 0))
  `(let* ((root (file-name-as-directory (make-temp-file "wiki-test" t)))
          (harness-wiki-directory root) (user-emacs-directory root)
          (harness-wiki--graphs (make-hash-table :test #'equal)))
     (save-window-excursion
       (unwind-protect
           (progn
             (dolist (item '(("index" . "# Home\n[[guide]] [[missing]] [[duplicate]]")
                             ("projects/lab/index" . "Intro\n<!-- toc:start -->\nOld\n<!-- toc:end -->\nEnd")
                             ("projects/lab/context" . "## Open questions\n- Why?\n## Decisions\n- Yes\n")
                             ("projects/lab/doc/guide" . "---\ntitle: Guide\naliases: [manual]\ntags:\n - sample\nsources: [raw/book/]\nupdated: 2020-01-01\n---\n# Guide\n## Steps\n- [ ] Plan\n~~~\n[[ignore]]\n~~~\n")
                             ("projects/lab/duplicate" . "A")
                             ("resources/demo/duplicate" . "B")
                             ("raw/book/_map" . "Summary")
                             ("raw/book/01" . "secret")
                             ("chats/hidden" . "secret")
                             ("archive/hidden" . "secret")))
               (let ((file (concat root (car item) ".md")))
                 (make-directory (file-name-directory file) t)
                 (write-region (cdr item) nil file nil 'silent)))
             (puthash root (harness-wiki--build
                            root (harness-wiki-index--scan root nil harness-wiki-agenda-headings))
                      harness-wiki--graphs)
             ,@body)
         (dolist (buf (buffer-list))
           (with-current-buffer buf
             (when (equal root harness-wiki-root)
               (set-buffer-modified-p nil)
               (kill-buffer buf))))
         (delete-directory root t)))))

(ert-deftest wiki-graph-and-privacy ()
  (wiki-test
    (let ((g (harness-wiki-current)))
      (should (= (hash-table-count (harness-wiki-graph-pages g)) 8))
      (should (= (length (harness-wiki-graph-agenda g)) 3))
      (should (equal (harness-wiki-targets "manual") '("projects/lab/doc/guide")))
      (should (equal (plist-get (harness-wiki-page "projects/lab/doc/guide") :tags) '("sample")))
      (should (equal (gethash "raw/book/_map" (harness-wiki-graph-back g)) '("projects/lab/doc/guide")))
      (should (equal (mapcar #'caddr (harness-wiki-graph-issues g)) '("Missing" "Ambiguous" "Orphan" "Orphan" "Stale")))
      (should-not (harness-wiki-index--search root '("secret") nil))
      (make-symbolic-link root (concat root "projects/out"))
      (dolist (id '("projects/out/index" "projects/../index" "chats/hidden" "archive/hidden" "/tmp/index"))
        (should-error (harness-wiki-index-safe root id))))))

(ert-deftest wiki-keys-links-and-undo ()
  (wiki-test
    (harness-wiki)
    (execute-kbd-macro (kbd "RET"))
    (should (equal harness-wiki--view '(agenda)))
    (execute-kbd-macro "l")
    (should (equal harness-wiki--view '(home)))
    (harness-wiki-goto "index")
    (goto-char (point-max))
    (insert "\n[[manual#Steps|label]]")
    (harness-wiki-follow)
    (should (looking-at "## Steps"))
    (forward-line)
    (harness-wiki-toggle-task)
    (should (looking-at "- \\[x\\]"))
    (harness-wiki-toc)
    (should (string-prefix-p "Intro\n<!-- toc:start -->\n" (buffer-string)))
    (should (string-suffix-p "<!-- toc:end -->\nEnd" (buffer-string)))
    (should (buffer-modified-p))
    (harness-wiki-goto "raw/book/01")
    (should buffer-read-only)))

(ert-deftest wiki-capture-is-a-draft ()
  (wiki-test
    (harness-wiki--create "projects/lab" "notes" "Sample note" "An observation")
    (should-not (file-exists-p buffer-file-name))
    (should (string-search "An observation" (buffer-string)))
    (should-error (harness-wiki--create "projects/lab" "notes" "Sample note"))
    (should-error (harness-wiki--create "projects/lab" ".." "Outside"))))

(ert-deftest wiki-chat-is-lazy ()
  (wiki-test
    (let ((chat (harness-wiki-chat-buffer)))
      (should (eq chat (harness-wiki-chat-buffer)))
      (with-current-buffer chat
        (should (equal (mapcar (lambda (x) (plist-get x :name)) emacs-harness-chat--tools)
                       '("wiki_search" "wiki_read")))
        (should-not (emacs-harness-acp-session-id emacs-harness-chat--session))))))

(ert-deftest wiki-search-background ()
  (wiki-test
    (harness-wiki-search "secret")
    (harness-wiki-search "Plan")
    (with-timeout (6 (ert-fail "Timeout"))
      (while harness-wiki--query (accept-process-output nil .01)))
    (should (equal (cadr harness-wiki--view) "Plan"))
    (should (equal (cadr (harness-wiki--target)) "projects/lab/doc/guide"))))


(ert-deftest wiki-saving-updates-the-graph ()
  (wiki-test
    (harness-wiki-goto "projects/lab/doc/guide")
    (should-not coauthor-agent-allow-materials)
    (goto-char (point-min))
    (search-forward "Plan")
    (harness-wiki-toggle-task)
    (let ((make-backup-files nil)) (save-buffer))
    (with-timeout (6 (ert-fail "Index timeout"))
      (while (gethash root harness-wiki--requests) (accept-process-output nil .01)))
    (let ((g (harness-wiki-current)))
      (should (= 2 (length (harness-wiki-graph-agenda g))))
      (should (equal (format-time-string "%F")
                     (plist-get (harness-wiki-page (harness-wiki-id)) :updated))))))

(ert-deftest wiki-late-search-does-not-replace-agenda ()
  (wiki-test
    (let (complete cancelled)
      (cl-letf (((symbol-function 'emacs-harness-job)
                 (lambda (_lib _fn _args done)
                   (setq complete done)
                   (lambda () (setq cancelled t)))))
        (harness-wiki-search "Plan")
        (harness-wiki-agenda)
        (should cancelled)
        (funcall complete nil nil)
        (should (equal harness-wiki--view '(agenda)))))))

(ert-deftest wiki-side-view-visits-a-heading ()
  (wiki-test
    (harness-wiki-goto "projects/lab/doc/guide")
    (let ((doc (current-buffer)))
      (harness-wiki-related)
      (should (derived-mode-p 'harness-wiki-mode))
      (harness-wiki-next)
      (harness-wiki-visit)
      (should (eq doc (current-buffer)))
      (should (looking-at "## Steps")))))
