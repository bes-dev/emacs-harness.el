EMACS ?= emacs
HARNESS_DIR ?= ../..
FILES = emacs-ade-files.el emacs-ade-state.el emacs-ade-outbox.el emacs-ade-tasks.el emacs-ade-spaces.el emacs-ade-history.el emacs-ade-worktrees.el emacs-ade-room.el emacs-ade-checkpoint.el emacs-ade-review.el emacs-ade.el
BATCH = $(EMACS) -Q --batch -L "$(HARNESS_DIR)" -L .
.PHONY: all compile checkdoc test clean
all: compile checkdoc test
compile: clean
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(FILES)
checkdoc:
	$(BATCH) -l "$(HARNESS_DIR)/scripts/checkdoc.el" $(FILES)
test:
	$(BATCH) -l test/provider-lifetime.el
	$(BATCH) -l test/emacs-ade-tests.el -f ert-run-tests-batch-and-exit
clean:
	rm -f *.elc test/*.elc
