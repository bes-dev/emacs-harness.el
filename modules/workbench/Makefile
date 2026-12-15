EMACS ?= emacs
HARNESS_DIR ?= ../..
FILES  = harness-workbench-extension.el harness-workbench-git.el harness-workbench-live.el harness-workbench-chat.el harness-workbench-validate.el harness-workbench-packages.el \
         harness-workbench-ledger.el harness-workbench-state.el harness-workbench-review.el harness-workbench-charter.el harness-workbench-pipeline.el harness-workbench-undo.el \
         harness-workbench-commands.el harness-workbench-dashboard.el harness-workbench.el

.PHONY: all compile checkdoc test clean

all: compile checkdoc test

compile: clean
	$(EMACS) -Q --batch -L "$(HARNESS_DIR)/lisp" -L . \
	  --eval "(setq byte-compile-error-on-warn t)" \
	  -f batch-byte-compile $(FILES)

checkdoc:
	$(EMACS) -Q --batch -l "$(HARNESS_DIR)/scripts/checkdoc.el" $(FILES)

test:
	$(EMACS) -Q --batch -L "$(HARNESS_DIR)/lisp" -L . -l test/harness-workbench-tests.el \
	  -f ert-run-tests-batch-and-exit

clean:
	rm -f *.elc test/*.elc
