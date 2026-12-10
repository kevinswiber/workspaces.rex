status is-interactive; or return

function __rex_ws_cli
    set -l rex_cli (command -s rex)
    if test -z "$rex_cli"
        set rex_cli '/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
        test -x "$rex_cli"; or return 1
    end

    command "$rex_cli" --autostart=false $argv
end

function __rex_ws_session_key
    # Fish history names must be valid variable names.
    command jq -er '.session_id | select(test("^session:[A-Za-z0-9-]+$")) | sub("^session:"; "ws_") | gsub("-"; "_")'
end

function __rex_ws_state_dir
    if set -q XDG_STATE_HOME[1]; and test -n "$XDG_STATE_HOME"
        printf '%s\n' "$XDG_STATE_HOME/rex/workspaces"
    else
        printf '%s\n' "$HOME/.local/state/rex/workspaces"
    end
end

# True when the isolated history in use belongs to a session that has closed:
# its marker and record are gone. Cleanup has deleted the history file, or
# will, so nothing may write it again.
function __rex_ws_history_closed
    set -q __rex_ws_history_active; or return 1
    string match -qr '^ws_[0-9a-f_]{36}_[0-9a-f]{32}$' -- "$fish_history"; or return 1
    set -l session (string replace -r '_[0-9a-f]{32}$' '' -- "$fish_history")
    set -l state_dir (__rex_ws_state_dir)
    not test -e "$state_dir/$session"; and not test -e "$state_dir/$session.json"
end

# fish writes each command to history before running it, so a command typed at
# a prompt shown before the session closed would recreate the closed session's
# file. fish 4 asks fish_should_add_to_history first. This wraps any existing
# definition, and otherwise keeps fish's rule of skipping commands that start
# with a space.
function __rex_ws_history_filter
    set -q __rex_ws_history_filtered; and return
    set -g __rex_ws_history_filtered 1
    if functions -q fish_should_add_to_history
        functions -c fish_should_add_to_history __rex_ws_should_add_to_history
    end
    function fish_should_add_to_history
        if __rex_ws_history_closed
            # fish saves the history on exit even with nothing new, which
            # would create the file again. An empty name keeps it in memory.
            set -g fish_history ''
            return 1
        end
        if functions -q __rex_ws_should_add_to_history
            __rex_ws_should_add_to_history $argv
            return
        end
        string match -q ' *' -- "$argv[1]"; and return 1
        return 0
    end
end

function __rex_ws_history_apply
    set -q fish_private_mode; and return
    set -l history_key "$argv[1]"

    if set -q argv[1]
        if not set -q __rex_ws_history_active
            if set -qg fish_history
                set -g __rex_ws_history_previous $fish_history
            end
            set -g __rex_ws_history_active 1
            __rex_ws_history_filter
        end
        if test "$fish_history" != "$history_key"
            set -g fish_history "$history_key"
            if string match -q 'ws_*' -- "$history_key"
                # Pick up seeds saved by the launcher even in the same second.
                builtin history merge
            end
        end
    else if set -q __rex_ws_history_active
        if set -q __rex_ws_history_previous
            set -g fish_history $__rex_ws_history_previous
        else
            set -eg fish_history
        end
        set -e __rex_ws_history_previous __rex_ws_history_active
    end
end

function __rex_ws_join_target --argument-names state_dir
    # Prints the session key in this pane's join file, if it names a workspace session.
    set -l file "$state_dir/joins/"(string replace -ar '[^A-Za-z0-9_-]' _ -- "$REX_BLOCK")
    test -f "$file"; or return 1
    read -l key <"$file"; or return 1
    string match -qr '^ws_[0-9a-f]{8}_[0-9a-f]{4}_[0-9a-f]{4}_[0-9a-f]{4}_[0-9a-f]{12}$' -- "$key"; or return 1
    test -f "$state_dir/$key.json"; or return 1
    printf '%s\n' "$key"
end

function __rex_ws_new_pane_startup --argument-names record joined
    # Runs the workspace startup in a new pane when the workspace asks for it.
    # A restored pane returns to its directory afterwards, unless it just joined.
    set -l restored
    if test -z "$joined"; and test "$REX_FISH_RESTORED_BLOCK" = "$REX_BLOCK"
        set restored 1
    end
    set -l startup (command jq -j '.startup | objects | .cwd, "\u0000", .command, "\u0000", (.handoff | tostring), "\u0000"' "$record" 2>/dev/null | string split0)
    set -q startup[3]; or return
    set -l previous_cwd "$PWD"
    builtin cd -- "$startup[1]"; or return
    if test "$startup[3]" = true
        if set -q restored[1]
            set -gx __rex_ws_handoff_cwd "$previous_cwd"
            set -gx __rex_ws_handoff_block "$REX_BLOCK"
        end
        set -l fish_path (status fish-path)
        exec "$fish_path" -c "$startup[2]"
    end
    eval "$startup[2]"
    or printf 'Workspace startup exited with status %s.\n' $status >&2
    if set -q restored[1]
        builtin cd -- "$previous_cwd"
    end
end

function __rex_ws_sync
    set -q REX_BLOCK[1]; or return
    set -q fish_private_mode; and return

    set -l state_dir (__rex_ws_state_dir)
    set -l enabled "$state_dir"/ws_*
    if not set -q enabled[1]
        set -e __rex_ws_joined
        set -eg __rex_ws_record
        __rex_ws_history_apply
        return
    end

    set -l session (__rex_ws_cli --timeout 1s session inspect "$REX_BLOCK" --json 2>/dev/null | string collect)
    set -l history_key (printf '%s' "$session" | __rex_ws_session_key 2>/dev/null)
    if test -z "$history_key"
        # Keep the current history if Rex is temporarily unavailable.
        return
    end

    # Join Workspace leaves a join file for this pane that names another
    # workspace session. Its history and record replace the pane's own.
    set -l joined (__rex_ws_join_target "$state_dir")
    if set -q joined[1]
        set history_key $joined[1]
    else if set -q __rex_ws_joined
        set -e __rex_ws_joined
        echo 'Left the workspace.'
    end

    set -l ws_key "$history_key"
    set -l marker "$state_dir/$ws_key"
    set -l record "$marker.json"

    # A workspace session has a record. Its marker exists only while history is isolated.
    if test -f "$marker"
        read -l name <"$marker"
        if string match -qr "^"$ws_key"_[0-9a-f]{32}\$" -- "$name"
            __rex_ws_history_apply "$name"
        else
            # An invalid marker should never expose the user's ordinary history.
            __rex_ws_history_apply ''
            return
        end
    else
        __rex_ws_history_apply
    end

    if not test -f "$record"
        set -eg __rex_ws_record
        return
    end
    set -g __rex_ws_record "$record"
    if set -q joined[1]
        # The first prompt after a join runs the workspace's startup once. The
        # variable is exported so a startup that hands off to a new fish keeps it.
        test "$__rex_ws_joined" = "$REX_BLOCK:$ws_key"; and return
        set -gx __rex_ws_joined "$REX_BLOCK:$ws_key"
        printf 'Joined the workspace %s.\n' (command jq -r '.name // empty' "$record" 2>/dev/null)
        __rex_ws_new_pane_startup "$record" joined
        return
    end
    if contains -- --new-pane $argv
        if test "$REX_FISH_RESTORED_BLOCK" = "$REX_BLOCK"
            __rex_ws_cli --timeout 2s do workspace_ensure_history_watcher -s "$REX_BLOCK" >/dev/null 2>&1 &
            disown 2>/dev/null
        end
        __rex_ws_new_pane_startup "$record"
    end
end

function __rex_ws_report_pane_status --argument-names state message
    set -l encoded (printf '%s' "$message" | command base64)
    printf '\e]7501;id=rex-workspace/pane-commands:state=%s:app=rex-workspace:msg=%s\a' "$state" "$encoded"
end

function __rex_ws_clear_pane_commands
    if set -q REXWS_COMMANDS
        for index in (seq 1 $REXWS_COMMANDS)
            set -e REXWS_COMMAND_$index
        end
    end
    set -e REXWS_COMMANDS REXWS_COMMANDS_BLOCK REXWS_HISTORY __rex_ws_poststart_initialized
end

function __rex_ws_run_pane_commands
    set -q REXWS_COMMANDS; or return
    set -l block "$REXWS_COMMANDS_BLOCK"
    set -l history_key "$REXWS_HISTORY"
    set -l commands
    for index in (seq 1 $REXWS_COMMANDS)
        set -l name REXWS_COMMAND_$index
        set -a commands "$$name"
    end
    __rex_ws_clear_pane_commands

    test "$block" = "$REX_BLOCK"; or return
    if test -n "$history_key"; and test "$history_key" != "$fish_history"
        echo 'Could not run pane commands: workspace history is inactive.' >&2
        return 1
    end
    set -q commands[1]; or return 1
    __rex_ws_report_pane_status working 'Running workspace pane commands'
    for command in $commands
        string replace -ar '(?m)^' '+ ' -- "$command"
        eval "$command"
        or begin
            set -l exit_code $status
            printf 'Pane command exited with status %s.\n' "$exit_code" >&2
            if test "$exit_code" -eq 130
                __rex_ws_report_pane_status clear ''
            else
                __rex_ws_report_pane_status error "Workspace pane command failed (exit $exit_code)"
            end
            return "$exit_code"
        end
    end
    __rex_ws_report_pane_status done 'Workspace pane commands finished'
    return 0
end

# A workspace pane starts fish with REXWS_ variables, and an init command that
# calls this. It waits for a reload to finish, applies the pane's history, and
# hands off to the startup command or leaves it in __rex_ws_pane_startup.
function __rex_ws_pane_start
    set -q REXWS_PANE; or return 0
    set -l history_key "$REXWS_HISTORY"
    set -l wait "$REXWS_WAIT"
    set -l startup "$REXWS_STARTUP"
    set -l handoff "$REXWS_HANDOFF"
    set -e REXWS_PANE REXWS_WAIT REXWS_STARTUP REXWS_HANDOFF REXWS_SHELL REXWS_ZDOTDIR
    set -gx __rex_ws_seen_block "$REX_BLOCK"
    if set -q REXWS_COMMANDS
        set -gx REXWS_COMMANDS_BLOCK "$REX_BLOCK"
    else
        set -e REXWS_HISTORY
    end

    if test -n "$wait"; and test -n "$history_key"
        # Replacement panes wait here until all of the new tabs exist.
        set -l attempts 0
        while true
            if test -f "$wait"; and read -l active <"$wait"; and test "$active" = "$history_key"
                break
            end
            set attempts (math $attempts + 1)
            if test "$attempts" -ge 350
                echo "Workspace reload did not finish." >&2
                exit 1
            end
            command sleep 0.1
        end
    end
    if test -n "$history_key"
        __rex_ws_history_apply "$history_key"
        test "$fish_history" = "$history_key"; or exit 1
    end
    string match -qr '\S' -- "$startup"; or return 0
    if test -n "$handoff"
        # The pane commands run in the interactive fish that the startup starts.
        set -l fish_path (status fish-path)
        exec "$fish_path" -c "$startup"
    end
    set -g __rex_ws_pane_startup "$startup"
end

function __rex_ws_pane_started --argument-names startup_status
    if test "$startup_status" -ne 0
        printf 'Workspace startup exited with status %s.\n' "$startup_status" >&2
        __rex_ws_clear_pane_commands
        return
    end
    __rex_ws_run_pane_commands
end

function __rex_ws_on_prompt --on-event fish_prompt
    set -q REX_BLOCK[1]; or return
    if test "$__rex_ws_handoff_block" = "$REX_BLOCK"
        set -l restored_cwd "$__rex_ws_handoff_cwd"
        set -eg __rex_ws_handoff_block __rex_ws_handoff_cwd
        builtin cd -- "$restored_cwd"
    end
    if test "$__rex_ws_seen_block" != "$REX_BLOCK"
        # A nested shell inherits this block ID. A new Rex pane has a new ID.
        set -gx __rex_ws_seen_block "$REX_BLOCK"
        __rex_ws_sync --new-pane
    else
        __rex_ws_sync
    end
end

# A startup command such as ./local hands off to a new fish shell. Give that
# shell an init command so the pane command's exit code reaches its first prompt.
if set -q REXWS_COMMANDS; and test "$REXWS_COMMANDS_BLOCK" = "$REX_BLOCK"
    and not set -q REXWS_PANE; and not set -q __rex_ws_poststart_initialized
    set -gx __rex_ws_poststart_initialized 1
    set -l fish_path (status fish-path)
    set -l fish_options
    if status is-login
        set fish_options --login
    end
    exec "$fish_path" $fish_options --init-command '__rex_ws_sync; __rex_ws_run_pane_commands'
end
