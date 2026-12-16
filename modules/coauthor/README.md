# Coauthor

Ask for feedback while writing an essay in Emacs. Opening a document,
typing and saving are local. Only explicit requests start the agent.
Requires Emacs 30.1, [Emacs Harness](../../README.md#install) 0.3.0
for local notes. Discussions require an ACP agent supporting MCP over ACP.
The default is elmee with all its tools; `harness-permissions` can
narrow it to the four Coauthor tools. The model and effort default to the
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
(require 'harness)
(harness-use 'coauthor)
(global-set-key (kbd "C-c d") #'harness-coauthor)
(add-hook 'find-file-hook #'harness-coauthor-restore)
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

Use `C-u C-c d` to open the overview directly. Use `C-u C-u C-c d` or
`M-x harness-coauthor-local-note` to start a local note on the selection or paragraph. `C-c ?` offers
contextual actions with completion and `C-c C-l` opens the ADE sidebar when installed, otherwise the buffer switcher.

## The margin

The margin opens on the right, or below the text on narrower frames.

### Local notes

In Wiki press `C` on a page entry or `C-c k C` in an article to start a
local note. Clearing a local edit and hiding it preserves the empty edit
when resumed. The saved note stays unchanged until submission.

Press `c` in the overview, type and press `C-c C-c` to save locally. Press
`e` to edit your last message or `C-u e` to choose an earlier one. When a
thread contains only agent messages, `e` adds your own annotation. Both
save keys in the local composer keep the text on this device. The header
identifies this mode. Local editing leaves the source document untouched.

Use `d` to resolve a thread or `D` to delete it after confirmation.
Deletion removes its anchor, proposals, conversation and hidden drafts
from the local notes. Previously submitted turns remain in the agent
session. Finish or stop outstanding requests for that thread before
editing or deleting it.

### Discussions

Open a card with Return. The heading shows the latest decision, open
question or next step. Each discussion request asks for a one-line topic
alongside its answer, without a second model call. A reply without a topic
uses an excerpt marked **Latest**. Old conversations work without migration.
The topic records the agent's interpretation at its last reply. It does
not accept changes or resolve a thread.

The most recent two messages are visible by default. Press `h` to see the
full history. Press `r` to reply. Sending a question keeps the cursor in
the reply field. Use `C-c C-j` for note commands. In the regular discussion field,
`C-c C-c` sends the message and `C-c C-n` saves it locally. Suggested
edits appear in the document for review.

| In the list | |
|---|---|
| `n` `p`, `C-n` `C-p`, down/up arrows | move by whole cards, including multiline cards |
| `s` / `o` | search open notes / visit the selected passage |
| `b` | resume the latest hidden draft in this margin |
| `q` from the list | close and return to the original writing position |
| `RET` | open the note |
| `c` | create a local note at the document cursor |
| `e` / `C-u e` | edit your latest message / select one |
| `d` / `D` | resolve / delete the selected thread |
| `L` | open this document’s activity log |
| `?` or `H` | choose an action in the same context menu |
| `P` | proofread the selection, or the whole draft |
| `A` | accept all the fixes of proofreading |
| `w` | check materials once for this paragraph or selection |
| `+` | add a directory of materials |
| `x` | cancel this document’s active and queued requests |

| In a note | |
|---|---|
| `r` or `TAB` | to the field |
| `R` | confirm sending the last unanswered message again, without duplicating it locally |
| `h` | toggle earlier exchanges |
| `e` / `D` | edit your message locally / delete this thread |
| `C-c C-i` | inspect the local discussion context and material access |
| `L` or `C-c C-a` | open the log outside or inside the field |
| `a` `k` | accept, reject the suggested text |
| `1`–`9` | pick the way the co-author numbered |
| `d` | done: take the note off the margin |
| `n` `p`, `C-n` `C-p`, down/up arrows | move by whole cards, including multiline cards |
| `q` | back to the list |
| `C-c C-c` / `C-c C-n` | send / keep in a discussion. Both save locally in a local composer |
| `C-c C-q` | discard unsaved input after confirmation |
| `C-c C-w` / `C-c C-p` | check materials / proofread from the field |
| `C-c C-x` | stop from the field |
| `C-c C-j` | switch between the field and the note |
| `C-c C-k` | hide the field and keep its draft in memory |

The divider labels the editable part of a note as **Reply**,
**New note** or **Local note**. History and generated cards are protected.
Use `C-c C-e` to expand the field for longer text. In that editor,
`C-c C-c` copies back without sending and `C-c C-k` hides the draft.
`?` above the field and `C-c ?` inside it open grouped actions.
A plus count in the mode line indicates additional shortcuts.

## Moving notes with the text

New snapshots include a document digest, the quote and up to 48 characters
on each side. Coauthor uses the saved position only when the revision still
matches. In a changed document, the surrounding words help distinguish copies.
Older snapshots require a unique quote. An empty insertion point needs context.

When a passage cannot be identified, the note stays visible as **unresolved**.
Select the exact quote in the document and run `M-x harness-coauthor-reattach`.
For an insertion, place point at the intended location. Confirm the location
and review the proposal before applying. Reattachment is local. It never
submits the passage or applies a replacement automatically.

With ADE loaded, proposed edits and unresolved anchors appear in the
review center. Plain personal annotations do not create review rows.
Use `C-c C-i` in the margin to inspect unsent input, the passage and
possible tool access. Previewing a draft is local. Discussion, proofreading
and source checks have different scopes as described below.

## Working asynchronously

Keep writing after sending a request. One session handles each document’s
requests in order. The header shows elapsed time, queue length and
the stop key while work runs. Open a discussion to see the reply as it arrives.
Press `L` from the list or note, or `C-c C-a` from the field, for a separate
read-only activity buffer showing the model, pending work and recent tool
events. Press `q` to leave the log. The timer stops when work ends.
After a process exit, the log includes the exit code or signal when available.
Open the note, leave the input field with `C-c C-j` if needed and press `R`.
Check the message before confirming. This uses the current passage and may
repeat work the previous agent completed before disconnecting. No request
is retried automatically. Stopping drops queued requests. A transport failure also clears the queue
and reports how many requests were dropped. To leave a conversation or
recover from a missing session, use `M-x harness-coauthor-new-session`.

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
  leaves the old history on disk. `harness-permissions` can limit
  the tools.

The old read-along setting is ignored. There is no background reader.

```elisp
(setopt harness-coauthor-model nil harness-coauthor-effort nil)
```

Notes are kept in `~/.emacs.d/harness-coauthor/`, one file per document.

Note contents and source lookups use isolated batch Emacs jobs.
Pending saves are coalesced per document. A cold read attaches notes
to the current text. Failed reads block writes to avoid overwriting the
old file. Use `M-x harness-coauthor-save-notes` to retry a failed write.

## Development

`make all` compiles with warnings as errors, runs checkdoc and the tests.

| File | Holds |
|---|---|
| `harness-coauthor.el` | the mode and the commands |
| `harness-coauthor-margin.el` | the column: the list, a note, the field |
| `harness-coauthor-text.el` | numbers and tracked changes in the document |
| `harness-coauthor-notes.el` | the notes and their storage |
| `harness-coauthor-agent.el` | explicit requests, queue and tools |
| Emacs Harness | ACP, MCP tools, process lifecycle, queue and progress |

Run `python3 scripts/acp.py` for an isolated integration
test with real elmee and a local model stub. Add `--with-workbench` to exercise
the bundled Workbench module in the same Emacs instance. Run
`M-x harness-describe` in the document to inspect the connection.
