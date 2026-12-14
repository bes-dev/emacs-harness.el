# Emacs Harness

A shared Emacs client for ACP agents with editor tools served over the
same connection. A module owns its process and decides which tools to
offer. A buffer owns its conversation. A turn owns its source location.

## One checkout, independent packages

[![CI](https://github.com/bes-dev/emacs-harness.el/actions/workflows/ci.yml/badge.svg)](https://github.com/bes-dev/emacs-harness.el/actions/workflows/ci.yml)

Use the runtime from a single Lisp command or build a complete interactive
application. Loading `emacs-harness` starts no process and loads no chat,
sidebar, Markdown renderer, live editor tools or application.

| Start here | What you get |
|---|---|
| [Minimal module](examples/harness-example.el) | One command, one explicit selection, no chat or editor tools |
| [ADE](modules/ade/README.md) | Keyboard workspace, attention queue, persistent groups, confirmed fan-out, worktrees and session recovery |
| [Genie](modules/genie/README.md) | Reversible configuration changes, live commands, validation and Git review |
| [Coauthor](modules/coauthor/README.md) | Local margin notes, discussion summaries, on-demand review and tracked edits |
| [Wiki](modules/wiki/README.md) | Local Markdown knowledge base, backlinks, agenda, citation chat and optional Coauthor review |
| [Agent development skill](.agents/skills/emacs-harness/SKILL.md) | Discover the complete local documentation and test extension points |
| [UI cookbook](docs/ui-cookbook.md) | Layout, native input, graphics, streaming and practical measurements |

**Try the workspace without credentials.** From a source checkout run
`python3 modules/ade/scripts/workspace-demo.py` in a terminal, or add
`--gui`. Four local fixtures simulate two projects, an agent question, a
running test suite and a failed build. Exit the disposable Emacs with
`C-x C-c`. [Keyboard walkthrough and performance notes](modules/ade/docs/agent-workspaces.md).

## Install

On Emacs 29 or later you can install the package from GitHub.

```elisp
(require 'package-vc)
(package-vc-install '(emacs-harness :url "https://github.com/bes-dev/emacs-harness.el"))
```

For a source checkout, clone the repository and add its directory to
your load path as shown below.

## Try it

Use Emacs 28.1 or later and put [elmee](https://github.com/bes-dev/elmee) on PATH. The full integration
has been exercised on Emacs 30.1 and elmee 0.2.0.

```elisp
;; For a manual clone only, replace the path with your checkout.
;; (add-to-list 'load-path "/path/to/emacs-harness.el")
(require 'emacs-harness)
```

Choose only the modules you want. Each of these forms works independently.

```elisp
(emacs-harness-use 'ade)
(emacs-ade-navigation-mode 1)    ; optional C-c h prefix

(emacs-harness-use 'genie)       ; M-x genie-setup configures a Git-backed setup

(emacs-harness-use 'coauthor)    ; requires Emacs 30.1+
(global-set-key (kbd "C-c d") #'coauthor)

(emacs-harness-use 'wiki)        ; requires Emacs 30.1+
(global-set-key (kbd "C-c k") harness-wiki-map) ; M-x harness-wiki-open
```

If you previously installed standalone packages, remove the old copies
from your load path and restart Emacs before loading the bundled modules.
No configuration, Git history or chat database is migrated by the loader.

### Project chat

Select some text, then run **M-x emacs-harness**. The project chat opens
with the selection attached. The prefix argument attaches a file or
directory reference. Nothing is submitted until you send it.

| In a chat | Action |
|---|---|
| RET / C-j | Send or steer from the draft / insert newline |
| C-c ? | Open the grouped command panel. Press / to search |
| C-c C-d | Switch between docked and inline input |
| C-c C-e | Toggle dock height, or expand an inline draft |
| C-c i | Inspect local context and available tools |
| C-c C-a | Review the next message’s attachments. RET previews, d detaches |
| C-c C-u | Recover a previous draft with its original attachments |
| C-c C-z | Resume a disconnected session without sending a prompt |
| C-c C-v | Toggle the earlier part of a long transcript |
| C-a | Start of the current input line, respecting the prompt |
| C-c C-l / C-c C-y | Switch buffers (ADE sidebar if loaded) / answer a question |
| C-c C-j | Toggle between the draft cursor and the latest message |
| C-c C-f | Visit a file mentioned or edited |
| n / p in history | Move between messages |
| TAB / backtab in history | Next / previous link |
| RET / r in history | Open link or return to input / quote selection or line |
| C-c q | Hide the conversation without stopping the agent |
| M-p / M-n | Recall earlier or later input |
| C-c C-k | Cancel |
| C-c C-s / C-c C-n | Browse saved sessions / start fresh |
| C-c C-m / C-c C-/ | Model / skill |
| C-c C-r / C-c C-b | Rewind / branches, with elmee support |

### Chat input

By default, type at the prompt below the read-only conversation in the
same buffer. Returning to a draft keeps the insertion point. Restoring
an ADE layout respects the current input preference.

Use `C-c C-d` to place a dedicated input window below a read-only history.
Typing, undo and cursor movement stay in the editor while responses stream
above it. `C-c C-j` moves between history and draft. Return in the editor
submits the draft. Return in history follows a link or returns to input.
`C-c C-e` toggles automatic growth and a taller editor. Switching layouts
moves the text, with a fresh undo history. Closing the editor returns the
draft to the chat. Killing a chat with a nonempty dock preserves its current
text in an ordinary unsent buffer. Attachments remain session-local.

To dock on explicit visits when at
least 16 rows are available, set `(setq emacs-harness-chat-input-style 'auto)`.
Small or unsplittable windows keep the inline field. Its `C-c C-e` editor
still copies back with `C-c C-c` and hides with `C-c C-k`.

### Inspect before sending

Use `C-c i` or `C-c C-a` in a chat. The inspector separates unsent text,
explicit attachments, file references, the editor origin, advertised tools
and session information. `RET` previews a local entry, `d` detaches an
explicit item, `g` refreshes and `q` returns. Model usage comes from the
last provider report. A listed tool represents access the agent may request.
The inspector cannot reconstruct provider-side history or hidden instructions.

In saved sessions, `n/p` move and uppercase `N` creates a conversation.
Unsent input and attachments stay in memory by session ID while the chat
buffer lives. The workspace holds live buffers, distinct from saved sessions.

**M-x emacs-harness-describe** shows the current connection, tools,
capabilities and queued module activity. **M-x emacs-harness-stop** cancels
a buffer's queued work. **M-x emacs-harness-undo** takes back a journaled
live buffer edit. Other changes, including files written independently by
the agent, require their own recovery mechanism.

### Recovering a request

If startup or preparation fails, the original text and attachments return
together. If you have already started a new message, the earlier one goes
into a separate recovery list. Press `C-c C-u` to bring it back. Current
work moves to the end of that list. A lost connection can leave the outcome
unknown. Check the conversation before retrying. Nothing is sent by recovery.
Draft recovery is in memory for the lifetime of the chat buffer.

Use `C-c C-a` to inspect explicitly attached blocks. A file link previews
the address only. The agent's existing conversation, instructions and tools
remain separate from these attachments.

If the transport has stalled, `C-u C-c C-z` asks before restarting the
chat's process. Check the conversation for work already performed. A
disconnect can leave delivery unknown. Recovery depends on the provider
retaining the session. Reconnect never submits another prompt.

During long sessions the most recent 240 message blocks stay visible at
the tail. Older text stays in memory for search and can be revealed with
`C-c C-v`. Widen a narrowed draft with `C-x n w` before sending.

### Workspaces and graph navigation

Use `C-c h z` with ADE's optional prefix to organize chats and tasks into
[named workspaces](modules/ade/README.md#named-workspaces).
Press `G` on a task or Wiki page row to explore its dependencies or links.
Use `TAB` to focus a branch, `l` to go back and Return to visit a node.
The shared [graph API](docs/ui-cookbook.md#directed-graphs) works in a terminal.

### Workspace recovery and local tasks

With [ADE](modules/ade/README.md#persistence) and its optional `C-c h` prefix,
use `C-c h j` for tasks, `C-c h v` for review and `C-c h r` to restore.
`C-c h P` opens storage settings. Draft checkpoints and message retention
are opt-in. `C-c h h` reads archived messages offline. [Wiki](modules/wiki/README.md)
can capture an agenda row with `J`. Sending a task requires a separate
confirmation. See the [module recipe](docs/ui-cookbook.md#durable-drafts-history-and-tasks)
for the shared APIs.

## Keyboard conventions

Use `M-n` and `M-p` to navigate command groups in the action panel.
`SPC` previews a selection in Wiki, Genie Lamp, ADE review and task lists.
Return with `q` or `C-g`. In paged tables, `[` and `]` change pages.

[Performance checks](docs/ui-cookbook.md#repeatable-load-checks) include
`make latency` for terminal input and `make soak` for sustained workloads.

Press `?` in a read-only list or `C-c ?` in a conversation, group draft,
Wiki article or Coauthor margin. A read-only panel groups commands by
task. Use a highlighted shortcut directly, or move with arrows or Tab
and press Return. The counter shows your position even when more rows
are below the window. Dimmed shortcuts refer to the source view.
`/` searches using your completion frontend. `q` or `C-g` returns without
running an action. Use `C-u` before the menu key for direct completion
or set `emacs-harness-ui-menu-style` to `completion`.

A compact mode line such as `? more · RET open +4` means four hints did
not fit. Open the menu for the available commands. Printable keys keep
their ordinary meaning in text fields.

Module prefixes belong to the user. For example, after loading the modules,
bind `emacs-ade-map` to `C-c a`, `genie-command-map` to `C-c g` and
`harness-wiki-map` to `C-c k`. Each prefix accepts `?` for a searchable
menu. Pause after a prefix for named key hints when which-key is enabled.
On Emacs 30.1 or later, `(which-key-mode 1)` enables the built-in version.

| In a list | Behavior |
|---|---|
| `n p`, `C-n C-p`, arrows | Move by logical item |
| `RET` | Visit or open |
| `g` / `q` | Refresh where supported / return |
| `N` | Create in ADE, worktrees, Lamp, saved sessions and Wiki |
| `?` / `C-c ?` | Choose an applicable action with its current binding |

Use `python3 scripts/keyboard-tour.py` in an interactive terminal or add
`--gui` on a graphical installation. It launches a disposable Emacs 30.1+
with synthetic files and no model. See [the extension contract](docs/ui-cookbook.md#keyboard-api)
for adding a view or sharing actions with an existing one.

## UI cookbook and offline lab

[Emacs UI cookbook](docs/ui-cookbook.md) covers
window policy, keyboard interaction, text and overlays, SVG, live output,
undo, accessibility and reproducible measurements on macOS and TTY.

Run `M-x emacs-harness-ui-demo` from this checkout. Use `n/p` to navigate,
`RET` to expand, `i` to open the corresponding GNU manual node, `g` to
simulate a burst, `x` to stop and `q` to return. Use
`M-x emacs-harness-ui-inspect` in a target window to inspect its actual
capabilities. Neither command starts an agent.

For module authors, [emacs-harness-ui.el](emacs-harness-ui.el) provides
adaptive panel placement, width-aware status lines, a text-backed meter
and coalesced updates. Load it with `(require 'emacs-harness-ui)`.

## How to build a module

Use a queued session for a document, a single turn for a short isolated
task, or the provided chat UI for an interactive workflow. The core
can run independently. [Genie](modules/genie/README.md)
uses the chat and single-turn APIs to manage Emacs configuration.

Keep an integration in its own package when it has its own UI, data or
release cycle. Keep related commands in that package. Move shared
primitives into Harness once multiple consumers need the same contract.
An integration may be as small as a few lines in your init file.

### A buffer with its own tools

```elisp
(require 'emacs-harness)

(defvar my-review
  (emacs-harness-module
   :name "review"
   :command '("elmee" "--acp" "--tools" "mcp__review__context,mcp__review__diagnostics")
   :options (lambda ()
              (list :system-prompt "Explain what is wrong. Do not edit."
                    :tools (emacs-harness-select-tools "context" "diagnostics")))))

(defun my-review-here ()
  "Ask for an explanation at point."
  (interactive)
  (emacs-harness-bind my-review)
  (emacs-harness-submit
   "Explain the selected code or current line. Check diagnostics."
   (lambda (answer) (message "%s" answer))
   "review"))
```

Binding is lazy and exclusive per document buffer. Use
`emacs-harness-unbind` on mode teardown. Killing the buffer or changing
major mode releases its session. `emacs-harness-shutdown` stops a module's
shared agent. A different module gets a separate process even with the
same command.

- `:options` builds session options in the owning buffer. It can supply
  `:tools`, `:config` (e.g. `'(:model "ollama/example" :reasoning_effort "low")`),
  `:system-prompt`, `:additional-directories` and `:resume`. Queued modules
  resume without replay, leaving transcript persistence to the module.
- `:save` receives the session ID. `:changed` refreshes the module view.
  Use `emacs-harness-progress-hook` for transient updates. Read
  `emacs-harness-status`, `emacs-harness-text`, `emacs-harness-report`
  and `emacs-harness-activity` without parsing the wire.
- The optional last argument of `emacs-harness-submit` is module data.
  Access it via `emacs-harness-context` during tool calls. Capture text
  at submission if it must remain unchanged. Live editor selections
  follow markers. The success callback receives the final answer in
  the owner buffer. Transport failures report the reason and drop the queue.
- `emacs-harness-tool` takes a name, description, JSON schema properties,
  required names and a function taking a plist and returning text.
  Use `:buffer` for a fixed owner, `:allowed` for per-request checks,
  `:acting t` for edits and `:limit` to bound the output. Execution is
  deferred past the process filter. Cancellation invalidates deferred work.

### One answer

```elisp
(defvar my-summary
  (emacs-harness-module :name "summary"
                        :command '("elmee" "--acp" "--no-session" "--tools" "")))
(setq my-cancel
      (emacs-harness-once my-summary default-directory "Summarize this line."
                          (lambda (text failure)
                            (message "%s" (or failure text)))))
```

The returned function cancels the request. Completion closes the session.
Use `emacs-harness-live-when-free` before prompting or acting on an answer.

### A dedicated chat

```elisp
(pop-to-buffer
 (emacs-harness-chat-open
  default-directory :name "*Code questions*"
  :tools (emacs-harness-select-tools "context" "describe" "source")))
```

A named chat owns its own process. Supply `:command` for the agent,
`:start` to validate before sending, `:finish` to handle the stop reason,
and `:origin` to override the source location. The captured origin belongs
to the submitted turn, even if the user later opens another chat.

## Background work and extension points

- `emacs-harness-activity-hook` receives state, summary, optional author
  and position in the originating buffer. The runtime keeps just the
  latest status. ADE subscribes and owns the feed and unread policy.
- `emacs-harness-job` runs a trusted installed Lisp entry point on plain
  data in a separate `emacs -Q --batch`. Its callback receives value and
  error. Use `emacs-harness-process` for an external command. Cancel
  read-only work via the function returned by either API.
- `emacs-harness-store-write` serializes writes per local file, coalesces
  superseded snapshots and uses private temporary files plus rename.
  `emacs-harness-store-read` also sees pending data. Shutdown flushes
  pending snapshots for at most five seconds. Coordinate multiple editor
  instances yourself when they share a file.
- With `:async t`, a tool receives a second argument, a reply callback.
  It may return a cancellation function. Ending a turn revokes unfinished
  tools before a replacement request can run.
- For high-rate text streams on POSIX, set
  `(setq emacs-harness-acp-worker t)` before starting an agent to use
  the optional Python 3 coalescer. The default Lisp scheduler works
  without Python. Neither mechanism changes global GC settings.

## Access to the editor

Full project chat offers all nine built-ins to the connected agent.
Pass `:tools nil` for no editor access. Queued and one-shot requests
have no editor tools by default. The agent's **native** tools are a
separate setting. The module example restricts both layers.

| Tool | Scope |
|---|---|
| context | Originating buffer, mode, point and selected text or current line |
| diagnostics | Existing Flymake diagnostics, no new checker |
| describe / apropos / source | Live bindings, option values, commands and Lisp definitions |
| look / messages | Visible windows, minibuffer, echo area, recent messages and warnings |
| replace_selection | Exact original required, change grouped and journaled for undo |
| eval | Live editor Lisp, or pure computation in a separate Emacs with the optional isolated flag |

Use the full chat only with an agent you trust. Window text, variable
values and messages can contain sensitive data. Lisp evaluation can
access everything the running Emacs can access. Screening named risky
functions is a prompt for confirmation, not a sandbox. The journal
covers edits in the target buffer and cannot reverse arbitrary Lisp
side effects. Prefer narrow tools when the task allows it.

## Source and verification

| File | Responsibility |
|---|---|
| emacs-harness.el | Module lifecycle, queued and one-shot turns, reporting |
| emacs-harness-acp.el | JSON-RPC, sessions, capabilities, auth, MCP-over-ACP, event dispatch |
| emacs-harness-delivery.el | Per-attempt outcome and completion observers |
| emacs-harness-anchor.el | Revision checks and contextual passage relocation |
| emacs-harness-composer.el | Independent input buffers and split ownership |
| emacs-harness-inspect.el | Local context providers and previews |
| emacs-harness-review.el | Live review sources and stable object resolution |
| emacs-harness-table.el | Read-only tables, stable IDs and contextual row actions |
| emacs-harness-events.el | Module activity contract and optional view switcher |
| emacs-harness-jobs.el | Batch Lisp jobs and atomic snapshot storage |
| emacs-harness-worker.py | Optional out-of-process text batching on POSIX |
| emacs-harness-ui.el | Display capabilities, adaptive panels, status and offline UI lab |
| emacs-harness-tools.el | Tool constructor and editor tools |
| emacs-harness-live.el / emacs-harness-follow.el | Deferred actions, screening, journal and visible changes |
| emacs-harness-chat.el / emacs-harness-markdown.el / emacs-harness-sessions.el | Interactive chat, streaming display and session management |

The ACP layer uses stdio. Editor tools require the agent to advertise
`mcpCapabilities.acp`. The client answers `mcp/message` requests for
`tools/list` and `tools/call`. Chat supports elicitation, steering, usage,
compaction, child events and history where available. It does not expose
a network listener or implement every possible MCP method.

| Command | Scope |
|---|---|
| `make all` | Runtime and UI compilation, checkdoc and tests without application dependencies |
| `make modules smoke` | All four applications and independent loading in fresh processes (Emacs 30.1+) |
| `make MODULES="ade genie" modules smoke` | Compatible modules on Emacs 28 and 29 |
| `make workspace` | All tests plus real elmee with a local provider, including a two-process restart |
| `make lint` | Genie package checks, fetching package-lint in a temporary directory |

## License

The runtime, UI framework, examples, Wiki and ADE use the [MIT license](LICENSE).
[Genie](modules/genie/LICENSE) and [Coauthor](modules/coauthor/LICENSE)
retain Apache-2.0. Each module has its own version and license.
