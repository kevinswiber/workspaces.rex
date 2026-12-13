-- Paths use forward slashes internally, including drive and UNC paths.
local M = { windows = package.config:sub(1, 1) == "\\" }
function M.normalize(path)
  return M.windows and path:gsub("\\", "/") or path
end
function M.home()
  return M.normalize(assert(os.getenv(M.windows and "USERPROFILE" or "HOME")))
end
function M.absolute(path)
  if M.windows then
    return path:match("^%a:/") or path:match("^//[^/]+/[^/]+")
  end
  return path:sub(1, 1) == "/"
end
function M.expand(path)
  path = M.normalize(path or "~")
  if path == "~" or path:sub(1, 2) == "~/" then
    return M.home() .. path:sub(2)
  end
  return path
end

-- Pass paths as data. Only constant scripts are evaluated by PowerShell.
M.pwsh = "pwsh.exe"
function M.run(script, path, other)
  local result, err = rex.exec({
    M.pwsh,
    "-NoLogo",
    "-NoProfile",
    "-NonInteractive",
    "-Command",
    "$ErrorActionPreference='Stop'; try {\n"
      .. script
      .. "\n} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }",
  }, { timeout = 8, env = { REXWS_PATH = path, REXWS_OTHER = other } })
  if not result or not result.ok then
    local message = result and result.stderr and result.stderr:gsub("[\r\n]+$", "")
    error(message and message ~= "" and message or err or "PowerShell 7 is required", 0)
  end
  return (result.stdout:gsub("[\r\n]+$", ""))
end

-- Batch the open/reload checks so adding panes doesn't start more processes.
function M.prepare(state, dirs)
  return M.run(
    [[
    if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'PowerShell 7 is required' }
    foreach ($dir in (ConvertFrom-Json -InputObject $env:REXWS_OTHER)) {
      if (![IO.Directory]::Exists($dir)) { throw "Missing workspace pane directory: $dir" }
    }
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($env:REXWS_PATH,'history'))
    [guid]::NewGuid().ToString('N')
  ]],
    state,
    assert(rex.json.encode(dirs))
  )
end

function M.directory(path)
  local result = rex.exec({ "/bin/test", "-d", path })
  return result and result.ok
end
-- GopherLua doesn't expose Windows error codes. Only a missing file or
-- parent is optional. Preserve access and sharing errors for the caller.
function M.missing(path)
  return M.run(
    [[
    try { [void][IO.File]::GetAttributes($env:REXWS_PATH) }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { 'missing' }
  ]],
    path
  ) == "missing"
end

function M.file(path)
  if M.windows then
    local file = io.open(path, "r")
    if file then
      file:close()
      return true
    end
    return false
  end
  local result = rex.exec({ "/bin/test", "-f", path })
  return result and result.ok
end

-- Scan the state, history and join directories in one PowerShell process.
function M.list_files(dirs)
  local text = M.run(
    [[
    foreach ($dir in (ConvertFrom-Json -InputObject $env:REXWS_PATH)) {
      if ([IO.Directory]::Exists($dir)) {
        Get-ChildItem -LiteralPath $dir -File -Force |
          Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
          ForEach-Object { "$dir/$($_.Name)" }
      }
    }]],
    assert(rex.json.encode(dirs))
  )
  local groups = {}
  for _, dir in ipairs(dirs) do
    groups[dir] = {}
  end
  for path in text:gmatch("[^\r\n]+") do
    local dir = path:match("^(.*)/[^/]+$")
    local group = assert(groups[dir], "Unexpected path in workspace listing")
    group[#group + 1] = path
  end
  for _, group in pairs(groups) do
    table.sort(group)
  end
  return groups
end

function M.mkdir(path)
  M.run("[void][IO.Directory]::CreateDirectory($env:REXWS_PATH)", path)
end

-- A same-directory move publishes the completed file without overwriting a
-- concurrent writer. Return false only when another writer won the race.
function M.publish(tmp, path)
  return M.run(
    [[
    try { [IO.File]::Move($env:REXWS_PATH,$env:REXWS_OTHER) }
    catch [IO.IOException] {
      if (![IO.File]::Exists($env:REXWS_OTHER)) { throw }
      'exists'
    }]],
    tmp,
    path
  ) ~= "exists"
end

-- A plain rename can fail even with FileShare.Delete when the target
-- is open. ReplaceFile supports those readers. Only spawn on contention.
function M.rename(from, to)
  local ok, err = os.rename(from, to)
  if ok or not M.windows then
    return ok, err
  end
  local replaced, reason = pcall(
    M.run,
    [[
    for ($i=0; ; $i++) {
      try {
        if ([IO.File]::Exists($env:REXWS_OTHER)) {
          [IO.File]::Replace($env:REXWS_PATH,$env:REXWS_OTHER,[NullString]::Value)
        } else {
          [IO.File]::Move($env:REXWS_PATH,$env:REXWS_OTHER)
        }
        break
      } catch {
        if ($i -ge 4) { throw }
        Start-Sleep -Milliseconds 40
      }
    }]],
    from,
    to
  )
  if not replaced then
    return nil, reason
  end
  return true
end

function M.remove(store, path)
  if not M.windows then
    return store.exec({ "/bin/rm", "-f", path })
  end
  if os.remove(path) then
    return
  end
  M.run(
    [[
    for ($i=0; ; $i++) {
      try { [IO.File]::Delete($env:REXWS_PATH); break }
      catch {
        if ($i -ge 4) { throw }
        Start-Sleep -Milliseconds 40
      }
    }]],
    path
  )
end

return M
