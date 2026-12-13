# Dot-sourced through Clutch after the user's prompt and PSReadLine setup.
if (!$env:REX_BLOCK -or !$IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { return }
# A profile reload can replace the prompt after the hook has been installed.
if (Get-Variable RexWorkspace -Scope Global -ErrorAction Ignore) {
    if ((Get-Item Function:prompt).ScriptBlock -ne $global:RexWorkspace.Wrapper) {
        $global:RexWorkspace.Prompt = (Get-Item Function:prompt).ScriptBlock
        Set-Item Function:global:prompt $global:RexWorkspace.Wrapper
    }
    return
}

$global:RexWorkspace = @{
    State = Join-Path $env:LOCALAPPDATA 'rex/state/workspaces'
    Prompt = (Get-Item Function:prompt).ScriptBlock
    NewPane = $env:REX_BLOCK -ne $env:REXWS_SEEN_BLOCK -and !$env:REXWS_PANE
    Join = 'joins/' + ($env:REX_BLOCK -replace '[^a-zA-Z0-9_-]', '_')
}
$env:REXWS_SEEN_BLOCK = $env:REX_BLOCK

# Markers are replaced atomically. Readers must let another pane rename or
# delete the old file while its handle is still open.
function global:Read-RexWorkspaceFile([string]$Path) {
    if (![IO.File]::Exists($Path)) { return $null }
    try {
        $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite, Delete')
    } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
        return $null
    }
    try {
        $reader = [IO.StreamReader]::new($stream)
        try { $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $stream.Dispose() }
}

# PSReadLine has no public file reload API. The incremental reader marks
# imported lines as other-session commands, which Up skips.
function global:Invoke-RexHistoryMethod([string]$Name) {
    $type = [Microsoft.PowerShell.PSConsoleReadLine]
    $field = $type.GetField('_singleton', 'NonPublic,Static')
    $method = $type.GetMethod($Name, 'NonPublic,Instance', $null, [type[]]@(), $null)
    if (!$field -or !$method) { return $false }
    $method.Invoke($field.GetValue($null), $null)
    return $true
}

function global:Restore-RexWorkspaceHistory($Path) {
    if (![IO.File]::Exists($Path)) { return }
    try {
        if (Invoke-RexHistoryMethod ReadHistoryFile) { return }
    } catch { Write-Verbose $_ }
    # Older PSReadLine versions may lack that method. Replay into memory
    # only, so switching does not append the whole file a second time.
    $handler = (Get-PSReadLineOption).AddToHistoryHandler
    try {
        Set-PSReadLineOption -AddToHistoryHandler { [Microsoft.PowerShell.AddToHistoryOption]::MemoryOnly }
        $pending = ''
        foreach ($line in [IO.File]::ReadLines($Path)) {
            if ($line.EndsWith([char]96)) {
                $pending += $line.Substring(0, $line.Length - 1) + [char]10
            } else {
                [Microsoft.PowerShell.PSConsoleReadLine]::AddToHistory($pending + $line)
                $pending = ''
            }
        }
    } finally { Set-PSReadLineOption -AddToHistoryHandler $handler }
}

function global:Set-RexWorkspaceHistory([string]$Key) {
    $ws = $global:RexWorkspace
    if (!$Key -and !$ws.Original) { return }
    if ($Key -and $Key -eq $ws.History) { return }
    $ErrorActionPreference = 'Stop'
    if (!$ws.Original) {
        $options = Get-PSReadLineOption
        if ($ws.Ready -and $options.HistorySaveStyle -eq 'SaveAtExit') {
            if (!(Invoke-RexHistoryMethod SaveHistoryAtExit)) {
                throw 'Cannot flush SaveAtExit history with this PSReadLine version. History was not switched.'
            }
        }
        $ws.Original = @{
            Path = $options.HistorySavePath
            Style = $options.HistorySaveStyle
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
    }
    Set-PSReadLineOption -HistorySavePath $path
    if ($ws.Ready) { Restore-RexWorkspaceHistory $path }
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
    $target = Read-RexWorkspaceFile $joinFile
    if ($target) {
        $target = $target.Trim()
        if ($target -cmatch '^ws_[a-f0-9_]{36}$' -and [IO.File]::Exists((Join-Path $ws.State "$target.json"))) {
            $joined = $key = $target
        }
    }
    $marker = Join-Path $ws.State $key
    $historyKey = $null
    $raw = Read-RexWorkspaceFile $marker
    if ($null -ne $raw) {
        $historyKey = $raw.Trim()
        if ($historyKey -cnotmatch "^${key}_[a-f0-9]{32}$") { $historyKey = 'invalid' }
    }
    if ($historyKey -or [IO.File]::Exists("$marker.json")) { Initialize-RexHistoryHandler }
    Set-RexWorkspaceHistory $historyKey
    $start = ($joined -and $joined -ne $ws.Joined) -or $ws.NewPane
    if ($ws.Joined -and !$joined) { Write-Host 'Left the workspace.' }
    $ws.Joined = $joined
    $ws.NewPane = $false
    # The first interactive child in the same pane can claim the commands.
    # Other child processes never receive them through the prompt.
    if ($env:REXWS_TRANSFER) {
        $transfer = $env:REXWS_TRANSFER | ConvertFrom-Json
        $env:REXWS_TRANSFER = $null
        if ($transfer.block -eq $env:REX_BLOCK -and $transfer.name -match '^rexws-[a-f0-9]{32}$') {
            $claim = [Threading.Semaphore]::OpenExisting($transfer.name)
            try {
                if ($claim.WaitOne(0)) {
                    $ws.Pending = @{ commands = $transfer.commands }
                    Request-RexWorkspaceStartup
                    return
                }
            } finally { $claim.Dispose() }
        }
    }
    if (!$start -or ![IO.File]::Exists("$marker.json")) { return }
    $record = Read-RexWorkspaceFile "$marker.json" | ConvertFrom-Json
    if ($record.shell -ne 'powershell') { return }
    if ($joined) { Write-Host "Joined the workspace $($record.name)." }
    if (!$joined) {
        # A running watcher holds this file exclusively. Only ask Rex to
        # restart it after the server has lost the watcher.
        $lockPath = Join-Path $ws.State watcher.lock
        try {
            $probe = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
            $probe.Dispose()
            rex --autostart=false --timeout 5s do workspace_ensure_history_watcher -s $env:REX_BLOCK 2>$null | Out-Null
        } catch [IO.IOException] {
            if (($_.Exception.HResult -band 0xffff) -ne 32) { throw }
        }
    }
    if ($record.startup.command) {
        $ws.Pending = $record.startup
        Request-RexWorkspaceStartup
    }
}

# Give the interactive host one line to run at top level. This avoids sending
# keystrokes into pending input and gives native programs the real terminal.
function global:Request-RexWorkspaceStartup {
    $ws = $global:RexWorkspace
    $ws.ReadLine = (Get-Command PSConsoleHostReadLine -CommandType Function -ErrorAction Stop).ScriptBlock
    function global:PSConsoleHostReadLine {
        Set-Item Function:global:PSConsoleHostReadLine $global:RexWorkspace.ReadLine
        $global:RexWorkspace.ReadLine = $null
        return '. Start-RexWorkspacePane'
    }
}

function global:Write-RexWorkspaceStatus($State, $Message) {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Message))
    [Console]::Write(([char]27).ToString() + "]7501;id=rex-workspace/pane-commands:state=${State}:app=rex-workspace:msg=$encoded" + [char]7)
}

# The bootstrap dot-sources this function in the interactive scope.
function global:Start-RexWorkspacePane {
    if (!$env:REXWS_PANE -and !$global:RexWorkspace.Pending) { return }
    $rexPane = @{
        Key = $env:REXWS_HISTORY
        Wait = $env:REXWS_WAIT
        Startup = $env:REXWS_STARTUP
        Handoff = $env:REXWS_HANDOFF
        Commands = @(for ($i = 1; $i -le [int]$env:REXWS_COMMANDS; $i++) {
            [Environment]::GetEnvironmentVariable("REXWS_COMMAND_$i")
        })
    }
    if ($global:RexWorkspace.Pending) {
        $rexPane.FromPrompt = $true
        if ($global:RexWorkspace.Pending.commands) { $rexPane.Commands = @($global:RexWorkspace.Pending.commands) }
        $rexPane.Startup = $global:RexWorkspace.Pending.command
        $rexPane.Handoff = $global:RexWorkspace.Pending.handoff
        $rexPane.Directory = $global:RexWorkspace.Pending.cwd
        $global:RexWorkspace.Pending = $null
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
                $activeKey = Read-RexWorkspaceFile $rexPane.Wait
                if ($activeKey -and $activeKey.Trim() -ceq $rexPane.Key) { break }
                Start-Sleep -Milliseconds 100
            }
            if ($i -eq 350) { throw 'Workspace reload did not finish.' }
        }
        if (!$rexPane.FromPrompt) { Set-RexWorkspaceHistory $rexPane.Key }
    } catch {
        Write-Error $_
        exit 1
    }
    # The dot-source operation itself resets $?. Capture the command's result
    # inside the same script, on a new line in case it ends in a comment.
    $rexPane.Capture = [Environment]::NewLine + '$rexPane.Success = $?'
    $rexPane.ExitCode = 1
    try {
        if ($rexPane.Directory) { Set-Location -LiteralPath $rexPane.Directory -ErrorAction Stop }
        if ($rexPane.Startup) {
            $global:LASTEXITCODE = 0
            if ($rexPane.Handoff -and $rexPane.Commands.Count) {
                # Let one interactive child claim the commands. Otherwise run
                # them here after the startup succeeds.
                $transferName = 'rexws-' + [guid]::NewGuid().ToString('N')
                $rexPane.Claim = [Threading.Semaphore]::new(1, 1, $transferName)
                $env:REXWS_TRANSFER = @{
                    name = $transferName
                    commands = $rexPane.Commands
                    block = $env:REX_BLOCK
                } | ConvertTo-Json -Compress
            }
            try {
                . ([scriptblock]::Create($rexPane.Startup + $rexPane.Capture))
            } finally {
                if ($rexPane.Claim) {
                    $env:REXWS_TRANSFER = $null
                    if (!$rexPane.Claim.WaitOne(0)) { $rexPane.Commands = @() }
                    $rexPane.Claim.Dispose()
                }
            }
            if (!$rexPane.Success) {
                if ($global:LASTEXITCODE) { $rexPane.ExitCode = $global:LASTEXITCODE }
                throw "Workspace startup failed (exit $($rexPane.ExitCode))."
            }
        }
        if ($rexPane.Commands.Count) {
            $rexPane.Working = $true
            Write-RexWorkspaceStatus working 'Running workspace pane commands'
            foreach ($rexCommand in $rexPane.Commands) {
                Write-Host "+ $rexCommand"
                $rexPane.Success = $false
                $global:LASTEXITCODE = 0
                . ([scriptblock]::Create($rexCommand + $rexPane.Capture))
                if (!$rexPane.Success) {
                    if ($global:LASTEXITCODE) { $rexPane.ExitCode = $global:LASTEXITCODE }
                    throw "Workspace pane command failed (exit $($rexPane.ExitCode))."
                }
            }
            $rexPane.Working = $false
            Write-RexWorkspaceStatus done 'Workspace pane commands finished'
        }
        if ($rexPane.Handoff) { exit 0 }
    } catch {
        $rexPane.Working = $false
        Write-RexWorkspaceStatus error $_.Exception.Message
        Write-Error $_ -ErrorAction Continue
        if ($rexPane.Handoff) { exit $rexPane.ExitCode }
    } finally {
        if ($rexPane.Working) { Write-RexWorkspaceStatus clear '' }
    }
}

function global:Initialize-RexHistoryHandler {
    $ws = $global:RexWorkspace
    if ($ws.HandlerInstalled) { return }
    $ws.PreviousHandler = (Get-PSReadLineOption).AddToHistoryHandler
    Set-PSReadLineOption -AddToHistoryHandler {
        param($line)
        $workspace = $global:RexWorkspace
        if ($workspace.History) {
            $marker = Join-Path $workspace.State $workspace.History.Substring(0, 39)
            $activeKey = Read-RexWorkspaceFile $marker
            if (!$activeKey -or $activeKey.Trim() -cne $workspace.History) {
                Set-PSReadLineOption -HistorySaveStyle SaveNothing
                return [Microsoft.PowerShell.AddToHistoryOption]::MemoryOnly
            }
        }
        if ($line.TrimStart().StartsWith('if (<# rex-workspace-resume #>')) {
            return [Microsoft.PowerShell.AddToHistoryOption]::SkipAdding
        }
        if ($workspace.PreviousHandler) { return $workspace.PreviousHandler.Invoke($line) }
        return [Microsoft.PowerShell.PSConsoleReadLine]::GetDefaultAddToHistoryOption($line)
    }
    $ws.HandlerInstalled = $true
}

function global:prompt {
    $ok = $?
    $previousExit = $global:LASTEXITCODE
    try { Sync-RexWorkspace } catch { Write-Warning $_ }
    $global:RexWorkspace.Ready = $true
    $global:LASTEXITCODE = $previousExit
    if (!$ok) { Write-Error '' -ErrorAction Ignore }
    & $global:RexWorkspace.Prompt
}
$global:RexWorkspace.Wrapper = (Get-Item Function:prompt).ScriptBlock
