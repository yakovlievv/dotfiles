---
name: done
description: Finish this session - update the docs and vault note, close its ticket, merge and push the worktree (or commit dotfiles on the homelab), clean up and close the tmux window. Use when the user says the work is done, tested, ready to merge or ship it, in any folder, with or without git.
allowed-tools: Read, Bash, Glob, Grep
---

**Arguments:** `$ARGUMENTS`

Flags, for a worktree only:

- `--keep`, `-k` → pass `--keep` to `workmux merge` (keeps the worktree and tmux window after merging)
- `--no-verify`, `-n` → pass `--no-verify` to `workmux merge`

The last step closes this tmux window, which ends you. Everything else comes first.
The conversation stays on disk, so the ticket can reopen it.

## Step 1: Ticket and vault

The session's ticket is the one whose id is `$CLAUDE_CODE_SESSION_ID`, or the one you
took with the `ticket` skill, or the one the first prompt names as `(id:<uuid>)`.
No ticket (the session was only questions): skip 2 and 3.

1. Update the docs so they describe the project as it is now: the vault note the
   ticket belongs to (the features, components and keys this work added or changed;
   it's the documentation the user reads), then the repo's markdown docs.
2. If the ticket has a running clock (an open `CLOCK:` line in `vault_ticket`), clock it
   out: close that line with the time now. Don't stop to ask about it.
3. Tick the finished steps and mark the ticket DONE, with a one-line note of what was
   done. Steps that weren't done: say so and ask, don't tick them.

Then, by where the work is:

- a git worktree → steps 2 to 4
- `~/dotfiles` → step 5, then 6
- anything else (`~/org`: the homelab commits it) → step 6

## Step 2: Commit

Check for staged, unstaged, and untracked changes with `git status --porcelain`. If
there are changes, stage all of them with `git add -A`, review the staged diff,
and commit. Use lowercase, imperative mood, no conventional commit prefixes.
Skip if the working tree is clean.

## Step 3: Rebase

Get the base branch from git config:

```
git config --local --get "branch.$(git branch --show-current).workmux-base"
```

If no base branch is configured (a worktree made with `git worktree add`), default to "main".

If the base branch doesn't exist locally (`git rev-parse --verify --quiet
<base-branch>` prints nothing), skip this step. This is the case in a workspace
on a remote server, where `workmux merge --rebase` rebases on the local machine.

Rebase onto the base branch (do NOT fetch first; `workmux merge` pulls the
target branch itself before merging):

```
git rebase <base-branch>
```

If conflicts occur:

- BEFORE resolving any conflict, understand what changes were made to each
  conflicting file in the base branch
- For each conflicting file, run `git log -p -n 3 <base-branch> -- <file>` to
  see recent changes to that file in the base branch
- The goal is to preserve BOTH the changes from the base branch AND our branch's
  changes
- After resolving each conflict, stage the file and continue with
  `git rebase --continue`
- If a conflict is too complex or unclear, ask for guidance before proceeding

## Step 4: Merge

Say in one or two lines what is being merged, then run:

`workmux merge --rebase --notification [--keep] [--no-verify]`

It pulls, merges, pushes and removes the worktree, its local branch and, when workmux
made it, this window. For a worktree made with `git worktree add`, run it from the main
checkout with the worktree's name (`cd <repo> && workmux merge <name> --rebase`), then do
step 6.

Include `--keep` only if the `--keep` flag was passed in arguments.
Include `--no-verify` only if the `--no-verify` flag was passed in arguments.

If it fails, the window stays: fix the cause (usually a conflict) and run it
again. If it can't be fixed, set the ticket back to STRT and say why.

## Step 5: Commit dotfiles on the homelab

`~/dotfiles` is a Syncthing copy; its git repo is on the homelab (`ssh server`, same path).
Commit only the files this session changed: other sessions work in the same folder.

1. Wait until Syncthing has carried them over: `shasum -a 256 <files>` here equals
   `ssh -o ConnectTimeout=5 server 'cd ~/dotfiles && sha256sum <files>'`.
2. `git diff -- <files>` there. Changes in it that aren't yours: ask.
3. `git add -- <files> && git commit -m "<message>" -- <files>` there (deleted and new
   files too), then `git push` if it has a remote. Lowercase, imperative, no prefixes.

Homelab unreachable: set the ticket back to STRT, say so, and stop here.

## Step 6: Close the window

Say in one or two lines what was finished, then, as the very last command:

```
[ -n "$TMUX_PANE" ] || exit 0
if tmux list-panes -t "$TMUX_PANE" -F '#{pane_id} #{pane_current_command}' |
   grep -v "^$TMUX_PANE " | grep -qvE ' (workmux|zsh|bash)$'; then
  tmux set -w -t "$TMUX_PANE" automatic-rename on   # something else runs here: leave it
  tmux kill-pane -t "$TMUX_PANE"
else
  tmux kill-window -t "$TMUX_PANE"
fi
```
