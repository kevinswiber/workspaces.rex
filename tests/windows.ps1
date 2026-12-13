#Requires -Version 7.2
# Run in a fresh process: pwsh -NoProfile -File tests/windows.ps1
param([switch]$ExpectMissingInput)
if (!$IsWindows) { throw 'This test requires Windows.' }
$ErrorActionPreference = 'Stop'
$dir = Join-Path ([IO.Path]::GetTempPath()) ("rex-workspaces-" + [guid]::NewGuid())
$server = "npipe:////./pipe/rex-workspaces-$([guid]::NewGuid())"
$cli = (Get-Command rex.exe).Source
$names = 'REX_SERVER','REX_BLOCK','REX_CONFIG','REX_CLIENT','APPDATA','LOCALAPPDATA','REXWS_TEST_ROOT'
$old = @{}
foreach ($name in $names) { $old[$name] = [Environment]::GetEnvironmentVariable($name) }

function Invoke-TestRex {
    $output = & $cli --server $server --autostart=false --timeout 45s @args
    if ($LASTEXITCODE) { throw "rex $args failed" }
    $output
}
function Wait-ForTest([string]$Label, [scriptblock]$Check) {
    $until = [datetime]::UtcNow.AddSeconds(25)
    do {
        if (& $Check) { return }
        Start-Sleep -Milliseconds 250
    } while ([datetime]::UtcNow -lt $until)
    throw "Timed out waiting for $Label"
}
function Send-TestLine($Block, $Line) {
    $payload = @{data = $Line + [char]13} | ConvertTo-Json -Compress
    Invoke-TestRex block call write -b $Block $payload | Out-Null
}

function Assert-Recall($Block, $Expected) {
    Invoke-TestRex send-key -b $Block up
    Wait-ForTest "Up recalls $Expected" {
        (Invoke-TestRex block capture -b $Block | Select-Object -Last 1).TrimEnd().EndsWith($Expected)
    }
    Invoke-TestRex send-key -b $Block ctrl+c
}

try {
    $env:REX_SERVER = $server
    $env:REX_BLOCK = $env:REX_CLIENT = $null
    $env:REXWS_TEST_ROOT = (Split-Path $PSScriptRoot).Replace('\','/')
    $env:LOCALAPPDATA = Join-Path $dir local
    $env:APPDATA = Join-Path $dir roaming
    $env:REX_CONFIG = Join-Path $PSScriptRoot windows_config.lua
    $files = Join-Path $env:APPDATA rex/workspaces
    $state = Join-Path $env:LOCALAPPDATA rex/state/workspaces
    $shared = Join-Path $env:LOCALAPPDATA shared.txt
    $project = Join-Path $dir "Sam's project [1]"
    [void][IO.Directory]::CreateDirectory($files)
    [void][IO.Directory]::CreateDirectory($project)
    [void][IO.Directory]::CreateDirectory($env:LOCALAPPDATA)
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $workspace = @{
        title = 'windows-test'
        resume_services = @(@{
            pane='alpha'; process='pwsh'; port=$listener.LocalEndpoint.Port
            command='Write-Host ("service-" + $env:RexTest)'
            environment=@{RexTest='ready'; RexConfig='~/cfg/app.json'}
        })
        cwd = $project
        history = @{mode='isolated'; seed=@('Get-Date','Get-Location')}
        startup_in_new_panes = $true
        startup = '$env:RexTest = "ready"; $env:RexConfig = "$HOME\cfg\app.json"; $scopeTest="retained"; pwsh -NoProfile -Command "[Console]::IsOutputRedirected"; cmd /c echo native-ok'
        pane_commands = @{alpha=@('Write-Host ("test-" + $env:RexTest)')}
        windows = @(@{label='Code';layout=@{split=@{
            direction='horizontal';ratio=0.6
            before=@{pane=@{label='alpha'}};after=@{pane=@{label='beta'}}
        }}})
    }
    $workspace | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath "$files/test.json"
    $process = Start-Process -WindowStyle Hidden -FilePath $cli -PassThru -ArgumentList @(
        'server','run','--listen',$server,'--state-dir',"`"$dir/server`"",'--config',"`"$env:REX_CONFIG`""
    ) -RedirectStandardError "$dir/server.log"
    Wait-ForTest 'server' {
        if ($process.HasExited) { throw 'Scratch server exited' }
        & $cli --server $server --autostart=false server status 2>$null | Out-Null
        $LASTEXITCODE -eq 0
    }
    Invoke-TestRex do "$PSScriptRoot/windows_locale.lua" | Out-Null
    $session = Invoke-TestRex do open_workspace workspace=test | ConvertFrom-Json
    $id = $session.session_id
    $marker = Join-Path $state ($id.Replace('session:', 'ws_').Replace('-', '_'))
    $before = Get-Content -LiteralPath $marker
    Wait-ForTest 'startup and pane command' {
        (Invoke-TestRex block capture -b $session.block_ids[0]) -match 'test-ready'
    }
    Assert-Recall $session.block_ids[0] 'Get-Date'
    $busy = Invoke-TestRex do resume_workspace_services -s $id | ConvertFrom-Json
    if ($busy.services[0].status -notmatch 'in use') { throw "Unexpected port status $($busy.services[0].status)" }
    $listener.Stop()
    $resume = Invoke-TestRex do resume_workspace_services -s $id | ConvertFrom-Json
    if ($ExpectMissingInput) {
        if ($resume.services[0].status -notlike 'Update the Rex server to resume services.*') {
            throw "Expected upgrade guidance, got $($resume.services[0].status)"
        }
        'PASS Rex server upgrade guidance'
        return
    }
    if ($resume.services[0].status -ne 'Resume command sent') { throw "Resume failed $($resume.services[0] | ConvertTo-Json -Compress)" }
    Wait-ForTest 'service command' { (Invoke-TestRex block capture -b $session.block_ids[0]) -match 'service-ready' }
    if ((Get-Content "$state/history/$before.powershell_history") -match 'rex-workspace-resume') { throw 'Resume entered history' }
    Invoke-TestRex do save_workspace_layout -s $id workspace=saved | Out-Null
    $saved = Get-Content "$files/saved.json" -Raw | ConvertFrom-Json
    $split = $saved.windows[0].layout.split
    if ($split.ratio -ne 0.6 -or $split.before.pane.cwd.Replace('/','\').Replace('~\', "$HOME\") -ne $project) { throw "Wrong saved layout $($split.before.pane.cwd) in $project" }
    # Resume must not execute a second statement when cd fails.
    $noDir = Get-Content "$files/test.json" -Raw | ConvertFrom-Json
    $noDir.cwd = Join-Path $dir 'does-not-exist'
    $noDir.resume_services[0].environment = $null
    $noDir.resume_services[0].command = 'Write-Host ("wrong-" + "directory")'
    $noDir | ConvertTo-Json -Depth 12 | Set-Content "$files/test.json"
    Invoke-TestRex do resume_workspace_services -s $id | Out-Null
    Wait-ForTest 'missing cwd rejected' { (Invoke-TestRex block capture -b $session.block_ids[0]) -match 'Cannot find path' }
    if ((Invoke-TestRex block capture -b $session.block_ids[0]) -match '^wrong-directory') { throw 'Resume ran in the wrong directory' }
    $workspace | ConvertTo-Json -Depth 12 | Set-Content "$files/test.json"

    $plainHook = 'Set-PSReadLineOption -HistorySavePath ($env:LOCALAPPDATA + ''/shared.txt'') -ErrorAction Stop; . ($env:REXWS_TEST_ROOT + ''/shell/powershell/rex-workspaces.ps1'')'
    $newSplit = Invoke-TestRex split -b $session.block_ids[0] --json --shell=none '--' pwsh.exe -NoProfile -NoExit -Command $plainHook | ConvertFrom-Json
    Wait-ForTest 'native console in new split' {
        ((Invoke-TestRex block capture -b $newSplit.block_ids[0]) -join "`n") -match 'False\s*\nnative-ok'
    }
    Invoke-TestRex do reload_workspace -s $id | Out-Null
    $key = Get-Content -LiteralPath $marker
    if ($key -eq $before) { throw 'Reload reused the old history' }
    $history = "$state/history/$key.powershell_history"
    $other = Invoke-TestRex do open_workspace workspace=saved | ConvertFrom-Json
    $block = $other.block_ids[0]
    Wait-ForTest 'second prompt' { (Invoke-TestRex block capture -b $block) -match 'PS .*' }
    # Both kinds of wrapper capture the current Rex prompt before a profile reload.
    Send-TestLine $block '$global:beforeZ = (Get-Item Function:prompt).ScriptBlock; function global:prompt { "z-" + (& $global:beforeZ) }; . ($env:REXWS_TEST_ROOT + "/shell/powershell/rex-workspaces.ps1")'
    Wait-ForTest 'guarded wrapper' { (Invoke-TestRex block capture -b $block) -match '^z-PS ok=True>' }
    Send-TestLine $block 'Copy-Item Function:prompt Function:_OLD_VIRTUAL_PROMPT; function global:prompt { "v-" + (_OLD_VIRTUAL_PROMPT) }; . ($env:REXWS_TEST_ROOT + "/shell/powershell/rex-workspaces.ps1")'
    Wait-ForTest 'venv wrapper' { (Invoke-TestRex block capture -b $block) -match '^v-z-PS ok=True>' }
    Send-TestLine $block 'Copy-Item Function:_OLD_VIRTUAL_PROMPT Function:prompt -Force; . ($env:REXWS_TEST_ROOT + "/shell/powershell/rex-workspaces.ps1")'
    Send-TestLine $block 'Get-Item C:\no-such-rex-workspace-item -ErrorAction SilentlyContinue'
    Wait-ForTest 'failed command prompt' { (Invoke-TestRex block capture -b $block) -match 'PS ok=False>' }
    Send-TestLine $block 'Write-Host own-command'
    Wait-ForTest 'shared command' { (Test-Path $shared) -and ((Get-Content $shared) -match 'own-command') }
    Invoke-TestRex do workspace_join -s $block workspace=test | Out-Null
    Wait-ForTest 'join' { (Invoke-TestRex block capture -b $block) -match 'Joined the workspace' }
    Wait-ForTest 'top-level join startup' {
        $screen = (Invoke-TestRex block capture -b $block) -join "`n"
        $screen -match 'False\s*\nnative-ok\s*\nz-PS ok=True>'
    }
    Assert-Recall $block 'Get-Date'
    Send-TestLine $block 'Write-Host $scopeTest'
    Wait-ForTest 'startup variable scope' { (Invoke-TestRex block capture -b $block) -match '^retained' }
    Send-TestLine $block 'Write-Host private-test'
    Wait-ForTest 'isolated history' { (Get-Content $history) -match 'private-test' }
    if (@((Get-Content $history) -eq 'Get-Date').Count -ne 1) { throw 'Missing or duplicated seed' }
    Invoke-TestRex do workspace_leave -s $block | Out-Null
    Wait-ForTest 'leave' { (Invoke-TestRex block capture -b $block) -match 'Left the workspace' }
    Assert-Recall $block 'Write-Host own-command'
    Send-TestLine $block 'Write-Host public-test'
    Wait-ForTest 'shared history' { (Test-Path $shared) -and ((Get-Content $shared) -match 'public-test') }
    if (((Get-Content $shared) -match 'private-test') -or ((Get-Content $history) -match 'public-test')) {
        throw 'History crossed workspace boundaries'
    }
    Invoke-TestRex do workspace_isolate_history -s $other.session_id | Out-Null
    Invoke-TestRex send-key -b $block enter
    Start-Sleep -Milliseconds 350
    Send-TestLine $block 'Write-Host only-isolated'
    Wait-ForTest 'isolated command' { (Invoke-TestRex block capture -b $block) -match '^only-isolated' }
    Assert-Recall $block 'Write-Host only-isolated'
    Invoke-TestRex do workspace_share_history -s $other.session_id | Out-Null
    Invoke-TestRex send-key -b $block enter
    Start-Sleep -Milliseconds 350
    Assert-Recall $block 'Write-Host public-test'
    if ((Get-Content $shared) -match 'only-isolated') { throw 'Isolate wrote to shared history' }
    $workspace.startup = 'cmd /c exit 3 # trailing comment'
    $workspace.pane_commands.alpha = @('Write-Host after-failure')
    $workspace | ConvertTo-Json -Depth 12 | Set-Content "$files/failure.json"
    $failed = Invoke-TestRex do open_workspace workspace=failure | ConvertFrom-Json
    Wait-ForTest 'native failure' { (Invoke-TestRex block capture -b $failed.block_ids[0]) -match 'startup failed .exit 3' }
    if ((Invoke-TestRex block capture -b $failed.block_ids[0]) -match 'after-failure') { throw 'Failure did not stop pane commands' }
    Invoke-TestRex session kill $failed.session_id
    # Hold the marker with the same sharing flags used by the hook.
    $primary = (Invoke-TestRex session inspect $id --json | ConvertFrom-Json).windows[0].layers[0].blocks[0].block_id
    Send-TestLine $primary 'Write-Host pre-reset'
    Wait-ForTest 'before reset' { (Get-Content $history) -match 'pre-reset' }
    $reader = [IO.File]::Open($marker,'Open','Read','ReadWrite, Delete')
    try { Invoke-TestRex do reset_workspace_history -s $id | Out-Null }
    finally { $reader.Dispose() }
    $resetKey = Get-Content $marker
    if ($resetKey -eq $key) { throw 'Reset did not publish a fresh key' }
    Invoke-TestRex send-key -b $primary enter
    Start-Sleep -Milliseconds 400
    Assert-Recall $primary 'Get-Date'
    $resetPath = "$state/history/$resetKey.powershell_history"
    Invoke-TestRex do workspace_join -s $block workspace=test | Out-Null
    Wait-ForTest 'second startup' { @((Invoke-TestRex block capture -b $block) -match 'native-ok').Count -ge 2 }
    Assert-Recall $block 'Get-Date'
    Invoke-TestRex session kill $id
    Wait-ForTest 'cleanup' { !(Test-Path $history) -and !(Test-Path "$marker.json") }
    Wait-ForTest 'reset file removal' { !(Test-Path $resetPath) }
    Send-TestLine $block 'Write-Host after-close'
    Wait-ForTest 'switch after close' { @((Invoke-TestRex block capture -b $block) -match 'Left the workspace').Count -ge 2 }
    Assert-Recall $block 'Write-Host public-test'
    if ((Test-Path $resetPath) -or ((Get-Content $shared) -match 'after-close')) { throw 'Closed history was written' }
    Invoke-TestRex session kill $other.session_id
    @{ cwd=$project; startup='Write-Host should-not-run' } | ConvertTo-Json | Set-Content "$files/nohook.json"
    $missing = Invoke-TestRex do open_workspace workspace=nohook | ConvertFrom-Json
    $pane = $missing.block_ids[0]
    Wait-ForTest 'missing hook setup' {
        $screen = (Invoke-TestRex block capture -b $pane) -join "`n"
        $screen.Contains(". 'D:/Custom Root/shell/init.ps1'") -and
            $screen.Contains('Get-Command Start-RexWorkspacePane') -and
            $screen.Contains('Press Enter to close') -and !$screen.Contains('should-not-run')
    }
    Invoke-TestRex send-key -b $pane enter
    'PASS Windows workspace integration'
} finally {
    if ($listener) { $listener.Stop() }
    if ($process -and !$process.HasExited) {
        & $cli --server $server --autostart=false server stop | Out-Null
        [void]$process.WaitForExit(5000)
    }
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $old[$name]) }
    if ((Test-Path -LiteralPath $dir) -and (Resolve-Path -LiteralPath $dir).Path -eq $dir -and
        !(Get-Item -LiteralPath $dir).LinkType -and (!$process -or $process.HasExited)) {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
