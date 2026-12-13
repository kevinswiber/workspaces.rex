-- Join Workspace: a pane outside a workspace session borrows that session's
-- history and record. The action writes a join file for the pane, named after
-- its block ID, that holds the target's session key (ws_<session>). The shell
-- hooks read it at each prompt.
local shells = require("workspaces.shells")
local terminal = "com.superlogical.terminal"
local platform = require("workspaces.platform")
local M = {}

-- The join file's name for a block. The hooks sanitize REX_BLOCK the same way:
-- every character other than a letter, digit, "_", or "-" becomes "_".
function M.file_name(block_id)
  assert(type(block_id) == "string" and block_id ~= "", "Join Workspace needs a pane. Run it from a terminal pane.")
  return (block_id:gsub("[^A-Za-z0-9_%-]", "_"))
end

function M.dir(store)
  return store.state .. "/joins"
end

function M.path(store, block_id)
  return M.dir(store) .. "/" .. M.file_name(block_id)
end

local key_pattern = "^ws_[%da-f]+_[%da-f]+_[%da-f]+_[%da-f]+_[%da-f]+$"

-- Returns the session key in a join file's text, or nil if it isn't one.
function M.parse(text)
  local key = type(text) == "string" and text:match("^([^\n]*)")
  if key and #key == 39 and key:match(key_pattern) then
    return key
  end
end

-- Newest first. Rex session IDs are UUIDv7, so they sort by creation time.
function M.sort(candidates)
  table.sort(candidates, function(a, b)
    return a.session_id > b.session_id
  end)
  return candidates
end

-- Picks the newest live session of the named workspace.
function M.choose(candidates, name)
  local best
  for _, candidate in ipairs(candidates) do
    if candidate.name == name and (not best or candidate.session_id > best.session_id) then
      best = candidate
    end
  end
  if not best then
    error("No running session of the workspace " .. tostring(name) .. ".", 0)
  end
  return best
end

-- A pane can't join the workspace session it is already in.
function M.check(target, own_session_id)
  if own_session_id and target.session_id == own_session_id then
    error("This pane is already in the workspace " .. target.name .. ".", 0)
  end
  return target
end

-- Live sessions with a workspace record, newest first.
function M.candidates(store)
  local result, err = rex.call("session.list")
  if not result then
    error(err, 0)
  end
  local candidates = {}
  for _, session in ipairs(result.sessions or {}) do
    local key = store.session_key(session.session_id)
    local ok, record = pcall(store.record, session.session_id)
    if key and ok and record then
      candidates[#candidates + 1] = {
        key = key,
        session_id = session.session_id,
        name = record.name,
        cwd = record.cwd,
        label = session.label,
      }
    end
  end
  return M.sort(candidates)
end

-- Writes the join file atomically, mode 600 in a mode 700 directory.
function M.write(store, block_id, key)
  assert(M.parse(key) == key, "Invalid workspace session key")
  store.private_dir(store.state)
  store.private_dir(M.dir(store))
  local path = M.path(store, block_id)
  local pending = path .. ".tmp"
  local file = assert(io.open(pending, "w"))
  assert(file:close())
  if not platform.windows then
    store.exec({ "/bin/chmod", "600", pending })
  end
  file = assert(io.open(pending, "w"))
  assert(file:write(key, "\n"))
  assert(file:close())
  local ok, err = platform.rename(pending, path)
  if not ok then
    os.remove(pending)
    error(err, 0)
  end
  return path
end

-- Returns the key in a pane's join file, or nil.
function M.read(store, block_id)
  local file = io.open(M.path(store, block_id), "r")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return M.parse(text)
end

function M.remove(store, block_id)
  platform.remove(store, M.path(store, block_id))
end

-- Presses Enter in the pane when its shell is idle at a prompt, so a join or
-- leave takes effect at once. Rex can't see text typed at the prompt but not
-- run, so that text runs too. Returns true if Enter was sent.
function M.press_enter(block_id)
  local process = rex.block.call(terminal, "process", { block_id = block_id })
  if not shells.foreground_shell(process) then
    return false
  end
  local sent = rex.block.call(terminal, "input", { block_id = block_id, parts = { { key = "enter" } } })
  return sent and true or false
end

-- The join file names of every block in the live sessions, or nil if a
-- session's view can't be read.
function M.live_blocks(sessions)
  local blocks = {}
  for _, session in ipairs(sessions) do
    local attached = rex.call("session.attach", { session_id = session.session_id })
    local view = attached and attached.view
    if not view then
      return nil
    end
    for _, tab in ipairs(view.windows or {}) do
      for _, layer in ipairs(tab.layers or {}) do
        for _, block in ipairs(layer.blocks or {}) do
          blocks[M.file_name(block.block_id)] = true
        end
      end
    end
  end
  return blocks
end

return M
