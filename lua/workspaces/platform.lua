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
  local result, err = rex.exec(
    { M.pwsh, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", "$ErrorActionPreference='Stop'; " .. script },
    { timeout = 8, env = { REXWS_PATH = path, REXWS_OTHER = other } }
  )
  if not result or not result.ok then
    error(err or (result and result.stderr) or "PowerShell 7 is required", 0)
  end
  return (result.stdout:gsub("[\r\n]+$", ""))
end

function M.directory(path)
  if M.windows then
    return M.run("[IO.Directory]::Exists($env:REXWS_PATH)", path) == "True"
  end
  local result = rex.exec({ "/bin/test", "-d", path })
  return result and result.ok
end
function M.file(path)
  if M.windows then
    return M.run("[IO.File]::Exists($env:REXWS_PATH)", path) == "True"
  end
  local result = rex.exec({ "/bin/test", "-f", path })
  return result and result.ok
end

function M.list(dir, pattern)
  local text = M.run(
    [[
    if ([IO.Directory]::Exists($env:REXWS_PATH)) {
      Get-ChildItem -LiteralPath $env:REXWS_PATH -File -Force -Filter $env:REXWS_OTHER |
        Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
        ForEach-Object Name
    }]],
    dir,
    pattern
  )
  local paths = {}
  for name in text:gmatch("[^\r\n]+") do
    paths[#paths + 1] = dir .. "/" .. name
  end
  table.sort(paths)
  return paths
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

function M.remove(store, path)
  if M.windows then
    M.run("[IO.File]::Delete($env:REXWS_PATH)", path)
  else
    store.exec({ "/bin/rm", "-f", path })
  end
end

return M
