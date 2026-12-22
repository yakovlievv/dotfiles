# Every claude session works on a ticket (design, approved 2026-12-22)

**Why:** an agent must be tied to a ticket that can be found and reopened, whether it
was started from Emacs (`SPC w`) or by typing `claude` in a shell, with or without git.

## Behaviour
- **One uuid.** A new ticket's `:ID:` is the claude session id. `vault_append` takes an
  optional `id` for this. A ticket that existed before the session keeps its `:ID:`
  (notes may link it) and gets `:CLAUDE_SESSION: <uuid>` instead.
- **Shell start.** At the first real task (not a question or lookup) claude finds the
  matching ticket or creates one in the project's note without asking, sets it STRT
  (no clock), saves the folder as `:REPO:`, renames the tmux window to one word.
- **Vault start.** `SPC w` / `SPC W` also work on folders without git: a plain tmux
  window with claude in it. Git repos keep workmux, with one-word names.
- **Reopen.** `SPC w` on a ticket goes to its live window, else resumes the conversation.
- **Done.** The `done` skill replaces `merge`: docs and vault note, clock out, DONE;
  then in a worktree merge/push/clean up, for dotfiles commit on the homelab only the
  files this session touched; last, close the window (only claude's pane if another
  pane is running something).
- **Transcripts stay**, so the uuid on the ticket keeps working.

## Approaches
1. **Two skills + a CLAUDE.md rule, Emacs only launches (picked).** Same steps for both
   starts, no new program. Depends on claude following the rule.
2. A SessionStart hook that creates the ticket. Certain to run, but before the task is
   known, so every question makes a junk ticket.
3. A `ticket` shell command wrapping `claude`. Needs typing the title up front, and a
   plain `claude` still has no ticket.

## Non-goals
Merge queue, PR-closing job, stuck-work board (their own tickets).

## Left to the builder
How a live window is recognised; exact skill wording.
