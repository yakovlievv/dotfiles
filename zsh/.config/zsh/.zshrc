# ┌─ Cache eval helper: caches shell init scripts to avoid spawning subprocesses on every shell start
_cache_eval() {
    local name="$1"
    shift
    (($+commands[$1])) || return 0
    local cache="${XDG_CACHE_HOME:-$HOME/.cache}/zsh/${name}.zsh"
    local bin_path="${commands[$1]}"
    if [[ ! -f "$cache" ]] || [[ -n "$bin_path" && "$bin_path" -nt "$cache" ]]; then
        mkdir -p "${cache:h}"
        "$@" >"$cache"
    fi
    source "$cache"
}

_cache_eval starship starship init zsh
_cache_eval zoxide zoxide init zsh
# fnm can't be cached: its output holds a per-shell FNM_MULTISHELL_PATH, so a cache makes every shell share one Node version
(($+commands[fnm])) && eval "$(fnm env --use-on-cd --version-file-strategy=recursive --shell zsh)"

# ┌─ ssh-agent (macOS: handled by keychain — add UseKeychain+AddKeysToAgent to ~/.ssh/config)
if [[ "$OSTYPE" == "linux-gnu"* ]]; then
    # systemd user socket (ssh-agent.socket); keys get added on first use via AddKeysToAgent
    export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/ssh-agent.socket"
fi

# ┌─ History
SAVEHIST=100000
HISTSIZE=100000

setopt append_history inc_append_history share_history
setopt hist_ignore_all_dups hist_reduce_blanks hist_ignore_space
setopt hist_verify

set bell-style none

# ┌─ some options
export KEYTIMEOUT=20
export HOMEBREW_NO_ENV_HINTS=1
export TRANSPARENT_TERMINAL=1

setopt auto_menu menu_complete # autocmp first menu match
# setopt autocd # type a dir to cd
setopt auto_param_slash           # when a dir is completed, add a / instead of a trailing space
setopt no_case_glob no_case_match # make cmp case insensitive
setopt globdots                   # include dotfiles
setopt extended_glob              # match ~ # ^
setopt interactive_comments       # allow comments in shell
unsetopt prompt_sp                # don't autoclean blanklines
stty stop undef                   # disable accidental ctrl s

# ┌─ System-specific settings:
if [[ "$OSTYPE" == "darwin"* ]]; then # Macos
    if [[ ! "$PATH" == */opt/homebrew/opt/fzf/bin* ]]; then
        PATH="${PATH:+${PATH}:}/opt/homebrew/opt/fzf/bin"
    fi
    _cache_eval fzf fzf --zsh
    source /opt/homebrew/share/zsh-autosuggestions/zsh-autosuggestions.zsh
    source "$ZDOTDIR/kanagawa_theme.zsh"
    # source "$ZDOTDIR/catppuccin_theme.zsh"
    source /opt/homebrew/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
elif [[ "$OSTYPE" == "linux-gnu"* ]]; then # Linux
    _cache_eval fzf fzf --zsh
    source /usr/share/zsh/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh
    source "$ZDOTDIR/kanagawa_theme.zsh"
    # source "$ZDOTDIR/catppuccin_theme.zsh"
    source /usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
fi

[ -f "$ZDOTDIR/.zshrc.local" ] && source "$ZDOTDIR/.zshrc.local"

# ┌─ Source other files:
source "$ZDOTDIR/tab_comp.zsh"
source "$ZDOTDIR/functions.zsh"
source "$ZDOTDIR/aliases.zsh"

# ┌─ Bindings:
bindkey -v
bindkey -r '\ec'
bindkey '^F' fzf-cd-widget
bindkey '^Y' autosuggest-accept
bindkey '^E' autosuggest-accept-word
bindkey '^X^A' autosuggest-toggle # Ctrl+X then Ctrl+A

# C-w h/j/k/l switches tmux panes; a lone C-w still deletes a word after
# KEYTIMEOUT. tmux forwards C-w to zsh at the prompt (see tmux/binds.conf).
for _k _d in h L j D k U l R; do
    eval "_tmux-pane-$_k() { tmux select-pane -$_d }"
    zle -N _tmux-pane-$_k
    bindkey -M viins "^W$_k" _tmux-pane-$_k
    bindkey -M vicmd "^W$_k" _tmux-pane-$_k
done
unset _k _d

# precmd() { echo "" } # Optional blank line after each thing

# ┌─ Transient prompt: collapse past prompts to `❯` with a timestamp on the right
_transient_prompt() {
    emulate -L zsh
    [[ $CONTEXT == start ]] || return 0
    while true; do
        zle .recursive-edit
        local -i ret=$?
        [[ $ret == 0 && $KEYS == $'\4' ]] || break
        [[ -o ignore_eof ]] || exit 0
    done
    local saved_prompt=$PROMPT
    local saved_rprompt=$RPROMPT
    PROMPT='%(?.%F{#9cabca}❯%f.%F{#e46876}❯%f) '
    RPROMPT='%F{#727169}%D{%H:%M:%S}%f'
    zle .reset-prompt
    PROMPT=$saved_prompt
    RPROMPT=$saved_rprompt
    if ((ret)); then
        zle .send-break
    else
        zle .accept-line
    fi
    return ret
}
zle -N zle-line-init _transient_prompt

# Lazy-load pnpm: defer PATH addition until first use
_lazy_pnpm() {
    unfunction pnpm 2>/dev/null
    export PNPM_HOME="$XDG_DATA_HOME/pnpm"
    export PATH="$PNPM_HOME:$PATH"
    pnpm "$@"
}
function pnpm { _lazy_pnpm "$@"; }

# bun completions
[ -s "/Users/yako/.bun/_bun" ] && source "/Users/yako/.bun/_bun"

# auto run tmux
if [ -z "$TMUX" ]; then
    tm
fi

# pnpm
export PNPM_HOME="/Users/yako/.local/share/pnpm"
case ":$PATH:" in
*":$PNPM_HOME/bin:"*) ;;
*) export PATH="$PNPM_HOME/bin:$PATH" ;;
esac
# pnpm end
# The following lines have been added by Docker Desktop to enable Docker CLI completions.
fpath=(/Users/yako/.docker/completions $fpath)
autoload -Uz compinit
((${+_comps[docker]})) || compinit
# End of Docker CLI completions
