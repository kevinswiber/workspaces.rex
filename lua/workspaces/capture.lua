local platform = require("workspaces.platform")
local M = {}
local util = require("workspaces.util")

local function read_optional(path)
  local file, err = io.open(path, "r")
  if not file then
    if platform.windows and err and err:find("cannot find", 1, true) then
      return nil
    end
    if err and err:find("no such file or directory", 1, true) then
      return nil
    end
    error(err, 0)
  end
  local content, read_err = file:read("*a")
  file:close()
  if not content then
    error(read_err, 0)
  end
  return content
end

local function check_reply(value, reason, detail)
  if value ~= nil or reason == "cancelled" then
    return value
  end
  error("Could not open the workspace picker: " .. (detail or reason or "no selection"), 0)
end

function M.name(store, files, id, requested)
  if requested then
    return requested
  end
  local original = store.workspace_for_session(id)
  local items = {}
  for _, workspace in ipairs(files.load(store)) do
    local item = { id = workspace.name, title = "Update " .. workspace.title }
    if workspace.name == original then
      item.subtitle = "Workspace that opened this session"
      table.insert(items, 1, item)
    else
      items[#items + 1] = item
    end
  end

  -- The new-workspace choice uses a slash, which cannot occur in a workspace file name.
  local new = "/new"
  items[#items + 1] = { id = new, title = "Save as New Workspace…", icon = "plus" }
  local name = check_reply(rex.ui.pick({ title = "Save to Workspace", items = items }))
  if name ~= new then
    return name
  end

  name = check_reply(
    rex.ui.input({ title = "New Workspace Name", placeholder = "my-workspace", confirm = "Create Workspace" })
  )
  return name, true
end

local function workspace_path(dir, name)
  assert(
    type(name) == "string" and name ~= "" and not name:find("[/%c]"),
    "Use a workspace name without slashes or control characters"
  )
  if platform.windows then
    local stem = name:upper():match("^[^.]*")
    assert(
      not name:find('[\\:*?"<>|]')
        and not name:match("[. ]$")
        and not ({ CON = true, PRN = true, AUX = true, NUL = true })[stem]
        and not stem:match("^COM%d$")
        and not stem:match("^LPT%d$"),
      "Invalid Windows workspace name"
    )
  end
  return dir .. "/" .. name .. ".json"
end

function M.target(store, files, name, must_be_new)
  local dir = files.directory(store)
  local path = workspace_path(dir, name)
  local original = read_optional(path)
  if must_be_new and original ~= nil then
    error("A workspace named " .. name .. " already exists.", 0)
  end
  return {
    dir = dir,
    path = path,
    original = original,
    value = original and files.decode(original, path) or {},
  }
end

function M.write(store, target)
  local json, err = rex.json.encode(target.value, { indent = true })
  if not json then
    error(err, 0)
  end
  local tmp
  if platform.windows then
    tmp = platform.normalize(platform.run(
      [[
      [void][IO.Directory]::CreateDirectory($env:REXWS_PATH)
      $path = [IO.Path]::Combine($env:REXWS_PATH,[IO.Path]::GetRandomFileName())
      [IO.File]::Open($path,'CreateNew').Dispose()
      $path]],
      target.dir
    ))
  else
    store.exec({ "/bin/mkdir", "-p", target.dir })
    tmp = store.exec({ "/usr/bin/mktemp", target.dir .. "/.workspace.XXXXXX" }):gsub("\n$", "")
  end
  local ok, write_err = pcall(function()
    local file = assert(io.open(tmp, "w"))
    local written, file_err = file:write(json, "\n")
    local closed, close_err = file:close()
    assert(written and closed, file_err or close_err)
    if target.original == nil then
      if platform.windows then
        assert(platform.publish(tmp, target.path), "Workspace already exists")
      else
        store.exec({ "/bin/ln", tmp, target.path })
      end
    else
      assert(
        read_optional(target.path) == target.original,
        "The workspace file changed while it was open. Try saving again."
      )
      assert(platform.rename(tmp, target.path))
    end
  end)
  os.remove(tmp)
  if not ok then
    error(write_err, 0)
  end
end

local function fish_history(store, key, script, args)
  local command = { store.fish, "--no-config", "-c", script, "--" }
  for _, arg in ipairs(args or {}) do
    command[#command + 1] = arg
  end
  local result, err = rex.exec(command, {
    env = { fish_history = key, XDG_DATA_HOME = store.data:sub(1, -6) },
    timeout = 5,
    text = false,
  })
  if not result or not result.ok then
    error(
      err or (result and result.stderr ~= "" and result.stderr) or "Fish could not read or seed workspace history.",
      0
    )
  end
  return result.stdout
end

local function fish_seed(store, key, commands)
  local reversed = {}
  for i = #commands, 1, -1 do
    reversed[#reversed + 1] = commands[i]
  end
  fish_history(
    store,
    key,
    [[
    builtin history append -- $argv; or exit 1
    builtin history save; or exit 1
    # Fish can give newly appended entries a timestamp one second ahead.
    set -l seeded_at (builtin history search --max 1 --show-time='%s ' | string match -r '^[0-9]+' | head -n 1)
    if set -q seeded_at[1]
      while test (command date +%s) -le "$seeded_at"
        command sleep 0.1
      end
    end
  ]],
    reversed
  )
end

-- zsh keeps bytes that it uses internally behind a 0x83 Meta byte, with bit 5
-- flipped. Encoding every byte in the Meta range this way reads back the same.
local function metafy(text)
  return (
    text:gsub("[\131-\162]", function(c)
      local b = c:byte()
      return "\131" .. string.char(b % 64 >= 32 and b - 32 or b + 32)
    end)
  )
end

local function unmetafy(text)
  return (
    text:gsub("\131(.)", function(c)
      local b = c:byte()
      return string.char(b % 64 >= 32 and b - 32 or b + 32)
    end)
  )
end

-- Formats history entries, oldest first, in a zsh or bash history file.
function M.format_entries(shell, entries)
  local lines = {}
  for _, entry in ipairs(entries) do
    if shell == "powershell" then
      lines[#lines + 1] = entry.command:gsub("\r?\n", "`\n") .. "\n"
    elseif shell == "zsh" then
      -- Extended history: ": <start>:<duration>;<command>", with each newline
      -- inside a command escaped by a backslash.
      lines[#lines + 1] = (": %d:0;%s\n"):format(entry.time, (metafy(entry.command):gsub("\n", "\\\n")))
    else
      lines[#lines + 1] = ("#%d\n%s\n"):format(entry.time, entry.command)
    end
  end
  return table.concat(lines)
end

-- Formats commands as history file entries, oldest first, so that the first
-- command is the newest entry and the first one Up recalls.
function M.format_history(shell, commands, time)
  local entries = {}
  for i = #commands, 1, -1 do
    entries[#entries + 1] = { time = time, command = commands[i] }
  end
  return M.format_entries(shell, entries)
end

-- Parses a PowerShell, zsh or bash history file into entries, oldest first. Each entry has
-- a command and, when the file records it, a time.
function M.parse_history(shell, content)
  local entries = {}
  if shell == "powershell" then
    local pending = ""
    for raw in (content .. "\n"):gmatch("([^\n]*)\n") do
      local line = raw:gsub("\r$", "")
      if line:sub(-1) == "`" then
        pending = pending .. line:sub(1, -2) .. "\n"
      else
        if pending ~= "" or line ~= "" then
          entries[#entries + 1] = { command = pending .. line }
        end
        pending = ""
      end
    end
  elseif shell == "zsh" then
    local current
    for line in content:gmatch("([^\n]*)\n?") do
      if current and current.command:sub(-1) == "\\" then
        current.command = current.command:sub(1, -2) .. "\n" .. line
      elseif line ~= "" then
        local time, command = line:match("^: (%d+):%d+;(.*)$")
        current = { time = tonumber(time), command = command or line }
        entries[#entries + 1] = current
      end
    end
    for _, entry in ipairs(entries) do
      entry.command = unmetafy(entry.command)
    end
  else
    -- With timestamps, every line up to the next "#<time>" line is part of the
    -- same command. Without them, each line is a command.
    local time, current
    for line in content:gmatch("([^\n]*)\n?") do
      local stamp = line:match("^#(%d+)$")
      if stamp then
        time, current = tonumber(stamp), nil
      elseif current and time then
        current.command = current.command .. "\n" .. line
      elseif line ~= "" then
        current = { time = time, command = line }
        entries[#entries + 1] = current
        if not time then
          current = nil
        end
      end
    end
    for _, entry in ipairs(entries) do
      entry.command = entry.command:gsub("\n+$", "")
    end
  end
  return entries
end

local function append_file(path, text)
  local file, err = io.open(path, "a")
  if not file then
    error(err, 0)
  end
  local wrote, write_err = file:write(text)
  local closed, close_err = file:close()
  if not wrote or not closed then
    error(write_err or close_err, 0)
  end
  -- History can hold secrets typed on a command line.
  if not platform.windows then
    rex.exec({ "/bin/chmod", "600", path })
  end
end

-- The history file a shell keeps when no workspace isolates it.
local function shared_history(store, shell)
  if shell == "powershell" then
    return store.shared_history
      or platform.normalize(assert(os.getenv("APPDATA")))
        .. "/Microsoft/Windows/PowerShell/PSReadLine/ConsoleHost_history.txt"
  end
  local home = platform.home()
  if shell == "fish" then
    return store.data .. "/fish_history"
  end
  if shell == "zsh" then
    local zdotdir = os.getenv("ZDOTDIR")
    return (zdotdir and zdotdir ~= "" and zdotdir or home) .. "/.zsh_history"
  end
  return home .. "/.bash_history"
end

function M.seed_history(store, key, commands, shell)
  if not commands or #commands == 0 then
    return
  end
  shell = shell or "fish"
  if shell == "fish" then
    return fish_seed(store, key, commands)
  end
  local now = os.time()
  local path = store.history_file(shell, key)
  local existing = read_optional(path)
  local separator = existing and existing ~= "" and existing:sub(-1) ~= "\n" and "\n" or ""
  append_file(path, separator .. M.format_history(shell, commands, now))
  if shell == "powershell" then
    return
  end
  -- Commands typed in the session must have a later time than the seed.
  while os.time() <= now do
    rex.exec({ "/bin/sleep", "0.1" })
  end
end

-- Prepares a new isolated history: a copy of the shell's shared history when
-- the workspace inherits it, then the seed. Returns the times that separate
-- inherited, seeded, and session commands.
function M.prepare_history(store, key, history, shell, prepared)
  shell = shell or "fish"
  local started = os.time()
  local path = store.history_file(shell, key)
  local inherited = 0
  if shell ~= "fish" and not prepared then
    store.private_dir(store.state)
    store.private_dir(store.history)
  end
  if history.inherit then
    local shared = shared_history(store, shell)
    local exists = platform.file(shared)
    if exists and shell == "fish" then
      store.exec({ "/bin/cp", shared, path })
    elseif exists then
      -- Give untimed entries a time before the session, so that the shell
      -- doesn't write them again as new and Save History labels them inherited.
      local entries = M.parse_history(shell, read_optional(shared) or "")
      inherited = #entries
      for _, entry in ipairs(entries) do
        entry.time = entry.time or started - 1
      end
      local file, err = io.open(path, "w")
      if not file then
        error(err, 0)
      end
      file:close()
      if not platform.windows then
        store.exec({ "/bin/chmod", "600", path })
      end
      append_file(path, M.format_entries(shell, entries))
    end
  end
  M.seed_history(store, key, history.seed, shell)
  if shell == "powershell" then
    return { history_key = key, inherited_count = inherited, seeded_count = #(history.seed or {}) }
  end
  return { history_started = started, history_seeded = os.time() }
end

-- Returns up to 200 commands from a history, newest first, each with its time
-- when the history recorded one.
local function read_history(store, key, shell)
  local entries = {}
  if shell == "fish" then
    local output = fish_history(store, key, "builtin history search --null --max 200 --show-time='%s '")
    for _, entry in ipairs(util.split_nul(output)) do
      local time, command = entry:match("^(%d+) (.*)$")
      entries[#entries + 1] = { time = tonumber(time), command = command or entry }
    end
    return entries
  end
  local parsed = M.parse_history(shell, read_optional(store.history_file(shell, key)) or "")
  local seen = {}
  for i = #parsed, 1, -1 do
    local entry = parsed[i]
    entry.position = i
    if not seen[entry.command] then
      seen[entry.command] = true
      entries[#entries + 1] = entry
      if #entries == 200 then
        break
      end
    end
  end
  return entries
end

-- Builds the picker's items from history entries ({ command, subtitle }, in
-- display order) and the workspace's saved seed. Commands in the seed start
-- selected. Seed commands missing from the entries are added at the end, selected.
-- Returns the items, whose ids index into the returned commands.
function M.history_items(entries, seed)
  local saved, listed = {}, {}
  for _, command in ipairs(seed or {}) do
    saved[command] = true
  end
  local commands, items = {}, {}
  local function add(command, subtitle)
    commands[#commands + 1] = command
    items[#items + 1] = {
      id = tostring(#commands),
      title = command:gsub("\n", " ↵ "),
      subtitle = subtitle,
      selected = saved[command] or nil,
    }
  end
  for _, entry in ipairs(entries) do
    listed[entry.command] = true
    add(entry.command, entry.subtitle)
  end
  for _, command in ipairs(seed or {}) do
    if not listed[command] then
      listed[command] = true
      add(command, "Saved in the workspace")
    end
  end
  return items, commands
end

-- Turns the chosen ids into the new seed: checked seed commands in seed order,
-- then other checked commands in the list's order. No duplicates.
function M.order_history(commands, chosen, seed)
  local checked = {}
  for _, id in ipairs(chosen) do
    checked[assert(commands[tonumber(id)], "Unknown history entry")] = true
  end
  local history, added = {}, {}
  local function add(command)
    if checked[command] and not added[command] then
      added[command] = true
      history[#history + 1] = command
    end
  end
  for _, command in ipairs(seed or {}) do
    add(command)
  end
  for _, command in ipairs(commands) do
    add(command)
  end
  return history
end

function M.pick_history(store, id, seed)
  local key = store.active(id)
  if not key then
    error("Isolate this session's history before saving it.", 0)
  end
  local record = store.record(id) or {}
  local started, seeded = record.history_started, record.history_seeded
  local shell = record.shell or store.shell

  local groups = { {}, {}, {} }
  for _, entry in ipairs(read_history(store, key, shell)) do
    local time, command = entry.time, entry.command
    local group, subtitle = 1, nil
    if shell == "powershell" and record.history_key == key then
      if entry.position <= record.inherited_count then
        group, subtitle = 3, "Inherited from shared history"
      elseif entry.position <= record.inherited_count + record.seeded_count then
        group, subtitle = 2, "From the workspace seed"
      end
    elseif not time and shell ~= "fish" and shell ~= "powershell" then
      -- zsh and bash write times only with extended history or HISTTIMEFORMAT,
      -- which the hooks turn on for isolated history. Untimed lines were inherited.
      group, subtitle = 3, "Inherited from shared history"
    elseif time and seeded and time < seeded then
      if started and time < started then
        group, subtitle = 3, "Inherited from shared history"
      else
        group, subtitle = 2, "From the workspace seed"
      end
    end
    table.insert(groups[group], { command = command, subtitle = subtitle })
  end
  -- Commands from this session come first, then the seed, then inherited history.
  local entries = {}
  for _, group in ipairs(groups) do
    for _, entry in ipairs(group) do
      entries[#entries + 1] = entry
    end
  end
  local items, commands = M.history_items(entries, seed)
  if #items == 0 then
    error("This session has no saved history yet.", 0)
  end

  local chosen = check_reply(rex.ui.pick({
    title = "Choose Commands to Save",
    placeholder = "Filter commands",
    items = items,
    multiple = true,
    confirm = "Save Checked Commands",
  }))
  if not chosen then
    return nil
  end
  -- Unchecking every command of a saved seed empties it. With no seed, there is nothing to save.
  if #chosen == 0 and #(seed or {}) == 0 then
    return nil
  end
  return M.order_history(commands, chosen, seed)
end

return M
