local M = {}
local home = assert(os.getenv("HOME"))
local function xdg(name, fallback)
  local value = os.getenv(name)
  return value and value ~= "" and value or home .. fallback
end

M.state = xdg("XDG_STATE_HOME", "/.local/state") .. "/fish/rex-history"
M.data = xdg("XDG_DATA_HOME", "/.local/share") .. "/fish"
M.dir = xdg("XDG_CONFIG_HOME", "/.config") .. "/rex/workspaces"
M.rex_cli = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
M.fish = "/opt/homebrew/bin/fish"
M.resume_launcher = nil

local here = debug.getinfo(1, "S").source:gsub("^@", "")
local watch_script = here:gsub("[^/]+$", "") .. "history_watch.lua"

local function expand(path)
  if path == "~" or path:sub(1, 2) == "~/" then return home .. path:sub(2) end
  return path
end

-- Applies the plugin options that locate workspaces and the programs they run.
function M.configure(opts)
  if opts.dir then M.dir = expand(opts.dir) end
  if opts.fish then M.fish = expand(opts.fish) end
  if opts.rex_cli then M.rex_cli = expand(opts.rex_cli) end
  if opts.resume_launcher then M.resume_launcher = expand(opts.resume_launcher) end
end

function M.exec(argv)
  local result, err = rex.exec(argv, { timeout = 5 })
  if not result or not result.ok then
    error(err or result.stderr ~= "" and result.stderr or ("Command failed: " .. argv[1]), 0)
  end
  return result.stdout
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
  if not file then return nil end
  local key = file:read("*l")
  file:close()
  local prefix = M.session_key(id) .. "_"
  local token = key and key:sub(#prefix + 1)
  if key and key:sub(1, #prefix) == prefix and #token == 32 and token:match("^[%da-f]+$") then
    return key
  end
  error("Invalid Rex workspace history marker", 0)
end

function M.fresh_key(id)
  local token = M.exec({ "/usr/bin/uuidgen" }):lower():gsub("[^%da-f]", "")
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

function M.start(id)
  local active = M.active(id)
  if active then return active end
  M.exec({ "/bin/mkdir", "-p", M.state })
  local key = M.fresh_key(id)
  local pending = pending_history(id, key)
  -- A hard link publishes the fully written marker without replacing a
  -- concurrent activation. Repeated Start actions share the same history.
  local linked = rex.exec({ "/bin/ln", pending, M.marker(id) })
  M.exec({ "/bin/rm", "-f", pending })
  if linked and linked.ok then return key end
  return assert(M.active(id), "Could not publish the workspace history marker")
end

function M.replace_history(id, expected, key)
  assert(M.active(id) == expected, "Workspace history changed while the action was running. Try again.")
  if key == nil then
    if expected ~= nil then assert(os.remove(M.marker(id))) end
    return
  end
  local pending = pending_history(id, key)
  local ok, err = os.rename(pending, M.marker(id))
  if not ok then
    os.remove(pending)
    error(err, 0)
  end
end

function M.stop(id)
  M.exec({ "/bin/rm", "-f", M.marker(id) })
end

local function record_path(id)
  return M.marker(id) .. ".json"
end

-- The record says which workspace launched a session, whatever its history
-- mode. The fish hook reads its startup for new panes.
function M.record_workspace(id, workspace, extra)
  local record = { name = workspace.name, cwd = workspace.cwd, history_mode = workspace.history.mode }
  if workspace.startup_in_new_panes then
    record.startup = { cwd = workspace.cwd, command = workspace.startup, handoff = workspace.exit_with_startup == true }
  end
  for key, value in pairs(extra or {}) do record[key] = value end
  local encoded, err = rex.json.encode(record)
  if not encoded then error(err, 0) end
  local path = record_path(id)
  local file = assert(io.open(path .. ".tmp", "w"))
  assert(file:write(encoded))
  assert(file:close())
  assert(os.rename(path .. ".tmp", path))
end

function M.record(id)
  local file = io.open(record_path(id), "r")
  if not file then return nil end
  local content = file:read("*a")
  file:close()
  local record = content and rex.json.decode(content)
  if type(record) == "table" and type(record.name) == "string" then return record end
  error("Invalid workspace record for " .. id, 0)
end

function M.workspace_for_session(id)
  local record = M.record(id)
  return record and record.name
end

function M.remove_record(id)
  local path = record_path(id)
  M.exec({ "/bin/rm", "-f", path, path .. ".tmp" })
end

function M.watch()
  M.exec({ "/bin/mkdir", "-p", M.state })
  local handle, err = rex.exec.start({
    "/usr/bin/lockf", "-ks", "-t", "0", M.state .. "/history-watcher.lock",
    M.rex_cli, "--autostart=false", "do", watch_script, "--all",
  }, { detach = true, stdout = false, stderr = false })
  if not handle then error(err, 0) end
end

local function list(dir, pattern)
  -- find on a missing directory fails, so check it first.
  local result = rex.exec({ "/bin/test", "-d", dir })
  if not result or not result.ok then return {} end
  local paths = {}
  for path in M.exec({ "/usr/bin/find", dir, "-maxdepth", "1", "-type", "f", "-name", pattern }):gmatch("[^\n]+") do
    paths[#paths + 1] = path
  end
  table.sort(paths)
  return paths
end

local session_suffix = "([%da-f]+_[%da-f]+_[%da-f]+_[%da-f]+_[%da-f]+)"

-- Paths are matched by session suffix: ws_ markers and records, their history
-- files, and (for a manual cleanup) rex_ histories and leftover demo_ state
-- from before the workspace rename.
function M.cleanup(apply, destroyed)
  local candidates = {}
  local function add(path, suffix)
    if suffix and #suffix == 36 and (not destroyed or "ws_" .. suffix == destroyed) then
      candidates[#candidates + 1] = { path = path, suffix = suffix }
    end
  end
  local function add_state(prefix)
    local marker = "/" .. prefix .. session_suffix
    for _, path in ipairs(list(M.state, prefix .. "*")) do
      add(path, path:match(marker .. "$") or path:match(marker .. "%.json$") or path:match(marker .. "%.json%.tmp$")
        or path:match(marker .. "%.preset$") or path:match(marker .. "%.preset%.tmp$"))
    end
  end
  local function add_histories(prefix)
    for _, path in ipairs(list(M.data, prefix .. "*_history")) do
      local suffix, token = path:match("/" .. prefix .. session_suffix .. "_([%da-f]+)_history$")
      if token and #token == 32 then add(path, suffix) end
    end
  end

  add_state("ws_")
  add_histories("ws_")
  if not destroyed then
    add_state("demo_")
    add_histories("demo_")
    for _, path in ipairs(list(M.state, "rex_*")) do
      add(path, path:match("/rex_" .. session_suffix .. "$"))
    end
    for _, path in ipairs(list(M.data, "rex_*_history")) do
      add(path, path:match("/rex_" .. session_suffix .. "_history$"))
    end
  end
  if #candidates == 0 then return {} end
  -- Take the session snapshot after collecting files. A just-created session
  -- may publish a marker while cleanup is collecting the candidates.
  local result, err = rex.call("session.list")
  if not result then error(err, 0) end
  local live = {}
  for _, session in ipairs(result.sessions or {}) do
    local key = M.session_key(session.session_id)
    if key then live[key:sub(4)] = true end
  end

  local paths = {}
  for _, candidate in ipairs(candidates) do
    if not live[candidate.suffix] then
      paths[#paths + 1] = candidate.path
      if apply then M.exec({ "/bin/rm", "-f", candidate.path }) end
    end
  end
  return paths
end

return M
