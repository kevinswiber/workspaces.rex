local M = {}

local function read_optional(path)
  local file, err = io.open(path, "r")
  if not file then
    if err and err:find("no such file or directory", 1, true) then return nil end
    error(err, 0)
  end
  local content, read_err = file:read("*a")
  file:close()
  if not content then error(read_err, 0) end
  return content
end

local function check_reply(value, reason, detail)
  if value ~= nil or reason == "cancelled" then return value end
  error("Could not open the workspace picker: " .. (detail or reason or "no selection"), 0)
end

function M.name(store, files, id, requested)
  if requested then return requested end
  local original = store.workspace_for_session(id)
  local items = {}
  for _, workspace in ipairs(files.load(store)) do
    local item = { id = workspace.name, title = "Update " .. workspace.title }
    if workspace.name == original then
      item.subtitle = "Workspace that launched this session"
      table.insert(items, 1, item)
    else
      items[#items + 1] = item
    end
  end

  -- The new-workspace choice uses a slash, which cannot occur in a workspace file name.
  local new = "/new"
  items[#items + 1] = { id = new, title = "Save as New Workspace…", icon = "plus" }
  local name = check_reply(rex.ui.pick { title = "Save to Workspace", items = items })
  if name ~= new then return name end

  name = check_reply(rex.ui.input { title = "New Workspace Name", placeholder = "my-workspace", confirm = "Create Workspace" })
  return name, true
end

local function workspace_path(dir, name)
  assert(type(name) == "string" and name ~= "" and not name:find("[/%c]"),
    "Use a workspace name without slashes or control characters")
  return dir .. "/" .. name .. ".json"
end

function M.target(store, files, name, must_be_new)
  local dir = files.directory(store)
  local path = workspace_path(dir, name)
  local original = read_optional(path)
  if must_be_new and original ~= nil then error("A workspace named " .. name .. " already exists.", 0) end
  return {
    dir = dir, path = path, original = original,
    value = original and files.decode(original, path) or {},
  }
end

function M.write(store, target)
  local json, err = rex.json.encode(target.value, { indent = true })
  if not json then error(err, 0) end
  store.exec({ "/bin/mkdir", "-p", target.dir })
  local tmp = store.exec({ "/usr/bin/mktemp", target.dir .. "/.workspace.XXXXXX" }):gsub("\n$", "")
  local ok, write_err = pcall(function()
    local file = assert(io.open(tmp, "w"))
    local written, err = file:write(json, "\n")
    local closed, close_err = file:close()
    assert(written and closed, err or close_err)
    if target.original == nil then
      store.exec({ "/bin/ln", tmp, target.path })
    else
      assert(read_optional(target.path) == target.original, "The workspace file changed while it was open. Try saving again.")
      assert(os.rename(tmp, target.path))
    end
  end)
  os.remove(tmp)
  if not ok then error(write_err, 0) end
end

local function fish_history(store, key, script, args)
  local command = { store.fish, "--no-config", "-c", script, "--" }
  for _, arg in ipairs(args or {}) do command[#command + 1] = arg end
  local result, err = rex.exec(command, {
    env = { fish_history = key, XDG_DATA_HOME = store.data:sub(1, -6) },
    timeout = 5,
    text = false,
  })
  if not result or not result.ok then
    error(err or (result and result.stderr ~= "" and result.stderr) or "Fish could not read or seed workspace history.", 0)
  end
  return result.stdout
end

function M.seed_history(store, key, commands)
  if not commands or #commands == 0 then return end
  local reversed = {}
  for i = #commands, 1, -1 do reversed[#reversed + 1] = commands[i] end
  fish_history(store, key, [[
    builtin history append -- $argv; or exit 1
    builtin history save; or exit 1
    # Fish can give newly appended entries a timestamp one second ahead.
    set -l seeded_at (builtin history search --max 1 --show-time='%s ' | string match -r '^[0-9]+' | head -n 1)
    if set -q seeded_at[1]
      while test (command date +%s) -le "$seeded_at"
        command sleep 0.1
      end
    end
  ]], reversed)
end

-- Prepares a new isolated history: a copy of the shared fish history when the
-- workspace inherits it, then the seed. Returns the times that separate
-- inherited, seeded, and session commands.
function M.prepare_history(store, key, history)
  local started = os.time()
  if history.inherit then
    local shared = store.data .. "/fish_history"
    local exists = rex.exec({ "/bin/test", "-f", shared })
    if exists and exists.ok then
      store.exec({ "/bin/cp", shared, store.data .. "/" .. key .. "_history" })
    end
  end
  M.seed_history(store, key, history.seed)
  return { history_started = started, history_seeded = os.time() }
end

function M.pick_history(store, id)
  local key = store.active(id)
  if not key then error("Isolate this session's history before saving it.", 0) end
  local record = store.record(id) or {}
  local started, seeded = record.history_started, record.history_seeded

  local output = fish_history(store, key, "builtin history search --null --max 200 --show-time='%s '")
  local groups = { {}, {}, {} }
  for entry in output:gmatch("[^%z]+") do
    local time, command = entry:match("^(%d+) (.*)$")
    time = tonumber(time)
    command = command or entry
    local group, subtitle = 1, nil
    if time and seeded and time < seeded then
      if started and time < started then
        group, subtitle = 3, "Inherited from shared history"
      else
        group, subtitle = 2, "From the workspace seed"
      end
    end
    table.insert(groups[group], { command = command, subtitle = subtitle })
  end
  -- Commands from this session come first, then the seed, then inherited history.
  local commands, items = {}, {}
  for _, group in ipairs(groups) do
    for _, entry in ipairs(group) do
      commands[#commands + 1] = entry.command
      items[#items + 1] = { id = tostring(#commands), title = entry.command:gsub("\n", " ↵ "), subtitle = entry.subtitle }
    end
  end
  if #items == 0 then error("This session has no saved history yet.", 0) end

  local chosen = check_reply(rex.ui.pick {
    title = "Choose Commands to Save",
    placeholder = "Filter commands",
    items = items,
    multiple = true,
    confirm = "Save Selected History",
  })
  if not chosen or #chosen == 0 then return nil end
  local history = {}
  for _, index in ipairs(chosen) do
    history[#history + 1] = assert(commands[tonumber(index)], "Unknown history entry")
  end
  return history
end

return M
