# PowerShell-only checks for Windows CI. Each bootstrap gets its own process.
#Requires -Version 7.2
$ErrorActionPreference = 'Stop'
$hook = Join-Path $PSScriptRoot '../shell/powershell/rex-workspaces.ps1'
function Test-Bootstrap($Startup, $Commands, $Code, $Expected, $Forbidden) {
    $info = [Diagnostics.ProcessStartInfo]::new((Get-Command pwsh.exe).Source)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.Environment['REX_BLOCK'] = 'block:hook-test'
    $info.Environment['REXWS_TEST_HOOK'] = $hook
    $info.Environment['REXWS_PANE'] = '1'
    $info.Environment['REXWS_HANDOFF'] = '1'
    $info.Environment['REXWS_STARTUP'] = $Startup
    $info.Environment['REXWS_COMMANDS'] = [string]$Commands.Count
    for ($i=0; $i -lt $Commands.Count; $i++) {
        $info.Environment["REXWS_COMMAND_$($i+1)"] = $Commands[$i]
    }
    foreach ($arg in '-NoProfile','-NonInteractive','-Command','. $env:REXWS_TEST_HOOK; . Start-RexWorkspacePane') {
        $info.ArgumentList.Add($arg)
    }
    $child = [Diagnostics.Process]::Start($info)
    $stdout = $child.StandardOutput.ReadToEndAsync()
    $stderr = $child.StandardError.ReadToEndAsync()
    if (!$child.WaitForExit(15000)) { $child.Kill($true); throw 'Bootstrap hung' }
    $log = $stdout.Result + $stderr.Result
    if ($child.ExitCode -ne $Code -or $log -notmatch $Expected -or $log -match $Forbidden) {
        throw "Unexpected exit $($child.ExitCode) or output for $Startup -- $log"
    }
}
Test-Bootstrap 'cmd /c exit 3 # trailing comment' @('Write-Host unreachable') 3 'exit 3' 'unreachable'
Test-Bootstrap 'Get-Item Env:REXWS_MISSING_TEST_VARIABLE -ErrorAction SilentlyContinue' @('Write-Host unreachable') 1 'startup failed' 'unreachable'
Test-Bootstrap '$x = 1' @('cmd /c exit 4','Write-Host unreachable') 4 'state=error' 'unreachable'
Test-Bootstrap '$x = 42' @('Write-Host "value=$x"') 0 'value=42' 'state=error'
Test-Bootstrap '$rexPane = "mine"; $i = 23' @('Write-Host "$rexPane-$i"') 0 'mine-23' 'state=error'
Test-Bootstrap '$rexPane = 1; cmd /c exit 7' @('Write-Host unreachable') 7 'exit 7' 'unreachable'
$transfer = @'
if ($env:REXWS_TRANSFER -cnotmatch '^rexws-[a-f0-9]{32}$') { throw 'Unexpected transfer token' }
pwsh.exe -NoProfile -NonInteractive -Command '. $env:REXWS_TEST_HOOK; $commands = Receive-RexWorkspaceCommands; if ($commands -eq "Write-Host unreachable" -and !$env:REXWS_TRANSFER) { "claimed" } else { exit 2 }'
'@
Test-Bootstrap $transfer @('Write-Host unreachable') 0 'claimed' 'unreachable'
# The subprocess timeout also catches a prompt cycle before it hangs CI.
$reload = @'
$global:syncCount = 0
function global:Sync-RexWorkspace { $global:syncCount++ }
$global:oldPrompt = (Get-Item Function:prompt).ScriptBlock
function global:prompt { "outer-" + (& $global:oldPrompt) }
. $env:REXWS_TEST_HOOK
Copy-Item Function:prompt Function:_OLD_VIRTUAL_PROMPT
function global:prompt { "venv-" + (_OLD_VIRTUAL_PROMPT) }
. $env:REXWS_TEST_HOOK
. $env:REXWS_TEST_HOOK
$output = prompt
if ($syncCount -ne 1 -or $output -notlike 'venv-outer-*') { throw 'Unexpected prompt chain' }
Write-Host 'synced once'
'@
Test-Bootstrap $reload @() 0 'synced once' 'state=error'
'PASS PowerShell workspace hook'
