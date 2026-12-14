EMACS ?= emacs
FILES = emacs-harness-acp.el emacs-harness-follow.el emacs-harness-live.el \
        emacs-harness-tools.el emacs-harness-markdown.el emacs-harness-chat.el \
        emacs-harness-sessions.el emacs-harness.el

.PHONY: all compile checkdoc test clean
all: compile checkdoc test

compile: clean
	$(EMACS) -Q --batch -L . --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(FILES)

checkdoc:
	$(EMACS) -Q --batch -L . -l scripts/checkdoc.el $(FILES)

test:
	$(EMACS) -Q --batch -L . -l test/emacs-harness-tests.el -f ert-run-tests-batch-and-exit

clean:
	rm -f *.elc test/*.elc

GENIE_DIR ?= ../genie.el
COAUTHOR_DIR ?= $(if $(wildcard ../coauthor.el/Makefile),../coauthor.el,../scribe.el)
.PHONY: workspace
workspace: all
	$(MAKE) -C "$(GENIE_DIR)" HARNESS_DIR="$(CURDIR)" all
	$(MAKE) -C "$(COAUTHOR_DIR)" HARNESS_DIR="$(CURDIR)" all
	cd "$(COAUTHOR_DIR)" && HARNESS_DIR="$(CURDIR)" GENIE_PATH="$(abspath $(GENIE_DIR))" python3 research_notes/flow-audit/acp.py --with-genie
