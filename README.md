# Emacs Harness

A shared Emacs client for ACP agents with editor tools served over the
same connection. A module owns its process and decides which tools to
offer. A buffer owns its conversation. A turn owns its source location.

## Install

On Emacs 29 or later you can install the package from GitHub.

```elisp
(require 'package)
(package-vc-install '(emacs-harness :url "https://github.com/bes-dev/emacs-harness.el"))
```

For a source checkout, clone the repository and add its directory to
your load path as shown below.

## Try it

Use Emacs 28.1 or later and put [elmee](https://github.com/bes-dev/elmee) on PATH. The full integration
has been exercised on Emacs 30.1 and elmee 0.2.0.

```elisp
(add-to-list 'load-path "~/work/emacs/emacs-harness.el")
(require 'emacs-harness)
```

Select some text, then run **M-x emacs-harness**. The project chat opens
with the selection attached. The prefix argument attaches a file or
directory reference. Nothing is submitted until you send it.

| In a chat | Action |
|---|---|
| RET / C-j | Send or steer / insert newline |
| M-p / M-n | Recall earlier or later input |
| C-c C-k | Cancel |
| C-c C-s / C-c C-n | Browse saved sessions / start fresh |
| C-c C-m / C-c C-/ | Model / skill |
| C-c C-r / C-c C-b | Rewind / branches, with elmee support |

**M-x emacs-harness-describe** shows the current connection, tools,
capabilities and queued module activity. **M-x emacs-harness-stop** cancels
a buffer's queued work. **M-x emacs-harness-undo** takes back a journaled
live buffer edit. Other changes, including files written independently by
the agent, require their own recovery mechanism.

## How to build a module

Use a queued session for a document, a single turn for a short isolated
task, or the provided chat UI for an interactive workflow. The core
can run independently. [Genie](https://github.com/bes-dev/genie.el)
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
| eval | Executes Lisp in the originating buffer with point and region restored |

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
| emacs-harness-tools.el | Tool constructor and editor tools |
| emacs-harness-live.el / emacs-harness-follow.el | Deferred actions, screening, journal and visible changes |
| emacs-harness-chat.el / emacs-harness-markdown.el / emacs-harness-sessions.el | Interactive chat, streaming display and session management |

The ACP layer uses stdio. Editor tools require the agent to advertise
`mcpCapabilities.acp`. The client answers `mcp/message` requests for
`tools/list` and `tools/call`. Chat supports elicitation, steering, usage,
compaction, child events and history where available. It does not expose
a network listener or implement every possible MCP method.

Run `make all` for strict compilation, checkdoc and isolated ERT tests.
With sibling checkouts run `make workspace` to check both modules and
the real local elmee process with a disposable HOME and stub provider.
Each module also accepts `HARNESS_DIR` in its Makefile.

## License

[MIT](LICENSE) © 2026 Sergei Belousov.
