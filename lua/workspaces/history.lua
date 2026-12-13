local join = require("workspaces.join")
local M = {}
local platform = require("workspaces.platform")
local home = platform.home()
local function xdg(name, fallback)
  local value = os.getenv(name)
  return value and value ~= "" and value or home .. fallback
end

M.state = xdg("XDG_STATE_HOME", "/.local/state") .. "/rex/workspaces"
M.data = xdg("XDG_DATA_HOME", "/.local/share") .. "/fish"
M.dir = xdg("XDG_CONFIG_HOME", "/.config") .. "/rex/workspaces"
if platform.windows then
  M.state = platform.normalize(assert(os.getenv("LOCALAPPDATA"))) .. "/rex/state/workspaces"
  M.dir = platform.normalize(assert(os.getenv("APPDATA"))) .. "/rex/workspaces"
end
M.history = M.state .. "/history"
M.rex_cli = nil
M.fish = nil
M.shell = "fish"

-- Workspace panes run one of these shells.
M.shells = { fish = true, zsh = true, bash = true }
if platform.windows then
  M.shells = { powershell = true }
end
local shell_candidates = {
  fish = { "/opt/homebrew/bin/fish", "/usr/local/bin/fish", "/usr/bin/fish" },
  zsh = { "/opt/homebrew/bin/zsh", "/usr/local/bin/zsh", "/bin/zsh", "/usr/bin/zsh" },
  bash = { "/opt/homebrew/bin/bash", "/usr/local/bin/bash", "/bin/bash", "/usr/bin/bash" },
}
local shell_paths = {}

local here = platform.normalize(debug.getinfo(1, "S").source:gsub("^@", ""))
local watch_script = here:gsub("[^/]+$", "") .. "history_watch.lua"
M.root = here:match("^(.*)/lua/workspaces/[^/]+$")

local expand = platform.expand

-- Applies the plugin options that locate workspaces and the programs they run.
local function executable(path)
  local result = rex.exec({ "/bin/test", "-x", path }, { timeout = 2 })
  return result and result.ok
end

-- Finds a program from a list of usual install locations, then the login PATH.
local function find(name, candidates)
  for _, path in ipairs(candidates) do
    if executable(path) then
      return path
    end
  end
  local result = rex.exec({ "/bin/sh", "-lc", 'command -v "$1"', "sh", name }, { timeout = 5 })
  local path = result and result.ok and result.stdout:match("^(/[^\n]+)")
  return path
end

-- The default shell is the plugin's shell option, or the login shell when it is
-- one the plugin supports, or fish.
local function default_shell(opts)
  if platform.windows then
    assert(opts.shell == nil or opts.shell == "powershell", "Windows workspaces require PowerShell 7")
    return "powershell"
  end
  if opts.shell ~= nil then
    assert(
      type(opts.shell) == "string" and M.shells[opts.shell],
      'The workspaces shell option must be "fish", "zsh", or "bash"'
    )
    return opts.shell
  end
  local login = (os.getenv("SHELL") or ""):match("([^/]+)$")
  return login and M.shells[login] and login or "fish"
end

function M.configure(opts)
  if opts.dir then
    M.dir = expand(opts.dir)
  end
  M.shell = default_shell(opts)
  shell_paths = {}
  for name in pairs(M.shells) do
    if opts[name] ~= nil then
      assert(type(opts[name]) == "string", "The workspaces " .. name .. " option must be a path")
      shell_paths[name] = expand(opts[name])
    end
  end
  if platform.windows then
    M.shared_history = opts.shared_history and expand(opts.shared_history)
    platform.pwsh = shell_paths.powershell or "pwsh.exe"
    shell_paths.powershell = platform.pwsh
    local bin = os.getenv("REX_BIN_DIR")
    M.rex_cli = opts.rex_cli and expand(opts.rex_cli) or (bin and bin .. "/rex.exe" or "rex.exe")
    return
  end
  M.fish = M.shell_path("fish")
  M.rex_cli = opts.rex_cli and expand(opts.rex_cli)
    or find("rex", { "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex" })
end

-- Finds a shell's executable once, from the plugin option, the usual install
-- locations, or the login PATH.
function M.shell_path(name)
  assert(M.shells[name], "Unsupported shell: " .. tostring(name))
  if shell_paths[name] == nil then
    shell_paths[name] = find(name, shell_candidates[name]) or false
  end
  return shell_paths[name] or nil
end

-- The history file a zsh or bash pane uses for an isolated history key. Fish
-- keeps its own files in its data directory, named by fish_history.
function M.history_file(shell, key)
  if shell == "fish" then
    return M.data .. "/" .. key .. "_history"
  end
  return M.history .. "/" .. key .. "." .. shell .. "_history"
end

function M.exec(argv)
  local result, err = rex.exec(argv, { timeout = 5 })
  if not result or not result.ok then
    error(err or (result and result.stderr ~= "" and result.stderr) or ("Command failed: " .. argv[1]), 0)
  end
  return result.stdout
end

-- Creates a state directory with mode 700. mkdir -m leaves the mode of a
-- directory that already exists alone, so chmod it as well.
function M.private_dir(path)
  if platform.windows then
    return platform.mkdir(path)
  end
  M.exec({ "/bin/mkdir", "-p", "-m", "700", path })
  M.exec({ "/bin/chmod", "700", path })
end

function M.session_key(id)
  local suffix = type(id) == "string" and id:match("^session:([%da-f%-]+)$")
  if suffix and #suffix == 36 then
    return "ws_" .. suffix:gsub("-", "_")
  end
end

function M.marker(id)
  return M.state .. "/" .. assert(M.session_key(id), "A Rex session is required")
end

function M.active(id)
  local file = io.open(M.marker(id), "r")
  if not file then
    return nil
  end
  local key = file:read("*l")
  file:close()
  local prefix = M.session_key(id) .. "_"
  local token = key and key:sub(#prefix + 1)
  if key and key:sub(1, #prefix) == prefix and #token == 32 and token:match("^[%da-f]+$") then
    return key
  end
  error("Invalid Rex workspace history marker", 0)
end

function M.fresh_key(id, prepared)
  local token = prepared
    or platform.windows and platform.run("[guid]::NewGuid().ToString('N')")
    or M.exec({ "/usr/bin/uuidgen" }):lower():gsub("[^%da-f]", "")
  assert(#token == 32, "Invalid workspace history ID")
  return assert(M.session_key(id), "A Rex session is required") .. "_" .. token
end

local function pending_history(id, key)
  local marker = M.marker(id)
  local pending = marker .. "." .. key:sub(-32)
  local file = assert(io.open(pending, "w"))
  assert(file:write(key, "\n"))
  assert(file:close())
  return pending
end

function M.start(id, prepared)
  local active = M.active(id)
  if active then
    return active
  end
  if not prepared then
    M.private_dir(M.state)
  end
  local key = M.fresh_key(id, prepared)
  local pending = pending_history(id, key)
  -- Publish the fully written marker without replacing a
  -- concurrent activation. Repeated Start actions share the same history.
  if platform.windows then
    if platform.publish(pending, M.marker(id)) then
      return key
    end
    os.remove(pending)
    return assert(M.active(id), "Could not publish the workspace history marker")
  end
  local linked = rex.exec({ "/bin/ln", pending, M.marker(id) })
  M.exec({ "/bin/rm", "-f", pending })
  if linked and linked.ok then
    return key
  end
  return assert(M.active(id), "Could not publish the workspace history marker")
end

function M.replace_history(id, expected, key)
  assert(M.active(id) == expected, "Workspace history changed while the action was running. Try again.")
  if key == nil then
    if expected ~= nil then
      platform.remove(M, M.marker(id))
    end
    return
  end
  local pending = pending_history(id, key)
  local ok, err = platform.rename(pending, M.marker(id))
  if not ok then
    os.remove(pending)
    error(err, 0)
  end
end

function M.stop(id)
  platform.remove(M, M.marker(id))
end

local function record_path(id)
  return M.marker(id) .. ".json"
end

-- The record says which workspace opened a session, whatever its history
-- mode. The shell hooks read its startup for new panes.
function M.record_workspace(id, workspace, extra)
  local record = {
    name = workspace.name,
    cwd = workspace.cwd,
    history_mode = workspace.history.mode,
    shell = workspace.shell,
  }
  if workspace.startup_in_new_panes then
    record.startup = { cwd = workspace.cwd, command = workspace.startup, handoff = workspace.exit_with_startup == true }
  end
  for key, value in pairs(extra or {}) do
    record[key] = value
  end
  local encoded, err = rex.json.encode(record)
  if not encoded then
    error(err, 0)
  end
  local path = record_path(id)
  local file = assert(io.open(path .. ".tmp", "w"))
  assert(file:write(encoded))
  assert(file:close())
  assert(platform.rename(path .. ".tmp", path))
end

function M.record(id)
  local file = io.open(record_path(id), "r")
  if not file then
    return nil
  end
  local content = file:read("*a")
  file:close()
  local record = content and rex.json.decode(content)
  if type(record) == "table" and type(record.name) == "string" then
    return record
  end
  error("Invalid workspace record for " .. id, 0)
end

function M.workspace_for_session(id)
  local record = M.record(id)
  return record and record.name
end

function M.remove_record(id)
  local path = record_path(id)
  platform.remove(M, path)
  platform.remove(M, path .. ".tmp")
end

function M.watch(prepared)
  if not prepared then
    M.private_dir(M.state)
  end
  local endpoint
  if platform.windows then
    local status = assert(rex.call("server.status"))
    for _, listener in ipairs(status.listeners or {}) do
      if listener.primary and listener.transport == "named_pipe" then
        endpoint = listener.endpoint
      end
    end
    assert(endpoint, "Workspace cleanup needs the local Rex named pipe")
  end
  local argv = platform.windows
      and {
        platform.pwsh,
        "-NoLogo",
        "-NoProfile",
        "-NonInteractive",
        "-WindowStyle",
        "Hidden",
        "-File",
        M.root .. "/shell/bootstrap/watch.ps1",
        M.state .. "/watcher.lock",
        M.rex_cli,
        watch_script,
        endpoint,
      }
    or {
      "/usr/bin/lockf",
      "-ks",
      "-t",
      "0",
      M.state .. "/watcher.lock",
      M.rex_cli,
      "--autostart=false",
      "do",
      watch_script,
      "--all",
    }
  local handle, err = rex.exec.start(argv, { detach = true, stdout = false, stderr = false })
  if not handle then
    error(err, 0)
  end
end

local function list_unix(dir, pattern)
  -- find on a missing directory fails, so check it first.
  local result = rex.exec({ "/bin/test", "-d", dir })
  if not result or not result.ok then
    return {}
  end
  local paths = {}
  for path in M.exec({ "/usr/bin/find", dir, "-maxdepth", "1", "-type", "f", "-name", pattern }):gmatch("[^\n]+") do
    paths[#paths + 1] = path
  end
  table.sort(paths)
  return paths
end

local session_suffix = "([%da-f]+_[%da-f]+_[%da-f]+_[%da-f]+_[%da-f]+)"

-- Paths are matched by session suffix: ws_ markers and records, their fish,
-- zsh, and bash history files, and join files that point at the session.
function M.cleanup(apply, destroyed)
  local groups = platform.windows and platform.list_files({ M.state, M.history, join.dir(M) })
  local function list(dir, pattern)
    if groups then
      return groups[dir]
    end
    return list_unix(dir, pattern)
  end
  local candidates = {}
  local function add(path, suffix)
    if suffix and #suffix == 36 and (not destroyed or "ws_" .. suffix == destroyed) then
      candidates[#candidates + 1] = { path = path, suffix = suffix }
    end
  end
  local marker = "/ws_" .. session_suffix
  for _, path in ipairs(list(M.state, "ws_*")) do
    add(path, path:match(marker .. "$") or path:match(marker .. "%.json$") or path:match(marker .. "%.json%.tmp$"))
  end
  for _, path in ipairs(platform.windows and {} or list(M.data, "ws_*_history")) do
    local suffix, token = path:match(marker .. "_([%da-f]+)_history$")
    if token and #token == 32 then
      add(path, suffix)
    end
  end
  for _, path in ipairs(list(M.history, "ws_*_history")) do
    local suffix, token = path:match(marker .. "_([%da-f]+)%.[a-z]+_history$")
    if token and #token == 32 then
      add(path, suffix)
    end
  end
  -- Join files name the session a pane joined. A manual cleanup also removes
  -- those whose pane is gone, and ones that aren't valid.
  local joins = false
  for _, path in ipairs(list(join.dir(M), "*")) do
    local name = path:match("/([^/]+)$")
    local file = io.open(path, "r")
    local key = file and join.parse(file:read("*a") or "")
    if file then
      file:close()
    end
    if name:match("%.tmp$") or not key then
      if not destroyed then
        candidates[#candidates + 1] = { path = path, stale = true }
      end
    elseif not destroyed or key == destroyed then
      candidates[#candidates + 1] = { path = path, suffix = key:sub(4), block = name }
      joins = true
    end
  end
  if #candidates == 0 then
    return {}
  end
  -- Take the session snapshot after collecting files. A just-created session
  -- may publish a marker while cleanup is collecting the candidates.
  local result, err = rex.call("session.list")
  if not result then
    error(err, 0)
  end
  local live = {}
  for _, session in ipairs(result.sessions or {}) do
    local key = M.session_key(session.session_id)
    if key then
      live[key:sub(4)] = true
    end
  end

  local blocks = joins and not destroyed and join.live_blocks(result.sessions or {})

  local paths, failures = {}, {}
  for _, candidate in ipairs(candidates) do
    if
      candidate.stale
      or not live[candidate.suffix]
      or (candidate.block and blocks and not blocks[candidate.block])
    then
      paths[#paths + 1] = candidate.path
      if apply then
        local ok, remove_err = pcall(platform.remove, M, candidate.path)
        if not ok then
          failures[#failures + 1] = tostring(remove_err)
        end
      end
    end
  end
  if #failures > 0 then
    error(table.concat(failures, "\n"), 0)
  end
  return paths
end

return M
