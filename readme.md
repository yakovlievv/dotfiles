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
