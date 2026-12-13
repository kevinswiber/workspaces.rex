# Hold an exclusive handle for the lifetime of the watcher. A second
# invocation exits immediately and a crash releases the lock automatically.
param($LockPath, $Cli, $Watcher, $Endpoint)
try {
    $lock = [IO.File]::Open($LockPath, 'OpenOrCreate', 'ReadWrite', 'None')
} catch [IO.IOException] {
    exit 0
}
try {
    $env:REXWS_WATCH_PWSH = Join-Path $PSHOME pwsh.exe
    & $Cli --server $Endpoint --autostart=false do $Watcher --all
} finally {
    $lock.Dispose()
}
