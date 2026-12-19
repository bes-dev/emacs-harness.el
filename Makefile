EMACS ?= emacs
FILES = lisp/harness-task.el lisp/harness-archive.el lisp/harness-review.el lisp/harness-delivery.el lisp/harness-anchor.el lisp/harness-acp.el lisp/harness-follow.el lisp/harness-permissions.el lisp/harness-live.el \
        lisp/harness-tools.el lisp/harness-ui.el lisp/harness-jobs.el lisp/harness-markdown.el lisp/harness-canvas.el lisp/harness-table.el lisp/harness-graph.el lisp/harness-inspect.el lisp/harness-events.el \
        lisp/harness-chat-state.el lisp/harness-transcript.el lisp/harness-chat-session.el lisp/harness-chat.el \
        lisp/harness-sessions.el lisp/harness.el

.PHONY: all compile checkdoc test clean
all: compile checkdoc test

compile: clean
	$(EMACS) -Q --batch -L lisp --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(FILES)

checkdoc:
	$(EMACS) -Q --batch -L lisp -l scripts/checkdoc.el $(FILES)

test:
	$(EMACS) -Q --batch -L lisp -l test/harness-job-tests.el -l test/harness-tests.el -l test/harness-ui-tests.el -l test/harness-keyboard-tests.el -l test/harness-chat-tests.el -f ert-run-tests-batch-and-exit

clean:
	rm -f *.elc test/*.elc

MODULES = ade workbench coauthor wiki
.PHONY: modules workspace integration lint smoke
modules: all
	@set -e; for module in $(MODULES); do \
	  $(MAKE) -C "modules/$$module" HARNESS_DIR="$(CURDIR)" all; \
	done

smoke:
	HARNESS_MODULES="$(MODULES)" $(EMACS) -Q --batch -L lisp -l test/architecture.el
	HARNESS_MODULES="$(MODULES)" $(EMACS) -Q --batch -L lisp -l test/lifetime.el
	$(EMACS) -Q --batch -L lisp -l examples/harness-example.el --eval '(dolist (f (quote (harness-chat harness-tools harness-ui harness-ade harness-coauthor harness-workbench harness-wiki))) (when (featurep f) (error "Eager dependency %s" f)))'
	@set -e; for module in $(MODULES); do \
	  $(EMACS) -Q --batch -L lisp -l harness --eval "(harness-use '$$module)"; \
	done

.PHONY: latency soak
latency:
	python3 scripts/keyboard-load.py --worker --ade modules/ade --peers 4 --width 80 --max-p95-ms 100
	python3 scripts/keyboard-load.py --ade modules/ade --peers 3 --width 140 --max-p95-ms 100

soak:
	$(EMACS) -Q --batch -L lisp -l scripts/soak.el

integration:
	$(EMACS) -Q --batch -L lisp -l test/independent.el
	$(EMACS) -Q --batch -L lisp -L modules/ade -L modules/wiki -l scripts/task-flow.el
	cd modules/coauthor && python3 scripts/acp.py --with-workbench --wiki
	cd modules/coauthor && python3 scripts/acp.py --with-workbench --wiki --worker
	python3 modules/ade/scripts/restart.py

workspace: modules
	$(MAKE) smoke
	$(MAKE) integration

# Needs network access: installs package-lint from MELPA into a temp dir.
lint:
	$(EMACS) -Q --batch -l scripts/lint.el
