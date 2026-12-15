# Changelog

## Unreleased

- The agent can call a `check` tool during a request. It runs the check
  that decides whether the change is accepted and answers with the verdict,
  so the agent no longer builds a check of its own.
- `workbench-after` takes a library name bare or quoted. Waiting for a
  library that is not installed is reported instead of passing silently.
- A name passed without its quote to `workbench-hook`, `workbench-set`,
  `workbench-add`, `workbench-advice` or a mode switch is reported as that,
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
  indicator and its timer are gone; enable `emacs-harness-activity-mode`.
- The dashboard is a panel of cards beside your work. A request is one
  card with a fact to check at each stage, and it follows the agent
  without taking focus. Extension cards show their keys and use. The
  bottom line lists the keys for the card under the cursor, and sections
  fold with `TAB`.
- `workbench-keep-command` asks for the latest quick command as a
  persistent extension.
- A local ledger counts work done with and without a model. `workbench-usage`
  reports it per week and per extension.
- Every Harness agent is offered what extensions add as the `capabilities`
  tool. Diagnostics list loaded modules, agent tools and pending reviews.
- Split the request pipeline into state, review, undo and charter files.
- Remove runtime mode, command registers, saved session commands, activity
  suggestions, the tab bar trail, the bootstrap script and the
  compatibility layer for the previous module name.

Earlier history is in the Git log.
