-- Run by `rex do` in the background: removes a workspace session's history and
-- record files after the session closes.
local lua_dir = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/"):match("^(.*)/workspaces/[^/]+$")
package.path = lua_dir .. "/?.lua;" .. lua_dir .. "/?/init.lua;" .. package.path
local store = require("workspaces.history")
local platform = require("workspaces.platform")
if platform.windows then
  platform.pwsh = os.getenv("REXWS_WATCH_PWSH") or platform.pwsh
end

rex.on("session_destroyed", function(_, event)
  local key = store.session_key(event.session_id)
  if key then
    -- Allow closing fish processes to finish their history writes.
    rex.after(2, function()
      store.cleanup(true, key)
    end)
  end
end)
