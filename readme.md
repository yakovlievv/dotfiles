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

## Hopping between machines (tmux-hop)

Every machine (MacBook `sirius`, homelab `server`, Arch workstation `arch`) runs its own normal tmux. You attach to one at a time, so there is no nesting: one prefix and one bar.

- **prefix f** (`bin/tmux-sessionizer`) lists folders and sessions from every machine in `tmux/hosts`. This machine's entries come first. Other machines' entries are tagged `host ›`, and a machine that doesn't answer within 3 seconds is left out. `Ctrl+X` kills the highlighted session on whichever machine it lives on.
- **prefix C-f** (`tmux-sessionizer --recent`) lists only live sessions, from every machine, last used first and without the current one. So `C-Space C-f Enter` toggles between the last two sessions, also across machines. A machine that didn't answer is not waited for again (`~/.cache/tmux-hop/down/`); each press checks on it in the background, so it's back in the list one press after it comes online. On a machine that can't ssh to the one you sit at, that one shows as `← back to <machine>`.
- Picking an entry on this machine switches session as usual. Picking one on another machine detaches this terminal and attaches it to that machine's tmux (`ssh -t host tmux-hop attach …`). A terminal that hopped in also gets `← back to <machine>` at the top, which returns to the session it left. This works even when this machine can't ssh to that one. The prefix (`C-Space`) and the top bar are the same everywhere (`tmux/tmux.conf`); only the bar contents differ per machine.
- `bin/tmux-hop loop` runs on the machine you sit at and does the hopping. It starts by itself on the first hop away from a plain `tm` client. Because the loop stays home, going sirius → server → sirius never stacks ssh in ssh. Detaching (`prefix d`) ends the loop and drops you back to the shell.
- `tmux/hosts` holds one machine per line: name, then ssh target. A machine reads its own name from `~/.hop_name`, falling back to `hostname -s`. The homelab's hostname is `arch`, so it needs `~/.hop_name` set to `server`.
- ssh connection sharing comes from the script itself (`ControlPath ~/.ssh/cm-%C`, kept for 10 minutes), so no `~/.ssh/config` change is needed.
- To hop *onto* a machine, every other machine needs key-based ssh access to it, with its host key accepted once. On the Mac, `zsh/.zshenv` adds Homebrew to `PATH`, because `ssh sirius tmux …` is not a login shell.

## Dictation (mac/dictate)

Free, local replacement for Wispr Flow on the Mac. Code and details: `mac/dictate/README.md`.

- Super+D starts; Super+D again stops and pastes into the focused app. Your clipboard is restored afterwards.
- A small pill at the bottom of the screen shows the live transcript as you talk. Esc twice discards, Tab cycles the language (auto → EN → UK → RU), Cmd+E opens the text in nvim.
- Build once with `mac/dictate/build`. Needs `brew install whisper-cpp` and the model in `~/.local/share/dictate/`.

## Touch ID for sudo (mac/touchid-sudo)

- Run once per Mac: `brew install pam-reattach`, then `sudo ~/dotfiles/mac/touchid-sudo`. It writes `/etc/pam.d/sudo_local`, which survives macOS updates, and undoes itself if sudo stops working.
- `pam_reattach` is what makes the prompt appear inside tmux. The script copies it to `/usr/local/lib/pam` owned by root, because sudo loads it as root and `/opt/homebrew` is writable without a password. Rerun the script to pick up a new version.
- To undo: `sudo rm /etc/pam.d/sudo_local`.

## ssh into the Mac: keys only

Password login is off in `/etc/ssh/sshd_config.d/010-keys-only.conf` (`PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin no`). Its name sorts before `100-macos.conf` because sshd keeps the first value it reads. A machine that needs to ssh in must have its public key in `~/.ssh/authorized_keys`. To undo, delete the file.
