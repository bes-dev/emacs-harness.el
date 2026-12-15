EMACS ?= emacs
HARNESS_DIR ?= ../..
FILES  = harness-coauthor-notes.el harness-coauthor-text.el harness-coauthor-agent.el \
         harness-coauthor-margin.el harness-coauthor.el
STRAIGHT_BUILD ?= $(HOME)/.emacs.d/straight/build
LOAD_PATH_EVAL = (when (file-directory-p "$(STRAIGHT_BUILD)") \
  (dolist (d (directory-files "$(STRAIGHT_BUILD)" t "^[^.]")) \
    (when (file-directory-p d) (add-to-list (quote load-path) d))))

.PHONY: all compile checkdoc test clean

all: compile checkdoc test

compile: clean
	$(EMACS) -Q --batch -L "$(HARNESS_DIR)/lisp" -L . \
	  --eval '$(LOAD_PATH_EVAL)' \
	  --eval '(setq byte-compile-error-on-warn t)' \
	  -f batch-byte-compile $(FILES)

checkdoc:
	$(EMACS) -Q --batch \
	  --eval "(progn (require 'checkdoc) (setq sentence-end-double-space t) \
	    (let ((failed nil)) \
	      (dolist (f command-line-args-left) \
	        (with-current-buffer (find-file-noselect f) \
	          (let ((checkdoc-diagnostic-buffer \"*checkdoc*\")) \
	            (when (get-buffer \"*checkdoc*\") (kill-buffer \"*checkdoc*\")) \
	            (checkdoc-current-buffer t) \
	            (when-let* ((b (get-buffer \"*checkdoc*\"))) \
	              (with-current-buffer b \
	                (when (string-match-p \"^[^*[:space:]].*:[0-9]+:\" (buffer-string)) \
	                  (princ (buffer-string)) (setq failed t))))))) \
	      (when failed (kill-emacs 1))))" \
	  $(FILES)

test:
	$(EMACS) -Q --batch -L "$(HARNESS_DIR)/lisp" -L . \
	  --eval '$(LOAD_PATH_EVAL)' \
	  -l test/harness-coauthor-tests.el \
	  -f ert-run-tests-batch-and-exit

clean:
	rm -f *.elc test/*.elc
