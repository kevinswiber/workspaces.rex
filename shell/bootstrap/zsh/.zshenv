# workspaces.rex starts zsh panes with ZDOTDIR set to this directory. Restore
# the user's ZDOTDIR and .zshenv, so the rest of their startup files load as
# usual, then start the workspace pane at the first prompt once the hook in
# shell/zsh/rex-workspaces.zsh has loaded.
if [[ -n ${REXWS_ZDOTDIR+x} ]]; then
    export ZDOTDIR=$REXWS_ZDOTDIR
else
    unset ZDOTDIR
fi
unset REXWS_ZDOTDIR
if [[ -r ${ZDOTDIR:-$HOME}/.zshenv ]]; then
    source "${ZDOTDIR:-$HOME}/.zshenv"
fi

__rex_ws_bootstrap() {
    add-zsh-hook -d precmd __rex_ws_bootstrap
    unfunction __rex_ws_bootstrap
    if (( ! ${+functions[__rex_ws_pane_start]} )); then
        print -ru2 -- 'Approve the workspaces.rex zsh hook in Plugins: Shell Hooks, and load clutch.rex in ~/.zshrc, then open a new pane.'
        sleep 10
        exit 1
    fi
    __rex_ws_pane_start
    if [[ -n ${__rex_ws_pane_startup+x} ]]; then
        local __rex_ws_startup=$__rex_ws_pane_startup
        unset __rex_ws_pane_startup
        eval "$__rex_ws_startup"
        __rex_ws_pane_started $?
    else
        __rex_ws_pane_started 0
    fi
}
if [[ -o interactive && -n ${REXWS_PANE-} ]]; then
    autoload -Uz add-zsh-hook
    add-zsh-hook precmd __rex_ws_bootstrap
fi
