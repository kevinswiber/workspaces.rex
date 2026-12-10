# workspaces.rex: workspace history, startup, and pane commands in bash panes.
# clutch.rex sources this into every interactive bash. Outside a Rex pane it
# returns at once, and each prompt checks one directory until a workspace
# session exists. Bash support is best-effort.
[[ $- == *i* && -n ${REX_BLOCK:-} ]] || return 0
declare -F __rex_ws_prompt >/dev/null && return 0

__rex_ws_state=${XDG_STATE_HOME:-$HOME/.local/state}/rex/workspaces

__rex_ws_cli() {
    local cli
    cli=$(type -P rex)
    if [[ -z $cli ]]; then
        cli='/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
        [[ -x $cli ]] || return 1
    fi
    command "$cli" --autostart=false "$@"
}

# Sets __rex_ws_session_key (ws_<session>) and __rex_ws_session_label for this
# pane, once per pane.
__rex_ws_session() {
    [[ ${__rex_ws_session_block-} == "$REX_BLOCK" ]] && return 0
    local key label
    {
        IFS= read -r key
        IFS= read -r label
    } < <(__rex_ws_cli --timeout 1s session inspect "$REX_BLOCK" --json 2>/dev/null \
        | command jq -r '(.session_id | select(test("^session:[A-Za-z0-9-]+$")) | sub("^session:"; "ws_") | gsub("-"; "_")), (.label // "")' 2>/dev/null)
    [[ -n $key ]] || return 1
    __rex_ws_session_key=$key
    __rex_ws_session_label=$label
    __rex_ws_session_block=$REX_BLOCK
}

# With a key, switches to that isolated history; an empty key keeps no history
# file. Without an argument, restores the history the shell had before.
__rex_ws_history_apply() {
    if (( $# )); then
        local key=$1 file=
        [[ -n $key ]] && file=$__rex_ws_state/history/$key.bash_history
        if [[ -n ${__rex_ws_history_active-} ]]; then
            [[ ${__rex_ws_history_key-} == "$key" ]] && return 0
            [[ -n ${HISTFILE-} ]] && history -a
        else
            __rex_ws_history_active=1
            __rex_ws_history_previous=${HISTFILE-}
            __rex_ws_history_previous_set=${HISTFILE+1}
            __rex_ws_history_timeformat=${HISTTIMEFORMAT-}
            __rex_ws_history_timeformat_set=${HISTTIMEFORMAT+1}
            __rex_ws_history_append=1
            shopt -q histappend || __rex_ws_history_append=
            # Keep the shared history file up to date before leaving it.
            [[ -n ${HISTFILE-} ]] && history -a
            # Times separate session commands from seeded ones in Save History,
            # and histappend keeps exiting panes from overwriting the others.
            [[ -n ${HISTTIMEFORMAT+1} ]] || HISTTIMEFORMAT=
            shopt -s histappend
        fi
        history -c
        if [[ -n $file ]]; then
            command mkdir -p -m 700 -- "$__rex_ws_state/history" 2>/dev/null
            command chmod 700 -- "$__rex_ws_state/history" 2>/dev/null
            HISTFILE=$file
            [[ -f $file ]] && history -r
        else
            HISTFILE=
        fi
        __rex_ws_history_key=$key
    elif [[ -n ${__rex_ws_history_active-} ]]; then
        [[ -n ${HISTFILE-} ]] && history -a
        history -c
        if [[ -n $__rex_ws_history_previous_set ]]; then
            HISTFILE=$__rex_ws_history_previous
            [[ -n $HISTFILE && -f $HISTFILE ]] && history -r
        else
            unset HISTFILE
        fi
        if [[ -n $__rex_ws_history_timeformat_set ]]; then
            HISTTIMEFORMAT=$__rex_ws_history_timeformat
        else
            unset HISTTIMEFORMAT
        fi
        [[ -n $__rex_ws_history_append ]] || shopt -u histappend
        unset __rex_ws_history_active __rex_ws_history_key __rex_ws_history_previous __rex_ws_history_previous_set \
            __rex_ws_history_timeformat __rex_ws_history_timeformat_set __rex_ws_history_append
    fi
}

# Prints the key and workspace name of the newest live workspace session.
__rex_ws_quick_join() {
    local live record key
    live=$(__rex_ws_cli --timeout 1s ls --json 2>/dev/null \
        | command jq -r '.sessions[].session_id | select(test("^session:[A-Za-z0-9-]+$")) | sub("^session:"; "ws_") | gsub("-"; "_")' 2>/dev/null)
    [[ -n $live ]] || return 1
    while IFS= read -r record; do
        key=${record##*/}
        key=${key%.json}
        [[ $'\n'$live$'\n' == *$'\n'$key$'\n'* ]] || continue
        printf '%s\n' "$key"
        command jq -r '.name // empty' "$record" 2>/dev/null
        return 0
    done < <(command ls -t -- "$__rex_ws_state"/ws_*.json 2>/dev/null)
    return 1
}

# Runs the workspace startup in a new pane when the workspace asks for it.
__rex_ws_new_pane_startup() {
    local cwd command handoff
    {
        IFS= read -r -d '' cwd
        IFS= read -r -d '' command
        IFS= read -r -d '' handoff
    } < <(command jq -j '.startup | objects | .cwd, "\u0000", .command, "\u0000", (.handoff | tostring), "\u0000"' "$1" 2>/dev/null)
    [[ -n $cwd && -n $command ]] || return 0
    builtin cd -- "$cwd" || return 0
    if [[ $handoff == true ]]; then
        exec "${BASH:-bash}" -c "$command"
    fi
    eval "$command"
    local code=$?
    (( code == 0 )) || printf 'Workspace startup exited with status %s.\n' "$code" >&2
}

# Applies the session's history, and in a new pane joins the quick terminal to
# a workspace or runs the workspace's startup.
__rex_ws_sync() {
    local new_pane=${1-}
    __rex_ws_session || return 0
    local key=$__rex_ws_session_key
    if [[ -n ${__rex_quick_ws_key-} ]]; then
        key=$__rex_quick_ws_key
    elif [[ -n $new_pane && $__rex_ws_session_label == quick-terminal ]]; then
        local joined_key joined_name
        {
            IFS= read -r joined_key
            IFS= read -r joined_name
        } < <(__rex_ws_quick_join)
        if [[ -n $joined_key ]]; then
            export __rex_quick_ws_key=$joined_key
            key=$joined_key
            [[ -n $joined_name ]] && printf 'Quick terminal joined the workspace %s.\n' "$joined_name"
        fi
    fi

    local marker=$__rex_ws_state/$key name= tail
    if [[ -f $marker ]]; then
        IFS= read -r name <"$marker"
        tail=${name#"${key}"_}
        if [[ $name == "${key}"_* && ${#tail} -eq 32 && $tail != *[^0-9a-f]* ]]; then
            __rex_ws_history_apply "$name"
        else
            # An invalid marker should never expose the user's ordinary history.
            __rex_ws_history_apply ''
            return 0
        fi
    else
        __rex_ws_history_apply
    fi

    [[ -n $new_pane && -f $marker.json ]] || return 0
    (__rex_ws_cli --timeout 2s do workspace_ensure_history_watcher -s "$REX_BLOCK" >/dev/null 2>&1 &)
    __rex_ws_new_pane_startup "$marker.json"
}

__rex_ws_report_pane_status() {
    local encoded
    encoded=$(printf '%s' "$2" | command base64)
    printf '\e]7501;id=rex-workspace/pane-commands:state=%s:app=rex-workspace:msg=%s\a' "$1" "$encoded"
}

__rex_ws_clear_pane_commands() {
    local i
    for (( i = 1; i <= ${REXWS_COMMANDS:-0}; i++ )); do unset "REXWS_COMMAND_$i"; done
    unset REXWS_COMMANDS REXWS_COMMANDS_BLOCK REXWS_HISTORY
}

# Runs the pane's commands once, printing each with a "+ " prefix and stopping
# at the first failure.
__rex_ws_run_pane_commands() {
    [[ -n ${REXWS_COMMANDS-} ]] || return 0
    local block=${REXWS_COMMANDS_BLOCK-} key=${REXWS_HISTORY-} i name
    local -a pane_commands=()
    for (( i = 1; i <= REXWS_COMMANDS; i++ )); do
        name=REXWS_COMMAND_$i
        pane_commands+=("${!name}")
    done
    __rex_ws_clear_pane_commands

    [[ $block == "$REX_BLOCK" ]] || return 0
    if [[ -n $key && ${__rex_ws_history_key-} != "$key" ]]; then
        echo 'Could not run pane commands: workspace history is inactive.' >&2
        return 1
    fi
    (( ${#pane_commands[@]} )) || return 1
    __rex_ws_report_pane_status working 'Running workspace pane commands'
    local pane_command code
    for pane_command in "${pane_commands[@]}"; do
        printf '+ %s\n' "${pane_command//$'\n'/$'\n'+ }"
        eval "$pane_command"
        code=$?
        if (( code )); then
            printf 'Pane command exited with status %s.\n' "$code" >&2
            if (( code == 130 )); then
                __rex_ws_report_pane_status clear ''
            else
                __rex_ws_report_pane_status error "Workspace pane command failed (exit $code)"
            fi
            return "$code"
        fi
    done
    __rex_ws_report_pane_status done 'Workspace pane commands finished'
}

# A workspace pane starts bash with REXWS_ variables and the rcfile in
# shell/bootstrap/bash, which calls this. It waits for a reload to finish,
# applies the pane's history, and hands off to the startup command or leaves it
# in __rex_ws_pane_startup.
__rex_ws_pane_start() {
    [[ -n ${REXWS_PANE-} ]] || return 0
    local key=${REXWS_HISTORY-} wait=${REXWS_WAIT-} startup=${REXWS_STARTUP-} handoff=${REXWS_HANDOFF-}
    local shell=${REXWS_SHELL:-${BASH:-bash}}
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
                echo 'Workspace reload did not finish.' >&2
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
    __rex_ws_pane_startup=$startup
}

__rex_ws_pane_started() {
    if (( $1 )); then
        printf 'Workspace startup exited with status %s.\n' "$1" >&2
        __rex_ws_clear_pane_commands
        return 0
    fi
    __rex_ws_run_pane_commands
}

__rex_ws_prompt() {
    local code=$? new_pane=
    if [[ ${__rex_ws_seen_block-} != "$REX_BLOCK" ]]; then
        # A nested shell inherits this block ID. A new Rex pane has a new ID.
        export __rex_ws_seen_block=$REX_BLOCK
        new_pane=1
    fi
    local -a enabled=("$__rex_ws_state"/ws_*)
    if [[ ! -e ${enabled[0]} ]]; then
        __rex_ws_history_apply
        return "$code"
    fi
    __rex_ws_sync "$new_pane"
    [[ ${REXWS_COMMANDS_BLOCK-} == "$REX_BLOCK" && -z ${REXWS_PANE-} ]] && __rex_ws_run_pane_commands
    # Write each command to the isolated history at once, as fish does, so
    # other panes and Save History see it.
    [[ -n ${__rex_ws_history_key-} ]] && history -a
    return "$code"
}

if [[ "$(declare -p PROMPT_COMMAND 2>/dev/null)" == "declare -a"* ]]; then
    PROMPT_COMMAND=(__rex_ws_prompt "${PROMPT_COMMAND[@]}")
else
    PROMPT_COMMAND="__rex_ws_prompt${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
fi
