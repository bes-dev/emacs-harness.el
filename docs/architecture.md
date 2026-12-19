# Architecture and ownership

Start with `harness.el`. It loads ACP, jobs and events. Applications
load on explicit request. A third-party consumer can require just the
libraries it needs. [Independent probe](../test/independent.el) exercises
a cancellable request with a local ACP peer and no application on the
load path. [Example](../examples/harness-example.el) uses a buffer queue.

## Data flow

```mermaid
flowchart TD
  User[Keyboard command] --> App[Application or external consumer]
  App --> Chat[Chat commands]
  Chat --> Turns[Chat session]
  Turns --> Render[Transcript]
  Render --> State[Buffer-local state]
  App --> Queue[Document queue or one-shot request]
  Turns --> Session[ACP session]
  Queue --> Session
  Session --> Agent[Agent process]
  Agent -->|deltas and outcomes| Session
  Agent -->|MCP over ACP| Tools[Session tool list]
  Tools -->|validated operation| Editor[Origin buffer]
  Session -->|callbacks| Owner[Live owner]
  Owner --> Events[Activity and review providers]
  Events --> ADE[ADE views]
  Owner --> UI[Scheduled display]
  App --> Jobs[Batch worker]
  Jobs -->|plain result| Owner
  Jobs --> Store[Local files]
```

## Source map

Core names below omit `harness-`. The [inventory script](../scripts/audit.el)
reads source without loading the target. Run from the repository root.

```sh
emacs -Q --batch -l scripts/audit.el > /tmp/harness.tsv
```

Each row gives a file, line range, declaration, first docstring line,
local symbol references, selected operations and literal imports.
A quoted callback can appear as a reference. Generated accessors,
runtime dispatch, optional tool registration and calls from external
configuration require manual inspection. Absence of callers alone cannot
establish that a command is dead.

| Owner | Files and responsibilities |
|---|---|
| Agent | `acp` owns processes, framing, requests and session generations. Optional `worker.py` batches adjacent compatible text updates. |
| Module | `harness.el` binds a document, queues turns, supports one-shot calls and releases sessions. `events` publishes local activity and can show it in every mode line. |
| Conversation | `chat` provides the interaction layer. `chat-session` owns turn and session lifetimes. `transcript` renders output. `chat-state` holds the draft, attachments and buffer-local fields. `markdown` decorates completed lines and aligns tables. `permissions` answers the agent's requests for leave. `sessions` lists and selects saved conversations. `delivery` settles one attempt. |
| Editor | `tools` declares MCP capabilities. `live` tracks origin, consent and undo. `follow` highlights reported changes. |
| Views | `ui` owns placement, key hints, input protection, cancellation and coalescing. `canvas` holds what an agent shows below its chat, updated in place. `table` owns stable rows and paging. `graph` navigates edges. `inspect` and `review` query local providers. |
| Local data | `jobs` isolates work and serializes writes. `archive` pages immutable segments. `anchor` resolves passages. `task` checks prerequisites and transitions. |
| ADE | `harness-ade` observes activity and owns the sidebar. `board` shows every agent as a card and compares attempts. `check` runs the project's check after a turn. `state` owns the v1 workspace record. `outbox` owns addressed drafts and delivery. `checkpoint` saves drafts and layouts. `spaces` filters views. `room` merges events. `history` reads retained messages. `tasks` coordinates assignments. `review` aggregates decisions. `files` and `worktrees` run Git operations. |
| Workbench | `harness-workbench` routes editor requests. Harness owns background project tasks. `live` and `chat` bind Workbench policy. `state` holds the single pending change, its Git transactions and the live refresh. `pipeline` brackets agent turns with detection and validation, and `charter` is its prompt. `review` shows the diff and tries, applies or rejects it. `undo` takes back commits and buffer edits. `git` runs history transactions without loading the chat UI. `validate` and `packages` check configuration. `extension` tracks reversible effects. `dashboard` presents them with the rest of the loaded configuration. `commands` generates quick buffer commands. `ledger` counts work done with and without a model in the Harness archive. |
| Coauthor | `harness-coauthor` routes commands. `notes` owns threads and persistence. `text` tracks source passages. `margin` renders cards and replies. `agent` owns scoped requests and tools. |
| Wiki | `harness-wiki` owns views and requests. `graph` reconciles links and backlinks. `index` scans and searches. `edit` handles local pages. `move` validates reviewed moves. `chat` exposes saved content and optional review. |

## Contracts checked during simplification

- One chat buffer owns a protected prefix and writable suffix. Use
  `harness-chat-transcript-end` to exclude drafts from searches.
  Replay and tool updates preserve point and mark. Temporary expansion
  checks for concurrent edits. The previous split editor is retired.
  Its file is a source-reload migration for old live buffers only.
- UI examples live in `examples/`. A shared action panel supplies context
  commands with a completion fallback. Keep normal typing in editable
  fields and native selection in read-only views. The owner revalidates
  IDs after interactive prompts.
- A workspace filters local chats and tasks. A group defines recipients.
  A room displays events. A layout captures window intent. Checkpoints
  keep drafts separate from layouts. Pending recovery records come from
  disk once. A cleared live draft cannot reappear from its prior save.
- Offline history, live search and conversation selection have different
  retention and privacy scopes. Combining their data implicitly could
  expose archived content during an ordinary live search.
- An interrupted delivery remains uncertain. Reconnect does not retry.
  Unbind cancels document work. Closing a view cancels pending reads.
  Durable writes and Git transactions outlive their presentation.

## Optional providers

ADE connects through Emacs hooks and optional command variables. Loading
twice must leave one observer. Unloading the entry feature removes its
subscriptions, cancels pending presentation and releases only commands
it still owns. Loaded support libraries and existing agents have separate
lifetimes. See [the fresh-process test](../modules/ade/test/provider-lifetime.el).
Use buffer-local cleanup for document resources and feature unload hooks
for global registrations. Avoid a second dependency container.

## Dependency and lifecycle checks

`make smoke` uses [clean-process assertions](../test/architecture.el) for
the chat layers, ADE state, Git worker and Wiki graph. The public entry
point remains `harness-chat`. An ACP callback captures the identity
of its session. A late reply cannot mutate a new conversation in the same
buffer. A module shutdown first detaches only its own buffers.

[Application lifetime checks](../test/lifetime.el) exercise repeated loads,
observer restoration, timer cleanup and cancellation of pending Wiki reads.
A feature owns its registrations. Removing a feature does not imply
recursive removal of other libraries or user buffers. Accepted Git writes
retain their transaction owner until the worker settles.

Wiki stores both resolved edges and readers of unresolved names. A saved
page invalidates its own outgoing links and readers of changed names.
Old and new targets receive updated diagnostics. Each published snapshot
shares untouched page values with its predecessor. Explicit refresh still
walks the vault in a worker. Publishing the snapshot copies hash tables
and updates sorted views in Emacs.

## What an agent sees

Tool names, their arguments and descriptions, the text a tool returns,
error messages and module instructions are an interface too. Its user is
a model. These rules come from reading agent traces, here and in
[browser-cmd](https://bes-dev.com/posts/where-desire-paths-lead/).

- **Accept what the model already writes.** When agents keep writing a
  call one way, make that way work. A line of instructions about the
  correct form is a fence across a path people walk anyway. Workbench
  takes `(harness-workbench-after org ...)` with or without the quote for this
  reason.
- **An action returns the state it produced.** A tool that changes
  something reports the result, so the agent does not spend a turn
  looking. The Workbench `check` tool answers with the verdict and the
  files it covered.
- **An error is a place to continue from.** Say what failed, where, and
  the next step. A missing library is reported with the advice to
  describe the function and see which file defines it.
- **Hide repeated work inside one tool.** Whatever agents assemble by
  hand in every task belongs in a tool. Agents built their own batch
  checks until `check` ran the real one.
- **Facts go in tool output, where the decision is made.** Add a line to
  the instructions only after a trace shows the model lacked that fact
  when it decided.
- **Change this interface from traces, and compare runs.** Run the same
  tasks before and after, read both traces and do not rely on the result
  alone. Use tasks the change was not tuned on.

These rules cover the agent's side only. Panels, keys and review follow
the [UI cookbook](ui-cookbook.md).

## Trust and responsiveness

Agents are free by default: all their tools, nothing asked. One core
setting, `harness-permissions`, narrows the tools, refuses or asks about
calls, and adds MCP servers, per application; applications keep no
permission settings of their own. The agent's requests for leave are
answered from it. Neither limit is execution isolation. Treat provider sessions,
local state files and enabled configuration as trusted inputs. Wiki agent
reads exclude unsaved overlays. Refactoring checks saved files again
before applying a move. Multi-file rollback cannot guarantee crash safety.

Tool results cross the MCP boundary as text. Decode UTF-8 bytes before limiting character counts. Structured results must fit as complete records. If encoding fails, respond with a short protocol error and keep the rejected payload out of the echo area.

Process filters schedule bounded work. UI refreshes coalesce by owner.
Batch workers handle heavy reads, transcript path verification and Git
jobs. A file link becomes active only after verification and a match
against the original text. Large result decoding,
graph assembly, user Lisp, GC and some file operations still run on the
editor thread. Paging limits rendering cost. Chat folding retains history
in memory. See [measurements](ui-cookbook.md#repeatable-load-checks).

Run `make workspace`, `make latency` and `make lint` on Emacs 30.1+
with elmee and Python installed. The integration suite uses disposable
fixtures. Test a narrow terminal and GUI separately before shipping.
