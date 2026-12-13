-- What differs between the shells that workspace panes run: how a pane starts,
-- how text is quoted, and how a resumed service's command is written.
local platform = require("workspaces.platform")
local M = {}

function M.quote(shell, value)
  if shell == "powershell" then
    -- PowerShell also treats typographic apostrophes as quote delimiters.
    local escaped = value:gsub("'", "''"):gsub("\226\128[\152-\155]", "'%0")
    return "'" .. escaped .. "'"
  end
  if shell == "fish" then
    return "'" .. value:gsub("[\\']", "\\%0") .. "'"
  end
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

-- Fish runs this after its config. The hook defines __rex_ws_pane_start, which
-- applies the pane's history and either hands off to the startup command or
-- leaves it in __rex_ws_pane_startup to run here, at the top level.
local fish_init = [[
if functions -q __rex_ws_pane_start
    __rex_ws_pane_start
    if set -q __rex_ws_pane_startup
        set -g __rex_ws_startup_status 0
        eval $__rex_ws_pane_startup
        or set __rex_ws_startup_status $status
        set -e __rex_ws_pane_startup
        __rex_ws_pane_started $__rex_ws_startup_status
        set -e __rex_ws_startup_status
    else
        __rex_ws_pane_started 0
    end
else
    echo 'Approve the workspaces.rex fish hook in Plugins: Shell Hooks, then open a new pane.' >&2
    sleep 10
    exit 1
end]]

-- Returns the command, environment, and whether Rex starts it as a login shell,
-- for a workspace pane's shell. The bootstrap for each shell checks that the
-- hook is loaded, then lets it act on the REXWS_ variables.
function M.pane(store, shell, env)
  local path =
    assert(store.shell_path(shell), "Could not find " .. shell .. ". Set the plugin's " .. shell .. " option.")
  env.REXWS_PANE = "1"
  env.REXWS_SHELL = path
  if shell == "powershell" then
    local bootstrap = [[if (!(Get-Command Start-RexWorkspacePane -CommandType Function -ErrorAction SilentlyContinue)) {
      Write-Host 'The workspaces.rex PowerShell hook is not loaded.' -ForegroundColor Yellow
      Write-Host '1. Review and approve workspaces.rex in Plugins: Shell Hooks.'
      Write-Host '2. Add the loader once, after your prompt and PSReadLine settings in:'
      Write-Host $PROFILE
      $loader = $null
      try {
        $status = rex --autostart=false --timeout 5s do clutch_shell plugin=workspaces.rex --json 2>$null | ConvertFrom-Json -ErrorAction Stop
        $loader = $status.snippets.powershell
      } catch {}
      if (!$loader) {
        Write-Host 'Default path only. For a custom path use Overview and Setup.'
        $loader = '. "$env:LOCALAPPDATA\rex\clutch\shell\init.ps1"'
      }
      Write-Host $loader
      Write-Host '3. Open a fresh Rex PowerShell pane and verify with:'
      Write-Host 'Get-Command Start-RexWorkspacePane'
      Write-Host 'Then reopen the workspace.'
      [void](Read-Host 'Press Enter to close this pane')
      exit 1
    }
    . Start-RexWorkspacePane]]
    return { path, "-NoLogo", "-NoExit", "-Command", bootstrap }, env, false
  end
  if shell == "fish" then
    return { path, "--init-command", fish_init }, env, true
  elseif shell == "zsh" then
    -- zsh reads .zshenv from ZDOTDIR. The bootstrap's .zshenv restores the
    -- user's ZDOTDIR, so the rest of their startup files load as usual.
    local zdotdir = os.getenv("ZDOTDIR")
    if zdotdir and zdotdir ~= "" then
      env.REXWS_ZDOTDIR = zdotdir
    end
    env.ZDOTDIR = store.root .. "/shell/bootstrap/zsh"
    return { path, "-l" }, env, false
  end
  -- A login bash ignores --rcfile, so the bootstrap reads the login files itself.
  return { path, "--rcfile", store.root .. "/shell/bootstrap/bash/bashrc", "-i" }, env, false
end

-- Returns the text Rex pastes into an idle service pane: check the pane's
-- environment, change to the workspace directory, and run the command.
function M.resume_text(shell, cwd, environment, command)
  local names = {}
  for name in pairs(environment or {}) do
    names[#names + 1] = name
  end
  table.sort(names)
  local home = platform.home()
  local checks = {}
  for _, name in ipairs(names) do
    local expected = environment[name]
    local home_path = expected:sub(1, 2) == "~/"
    if home_path then
      expected = home .. expected:sub(2)
    end
    if shell == "powershell" and home_path then
      checks[#checks + 1] = "(([string]$env:" .. name .. ").Replace('\\', '/') -ieq " .. M.quote(shell, expected) .. ")"
    elseif shell == "powershell" then
      checks[#checks + 1] = "($env:" .. name .. " -ceq " .. M.quote(shell, expected) .. ")"
    elseif shell == "fish" then
      checks[#checks + 1] = ('test (count $%s) -eq 1; and test "$%s" = %s'):format(name, name, M.quote(shell, expected))
    else
      checks[#checks + 1] = ('[ "${%s-}" = %s ]'):format(name, M.quote(shell, expected))
    end
  end
  local message = "Resume skipped: " .. table.concat(names, ", ") .. " does not match this workspace."
  if #names > 1 then
    message = "Resume skipped: " .. table.concat(names, ", ") .. " do not match this workspace."
  end
  if shell == "powershell" then
    local run = "Set-Location -ErrorAction Stop -LiteralPath " .. M.quote(shell, cwd) .. "\n" .. command
    if #checks == 0 then
      checks[1] = "$true"
    end
    return "if (<# rex-workspace-resume #> "
      .. table.concat(checks, " -and ")
      .. ") {\n"
      .. run
      .. "\n} else { Write-Warning "
      .. M.quote(shell, message)
      .. " }"
  end
  local skipped = "echo " .. M.quote(shell, message) .. " >&2"
  if shell == "fish" then
    local run = "builtin cd -- " .. M.quote(shell, cwd) .. "; and begin\n" .. command .. "\nend"
    if #checks == 0 then
      return run
    end
    return "if " .. table.concat(checks, "; and ") .. "\n" .. run .. "\nelse\n" .. skipped .. "\nend"
  end
  local run = "builtin cd -- " .. M.quote(shell, cwd) .. " && {\n" .. command .. "\n}"
  if #checks == 0 then
    return run
  end
  return "if " .. table.concat(checks, " && ") .. "; then\n" .. run .. "\nelse\n" .. skipped .. "\nfi"
end

-- The shell a pane is idle in: the name of the pane's foreground process
-- when it is fish, zsh, or bash, or nil. Takes the result of the terminal's
-- "process" block call. A login shell's leading "-" is dropped.
function M.foreground_shell(process)
  local foreground = type(process) == "table" and process.foreground
  local name = type(foreground) == "table"
    and type(foreground.name) == "string"
    and foreground.name:gsub("^%-", ""):match("([^/]+)$")
  if name and name:lower():gsub("^.*\\", "") == "pwsh.exe" then
    return "powershell"
  end
  if name == "fish" or name == "zsh" or name == "bash" then
    return name
  end
end

return M
