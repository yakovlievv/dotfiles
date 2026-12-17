---
name: merge
description: Finish the current workmux branch - close its vault ticket, update the vault note, commit, rebase and run `workmux merge`, which merges, pushes and removes the window. Use in a workmux worktree (one made by `workmux add`) when the user says the work is done, tested, ready to merge or ship it.
allowed-tools: Read, Bash, Glob, Grep
---

**Arguments:** `$ARGUMENTS`

Check the arguments for flags:

- `--keep`, `-k` → pass `--keep` to `workmux merge` (keeps the worktree and tmux window after merging)
- `--no-verify`, `-n` → pass `--no-verify` to `workmux merge`

Strip all flags from arguments.

`workmux merge` is the last thing this session does: it merges into the base
branch, pushes it, and removes this worktree, its local branch and this tmux
window, which ends you. Everything else comes first.

## Step 1: Ticket and vault

If this session was started on a vault ticket (the first prompt names it as
`(id:<uuid>)`):

1. Update the vault note the ticket lives in so it describes the project as it
   is now: the features, components and keys this work added or changed. That
   note is the documentation the user reads; the repo's markdown docs come
   second (update them too when they cover what changed).
2. If the ticket has a running clock, clock it out with `vault_clock`. Don't
   stop to ask about it.
3. Mark the ticket DONE with `vault_set_todo` (its id as target), with a one-line
   note of what was merged.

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

If no base branch is configured, default to "main".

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

Include `--keep` only if the `--keep` flag was passed in arguments.
Include `--no-verify` only if the `--no-verify` flag was passed in arguments.

If it fails, the window stays: fix the cause (usually a conflict) and run it
again. If it can't be fixed, set the ticket back to STRT and say why.
