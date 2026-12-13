local platform = require("workspaces.platform")
local M = {}
local shell = "com.superlogical.terminal.shell"
local terminal = "com.superlogical.terminal"

local function split_fields(split)
  assert(
    type(split) == "table" and (split.direction == "horizontal" or split.direction == "vertical"),
    "Workspace splits require a horizontal or vertical direction"
  )
  assert(
    type(split.ratio) == "number" and split.ratio > 0 and split.ratio < 1,
    "Workspace split ratios must be between 0 and 1"
  )
  return { direction = split.direction, ratio = split.ratio }
end

local function check_bounds(bounds)
  assert(type(bounds) == "table" and #bounds == 4, "Floating panes require bounds as [x, y, width, height]")
  for _, value in ipairs(bounds) do
    assert(type(value) == "number" and value >= 0 and value <= 1, "Floating pane bounds must be between 0 and 1")
  end
  local x, y, width, height = bounds[1], bounds[2], bounds[3], bounds[4]
  assert(
    width > 0 and height > 0 and x + width <= 1.000001 and y + height <= 1.000001,
    "Floating pane bounds must fit inside the tab"
  )
  return { x, y, width, height }
end

function M.build(workspace, make_pane)
  if not workspace or workspace.windows == nil then
    return { { layout = make_pane({}) } }
  end
  assert(type(workspace.windows) == "table" and #workspace.windows > 0, "Workspace windows must be a nonempty array")

  local function build_node(node)
    assert(
      type(node) == "table" and ((node.pane ~= nil) ~= (node.split ~= nil)),
      "Each workspace layout node requires a pane or a split"
    )
    if node.pane then
      assert(type(node.pane) == "table", "Workspace pane must be an object")
      return make_pane(node.pane)
    end
    local split = split_fields(node.split)
    split.before = build_node(node.split.before)
    split.after = build_node(node.split.after)
    return { split = split }
  end

  local windows = {}
  for i, window in ipairs(workspace.windows) do
    assert(
      type(window) == "table" and (window.label == nil or type(window.label) == "string"),
      "Workspace window labels must be strings"
    )
    windows[i] = { window_label = window.label, layout = build_node(window.layout), floating = {} }
    assert(window.floating == nil or type(window.floating) == "table", "Workspace window floating must be an array")
    for j, layer in ipairs(window.floating or {}) do
      assert(type(layer) == "table", "Workspace floating entries must be objects")
      windows[i].floating[j] = { bounds = check_bounds(layer.bounds), layout = build_node(layer.layout) }
    end
  end
  return windows
end

-- Matches a workspace's pane_commands to the panes the layout builds. take
-- returns the commands for a pane label and rejects a label used twice; finish
-- rejects pane_commands keys that matched no pane. A pane with no label is
-- named "shell".
function M.pane_commands(pane_commands)
  local matcher, matched = {}, {}
  pane_commands = pane_commands or {}
  function matcher.take(label)
    label = label or "shell"
    local commands = pane_commands[label]
    if commands then
      assert(not matched[label], "Pane commands require a unique pane label: " .. label)
      matched[label] = true
    end
    return commands
  end
  function matcher.finish()
    local unmatched = {}
    for label in pairs(pane_commands) do
      if not matched[label] then
        unmatched[#unmatched + 1] = label
      end
    end
    table.sort(unmatched)
    assert(#unmatched == 0, "No pane in the workspace is labelled " .. (unmatched[1] or ""))
  end
  return matcher
end

local function pane_cwd(id)
  local process = rex.block.call(terminal, "process", { block_id = id })
  local cwd = process and process.foreground and process.foreground.cwd
  if not cwd then
    local result = rex.block.call(terminal, "pwd", { block_id = id })
    cwd = result and result.pwd
    if cwd and cwd:sub(1, 7) == "file://" then
      cwd = cwd:match("^file://[^/]*(/.*)$")
      if cwd then
        cwd = cwd:gsub("%%(%x%x)", function(hex)
          return string.char(tonumber(hex, 16))
        end)
      end
    end
  end
  if not cwd then
    -- Some programs hide their shell's directory but report where they started.
    local result = rex.block.call(terminal, "program_resume_records", { block_id = id })
    for _, record in ipairs(result and result.records or {}) do
      if record.chosen then
        cwd = record.cwd
      end
    end
  end
  if cwd and platform.windows then
    cwd = platform.normalize(cwd):gsub("^/(%a:/)", "%1")
  end
  assert(cwd and platform.absolute(cwd), "Could not read the working directory of pane " .. id)
  local home = platform.home()
  if cwd == home or cwd:sub(1, #home + 1) == home .. "/" then
    return "~" .. cwd:sub(#home + 1)
  end
  return cwd
end

function M.capture(id)
  local status, status_err = rex.call("server.status")
  if not status then
    error(status_err, 0)
  end
  local view, view_err = rex.call("session.view", { session_id = id })
  if not view then
    error(view_err, 0)
  end

  local windows = {}
  for i, window in ipairs(view.windows or {}) do
    local blocks = {}
    for _, layer in ipairs(window.layers or {}) do
      for _, block in ipairs(layer.blocks or {}) do
        blocks[block.block_id] = block
      end
    end

    local function capture_node(node)
      if node.split then
        local split = split_fields(node.split)
        split.before = capture_node(node.split.before)
        split.after = capture_node(node.split.after)
        return { split = split }
      end
      local block = blocks[node.block_id]
      assert(
        block and block.flavor == shell and block.host_id == status.host_id,
        "Save Layout supports local shell panes"
      )
      return { pane = { label = block.label, cwd = pane_cwd(block.block_id) } }
    end

    local saved = { label = window.label }
    for _, layer in ipairs(window.layers or {}) do
      assert(layer.layout, "Could not read the layout of tab " .. i)
      if layer.kind == "tiled" then
        saved.layout = capture_node(layer.layout)
      else
        assert(layer.kind == "floating", "Save Layout supports tiled and floating terminal panes")
        saved.floating = saved.floating or {}
        table.insert(saved.floating, { bounds = check_bounds(layer.bounds), layout = capture_node(layer.layout) })
      end
    end
    assert(saved.layout, "Save Layout requires a tiled pane in every tab")
    windows[i] = saved
  end
  assert(#windows > 0, "This session has no tabs to save")
  return windows
end

return M
