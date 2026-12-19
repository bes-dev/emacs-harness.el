# Emacs ADE

A keyboard workspace for live agent conversations. This is a standalone
application on top of Emacs Harness 0.3.0. Harness, Workbench and Coauthor
can all run without it. Loading ADE attaches an activity observer.
It does not start agents until you open a chat or request a restore.

## Start

Install [Emacs Harness](../../README.md#install), then evaluate

```elisp
(require 'harness)
(harness-use 'ade)
(global-set-key (kbd "C-c a") harness-ade-map)
(harness-ade-navigation-mode 1)    ; optional: waiting count in the mode line
(harness-ade)
```

ADE claims no global key: choose the prefix yourself. The examples use `C-c a`.
Use `M-x harness-ade` for the sidebar. `C-c C-l` opens it in Harness chat
and Coauthor when ADE is loaded. Without ADE that command switches buffers.

| Key after C-c a | Action |
|---|---|
| O | Board of every agent |
| M | Give one task to several agents |
| o | Toggle workspace layout |
| z | Manage named workspaces |
| s | Save the current layout for this workspace |
| j | Open the task board |
| h | Search retained messages |
| P | Customize storage settings |
| v | Open the review center |
| i | Inspect the current or selected conversation |
| f / d | Files / Git status |
| G | Select a numbered group |
| ! | Inspect pending and incomplete group messages |
| ? | Workspace actions |
| b | Focus the sidebar or return |
| a | Visit the longest waiting view |
| k | Search live chats and recent excerpts |
| / | Full-text search across open chat transcripts |
| t | Open a room for the marked chats or current project |
| n | New named project chat |
| 1 … 9 | Visit a numbered conversation |
| [ / ] | Previous / next conversation |
| r | Restore the last workspace |
| w | Worktree manager |

In the sidebar, `n/p` move, `RET` visits, `a` jumps to attention,
`s` searches, `y` answers a question, `x` stops one task with confirmation,
`?` lists actions, and `q` returns. `N` creates a chat in a directory,
`O` opens the board and `M` starts attempts.
Live documents and reviews can also appear here without granting them
any additional tools.

With the example prefix, `C-c a T` submits a background task to the
current project chat. It includes the active selection and preserves
the existing draft. This command works without loading Workbench.

## Board

`O` in the sidebar, or `C-c a O`, opens the board in the main window:
one card per live agent with its state, turn time, model, last check,
latest activity and what it shows on its canvas. It updates as agents
work. `n` and `p` move between agents, `RET` opens one, `y` answers it,
`x` stops it, `d` shows its changes and `a` goes to the one waiting
longest. `?` lists every action.

`M` gives one task to several agents. Each gets a new branch
`attempt/…` and a worktree beside the repository, in `REPO.attempts/`,
and starts at once. The board shows the attempts side by side: state,
lines added and removed and files touched since the start, and how
their check ended. `t` on the best one commits what it changed and
merges its branch into the repository, after you confirm. The other
worktrees stay until you remove them with `W`. Attempts are kept for
the session; after a restart their chats are restored, but not the
comparison.

## Review center

Use `C-c a v`, or `V` in the sidebar.
The lowercase sidebar key `v` still opens the archive. The queue includes
pending questions, failed requests, ambiguous anchors, incomplete deliveries,
Workbench extensions under review, proposed Coauthor edits and files reported by
chat tools. These entries come from live buffers. Tool reports may differ
from the actual Git status. Use the project changes view to inspect Git.

Press `f` to choose a category, `SPC` to preview, `RET` to visit the
source, `g` to refresh and `q` to leave. The source checks identity again
on entry. Opening a row never submits a reply, retries a delivery or
applies a change. Make the decision in the owning interface. For a
pending question press `C-c C-y` there. For a group draft use `C-c C-s`.
Opening the review center again resets its category filter.

Use `i` on a sidebar conversation to see the local context inspector.

## Working across projects

The examples below use the optional `C-c a` prefix. A custom prefix
such as `C-c a` works identically. Use `?` immediately after the prefix
for the module menu or inside any list for contextual actions.

Press `C-c a o` from the buffer you are working on. On a wide frame the
sidebar opens on the left and the file inspector on the right, with focus
in the main window. On narrower frames ADE prioritizes the current buffer.
The sidebar moves below when a side column would crowd the document.
Press the same sequence again to hide the side windows. The layout follows
Emacs display rules. Set `harness-ade-keep-sidebar` to nil to leave the sidebar
when visiting a conversation even in a wide frame.

| In the sidebar | Action |
|---|---|
| `TAB` / `P` | Fold the selected project / pin it above the rest |
| `e` | Set a workspace label, or enter an empty label to reset |
| `A` / `v` | Archive or restore the live conversation / show the archive shelf |
| `z` / `C-u 5 z` | Snooze attention for ten or five minutes. Repeat to wake |
| `t` | Replace marks with the current directory's live, unarchived chats and show their feed |
| `/` or `s` | Search live views and recent excerpts |
| `f` / `d` | Browse project files / show local Git status |
| `W` | Manage worktrees |

The sidebar uses your alias first, then the module label, then the buffer
name. For example, a Wiki conversation appears under **Wiki** while its
agent keeps a dedicated working directory. Renaming a conversation with
`e` leaves its session and draft recipients intact.

The archive hides a live row without killing its process. Outstanding
attention still appears unless snoozed. Archived chats remain reachable
through search. Managed chat labels, archive flags, pins and folds are
saved with the local workspace. Snooze timers end with the buffer.
Use `C-c a G` and a digit to select one of the first nine saved groups.
Plain digits still visit individual conversations.

### Files and changes

Use `C-c a f` or `C-c a d` directly from a project buffer. A batch worker
reads the Git root, tracked files and untracked paths. Outside Git the
inspector lists the current directory's non-hidden entries.
`TAB` switches views. Use `[` and `]` for pages of 500 paths. `/` searches the
full in-memory path index. `g` requests a new snapshot. `RET` visits a file
in the main area. `d` runs a read-only Git diff against HEAD. Open untracked
files directly. Git sees saved contents only. A new request supersedes a
pending read and never reopens a closed view. Press `!` in the file list to open a project shell.

## Reading several conversations

Press `m` on two or more chats and `=` to read their latest replies together locally. No drafts or prompts are sent. Close the preview with `q`.

Press `m` on each conversation and `T` to open a room in the main window.
With no marks the room uses live, unarchived chats in the current directory.
Membership and address numbers stay fixed for that room. The original chats
remain available. The read-only room merges recent events in chronological
order. It follows at the end and preserves an older reading position.

| Key | Action |
|---|---|
| `n p`, arrows | Move by message |
| `RET` | Visit the source conversation at the message |
| `TAB` | Toggle compact excerpts |
| `f` | Focus one member or show everyone |
| `/` | Search this room |
| `w`, `C-c C-j` | Open or resume a separate draft below the room |
| `r` | Quote and address the selected author |

Begin a room draft with `@1`, several addresses such as `@1 @3`, or
`@all`. Use `C-c C-t` to choose from the full recipient list. Address numbers
refer to this room, independently of the global chat numbers. The prefix
is removed before submission. Unique single-word labels set with `e` are
also available as addresses, such as `@reviewer`. Numbers and `@all` are
reserved. Names are frozen when you open the draft. Unknown addresses, missing addresses and
mixing individual addresses with `@all` are rejected. `C-c C-k` hides the
draft. `C-c C-c` shows the exact recipients for confirmation. A partial
submission remembers already submitted recipients for this draft.

In the sidebar, `F` searches the open transcripts for literal text. It
scans bounded chunks cooperatively and lists up to 200 matches. Results
exclude unsent drafts and closed sessions. Press Return to verify and
visit the match, `/` to change the query or `g` to refresh.

Use `H` on a sidebar conversation to prepare a handoff to another idle
project chat. Review the six most recent excerpts and write the next
step. The original chat stays open. Nothing is submitted until confirmation.
The handoff is a local brief, without process migration or remote log sync.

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

## Recovering a group send

Press `!` in the sidebar or after the ADE prefix to open the outbox.
It lists open group drafts and handoffs, including hidden ones. Use
`RET` to revisit a draft or `s` for individual outcomes. In a draft,
`C-c C-s` shows the same report. Press `g` to refresh a table.

Each recipient has an independent receipt. Pending means the turn is in
flight. Done requires a completed reply. A failed, cancelled or uncertain
turn keeps the group draft available. Confirming another send skips done
and pending recipients. Check the original conversation before retrying
an unknown outcome, as work may already have occurred. Unchanged drafts
are released after all recipients finish. This outbox lives in memory
and never dispatches anything on its own.

## Persistence

A single versioned workspace record contains durable data. Restoring it
does not restore process handles or execute callbacks. The outbox and
layout code subscribe to workspace events. Existing v1 files need no
conversion.

Metadata lives in `user-emacs-directory/emacs-ade/workspace.eld` by
default. Set `harness-ade-state-file` to nil before loading ADE for an
ephemeral workspace. The file is local plain data with private permissions.
Only use a trusted workspace file. It records project paths, stable chat
IDs, session IDs, groups, managed worktree paths and the last open chats.
The ACP agent retains its own conversation history.

The first time the sidebar opens in a session, ADE asks whether to
reopen the chats that were open when Emacs last quit. Set
`harness-ade-restore-on-start` to t to reopen them without asking, or to
nil to leave them for `R` (one chat), `L` (a group) or `U` (the last
workspace). Restoring opens new agent processes and asks for session
replay. It never resubmits old prompts.

Normal exit saves the open set. `M-x harness-ade-save-workspace` checkpoints
it on demand. Restore can reopen the sidebar, marks, room, focused chat,
and a project panel when space allows. Older layouts open with the same
inline input as new ones. If you switch windows during restore, ADE
leaves your selection alone. Window
geometry, attachments, tool calls and pending actions are excluded.

### Local storage and offline history

Press `C-c a P` to customize ADE. Both text options default to nil.
To retain managed drafts and future messages in named groups, use

```elisp
(setq harness-ade-save-drafts t
      harness-ade-save-history 'groups)
```

Draft edits schedule a checkpoint after one second. A crash can lose
recent changes that have not reached disk. `C-c a !` lists recovered
group drafts. If the checkpoint shows a delivery attempt or a recipient
session is missing or different, the draft opens as **Copy only**. Check
the conversation before sending again, including after a crash where
the latest checkpoint may predate the attempt.

The live feed keeps 200 events. Press `h` in a room to read stored
messages for its members or `C-c a h` for the whole archive. Use `/` for
a literal search, `G` for current group membership, `a` for all chats,
`]` for older pages, `[` for newer ones and Return for a full message.
Reading the archive starts no agent. The group setting includes individual
exchanges in each managed member chat while it belongs to a saved group.
Use t to record all managed chats. Replay and attachment blocks are excluded.

Task titles and source references are workspace metadata. Drafts and
messages can also contain sensitive information. Files are local plain
text with private permissions. Turning off message capture or forgetting a
chat leaves existing segments in `workspace.eld.history/`. Remove that
directory with Emacs closed to clear the local message archive. The ACP
agent manages its own history separately.

### Named workspaces

Mark managed chats with `m` in the sidebar, press `Z` or `C-c a z`, then
`N` to create and select a workspace. Start with no marks for an empty
workspace. New managed chats and tasks join the selected workspace.
A chat can appear in several workspaces. A task belongs to one workspace
or to the global board.

Use Return to switch, `m` to toggle a saved chat, `R` to rename and `D`
to remove a workspace after confirmation. The **All** row shows all chats
and tasks, including those from deleted workspaces. Switching clears
broadcast marks. Existing sessions and deliveries continue in the
background. Use `C-c a r` explicitly to reopen the selected workspace's
saved chats.

The sidebar, numbered shortcuts, cycling, attention, live search and task
board follow this selection. The review queue, outbox, history, saved
groups, worktrees and draft storage are shared. Opening a task from global
review can select its workspace. Workspaces share a local state file and provide no security isolation.

Save each layout with `C-c a s`. This pins the focused managed chat,
sidebar, marks, room and project panel separately from draft
checkpoints. Subsequent automatic saves leave a pinned layout intact.
Use `r` on a workspace to switch and restore it, or `C-c a r` for the
current one. Available space determines panel placement. Exact window
sizes and arbitrary third-party windows are outside the saved layout.

### Task board

Use `J` in the sidebar or `C-c a j` anywhere. Press `N` to capture a
local task. With Wiki loaded, `J` on an agenda item also stores a link to
the page, line and original excerpt. Open it with `o`. No agent runs on
capture, assignment, navigation or completion.

| Key | Action |
|---|---|
| b | Toggle a prerequisite in the same workspace. Cycles are rejected |
| G | Explore prerequisites and dependent tasks |
| SPC | Preview prerequisites and the active ACP plan |
| a | Assign a saved conversation |
| s | Confirm sending the title to that exact idle session |
| RET | Visit the live chat or the source of an unassigned task |
| d / u | Complete locally or reopen |
| D | Confirm deletion of an unreferenced task |

In the graph, `n/p` select nodes, `TAB` centers a branch, `l/r` go back
and forward, `+/-` change depth and `j` jumps to a task. Return selects
the task on the board.

The Ready column counts completed prerequisites. While a task runs, an
agent publishing ACP plans supplies the completed and total step counts.
The board keeps plan text in the live conversation only.

An answer enters **Review** in `C-c a v`. Inspect the chat before marking
the task done. If a running task survives a restart its status becomes
**Unknown**. Check the chat before reopening and submitting it again.
The board never retries automatically. A task uses the assigned chat's
existing context. Its source reference and pending draft stay local.

## Git worktrees

In the sidebar use `W` to list worktrees of the selected project.
Select the main repository as the starting location when managing
other trees. `+` creates a new branch at HEAD and a linked worktree in
a new directory. `C-u +` attaches an existing local branch. `RET` opens
Dired, `c` opens a chat in that worktree, and `g` refreshes the list.
Press `!` for a shell rooted there, or `v` for changes followed by `d`
on a tracked file for its diff. Close worktree shells before removal.

`d` requires confirmation and only removes a managed, clean linked tree
on its recorded branch. The worker checks for locked worktrees, tracked
changes, untracked and ignored files. Close chats and visited files in
that tree first. Git removal uses no force flag and retains the branch.
A worktree separates working files, not process privileges.
`harness-ade-worktree-arguments` adds arguments to `git worktree add`,
such as `("--no-checkout")` for a sparse checkout set up afterwards.

## Checking the work

Set `harness-ade-check-command`, such as `"make test"`, and a turn that
edited files is checked in its chat's directory when it ends. A pass is
noted in the chat. A failure is noted too, and the end of its output is
drafted as the next message, for you to send back to the agent. `M-x
harness-ade-check` runs a check by hand. The sidebar shows how long each
chat has worked on its turn and on which model.

## Verify

Run in `modules/ade` from the monorepo.

```sh
make all
python3 scripts/restart.py
python3 scripts/workspace-demo.py --check
python3 scripts/workspace-demo.py --gui --check
python3 scripts/workspace-demo.py --gui --check
```

The restart check uses three fresh Emacs processes, real elmee and a local
HTTP fixture in a temporary HOME. The keyboard demo uses four local ACP
fixtures. Omit `--check` to explore it manually. Use `HARNESS_DIR` to
override the path to the core checkout.

[Herdr and Orca comparison](docs/agent-workspaces.md) · [MIT](LICENSE)
