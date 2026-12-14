EMACS ?= emacs
HARNESS_DIR ?= ../..
FILES  = workbench-extension.el workbench-git.el workbench-live.el workbench-chat.el workbench-validate.el workbench-packages.el \
         workbench-trail.el workbench-pipeline.el workbench-commands.el workbench-habits.el workbench-dashboard.el workbench.el genie-wish.el genie.el

.PHONY: all compile checkdoc test lint clean

all: compile checkdoc test

compile: clean
	$(EMACS) -Q --batch -L "$(HARNESS_DIR)" -L . \
	  --eval "(setq byte-compile-error-on-warn t)" \
	  -f batch-byte-compile $(FILES)

checkdoc:
	$(EMACS) -Q --batch -l "$(HARNESS_DIR)/scripts/checkdoc.el" $(FILES)

test:
	$(EMACS) -Q --batch -L "$(HARNESS_DIR)" -L . -l test/workbench-tests.el \
	  -f ert-run-tests-batch-and-exit

# Needs network access: installs package-lint from MELPA into a temp dir.
lint:
	$(EMACS) -Q --batch \
	  --eval "(progn \
	    (require 'package) \
	    (setq package-user-dir (make-temp-file \"workbench-lint\" t)) \
	    (push '(\"melpa\" . \"https://melpa.org/packages/\") package-archives) \
	    (package-initialize) \
	    (package-refresh-contents) \
	    (package-install 'package-lint))" \
	  -L "$(HARNESS_DIR)" -L . -l scripts/lint.el -f package-lint-batch-and-exit $(filter-out workbench-extension.el genie.el genie-wish.el,$(FILES))

clean:
	rm -f *.elc test/*.elc
