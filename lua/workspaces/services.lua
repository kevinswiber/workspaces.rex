local platform = require("workspaces.platform")
local M = {}
local shells = require("workspaces.shells")
local util = require("workspaces.util")
local terminal = "com.superlogical.terminal"
local shell = terminal .. ".shell"

function M.validate(services, path)
  if services == nil then
    return
  end
  local function check(condition, message)
    if not condition then
      error(path .. ": " .. message, 0)
    end
  end
  check(type(services) == "table" and #services > 0, "resume_services must be a nonempty array")
  local labels, ports = {}, {}
  for index, service in pairs(services) do
    check(
      type(index) == "number" and index >= 1 and index <= #services and type(service) == "table",
      "resume_services entries must be objects"
    )
    check(type(service.pane) == "string" and service.pane:match("%S"), "resume_services requires a pane label")
    check(service.job == nil, "resume_services no longer supports job. Use command.")
    check(
      type(service.command) == "string" and service.command:match("%S") and not util.has_nul(service.command),
      "resume_services requires a command"
    )
    check(
      type(service.port) == "number" and service.port % 1 == 0 and service.port >= 1 and service.port <= 65535,
      "resume_services requires a TCP port"
    )
    check(
      type(service.process) == "string" and service.process:match("^[%w_.-]+$"),
      "resume_services requires the expected listener's executable name"
    )
    check(not labels[service.pane] and not ports[service.port], "resume_services pane labels and ports must be unique")
    labels[service.pane], ports[service.port] = true, true
    if service.environment ~= nil then
      check(type(service.environment) == "table", "resume_services environment must be an object")
      for name, value in pairs(service.environment) do
        check(
          type(name) == "string" and name:match("^[%a_][%w_]*$") and type(value) == "string" and not util.has_nul(value),
          "resume_services environment must map names to strings"
        )
      end
    end
  end
end

local function panes_by_label(view, host)
  local panes = {}
  for _, tab in ipairs(view.windows or {}) do
    for _, layer in ipairs(tab.layers or {}) do
      for _, pane in ipairs(layer.blocks or {}) do
        if pane.label and pane.flavor == shell and pane.host_id == host then
          panes[pane.label] = panes[pane.label] == nil and pane.block_id or false
        end
      end
    end
  end
  return panes
end

local function listeners(port)
  if platform.windows then
    -- A failed TCP query cannot establish that a port is free.
    local ok, text = pcall(
      platform.run,
      [[
      $filter = "State = 2 AND LocalPort = " + [int]$env:REXWS_PATH
      Get-CimInstance -Namespace root/StandardCimv2 -ClassName MSFT_NetTCPConnection -Filter $filter -ErrorAction Stop |
        ForEach-Object {
          $owner = Get-Process -Id $_.OwningProcess -ErrorAction Stop
          "$($owner.Id) $($owner.ProcessName)"
        }
    ]],
      tostring(port)
    )
    if not ok then
      return nil, text
    end
    local owners = {}
    for line in text:gmatch("[^\r\n]+") do
      local pid, name = line:match("^(%d+) (.+)$")
      if not pid then
        return nil, "Invalid TCP listener"
      end
      owners[tonumber(pid)] = name
    end
    return owners
  end
  local result, err = rex.exec({
    "/usr/sbin/lsof",
    "-nP",
    "-iTCP:" .. port,
    "-sTCP:LISTEN",
    "-Fpc",
  }, { timeout = 3 })
  if not result then
    return nil, err
  end
  if not result.ok and (result.code ~= 1 or result.stderr ~= "") then
    return nil, "Could not check port " .. port
  end
  local pid, owners = nil, {}
  for line in result.stdout:gmatch("[^\n]+") do
    if line:sub(1, 1) == "p" then
      pid = tonumber(line:sub(2))
    end
    if pid and line:sub(1, 1) == "c" then
      owners[pid] = line:sub(2)
    end
  end
  return owners
end

local function check_listener(block, service)
  local owners = listeners(service.port)
  if not owners then
    return "Could not check port " .. service.port
  end
  if not next(owners) then
    return
  end
  local owned = {}
  local ports = rex.block.call(terminal, "ports", { block_id = block })
  for _, listener in ipairs(ports and ports.ports or {}) do
    if listener.port == service.port and listener.protocol == "tcp" and listener.pid then
      owned[listener.pid] = true
    end
  end
  -- Rex's port scan can lag just after a service binds. Match the listener
  -- against the pane's foreground process group while the scan catches up.
  local process = rex.block.call(terminal, "process", { block_id = block })
  local foreground = process and process.foreground and process.foreground.pid
  if foreground and platform.windows then
    owned[foreground] = true
  elseif foreground then
    local pids = { tostring(foreground) }
    for pid in pairs(owners) do
      pids[#pids + 1] = tostring(pid)
    end
    local result = rex.exec({ "/bin/ps", "-o", "pid=,pgid=", "-p", table.concat(pids, ",") }, { timeout = 1 })
    local groups = {}
    if result and result.ok then
      for pid, group in result.stdout:gmatch("(%d+)%s+(%d+)") do
        groups[tonumber(pid)] = group
      end
    end
    local foreground_group = groups[foreground]
    for pid in pairs(owners) do
      if pid == foreground or (foreground_group and groups[pid] == foreground_group) then
        owned[pid] = true
      end
    end
  end
  local conflicts = {}
  for pid, name in pairs(owners) do
    local matches = name == service.process
    if platform.windows then
      matches = name:lower() == service.process:lower():gsub("%.exe$", "")
    end
    if not owned[pid] or not matches then
      conflicts[#conflicts + 1] = ("%s (PID %d)"):format(name, pid)
    end
  end
  if #conflicts == 0 then
    return "Already running on port " .. service.port
  end
  table.sort(conflicts)
  return ("Port %d is in use by %s"):format(service.port, table.concat(conflicts, ", "))
end

-- Types the service's command into its pane when the pane's shell is idle at
-- a prompt. Rex can't see text the user has typed but not run, so the command
-- is appended to it.
local function request(block, service, workspace, command)
  local listener = check_listener(block, service)
  if listener then
    return listener
  end

  local process = rex.block.call(terminal, "process", { block_id = block })
  if shells.foreground_shell(process) ~= workspace.shell then
    return "Pane is busy or is not running " .. workspace.shell
  end
  local text = shells.resume_text(workspace.shell, workspace.cwd, service.environment, command)
  -- A typed space before the paste keeps the command out of fish history, and
  -- out of zsh and bash history with hist_ignore_space or HISTCONTROL=ignorespace.
  -- Fish trims leading space from a paste into an empty command line.
  local sent, err = rex.block.call(terminal, "input", {
    block_id = block,
    parts = { { text = " " }, { paste = text }, { key = "enter" } },
  })
  if not sent then
    if tostring(err):find('method not found: "input"', 1, true) then
      return "Update the Rex server to resume services. This build lacks terminal input support."
    end
    return "Could not send the command: " .. tostring(err)
  end
  return "Resume command sent"
end

function M.resume(workspace, view)
  assert(workspace.resume_services, "This workspace has no services configured for resume.")
  local server, err = rex.call("server.status")
  if not server then
    error(err, 0)
  end
  local panes = panes_by_label(view, server.host_id)
  local results = {}
  for _, service in ipairs(workspace.resume_services) do
    local block = panes[service.pane]
    local status
    if block then
      status = request(block, service, workspace, service.command)
    elseif block == false then
      status = "More than one local terminal pane has this label"
    else
      status = "Local terminal pane not found"
    end
    results[#results + 1] = { pane = service.pane, port = service.port, status = status }
  end
  return results
end

return M
