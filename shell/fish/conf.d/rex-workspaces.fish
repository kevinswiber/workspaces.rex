status is-interactive; or return

function __rex_fish_history_cli
    set -l rex_cli (command -s rex)
    if test -z "$rex_cli"
        set rex_cli '/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
        test -x "$rex_cli"; or return 1
    end

    command "$rex_cli" --autostart=false $argv
end

function __rex_fish_history_key
    # Fish history names must be valid variable names.
    command jq -er '.session_id | select(test("^session:[A-Za-z0-9-]+$")) | sub("^session:"; "rex_") | gsub("-"; "_")'
end

function __rex_fish_history_state_dir
    if set -q XDG_STATE_HOME[1]; and test -n "$XDG_STATE_HOME"
        printf '%s\n' "$XDG_STATE_HOME/fish/rex-history"
    else
        printf '%s\n' "$HOME/.local/state/fish/rex-history"
    end
end

function __rex_fish_history_apply
    set -q fish_private_mode; and return
    set -l history_key "$argv[1]"

    if set -q argv[1]
        if not set -q __rex_fish_history_active
            if set -qg fish_history
                set -g __rex_fish_history_previous $fish_history
            end
            set -g __rex_fish_history_active 1
        end
        if test "$fish_history" != "$history_key"
            set -g fish_history "$history_key"
            if string match -q 'ws_*' -- "$history_key"
                # Pick up seeds saved by the launcher even in the same second.
                builtin history merge
            end
        end
    else if set -q __rex_fish_history_active
        if set -q __rex_fish_history_previous
            set -g fish_history $__rex_fish_history_previous
        else
            set -eg fish_history
        end
        set -e __rex_fish_history_previous __rex_fish_history_active
    end
end

function __rex_quick_terminal_workspace --argument-names state_dir
    # Prints the rex_ session key and workspace name of the newest live workspace session.
    set -l live (__rex_fish_history_cli --timeout 1s ls --json 2>/dev/null | command jq -r '.sessions[].session_id | select(test("^session:[A-Za-z0-9-]+$")) | sub("^session:"; "ws_") | gsub("-"; "_")' 2>/dev/null)
    set -q live[1]; or return 1
    for record in (command ls -t -- "$state_dir"/ws_*.json 2>/dev/null)
        set -l key (path change-extension '' -- (path basename -- "$record"))
        contains -- "$key" $live; or continue
        string replace -r '^ws_' 'rex_' -- "$key"
        command jq -r '.name // empty' "$record" 2>/dev/null
        return 0
    end
    return 1
end

function __rex_ws_new_pane_startup --argument-names record
    # Runs the workspace startup in a new pane when the workspace asks for it.
    set -l startup (command jq -j '.startup | objects | .cwd, "\u0000", .command, "\u0000", (.handoff | tostring), "\u0000"' "$record" 2>/dev/null | string split0)
    set -q startup[3]; or return
    set -l previous_cwd "$PWD"
    builtin cd -- "$startup[1]"; or return
    if test "$startup[3]" = true
        if test "$REX_FISH_RESTORED_BLOCK" = "$REX_BLOCK"
            set -gx __rex_ws_handoff_cwd "$previous_cwd"
            set -gx __rex_ws_handoff_block "$REX_BLOCK"
        end
        set -l fish_path (status fish-path)
        exec "$fish_path" -c "$startup[2]"
    end
    eval "$startup[2]"
    or printf 'Workspace startup exited with status %s.\n' $status >&2
    if test "$REX_FISH_RESTORED_BLOCK" = "$REX_BLOCK"
        builtin cd -- "$previous_cwd"
    end
end

function __rex_fish_history_sync
    set -q REX_BLOCK[1]; or return
    set -q fish_private_mode; and return

    set -l state_dir (__rex_fish_history_state_dir)
    set -l enabled "$state_dir"/rex_* "$state_dir"/ws_*
    if not set -q enabled[1]
        set -eg __rex_ws_record
        __rex_fish_history_apply
        return
    end

    set -l session (__rex_fish_history_cli --timeout 1s session inspect "$REX_BLOCK" --json 2>/dev/null | string collect)
    set -l history_key (printf '%s' "$session" | __rex_fish_history_key 2>/dev/null)
    if test -z "$history_key"
        # Keep the current history if Rex is temporarily unavailable.
        return
    end

    # The quick terminal is a session of its own. A new one joins the newest
    # running workspace: its history, and its startup in the workspace directory.
    if set -q __rex_quick_ws_key[1]
        set history_key $__rex_quick_ws_key
    else if contains -- --new-pane $argv
        and test (printf '%s' "$session" | command jq -r '.label // empty' 2>/dev/null) = quick-terminal
        set -l joined (__rex_quick_terminal_workspace "$state_dir")
        if set -q joined[1]
            set -gx __rex_quick_ws_key $joined[1]
            set history_key $joined[1]
            test -n "$joined[2]"; and printf 'Quick terminal joined the workspace %s.\n' "$joined[2]"
        end
    end

    set -l ws_key (string replace -r '^rex_' 'ws_' -- "$history_key")
    set -l marker "$state_dir/$ws_key"
    set -l record "$marker.json"

    # A workspace session has a record. Its marker exists only while history is isolated.
    if test -f "$marker"
        read -l name <"$marker"
        if string match -qr "^"$ws_key"_[0-9a-f]{32}\$" -- "$name"
            __rex_fish_history_apply "$name"
        else
            # An invalid marker should never expose the user's ordinary history.
            __rex_fish_history_apply ''
            return
        end
    else if test -f "$state_dir/$history_key"
        __rex_fish_history_apply "$history_key"
    else
        __rex_fish_history_apply
    end

    if not test -f "$record"
        set -eg __rex_ws_record
        return
    end
    set -g __rex_ws_record "$record"
    if contains -- --new-pane $argv
        if test "$REX_FISH_RESTORED_BLOCK" = "$REX_BLOCK"
            __rex_fish_history_cli --timeout 2s do ensure_history_watcher -s "$REX_BLOCK" >/dev/null 2>&1 &
            disown 2>/dev/null
        end
        __rex_ws_new_pane_startup "$record"
    end
end

function __rex_ws_report_pane_status --argument-names state message
    set -l encoded (printf '%s' "$message" | command base64)
    printf '\e]7501;id=rex-workspace/pane-commands:state=%s:app=rex-workspace:msg=%s\a' "$state" "$encoded"
end

function __rex_ws_run_pane_commands
    set -q __rex_ws_poststart_commands; or return
    set -l block "$__rex_ws_poststart_block"
    set -l history_key "$__rex_ws_poststart_history"
    set -l payload "$__rex_ws_poststart_commands"
    set -eg __rex_ws_poststart_block __rex_ws_poststart_history __rex_ws_poststart_commands __rex_ws_poststart_initialized

    test "$block" = "$REX_BLOCK"; or return
    if test -n "$history_key"; and test "$history_key" != "$fish_history"
        echo 'Could not run pane commands: workspace history is inactive.' >&2
        return 1
    end
    set -l commands (printf '%s' "$payload" | command jq -j '.[] | ., "\u0000"' | string split0)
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

if set -q REX_BLOCK[1]; and string match -qr '^block:[0-9a-f-]{36}$' -- "$REX_BLOCK"
    function __rex_ws_register_service_receiver
        set -q __rex_ws_service_request; and return
        set -q __rex_ws_record; or return
        set -l requests (__rex_fish_history_state_dir)/service-requests
        set -l path "$requests/$REX_BLOCK.$fish_pid"
        set -l started_at (/bin/ps -o lstart= -p "$fish_pid" | string trim)
        test -n "$started_at"; or return
        command mkdir -p -m 700 -- "$requests" 2>/dev/null
        and printf '%s\n' "$started_at" >"$path.ready"
        and set -g __rex_ws_service_request "$path"
    end

    function __rex_ws_receive_service --on-signal USR2
        set -q __rex_ws_service_request; or return
        set -l path "$__rex_ws_service_request.json"
        test -f "$path"; or return
        commandline --current-buffer >/dev/null 2>&1; or return
        set -l buffer (commandline --current-buffer | string collect)
        if test -n "$buffer"; or commandline --search-mode; or commandline --paging-mode
            command rm -f -- "$path"
            __rex_ws_report_pane_status error 'Resume skipped: clear the prompt and try again'
            return
        end
        # Let the reader run the service so it is a foreground job and Ctrl+C works.
        # The leading space keeps this internal command out of fish history.
        commandline --replace ' __rex_ws_execute_service'
        commandline --function execute
    end

    function __rex_ws_execute_service
        set -q __rex_ws_service_request; or return 1
        set -l path "$__rex_ws_service_request.json"
        test -f "$path"; or return 1
        set -l request (string collect <"$path")
        command rm -f -- "$path"
        set -l args (printf '%s' "$request" | command jq -j '.expires, "\u0000", (.history // ""), "\u0000", .cwd, "\u0000", ([.command] | tojson), "\u0000"' | string split0)
        set -q args[4]; or return 1
        test "$args[1]" -ge (command date +%s); or return 1
        __rex_fish_history_sync
        if test -n "$args[2]"; and test "$fish_history" != "$args[2]"
            __rex_ws_service_error 'Resume skipped: workspace history is inactive'
            return 1
        end
        set -l environment (printf '%s' "$request" | command jq -j '.environment | to_entries[] | .key, "\u0000", .value, "\u0000"' | string split0)
        for index in (seq 1 2 (count $environment))
            set -l name "$environment[$index]"
            set -l value_index (math $index + 1)
            set -l expected "$environment[$value_index]"
            if string match -q '~/*' -- "$expected"
                set expected "$HOME"(string sub -s 2 -- "$expected")
            end
            set -l actual $$name
            if test (count $actual) -ne 1; or test "$actual" != "$expected"
                __rex_ws_service_error "Resume skipped: $name does not match this workspace"
                return 1
            end
        end
        set -l previous_cwd "$PWD"
        if not builtin cd -- "$args[3]"
            __rex_ws_service_error 'Resume skipped: workspace directory is unavailable'
            return 1
        end
        set -g __rex_ws_poststart_block "$REX_BLOCK"
        set -g __rex_ws_poststart_history "$args[2]"
        set -g __rex_ws_poststart_commands "$args[4]"
        __rex_ws_run_pane_commands
        set -l exit_code $status
        builtin cd -- "$previous_cwd"
        return "$exit_code"
    end

    function __rex_ws_service_error --argument-names message
        printf '%s\n' "$message" >&2
        __rex_ws_report_pane_status error "$message"
    end

    function __rex_ws_remove_service_request --on-event fish_exit
        set -q __rex_ws_service_request; or return
        command rm -f -- "$__rex_ws_service_request.ready" "$__rex_ws_service_request.json"
    end
end

function __rex_fish_history_on_prompt --on-event fish_prompt
    set -q REX_BLOCK[1]; or return
    if test "$__rex_ws_handoff_block" = "$REX_BLOCK"
        set -l restored_cwd "$__rex_ws_handoff_cwd"
        set -eg __rex_ws_handoff_block __rex_ws_handoff_cwd
        builtin cd -- "$restored_cwd"
    end
    if test "$__rex_ws_seen_block" != "$REX_BLOCK"
        # A nested shell inherits this block ID. A new Rex pane has a new ID.
        set -gx __rex_ws_seen_block "$REX_BLOCK"
        __rex_fish_history_sync --new-pane
    else
        __rex_fish_history_sync
    end
    functions -q __rex_ws_register_service_receiver; and __rex_ws_register_service_receiver
end

# A startup command such as ./local hands off to a new fish shell. Give that
# shell an init command so the pane command's exit code reaches its first prompt.
if set -q __rex_ws_poststart_commands; and test "$__rex_ws_poststart_block" = "$REX_BLOCK"
    and not set -q __rex_ws_poststart_initialized
    set -gx __rex_ws_poststart_initialized 1
    set -l fish_path (status fish-path)
    set -l fish_options
    if status is-login
        set fish_options --login
    end
    exec "$fish_path" $fish_options --init-command '__rex_fish_history_sync; __rex_ws_run_pane_commands'
end
