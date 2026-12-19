# Changelog

## Unreleased

### Every package

- Packages are renamed so that each name is its own prefix: the core is
  `harness`, the applications are `harness-workbench`, `harness-coauthor`,
  `harness-ade` and `harness-wiki`. Every command, option and face follows:
  `emacs-harness-*` is `harness-*`, `workbench-*` is `harness-workbench-*`,
  `coauthor-*` is `harness-coauthor-*`, `emacs-ade-*` is `harness-ade-*`.
  Module keys for `harness-use` stay `workbench`, `coauthor`, `ade` and
  `wiki`. Saved data keeps its place on disk.
- The core lives in `lisp/`. Put that directory on `load-path`.
- Everything uses the MIT license. Workbench and Coauthor used Apache-2.0.
- In a chat, context is inspected with `C-c C-i` and the view is hidden
  with `C-c C-q`. `C-c i` and `C-c q` belong to the user by convention.
  Coauthor inspects with `C-c C-i` too.
- Agents are free by default, and one core option, `harness-permissions`,
  limits them per application: `:tools` narrows the tools, `:confirm t`
  asks before risky Lisp. Before, Coauthor allowed four tools, Wiki three,
  and risky Lisp was always asked about. `risky-code` left
  `harness-workbench-confirm`; `(workbench :confirm t)` replaces it.
- An agent's requests for leave to make a tool call are answered by
  `harness-permissions`: allowed unless a rule says otherwise. New keys:
  `:deny` and `:ask` take rules by kind or by regexp on what the call
  does, and `:mcp` gives the agent more MCP servers. `C-c C-t` trusts a
  chat, so asking turns into allowing; denials stay.
- The `show` tool puts progress, steps, tables, Markdown and diffs on a
  canvas below the chat, updated in place, with buttons and comments
  that go back to the agent as a review.
- Markdown tables align as they arrive, local images show, and `M-w`
  without a region copies the link, code block or table cell at point.
  `C-y` attaches an image from the clipboard.
- `harness-acp-incoming-functions` and `harness-acp-outgoing-functions`
  let packages handle or change protocol messages, and
  `harness-acp-log-mode` records them. Agent text loses control and
  bidirectional override characters.
- The line under a turn says how much of the context it holds.
- `make lint` runs package-lint over all five packages.
- The file that migrated chats from before the first release is gone.

### ADE

- ADE no longer claims `C-c h`, a key Emacs reserves for users:
  `harness-ade-navigation-mode` only shows the waiting count. Bind
  `harness-ade-map` yourself; the guides use `C-c a`.
- The board (`O`) shows every live agent as a card with its state, turn
  time, model, check and canvas. `M` gives one task to several agents in
  their own worktrees, the board compares what each changed, and `t`
  commits and merges the best one.
- `harness-ade-check-command` checks a turn that edited files and drafts
  a failure back for the agent.
- Opening the sidebar first in a session offers to reopen the chats from
  last time (`harness-ade-restore-on-start`).
- The sidebar shows each chat's turn time and model;
  `harness-ade-worktree-arguments` adds arguments to `git worktree add`.

### Wiki

- The reader aligns Markdown tables, links in cells included, without
  changing the file.
- The chat agent works in the wiki folder with all its own tools instead of
  three read-only ones; `wiki_write` saves a page by ID without opening it.

### Workbench

- The agent can call a `check` tool during a request. It runs the check
  that decides whether the change is accepted and answers with the verdict,
  so the agent no longer builds a check of its own.
- `harness-workbench-after` takes a library name bare or quoted. Waiting for a
  library that is not installed is reported instead of passing silently.
- A name passed without its quote to `harness-workbench-hook`, `harness-workbench-set`,
  `harness-workbench-add`, `harness-workbench-advice` or a mode switch is reported as that,
  with an example of the right form.
- A failed extension is reported with its file and the next step for a
  missing library, function or variable. Every failed extension is listed,
  not only the first.
- The panel shows more than the configuration. Decisions waiting in other
  Harness views are one key away. A folded section lists the global modes,
  per-key functions, timers and packages in effect, each with its origin.
  Another keeps how the earlier requests of the session ended.
- Use is counted for every command an extension's file defines, however it
  is run, and not only for the keys it binds.
- A request the agent could not finish is reported as failed. It used to
  read as an answer that changed no files.
- Line numbers switched on everywhere stay out of the panel.
- Review can try a change: `t` switches pending extensions on in the
  running session before anything is committed. Rejecting takes them back.
- Undo keeps published history. A commit the upstream branch already has
  is undone by a new commit. Local commits are still removed.
- The dashboard lists the unmanaged files the configuration loads and can
  ask the agent to adopt one as reversible extensions.
- Diagnostics report on the editor: startup time, work on every key,
  failed and overlapping extensions and recent warnings.
- The manual is generated from the effects enabled extensions recorded.
- Progress is published as Harness activity. The private mode line
  indicator and its timer are gone; enable `harness-activity-mode`.
- The dashboard is a panel of cards beside your work. A request is one
  card with a fact to check at each stage, and it follows the agent
  without taking focus. Extension cards show their keys and use. The
  bottom line lists the keys for the card under the cursor, and sections
  fold with `TAB`.
- `harness-workbench-keep-command` asks for the latest quick command as a
  persistent extension.
- A local ledger counts work done with and without a model. `harness-workbench-usage`
  reports it per week and per extension.
- Every Harness agent is offered what extensions add as the `capabilities`
  tool. Diagnostics list loaded modules, agent tools and pending reviews.
- Split the request pipeline into state, review, undo and charter files.
- Remove runtime mode, command registers, saved session commands, activity
  suggestions, the tab bar trail, the bootstrap script and the
  compatibility layer for the previous module name.

Earlier history is in the Git log.
