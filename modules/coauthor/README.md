# Coauthor

Ask for feedback while writing an essay in Emacs. Opening a document,
typing and saving are local. Only explicit requests start the agent.
Requires Emacs 30.1, [Emacs Harness](../../README.md#install) 0.2.0
and an ACP agent supporting MCP over ACP. The default is elmee with an
allowlist of four Coauthor tools. The model and effort default to the
agent's configuration.

```text
  A small observatory                 | Coauthor · 2 notes
                                      |
1 The telescope was ready by dusk.    | > 1  “The telescope…”
                                      |      What changed after sunset?
2 The first image surprised us.       |   2  “The first image…”
                                      |      Which detail surprised you?
```

## Setup

Install the runtime once, then add the bindings you want.

```elisp
(require 'emacs-harness)
(emacs-harness-use 'coauthor)
(global-set-key (kbd "C-c d") #'coauthor)
(add-hook 'find-file-hook #'coauthor-restore)
```

## One key

`C-c d` takes you to the co-author.  What it does depends on where the
cursor is, and the bottom line of the margin always says which:

| The cursor is | `C-c d` |
|---|---|
| on an empty page | tell what the essay is about: the co-author offers three ways to tell it, you pick one by its number, and a skeleton comes as text to accept |
| on a selection, in a paragraph | say something about it |
| on an empty line | ask from there: the co-author reads the draft and knows the place |
| on a note | open it |

Use `C-u C-c d` to open the overview directly. `C-c ?` offers
contextual actions with completion and `C-c C-l` opens the ADE sidebar when installed, otherwise the buffer switcher.

## The margin

The margin opens on the right, or below the text on narrower frames.

**The list** holds the notes — yours and the co-author's — in the order of
the text; each has a number, shown beside its passage.  **A note**, opened
with `RET`, fills the column: its passage, the whole talk, and a field to
write in.  A note you are about to write looks the same, with the cursor
already in the field.  What you write there you end with `C-c C-c`, to send
it to the co-author, or with `C-c C-n`, to keep it as a note of your own,
which asks nobody.  Text the co-author suggests is drawn in the document as
a tracked change.

| In the list | |
|---|---|
| `n` `p` | next, previous note |
| `s` / `o` | search open notes / visit the selected passage |
| `b` | resume the latest hidden draft in this margin |
| `q` from the list | close and return to the original writing position |
| `RET` | open the note |
| `c` | write about where the cursor is in the text |
| `P` | proofread the selection, or the whole draft |
| `A` | accept all the fixes of proofreading |
| `w` | check materials once for this paragraph or selection |
| `+` | add a directory of materials |
| `x` | cancel this document’s active and queued requests |
| `q` | back to the text |

| In a note | |
|---|---|
| `r` or `TAB` | to the field |
| `a` `k` | accept, reject the suggested text |
| `1`–`9` | pick the way the co-author numbered |
| `d` | done: take the note off the margin |
| `n` `p` | next, previous note |
| `q` | back to the list |
| `C-c C-c` `C-c C-n` `C-c C-k` | in the field: send, keep, back to the list |
| `C-c C-w` / `C-c C-p` | check materials / proofread from the field |
| `C-c C-x` | stop from the field |
| `C-c C-j` | switch between the field and the note |
| `C-c C-k` | hide the field and keep its draft in memory |

## Working asynchronously

Keep writing after sending a request. One session handles each document’s
requests in order. The header shows the current stage, elapsed time and
queue length. The margin lists pending work and the last outcome. Open a
discussion to see the reply as it arrives. Press `?` outside the field for
recent activity, including tool calls. The timer stops when work ends.
Stopping drops queued requests. A transport failure also clears the queue
and reports how many requests were dropped. To leave a conversation or
recover from a missing session, use `M-x coauthor-new-session`.

- **Send** shares the question and passage. The agent can request a snapshot
  of the accessible draft at send time. Local note messages are omitted.
- **Proofread** sends the selection or accessible draft for mechanical fixes.
  Changes to that scope while waiting require another pass. Ambiguous fixes
  are skipped. Changed passages cannot be overwritten by stale proposals.
- **Check materials** sends one passage. The agent can list and read local
  Markdown, Org and text files beside the draft and in directories added
  with `+`. The tool skips hidden files, symlinks, subdirectories and the
  draft itself. It reads up to 400,000 bytes per file. Discussion requests
  can also use this tool. Review the directory contents before sending.
- Earlier turns remain in the document session. Starting a new session
  leaves the old history on disk. A custom agent command can expose
  additional tools.

The old read-along setting is ignored. There is no background reader.

```elisp
(setopt coauthor-model nil coauthor-effort nil)
```

Notes are kept in `~/.emacs.d/coauthor/`, one file per document.

Note contents and source lookups use isolated batch Emacs jobs.
Pending saves are coalesced per document. A cold read attaches notes
to the current text. Failed reads block writes to avoid overwriting the
old file. Use `M-x coauthor-save-notes` to retry a failed write.

## Development

`make all` compiles with warnings as errors, runs checkdoc and the tests.

| File | Holds |
|---|---|
| `coauthor.el` | the mode and the commands |
| `coauthor-margin.el` | the column: the list, a note, the field |
| `coauthor-text.el` | numbers and tracked changes in the document |
| `coauthor-notes.el` | the notes and their storage |
| `coauthor-agent.el` | explicit requests, queue and tools |
| Emacs Harness | ACP, MCP tools, process lifecycle, queue and progress |

Run `python3 scripts/acp.py` for an isolated integration
test with real elmee and a local model stub. Add `--with-genie` to exercise
the bundled Genie module in the same Emacs instance. Run
`M-x emacs-harness-describe` in the document to inspect the connection.
