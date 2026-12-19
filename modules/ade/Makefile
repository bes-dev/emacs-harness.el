EMACS ?= emacs
HARNESS_DIR ?= ../..
FILES = harness-ade-files.el harness-ade-state.el harness-ade-outbox.el harness-ade-tasks.el harness-ade-spaces.el harness-ade-history.el harness-ade-worktrees.el harness-ade-room.el harness-ade-checkpoint.el harness-ade-check.el harness-ade-board.el harness-ade-review.el harness-ade.el
BATCH = $(EMACS) -Q --batch -L "$(HARNESS_DIR)/lisp" -L .
.PHONY: all compile checkdoc test clean
all: compile checkdoc test
compile: clean
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(FILES)
checkdoc:
	$(BATCH) -l "$(HARNESS_DIR)/scripts/checkdoc.el" $(FILES)
test:
	$(BATCH) -l test/provider-lifetime.el
	$(BATCH) -l test/harness-ade-tests.el -f ert-run-tests-batch-and-exit
clean:
	rm -f *.elc test/*.elc
