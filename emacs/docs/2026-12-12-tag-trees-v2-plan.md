# Tag trees v2 Implementation Plan

**Status:** done [2026-12-13]. Trees, types and code landed; the review list was applied (120 notes); 89 daily notes got `journal`; Status tree added to System and Tutoring.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rework the vault's tag trees (Domain split, new Kind tree, fewer node types and misc tags) and retag every note to match, with Vlad reviewing every judgment call before it lands.

**Architecture:** The definition lives in two headings of *the vault* note (`Node types` id:1490c8df-a6b2-4365-b72e-16114fb525d8, `Tag trees` id:542ffa9c-8ce5-4a50-b255-4ed4cbb17b50); `+node-types.el` reads it generically, so the tree change is an org edit only. A one-shot Python script does the mechanical retag on disk; Claude writes a review list into the vault for the judgment calls, Vlad edits it, the same script applies it. vault-backend gets a two-line cleanup on the server's main.

**Tech Stack:** org files in `~/org` (synced by Syncthing; git lives on the server, no git here), Python 3 (one-shot script, scratchpad), Emacs (`+node-types`, `+tag-tree`), vault-backend (TypeScript, `ssh server`, `~/vault-backend`, main).

**Spec:** vault note *vault maintenance | emacs config changes* → `Quick changes / there is a large fucking mess with tags / design: tag trees v2 [2026-12-12 Sat]`, plus the decisions below that came after it was written.

## Global Constraints

- Decisions after the written design (all approved by Vlad 2026-12-12): Kind tree also has `person`; `devops` stays (under cs); `concept` stays a node type; each concept's atomic notes get `:BELONGS:` to the concept note so the sidebar nests them.
- Domain tree: `cs` → `web` (→ `js`, `frontend`), `networks`, `security` (→ `auth`), `db`, `devops`, `ai`, `architecture`, `unix` (→ `linux`, `emacs`, `vim`), `python`, `dev_env`; `askesis` → `study` (→ `pkm`); top level `health`, `gym`, `psychology`, `neurobiology`, `philosophy`, `music` (→ `piano`), `english`, `gaming`, `business`, `chess`, `personal`. `learning` removed. Domain keeps `:AREA_RANK: narrow`.
- Kind tree (new, under Tag trees): `tool`, `book`, `film`, `video` (Vlad's own video ideas only), `story`, `essay`, `person`. `:AREA_RANK: narrow` on the tree (area `reading_writing` sources `tag:essay`; essay was a narrow type, it must stay narrow).
- Node types after: `atomic`, `concept`, `material`, `index`, `fleeting`, `project`, `system`, `tutoring`, `journal`. Removed: `book`, `structure`, `essay`.
- `:TREES:`: atomic, concept, index = Domain Kind; material = Domain Kind Status (book notes carry planned/active/finished); fleeting = Domain; project/system/tutoring/journal unchanged.
- Misc: `ai_gen`, `crypt`, `draft`, `captured`. Removed outright: `agenda`, `misc`. `ai_task` moves out of misc into the task tags of *Task management* (id:d72b7c76-5253-4376-aec3-84d7925485f3).
- Tag only the deepest tag of a path. The node type is the first filetag.
- Vlad's own text: tree edits approved; no other prose rewording. Journal notes and `archive/` are never touched.
- Work with all of Vlad's Emacs vault buffers saved (Syncthing + vault-api also write these files).

## Review Focus

1. A note whose filetags line has no closing colon (`:project:cs:unix:emacs:planned`) — the parser must still read every tag, and the rewrite must end with `:`.
2. A note with both a type and a removed type (`:english:material:index:tutoring:`) — `index` wins, `material` drops, no note ends with two types.
3. A book note (`:book:finished:askesis:`) — becomes `:material:book:finished:askesis:`, and still shows in the book gallery (`+book-gallery.el` queries tag `book`).
4. An essay (`:essay:askesis:`) — becomes `:atomic:essay:askesis:` and stays in area `reading_writing`.
5. A heading-level node (a heading with an `:ID:` and its own tags) — out of scope for the script; it only rewrites `#+filetags:`, and the final ⚠ check catches what's left.

---

### Task 1: The definition

**Files:**
- Modify: `~/org/roam/20260531180423-my_vault.org` (headings `Node types`, `Tag trees`, `Misc tags`)
- Modify: the *Task management* note (its task-tags list gets `ai_task`; find the file with `grep -l "^#+title: Task management" ~/org/roam/*.org`)
- Test: `~/.config/doom/tests/node-types-test.el` (existing, must stay green)

**Interfaces:**
- Produces: the tag set later tasks validate against — read it with `(+node-types)`; its `:errors` must be nil.

- [ ] **Step 1:** Edit `Node types`: delete the `Book`, `Structure` and `Essay` type headings (the *Other* grouping heading goes if empty); set `:TREES:` per Global Constraints, linking the new Kind tree by its id.
- [ ] **Step 2:** Edit `Tag trees`: apply the Domain changes; add `*** Kind` with an `:ID:` (generate with `uuidgen | tr A-Z a-z`), `:AREA_RANK: narrow`, one line under it ("what the note itself is"), and a `:TAG:` child per kind with a one-line description (`video`: "an idea for my own video; someone else's video is plain material").
- [ ] **Step 3:** Edit `Misc tags`: remove `misc`, `ai_task`, `agenda`, `story`, `video`; add `crypt` ("encrypted"). Add `ai_task` ("a task for ai") to the task tags in *Task management*.
- [ ] **Step 4: Verify** — `emacsclient --eval '(progn (setq +node-types--cache nil) (plist-get (+node-types) :errors))'` → `nil`; and `emacsclient --eval '(+node-types-wide-p "essay")'` → `nil`.
- [ ] **Step 5: Run tests** — `cd ~/.config/doom && emacs --batch -L . -l ert -l tests/node-types-test.el -l tests/tag-tree-test.el -f ert-run-tests-batch-and-exit` → all pass.

### Task 2: Mechanical retag script

**Files:**
- Create: `/private/tmp/claude-501/s/375575707593/scratchpad/retag.py` (one-shot; not kept)

**Interfaces:**
- Produces: `retag.py [--apply] [--list FILE]` — default prints `path: old → new` for every change and writes nothing; `--apply` writes; `--list FILE` (Task 4) applies a review list instead of the rules.
- `parse(line: str) -> list[str]`, `render(tags: list[str]) -> str` (`#+filetags: :a:b:`), `rules(tags: list[str], path: str) -> list[str]`.

Rules, in order, on `#+filetags:` of every `~/org/roam/**/*.org` except `daily/` and `config/`:
1. `book` present and no other type → prepend `material`.
2. `essay` present and no other type → prepend `atomic`.
3. `structure` → `index`, except the two review-list notes (dzereltse-app audit, lab results), which keep their tags.
4. `index` present → drop `material` and `study`.
5. `english`/`tutoring` note with `material` → `material` becomes `topic`.
6. drop `agenda`; `learning` → `study`.
7. `video`: `33 Cli Tools You Need to Try` → drop `video`, prepend `material`; `emacs org changed my life — and nobody's talking about it` → prepend `atomic`, keep `video`; `pitfals in vim` → review list.
8. drop any tag whose descendant is also present (paths from the new trees).
9. move the type tag first, keep the rest in order, dedupe.
Leaves `study` on untyped notes alone: they go to the review list (they need a type).

- [ ] **Step 1: Write the self-check** — at the bottom of `retag.py`, `assert`s run with `python3 -I retag.py --selftest`:
  - `parse("#+filetags: :project:cs:unix:emacs:planned")` == `["project","cs","unix","emacs","planned"]`
  - `rules(["book","finished","askesis"], "x")` == `["material","book","finished","askesis"]`
  - `rules(["essay","askesis"], "x")` == `["atomic","essay","askesis"]`
  - `rules(["cs","unix","emacs","concept"], "x")` == `["concept","emacs"]`
  - `rules(["english","tutoring","material"], "x")` == `["tutoring","english","topic"]`
- [ ] **Step 2:** `english-material` (`:english:material:index:tutoring:`) is the one note with two types (index, tutoring). Expected result: `:index:english:` — hard-code it by path, assert `rules(["english","material","index","tutoring"], "<its path>") == ["index","english"]`, don't generalise.
- [ ] **Step 3:** Run `--selftest` → no output, exit 0. Implement until it is.
- [ ] **Step 4: Dry run** — `python3 -I retag.py > dry.txt`; read every line. Expect roughly 200 changed notes; spot-check the five Review Focus cases by name.
- [ ] **Step 5: Apply** — with Vlad's Emacs buffers saved: `python3 -I retag.py --apply`. Then rerun the dry run → empty.

### Task 3: Review list

**Files:**
- Modify: *vault maintenance | emacs config changes*, new `:ai_gen:` heading `review list: tag trees v2` under the ticket (via `vault_append`)

**Interfaces:**
- Produces: one org line per note, the exact format Task 4 parses:
  `- [[id:UUID][title]] :new:tags: <- :old:tags:` and optionally ` | belongs [[id:UUID][parent]]`

- [ ] **Step 1:** Collect candidates: the 31 untagged notes; untyped notes still carrying `study`; notes the new domain tags fit (js, frontend, db, auth, networks, devops, health, psychology, neurobiology, philosophy, tool, person, film); `pitfals in vim`; dzereltse-app audit → `component` + belongs dzereltse-app; lab results → `component` + belongs health; JS, TS, css, computer-architecture, films → `index`.
- [ ] **Step 2: BELONGS for concepts** — for each `concept` note, list the `atomic` notes it links to (`vault_read` gives Links out with tags). One concept links it → propose `belongs` that concept. Several → propose the one whose title is the note's subject, and mark the line `# several concepts link this`.
- [ ] **Step 3:** Claude reads every candidate whose title doesn't settle it (`vault_read`, up to 10 per call) and writes the proposal. No note ID is invented: every id comes from a read.
- [ ] **Step 4:** Append the list, grouped (untagged, new domain tags, types, belongs). Tell Vlad it's there; he edits or deletes lines and says go. **Stop here until he does.**

### Task 4: Apply the review list

**Files:**
- Modify: `retag.py` (`--list FILE` mode)

- [ ] **Step 1: Self-check** — `parse_list_line("- [[id:abc][x]] :atomic:js: <- :cs:web: | belongs [[id:def][JS]]")` == `("abc", ["atomic","js"], "def")`; a line without `| belongs` gives `None` as the third value.
- [ ] **Step 2:** Implement: find the file by its `:ID:`; replace its filetags; if belongs is set, add `:BELONGS:  [[id:PARENT][title]]` to the file's top property drawer (replace an existing one). Refuse (print, skip) when the old tags in the line don't match the file now: the file changed since the list was written.
- [ ] **Step 3:** Copy the approved list out of the vault note into `list.txt`, dry run, read, `--apply`.

### Task 5: vault-backend

**Files (on `ssh server`, `~/vault-backend`, main):**
- Modify: `src/core/areas.ts:195` — drop `"structure"` from `NODE_TYPE_TAGS`
- Modify: `src/mcp/tools.ts:55` — `has(n, "index")` only; section title `Indexes`

- [ ] **Step 1:** Make both edits; `pnpm test` → pass; `pnpm build`.
- [ ] **Step 2:** Commit on main (`tag trees v2: structure merged into index`, with the Co-Authored-By line), push.
- [ ] **Step 3: Deploy** — `export XDG_RUNTIME_DIR=/run/user/$(id -u) && systemctl --user restart vault-mcp vault-api`; `systemctl --user is-active vault-mcp vault-api` → `active`.

### Task 6: Verify and docs

- [ ] **Step 1: Sidebar check** — `emacsclient --eval` the tag-tree warnings for all nodes (the same function `SPC o p` uses to draw ⚠ and `⚠ unknown tags`) → empty, apart from anything Vlad keeps on purpose. Fix leftovers by hand or add them to the review list.
- [ ] **Step 2:** Book gallery still lists every book; area of an essay (`my life goal`) is still `reading_writing`.
- [ ] **Step 3: Docs** — status line of `~/.config/doom/docs/2026-12-12-node-type-tree-design.md` (tag trees v2, Kind tree); the *Revised rule: atomic, material, concept* TMN in *the vault* stays as is (it's Vlad's open draft), but the vault note's *Tagging a node* list gets "4. Kind tag" with a link to the Kind tree.
- [ ] **Step 4:** Ticket: `vault_set_todo` → DONE on *there is a large fucking mess with tags*, with a one-line summary appended.
