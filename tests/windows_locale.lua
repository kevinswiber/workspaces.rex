local root = assert(os.getenv("REXWS_TEST_ROOT"))
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua"
local capture = require("workspaces.capture")
local dir = assert(os.getenv("LOCALAPPDATA")):gsub("\\", "/")
local seed = dir .. "/locale-seed.txt"
local store = {
  dir = dir,
  history_file = function()
    return seed
  end,
}

-- GopherLua returns the same error code for absent and unreadable files.
local open = io.open
rawset(io, "open", function(path, mode)
  if mode == "r" then
    return nil, "Datei nicht gefunden", 1
  end
  return open(path, mode)
end)
assert(capture.target(store, require("workspaces.files"), "locale-test", true).original == nil)
capture.seed_history(store, "test", { "Get-Date" }, "powershell")
local f = assert(open(seed, "r"))
assert(f:read("*l") == "Get-Date")
f:close()
local ok, err = pcall(capture.seed_history, store, "test", { "duplicate" }, "powershell")
rawset(io, "open", open)
assert(not ok and tostring(err):find("Datei nicht gefunden", 1, true))
