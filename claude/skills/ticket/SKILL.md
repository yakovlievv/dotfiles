---
name: ticket
description: Tie this Claude Code session to a ticket in the vault - find or create the ticket with the session's uuid, set it STRT and give the tmux window a one-word name. Use at the first real task of a session (a change, a fix, a feature, research with a result), before starting on it, and when the prompt names a ticket. Not for questions, lookups or study sessions (my-study tracks those).
allowed-tools: Read, Bash, Glob, Grep
---

One session, one ticket, one uuid. Do this once per session, quietly: one line to
the user at the end, then get on with the task. Don't ask whether to make a ticket.
Skip it in a subagent and in a `claude -p` run.

The session's uuid is `$CLAUDE_CODE_SESSION_ID`. Call `vault_guide` first if you
haven't in this conversation.

## 1. The ticket

**The prompt names one** (`(id:<uuid>)`, an id, or its title): read it with
`vault_ticket`. If its `:ID:` is not this session's uuid, write the subtree back with
`:CLAUDE_SESSION: <this session's uuid>` in its drawer (replace an old value). Set it
STRT if it isn't.

**Otherwise** search the project's note for an open ticket about the same thing. A
clear match: treat it as named. No match: create it with one `vault_append`, passing
the session's uuid as `id`, so the ticket's `:ID:` is this session:

```
* STRT <short title> :<size>:
:PROPERTIES:
:REPO: <root folder of the project, e.g. ~/dotfiles>
:END:
asked [<today, e.g. 2026-12-22 Tue>]: <what the user wants and why, in a few lines>
- [ ] <step>
```

If it says the id is already used, this session has a ticket: read that one.
A second, unrelated task in the same session gets its own ticket without `id`, with
`:CLAUDE_SESSION:` in the drawer.

Which note:

| Folder | Note, heading |
|---|---|
| `~/org`, `~/dotfiles/emacs` | vault maintenance \| emacs config changes, `Quick changes` |
| `~/dotfiles`, `~/.claude`, the homelab | TMN for dotfiles, homelab and harness setup |
| anything else | the project's note (`vault_search` its name), under its `TMN` |

No note for the project: propose one, and start the task meanwhile.

## 2. The window

Skip this in a workmux worktree (`git config --get "branch.$(git branch --show-current).workmux-base"`
prints something): workmux named it already. Otherwise pick one short lowercase word for
the thing being worked on (`zoom`, `search`), not the action:

```
[ -z "$TMUX_PANE" ] || tmux rename-window -t "$TMUX_PANE" <word>
```

## 3. The worktree

In a git repo, when you aren't in a worktree yet, make one with the same word and work there:

```
git fetch -q origin && git worktree add -b <word> ../<repo>__worktrees/<word> origin/HEAD
```

No git (`~/org`, `~/dotfiles`): work in place.

## While working

Keep the ticket true with `vault_ticket`: tick steps, add what was decided and found.
Read it right before each write, and keep its heading line, tags (`:ai_gen:`) and drawers as they are.
When the user says it's done, use the `done` skill.
