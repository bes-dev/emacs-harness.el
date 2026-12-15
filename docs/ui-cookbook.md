# Emacs interfaces for agent applications

**The Emacs Harness UI cookbook** · Recipes for Emacs 30.1 · Core supports Emacs 28.1+

A writer stops mid-sentence, selects a paragraph for review, writes two more lines and starts a second question. Seven agent events arrive. If any of them moves point, covers the document or changes the meaning of the next key, the interface has failed. Design for this sequence before drawing the empty screen.

**A single stretch of text in Emacs can be a result, a navigation target and a place to act.** Search it, copy it, expand it, visit the source or run Lisp on it. Use graphics where precision and density help someone decide.

[Choosing a view](#choose) · [Limits](#limits) · [Layout](#layout) · [Navigation](#navigation) · [Text and graphics](#visuals) · [Events](#async) · [Applications](#applications) · [Measurements](#measure) · [Release checks](#review)

For Herdr, Orca and load tests with real PTY input see the [multi-agent workshop](../modules/ade/docs/agent-workspaces.md).

## Try it in three minutes

From the checkout root launch a separate Emacs.

```sh
emacs -Q -L . -l emacs-harness -f emacs-harness-ui-demo
```

1. Press `n` and `RET` to expand a section without losing its neighbors. `i` visits the corresponding GNU manual node. Leave Info with `q`.
2. Press `g` and move between sections. Watch the counter change while your reading position stays put. Stop the simulated stream with `x`. Press `g` again and wait for Done.
3. Press `q`. Resize and reopen the lab. Compare right and bottom placement. Resizing an open lab preserves its side.
4. Run `M-x emacs-harness-ui-inspect` in your document. Compare with `emacs -Q -nw -L . -l emacs-harness -f emacs-harness-ui-inspect`. Copy the meter into a plain buffer without properties. Its label and scale remain readable.

These offline commands leave elmee, project files and document text alone. Adapt the [lab](../examples/emacs-harness-ui-demo.el) and its [tests](../test/emacs-harness-ui-tests.el). Recipes assume `lexical-binding: t`. To visit an Info node such as `(elisp) Window Point` use `C-h i g`, the node name and `RET`. The linked manual sources work without local Info.

<a id="choose"></a>
## 1. Choosing a view

Start with the user's verb. Decide how long the result lives, whether the source must stay visible and where point belongs.

| Goal | Start with | Expand when |
|---|---|---|
| Identify the object at point | Eldoc, `help-echo`, short label | Help supports copying and rereading |
| Choose a model, branch or source | `completing-read` with history and annotations | A table supports sorting and repeated actions |
| Complete a tool name in a message | `completion-at-point-functions` | Several parameters deserve a command |
| Set options before a run | Transient with visible values | Long-lived settings belong in Customize or a form |
| Check whether a request is alive | Short visible status | A per-request log explains why |
| Review findings | `special-mode` list with source locations | Magit sections or Outline represent hierarchy |
| Accept a replacement | Local difference with adjacent actions | Use diff or Ediff for two large versions |
| Hold a conversation | History and an input area | Add a session browser for several conversations |
| Answer an agent question | Explicit action on a waiting task | Use the minibuffer for a short choice after invocation |
| Monitor concurrent tasks | One expandable row per task | SVG and a text tree can show dependencies |
| Explore a diagram | SVG and a textual node list | Continuous panning and complex selection may warrant a dedicated renderer |
| Visit a temporary context | Buffer or window with `quit-window` | Offer a tab or frame for a persistent layout |

**Simplicity test.** Remove a proposed screen and show the result beside its object. If the next action remains clear and the text readable, keep the smaller design. Also test a long reply. If it displaces every neighboring item after each decision, show the latest exchange with a command for history.

### A design worksheet

Fill this in before implementation. Here is an editorial review example.

| Question | Decision |
|---|---|
| What is the object? | A note with stable ID, quote and status |
| What can I decide? | Visit, reply, accept or retain the original |
| Where do I start? | Region or position in the document |
| What can the agent see? | Selected subject, available draft context and authorized sources |
| What survives closing? | Thread, decision and anchor. Store visibility separately |
| Where do RET and q lead? | To the source and back to the interrupted task |
| What can happen asynchronously? | Results arrive and counters change. Focus requires a command |
| Most serious failure? | Applying an edit to changed or repeated text |
| Recovery? | Relocate using context, refuse ambiguity and offer one undo step |

This is a suggested contract. Check actual Coauthor bindings separately. In the lab `RET` expands a section. In a session table it opens a session. The object at point should predict the verb.

<a id="limits"></a>
## 2. How far Emacs Lisp can go

Redisplay walks text, properties, overlays and substitutions to construct glyph rows and compare desired and current output. Coordinates depend on the target window, font, zoom and wrapping. Preserving real text gives you selection, search and movement cheaply. See the [introduction to xdisp.c](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/src/xdisp.c#L50-L150).

| Layer | Capabilities | Cost or boundary |
|---|---|---|
| Buffer and Lisp | Modes, commands, focus, history, folds, virtual collections, menus, forms, structural navigation | Maintain position mappings through edits and teardown |
| Redisplay | Fonts, extended backgrounds, spacing, wrap prefixes, margins, inline images, layered highlighting, pixel alignment | Independent scrolling columns need separate windows |
| Windows | Dividers, sidebars, dedication, headers, scrolling, layout recovery | Adjacent rectangles have no arbitrary stacking order |
| Frames | Floating palettes, inspectors, tooltips, distinct fonts and borders | Platform differences, focus, accessibility, geometry and creation cost |
| SVG and images | Timelines, graphs, sparklines, thumbnails and image maps | Drawn words lack individual text positions. Keep semantic data and keyboard routes |
| Xwidgets | Embedded WebKit on supported builds | Backend dependence and another input, search and focus system |
| Process or native module | Graph layout, rasterization, indexing or a specialized view | Protocol, latency, cancellation and portability. A dynamic module alone supplies no generic window canvas |
| Engine changes | Custom glyph types, layout or rendering loops | Maintain an editor build and platform implementations |

Start IDE panels with Lisp for text, trees, actions and asynchronous status. Offload dense graph layout and return coordinates. Before implementing continuous zoom over tens of thousands of objects, measure input and drawing rates. Keep commands, search and selection in Emacs even if a specialized renderer supplies a second view. Compare the [EAF architecture](https://github.com/emacs-eaf/emacs-application-framework) and [dynamic modules](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/loading.texi).

### 2.1. Inspect the target window

```elisp
(require 'emacs-harness-ui)
(let ((caps (emacs-harness-ui-capabilities (selected-window))))
  (cond ((plist-get caps :svg) 'diagram-and-list)
        ((plist-get caps :images) 'thumbnail-and-list)
        (t 'text-list)))
```

One daemon may serve several displays. Inspect the destination frame at display time. Recalculate derived dimensions after font, zoom, theme or display changes. The test build shipped `xwidget.el` while `(featurep 'xwidget-internal)` returned nil.

For 28–30 keep a path based on buffers and windows. Probe extensions with `fboundp`, `boundp`, `featurep`, `display-graphic-p`, `display-images-p`, `image-type-available-p`, `display-supports-face-attributes-p` and `char-displayable-p`. Even a supported operation can fail. Decide what stays visible. See [frames and capabilities](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/frames.texi).

<a id="layout"></a>
## 3. Windows, field of view and return

### 3.1. Keep the document available

```elisp
(let ((panel (get-buffer-create "*Review*")))
  (with-current-buffer panel
    (unless (derived-mode-p 'special-mode) (special-mode)))
  (emacs-harness-ui-display panel :width 44 :height 11 :reserve 72))
```

The helper sends preferences to `display-buffer`. Call `select-window` on explicit entry. A background result updates data first. Leave a closed panel closed and show the latest state on reopening.

```text
Wide window                               Narrow
┌──────────────────────┬────────────────┐  ┌────────────────────────┐
│ Document             │ 2/5   Checking │  │ Document               │
│                      │                │  │                        │
│ 2  Selected passage  │ > 2  Evidence  │  │ 2  Selected passage    │
│                      │   Source?      │  ├────────────────────────┤
│                      │                │  │ 2/5   Checking         │
│                      │ n/p   RET   q  │  │ > 2  Evidence   RET  q │
└──────────────────────┴────────────────┘  └────────────────────────┘
```

- **Space.** The lab tries the right at 72 source columns plus 44 panel columns and two spare columns, with at least 12 rows. Otherwise it tries below if seven extra rows remain. Split trees affect this initial heuristic.
- **Priority.** Reuse a visible view. The side and ordinary window actions interact with user rules. `display-buffer-alist` can run ahead of application actions. Measure the result.
- **Neighbors.** `side` and `slot` describe placement. At the `window-sides-slots` limit an action may displace a buffer. Check availability first and verify the resulting window.
- **Small displays.** Drop optional metadata before reducing document width. Let the user open details separately. Recompute layout only when needed outside redisplay.

See [display actions and window hooks](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/windows.texi) and [side window implementation](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/lisp/window.el#L1029-L1065).

### 3.2. Preview, visit and return

| Intent | Mechanism |
|---|---|
| Preview while typing | Overlay scoped with `window` in the source. For an offscreen location use a quote or explicit preview |
| Visit source | On command call `xref-push-marker-stack`, switch buffers and reveal point |
| Finish preview | Call `quit-window` on the specific window. Use its kill argument for disposable views |

Point belongs to the current buffer. Two windows on it can have distinct `window-point` and `window-start`. The selected window shares point with its displayed current buffer. Saving the current buffer alone cannot restore the window arrangement.

For a long session retain the origin window, buffer, marker and optionally start position. Before returning check `window-live-p`, `window-buffer` and `marker-buffer`. Respect a window the user has since repurposed.

### 3.3. Give users control

Can someone force bottom placement without patching the package? Evaluate this before opening the lab in a test session.

```elisp
(add-to-list 'display-buffer-alist
             '("\\`\\*Harness UI lab\\*\\'"
               (display-buffer-in-side-window)
               (side . bottom) (slot . 2) (window-height . 12)))
```

Identify each document view by its owner object. A buffer name can change or be reused.

<a id="navigation"></a>
## 4. Navigation and actions

### 4.1. A list that fits on one screen

```elisp
(require 'button)
(define-derived-mode review-list-mode special-mode "Review"
  "Browse review entries.")
(defun review-visit (button)
  (message "Visit item %s" (button-get button 'review-id)))
(defun review-show ()
  (interactive)
  (let ((buf (get-buffer-create "*Review entries*")))
    (with-current-buffer buf
      (review-list-mode)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert-text-button "Evidence for the second claim"
                            'review-id 42 'follow-link t
                            'help-echo "Open source"
                            'action #'review-visit)
        (insert "\n")
        (goto-char (point-min))
        (set-buffer-modified-p nil)))
    (pop-to-buffer buf)))
```

Try `RET` on a title, `C-h k RET`, a click and `q`. On replacement find the row by ID. Titles and sort order can change.

| Shape | View | Update strategy |
|---|---|---|
| Small fixed set | `special-mode` and text buttons | Redraw on command and restore the object |
| Many uniform rows | `tabulated-list-mode` with IDs and column vectors | `tabulated-list-print` preserving position and an explicit sort key |
| Embedded tables and images | `vtable` when available | Restore by ID and provide a textual list |
| Nested steps, files and hunks | Magit Section or `outline-minor-mode` | Preserve parent path and expansion |
| Tens of thousands of events | Separate log, visible tail and filters or pages | Batch insertions and avoid building invisible cards |

Study [Magit section movement](https://docs.magit.vc/devel/magit/Section-Movement.html) and the [Harness session table](../emacs-harness-sessions.el).

### 4.2. Move through results from the document

For source locations install a local `next-error-function` taking COUNT and RESET. Store an index or ID, validate a live marker and skip unavailable items. Go both ways from the document, run grep and try again. The active `next-error` source can change. Offer dedicated module commands and leave global `M-g n` alone.

Expand details with `TAB` or `RET`. Use a private symbol in `buffer-invisibility-spec`, the `invisible` property and an overlay with `isearch-open-invisible` where appropriate. Hidden text can enter a copied region. Omit sensitive data entirely if it must stay out of copies.

### 4.3. Palette selection and inline completion

```elisp
(defun review-pick (items)
  "Pick an ID from ITEMS of the form (ID TITLE KIND)."
  (let* ((labels (mapcar (lambda (item)
                           (cons (format "%s  [%s]" (nth 1 item) (car item))
                                 item))
                         items))
         (completion-extra-properties
          (list :annotation-function
                (lambda (s)
                  (when-let* ((item (cdr (assoc s labels))))
                    (propertize (concat "  " (nth 2 item)) 'face 'shadow)))))
         (choice (completing-read "Review item: " labels nil t)))
    (cadr (assoc choice labels))))
```

Identical labels should still select distinct objects. Put IDs in candidates and descriptions in annotations. Implement completion table `metadata` for categories and `affixation-function` for columns. Cache expensive data outside annotation callbacks.

In chat return a CAPF list of start, end, completion table and properties. Claim only your syntax, such as `/skill`, inside the input field. `:exclusive 'no` permits other providers. [Consult](https://github.com/minad/consult) demonstrates preview and return, [Corfu](https://github.com/minad/corfu) result presentation. Both are optional. See [completion metadata](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/minibuf.texi#L1830-L1890).

### 4.4. How many keys must someone remember?

Give each task one named entry command. Keep `n/p`, `RET`, `g`, `q` and `?` in read-only lists. In input fields test `x`, `q`, digits, spaces and non-Latin input. Use local chords for actions and preserve `C-g` for quitting the current Emacs operation.

- Resolve bindings in the right map with `substitute-command-keys` or `where-is-internal`. Cache hints outside redisplay and offer `M-x` if unbound.
- Diagnose conflicts with `C-h k`, `C-h b`, `key-binding`, `current-active-maps` and `get-char-property` at point. A terminal may send identical bytes for `TAB` and `C-i`.
- Use [Transient](https://docs.magit.vc/transient/Transient-State.html) for related options before a command, a local map for read-only lists and a repeat map for repeated steps. Remove temporary maps before the next prose keystroke.
- Show a pending agent question as Waiting for input. Open the minibuffer only after selection. On `C-g` either complete the protocol request or keep a visible way to answer later.

<a id="keyboard-api"></a>
### 4.5. Add keyboard support to a module

Require `emacs-harness-ui` only in the interactive layer. Keep the module's
commands and target identity in that layer. The framework supplies the
picker, labels, list bindings and window policy. This example runs without
an agent.

```elisp
(require 'emacs-harness-ui)

(defvar review-inbox-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map emacs-harness-ui-rows-mode-map)
    (define-key map (kbd "RET") #'review-inbox-open)
    map))

(defun review-inbox-open ()
  (interactive)
  (message "Selected %s" (or (tabulated-list-get-id) (user-error "Select a row"))))

(define-derived-mode review-inbox-mode emacs-harness-ui-rows-mode "Review"
  (setq tabulated-list-format [("Item" 28 t)]
        tabulated-list-entries '(("first" ["Check references"]) ("next" ["Read conclusion"])))
  (setq-local emacs-harness-ui-actions
              (lambda ()
                (append (when (tabulated-list-get-id)
                          '(("Open" . review-inbox-open)))
                        '(("Close" . quit-window))))
              mode-line-format
              (emacs-harness-ui-bar
               '(("?" "actions" emacs-harness-ui-choose)
                 ("RET" "open" review-inbox-open) ("q" "back" quit-window))))
  (tabulated-list-init-header)
  (emacs-harness-ui-print-rows))

(pop-to-buffer "*Review inbox*")
(review-inbox-mode)
```

- Use `emacs-harness-ui-rows-mode` and `emacs-harness-ui-print-rows`
  for native tables with stable row identities. Use
  `emacs-harness-ui-refresh-view` for background refreshes that should
  wait for selection, search and minibuffer interaction to end.
- Install `emacs-harness-ui-list-keys` only on a read-only map. It binds
  movement, `?` and `C-c ?`. In editors bind only `C-c ?` to
  `emacs-harness-ui-choose`. Use a buffer-local
  `emacs-harness-ui-action-functions` hook for additional providers.
  Return fresh action pairs without side effects. Harness rechecks the
  selected identity and action before dispatch. The command still owns
  validation and confirmation.
- Call `(emacs-harness-ui-prefix map "Review" '((review-inbox-open . "Open")))`
  on a module prefix map. It adds native named bindings and a searchable
  `?` menu. Users choose their global prefix and can remap individual
  commands. Which-key can display the names. The compact bar omits
  shadowed bindings and counts the hints that do not fit. Set the local
  `emacs-harness-ui-sections` to a list such as
  `'(("Inspect" review-inbox-open) ("Window" quit-window))` to organize
  the nonblocking panel. The optional fourth argument to
  `emacs-harness-ui-prefix` takes the same groups. Unassigned commands
  remain discoverable under More. Use `/` in the panel for completion.
  Set `emacs-harness-ui-show-actions` to nil to defer
  standard candidate display until completion is requested.
- `emacs-harness-ui-display` accepts `:side 'left` or `:side 'right`.
  Use `emacs-harness-ui-main-window` for an explicit visit from a side panel.
  Avoid changing focus from a callback.
- `emacs-harness-ui-read-latest` accepts a starter taking a callback and
  returning a cancellation function or nil. Its second argument receives
  results in the owning buffer. Starting another read, changing mode or
  killing the buffer revokes the first callback. Use one read per view.
  Keep mutations and queued conversations on their own lifecycle.
  `emacs-harness-ui-process-view` is a convenience for trusted read-only
  commands with bounded text output. See ADE project files, Wiki search
  and the shared session browser for working examples.

### 4.6. Share a table between consumers

In a source buffer call `emacs-harness-table-open` with a name, column
definitions, a local row provider and a list of actions. The provider
returns entries of the form `(ID VECTOR)`. Use a stable ID that contains
no private text. Row actions run in the source buffer after another identity
check. Use `emacs-harness-table-update` from that buffer on data changes.

```elisp
(require 'emacs-harness-table)
(emacs-harness-table-open
 "Checklist" [("Item" 28 nil) ("State" 12 nil)]
 (lambda () '(("intro" ["Opening paragraph" "Ready"])
              ("ending" ["Conclusion" "Review"])))
 '(("RET" "Inspect" message)))
```

See the attachment inspector and ADE delivery status for live examples.
For a command initiating a turn, retain the receipt returned by
`emacs-harness-chat-submit`. Subscribe with `emacs-harness-delivery-watch`.
Registration after settlement still invokes the callback. Distinguish an
interrupted transport from a definite refusal. For programmatic operations
use `emacs-harness-chat-submit-isolated` with an explicit attachment list.

### 4.7. Compose, inspect and review

- Keep one draft in the owning buffer. Write output above its marker
  through `emacs-harness-ui-output`. Scope transcript searches to
  `emacs-harness-chat-transcript-end`. For explicit expansion use
  `emacs-harness-ui-expand-draft`, which checks the original on return.
- Add a local provider to `emacs-harness-inspect-functions`. Return
  `emacs-harness-context-item` records with stable opaque IDs, scope, label
  and a lazy preview. Supply a removal function only for entries the
  user can detach. Keep file reads and network access out of the provider.
- Use `emacs-harness-review-register` for decision providers. Each
  `emacs-harness-review-item` has an ID, kind, title, optional detail and
  a visit function. Call `emacs-harness-review-changed` after state changes.
  The consumer revalidates the object when visiting. Avoid any action
  that accepts an edit merely because a row was opened.
- Table actions can specify a fourth element `always` for commands such
  as filters that must work on an empty result. They receive nil instead
  of a selected ID.

<a id="visuals"></a>
## 5. Expressive interfaces built from text

### 5.1. Hierarchy, typography and themes

Give the main object, current state and next actions distinct roles. Use semantic faces and a second signal independent of color.

| Role | Starting face | Additional cue |
|---|---|---|
| Current row | `highlight` with `:extend t` | Leading > and number |
| Related passage | `secondary-selection` | Matching number and opening words |
| Action | `button` or `help-key-binding` | Key and verb |
| Secondary context | `shadow` | Separate line. Keep essential instructions legible |
| Addition or deletion | `diff-added` and `diff-removed` | Plus and minus or before → after |
| Failure | `error` or `warning` | Reason, result disposition and recovery action |
| Completion | `success` | Count and final action |

```elisp
(defface review-current
  '((t (:inherit highlight :extend t)))
  "Active review object."
  :group 'emacs-harness)

(defun review-style-prose ()
  (setq-local line-spacing 0.14)
  (visual-line-mode 1)
  (variable-pitch-mode 1))
```

Apply styling to your own view. Restore `fixed-pitch` for code and numeric tables. For a temporary size change retain and remove the cookie from `face-remap-add-relative`. Check light, dark and monochrome themes and read the view linearly. [Emacspeak](https://github.com/tvraman/emacspeak) is a useful reference for nonvisual interaction.

**Rhythm.** A blank line separates conversations well. Between every list row it halves the visible decisions. Give prose room to wrap and keep scanning lists compact.

### 5.2. Text properties, overlays and separate buffers

| Need | Choose | Reason |
|---|---|---|
| Mark up owned output | Text properties | Apply an ID, face, keymap or button to a range |
| Highlight someone else's document | Overlay | Remove the effect without editing characters |
| Restrict display to one window | Overlay with `window` | The same passage can look different elsewhere |
| Preview a proposal inline | `after-string` or `before-string` | Source copying and saving still work. The preview has no independent text positions |
| Search and copy proposed text | Actual text in a review buffer | Each character supports point, isearch and selection |
| Edit shared text in a second view | Indirect buffer | Independent point and narrowing, shared text and text properties |

```elisp
(defun review-preview (win beg end label)
  "Return the overlay owned by this preview."
  (with-current-buffer (window-buffer win)
    (let ((ov (make-overlay beg end nil t nil)))
      (overlay-put ov 'window win)
      (overlay-put ov 'face 'secondary-selection)
      (overlay-put ov 'after-string
                   (propertize (concat "  " (substring-no-properties label))
                               'face 'shadow))
      ov)))
```

Retain the returned overlay. Use `move-overlay` to reuse it and `delete-overlay` to remove just that object. Keep priority low to avoid masking region, isearch or other modes. Inspect overlapping properties with `C-u C-x =` and `overlays-at`. Test insertion at both boundaries, including property inheritance.

See [overlays and display](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/display.texi) and [property inheritance](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/text.texi#L3680-L3750).

### 5.3. Indentation, guides and right columns

```elisp
(defun review-label (title meta)
  (concat (propertize title 'face 'bold)
          (propertize " " 'display '(space :align-to (- right 12)))
          (propertize meta 'face 'shadow)))
```

Check that the line fits with slack. `:align-to` specifies a destination. Overflow requires your own layout decision. Move long metadata to a second line or details view.

- A number displayed with `(display ((margin left-margin) " 2 "))` requires reserved space. Read `window-margins` and respect another mode's allocation.
- Use the fringe for a small graphical marker. Keep a character or number on terminals. Consider `overlay-arrow-position` and `overlay-arrow-variable-list` for a current location.
- `length` counts characters. `string-width` estimates columns. Try a wide ideograph, a combining accent, joined emoji and TAB. Truncate with `truncate-string-to-width` and keep the full value accessible.
- For proportional fonts use `string-pixel-width` where available and `window-text-pixel-size` for an actual range in the destination window. Avoid repeated layout measurements during redisplay.
- Buffer, window body, frame and screen coordinates differ. Start click handling with `event-start`, `posn-window`, `posn-point`, `posn-string` and `posn-x-y`. Display strings may yield positions outside normal buffer text.

### 5.4. What deserves header space?

During work, the user should see **how to stop and what is happening**, even with a long project title.

```text
31 columns    C-c C-k stop  working 8s
55 columns    C-c C-k stop  working 8s · 2 helping · plan 2/5
Wide window   … · RET steers · Check source · Draft · model
```

In [the transcript renderer](../emacs-harness-transcript.el), `emacs-harness-chat--header` passes fields to `emacs-harness-ui-line` in priority order. Fit the primary field first and omit lower-priority fields that would break the line.

```elisp
(emacs-harness-ui-format
 (emacs-harness-ui-line 44 "x stop   reading 8s" "2 queued" "Long project title" "75%"))
```

Escape percent signs in mode line format strings derived from projects, replies or filenames. Strip foreign text properties and control characters from arbitrary data. Keep redisplay expressions cheap and side-effect free.

Use `header-line-format` for the current subject and status, your own `mode-line-format` for actions, and a minor mode lighter or local addition in a host mode. Respect existing user settings. See [mode line formats](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/modes.texi).

### 5.5. Vector graphics with a text equivalent

```elisp
(insert (emacs-harness-ui-meter 3 5))
```

The [implementation](../emacs-harness-ui.el) builds `[####----] 3/5`. An SVG-capable window can display the first ten characters as an image. The numeric value survives copying and terminal display.

For a task graph store ID, label, status and dependencies per node. Implement `n/p`, visiting and search in a text tree. On wide displays offer a diagram whose hit regions resolve to the same IDs. Cache layout by data, scale and dimensions. Regenerate on relevant changes.

Render known elements and validated values. Keep raw agent markup out of WebKit and avoid automatic external resources in SVG. See [image display](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/display.texi).

### 5.6. A child frame at point

Short completion lists and transient tooltips fit this pattern. Prefer ordinary windows for history, errors, multi-field forms and long diffs.

1. Measure after redisplay. If `posn-at-point` returns nil, defer or show a message.
2. Save selection. Set `parent-frame` and create a small hidden frame with `no-accept-focus`, `undecorated` and no minibuffer of its own.
3. Choose above or below based on free height. Account for edges, scrolling, scale and margins. Clipping varies across platforms.
4. Verify Lisp selection and actual delivery of the next key separately. Hide on `C-g`, buffer switch, scrolling out of range and owner deletion.
5. Keep completion, Eldoc or a panel as a fallback. The terminal route for Emacs 28–30 should work independently.

On macOS a hidden child was correctly attached to its parent yet `selected-frame` changed after `make-frame` despite the requested focus settings. Test actual input on each backend. See [frame parameters](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/frames.texi).

<a id="async"></a>
## 6. Asynchronous interfaces that preserve input

### 6.1. Make states explicit

```text
Ready ── submit ──> Queued ──> Opening ──> Working ──> Writing ──> Done
                                   │            ↕          │
                                   │       Needs input     │
                                   └────────────┬──────────┘
                                           Stop / Error
```

Track simultaneous calls inside Working by toolCallId. Finishing one tool leaves the rest of the turn alive.

| Event | Model change | Visible response |
|---|---|---|
| Explicit start | Capture target, context, ID and time | Show queue or connection immediately |
| Tool starts | Add by ID | Short verb and safe object label |
| Tool updates | Update that ID | Result on the same row, details on demand |
| Reply fragment | Append to the owning attempt | Rate-limit visible tail updates |
| Input requested | Retain pending question | Needs input, without taking the minibuffer |
| Stop | Revoke local authority before sending cancellation | Explain queue and existing proposals |
| Disconnect | Close pending operations and retain local input | Show cause and retry. Make session replacement explicit |
| Success | Validate format and freshness, commit once | Distinguish zero matches, failed checks and changed text |

This is a design model. See [ACP](../emacs-harness-acp.el) and the [Harness queue](../emacs-harness.el) for actual handlers. Treat activity notifications separately from final completion.

### 6.2. Combine refreshes while preserving events

```elisp
(defvar-local review-count 0)
(defvar-local review-status "Ready")

(defun review-present ()
  (setq review-status (format "Received %d events" review-count))
  (force-mode-line-update))

(defun review-event ()
  (cl-incf review-count)
  (emacs-harness-ui-request-refresh #'review-present 0.08))

(defun review-end ()
  (emacs-harness-ui-cancel-refresh)
  (review-present))
```

Connect `review-status` to your mode with `(setq-local header-line-format '(:eval review-status))`. Update the model for every event. Schedule the visible refresh once and flush the final state. Bind callbacks to the live owner buffer.

A timer runs at the next opportunity. Idle timers may starve under continuous typing. A regular timer still shares the editor thread. Keep filters small, bound each batch and move expensive parsing or indexing to a process. See [processes](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/processes.texi), [timers](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/os.texi) and [threads](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/threads.texi).

### 6.3. Input below live history

```text
[read-only history]
<tail>       next chunk arrives here
────────────────────────
❯ <input>    keep typing here
```

In [the transcript renderer](../emacs-harness-transcript.el) study `--insert`, `--dress` and `--clear`. Separate markers track the stream tail and input start. Choose insertion behavior at each boundary. Keep history read-only and prevent its properties from sticking to new input. Format completed lines incrementally.

**Undo.** Inserting 500 history characters before input can leave numeric undo positions pointing into history. Suppressing undo recording for output alone does not move earlier entries. Test typing on both sides of an asynchronous event, then undo and redo.

**Following.** Determine whether the reader was following the tail before inserting. If they are searching older text, increment a new-event count and leave their viewport alone. Check each window independently.

For a writable suffix, insert `emacs-harness-ui-prompt` with read-only
properties and a nonsticky rear edge. Call `emacs-harness-ui-input` with
the start marker. Use `emacs-harness-ui-home` for line movement and
`emacs-harness-ui-expand-draft` for a separate, conflict-checked editor.
Use `emacs-harness-ui-compose-window` for an independent draft below a
read-only view. For live search, pass buffer ranges to
`emacs-harness-ui-scan` via `emacs-harness-ui-read-latest`. Stop ranges
at the history marker to exclude unsent text.

### 6.4. Check the basis of an edit

```elisp
(defun review-apply (beg end expected replacement)
  "Apply one replacement only if the original is still there."
  (unless (and (< beg end)
               (equal expected (buffer-substring-no-properties beg end)))
    (user-error "Passage changed. Review again"))
  (atomic-change-group
    (save-excursion
      (goto-char beg)
      (delete-region beg end)
      (insert replacement))))
```

This minimal recipe assumes a validated buffer and an unambiguous range. Empty insertions require surrounding context. A marker tracks movement but cannot establish that the text still means the same thing. Compare the original quote and context before applying.

Validate all edits in a batch first. Reject ambiguity and overlap, then work backwards. `atomic-change-group` rolls back buffer edits on error. Keep external effects separate and test undo boundaries. See [buffer text and changes](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/doc/lispref/text.texi).

### 6.5. Ending a view's lifetime

| Resource | Cleanup |
|---|---|
| Overlay | Delete the owned object on target change or mode disable |
| Marker | Release with `set-marker` and nil when the target expires |
| Timer | Cancel on completion, stop, mode change and buffer death |
| Deferred reply | Check live buffer, ownership and attempt token even after retry |
| Temporary window | Close only if it still displays the owned view |
| Child frame | Delete with its owner and remove display hooks |
| User option | Preserve old value and locality. Restore if still owned |
| Hidden panel, live task | Decide whether work continues. Give hiding and cancellation distinct commands |

**Test trap.** In the local Emacs 30.1 build `with-temp-buffer` expanded to a buffer with hooks inhibited. A cleanup test using it misrepresented visible mode behavior. Use `generate-new-buffer`, `unwind-protect` and explicit `kill-buffer` for lifecycle tests. See `emacs-harness-ui-cleanup`.

### 6.6. When the draft matters more than density

In Harness 0.1.0 on Emacs 30.1 an artificial sequence with explicit boundaries first undid B, then Reply, leaving A behind. This describes one ordering. Today `emacs-harness-ui-output` excludes prefix updates from undo and shifts ordinary undo records for the editable suffix. Two undos now leave Reply with empty input. Tests also cover redo. The technique assumes a single editable suffix and standard Emacs undo records. Try this in a disposable buffer.

```elisp
(require 'emacs-harness-chat)
(with-temp-buffer
  (emacs-harness-chat-mode)
  (emacs-harness-chat--clear)
  (buffer-enable-undo)
  (setq buffer-undo-list nil)
  (insert "A") (undo-boundary)
  (emacs-harness-chat--insert "Reply\n")
  (undo-boundary) (insert "B") (undo-boundary)
  (undo-only 1)
  (undo-more 1)
  (buffer-substring-no-properties (point-min) (point-max)))
```

A new module can use an independent input buffer. Here `q` types a letter, `C-c C-k` hides the draft and `C-c C-c` sends a copy to a local callback. Errors preserve the draft. In production include thread identity and handle delivery acknowledgement.

```elisp
(defvar-local review-submit-function nil)

(defun review-hide ()
  (interactive)
  (quit-window nil))

(defun review-send ()
  (interactive)
  (let ((text (buffer-substring-no-properties (point-min) (point-max))))
    (when (string-blank-p text) (user-error "Empty draft"))
    (funcall review-submit-function text)
    (quit-window t)))

(define-derived-mode review-compose-mode text-mode "Review draft"
  "Write a reply with independent undo."
  (setq-local header-line-format " C-c C-c send    C-c C-k hide")
  (visual-line-mode 1))
(define-key review-compose-mode-map (kbd "C-c C-c") #'review-send)
(define-key review-compose-mode-map (kbd "C-c C-k") #'review-hide)

(defun review-compose (draft submit)
  "Resume DRAFT or create it. Return its buffer to the caller."
  (let ((buf (if (buffer-live-p draft) draft
               (generate-new-buffer "*Review draft*"))))
    (with-current-buffer buf
      (unless (derived-mode-p 'review-compose-mode) (review-compose-mode))
      (setq review-submit-function submit))
    (pop-to-buffer buf)
    buf))
```

In `*scratch*` evaluate
`(setq my-draft (review-compose (bound-and-true-p my-draft) (lambda (text) (message "Local · %d" (length text)))))`.
Type, hide and evaluate again. The draft survives in memory. Recovery after restart requires an explicit persistence decision.

<a id="applications"></a>
### Preview and focus

For short local content call `emacs-harness-ui-preview` with a title and
plain text. Use `emacs-harness-ui-trail` for header breadcrumbs. It drops
ancestors first on narrow screens. Use `emacs-harness-ui-heading` for
command groups. The action panel supports direct keys, `M-n/M-p`
between groups, arrow navigation and completion with `/`.

`emacs-harness-ui-panel-plan` chooses a side with sufficient remaining
width, a bottom panel with enough source rows, or nil for normal display
rules. Use `emacs-harness-ui-display` to apply the policy. Before displaying
asynchronous content verify the source window, buffer, selection, and
minibuffer. Loading a preview must never move a reader who has left.

`emacs-harness-ui-page` clamps a page number after deletion. Owned tables
render 250 entries at once. Actions still resolve IDs from the complete
source. Use `emacs-harness-table-locate` for a deep link. Sorting applies
within the rendered page. For large data sets, use a worker cursor like
the history archive to avoid building the entire source on every action.

### Directed graphs

Call `emacs-harness-graph-open` from a stable owner buffer. Supply a
table name, root ID, label function, adjacency function, two direction
labels, a visitor and a completion provider. The optional final function
visits an edge in source-to-destination order even on a backlink row.
The adjacency function takes an ID and a reverse flag. Use local data
and stable IDs. Build expensive indexes outside the drawing callback.

The view starts at two levels and supports one to six. Each direction
has a 100-row budget. Focus a branch with TAB or jump directly with
`j` to explore a large graph. Call `emacs-harness-table-update` from the
owner when new data arrives. Verify cyclic links, shared descendants,
removed targets and a high fan-out node. Run `scripts/task-flow.el`
through `make integration` to exercise both consumers.

### Durable drafts, history and tasks

Use separate lifetimes for editable input, published messages and work
that needs a decision. A restored buffer must never trigger a model call
on its own.

1. Listen on `emacs-harness-chat-draft-change-hook` in the owner. Schedule
   one timer per workspace. Read `emacs-harness-chat-input-text` on that
   timer and write plain values with `emacs-harness-store-write`. Bind
   recipients to durable chat and session IDs. Reopen uncertain work as
   copyable text without destinations.
2. After explicit opt-in, call `emacs-harness-archive-record` with a
   directory and an immutable plist containing `:source` and `:text`.
   Exclude replay and progress. Pass the cancel function returned by
   `emacs-harness-archive-page` through `emacs-harness-ui-read-latest`.
   Keep the returned cursor with the query and reset both on filter changes.
3. For optional task capture require `emacs-harness-task`. Check
   `emacs-harness-task-create-function` and call it with a title and a
   plain descriptor such as `(wiki ROOT ID LINE EXCERPT)`. Register the
   local visitor in `emacs-harness-task-sources`. Revalidate paths on use.
   Keep the descriptor out of prompts. Use `emacs-harness-task-depends`
   and `emacs-harness-task-transition` to enforce prerequisites.
4. Test with two chats, an untouched personal draft and a hidden broadcast.
   Interrupt the editor after a checkpoint. Count provider requests before
   and after recovery. Then send one explicit task and verify that the
   provider receives the title and the draft stays intact. See
   [the restart fixture](../modules/ade/scripts/restart.py).

## 7. Applying the recipes

### Harness Chat

Stream and input markers, completed-line styling, tool history, action names, links and session browsing already work. The header protects stop and elapsed time on long topics.

Open two windows on the same chat. Keep one in history and type in the
middle of a multiline draft in the other. Stream a response, finish a tool
and complete history replay. Check the reading point, draft offset, mark
and Undo. Run `make latency` for the terminal checks.

### Coauthor

Try a multi-line note between two short ones. Check that `n/p`, `C-n/C-p`
and arrow keys in the list select entire cards, while letters type in the field.
Use `c` and `e` for local work. Summarize the thread in the same model turn,
keep the latest exchange visible and let `h` expand earlier messages. Put
tool activity in a separate read-only buffer on `L`. Check that a late reply
does not steal focus or overwrite an unsent local edit.

`coauthor-margin-refresh` updates a service prefix above the draft. List navigation changes two cards and one highlight. `b` returns to a hidden draft, `o` visits a quote and `q` from the list returns to the interrupted location.

```text
Draft                         Review
 2  First 30 days…           > 2  «First 30 days…»    new
                                 Source for this figure?
                                 diary.org:37   o source
                              3  «A month on…»
```

- Keep one active highlight and a number in the document. Preserve correspondence with a card after wraps or renumbering. Put the source, quote and action together.
- Address a quote by stable ID. A reply updates its range, a collapsed thread updates its counter and a closed panel stays closed.
- Preserve explicit invocation. A surprise suggestion changes the writing environment, attention and cost.
- Test hard-wrapped paragraphs and long logical paragraphs under `visual-line-mode` separately. Protect document width and measure the actual panel.

### Workbench

[Workbench](../modules/workbench/README.md) moves through request, validation, application and rollback. Model completion alone cannot establish that the configuration works. Name a verifiable fact at each stage.

```text
Drafted     2 files changed
Validating  Starting a clean Emacs…
Review      1 warning · RET diff
Applied     1 extension · u undo
```

The dashboard panel shows these stages inside one request card above the extension cards and fits its key hints to the card at point with `emacs-harness-ui-hints`. It opens beside the work area through `emacs-harness-ui-display`, redraws through `emacs-harness-ui-refresh-view` and sends sources, diffs and requests to `emacs-harness-ui-main-window`. On failure report the last successful stage, what remains on disk and how to see validator output.

### A next module for task dependencies

Start with a searchable tree, stable IDs and an explicit command to visit a blocker. Add a graph when it helps identify the critical path. Keep focus and selection synchronized between both views.

### What belongs in the core?

| Share | Leave in a module |
|---|---|
| Process lifecycle, cancellation and ordered events | Meaning of completion and domain-specific failure |
| Display helpers and scheduling | Which window owns the decision |
| Stable selection and input preservation | Quote matching, extension validation and task dependencies |

Before extracting another widget, compare state recovery requirements across consumers. Similar-looking views often diverge on reopening.

<a id="measure"></a>
## 8. Measurements from a working machine

macOS, GNU Emacs 30.1, separate `-Q` processes. The PTY used `TERM=xterm-256color` and 32 rows. Graphical NS runs used default styling and a separate `modus-vivendi` run. These [probe](../scripts/ui-probe.el) results describe this configuration.

| Environment | Initial body columns | Panel | Source after opening | Panel body | Events / updates |
|---|---:|---|---:|---:|---:|
| TTY | 64 | Bottom | 64 | 64 | 150 / 19 |
| TTY | 80 | Bottom | 80 | 80 | 150 / 19 |
| TTY | 120 | Right | 75 | 44 | 150 / 19 |
| TTY | 160 | Right | 115 | 44 | 150 / 19 |
| NS | 90 | Bottom | 90 | 90 | 150 / 19 |
| NS dark | 148 | Right | 104 | 39 | 150 / 19 |

The wide NS run requested 44 columns and received 39 usable columns. Even `i info` disappeared while the 44-column terminal retained it. Keep `?` accessible independently of the visible legend. Measure the text area after placement.

All six runs retained the selected row, ended with both timers gone and restored the original window and point on `q`. GUI tests created a 56 × 7 pixel SVG and a child frame. TTY used the text indicator. Tests covered reported capabilities, sizes, window state and constructed strings. Subjective comfort, system focus, theme contrast and speech quality require additional checks.

**Stream measurement.** The lab simulates 150 events at 20 ms intervals, requests updates every 150 ms and forces the final refresh. The 19 calls count state updates. They give no frame rate, pixel count or model latency guarantee.

**Microbenchmark.** In a separate 100,002-character buffer with undo disabled, 50 full header and body rebuilds took 2.68–3.60 ms total. Replacing one leading character 50 times took 0.020–0.026 ms. This measured in-memory edits without redisplay, real overlays or formatting. Keep a short panel simple. For streams, preserving drafts and navigation is already a good reason to update locally.

### Reproduce

From the repository root launch a separate process. This creates a temporary path, runs the lab, writes results and exits **only the test Emacs**. Never send the `kill-emacs` form to your working session through emacsclient.

```sh
out=$(mktemp -d)
HARNESS_PROBE="$out/result" emacs -Q -nw -L . -l scripts/ui-probe.el \
  --eval '(run-at-time 0.4 nil (lambda ()
             (harness-probe-start (getenv "HARNESS_PROBE")
                                  (function kill-emacs))))'
cat "$out/result"
```

For GUI remove `-nw` and optionally add `-geometry 148x32`. Theme, font, height, load and scheduling matter. Run `M-x profiler-start`, repeat a consistent scenario, then `M-x profiler-report` and `M-x profiler-stop`. Separate JSON parsing, model updates, string construction, buffer edits and redisplay. Check `M-x list-timers` after closing. See [GNU profiling](https://www.gnu.org/software/emacs/manual/html_node/elisp/Profiling.html).

<a id="review"></a>
### Repeatable load checks

Run `make latency` in the checkout. Two isolated PTYs inject 120 keys
during concurrent synthetic ACP replies. The test verifies draft,
selection and reply integrity. CI fails if p95 exceeds 100 ms. This
guard catches large regressions. Use repeated runs on the same host for
smaller comparisons. It measures PTY write to the post-insertion hook.
It excludes model latency and physical display scan-out.

Run `make soak` for a two-hour batch profile. Override `HARNESS_SECONDS`
and `HARNESS_INTERVAL` for shorter workloads. Set `HARNESS_REPORT` to a
fresh CSV path to append samples every ten seconds. Four synthetic chats
exercise Markdown output, transcript folding and draft preservation.
Each chat resets after 250 turns. Compare RSS at similar transcript sizes
and track cumulative GC time. This test excludes network activity, GUI
redisplay and real user documents. RSS includes allocator high-water
effects. A larger RSS alone does not establish a leak.

## 9. Release checklist

Show the working window for five seconds, hide it and ask which object was selected, what the agent was doing, how to stop it and how to return.

| Exercise | Pass condition |
|---|---|
| 64, 80, 120 and 160 columns, two vertical splits | Decision subject, readable source and exit remain visible |
| User display rule, occupied side and dedicated window | Preserve unrelated buffers and respect later layout changes |
| Large font, mixed pitch, wrapping, TAB and emoji | Primary verb survives and full name remains accessible |
| Light, dark, monochrome and images disabled | Selection, state and errors remain distinguishable |
| Non-Latin input, system layouts and rebound commands | Every letter types and help reaches a usable command |
| Type, select and search during a stream | Text, mark, reading position and selected window survive |
| Two buffers, two sessions, two windows on one buffer | Each event reaches its owner and scrolling stays independent |
| Cancel during startup, a tool call and just before completion | Old callbacks cannot act or consume a retry |
| Disconnect, empty reply, malformed output and zero results | Four distinct outcomes with retry data |
| Edit the source or repeat a quote after a suggestion | Unsafe replacement is blocked and explained |
| Hide, reopen, change mode, kill and reuse the name | No stray windows, timers, overlays or dead references |
| Request approval during another minibuffer operation | Existing dialog remains intact and pending question stays visible |
| Disable the module | Restore user bindings, window parameters and styling |

### Diagnose by symptom

| Symptom | Inspect first |
|---|---|
| A command key inserts a letter | `C-h k`, `key-binding`, `current-active-maps`, input boundary and map at point |
| Hint clipped at edge | `window-body-width`, zoom, fringe, wrapping, field order and `format-mode-line` in the target |
| Search sees different text | `display`, `invisible`, `after-string`, point and narrowing |
| Panel steals focus | Compare `current-buffer`, `selected-window`, `window-buffer` and `selected-frame` around callbacks |
| Typing slows down | `profiler-report`, `list-timers`, overlay count, redisplay callbacks and repeated history builds |
| Stale status | Object and turn IDs, live buffer, timer, destination window and `force-mode-line-update` |
| Layout breaks on second use | `quit-restore`, `window-side`, `window-slot`, buffer reuse and restored local state |

### Source reading

1. [window.el](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/lisp/window.el) for placement and return. Find `display-buffer-in-side-window` and `quit-window`.
2. [button.el](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/lisp/button.el), [tabulated-list.el](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/lisp/emacs-lisp/tabulated-list.el) and [vtable.el](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/lisp/emacs-lisp/vtable.el) for actions and tabular data.
3. [compile.el](https://github.com/emacs-mirror/emacs/blob/emacs-30.1/lisp/progmodes/compile.el) and [Flymake](https://www.gnu.org/software/emacs/manual/html_mono/flymake.html) for navigation between results and source.
4. [gptel rewrite](https://github.com/karthink/gptel/blob/master/gptel-rewrite.el) and [agent-shell](https://github.com/xenodium/agent-shell) for interactive editing and conversations.
5. The [lab](../examples/emacs-harness-ui-demo.el), [chat](../emacs-harness-chat.el), [edit display](../emacs-harness-follow.el) and [live actions](../emacs-harness-live.el) for local implementations.
