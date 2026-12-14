---
name: emacs-harness
description: Build, debug or review Emacs Lisp modules on Emacs Harness, including ACP sessions, scoped MCP tools, keyboard workflows, streaming chat, ADE, Workbench, Wiki and Coauthor. Use for extension design, integration questions, tests and performance regressions.
---

# Develop an Emacs Harness module

Resolve this skill through symlinks. The checkout is three directories above this file. From the skill directory run `python3 scripts/docs.py list` for current guides, `python3 scripts/docs.py search "emacs-harness-tool"` for matching documentation and source lines, or `python3 scripts/docs.py read docs/ui-cookbook.md` for a complete guide. From another working directory use the absolute path to the script. Install by linking this whole directory into an agent's skills directory so its checkout stays available.

1. Start with [the API overview](../../../README.md) and [minimal command](../../../examples/harness-example.el). Verify signatures against this checkout and its ERT tests. Identify the owner, buffer, lifetime, command, authorized context and cancellation behavior.
2. Choose a single turn for isolated requests, a bound module for an ordered document queue or the shared chat for conversations. Load only required features. Keep domain state and bindings in the consumer. Reuse shared primitives when their contracts match.
3. For editor actions trace the session in emacs-harness-acp.el, tool declaration in emacs-harness-tools.el and location in emacs-harness-live.el. Expose a narrow tool list, validate the target again on delivery and reject stale edits. Keep user documents out of fixtures and logs.
4. For interactive changes read the [cookbook](../../../docs/ui-cookbook.md). Preserve focus, mark, draft and undo across simulated arrivals. Bound filter work, batch presentation and send expensive operations to emacs-harness-jobs.el. Check cleanup on kill, cancellation and retry. Use the [keyboard API](../../../docs/ui-cookbook.md#keyboard-api) for read-only lists, prefix menus, context actions and cancellable view reads. Run `python3 scripts/keyboard-tour.py` in a terminal and add `--gui` on a graphical system.
   Reuse `emacs-harness-table-open` for owned lists, `emacs-harness-anchor-capture` and `emacs-harness-anchor-resolve-many` for persisted text positions, and `emacs-harness-delivery-watch` for outcomes. Keep programmatic turns separate from pending chat attachments with `emacs-harness-chat-submit-isolated`.
   Follow the [architecture map](../../../docs/architecture.md). Use one editable suffix per chat and the [shared UI contracts](../../../docs/ui-cookbook.md#47-compose-inspect-and-review). Test late output with a multiline draft, a selection and a second window reading history.
   For [durable drafts, history and tasks](../../../docs/ui-cookbook.md#durable-drafts-history-and-tasks), keep user text opt-in, separate local sources from prompts and verify interrupted delivery with `python3 modules/ade/scripts/restart.py`.
   For [directed graphs](../../../docs/ui-cookbook.md#directed-graphs) use `emacs-harness-graph-open`. Test navigation in `scripts/task-flow.el` and preserve background delivery when changing ADE workspace views.
   Use the [preview and focus contract](../../../docs/ui-cookbook.md#preview-and-focus) for new views. Run `make latency` for input changes and [profile long sessions](../../../docs/ui-cookbook.md#repeatable-load-checks) when changing transcript retention.
5. Follow the closest complete consumer.
   - [ADE](../../../modules/ade/README.md) and [workshop](../../../modules/ade/docs/agent-workspaces.md) for multi-agent attention, worktrees, recovery and PTY measurements.
   - [Workbench](../../../modules/workbench/README.md) for validation, reversible actions and Git review.
   - [Coauthor](../../../modules/coauthor/README.md) for anchored proposals, draft input and explicit review.
   - [Wiki](../../../modules/wiki/README.md) for asynchronous indexing, local navigation, read-only chat tools and optional module composition.
   Preserve the dependency boundaries in `test/architecture.el`. Use the shared row mode for native tables. Check provider teardown in `test/lifetime.el`. Compare incremental Wiki updates against a clean build after link or metadata changes.
6. Run targeted ERT cases and the consumer Makefile. From the checkout root run `make modules smoke` on Emacs 30.1+, or `make MODULES="ade workbench" modules smoke` on 28–29. With elmee and Python available run `make workspace` against disposable providers. Report tested versions, failures and any untested GUI or live-provider assumptions.
