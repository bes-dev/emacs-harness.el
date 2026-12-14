# Working with multiple agents in Emacs

## Try it in a minute

From `modules/ade` run `python3 scripts/workspace-demo.py` in a terminal. Add `--gui` for graphical Emacs. You need Emacs and Python 3. Four scripted local peers use the real ACP client over stdio. Harness gives them no editor tools, network or model access. The demo creates temporary sources and removes them on `C-x C-c`. Keep real files out of this disposable instance.

You manage two projects. In Billing, API has found a rounding bug and needs a scope decision. Tests is running 40 suites. In Handbook, Docs has prepared instructions and Build cannot find a build target.

```text
 Agents   a needs you   s find   ? keys  │ Billing
 Needs you · 3                          │
   Waiting  *API*                       │ ▎ Find the rounding error
   Done +1  *Docs*                      │
   Failed  *Build*                      │ The price parser rounds twice.
                                        │ See ./price.py:3
 ~/Billing/                             │
1  Waiting  *API*                       │ ❯
    Which scope?                        │
2  Working  *Tests*                     │
    Run regression tests                │
 ~/Handbook/                            │
3  Done +1  *Docs*                      │
4  Failed  *Build*                      │
```

These views can sit side by side. Readiness order depends on event delivery. At 80 columns the list appears below. The previous buffer may remain visible on the right.

1. Press `a` to open the longest waiting conversation. For a deterministic route to API use `C-c h 1`.
2. Press `C-c C-y`, type `parser` and press Return. The question leaves the minibuffer available until you invoke the command. Wait for “Scope: parser”.
3. Press `C-c C-f`. A single reference opens line three of price.py. Multiple objects give you a choice. Ordinary buffer search still works.
4. Switch to Tests with `C-c h 2`. Type `qnp123` without sending it. Press `C-c C-k` during the run. Verify that only Tests stopped and the draft survived.
5. Open Docs with `C-c h 3`. Press `C-c C-j` and then `r`. You get a quoted draft. Only Return in the input field submits it.
6. Open `C-c h b`. Mark two conversations with `m`, moving with `n/p`. Press `G` for their shared feed and `G` again for the list. In the feed `r` addresses a quote to the author of the selected entry. Check the other chat for accidental delivery.
7. Search for “migration” with `C-c h k`. Compare with `C-s` inside one conversation. The former searches short records from live buffers. The latter searches all accessible characters in one buffer.

Load ADE from this checkout and run `M-x emacs-ade-navigation-mode` for daily use. That mode claims `C-c h` only while active. If the prefix is busy, leave the mode off and bind `emacs-ade-map` elsewhere. Chat and the Coauthor field also offer `C-c C-l` for the list.

## What was compared

Interactive keystroke tests, production code run on fixtures and published documentation provide different levels of evidence. No other IDE was timed.

### Herdr and attention switching

[Herdr](https://herdr.dev/tui/docs/agents/) ties agent status to workspaces. In Emacs, keep a persistent project list and a temporary attention queue. [Prefix navigation](https://herdr.dev/tui/docs/keyboard/) preserves typing in the active application. ADE uses `C-c h b` for the list, `C-c h a` for the oldest wait, `C-c h k` for search and digits for direct access.

`S` saves group membership. `L` loads it. `B` drafts a broadcast and `C-c C-c` confirms its recipients. Marked chats can span projects. `r` replies to one author. Replies never propagate automatically between agents.

`W` opens the Git worktree table. `+` creates a branch and `C-u +` attaches an existing branch. `RET` visits the directory, `c` starts a chat there and `d` checks the directory before removal, preserving the branch. Enable [local history](../README.md#local-storage-and-offline-history) before a session to browse it offline later.

### Orca

[Orca](https://orca.dev/) combines worktrees, terminals, conversations and change review. Its [decision policy](https://github.com/stablyai/orca/blob/fc5f4019882417156834a15ad3826e04d460c46e/src/renderer/src/attention/agent-attention-policy.ts) and [presentation contract](https://github.com/stablyai/orca/blob/fc5f4019882417156834a15ad3826e04d460c46e/src/renderer/src/attention/agent-attention-contract.ts) distinguish event arrival, ownership by a live task and the need for human attention.

The test ran `resolveAgentAttention` and `applyAgentAttention` from the linked commit under Bun with a test adapter. All nine cases produced the expected call order. The graphical client was outside the test.

| Scenario | Observed Orca decision | Emacs application |
|---|---|---|
| Background completion | Mark, then request delivery | Keep the buffer queued even without a popup |
| Target visible to the user | Delivery request only | An open frame alone cannot establish that the right buffer is being read |
| Bell or list-only event | Deliver without marking in both cases | Avoid unread items for each tool |
| Muted workspace, internal worker or bot | Skip all three | Keep internal events out of human questions |
| Closed session or replaced target | Skip both | Validate object lifetime, turn identity and deferred actions |

ADE uses targeted delivery and separates waiting from ordinary activity. It has no mute, presence heuristic or internal bot policy. For code review, see [Orca’s diff model](https://orca.dev/docs/review/diff-viewer). Workbench compares against a snapshot taken before a wish, including existing user edits.

### Other interfaces

| Documentation | Pattern | Exercise in Emacs |
|---|---|---|
| [Zed Agent Panel](https://zed.dev/docs/ai/agent-panel) | Context, threads, following actions | Visit price.py and return to an unfinished reply |
| [VS Code Chat](https://code.visualstudio.com/docs/agents/run/chat-view) and [approvals](https://code.visualstudio.com/docs/agents/run/approvals) | Keyboard review and separate access decisions | Invoke a question explicitly. Distinguish an ACP form from tool authorization |
| [Cursor Agents Window](https://cursor.com/changelog/3-1) | Multiple views, diff to file | Keep two chats visible and switch focus by command |
| [cmux](https://cmux.com/docs/notifications) | Direct access to unread events | Serve the oldest outstanding wait first |
| [Conductor](https://www.conductor.build/docs/guides/review-and-merge) | Review as a distinct stage | Check two hunks and rollback in a disposable Git repository using Workbench’s asynchronous diff |
| [Linear](https://linear.app/docs/creating-issues) | Contextual palette and selection actions | Mark a group, invoke local actions, confirm cancellation from the panel |
| [Warp](https://docs.warp.dev/agents/local-agents/interacting-with-agents/) | Interaction blocks | Move by message and quote without sending |

## Latency under load

Several child processes still share one editor display. The [Emacs threading model](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/threads.texi) and [process filter rules](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/processes.texi) make time until the next input event a useful design constraint.

1. The filter queues chunks. One scheduler shares about 3 ms across agents with up to 96 lines or fragments per agent turn. Adjacent text for a common session and messageId is merged. Tool calls, message boundaries and final replies retain order.
2. Sidebar refreshes coalesce over 100 ms. Search, selection and minibuffer activity defer reconstruction. A live buffer and view type identify the selected row.
3. On POSIX with Python 3 the optional `emacs-harness-worker.py` batches adjacent fragments before Emacs sees them. Its 8 ms window has count and size caps. Control requests pass directly to the child. Consider process cost and first-fragment latency before opting in.
4. Workbench runs both Git reads for diff in processes without selecting a window on completion. Coauthor navigation refreshes two cards and one highlight. Prefix updates preserve the draft and adjust ordinary undo positions.

```elisp
(require 'emacs-harness)
(emacs-harness-use 'ade)
(emacs-ade-navigation-mode 1)
;; Optional on POSIX. Applies to agents started after this setting.
(setq emacs-harness-acp-worker t)
```

**Method.** On macOS with Emacs 30.1, a parent sent 120 characters through a PTY at intervals of at least 15 ms. Wall-clock time from writing a byte to `post-self-insert-hook` measures handler response. Display latency requires a separate measurement. The test checked exact final replies and preserved input. Three or eight independent peers sent plain text and Markdown into an active chat. The newer version also displayed the panel. Both sides of the 0.1.0 comparison used byte-compiled files. Preliminary source-only baseline runs were excluded.

| Load | Variant | Median p50 | Median p95 | Worst sample |
|---|---|---:|---:|---:|
| 3 × 6,000 at 140 columns | 0.1.0 | 0.09 ms | 7.77 ms | 31.43 ms |
| Same | New scheduler | 0.09 ms | 4.56 ms | 14.81 ms |
| Same | External worker | 0.08 ms | 2.42 ms | 24.72 ms |
| 8 × 12,000 at 80 columns | New scheduler, four control runs | 3.92 ms | 13.13 ms | 33.77 ms |
| Same | External worker, three control runs | 0.08 ms | 9.18 ms | 32.47 ms |

Each ordinary load variant had three runs. One preliminary stress run with the new scheduler timed out for an unknown reason. Version 0.1.0 also exceeded 35 seconds under stress so it has no latency estimate. After diagnostics were added, four consecutive scheduler stress runs passed. Three later worker runs after reducing final reply processing gave p95 values of 2.79, 7.00 and 5.18 ms. These small samples cannot establish tail behavior on other machines. Under ordinary load the worker had a higher single maximum than the Lisp scheduler alone.

A batch Coauthor test with 500 notes reduced time per `n` command over 15 moves from 8.53 to 0.11 ms. This excludes redisplay.

### Reproduce the experiment

```sh
make all
python3 scripts/workspace-demo.py --check
python3 scripts/workspace-demo.py --gui --check
python3 ../../scripts/keyboard-load.py --ade .
python3 ../../scripts/keyboard-load.py --ade . --worker
python3 ../../scripts/keyboard-load.py --ade . --peers 8 --count 12000 --pause .005 --width 80
python3 ../../scripts/keyboard-load.py --ade . --peers 8 --count 12000 --pause .005 --width 80 --worker
```

The figures predate ADE extraction. PTY tests require POSIX. Pass `--root /path/to/compiled/checkout` for a baseline. To exercise installed elmee, a stub provider and the adjacent Workbench package, run `python3 scripts/acp.py --with-workbench --worker` from Coauthor and repeat without the final flag.

### Remaining sources of latency

Cooperative scheduling cannot preempt one costly handler, huge JSON parse, arbitrary evaluated Lisp, garbage collection, complex font locking or synchronous file hook. Workbench serializes Git operations in a separate process. Coauthor reads materials and writes snapshots in the background. Preparing data and anchoring notes to live text still use the editor. Test remote directories, long lines, active input methods and your own packages separately. These measurements exclude networks, live model quality and third-party IDE performance.
