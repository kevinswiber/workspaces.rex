local root = assert(os.getenv("REXWS_TEST_ROOT"))
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua"
-- Inject the hook without touching the user profile or approving a plugin.
---@type table
local shells = require("workspaces.shells")
local original = shells.pane
shells.pane = function(...)
  local cmd, env, login = original(...)
  cmd[#cmd] = [[
    function global:prompt { "PS ok=$?> " }
    Set-PSReadLineOption -HistorySavePath ($env:LOCALAPPDATA + '/shared.txt') -ErrorAction Stop
    . ($env:REXWS_TEST_ROOT + '/shell/powershell/rex-workspaces.ps1')
  ]] .. cmd[#cmd]
  table.insert(cmd, 2, "-NoProfile")
  return cmd, env, login
end
local action = rex.action
rawset(rex, "action", function(spec)
  if spec.name == "reload_workspace" then
    local run = spec.run
    spec.run = function(ctx, args)
      rawset(rex.ui, "pick", function()
        return "reload"
      end)
      return run(ctx, args)
    end
  end
  action(spec)
end)
require("workspaces").setup()
