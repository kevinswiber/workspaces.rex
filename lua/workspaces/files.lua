local M = {}
local services = require("workspaces.services")
local util = require("workspaces.util")

local platform = require("workspaces.platform")
local function read_file(path)
  local file, err = io.open(path, "r")
  if not file then
    error(err, 0)
  end
  local text, read_err = file:read("*a")
  file:close()
  if not text then
    error(path .. ": " .. tostring(read_err), 0)
  end
  return text
end

function M.decode(text, path)
  local workspace, err = rex.json.decode(text)
  if type(workspace) ~= "table" or not text:match("^%s*{") then
    error(path .. ": " .. (err or "expected a JSON object"), 0)
  end
  return workspace
end

M.expand_cwd = platform.expand

local shells = { fish = true, zsh = true, bash = true }

if platform.windows then
  shells = { powershell = true }
end
local function read_workspace(store, path, name, history_path)
  local workspace = M.decode(read_file(path), path)

  local function check(condition, message)
    if not condition then
      error(path .. ": " .. message, 0)
    end
  end

  workspace.name = name
  check(workspace.title == nil or type(workspace.title) == "string", "title must be a string")
  local active_tab = workspace.active_tab
  check(
    active_tab == nil
      or type(active_tab) == "string"
      or (type(active_tab) == "number" and active_tab >= 1 and active_tab % 1 == 0),
    "active_tab must be a tab label or a positive tab number"
  )
  check(workspace.cwd == nil or type(workspace.cwd) == "string", "cwd must be a string")
  check(workspace.startup == nil or type(workspace.startup) == "string", "startup must be a string")
  check(
    workspace.shell == nil or shells[workspace.shell],
    platform.windows and "shell must be powershell on Windows" or 'shell must be "fish", "zsh", or "bash"'
  )
  workspace.shell = workspace.shell or store.shell or "fish"
  check(
    workspace.exit_with_startup == nil or type(workspace.exit_with_startup) == "boolean",
    "exit_with_startup must be a boolean"
  )
  check(
    workspace.startup_in_new_panes == nil or type(workspace.startup_in_new_panes) == "boolean",
    "startup_in_new_panes must be a boolean"
  )
  check(
    not workspace.exit_with_startup or (workspace.startup and workspace.startup:match("%S")),
    "exit_with_startup requires a startup command"
  )
  check(
    not workspace.startup_in_new_panes or (workspace.startup and workspace.startup:match("%S")),
    "startup_in_new_panes requires a startup command"
  )
  services.validate(workspace.resume_services, path)
  if workspace.pane_commands ~= nil then
    check(type(workspace.pane_commands) == "table", "pane_commands must be an object keyed by pane label")
    for label, commands in pairs(workspace.pane_commands) do
      check(type(label) == "string" and label:match("%S"), "pane_commands keys must be pane labels")
      check(type(commands) == "table", "pane_commands entries must be command arrays")
      for index, command in pairs(commands) do
        check(
          type(index) == "number"
            and index >= 1
            and index <= #commands
            and type(command) == "string"
            and command:match("%S")
            and not util.has_nul(command),
          "pane_commands entries must be nonempty command strings"
        )
      end
    end
  end

  workspace.title = workspace.title or name
  workspace.cwd = M.expand_cwd(workspace.cwd)
  check(platform.absolute(workspace.cwd), "cwd must be an absolute path or start with ~/")

  local history = workspace.history
  if history == nil then
    history = {}
  end
  check(type(history) == "table", "history must be an object")
  check(
    history[1] == nil,
    'history is now an object: {"mode": "isolated", "seed": [...]}. Move the commands into seed.'
  )
  for key in pairs(history) do
    check(key == "mode" or key == "inherit" or key == "seed", "history has an unknown field: " .. tostring(key))
  end
  history.mode = history.mode or "shared"
  check(history.mode == "shared" or history.mode == "isolated", 'history.mode must be "shared" or "isolated"')
  local isolated = history.mode == "isolated"
  check(history.inherit == nil or type(history.inherit) == "boolean", "history.inherit must be a boolean")
  check(isolated or history.inherit == nil, 'history.inherit requires "mode": "isolated"')
  history.inherit = history.inherit == true
  if history.seed ~= nil then
    check(isolated, 'history.seed requires "mode": "isolated"')
    check(type(history.seed) == "table", "history.seed must be an array of command strings")
    for index, command in pairs(history.seed) do
      check(
        type(index) == "number" and index >= 1 and index <= #history.seed and type(command) == "string",
        "history.seed must be an array of command strings"
      )
    end
  elseif history_path then
    check(isolated, name .. '.history.txt requires "mode": "isolated" in history')
    history.seed = {}
    for line in read_file(history_path):gmatch("[^\n]+") do
      local command = line:gsub("\r$", "")
      if command:match("%S") then
        history.seed[#history.seed + 1] = command
      end
    end
  end
  history.seed = history.seed or {}
  workspace.history = history
  return workspace
end

function M.directory(store)
  return store.dir
end

function M.load(store)
  local dir = M.directory(store)
  local listing
  if platform.windows then
    listing = table.concat(platform.list_files({ dir })[dir], "\0")
  else
    local exists = rex.exec({ "/bin/test", "-d", dir })
    if not exists or not exists.ok then
      return {}
    end

    listing = store.exec({
      "/usr/bin/find",
      dir,
      "-maxdepth",
      "1",
      "-type",
      "f",
      "(",
      "-name",
      "*.json",
      "-o",
      "-name",
      "*.history.txt",
      ")",
      "-print0",
    })
  end
  local files, json = {}, {}
  for _, path in ipairs(util.split_nul(listing)) do
    files[path] = true
    if path:sub(-5) == ".json" then
      json[#json + 1] = path
    end
  end
  table.sort(json)

  local workspaces = {}
  for _, path in ipairs(json) do
    local name = path:match("/([^/]+)%.json$")
    if not name then
      error(path .. ": workspace filename needs a name before .json", 0)
    end
    local sidecar = dir .. "/" .. name .. ".history.txt"
    workspaces[#workspaces + 1] = read_workspace(store, path, name, files[sidecar] and sidecar)
  end
  return workspaces
end

return M
