# Emacs Harness

[![CI](https://github.com/bes-dev/emacs-harness.el/actions/workflows/ci.yml/badge.svg)](https://github.com/bes-dev/emacs-harness.el/actions/workflows/ci.yml)

Build keyboard-driven Emacs tools around an [Agent Client Protocol](https://agentclientprotocol.com/)
(ACP) agent. Harness manages sessions, streams replies and exposes selected
editor tools over MCP-over-ACP. The UI framework provides native Emacs
buffers, keyboard actions, previews and background updates.

**You decide when to ask the agent.** Loading the core starts no process.
You can write local notes, browse a Wiki and organize tasks without a model.

**The agent is a participant, not the application.** Each module is an
Emacs tool that works on its own, and the agent joins it through the same
buffers, commands and reviews you use. With [Workbench](modules/workbench/README.md)
a request you repeat becomes a reviewed, reversible command in your
configuration, so the next time needs no model.

[Install](#install) · [First chat](#project-chat) · [Workbench](#configure-emacs-with-workbench) · [Wiki](#read-and-edit-a-wiki) · [Keyboard guide](#keyboard-conventions) · [Build a module](#how-to-build-a-module) · [Architecture](docs/architecture.md) · [Verification](#source-and-verification)

## One checkout, independent packages

This repository is the development home for the runtime and all four
applications. Install once and load only the modules you use. Submit
[issues](https://github.com/bes-dev/emacs-harness.el/issues) and pull
requests here, including changes to Workbench and Coauthor.

| Module | What you can do | First action with the example bindings | Emacs |
|---|---|---|---|
| [ADE](modules/ade/README.md) | Organize agent chats, compare replies, inspect worktrees and review tasks | `C-c h b` opens the sidebar | 28.1+ |
| [Workbench](modules/workbench/README.md) | Turn repeated requests into Git-backed extensions, inspect effects, undo changes and see how much work still needs a model | `C-c g l` opens the Dashboard | 28.1+ |
| [Coauthor](modules/coauthor/README.md) | Annotate prose, discuss a passage and review suggested edits | `M-x coauthor-local-note` creates a local note | 30.1+ |
| [Wiki](modules/wiki/README.md) | Browse Markdown folders, Obsidian vaults and repository docs, follow backlinks and edit in place | `C-c k O` opens the folder picker | 30.1+ |

**Try the workspace without credentials.** From a source checkout, run
`python3 modules/ade/scripts/workspace-demo.py` in a terminal, or add
`--gui`. Four local fixtures simulate two projects, an agent question, a
running test suite and a failed build. Exit the disposable Emacs with
`C-x C-c`. See the [keyboard walkthrough](modules/ade/docs/agent-workspaces.md).

## Install

A source checkout includes the modules, examples and test fixtures.
The core requires Emacs 28.1 or later. For agent conversations, install
[elmee](https://github.com/elmyx-labs/elmee) on your `PATH` or configure
another ACP agent. Workbench and ADE's worktree tools use Git.

```sh
git clone https://github.com/bes-dev/emacs-harness.el.git ~/.emacs.d/emacs-harness.el
```

Add the checkout root to your init file. Adjust the path if you cloned elsewhere.

```elisp
(add-to-list 'load-path (expand-file-name "~/.emacs.d/emacs-harness.el"))
(require 'emacs-harness)
```

For the runtime alone, Emacs 29+ also supports installation with
`package-vc`. If you want the bundled apps, use the checkout above.

```elisp
(require 'package-vc)
(package-vc-install '(emacs-harness :url "https://github.com/bes-dev/emacs-harness.el"))
```

## Try it

The core is enough for [project chat](#project-chat). Each block below
is optional. Keep the bindings you want and change any prefix that
conflicts with your configuration.

```elisp
;; Show what any agent view is working on in every mode line.
(emacs-harness-activity-mode 1)

;; ADE
(emacs-harness-use 'ade)
(emacs-ade-navigation-mode 1)    ; C-c h

;; Workbench
(emacs-harness-use 'workbench)
(global-set-key (kbd "C-c g") workbench-command-map)

;; Coauthor and Wiki require Emacs 30.1 or later.
(when (version<= "30.1" emacs-version)
  (emacs-harness-use 'coauthor)
  (global-set-key (kbd "C-c d") #'coauthor)
  (emacs-harness-use 'wiki)
  (global-set-key (kbd "C-c k") harness-wiki-map))
```

Before your first configuration change, review [Workbench setup](modules/workbench/README.md#install).
`M-x workbench-setup` can initialize Git and modify your init file.

### Migrating from standalone packages

1. Keep any local edits and data. Disable the old package declarations
   and remove the standalone directories from `load-path`.
2. Load the checkout root and select modules with `emacs-harness-use`.
   Restart once if an older copy is already loaded. Check the source
   with `M-x find-library RET workbench RET` or `M-x find-library RET coauthor RET`.

### Configure Emacs with Workbench

Start with `C-c g l`. It opens a panel beside your work with managed
extensions, the other files your configuration loads and what is in
effect in the editor. The panel follows a request while you keep working.
Inspect effects with `SPC`. Use `C-c g K` for a key,
`C-c g i` for a symbol or `C-c g v` for editor diagnostics. These commands
run without an agent.

Press `C-c g g` to ask about the running editor, automate a buffer edit or
request a persistent change. The default configuration prompts for diff
review, where `t` tries the change in the running session before `a`
commits it. When a request leaves a choice that is yours, such as a key
that is already taken, the agent asks in the minibuffer. Press `C-c g d`
to reopen a pending review or `C-c g j` to inspect the session journal. See [Workbench](modules/workbench/README.md) for
quick commands, validation and recovery.

Use `M-x emacs-harness-project-task` for project work outside the
configuration. ADE exposes it on `C-c h T` with the example prefix.
The task uses the project chat and leaves its unsent draft intact.

### Project chat

Select some text, then run **M-x emacs-harness**. The project chat opens
with the selection attached. The prefix argument attaches a file or
directory reference. Nothing is submitted until you send it.

| In a chat | Action |
|---|---|
| RET / C-j | Send or steer from the draft / insert newline |
| C-c ? | Open the grouped command panel. Press / to search |
| C-c C-e | Expand the current draft temporarily |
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

Type below the protected conversation. History replay, streamed output
and tool updates preserve the draft cursor. Use `C-c C-j` to read the
last message and return. For longer drafts press `C-c C-e`. Copy the
result back with `C-c C-c` or hide it with `C-c C-k`. Neither sends it.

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

### Read and edit a Wiki

Run `M-x harness-wiki-start` or press `C-c k O` with the example prefix.
Open an existing Markdown folder, Obsidian vault or repository, or create
a structured project library. Wiki indexes local files in the background.
Existing files need no migration or special metadata.

**Try it on this checkout.** Choose **Open a folder** and select the
Emacs Harness repository root. The Documentation profile finds this README,
the module READMEs and nested documentation. Press `RET` to read this page,
then `n` to move to a local link. Press `RET` to follow it and `l` to return.

In the overview, press `o` to switch folders, `N` to create a page or `P` to
change the [folder profile](modules/wiki/README.md#folder-profiles).
Choose Markdown to include notes outside the documentation directories.
You can also define a profile for your own layout.

Browsing works offline. Wiki asks separately for [agent access](modules/wiki/README.md#agent-access)
when you open a chat. Check the active profile before granting access,
since Git ignore rules do not limit Wiki search.

| Goal | Keys |
|---|---|
| Read an article | Open a page with `RET`. Use `i` for contents, `M-n` and `M-p` for headings, and `TAB` to fold a section. |
| Follow a link | Move with `n` or `p`, follow with `RET` and return with `l`. |
| Find where a page is mentioned | Press `b` and choose an excerpt under **Linked from**. Use `SPC` to preview or `RET` to visit the reference. |
| Rearrange a section | Press `e` to edit, then `C-c <up>` or `C-c <down>` to move the section and its children among siblings. |

Reading and editing share one buffer and undo history. Save with `C-x C-s`
and resume reading with `C-c C-r`. In the [reader](modules/wiki/README.md#reading-a-wiki),
use `D` to draft a question about a page or selection.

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
`SPC` previews a selection in Wiki lists, Workbench Dashboard, ADE review and task lists.
Return with `q` or `C-g`. In paged tables, `[` and `]` change pages.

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

The example prefixes are `C-c h` for ADE, `C-c g` for Workbench and `C-c k`
for Wiki. Follow a prefix with `?` for a searchable menu. If you prefer
`C-c a` for ADE, bind `emacs-ade-map` there instead of enabling
`emacs-ade-navigation-mode`. With which-key enabled, pausing after a prefix
shows its bindings. Emacs 30.1+ includes `(which-key-mode 1)`.

| In a list | Behavior |
|---|---|
| `n p`, `C-n C-p`, arrows | Move by logical item |
| `RET` | Visit or open |
| `g` / `q` | Refresh where supported / return |
| `N` | Create in ADE, worktrees, Dashboard, saved sessions and Wiki |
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

Start with the [minimal command](examples/harness-example.el), the
[independent consumer test](test/independent.el) or the
[agent development skill](.agents/skills/emacs-harness/SKILL.md).

Use a queued session for a document, a single turn for a short isolated
task, or the provided chat UI for an interactive workflow. The core
can run independently. [Workbench](modules/workbench/README.md)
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
major mode releases its session. `emacs-harness-shutdown` detaches the module's buffers and
stops its shared agent. A different module gets a separate process even with the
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

Call the returned function to cancel a pending request. Completion closes
the session. A request that completes synchronously can return nil.
Use `emacs-harness-live-when-free` before prompting or acting on an answer.

### A dedicated chat

```elisp
(pop-to-buffer
 (emacs-harness-chat-open
  default-directory :name "*Code questions*"
  :group "Development" :label "Code questions"
  :tools (emacs-harness-select-tools "context" "describe" "source")))
```

Use `:name` for the buffer identity, `:label` for its readable name and
`:group` for the displayed directory heading. Wiki uses these options to
keep its private working directory out of the ADE sidebar. Display labels
can repeat. ADE tracks draft recipients by session.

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

Full project chat offers all ten built-ins to the connected agent.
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
| ask_user | A question with options, answered in the minibuffer. You can type an answer of your own. |

Use the full chat only with an agent you trust. Window text, variable
values and messages can contain sensitive data. Lisp evaluation can
access everything the running Emacs can access. Screening named risky
functions is a prompt for confirmation, not a sandbox. The journal
covers edits in the target buffer and cannot reverse arbitrary Lisp
side effects. Prefer narrow tools when the task allows it.

## Source and verification

See the [architecture map and review](docs/architecture.md) for ownership,
data flow, compatibility and the reproducible function inventory.

| File | Responsibility |
|---|---|
| emacs-harness.el | Module lifecycle, queued and one-shot turns, reporting |
| emacs-harness-acp.el | JSON-RPC, sessions, capabilities, auth, MCP-over-ACP, event dispatch |
| emacs-harness-delivery.el | Per-attempt outcome and completion observers |
| emacs-harness-anchor.el | Revision checks and contextual passage relocation |
| emacs-harness-archive.el | Opt-in local message storage and paged retrieval |
| emacs-harness-graph.el / emacs-harness-task.el | Directed graph navigation, task dependencies and state transitions |
| emacs-harness-inspect.el | Local context providers and previews |
| emacs-harness-review.el | Live review sources and stable object resolution |
| emacs-harness-table.el | Read-only tables, stable IDs and contextual row actions |
| emacs-harness-events.el | Module activity contract and optional view switcher |
| emacs-harness-jobs.el | Batch Lisp jobs and atomic snapshot storage |
| emacs-harness-worker.py | Optional out-of-process text batching on POSIX |
| emacs-harness-ui.el | Display capabilities, adaptive panels, input and status |
| emacs-harness-tools.el | Tool constructor and editor tools |
| emacs-harness-live.el / emacs-harness-follow.el | Deferred actions, screening, journal and visible changes |
| emacs-harness-chat.el / emacs-harness-sessions.el | User commands, keymaps and saved conversation selection |
| emacs-harness-chat-session.el | Session identity, turn delivery, recovery and cancellation |
| emacs-harness-transcript.el / emacs-harness-markdown.el | Streaming output, protected history and formatting |
| emacs-harness-chat-state.el | Buffer-local state, draft and attachment operations |

The ACP layer uses stdio. Editor tools require the agent to advertise
`mcpCapabilities.acp`. The client answers `mcp/message` requests for
`tools/list` and `tools/call`. Chat supports elicitation, steering, usage,
compaction, child events and history where available. It does not expose
a network listener or implement every possible MCP method.

| Command | Scope |
|---|---|
| `make all` | Runtime and UI compilation, checkdoc and tests without application dependencies |
| `make modules smoke` | All four applications, dependency boundaries and repeated unload/reload (Emacs 30.1+) |
| `make MODULES="ade workbench" modules smoke` | Compatible modules on Emacs 28 and 29 |
| `make workspace` | All tests plus real elmee with a local provider, including a three-process recovery check |
| `make latency` | Check terminal input latency and draft integrity during concurrent streams |
| `make soak` | Profile four synthetic chats for two hours by default |
| `make lint` | Workbench package checks, fetching package-lint in a temporary directory |

See [repeatable load checks](docs/ui-cookbook.md#repeatable-load-checks)
for thresholds, measurement limits and shorter soak runs.

## License

The runtime, UI framework, examples, Wiki and ADE use the [MIT license](LICENSE).
[Workbench](modules/workbench/LICENSE) and [Coauthor](modules/coauthor/LICENSE)
retain Apache-2.0. Each module has its own version and license.
