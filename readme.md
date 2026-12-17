## Install

There is no install script at the moment. Link configs by hand, for example:

```sh
ln -s ~/dotfiles/bin ~/bin
```

Claude Code setup: see `claude/README.md`.

## Kanagawa Plum

Emacs is the reference for the palette and is ahead of the other apps: its violet is `#C08EE1` (stock Kanagawa oniViolet is `#957FB8`) and its blue `#83A3E2` (crystalBlue `#7E9CD8`). Every other app below still uses the stock values.

## Telegram / AyuGram theme

`telegram/kanagawa-plum.tdesktop-theme` matches the Emacs colours (plum backgrounds, Kanagawa text). It is Catppuccin Mocha from `catppuccin/telegram` with the palette swapped; rebuild with `python3 telegram/build.py <catppuccin src/mocha/desktop file>`. To install, send the file to Saved Messages, click it and apply.

## Vicinae theme

`vicinae/themes/kanagawa-plum.toml` is the same palette. Link it into place, then `vicinae theme set kanagawa-plum`:

```sh
ln -s ~/dotfiles/vicinae/themes/kanagawa-plum.toml ~/.local/share/vicinae/themes/
```

## Terminal tools (Kanagawa Plum)

fzf (`zsh/.zshenv`), the zsh collapsed prompt, bat (`bat/themes/Kanagawa Plum.tmTheme`) and git delta (`git/kanagawa-plum.gitconfig`) use the same palette. yazi uses the `dangooddd/kanagawa` flavor (`ya pkg install`) with plum backgrounds overridden in `yazi/theme.toml`. Run `bat cache --build` once on each machine, or bat and delta won't find the theme.

Vimium C: paste `vimium-c/ready.kanagawa-plum.css` into the extension's custom CSS box. `ready.css` is the old Catppuccin one.

Neovim (`nvim/lua/plugins/colorscheme.lua`, kanagawa `colors.palette`) and tmux (`tmux/tmux.conf` palette block) retint only backgrounds and lines; text colours are stock Kanagawa wave. After a palette change in Neovim run `:KanagawaCompile`.

## Google Search (Stylus)

`stylus/google-kanagawa-plum.user.css`: in Stylus, "Write new style", tick "as UserCSS", paste the file and save. It relies on Google's class names, so it can break when Google changes them.

## Starship

`starship/starship.toml`: plum greys, faint dot filler, exit code on failure. There is no live clock; past prompts show the time each command was run (`_transient_prompt` in `.zshrc`).

## Pane keys: Ctrl+W chord, Ctrl+Backspace delete-word

Same chord in tmux, Neovim and Doom: `Ctrl+W h/j/k/l` moves between panes, `Ctrl+W v` / `Ctrl+W s` split side by side / top and bottom. In Neovim the same keys move between splits and cross into tmux panes at the edge (`nvim/lua/plugins/navigator.lua`).

Two keys have to stay apart, so the terminals (`ghostty/config`, `kitty/kitty.conf`, `wezterm/wezterm.lua`) rewrite them:

- **Ctrl+Backspace** sends a plain `^W`. tmux has no binding for it, so every program gets it as delete-word (zsh, Claude Code, Neovim insert mode).
- **The physical Ctrl+W key** sends the private sequence `\e[1337~`. tmux maps it to `User0` (`user-keys[0]` in `tmux/binds.conf`): in Neovim it becomes a real `^W`, elsewhere it opens the `ctrlw` key table. Pressing Ctrl+W twice sends a real `^W`.

Outside tmux the physical Ctrl+W sends that private sequence, so programs there don't see it as `^W`.

After changing these, quit and reopen the terminal (a config reload isn't reliable for keybinds) and `exec zsh` in open shells. If Ctrl+Backspace feels slow at the zsh prompt, some `^W…` chord is bound in zsh and it waits `KEYTIMEOUT` for the next key; check with `bindkey -M viins | grep '"\^W'`.
