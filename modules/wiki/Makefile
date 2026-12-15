EMACS ?= emacs
HARNESS_DIR ?= ../..
FILES = harness-wiki-index.el harness-wiki-graph.el harness-wiki.el harness-wiki-edit.el harness-wiki-reader.el harness-wiki-chat.el harness-wiki-move.el
BATCH = $(EMACS) -Q --batch -L "$(HARNESS_DIR)/lisp" -L .
.PHONY: all compile checkdoc test clean
all: compile checkdoc test
compile:
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(FILES)
checkdoc:
	$(BATCH) -l "$(HARNESS_DIR)/scripts/checkdoc.el" $(FILES)
test:
	$(BATCH) -l test/harness-wiki-tests.el -f ert-run-tests-batch-and-exit
clean:
	rm -f *.elc test/*.elc
