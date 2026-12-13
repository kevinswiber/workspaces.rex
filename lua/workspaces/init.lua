-- workspaces.rex: Rex sessions opened from workspace files (<dir>/<name>.json).
local platform = require("workspaces.platform")
local M = {}
local store = require("workspaces.history")
local files = require("workspaces.files")
local layout = require("workspaces.layout")
local capture = require("workspaces.capture")
local services = require("workspaces.services")
local shells = require("workspaces.shells")
local join = require("workspaces.join")

-- Each pane starts the workspace's shell with REXWS_ variables that its hook
-- reads at startup: the history key, the reload marker to wait for, the
-- startup command, and the pane's commands.
local function workspace_windows(workspace, key, wait_for_marker)
  local first = true
  local matcher = layout.pane_commands(workspace and workspace.pane_commands)
  local windows = layout.build(workspace, function(pane)
    assert(pane.cwd == nil or type(pane.cwd) == "string", "Workspace pane cwd must be a path")
    assert(pane.label == nil or type(pane.label) == "string", "Workspace pane label must be a string")
    local cwd = files.expand_cwd(pane.cwd or (workspace and workspace.cwd))
    if not platform.absolute(cwd) or (not platform.windows and not platform.directory(cwd)) then
      error("Workspace pane directory is missing or not absolute: " .. cwd, 0)
    end

    local commands = matcher.take(pane.label)
    local startup = (first or commands) and workspace and workspace.startup
    local env = { REXWS_HISTORY = key, REXWS_WAIT = key and wait_for_marker or nil }
    if startup and startup:match("%S") then
      env.REXWS_STARTUP = startup
      if workspace.exit_with_startup then
        env.REXWS_HANDOFF = "1"
      end
    end
    if commands and #commands > 0 then
      env.REXWS_COMMANDS = tostring(#commands)
      for i, command in ipairs(commands) do
        env["REXWS_COMMAND_" .. i] = command
      end
    end
    local command, login
    command, env, login = shells.pane(store, workspace.shell, env)
    first = false
    return rex.layout.block({
      flavor = "com.superlogical.terminal.shell",
      label = pane.label,
      options = { shell = "none", cwd = cwd, command = command, env = env, login = login },
    })
  end)
  matcher.finish()
  local active_index
  local active_tab = workspace and workspace.active_tab
  if type(active_tab) == "number" then
    assert(windows[active_tab], "active_tab is outside the workspace layout: " .. active_tab)
    active_index = active_tab
  elseif active_tab then
    for i, tab in ipairs(windows) do
      if tab.window_label == active_tab then
        assert(not active_index, "active_tab must match a unique tab label: " .. active_tab)
        active_index = i
      end
    end
    assert(active_index, "No tab in the workspace is labelled " .. active_tab)
  end
  return windows, active_index or 1
end

local function check_workspace_shell(workspace)
  local shell = workspace.shell
  local path = store.shell_path(shell)
  assert(path, "Could not find " .. shell .. ". Set the plugin's " .. shell .. " option to its path.")
  if platform.windows then
    local dirs, seen = {}, {}
    layout.build(workspace, function(pane)
      local cwd = files.expand_cwd(pane.cwd or workspace.cwd)
      assert(platform.absolute(cwd), "Workspace directory must be absolute: " .. cwd)
      if not seen[cwd] then
        dirs[#dirs + 1] = cwd
        seen[cwd] = true
      end
      return {}
    end)
    return platform.prepare(store.state, dirs)
  else
    store.exec({ "/bin/test", "-x", path })
  end
end

local function open_workspace_tab(id, spec, focus)
  local tab, err = rex.call("session.new_window", {
    session_id = id,
    window_label = spec.window_label,
    layout = spec.layout,
    focus = focus,
  })
  if not tab then
    error(err, 0)
  end
  for _, floating in ipairs(spec.floating or {}) do
    local layer, layer_err = rex.call("session.new_layer", {
      session_id = id,
      window_id = tab.window_id,
      bounds = floating.bounds,
      layout = floating.layout,
      focus = focus,
    })
    if not layer then
      rex.call("session.close_window", { session_id = id, window_id = tab.window_id })
      error(layer_err, 0)
    end
    -- The front floating pane gets focus when its tab is selected.
    tab.focus_block_id = layer.block_ids[1]
    for _, block in ipairs(layer.block_ids) do
      tab.block_ids[#tab.block_ids + 1] = block
    end
  end
  return tab
end

-- Starts isolated history for a workspace that asks for it, seeded from its
-- workspace file. Returns the history key, or nil for shared history.
local function start_history(id, workspace, fresh, prepared)
  if workspace.history.mode ~= "isolated" then
    return nil
  end
  local key = fresh and store.fresh_key(id) or store.start(id, prepared)
  return key, capture.prepare_history(store, key, workspace.history, workspace.shell, prepared)
end

local function create_workspace_session(ctx, workspace)
  local prepared = check_workspace_shell(workspace)
  store.watch(prepared)
  local session, err = rex.call("session.create", { label = workspace.title })
  if not session then
    error(err, 0)
  end
  local id = session.session_id
  local ok, window = pcall(function()
    local attached, attach_err = rex.call("session.attach", { session_id = id })
    if not attached then
      error(attach_err, 0)
    end
    store.record_workspace(id, workspace)
    local history_key, times = start_history(id, workspace, false, prepared)
    if times then
      store.record_workspace(id, workspace, times)
    end
    local windows, active_index = workspace_windows(workspace, history_key)
    local selected
    for i, spec in ipairs(windows) do
      local window = open_workspace_tab(id, spec, i == active_index)
      if i == active_index then
        selected = window
      end
    end
    return selected
  end)
  if not ok then
    rex.call("session.attach", { session_id = id })
    rex.call("session.destroy", { session_id = id })
    store.stop(id)
    store.remove_record(id)
    error(window, 0)
  end
  if ctx.client_id and (ctx.origin == "palette" or ctx.origin == "key") then
    rex.client.queue("session.select", { session_id = id, window_id = window.window_id })
  end
  return { session_id = id, window_id = window.window_id, block_ids = window.block_ids, workspace = workspace.name }
end

local function session_workspace(id)
  local name = store.workspace_for_session(id)
  if not name then
    error("This session was not opened from a workspace.", 0)
  end
  for _, workspace in ipairs(files.load(store)) do
    if workspace.name == name then
      return workspace
    end
  end
  error("Could not find the original workspace: " .. name, 0)
end

local function session_view(id)
  local view, err = rex.call("session.view", { session_id = id })
  if not view then
    error(err, 0)
  end
  return view
end

local function tab_members(view)
  local tabs = {}
  for _, tab in ipairs(view.windows or {}) do
    local panes = {}
    for _, layer in ipairs(tab.layers or {}) do
      for _, pane in ipairs(layer.blocks or {}) do
        panes[#panes + 1] = pane.block_id
      end
    end
    table.sort(panes)
    tabs[tab.window_id] = table.concat(panes, ",")
  end
  return tabs
end

local function check_reload_tabs(id, original, created)
  local expected = tab_members(original)
  for _, tab in ipairs(created) do
    local panes = {}
    for i, pane in ipairs(tab.block_ids) do
      panes[i] = pane
    end
    table.sort(panes)
    expected[tab.window_id] = table.concat(panes, ",")
  end
  for tab, panes in pairs(tab_members(session_view(id))) do
    if expected[tab] ~= panes then
      error("Tabs or panes changed during reload. Try again.", 0)
    end
    expected[tab] = nil
  end
  if next(expected) then
    error("Tabs or panes changed during reload. Try again.", 0)
  end
end

local changing_workspace = {}
local function change_workspace(id, run)
  assert(id, "A Rex session is required")
  assert(not changing_workspace[id], "A workspace change is already running for this session.")
  changing_workspace[id] = true
  local ok, result = pcall(run)
  changing_workspace[id] = nil
  if not ok then
    error(result, 0)
  end
  return result
end

-- Rex runs the plugin here but routes session calls to the focused server.
-- Keep local files, shell commands and history on the same side as the session.
---@param spec RexAction
local function local_action(spec)
  local run = spec.run
  spec.run = function(ctx, args)
    if ctx.server ~= nil then
      error("Workspaces require a local session. Focus a local pane and try again.", 0)
    end
    return run(ctx, args)
  end
  rex.action(spec)
end

-- Options: dir, shell, executable paths (fish, zsh, bash, powershell,
-- rex_cli), and shared_history for PSReadLine inheritance.
function M.setup(opts)
  opts = opts or {}
  store.configure(opts)

  local_action({
    name = "open_workspace",
    title = "Open Workspace…",
    category = "Workspace",
    args = { workspace = "string?" },
    run = function(ctx, args)
      local workspaces = files.load(store)
      if #workspaces == 0 then
        error("Add a JSON workspace under " .. store.dir .. ".", 0)
      end
      local name = args.workspace
      if not name then
        local items = {}
        for _, workspace in ipairs(workspaces) do
          items[#items + 1] = {
            id = workspace.name,
            title = workspace.title,
            subtitle = workspace.startup,
            icon = "terminal",
          }
        end
        local choice, reason, detail = rex.ui.pick({ title = "Open Workspace", items = items })
        if not choice then
          if reason == "cancelled" then
            return
          end
          error("Could not open the workspace picker: " .. (detail or reason or "no selection"), 0)
        end
        name = choice
      end
      for _, workspace in ipairs(workspaces) do
        if workspace.name == name then
          return create_workspace_session(ctx, workspace)
        end
      end
      error("Unknown workspace: " .. name, 0)
    end,
  })

  local_action({
    name = "save_workspace_layout",
    title = "Save Layout to Workspace…",
    category = "Workspace",
    args = { workspace = "string?" },
    run = function(ctx, args)
      local name, must_be_new = capture.name(store, files, ctx.session_id, args.workspace)
      if not name then
        return
      end
      local target = capture.target(store, files, name, must_be_new)
      target.value.windows = layout.capture(ctx.session_id)
      capture.write(store, target)
      return { workspace = name, windows = #target.value.windows, path = target.path }
    end,
  })

  local_action({
    name = "save_workspace_history",
    title = "Save History to Workspace…",
    category = "Workspace",
    args = { workspace = "string?" },
    run = function(ctx, args)
      local name, must_be_new = capture.name(store, files, ctx.session_id, args.workspace)
      if not name then
        return
      end
      local target = capture.target(store, files, name, must_be_new)
      local saved = target.value.history
      if saved ~= nil and (type(saved) ~= "table" or saved[1] ~= nil) then
        error(name .. ' has an old history array. Change it to {"mode": "isolated", "seed": [...]} first.', 0)
      end
      saved = saved or {}
      if saved.mode == "shared" then
        error(name .. ' uses shared history. Set history.mode to "isolated" before saving commands to it.', 0)
      end
      local seed = {}
      if type(saved.seed) == "table" then
        for _, command in ipairs(saved.seed) do
          if type(command) == "string" then
            seed[#seed + 1] = command
          end
        end
      end
      local history = capture.pick_history(store, ctx.session_id, seed)
      if not history then
        return
      end
      -- An empty Lua table would be written as {} rather than [], so drop an emptied seed.
      saved.mode = "isolated"
      saved.seed = #history > 0 and history or nil
      target.value.history = saved
      capture.write(store, target)
      return { workspace = name, commands = #history, path = target.path }
    end,
  })

  local_action({
    name = "workspace_info",
    title = "Show Workspace",
    category = "Workspace",
    run = function(ctx)
      local record = store.record(ctx.session_id)
      local history_active = store.active(ctx.session_id) ~= nil
      local message = record and record.name or "No workspace recorded."
      if ctx.origin == "palette" or ctx.origin == "key" then
        local _, reason, detail = rex.ui.pick({
          title = "Workspace",
          items = { { id = "done", title = message } },
        })
        if reason and reason ~= "cancelled" then
          error("Could not show the workspace: " .. (detail or reason), 0)
        end
      end
      return {
        session_id = ctx.session_id,
        workspace = record and record.name,
        history_mode = record and record.history_mode,
        history_active = history_active,
        message = message,
      }
    end,
  })

  local_action({
    name = "workspace_join",
    title = "Join Workspace…",
    description = "Use a running workspace's history and startup in this pane.",
    category = "Workspace",
    args = { workspace = "string?" },
    run = function(ctx, args)
      local block_id = ctx.block_id
      join.file_name(block_id)
      local candidates = join.candidates(store)
      if #candidates == 0 then
        error("No workspace session is running.", 0)
      end
      local target
      if args.workspace then
        target = join.choose(candidates, args.workspace)
      else
        local items = {}
        for _, candidate in ipairs(candidates) do
          items[#items + 1] = {
            id = candidate.key,
            title = candidate.name,
            subtitle = candidate.label or candidate.cwd,
            icon = "terminal",
          }
        end
        local choice, reason, detail = rex.ui.pick({ title = "Join Workspace", items = items })
        if not choice then
          if reason == "cancelled" then
            return
          end
          error("Could not open the workspace picker: " .. (detail or reason or "no selection"), 0)
        end
        for _, candidate in ipairs(candidates) do
          if candidate.key == choice then
            target = candidate
          end
        end
        if not target then
          error("That workspace session has closed.", 0)
        end
      end
      join.check(target, ctx.session_id)
      store.watch()
      join.write(store, block_id, target.key)
      local entered = join.press_enter(block_id)
      return {
        workspace = target.name,
        session_id = target.session_id,
        block_id = block_id,
        entered = entered,
        message = entered and ("The pane joined " .. target.name .. ".")
          or ("The pane is busy. It joins " .. target.name .. " at its next prompt. Press Enter in it."),
      }
    end,
  })

  local_action({
    name = "workspace_leave",
    title = "Leave Workspace",
    description = "Stop using a joined workspace in this pane.",
    category = "Workspace",
    run = function(ctx)
      local block_id = ctx.block_id
      local key = join.read(store, block_id)
      join.remove(store, block_id)
      if not key then
        return { block_id = block_id, left = false, entered = false, message = "This pane hasn't joined a workspace." }
      end
      local entered = join.press_enter(block_id)
      return {
        block_id = block_id,
        left = true,
        entered = entered,
        message = entered and "The pane left the workspace."
          or "The pane is busy. It leaves the workspace at its next prompt. Press Enter in it.",
      }
    end,
  })

  local_action({
    name = "workspace_isolate_history",
    title = "Isolate Session History",
    description = "Use isolated shell history in this session.",
    category = "Workspace",
    run = function(ctx)
      change_workspace(ctx.session_id, function()
        store.watch()
        store.start(ctx.session_id)
      end)
      return { message = "History is isolated. Panes switch at their next prompt." }
    end,
  })

  local_action({
    name = "workspace_share_history",
    title = "Use Shared History",
    description = "Restore the panes' previous shell history in this session.",
    category = "Workspace",
    run = function(ctx)
      change_workspace(ctx.session_id, function()
        store.stop(ctx.session_id)
      end)
      return { message = "Panes restore their previous history at the next prompt." }
    end,
  })

  local_action({
    name = "reset_workspace_history",
    title = "Reset History from Workspace",
    description = "Seed fresh shell history from the original workspace. Open tabs and panes keep running.",
    category = "Workspace",
    run = function(ctx)
      local id = ctx.session_id
      local workspace = session_workspace(id)
      if workspace.history.mode ~= "isolated" then
        error(workspace.title .. ' uses shared history. Set history.mode to "isolated" to seed it.', 0)
      end
      return change_workspace(id, function()
        local previous = store.active(id)
        store.watch()
        local key, times = start_history(id, workspace, true)
        session_view(id)
        store.replace_history(id, previous, key)
        store.record_workspace(id, workspace, times)
        return {
          workspace = workspace.name,
          commands = #workspace.history.seed,
          message = "Panes switch to the workspace history at their next prompt.",
        }
      end)
    end,
  })

  local_action({
    name = "reload_workspace",
    title = "Reload Workspace…",
    description = "Replace this session's tabs with the workspace layout and rerun startup.",
    category = "Workspace",
    run = function(ctx)
      local id = ctx.session_id
      local workspace = session_workspace(id)
      local original = session_view(id)
      local choice, reason, detail = rex.ui.pick({
        title = "Reload " .. workspace.title .. "?",
        items = {
          { id = "cancel", title = "Cancel" },
          {
            id = "reload",
            title = "Replace Tabs and Reload",
            subtitle = "Close the current tabs and stop the programs running in them.",
          },
        },
      })
      if not choice and reason ~= "cancelled" then
        error(detail or reason or "Could not show reload confirmation.", 0)
      end
      if choice ~= "reload" then
        return
      end

      return change_workspace(id, function()
        local previous = store.active(id)
        local prepared = check_workspace_shell(workspace)
        store.watch(prepared)
        -- Validate the layout before seeding, so a bad workspace leaves no history behind.
        local isolated = workspace.history.mode == "isolated"
        local key = isolated and store.fresh_key(id, prepared) or nil
        local specs, active_index = workspace_windows(workspace, key, store.marker(id))
        local times = key and capture.prepare_history(store, key, workspace.history, workspace.shell, prepared)

        local created = {}
        local ok, reload_err = pcall(function()
          check_reload_tabs(id, original, created)
          for _, spec in ipairs(specs) do
            created[#created + 1] = open_workspace_tab(id, spec, false)
          end
          check_reload_tabs(id, original, created)
          store.replace_history(id, previous, key)
          store.record_workspace(id, workspace, times)
        end)
        if not ok then
          if store.active(id) == key and key ~= previous then
            store.replace_history(id, key, previous)
          end
          for _, tab in ipairs(created) do
            rex.call("session.close_window", { session_id = id, window_id = tab.window_id })
          end
          error(reload_err, 0)
        end

        local errors = {}
        for _, tab in ipairs(original.windows or {}) do
          local closed, err = rex.call("session.close_window", { session_id = id, window_id = tab.window_id })
          if not closed then
            errors[#errors + 1] = err
          end
        end
        local window_id = created[active_index].window_id
        local focused, focus_err = rex.call("session.focus_window", { session_id = id, window_id = window_id })
        if focused and created[active_index].focus_block_id then
          focused, focus_err = rex.call("session.focus_block", {
            session_id = id,
            block_id = created[active_index].focus_block_id,
          })
        end
        if not focused then
          errors[#errors + 1] = focus_err
        end
        if #errors > 0 then
          error("Replacement tabs were opened, but Rex could not finish reloading: " .. table.concat(errors, "; "), 0)
        end
        return { session_id = id, workspace = workspace.name, window_id = window_id, tabs = #created }
      end)
    end,
  })

  local_action({
    name = "resume_workspace_services",
    title = "Resume Workspace Services",
    description = "Restart missing workspace services in their existing panes.",
    category = "Workspace",
    run = function(ctx)
      local id = ctx.session_id
      local result = change_workspace(id, function()
        local workspace = session_workspace(id)
        return {
          workspace = workspace.name,
          services = services.resume(workspace, session_view(id)),
        }
      end)
      if ctx.origin == "palette" or ctx.origin == "key" then
        local items = {}
        for i, service in ipairs(result.services) do
          items[i] = { id = tostring(i), title = service.pane, subtitle = service.status }
        end
        rex.ui.pick({ title = "Resume Workspace Services", items = items })
      end
      return result
    end,
  })

  local_action({
    name = "workspace_ensure_history_watcher",
    title = "Start Workspace History Cleanup Watcher",
    category = "Workspace",
    run = function(ctx)
      if ctx.session_id and (store.active(ctx.session_id) or store.record(ctx.session_id)) then
        store.watch()
      end
    end,
  })

  local_action({
    name = "workspace_clean_history",
    title = "Preview Workspace History Cleanup",
    category = "Workspace",
    args = { apply = "boolean?" },
    run = function(_, args)
      local apply = args.apply == true
      return { applied = apply, files = store.cleanup(apply) }
    end,
  })
end

return M
