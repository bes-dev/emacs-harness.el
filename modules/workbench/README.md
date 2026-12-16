# Workbench

Turn what you keep asking for into code the editor runs without a model.
Ask once and a command is generated. Run it again with a key. Keep it and
it becomes a reversible extension in an ordinary Lisp file, validated,
reviewed and recorded in Git. A local ledger shows how much of your work
still needs a model.

The dashboard, diagnostics, manual and usage report work without an agent.
Requests use [Emacs Harness](../../README.md).

## Install

Use Emacs 28.1 or later and the [Harness source checkout](../../README.md#install).
Put the `lisp` directory of the checkout on `load-path`, then evaluate the following.

```elisp
(require 'harness)
;; For a separate configuration repository, set these before loading Workbench.
;; (setq harness-workbench-config-root (expand-file-name "~/src/emacs-config/")
;;       harness-workbench-extension-directory (expand-file-name "workbench.d" harness-workbench-config-root))
(harness-use 'workbench)
(global-set-key (kbd "C-c g") harness-workbench-command-map)
(harness-workbench-extension-load)
```

Try `C-c g K` to inspect a key, `C-c g v` to check the editor and
`C-c g l` to open the dashboard. Press `?` in the dashboard or `C-c g ?`
from an editor buffer to discover actions.

For configuration requests, install [elmee](https://github.com/elmyx-labs/elmee)
on `PATH` and keep your configuration in a local Git repository. Review
your current changes first. `M-x harness-workbench-setup` can initialize Git, add
the loader form to the init file, create a managed key binding and commit
those changes.

## A first change

1. Press `C-c g g` and ask “What does C-c d do here?” Workbench supplies
   the current buffer location and attaches the active region if present.
2. Ask “Set scroll-margin to 3 in future sessions.” Workbench takes a
   snapshot, lets the agent edit the configuration and validates the result.
3. Review the diff with `n` and `p`. Press `t` to switch the change on in
   the running session without committing it. Press `a` to keep it or `r`
   to take it back. Closing with `q` leaves the decision pending. Return
   with `C-c g d`.
4. Open `C-c g l`, select the extension and press `SPC` to inspect its
   recorded effects. Use `t` to disable or re-enable it.

Ask for a temporary change in plain words, such as “try a larger font for
now”. The agent changes the running editor and nothing on disk. Ask it to
keep the change when you want an extension.

Validation and Git work are published as activity of the configuration
chat. `harness-activity-mode` shows them in every mode line and
ADE lists them with other views.

Configuration chat uses the same review process. A follow-up during
review can refine the pending change. The [ADE review center](../ade/README.md#review-center)
also lists active Workbench reviews.

## Keyboard guide

These bindings follow `C-c g`. Choose another prefix in your init if needed.

| Key | Action |
|---|---|
| `g` / `c` / `k` | Send a request, open configuration chat or stop a request |
| `l` / `v` / `m` | Open the dashboard, inspect diagnostics or list what extensions add |
| `K` / `i` | Describe a key or a symbol using Emacs |
| `d` / `h` / `j` / `u` | Review a pending diff, browse Git history, see the session journal or undo |
| `!` / `x` / `p` | Generate a command and run it here, run the latest one again or keep it as an extension |
| `r` | Show usage: work with and without a model, and which extensions are used |
| `a` / `t` | Open the shared project chat or submit a background project task |

Project tasks use `harness-project-task`, also available in ADE.
They run in the current project chat and preserve any unsent draft and
its attachments. Workbench validation and Git rollback cover configuration
requests only.

## Dashboard

`C-c g l` opens the dashboard as a panel beside your work: on the right
when the frame is wide enough, otherwise below. Press it again or `q` to
leave. The panel follows a request without taking focus or moving your
cursor. A closed panel stays closed and shows the current state when you
reopen it.

```text
 Workbench · Needs you

 Needs you
   wrap prose softly and bind it
     ✓ Drafted   2 files · soft-wrap.el, init.el
     ✓ Checked   A clean Emacs starts with it
     ● Review    Waiting for your decision

 Quick command
   harness-workbench-cmd/upcase-title
     Ready to run again in your buffer

 ▾ Extensions · 1 of 2 on
   ● soft-wrap · C-c w · used 6×
     Wrap prose softly in text modes.
   ○ dark · off
     Use a dark theme after sunset.

 ▾ Files · 1 not reversible yet
   init.el
     Entry point

 ▸ Emacs now · 11 modes · 2 on every key

 ▸ Earlier · 3 in this session

 Without a model
   [######--] 9/11 actions

 ? more · d diff · a apply · r reject · t try
```

The request is one card: what you asked, then a fact you can check for
each stage. While the agent works the card shows what it reports. After
the request ends the card says how: applied, rejected, failed, answered
or undone. An extension card shows its state, the keys it binds and how
often it was used. The last card shows how much of the recorded work
needed no model.

Three more sections appear when they have something to say. **Also
waiting** lists decisions that wait in other Harness views, such as a
proposed edit in Coauthor. **Emacs now** lists what is in effect in the
running editor, whoever switched it on: global modes, functions run on
every key, timers and loaded packages. **Earlier** lists how the previous
requests of this session ended. The last two start folded.

The line at the bottom lists the keys for the card under the cursor.
While a change waits for you, the decision keys come first wherever the
cursor is. Use `n/p` or arrows to move between cards, `TAB` to fold a
section, `/` to search the panel and `g` to reload. Long text wraps under its card. Sources, diffs
and the chat open in the work area, and requests sent from the panel act
on the buffer there.

| Card | Keys |
|---|---|
| Request | `RET` opens the review, or the chat while the agent works. `SPC` shows the request, files and validation in full. During review `t` tries the change, `a` applies it and `r` rejects it. |
| Quick command | `RET` runs it again in your buffer. `SPC` shows its code. `p` keeps it as an extension. |
| Extension | `RET` opens source. `SPC` previews effects, errors and overlapping extensions. `t` toggles. `l` shows file history. `D` asks before deleting the managed file. |
| File | A Lisp file the session loaded from the configuration root outside the managed directory. `RET` opens it. `l` shows its history. `A` asks the agent to rewrite it as reversible extensions, through the usual review. |
| Also waiting | `RET` goes to the decision in its own view. |
| Emacs now | `RET` lists every entry with where it is defined: a configuration file, a package or Emacs. |
| Earlier | `SPC` shows the request and how it ended. |
| Without a model | `RET` opens the usage report. |
| Any | `N` starts a request. `!` generates a quick command. `c` opens chat. `k` stops. `d` reviews changes. `u` undoes. `v` shows diagnostics, `m` the manual, `s` usage, `j` the journal and `h` configuration history. |

Diagnostics report startup time, the number of functions run on every key,
the Harness modules loaded, the tools agents are offered, reviews pending
in any module, failed and overlapping extensions, recent warnings and the
state of the pending change. The manual lists each enabled extension with
the effects it recorded.

Every Harness agent is offered the manual as the `capabilities` tool, so
a project chat can use a command you already have instead of writing it
again.

The configuration's own agent also has a `check` tool. It runs the check
that decides whether a change is accepted and answers with the verdict
before the agent hands the change over. A failed extension is reported
with its file and the next step. When a request collides with what is
there, such as a key that is taken, the agent can ask you with `ask_user`.

## Quick commands

`C-c g !` generates one interactive command from your request and runs it
in the buffer you asked from, on the region captured at that moment. It
uses a fresh session without editor tools. The response must contain one
`harness-workbench-cmd/` definition. Risky calls ask for approval first.
`C-c g x` runs the latest command again and `C-c g u` undoes its edits.
A quick command lasts for the session. `C-c g p` asks for the latest one
as a persistent extension, through the usual validation and review.

## Usage

`C-c g r` reads the local ledger and shows, in total and per week, how
many actions called a model and how many ran code that already existed.
Requests, repairs and generated commands count as model work. Reruns of a
quick command and uses of an extension count as local work. An extension
is used when a key it bound with `harness-workbench-key` is pressed or a command
its file defines is run, by key or by `M-x`. The report also ranks
extensions by use and lists the ones that bind keys nobody pressed, which
are candidates for removal.

The ledger stores counts, extension names and generated command names in
`workbench-ledger/` under your Emacs directory. It stores no request text
and never leaves your machine. Set `harness-workbench-ledger-directory` to `nil`
to record nothing. An extension that only sets options or hooks has no
use to count. It is never listed as unused.

## Write an extension

Save this as `workbench.d/scroll-context.el` and evaluate the form.

```elisp
(harness-workbench-extension scroll-context
  "Keep three lines visible above and below point."
  (harness-workbench-set 'scroll-margin 3))
```

Use one extension per file. Define functions at top level. Inside the
extension use `harness-workbench-key`, `harness-workbench-set`, `harness-workbench-hook`,
`harness-workbench-advice`, `harness-workbench-add`, `harness-workbench-enable`, `harness-workbench-disable`
and `harness-workbench-timer`. For other reversible changes use
`(harness-workbench-effect description apply-function undo-function)`.
`harness-workbench-after` defers effects until a library loads.

Keep the body repeatable. When two extensions affect the same setting,
Workbench can temporarily undo the later extension and reapply it.
The `.off` file records disabled names. Loading only `harness-workbench-extension`
and calling `harness-workbench-extension-load` works without loading the chat stack.

## Customization

| Setting | Default | Purpose |
|---|---|---|
| `harness-workbench-config-root` | `user-emacs-directory` | Configuration repository |
| `harness-workbench-extension-directory` | `workbench.d/` under the root | Managed files |
| `harness-workbench-confirm` | `(extension undo)` | Diff review and history confirmation |
| `harness-permissions` | Harness setting | `(workbench :confirm t)` asks before risky Lisp; `:tools` limits the agent |
| `harness-workbench-validate` | `batch` | Check startup in a child Emacs, check only parentheses with `parens`, or disable with `nil` |
| `harness-workbench-validate-timeout` | `120` | Batch validation timeout in seconds |
| `harness-workbench-repair-attempts` | `2` | Automatic repair attempts for failed checks |
| `harness-workbench-ledger-directory` | `workbench-ledger/` in the Emacs directory | Local usage ledger, or `nil` to record nothing |
| `harness-elmee-program` / `harness-elmee-args` | Harness settings | Agent program and arguments |

Removing `extension` from the confirmation list allows successful changes
to be committed and activated automatically. Removing `undo` can allow
history changes without a prompt. Review your policy before using it.

## Recovery and limits

Git jobs run in a worker in interactive Emacs. Workbench rechecks pending
changes before applying a reviewed diff or undo plan. Undo works on the
commit at the tip of the current branch. A commit the upstream branch
already has is undone by a new commit, and Workbench refuses while your
uncommitted edits overlap it. A commit that exists only locally is
removed from history. Amending or rewriting history can break the
association with the original snapshot.

Trying a change covers managed extension files that passed validation. A
change that also edits other Lisp files must be applied to take effect.
After applying, such files are loaded again in the running session, which
can repeat their side effects. Restart when in doubt.

`M-x harness-workbench-panic` stops Workbench activity and switches off managed
extensions for the current session. It cannot reverse arbitrary Lisp,
effects already executed by hooks, installed packages or external
processes. Workbench only attributes selected new files to the current
request.

Validation shows that Emacs starts with the change. It does not show that
the change does what you asked: read the diff. Lisp the agent adds to
files outside the extension directory is not compiled for missing
functions. While it works, the agent can evaluate Lisp in your running
session to look things up.

Validation and risky-function screening are best-effort checks. Evaluating
generated Lisp and running an agent can affect your editor and filesystem.
Use trusted configurations and review changes. See the [Harness access
model](../../README.md#access-to-the-editor).

## Verification

Run `make -C modules/workbench all` for compilation, documentation checks
and ERT. Run `make workspace` from the checkout root for cross-module tests
with a local provider. The [keyboard tour](../../scripts/keyboard-tour.py)
also accepts `--gui`.

[MIT license](LICENSE)
