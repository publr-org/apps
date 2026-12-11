[[ -f "$PUBLR_USER_ZDOTDIR/.zshrc" ]] && source "$PUBLR_USER_ZDOTDIR/.zshrc"

# The publr command Desktop ships comes first, whatever the person's own setup put on the PATH.
[[ -n "$PUBLR_COMMAND_DIR" && -x "$PUBLR_COMMAND_DIR/publr" ]] && path=("$PUBLR_COMMAND_DIR" $path)

# FinalTerm / OSC 133 semantic prompt marks (the same ones Ghostty, iTerm2 and
# VS Code use): C = a command started, D;<status> = it finished. Publr Desktop's
# terminal bridge turns these into the "busy" signal that drives the page takeover.
__publr_preexec() { printf '\e]133;C\a' }
__publr_precmd()  { local st=$?; printf '\e]133;D;%s\a' "$st"; printf '\e]133;A\a' }
autoload -Uz add-zsh-hook
add-zsh-hook preexec __publr_preexec
add-zsh-hook precmd  __publr_precmd

# History named after this folder goes to the person's own folder, as in their terminal.
if [[ -n "$HISTFILE" && "$HISTFILE" == "$ZDOTDIR"/* ]]; then
  HISTFILE="${PUBLR_USER_ZDOTDIR:-$HOME}/${HISTFILE:t}"
fi

# Child shells should see the user's real ZDOTDIR again.
if [[ -n "$PUBLR_USER_ZDOTDIR" && "$PUBLR_USER_ZDOTDIR" != "$HOME" ]]; then ZDOTDIR="$PUBLR_USER_ZDOTDIR"; else unset ZDOTDIR; fi
