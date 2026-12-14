# Workbench

Inspect the running editor, automate a buffer edit or change how Emacs
starts. Workbench keeps persistent extensions in ordinary Lisp files and
records configuration changes in Git. Its dashboard works without an
agent. Requests and generated commands use [Emacs Harness](../../README.md).

## Install

Use Emacs 28.1 or later and the [Harness source checkout](../../README.md#install).
Put the checkout root on `load-path`, then evaluate the following.

```elisp
(require 'emacs-harness)
;; For a separate configuration repository, set this before loading Workbench.
;; (setq workbench-config-root (expand-file-name "~/src/emacs-config/"))
(emacs-harness-use 'workbench)
(global-set-key (kbd "C-c g") workbench-command-map)
```

Try `C-c g K` to inspect a key, `C-c g v` to check the configuration and
`C-c g l` to open the dashboard. Press `?` in the dashboard or `C-c g ?`
from an editor buffer to discover actions.

For configuration requests, install [elmee](https://github.com/elmyx-labs/elmee)
on `PATH` and use a local Git repository for your configuration. Review
your current changes first. `M-x workbench-setup` can initialize Git, add
loader forms to the init file, create a managed key binding and commit
those changes. When managing startup yourself, create `workbench.d/`
under the configuration root and add `(workbench-extension-load)` after
loading the module. Existing users should read [Migration](#migration).

## A first change

1. Press `C-c g g` and ask “What does C-c d do here?” Workbench supplies
   the current buffer location and attaches the active region if present.
2. Ask “Set scroll-margin to 3 in future sessions.” Workbench takes a
   snapshot, lets the agent edit the configuration and validates the result.
3. Review the diff with `n` and `p`. Press `a` to apply or `r` to reject.
   Closing with `q` leaves the decision pending. Return with `C-c g d`.
4. Open `C-c g l`, select the extension and press `SPC` to inspect its
   recorded effects. Use `t` to disable or re-enable it.

Configuration chat uses the same review process. A follow-up during
review can refine the pending change. The [ADE review center](../ade/README.md#review-center)
also lists active Workbench reviews.

## Keyboard guide

These bindings follow `C-c g`. Choose another prefix in your init if needed.

| Key | Action |
|---|---|
| `g` / `c` / `k` | Send a request, open configuration chat or stop a request |
| `l` / `v` / `m` | Open the dashboard, inspect diagnostics or visit the manual |
| `K` / `i` | Describe a key or a symbol using Emacs |
| `~` / `w` | Toggle runtime mode or request persistence for runtime changes |
| `d` / `h` / `j` / `u` | Review a pending diff, browse Git history, see the session journal or undo |
| `!` / `s` | Generate and run immediately, or generate for later use |
| `x` / `C-u C-c g x` | Repeat the current command or select a previous one |
| `b` / `0`–`9` / `p` | Assign a register, run a register or request a permanent extension |
| `r` | Preview recurring activity and optionally request suggestions |
| `a` / `t` | Open the shared project chat or submit a background project task |

Project tasks use `emacs-harness-project-task`, also available in ADE.
They run in the current project chat and preserve any unsent draft and
its attachments. Workbench validation and Git rollback cover configuration
requests only.

## Dashboard

Use `TAB` to switch views, `n/p` or arrows to move, `g` to refresh and
`q` to return. The dashboard reads local state. Git history opens on
demand in a separate read-only buffer.

| View | Keys |
|---|---|
| Extensions | `RET` opens source. `SPC` or `e` previews effects, errors and overlapping extensions. `t` toggles. `l` shows file history. `D` asks before deleting the managed file. |
| Commands | `RET` or `SPC` shows generated code. `x` asks before running in the buffer that opened the dashboard. `b` assigns a digit. `P` requests a persistent extension. |
| Both | `N` starts a request. `s` generates a command. `c` opens chat. `d` reviews changes. `v` shows diagnostics. `j` shows the journal. `h` shows configuration history. `u` undoes. |

A command register retains the function it was assigned even if a later
generation uses the same name. Commands and registers last for the current
Emacs session. To keep a command, review the extension proposed by `P`.

## Local automation and privacy

- **Runtime mode** asks the agent to work in memory. Detected configuration
  edits are restored. To persist selected behavior, press `C-c g w` and
  describe what to keep.
- **Command generation** uses a fresh session without editor tools. The
  response must contain one interactive `workbench-cmd/` definition. The
  quick command runs at the captured location. Use `s` and preview its
  source in the dashboard when you want to inspect it before running.
- **Suggestions** count repeated commands, file names, build commands,
  shell history and Workbench requests locally. These may contain sensitive
  data. Inspect the summary first. Press `q` to discard it or `C-c C-c`
  to send it to a separate agent without editor tools. Selecting an idea
  starts a configuration request. Receiving suggestions applies nothing.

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
| `workbench-extension-directory` | `workbench.d/` | Managed files, with fallback to the legacy directory |
| `workbench-manual-file` | `WORKBENCH.md` | Configuration guide relative to the root |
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
changes before applying a reviewed diff or undo plan. Configuration undo
can remove a commit from the tip of the current branch. It checks for
overlapping local edits. Amending or rewriting history can break the
association with the original snapshot. Keep backups and avoid using
history undo on a published branch.

`M-x workbench-panic` stops Workbench activity and switches off managed
extensions for the current session. It cannot reverse arbitrary Lisp,
effects already executed by hooks, installed packages or external
processes. Some changes outside managed files need a restart. Workbench
only attributes selected new files to the current request.

Validation and risky-function screening are best-effort checks. Evaluating
generated Lisp and running an agent can affect your editor and filesystem.
Use trusted configurations and review changes. See the [Harness access
model](../../README.md#access-to-the-editor).

## Migration

Workbench replaces Genie. Change `(emacs-harness-use 'genie)` to
`(emacs-harness-use 'workbench)` and bind `workbench-command-map`.
Use `workbench-extension-load` in your init. Restart once if the previous
implementation is already loaded. No history rewrite or file move is needed.

- The old module selector loads a compatibility entry point. Existing
  `genie-wish` forms and their effect helpers also work in managed files.
- If `workbench.d/` does not exist, Workbench reads the existing `wishes/`
  directory, including `.off`. If both exist, set the directory explicitly.
- The manual falls back to `GENIE.md`. Undo recognizes `genie:` commits
  and their original `refs/genie/pre/` snapshots.
- The old review option `wish` corresponds to `extension`. In the dashboard
  `d` now opens the diff. Deletion moved to uppercase `D`.

## Verification

Run `make -C modules/workbench all` for compilation, documentation checks
and ERT. Run `make workspace` from the checkout root for cross-module tests
with a local provider. The [keyboard tour](../../scripts/keyboard-tour.py)
also accepts `--gui`.

[Apache License 2.0](LICENSE)
