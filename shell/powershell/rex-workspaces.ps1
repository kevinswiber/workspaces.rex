# Dot-sourced through Clutch after the user's prompt and PSReadLine setup.
if (!$env:REX_BLOCK -or !$IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { return }
if (Get-Command Start-RexWorkspacePane -CommandType Function -ErrorAction SilentlyContinue) { return }

$global:RexWorkspace = @{
    State = Join-Path $env:LOCALAPPDATA 'rex/state/workspaces'
    Prompt = (Get-Item Function:prompt).ScriptBlock
    NewPane = $env:REX_BLOCK -ne $env:REXWS_SEEN_BLOCK -and !$env:REXWS_PANE
    Join = 'joins/' + ($env:REX_BLOCK -replace '[^a-zA-Z0-9_-]', '_')
}
$env:REXWS_SEEN_BLOCK = $env:REX_BLOCK

function global:Set-RexWorkspaceHistory([string]$Key) {
    $ws = $global:RexWorkspace
    if (!$Key -and !$ws.Original) { return }
    if ($Key -and $Key -eq $ws.History) { return }
    $ErrorActionPreference = 'Stop'
    if (!$ws.Original) {
        $options = Get-PSReadLineOption
        $ws.Original = @{
            Path = $options.HistorySavePath
            Style = $options.HistorySaveStyle
            Handler = $options.AddToHistoryHandler
        }
    }
    # Disable writes during a switch. Never put isolated commands into the
    # shared file, even when reading a marker or opening the new path fails.
    Set-PSReadLineOption -HistorySaveStyle SaveNothing
    $ws.History = $null
    [Microsoft.PowerShell.PSConsoleReadLine]::ClearHistory()
    $path = $ws.Original.Path
    $style = $ws.Original.Style
    if ($Key) {
        if ($Key -cnotmatch '^ws_[a-f0-9_]{36}_[a-f0-9]{32}$') { throw 'Invalid workspace history key' }
        $dir = Join-Path $ws.State 'history'
        [void][IO.Directory]::CreateDirectory($dir)
        $path = Join-Path $dir "$Key.powershell_history"
        if ($style -ne 'SaveNothing') { $style = 'SaveIncrementally' }
        # A joined session may have closed since the last prompt. Do not
        # recreate a deleted history file when the next line is accepted.
        Set-PSReadLineOption -AddToHistoryHandler {
            param($line)
            $workspace = $global:RexWorkspace
            if ($workspace.History) {
                $marker = Join-Path $workspace.State $workspace.History.Substring(0, 39)
                if (![IO.File]::Exists($marker) -or [IO.File]::ReadAllText($marker).Trim() -cne $workspace.History) {
                    return [Microsoft.PowerShell.AddToHistoryOption]::MemoryOnly
                }
            }
            if ($workspace.Original.Handler) { return $workspace.Original.Handler.Invoke($line) }
            return [Microsoft.PowerShell.PSConsoleReadLine]::GetDefaultAddToHistoryOption($line)
        }
    } else {
        Set-PSReadLineOption -AddToHistoryHandler $ws.Original.Handler
    }
    Set-PSReadLineOption -HistorySavePath $path
    Set-PSReadLineOption -HistorySaveStyle $style
    $ws.History = $Key
    if (!$Key) { $ws.Original = $null }
}

function global:Sync-RexWorkspace {
    $ws = $global:RexWorkspace
    if (!$ws.Session) {
        if (![IO.Directory]::Exists($ws.State)) { return }
        $session = rex --autostart=false --timeout 2s session inspect $env:REX_BLOCK --json 2>$null | ConvertFrom-Json
        if ($session.session_id -cnotmatch '^session:([0-9a-f-]{36})$') { return }
        $ws.Session = 'ws_' + $Matches[1].Replace('-', '_')
    }
    $key = $ws.Session
    $joined = $null
    $joinFile = Join-Path $ws.State $ws.Join
    if ([IO.File]::Exists($joinFile)) {
        $target = [IO.File]::ReadAllText($joinFile).Trim()
        if ($target -cmatch '^ws_[a-f0-9_]{36}$' -and [IO.File]::Exists((Join-Path $ws.State "$target.json"))) {
            $joined = $key = $target
        }
    }
    $marker = Join-Path $ws.State $key
    $historyKey = $null
    if ([IO.File]::Exists($marker)) {
        $historyKey = [IO.File]::ReadAllText($marker).Trim()
        if ($historyKey -cnotmatch "^${key}_[a-f0-9]{32}$") { $historyKey = 'invalid' }
    }
    Set-RexWorkspaceHistory $historyKey
    $start = ($joined -and $joined -ne $ws.Joined) -or $ws.NewPane
    $ws.Joined = $joined
    $ws.NewPane = $false
    if (!$start -or ![IO.File]::Exists("$marker.json")) { return }
    $record = [IO.File]::ReadAllText("$marker.json") | ConvertFrom-Json
    if ($record.shell -ne 'powershell') { return }
    if ($joined) { Write-Host "Joined the workspace $($record.name)." }
    if (!$joined) {
        rex --autostart=false --timeout 5s do workspace_ensure_history_watcher -s $env:REX_BLOCK 2>$null | Out-Null
    }
    if ($record.startup.command) {
        Set-Location -LiteralPath $record.startup.cwd -ErrorAction Stop
        . ([scriptblock]::Create($record.startup.command))
        $success = $?
        if ($record.startup.handoff) { exit [int](!$success) }
    }
}

function global:Write-RexWorkspaceStatus($State, $Message) {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Message))
    [Console]::Write(([char]27).ToString() + "]7501;id=rex-workspace/pane-commands:state=${State}:app=rex-workspace:msg=$encoded" + [char]7)
}

# The bootstrap dot-sources this function in the interactive scope.
function global:Start-RexWorkspacePane {
    if (!$env:REXWS_PANE) { return }
    $rexPane = @{
        Key = $env:REXWS_HISTORY
        Wait = $env:REXWS_WAIT
        Startup = $env:REXWS_STARTUP
        Handoff = $env:REXWS_HANDOFF
        Commands = @(for ($i = 1; $i -le [int]$env:REXWS_COMMANDS; $i++) {
            [Environment]::GetEnvironmentVariable("REXWS_COMMAND_$i")
        })
    }
    foreach ($variable in 'PANE','HISTORY','WAIT','STARTUP','HANDOFF','SHELL','COMMANDS') {
        [Environment]::SetEnvironmentVariable("REXWS_$variable", $null)
    }
    for ($i = 1; $i -le $rexPane.Commands.Count; $i++) {
        [Environment]::SetEnvironmentVariable("REXWS_COMMAND_$i", $null)
    }
    try {
        if ($rexPane.Wait -and $rexPane.Key) {
            for ($i = 0; $i -lt 350; $i++) {
                if ([IO.File]::Exists($rexPane.Wait) -and [IO.File]::ReadAllText($rexPane.Wait).Trim() -ceq $rexPane.Key) { break }
                Start-Sleep -Milliseconds 100
            }
            if ($i -eq 350) { throw 'Workspace reload did not finish.' }
        }
        Set-RexWorkspaceHistory $rexPane.Key
    } catch {
        Write-Error $_
        exit 1
    }
    try {
        if ($rexPane.Startup) {
            . ([scriptblock]::Create($rexPane.Startup))
            if (!$?) { throw 'Workspace startup failed.' }
            if ($rexPane.Handoff) { exit 0 }
        }
        if ($rexPane.Commands.Count) {
            Write-RexWorkspaceStatus working 'Running workspace pane commands'
            foreach ($rexCommand in $rexPane.Commands) {
                Write-Host "+ $rexCommand"
                . ([scriptblock]::Create($rexCommand))
                if (!$?) { throw 'Workspace pane command failed.' }
            }
            Write-RexWorkspaceStatus done 'Workspace pane commands finished'
        }
    } catch {
        Write-RexWorkspaceStatus error $_.Exception.Message
        Write-Error $_
        if ($rexPane.Handoff) { exit 1 }
    }
}

function global:prompt {
    $previousExit = $global:LASTEXITCODE
    try { Sync-RexWorkspace } catch { Write-Warning $_ }
    $global:LASTEXITCODE = $previousExit
    & $global:RexWorkspace.Prompt
}
