# Workbench

Inspect the running editor, automate a buffer edit or change how Emacs
starts. Workbench keeps persistent changes as reversible extensions in
ordinary Lisp files and records them in Git. Its dashboard and diagnostics
work without an agent. Requests use [Emacs Harness](../../README.md).

## Install

Use Emacs 28.1 or later and the [Harness source checkout](../../README.md#install).
Put the checkout root on `load-path`, then evaluate the following.

```elisp
(require 'emacs-harness)
;; For a separate configuration repository, set these before loading Workbench.
;; (setq workbench-config-root (expand-file-name "~/src/emacs-config/")
;;       workbench-extension-directory (expand-file-name "workbench.d" workbench-config-root))
(emacs-harness-use 'workbench)
(global-set-key (kbd "C-c g") workbench-command-map)
(workbench-extension-load)
```

Try `C-c g K` to inspect a key, `C-c g v` to check the editor and
`C-c g l` to open the dashboard. Press `?` in the dashboard or `C-c g ?`
from an editor buffer to discover actions.

For configuration requests, install [elmee](https://github.com/elmyx-labs/elmee)
on `PATH` and keep your configuration in a local Git repository. Review
your current changes first. `M-x workbench-setup` can initialize Git, add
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
chat. `emacs-harness-activity-mode` shows them in every mode line and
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
| `!` / `x` | Generate a command and run it here, or run the latest one again |
| `a` / `t` | Open the shared project chat or submit a background project task |

Project tasks use `emacs-harness-project-task`, also available in ADE.
They run in the current project chat and preserve any unsent draft and
its attachments. Workbench validation and Git rollback cover configuration
requests only.

## Dashboard

Use `n/p` or arrows to move, `g` to refresh and `q` to return. The
dashboard reads local state. Git history opens on demand in a separate
read-only buffer.

| Row | Keys |
|---|---|
| Extension | `RET` opens source. `SPC` previews effects, errors and overlapping extensions. `t` toggles. `l` shows file history. `D` asks before deleting the managed file. |
| File | A Lisp file the session loaded from the configuration root outside the managed directory. `RET` opens it. `l` shows its history. `A` asks the agent to rewrite it as reversible extensions, through the usual review. |
| Any | `N` starts a request. `c` opens chat. `d` reviews changes. `v` shows diagnostics. `m` shows the manual. `j` shows the journal. `h` shows configuration history. `u` undoes. |

Diagnostics report startup time, the number of functions run on every key,
failed and overlapping extensions, recent warnings and the state of the
pending change. The manual lists each enabled extension with the effects
it recorded.

## Quick commands

`C-c g !` generates one interactive command from your request and runs it
in the buffer you asked from, on the region captured at that moment. It
uses a fresh session without editor tools. The response must contain one
`workbench-cmd/` definition. Risky calls ask for approval first.
`C-c g x` runs the latest command again and `C-c g u` undoes its edits.
A quick command lasts for the session. Ask with `C-c g g` to keep one.

## Write an extension

Save this as `workbench.d/scroll-context.el` and evaluate the form.

```elisp
(workbench-extension scroll-context
  "Keep three lines visible above and below point."
  (workbench-set 'scroll-margin 3))
```

Use one extension per file. Define functions at top level. Inside the
extension use `workbench-key`, `workbench-set`, `workbench-hook`,
`workbench-advice`, `workbench-add`, `workbench-enable`, `workbench-disable`
and `workbench-timer`. For other reversible changes use
`(workbench-effect description apply-function undo-function)`.
`workbench-after` defers effects until a library loads.

Keep the body repeatable. When two extensions affect the same setting,
Workbench can temporarily undo the later extension and reapply it.
The `.off` file records disabled names. Loading only `workbench-extension`
and calling `workbench-extension-load` works without loading the chat stack.

## Customization

| Setting | Default | Purpose |
|---|---|---|
| `workbench-config-root` | `user-emacs-directory` | Configuration repository |
| `workbench-extension-directory` | `workbench.d/` under the root | Managed files |
| `workbench-confirm` | `(extension risky-code undo)` | Diff review, risky Lisp approval and history confirmation |
| `workbench-validate` | `batch` | Check startup in a child Emacs, check only parentheses with `parens`, or disable with `nil` |
| `workbench-validate-timeout` | `120` | Batch validation timeout in seconds |
| `workbench-repair-attempts` | `2` | Automatic repair attempts for failed checks |
| `emacs-harness-elmee-program` / `emacs-harness-elmee-args` | Harness settings | Agent program and arguments |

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

`M-x workbench-panic` stops Workbench activity and switches off managed
extensions for the current session. It cannot reverse arbitrary Lisp,
effects already executed by hooks, installed packages or external
processes. Workbench only attributes selected new files to the current
request.

Validation and risky-function screening are best-effort checks. Evaluating
generated Lisp and running an agent can affect your editor and filesystem.
Use trusted configurations and review changes. See the [Harness access
model](../../README.md#access-to-the-editor).

## Verification

Run `make -C modules/workbench all` for compilation, documentation checks
and ERT. Run `make workspace` from the checkout root for cross-module tests
with a local provider. The [keyboard tour](../../scripts/keyboard-tour.py)
also accepts `--gui`.

[Apache License 2.0](LICENSE)
