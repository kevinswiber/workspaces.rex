local root = assert(os.getenv("REXWS_TEST_ROOT"))
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua"
-- Inject the hook without touching the user profile or approving a plugin.
---@type table
local shells = require("workspaces.shells")
local original = shells.pane
shells.pane = function(...)
  local cmd, env, login = original(...)
  table.insert(cmd, 2, "-NoProfile")
  if env.REXWS_STARTUP == "Write-Host should-not-run" then
    return cmd, env, login
  end
  cmd[#cmd] = [[
    function global:prompt { "PS ok=$?> " }
    Set-PSReadLineOption -HistorySavePath ($env:LOCALAPPDATA + '/shared.txt') -ErrorAction Stop
    . ($env:REXWS_TEST_ROOT + '/shell/powershell/rex-workspaces.ps1')
  ]] .. cmd[#cmd]
  return cmd, env, login
end
rex.action({
  name = "clutch_shell",
  title = "Test loader path",
  args = { plugin = "string?" },
  run = function(_, args)
    assert(args.plugin == "workspaces.rex")
    return { snippets = { powershell = ". 'D:/Custom Root/shell/init.ps1'" } }
  end,
})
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
