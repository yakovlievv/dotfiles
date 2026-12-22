# Claude Code setup

Shared across machines. Symlink these two files only, never the whole `~/.claude`
(it holds login state, history and caches).

```sh
mkdir -p ~/.claude
for f in CLAUDE.md settings.json; do
  [ -e ~/.claude/$f ] && [ ! -L ~/.claude/$f ] && mv ~/.claude/$f ~/.claude/$f.bak
  ln -sfn ~/dotfiles/claude/$f ~/.claude/$f
done
```

## Skills

Link the ones in `skills/`:

```sh
mkdir -p ~/.claude/skills
for s in ~/dotfiles/claude/skills/*/; do ln -sfn "${s%/}" ~/.claude/skills/; done
```

- `ticket`: at a session's first real task, finds or creates its vault ticket (the
  ticket's `:ID:` is the session's uuid) and gives the tmux window a one-word name.
- `done`: docs and vault note, ticket DONE, merge and clean up the worktree or commit
  dotfiles on the homelab, close the window.
- `my-study`: the study curriculum.

## Theme

`themes/kanagawa-plum.json` is the same palette as the rest of the setup. Link it,
restart Claude Code if `~/.claude/themes` was new, then pick it in `/theme`.

```sh
mkdir -p ~/.claude/themes
ln -sfn ~/dotfiles/claude/themes/kanagawa-plum.json ~/.claude/themes/
```

## Per machine (not in dotfiles)

- `~/.claude/machine.md`: instructions for this machine only, imported by `CLAUDE.md`.
- `~/.config/zsh/.zshrc.local`: machine environment variables. It sits inside
  dotfiles, so add `zsh/.config/zsh/.zshrc.local` to `~/dotfiles/.stignore`
  on every machine (Syncthing does not sync `.stignore` itself).

## Not copied

- claude.ai connectors (including the vault) follow the account.
- Plugins are declared in `settings.json`. Auto-install on a fresh machine is untested.
- `workmux` (agent status hooks in `settings.json`; they do nothing where it is
  missing). Link its config: `ln -s ~/dotfiles/workmux ~/.config/workmux`.
