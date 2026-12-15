EMACS ?= emacs
FILES = emacs-harness-task.el emacs-harness-archive.el emacs-harness-review.el emacs-harness-delivery.el emacs-harness-anchor.el emacs-harness-acp.el emacs-harness-follow.el emacs-harness-live.el \
        emacs-harness-tools.el emacs-harness-ui.el emacs-harness-jobs.el emacs-harness-markdown.el emacs-harness-table.el emacs-harness-graph.el emacs-harness-inspect.el emacs-harness-events.el \
        emacs-harness-chat-state.el emacs-harness-transcript.el emacs-harness-chat-session.el emacs-harness-chat.el \
        emacs-harness-sessions.el emacs-harness.el

.PHONY: all compile checkdoc test clean
all: compile checkdoc test

compile: clean
	$(EMACS) -Q --batch -L . --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(FILES)

checkdoc:
	$(EMACS) -Q --batch -L . -l scripts/checkdoc.el $(FILES)

test:
	$(EMACS) -Q --batch -L . -l test/emacs-harness-job-tests.el -l test/emacs-harness-tests.el -l test/emacs-harness-ui-tests.el -l test/emacs-harness-keyboard-tests.el -l test/emacs-harness-chat-tests.el -f ert-run-tests-batch-and-exit

clean:
	rm -f *.elc test/*.elc

MODULES = ade workbench coauthor wiki
.PHONY: modules workspace integration lint smoke
modules: all
	@set -e; for module in $(MODULES); do \
	  $(MAKE) -C "modules/$$module" HARNESS_DIR="$(CURDIR)" all; \
	done

smoke:
	HARNESS_MODULES="$(MODULES)" $(EMACS) -Q --batch -L . -l test/architecture.el
	HARNESS_MODULES="$(MODULES)" $(EMACS) -Q --batch -L . -l test/lifetime.el
	$(EMACS) -Q --batch -L . -l examples/harness-example.el --eval '(dolist (f (quote (emacs-harness-chat emacs-harness-tools emacs-harness-ui emacs-ade coauthor workbench harness-wiki))) (when (featurep f) (error "Eager dependency %s" f)))'
	@set -e; for module in $(MODULES); do \
	  $(EMACS) -Q --batch -L . -l emacs-harness --eval "(emacs-harness-use '$$module)"; \
	done

.PHONY: latency soak
latency:
	python3 scripts/keyboard-load.py --worker --ade modules/ade --peers 4 --width 80 --max-p95-ms 100
	python3 scripts/keyboard-load.py --ade modules/ade --peers 3 --width 140 --max-p95-ms 100

soak:
	$(EMACS) -Q --batch -L . -l scripts/soak.el

integration:
	$(EMACS) -Q --batch -L . -l test/independent.el
	$(EMACS) -Q --batch -L . -L modules/ade -L modules/wiki -l scripts/task-flow.el
	cd modules/coauthor && python3 scripts/acp.py --with-workbench --wiki
	cd modules/coauthor && python3 scripts/acp.py --with-workbench --wiki --worker
	python3 modules/ade/scripts/restart.py

workspace: modules
	$(MAKE) smoke
	$(MAKE) integration

lint:
	$(MAKE) -C modules/workbench HARNESS_DIR="$(CURDIR)" lint
