#Requires -Version 7.2
# Run in a fresh process: pwsh -NoProfile -File tests/windows.ps1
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
            environment=@{RexTest='ready'}
        })
        cwd = $project
        history = @{mode='isolated'; seed=@('Get-Date','Get-Location')}
        startup = '$env:RexTest = "ready"'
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
    $session = Invoke-TestRex do open_workspace workspace=test | ConvertFrom-Json
    $id = $session.session_id
    $marker = Join-Path $state ($id.Replace('session:', 'ws_').Replace('-', '_'))
    $before = Get-Content -LiteralPath $marker
    Wait-ForTest 'startup and pane command' {
        (Invoke-TestRex block capture -b $session.block_ids[0]) -match 'test-ready'
    }
    $busy = Invoke-TestRex do resume_workspace_services -s $id | ConvertFrom-Json
    if ($busy.services[0].status -notmatch 'in use') { throw "Unexpected port status $($busy.services[0].status)" }
    $listener.Stop()
    $resume = Invoke-TestRex do resume_workspace_services -s $id | ConvertFrom-Json
    if ($resume.services[0].status -ne 'Resume command sent') { throw 'Resume failed' }
    Wait-ForTest 'service command' { (Invoke-TestRex block capture -b $session.block_ids[0]) -match 'service-ready' }
    Invoke-TestRex do save_workspace_layout -s $id workspace=saved | Out-Null
    $saved = Get-Content "$files/saved.json" -Raw | ConvertFrom-Json
    $split = $saved.windows[0].layout.split
    if ($split.ratio -ne 0.6 -or $split.before.pane.cwd.Replace('/','\').Replace('~\', "$HOME\") -ne $project) { throw "Wrong saved layout $($split.before.pane.cwd) in $project" }
    Invoke-TestRex do reload_workspace -s $id | Out-Null
    $key = Get-Content -LiteralPath $marker
    if ($key -eq $before) { throw 'Reload reused the old history' }
    $history = "$state/history/$key.powershell_history"
    $other = Invoke-TestRex do open_workspace workspace=saved | ConvertFrom-Json
    $block = $other.block_ids[0]
    Wait-ForTest 'second prompt' { (Invoke-TestRex block capture -b $block) -match 'PS .*' }
    Invoke-TestRex do workspace_join -s $block workspace=test | Out-Null
    Wait-ForTest 'join' { (Invoke-TestRex block capture -b $block) -match 'Joined the workspace' }
    Send-TestLine $block 'Write-Host private-test'
    Wait-ForTest 'isolated history' { (Get-Content $history) -match 'private-test' }
    if (@((Get-Content $history) -eq 'Get-Date').Count -ne 1) { throw 'Missing or duplicated seed' }
    Invoke-TestRex do workspace_leave -s $block | Out-Null
    Send-TestLine $block 'Write-Host public-test'
    Wait-ForTest 'shared history' { (Test-Path $shared) -and ((Get-Content $shared) -match 'public-test') }
    if (((Get-Content $shared) -match 'private-test') -or ((Get-Content $history) -match 'public-test')) {
        throw 'History crossed workspace boundaries'
    }
    Invoke-TestRex session kill $other.session_id $id
    Wait-ForTest 'cleanup' { !(Test-Path $history) -and !(Test-Path "$marker.json") }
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
