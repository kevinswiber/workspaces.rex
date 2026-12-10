# workspaces.rex: workspace history, startup, and pane commands in zsh panes.
# clutch.rex sources this into every interactive zsh. Outside a Rex pane it
# returns at once, and each prompt checks one directory until a workspace
# session exists.
[[ -o interactive && -n ${REX_BLOCK:-} && -z ${ZSH_EXECUTION_STRING:-} ]] || return 0
(( ${+functions[__rex_ws_precmd]} )) && return 0

typeset -g __rex_ws_state=${XDG_STATE_HOME:-$HOME/.local/state}/rex/workspaces

__rex_ws_cli() {
    local cli=${commands[rex]:-}
    if [[ -z $cli ]]; then
        cli='/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
        [[ -x $cli ]] || return 1
    fi
    command "$cli" --autostart=false "$@"
}

# Sets __rex_ws_session_key (ws_<session>) for this pane, once per pane.
__rex_ws_session() {
    [[ ${__rex_ws_session_block-} == "$REX_BLOCK" ]] && return 0
    local key
    key=$(__rex_ws_cli --timeout 1s session inspect "$REX_BLOCK" --json 2>/dev/null \
        | command jq -r '.session_id | select(test("^session:[A-Za-z0-9-]+$")) | sub("^session:"; "ws_") | gsub("-"; "_")' 2>/dev/null)
    [[ -n $key ]] || return 1
    typeset -g __rex_ws_session_key=$key __rex_ws_session_block=$REX_BLOCK
}

# True when the isolated history in use belongs to a session that has closed:
# its marker and record are gone. Cleanup has deleted the history file, or
# will, so nothing may write it again.
__rex_ws_history_closed() {
    local key=${__rex_ws_history_key-}
    [[ -n ${__rex_ws_history_active-} && $key == ws_*_* ]] || return 1
    local session=${key%_*}
    [[ ! -e $__rex_ws_state/$session && ! -e $__rex_ws_state/$session.json ]]
}

# Popping or leaving a closed session's history must not write its file.
__rex_ws_history_drop_closed() {
    __rex_ws_history_closed && unset HISTFILE
    return 0
}

# With a key, switches to that isolated history; an empty key keeps no history
# file. Without an argument, restores the history the shell had before.
__rex_ws_history_apply() {
    if (( $# )); then
        local key=$1
        if [[ -n ${__rex_ws_history_active-} ]]; then
            [[ ${__rex_ws_history_key-} == "$key" ]] && return 0
            __rex_ws_history_drop_closed
            fc -P
        else
            typeset -g __rex_ws_history_active=1
            # Times separate session commands from seeded ones in Save History,
            # and writing each command as it runs lets other panes see it.
            typeset -ga __rex_ws_history_options=()
            [[ -o extendedhistory ]] || __rex_ws_history_options+=(extendedhistory)
            if [[ ! -o incappendhistory && ! -o incappendhistorytime && ! -o sharehistory ]]; then
                __rex_ws_history_options+=(incappendhistory)
            fi
            (( ${#__rex_ws_history_options} )) && setopt $__rex_ws_history_options
        fi
        local size=${HISTSIZE:-0} save=${SAVEHIST:-0}
        (( size > 0 )) || size=1000
        (( save > 0 )) || save=$size
        if [[ -n $key ]]; then
            command mkdir -p -m 700 -- "$__rex_ws_state/history" 2>/dev/null
            command chmod 700 -- "$__rex_ws_state/history" 2>/dev/null
            fc -p "$__rex_ws_state/history/$key.zsh_history" $size $save
        else
            fc -p
        fi
        typeset -g __rex_ws_history_key=$key
    elif [[ -n ${__rex_ws_history_active-} ]]; then
        __rex_ws_history_drop_closed
        fc -P
        (( ${#__rex_ws_history_options} )) && unsetopt $__rex_ws_history_options
        unset __rex_ws_history_active __rex_ws_history_key __rex_ws_history_options
    fi
}

# Prints the session key in this pane's join file, if it names a workspace session.
__rex_ws_join_target() {
    local file=$__rex_ws_state/joins/${REX_BLOCK//[^A-Za-z0-9_-]/_} key MATCH MBEGIN MEND
    [[ -f $file ]] || return 1
    IFS= read -r key <"$file" || [[ -n $key ]] || return 1
    [[ $key =~ '^ws_[0-9a-f]{8}_[0-9a-f]{4}_[0-9a-f]{4}_[0-9a-f]{4}_[0-9a-f]{12}$' ]] || return 1
    [[ -f $__rex_ws_state/$key.json ]] || return 1
    print -r -- "$key"
}

# Runs the workspace startup in a new pane when the workspace asks for it.
__rex_ws_new_pane_startup() {
    local -a startup
    startup=("${(@0)$(command jq -j '.startup | objects | .cwd, "\u0000", .command, "\u0000", (.handoff | tostring), "\u0000"' "$1" 2>/dev/null)}")
    (( ${#startup} >= 3 )) || return 0
    builtin cd -- "${startup[1]}" || return 0
    if [[ ${startup[3]} == true ]]; then
        exec "${commands[zsh]:-/bin/zsh}" -c "${startup[2]}"
    fi
    eval "${startup[2]}"
    local code=$?
    (( code == 0 )) || print -ru2 -- "Workspace startup exited with status $code."
}

# Applies the session's history, or the history of the workspace this pane
# joined, and runs the workspace's startup in a new or newly joined pane.
__rex_ws_sync() {
    local new_pane=${1-}
    __rex_ws_session || return 0
    local key=$__rex_ws_session_key joined
    joined=$(__rex_ws_join_target)
    if [[ -n $joined ]]; then
        key=$joined
    elif [[ -n ${__rex_ws_joined-} ]]; then
        unset __rex_ws_joined
        print -r -- 'Left the workspace.'
    fi

    local marker=$__rex_ws_state/$key name tail
    if [[ -f $marker ]]; then
        IFS= read -r name <"$marker"
        tail=${name#${key}_}
        if [[ $name == ${key}_* && ${#tail} -eq 32 && $tail != *[^0-9a-f]* ]]; then
            __rex_ws_history_apply "$name"
        else
            # An invalid marker should never expose the user's ordinary history.
            __rex_ws_history_apply ''
            return 0
        fi
    else
        __rex_ws_history_apply
    fi

    if [[ -n $joined ]]; then
        # The first prompt after a join runs the workspace's startup once. The
        # variable is exported so a startup that hands off to a new zsh keeps it.
        [[ ${__rex_ws_joined-} == "$REX_BLOCK:$key" ]] && return 0
        export __rex_ws_joined=$REX_BLOCK:$key
        print -r -- "Joined the workspace $(command jq -r '.name // empty' "$marker.json" 2>/dev/null)."
        __rex_ws_new_pane_startup "$marker.json"
        return 0
    fi
    [[ -n $new_pane && -f $marker.json ]] || return 0
    __rex_ws_cli --timeout 2s do workspace_ensure_history_watcher -s "$REX_BLOCK" >/dev/null 2>&1 &!
    __rex_ws_new_pane_startup "$marker.json"
}

__rex_ws_report_pane_status() {
    local encoded
    encoded=$(printf '%s' "$2" | command base64)
    printf '\e]7501;id=rex-workspace/pane-commands:state=%s:app=rex-workspace:msg=%s\a' "$1" "$encoded"
}

__rex_ws_clear_pane_commands() {
    local i
    for (( i = 1; i <= ${REXWS_COMMANDS:-0}; i++ )); do unset REXWS_COMMAND_$i; done
    unset REXWS_COMMANDS REXWS_COMMANDS_BLOCK REXWS_HISTORY
}

# Runs the pane's commands once, printing each with a "+ " prefix and stopping
# at the first failure.
__rex_ws_run_pane_commands() {
    [[ -n ${REXWS_COMMANDS-} ]] || return 0
    local block=${REXWS_COMMANDS_BLOCK-} key=${REXWS_HISTORY-} i name
    local -a pane_commands
    for (( i = 1; i <= REXWS_COMMANDS; i++ )); do
        name=REXWS_COMMAND_$i
        pane_commands+=("${(P)name}")
    done
    __rex_ws_clear_pane_commands

    [[ $block == "$REX_BLOCK" ]] || return 0
    if [[ -n $key && ${__rex_ws_history_key-} != "$key" ]]; then
        print -ru2 -- 'Could not run pane commands: workspace history is inactive.'
        return 1
    fi
    (( ${#pane_commands} )) || return 1
    __rex_ws_report_pane_status working 'Running workspace pane commands'
    local pane_command code
    for pane_command in "${pane_commands[@]}"; do
        print -r -- "+ ${pane_command//$'\n'/$'\n'+ }"
        eval "$pane_command"
        code=$?
        if (( code )); then
            print -ru2 -- "Pane command exited with status $code."
            if (( code == 130 )); then
                __rex_ws_report_pane_status clear ''
            else
                __rex_ws_report_pane_status error "Workspace pane command failed (exit $code)"
            fi
            return $code
        fi
    done
    __rex_ws_report_pane_status done 'Workspace pane commands finished'
}

# A workspace pane starts zsh with REXWS_ variables, and the bootstrap in
# shell/bootstrap/zsh calls this at the first prompt. It waits for a reload to
# finish, applies the pane's history, and hands off to the startup command or
# leaves it in __rex_ws_pane_startup.
__rex_ws_pane_start() {
    [[ -n ${REXWS_PANE-} ]] || return 0
    local key=${REXWS_HISTORY-} wait=${REXWS_WAIT-} startup=${REXWS_STARTUP-} handoff=${REXWS_HANDOFF-}
    local shell=${REXWS_SHELL:-${commands[zsh]:-/bin/zsh}}
    unset REXWS_PANE REXWS_WAIT REXWS_STARTUP REXWS_HANDOFF REXWS_SHELL
    export __rex_ws_seen_block=$REX_BLOCK
    if [[ -n ${REXWS_COMMANDS-} ]]; then
        export REXWS_COMMANDS_BLOCK=$REX_BLOCK
    else
        unset REXWS_HISTORY
    fi

    if [[ -n $wait && -n $key ]]; then
        # Replacement panes wait here until all of the new tabs exist.
        local attempts=0 active
        while true; do
            active=
            [[ -f $wait ]] && IFS= read -r active <"$wait"
            [[ $active == "$key" ]] && break
            if (( ++attempts >= 350 )); then
                print -ru2 -- 'Workspace reload did not finish.'
                exit 1
            fi
            command sleep 0.1
        done
    fi
    if [[ -n $key ]]; then
        __rex_ws_history_apply "$key"
        [[ ${__rex_ws_history_key-} == "$key" ]] || exit 1
    fi
    [[ $startup == *[^[:space:]]* ]] || return 0
    # The pane commands run in the interactive shell that the startup starts.
    [[ -n $handoff ]] && exec "$shell" -c "$startup"
    typeset -g __rex_ws_pane_startup=$startup
}

__rex_ws_pane_started() {
    if (( $1 )); then
        print -ru2 -- "Workspace startup exited with status $1."
        __rex_ws_clear_pane_commands
        return 0
    fi
    __rex_ws_run_pane_commands
}

__rex_ws_precmd() {
    local new_pane=
    if [[ ${__rex_ws_seen_block-} != "$REX_BLOCK" ]]; then
        # A nested shell inherits this block ID. A new Rex pane has a new ID.
        export __rex_ws_seen_block=$REX_BLOCK
        new_pane=1
    fi
    local -a enabled=("$__rex_ws_state"/ws_*(N))
    if (( ! ${#enabled} )); then
        unset __rex_ws_joined
        __rex_ws_history_apply
        return 0
    fi
    __rex_ws_sync $new_pane
    [[ ${REXWS_COMMANDS_BLOCK-} == "$REX_BLOCK" && -z ${REXWS_PANE-} ]] && __rex_ws_run_pane_commands
    return 0
}

# A command typed at a prompt shown before the session closed would reach the
# closed session's file: inc_append_history writes it as it runs, and exit
# saves the history. Either one creates the file even when the line is kept
# out, so drop the file name and keep the line in memory only.
__rex_ws_addhistory() {
    if __rex_ws_history_closed; then
        unset HISTFILE
        return 2
    fi
    return 0
}

autoload -Uz add-zsh-hook
add-zsh-hook precmd __rex_ws_precmd
add-zsh-hook zshaddhistory __rex_ws_addhistory
add-zsh-hook zshexit __rex_ws_history_drop_closed
