# Node-type tag tree — design

Date: 2026-12-12. Status: built in Emacs 2026-12-12 (+node-types.el, +tag-tree.el, definition in *my vault*, area ranking, group tags). Not yet: vault-backend (`NODE_TYPE_TAGS` still there), `:BELONGS:` backfill (proposal awaiting review).

Calls made while building:
- A heading or a child with no type of its own takes its file's / parent's type when one of its own tags is in that type's trees (day headings → journal → daily; `:component:askesis:` notes → their system's type).
- `:AREA_RANK: narrow` also works on a type (essay, tutoring), so area claims stay exactly as before (checked: every area's files unchanged).
- `untyped` lists file nodes only (ID'd headings without a type stay out).
- Status tags (planned, active, sustain, finished, inactive) and ai_gen, tool, story, video, captured, agenda, ai_task are misc, not a tree.
- New types from tags in use: essay, book, structure, fleeting. New domain tags: networks, security (web); linux, emacs, vim (unix); gym (askesis); study (was "studying", unused) with pkm, learning; business, piano, chess, personal at the top.

## Why

The tag sidebar (`SPC o p`, `+tag-tree.el`) is a flat list of 76 tags; seeing
"everything on cs" that way wasn't useful. The vault already has a structure —
node types, a domain tag hierarchy, sub-systems — but it lives in prose and in
two hand-kept code lists that have drifted (`+endgame-node-type-tags` in
`+endgame-capture.el`, `NODE_TYPE_TAGS` in vault-backend `src/core/areas.ts`;
both have `structure`/`topic`, neither has `tutoring`/`journal`/`daily`...).

Goal: **one definition of node types and tag hierarchies, in the vault, read by
one function that everything uses**, and a sidebar that shows the vault as that
hierarchy.

## Goals / non-goals / anti-goals

- Goal: universal rules — no per-node-type code. A new type, tree or tag is an
  edit to the vault note, never to code.
- Goal: the two hand-kept lists are deleted; every user calls the one function.
- Non-goal: multiple parents per note (one parent, for now).
- Non-goal: editing tags from the sidebar.
- Anti-goal: a definition the sidebar reads but search/areas don't (a third
  drifting copy).

## The definition (in the vault)

Two nodes (headings with `:ID:`), in *my vault* (`roam/20260531180423-my_vault.org`):

**Node types node** — the existing *Node types* heading (`1490c8df-a6b2-4365-b72e-16114fb525d8`).
The only UUID the code knows.

```org
** Node types
:PROPERTIES:
:ID:   1490c8df-...
:MISC: [[id:...][Misc tags]]
:END:
*** Study notes                      ← no :TAG: = grouping, skipped
**** Atomic
:PROPERTIES:
:TAG:   atomic
:TREES: [[id:<domain>][Domain]]
:END:
**** System
:PROPERTIES:
:TAG:   system
:TREES: [[id:<domain>][Domain]] [[id:<parts>][Parts]]
:END:
```

**Tag trees node** — a new *Tag trees* heading in *my vault*:

```org
** Tag trees
*** Domain                           ← tree root: :ID:, no :TAG:
    (the existing "Domain tag" heading moved here, ID 227240fa... kept)
**** computer science   :PROPERTIES: :TAG: cs
***** web               :TAG: web
***** unix              :TAG: unix
****** emacs            :TAG: emacs
*** Parts                            ← tmn, sub, component
*** Tutoring                         ← lesson_plan, topic
*** Journal                          ← daily, weekly
** Misc tags                         ← children with :TAG:: ai_gen, draft, personal...
```

Rules of the definition:
- Heading nesting is the hierarchy. A tag means its whole path (`emacs` = cs → unix → emacs).
- Headings without `:TAG:` are prose/grouping: skipped, their children still count.
- Tree roots have `:ID:` (links point at them) and no `:TAG:`.
- Each tag is defined exactly once across all trees, the type list and misc.
- Tags are set with properties, not heading tags, so the definition headings
  don't show up in tag searches.
- `:BELONGS:` on any note: one `[[id:...][title]]` link to its parent node.

## The function

`(+node-types)` in a new `+node-types.el` (Emacs), returning:

```elisp
(:types  (("system" :title "System" :trees ("<domain-id>" "<parts-id>")) ...)
 :trees  (("<domain-id>" :title "Domain" :tags (("emacs" "cs" "unix" "emacs") ...)) ...)
 :misc   ("ai_gen" "draft" ...)
 :errors ("tag web defined twice" "System: :TREES: link to missing id ..."))
```

(each tree tag maps to its full path), plus `+node-types-json` for vault-backend.
Re-read when the *my vault* file's mtime changes; cached otherwise.

Users:
1. **Org group tags** — the trees are loaded into `org-tag-persistent-alist`
   (`:startgrouptag` form), so an org tag search for `cs` matches `emacs`.
2. **The sidebar** (below).
3. **Area ranking** in `+endgame-capture.el` (replaces `+endgame-node-type-tags`).
4. **vault-backend**: `NODE_TYPE_TAGS` is replaced by a call to
   `+node-types-json` through the vault-emacs daemon (like `+sleep-plan-json`);
   its tag search widens through groups the same way.

## The sidebar

Replaces the flat view on `SPC o p` (same file `+tag-tree.el`, same keys:
RET/TAB expand/visit, `gr` refresh, `q` quit).

Which nodes: every org-roam node (file or ID'd heading) whose **own** tags (filetags
for a file, the heading's own tags for a heading; never inherited) include a type tag.
Data comes from the org-roam DB (tags, properties, ids).

Placement of a node:
- **Root** = its type.
- Then one level per tree, in the type's `:TREES:` order: the full path of the
  note's tag in that tree. A tree the note has no tag in adds no level.
- A note with tags in two branches of one tree (`:cs:askesis:`) shows in both.
- **`:BELONGS:`**: the note shows only under its parent (wherever the parent
  shows), not at its own place. Under the parent it gets levels only for the trees
  where it's *not* in the same branch as the parent
  (sleep optimization system [askesis] → component → current sleep setup [askesis, component]).

```
▸ ⚠ definition errors
▾ system
  ▾ askesis
    ▾ sleep optimization system
      ▾ component
          current sleep setup
▾ atomic
  ▾ cs
      <notes tagged only cs>
    ▾ unix
      ▾ emacs
          <file>
▸ untyped
▸ ⚠ unknown tags
```

Marked:
- **untyped** branch: nodes with no type tag.
- **⚠** on a note: a tag from a tree its type doesn't use; `:BELONGS:` to a missing
  id; a belongs loop (cut, note shown at its own place).
- **⚠ unknown tags** branch: tags used on notes but defined nowhere (not in a
  tree, not a type, not misc), with the notes using them.
- **⚠ definition errors** branch at the top: the function's `:errors`.

## Area ranking (corrected call)

Today a node-type tag (`system`, `tmn`, ...) ranks wider than a topic tag, so a
`:tmn:system:askesis:` note goes to the askesis area even though `tag:tmn` is a
source. Rule kept, now derived: **a tag in the Domain tree is narrow; every
other defined tag (types, Parts, Tutoring, Journal) is wide**. The Domain tree
is marked by `:AREA_RANK: narrow` on its root heading (no name in code).

Any type or tag heading may set `:ICON:` — the glyph itself as text (a nerd-font
character); the sidebar draws it before the name. No icon lives in code.
Today's area sources: askesis, business, chess, cs, essay, gaming, gym, piano,
project, system, tmn, tutoring — business/chess/essay/gym/piano must be placed
in the Domain tree (or be types) or their ranking changes.

## Migration

1. Write the two definition nodes from the current prose. Every tag in use (76)
   gets a home — tree, type, or misc. I propose the placement list, you review.
2. A script proposes `:BELONGS:` for existing notes from prose like
   "Component of the [[id:...]]" / "part of [[id:...]]"; you review the list
   before anything is written.
3. Delete `+endgame-node-type-tags` and `NODE_TYPE_TAGS`; point their users at
   the function.

## Approaches considered

Where the definition lives:
- (a) `org-tag-persistent-alist` in `doom-config.org` — pure code; the prose in
  *my vault* drifts from it, vault-backend still needs its own copy.
- (b) a `roam/config/tags.org` in org's `#+TAGS: [ cs : web ]` syntax — native,
  but separates the definition from its explanation and can't express which
  trees a type uses.
- **(c) chosen**: two vault nodes, properties + heading nesting, links between
  them. Meaning and definition in one place; links avoid name lookups.

How one function serves two languages:
- two parsers (elisp + TS) of the same note, as the areas note is today —
  rejected: "one function, not a couple of definitions".
- **chosen**: one elisp function; vault-backend calls it through the daemon it
  already uses for `+sleep-*-json`.

## Left to the builder

- Exact plist/JSON shape and error wording.
- vault-backend when the daemon is down: keep the last good answer on disk and
  use it (the server already has fallbacks for `vault_agenda`).
- Sidebar rendering details (indent, counts, faces).
- Tests: definition parsing (nesting, skipped headings, duplicates, dead
  links), placement (paths, BELONGS, same-branch skipping, loops, untyped,
  unknown), group-tag search.

## Views (2026-12-13)

A view is an order of levels the sidebar nests by: tag trees (id links), `Type` (the node type) and `*` (the rest of the type's own `:TREES:`, in order). They live in the vault, under the heading the node-types node's `:VIEWS:` links to, one heading per view with `:LEVELS:`; no view lives in code (with none defined, the one view is `Type *`). Rules: a tree a type doesn't use isn't a level for its nodes; a tree the view doesn't name isn't a level at all; a node with no tag from a level skips it and sits one step up; `:BELONGS:` children stay straight under their parent; warnings are judged against the type's own `:TREES:`, whatever the view. Where tags and types share a level (a view led by a tree), tags come first and types after, holding what has no tag from that tree. Views are made in the sidebar, not by hand: `c` builds one and `m` changes the one showing, in an editor buffer under the sidebar, one level per line (the sidebar regroups as it changes, a line that isn't a level shows in its header); `C-c C-c` writes it as a heading under the views heading, `C-c C-k` puts the sidebar back; `d` deletes the view showing after asking. *by type* (`Type *`) is built in, always first, and can't be deleted or shadowed. `v` cycles, `V` picks, the choice is remembered (`doom-store`), each view keeps its folds.
