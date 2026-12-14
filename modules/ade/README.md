# Emacs ADE

A keyboard workspace for live agent conversations. This is a standalone
application on top of Emacs Harness 0.2.0. Harness, Genie and Coauthor
can all run without it. Loading ADE attaches an activity observer.
It does not start agents until you open a chat or request a restore.

## Start

Install [Emacs Harness](../../README.md#install), then evaluate

```elisp
(require 'emacs-harness)
(emacs-harness-use 'ade)
(emacs-ade-navigation-mode 1)    ; optional C-c h prefix
(emacs-ade)
```

The prefix is optional. For a different key, bind `emacs-ade-map` yourself.
Use `M-x emacs-ade` for the sidebar. `C-c C-l` opens it in Harness chat
and Coauthor when ADE is loaded. Without ADE that command switches buffers.

| Key after C-c h | Action |
|---|---|
| b | Focus the sidebar or return |
| a | Visit the longest waiting view |
| k | Search live chats and recent excerpts |
| n | New named project chat |
| 1 … 9 | Visit a numbered conversation |
| [ / ] | Previous / next conversation |
| r | Restore the last workspace |
| w | Worktree manager |

In the sidebar, `n/p` move, `RET` visits, `a` jumps to attention,
`s` searches, `y` answers a question, `x` stops one task with confirmation,
`?` lists actions, and `q` returns. `N` creates a chat in a directory.
Live documents and reviews can also appear here without granting them
any additional tools.

## Groups and messages

Mark chats with `m`. `G` switches between all projects and the marked feed.
Use `S` to name or replace the selection, `L` to reopen a saved group and
`D` to delete a group without deleting its chats. Use `r` on an excerpt to
stage a quote in its original conversation.

`B` opens a separate draft for the marked chats. The header names the
destinations. `C-c C-k` hides the draft and keeps it in memory.
`C-c C-c` asks for confirmation, rechecks identities and availability,
then submits the same plain text once to each selected chat. This works
across projects. Review the recipient list and content before sending.
A changed session, running request or pending attachment blocks the send.
Only standard project chats and chats managed here can participate.
An agent's eventual failure is independent of the other recipients.
There is no automatic forwarding of other agents' replies or retries.

## Persistence

Metadata lives in `user-emacs-directory/emacs-ade/workspace.eld` by
default. Set `emacs-ade-state-file` to nil before loading ADE for an
ephemeral workspace. The file is local plain data with private permissions.
Only use a trusted workspace file. It records project paths, stable chat
IDs, session IDs, groups, managed worktree paths and the last open chats.
The ACP agent retains its own conversation history.

On startup the sidebar loads metadata only. Use `R` for one chat, `L` for a
group, or `U` for the last workspace. Restoring opens new agent processes
and asks for session replay. It never resubmits old prompts. You can opt
into this explicitly in your configuration:

```elisp
(add-hook 'emacs-startup-hook #'emacs-ade-restore-workspace)
```

Normal exit saves the open set. `M-x emacs-ade-save-workspace` checkpoints
it on demand. Set `emacs-ade-save-drafts` to t to include unsent individual
chat text. This is off by default. Broadcast drafts, attachments, active
processes, window geometry and pending actions are not restored. The live
feed keeps at most 200 excerpts, each up to 240 characters. Replay can
populate it from recent history. `M-x emacs-ade-forget-chat` removes a
local shortcut and its group memberships without deleting the agent log.

## Git worktrees

In the sidebar use `W` to list worktrees of the selected project.
Select the main repository as the starting location when managing
other trees. `+` creates a new branch at HEAD and a linked worktree in
a new directory. `C-u +` attaches an existing local branch. `RET` opens
Dired, `c` opens a chat in that worktree, and `g` refreshes the list.

`d` requires confirmation and only removes a managed, clean linked tree
on its recorded branch. The worker checks for locked worktrees, tracked
changes, untracked and ignored files. Close chats and visited files in
that tree first. Git removal uses no force flag and retains the branch.
A worktree separates working files, not process privileges.

## Verify

Run in `modules/ade` from the monorepo.

```sh
make all
python3 scripts/restart.py
python3 scripts/workspace-demo.py --check
python3 scripts/workspace-demo.py --gui --check
```

The restart check uses two fresh Emacs processes, real elmee and a local
HTTP fixture in a temporary HOME. The keyboard demo uses four local ACP
fixtures. Omit `--check` to explore it manually. Use `HARNESS_DIR` to
override the path to the core checkout.

[Сравнение с Herdr и Orca](docs/agent-workspaces.ru.md) · [MIT](LICENSE)
