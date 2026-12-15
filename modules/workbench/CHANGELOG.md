# Changelog

## Unreleased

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
