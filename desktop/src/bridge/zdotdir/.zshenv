# Publr terminal: ZDOTDIR shim. Loads the user's own startup files from
# $PUBLR_USER_ZDOTDIR, then adds prompt/command marks the bridge listens for.
[[ -f "$PUBLR_USER_ZDOTDIR/.zshenv" ]] && source "$PUBLR_USER_ZDOTDIR/.zshenv"
