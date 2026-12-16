# Harness Wiki

Browse a local Markdown folder, an Obsidian vault, a documentation tree or
a structured project library in Emacs 30.1+. Search, follow backlinks and
edit offline. An optional ACP conversation can search, cite and write saved pages.

## Open a directory

Add the checkout's [`lisp` directory](../../README.md#install) to your load path.

```elisp
(require 'harness)
(harness-use 'wiki)
(global-set-key (kbd "C-c k") harness-wiki-map)
```

Press `C-c k O` or run `M-x harness-wiki-start`. Choose an existing folder,
create a structured knowledge base in a new directory, or reopen a recent
folder. Opening a folder leaves its files and layout intact. The local
index, profile selections and recent folders live in memory.

For a quick test, choose **Open a folder**, select an existing empty
directory and press `N` after indexing finishes. Enter
`notes/First trip`, add `- [ ] Check the timetable`, then save with
`C-x C-s`. Press `C-c k a`, visit the task with Return and toggle it
with `C-c C-t`. Markdown pages need no front matter.

**Create a knowledge base** starts a structured library in a new directory.
Press `N` and enter a project name, category and title. For example, `demo`,
`guides` and `First trip` create an unsaved draft at
`projects/demo/guides/first-trip.md`. Save with `C-x C-s`.

To keep a default folder for `C-c k w` and enable Wiki commands on direct
file visits, add these optional settings. The Markdown major mode stays active.

```elisp
(setq harness-wiki-directory (expand-file-name "~/example-wiki/"))
(harness-wiki-global-mode 1)
```

## Folder profiles

The header identifies the active profile. Press `P` in the overview to
switch or redetect it. Use `C-u M-x harness-wiki-open` to choose before
indexing. Detection checks the following markers in order.

| Profile | Detection | Local Markdown scope |
|---|---|---|
| Knowledge Base | `projects/` plus `index.md`, `log.md`, `raw/` or `resources/` | Project and resource pages, root index and log, source maps and read-only source IDs |
| Obsidian | `.obsidian/` inside the chosen folder | Visible pages and inline tags such as `#research/next` |
| Documentation | `README.md` or `.git` plus a documentation folder | Root pages, nested `README.md` files and files under any `docs/`, `doc/`, `adr/`, `adrs/` or `documentation/` |
| Markdown | Other folders | Visible pages at the root and in subfolders |

All profiles skip hidden paths, symlink entries and the top-level
`chats/` and `archive/` directories. Outside Knowledge Base, Wiki also
skips top-level `raw/` and directories named `node_modules`, `vendor`,
`dist`, `build` or `target`. Choose Markdown to browse a repository
with documentation outside the standard folders. Git ignore rules do
not limit Wiki search. Review the folder before granting agent access.

To restrict a folder to specific paths, register a profile with a symbol,
a label, top-level directories and root page IDs without `.md`. Either
list can be `t` for all permitted entries. The same definition goes to
the search and indexing workers.

```elisp
(add-to-list 'harness-wiki-profiles
             '(lab "Lab notebook" ("experiments" "papers") ("Overview")))
(harness-wiki-open "~/research/" 'lab)
```

Wiki resolves `[[page|label]]`, aliases, relative Markdown links such as
`[setup](../Getting%20Started.md#first-run)` and simple heading fragments.
Use `C-c C-l` to insert a relative Markdown link in a documentation or
plain Markdown folder. Knowledge Base and Obsidian insert Wiki links.
Following `![[photo.png]]` locates the attachment in Dired on demand.
Attachment contents stay outside the page index and Wiki tools. The
parser covers common inline links and ATX headings. It does not execute
Obsidian plugins, render transclusions or implement full CommonMark.

## Reading a Wiki

Home lists open articles in buffer recency order, then pages and folders.
In Knowledge Base it shows the authored vault index, projects and resources.
A project starts with its contents and current state
when available. Descriptions help you pick an article. Use `m` for maintenance,
source maps and the activity log. Agenda, changes and link diagnostics open
the file directly for work.

Return on an article opens a read-only view of the same file buffer.
Follow links by title or alias. The reader hides front matter and adds
foldable ATX headings. Install `markdown-mode` for inline Markdown formatting.
Direct file visits keep the editor and unsaved buffers stay editable.
Use `e` to see the source and `C-c C-r` to resume reading. Toggling applies
to every window showing that buffer. Read-only sources stay protected.
On pages of 250,000 characters or more the reader skips heading and link
decoration. Use `i` and `M-.` there. Wiki keeps no separate reading history on disk.

| Reader keys | Action |
|---|---|
| `M-n M-p` and `TAB` | Visit visible headings and fold or expand a subtree |
| `i` and `b` | Pick a heading or open contents and backlinks |
| `n p RET` | Visit visible Wiki links and follow one |
| `l r` | Travel back and forward through xref history |
| `/ j h` | Search, jump to a page, return home |
| `k D C` | Open chat, draft a discussion, switch to the editor for a local note |
| `?` | Show available actions |

## Rearrange an article

Press `e` to edit. Place point in a section and press `C-c <up>` or
`C-c <down>` to swap it with a sibling, including all its subsections.
The command uses the latest buffer text. It cannot cross a parent heading,
move across a generated contents marker or operate on a narrowed page.
One undo restores the move. Save with `C-x C-s` when ready.

## Read mentions in context

Press `b` in the reader or `C-c C-b` in the editor. Under **Linked from**,
each referring line has a short excerpt. The count is the number of referring
pages. Multiple links to the same page on one line share a row.
Use `n` and `p` to choose a mention, `SPC` to preview it or Return to visit
the link. Press `l` in the reader to return to the row. Source declarations
open in Markdown so their metadata is visible. Refresh with `g` to include
unsaved edits. The index worker builds the excerpts locally.

## Link graph

Press `G` on a page row or `C-c k G` in an article. The graph follows
resolved links, source maps and backlinks in the current local index.
Refresh the overview with `g` to include recent edits. Link health lists
missing and ambiguous targets separately.

Use `n/p` to move, `TAB` to focus a node, `l/r` to retrace a route,
`+/-` to adjust depth and `j` to jump by page ID. Return opens the page.
On a branch, `o` visits the first matching reference in the linking page,
including a source declaration. A cycle is marked ↻ and a repeated
branch is marked ↩. Use `q` to leave the graph.

## Preview, filter and annotate

Use `SPC` on a page row or graph branch for a local preview. Branch
previews show the linking page around its first matching reference.
Return with `q`. Use `C` on a page row or `C-c k C` in an editable page
to write a local Coauthor note. Entering the note starts no agent.

Use `Q` in the overview to combine indexed filters. All terms must match.
Plain terms search title, page ID and description. Use `/` for full text.

| Query | Result |
|---|---|
| `path:projects/demo/ has:task` | Pages with open tasks in a project |
| `tag:travel kind:article` | Articles tagged travel |
| `links:resources/demo/guide` | References to an exact page ID |
| `has:question is:changed` | Changed pages with open questions |

## Moving a saved article

In the Knowledge Base overview press `M` on an article. Enter a root-relative ID
without `.md` in an existing project or resource directory. Review the
file list and link counts. Close affected pages and save pending Wiki
edits before confirming with `C-c C-c`. Press `q` to leave the preview.

A worker checks the plan again before writing. It updates resolved Wiki
links, preserving labels and fragments. Ambiguous links, read-only
references, hard links and conflicting destinations block the move.
The operation handles links recognized by this index. External references,
independent task source records and private note
stores are outside its scope. Review relative Markdown references manually before moving a linked page. Use a clean, backed-up vault without
concurrent writers. A normal write failure triggers rollback. A process
crash during a multi-file move may require recovery from backup.

## Local edits and tasks

Refresh the overview with `g` or search with `/` to include unsaved
Wiki page buffers in the same root. Raw sources are excluded from this
override. The agent's search and read tools still use saved files.
A selection explicitly submitted to chat can include unsaved text.

With [ADE](../ade/README.md#task-board) loaded, press `J` on an agenda row
or `C-c k J` in a page. Review the title in the minibuffer. The board saves
the task and its source location, including the original line or excerpt,
locally. Press `o` on the board to return to the page. Completing the task
leaves the Markdown unchanged. Use `C-c C-t` to toggle a checkbox explicitly.

## Knowledge Base directory format

```text
index.md                         optional home
log.md                           optional activity log
projects/demo/index.md           optional table of contents
projects/demo/context.md         open questions and decisions
projects/demo/guides/first-trip.md
projects/demo/notes/field-test.md
resources/transit/context.md
raw/timetables/_map.md           source map
raw/timetables/01.md             original source
```

Use one Markdown file per article. The reader understands simple scalar fields, comma-separated lists in brackets and indented list items for aliases, tags and sources. It does not implement full YAML. The index recognizes ATX headings, unchecked tasks and lists under the configured context headings. Customize `harness-wiki-agenda-headings` for other languages.

```markdown
---
title: First trip
description: Route planning
aliases: [journey]
category: guides
tags: [travel, rail]
sources: [raw/timetables/]
created: 2026-01-01
updated: 2026-01-01
---

# First trip

See [[projects/demo/notes/field-test|field notes]].
- [ ] Check the timetable
```

Use `[[journey]]`, `[[first-trip#First trip]]` or a path without the extension. Several matches prompt for a choice. The link report lists unresolved and ambiguous names, articles with no incoming references and old dates. Age defaults to 90 days. The report checks page names, not heading freshness.

## Discover actions

With the example prefix, press `C-c k ?` to browse Wiki commands. In an
article use `C-c ?` for page operations. In the overview use `?`. Read-only
source pages omit editing actions. Jump and capture can start the first
local index on demand. Continuing to type cancels the pending navigation.

## Keyboard routes

| Location | Keys | Action |
|---|---|---|
| Overview | `o P` | Choose a folder or change profile |
| Overview | `n p RET TAB` | Move, open, fold the current section |
| Overview | `l r h g q` | Back, forward, home, refresh, quit |
| Overview | `j / x t` | Choose by title or path, search, cancel search, browse a tag |
| Overview | `a ! v` | Agenda, link report, changed pages |
| Overview | `b d L` | Connections, Git diff against HEAD, recent history |
| Overview | `i N k D ?` | Evidence note, article, chat, discuss, action palette |
| Page | `M-.` or `C-c C-o`, then `M-,` | Follow and return with xref |
| Page | `C-c C-l` or completion after `[[` | Insert a link, optionally labeling a selection |
| Page | `C-c C-b C-c C-j C-c C-t` | Connections, heading picker, toggle a task |
| After `C-c k` | `w j / a t h v !` | Home, jump, search, agenda, tags, connections, changes, health |
| After `C-c k` | `c n l o T` | Capture selection locally, new article, insert, follow, regenerate project contents |
| After `C-c k` | `k d b i r s` | Chat, discuss, discuss alias, draft evidence in chat, review, optional sync |

Knowledge Base capture creates missing directories and leaves a new page unsaved. On save, an existing plain `updated` date is refreshed. To generate contents, add standalone `<!-- toc:start -->` and `<!-- toc:end -->` lines to the project index. Review the replacement and use standard undo or save. Git views inspect saved files. Untracked files have no HEAD diff. No automated commits or synchronization occur. Bind a deployment-specific interactive command to `harness-wiki-sync-function` if needed.

## Data flow

A single save reads the saved page in a worker. The graph updates outgoing
links, readers of changed names and diagnostics for the affected targets.
Aliases, ambiguous basenames, deleted pages and previously missing targets
are included. Overlapping refreshes coalesce. Use `g` after external edits
to scan file stamps and reconcile additions, changes and deletions.
Changing agenda rules triggers a fresh index.

Search ranks title, ID, tags, aliases, description and body and returns up to 80 results. Each root has its own overview, history and conversation.

The active profile sets the local scope. Top-level chat and archive directories, dotfiles and symlink components are outside the index. Raw chunks contribute IDs only. Open raw files read-only through the wiki. Search covers source maps. This is a local trusted-files workflow, without filesystem sandboxing.

## Agent access

Opening a folder starts no agent. Press `k` for chat or `D` for a draft.
The first chat for a folder and profile asks for permission to let an
agent work there. Closing the chat ends that approval. To preapprove an
exact folder for any selected profile, add its absolute path to
`harness-wiki-agent-roots`. Changing profiles invalidates outstanding tool
results and prevents the previous chat from querying the new scope.
Previously sent messages remain part of that conversation.

The default chat runs `elmee --acp` in the wiki folder with all of the agent's own tools: it can read, edit, move and delete files and run commands, with your rights and without asking. Keep the folder under Git to take a change back. Three MCP tools served over ACP add what the agent lacks. `wiki_search` returns up to twelve complete matches within a 6,000-character JSON budget. `wiki_read` reads up to 12,000 characters from a page or source map. `wiki_write` creates or rewrites a page by ID and saves it at once without opening it; a buffer already visiting the page is reloaded. Follow the `[[page]]` link in the answer to read the result. It refuses raw sources, IDs outside the profile and pages that hold unsaved changes. The chat displays the vault name. The index refreshes when a turn ends. Opening chat prepares a conversation. Sending with Return can share tool results and selected passages with the configured provider. Page discussion references saved contents. Select text explicitly to include unsaved edits. Inspect staged attachments before sending. Use `C-c C-k` to stop. Follow citations in the answer as links.

Review uses [Coauthor](../coauthor/README.md) separately. Its draft tool can read the current document snapshot during discussion. Wiki page mode disables Coauthor's adjacent-material lookup. Review suggested edits in the document before saving. Changing the ACP command or using another assistant changes the trust boundary.

## Verify

Run `make -C modules/wiki all` from the checkout root. Run `make workspace` to exercise real elmee and a loopback provider on synthetic pages with and without the external worker.

[MIT](LICENSE)
