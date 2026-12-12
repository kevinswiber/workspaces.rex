-- Workspace plugin tests. Run them under Rex with `rex do tests/workspaces_spec.lua`,
-- or standalone with `luajit tests/workspaces_spec.lua` or `lua5.4 tests/workspaces_spec.lua`.
-- Standalone runs stub the parts of Rex's API that the specs use (tests/rex_stub.lua).
local root = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/tests/[^/]+$") or "."
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. root .. "/tests/?.lua;" .. package.path
local stub = require("rex_stub")
local stubbed = stub.install()
local layout = require("workspaces.layout")
local util = require("workspaces.util")
local files = require("workspaces.files")
local shells = require("workspaces.shells")
local capture = require("workspaces.capture")

local function run(argv)
  local result = rex.exec(argv, { timeout = 5 })
  assert(result and result.ok, "command failed: " .. table.concat(argv, " "))
  return result.stdout
end

local dir = run({ "/usr/bin/mktemp", "-d" }):gsub("\n$", "")
local store = { dir = dir, exec = run }

local function write(name, text)
  local file = assert(io.open(dir .. "/" .. name, "w"))
  file:write(text)
  file:close()
end

local function load(entries)
  run({ "/bin/sh", "-c", 'rm -f "$1"/*', "sh", dir })
  for name, text in pairs(entries) do
    write(name, text)
  end
  local ok, result = pcall(files.load, store)
  if ok then
    return result[1]
  end
  return nil, tostring(result)
end

local failures, count = {}, 0
local function expect_error(label, entries, message)
  count = count + 1
  local workspace, err = load(entries)
  if workspace or not err or not err:find(message, 1, true) then
    failures[#failures + 1] = label .. ": expected error containing " .. message .. ", got " .. tostring(err)
  end
end
local function expect(label, entries, check)
  count = count + 1
  local workspace, err = load(entries)
  local ok, problem = pcall(check, workspace)
  if not workspace or not ok then
    failures[#failures + 1] = label .. ": " .. tostring(err or problem)
  end
end

expect("history defaults to shared", { ["a.json"] = '{"cwd": "~"}' }, function(w)
  assert(w.history.mode == "shared" and w.history.inherit == false and #w.history.seed == 0)
  assert(w.title == "a" and w.cwd == os.getenv("HOME"))
end)
expect("isolated with seed and inherit", {
  ["a.json"] = '{"cwd": "~", "history": {"mode": "isolated", "inherit": true, "seed": ["one", "two"]}}',
}, function(w)
  assert(w.history.mode == "isolated" and w.history.inherit == true and w.history.seed[2] == "two")
end)
expect("sidecar seeds isolated history", {
  ["a.json"] = '{"cwd": "~", "history": {"mode": "isolated"}}',
  ["a.history.txt"] = "one\r\n\r\n  \ntwo\r\n",
}, function(w)
  assert(#w.history.seed == 2 and w.history.seed[1] == "one" and w.history.seed[2] == "two")
end)
expect_error("old history array", { ["a.json"] = '{"cwd": "~", "history": ["one"]}' }, "history is now an object")
expect_error(
  "seed with shared",
  { ["a.json"] = '{"cwd": "~", "history": {"seed": ["one"]}}' },
  'history.seed requires "mode": "isolated"'
)
expect_error(
  "inherit with shared",
  { ["a.json"] = '{"cwd": "~", "history": {"mode": "shared", "inherit": true}}' },
  'history.inherit requires "mode": "isolated"'
)
expect_error(
  "sidecar with shared",
  { ["a.json"] = '{"cwd": "~"}', ["a.history.txt"] = "one\n" },
  'a.history.txt requires "mode": "isolated"'
)
expect_error(
  "unknown mode",
  { ["a.json"] = '{"cwd": "~", "history": {"mode": "isolatd"}}' },
  'history.mode must be "shared" or "isolated"'
)
expect_error(
  "unknown history field",
  { ["a.json"] = '{"cwd": "~", "history": {"mod": "isolated"}}' },
  "history has an unknown field: mod"
)
expect_error("relative cwd", { ["a.json"] = '{"cwd": "src"}' }, "cwd must be an absolute path")
expect_error(
  "startup_in_new_panes without startup",
  { ["a.json"] = '{"startup_in_new_panes": true}' },
  "startup_in_new_panes requires a startup command"
)

expect("shell defaults to the plugin's shell", { ["a.json"] = '{"cwd": "~"}' }, function(w)
  assert(w.shell == "fish")
end)
expect("workspace shell overrides the plugin's", { ["a.json"] = '{"cwd": "~", "shell": "zsh"}' }, function(w)
  assert(w.shell == "zsh")
end)
expect("bash is a workspace shell", { ["a.json"] = '{"cwd": "~", "shell": "bash"}' }, function(w)
  assert(w.shell == "bash")
end)
expect_error(
  "unknown shell",
  { ["a.json"] = '{"cwd": "~", "shell": "tcsh"}' },
  'shell must be "fish", "zsh", or "bash"'
)
expect_error(
  "shell must be a string",
  { ["a.json"] = '{"cwd": "~", "shell": true}' },
  'shell must be "fish", "zsh", or "bash"'
)
store.shell = "bash"
expect("plugin shell is the default", { ["a.json"] = '{"cwd": "~"}' }, function(w)
  assert(w.shell == "bash")
end)
store.shell = nil

expect("resume service with a command", {
  ["a.json"] = '{"cwd": "~", "resume_services": [{"pane": "api", "port": 8080, "process": "node", "command": "npm start"}]}',
}, function(w)
  assert(w.resume_services[1].command == "npm start")
end)
expect_error("resume service job is rejected", {
  ["a.json"] = '{"cwd": "~", "resume_services": [{"pane": "api", "port": 8080, "process": "node", "job": "api"}]}',
}, "Use command")
expect_error("resume service needs a command", {
  ["a.json"] = '{"cwd": "~", "resume_services": [{"pane": "api", "port": 8080, "process": "node"}]}',
}, "resume_services requires a command")

local function check(label, fn)
  count = count + 1
  local ok, problem = pcall(fn)
  if not ok then
    failures[#failures + 1] = label .. ": " .. tostring(problem)
  end
end

check("quoting", function()
  assert(shells.quote("fish", [[it's a \ path]]) == [['it\'s a \\ path']])
  assert(shells.quote("zsh", "it's") == [['it'\''s']])
end)
check("resume text checks the environment", function()
  local text = shells.resume_text("zsh", "/w d", { B = "~/x", A = "it's" }, "npm run server # comment")
  local home = os.getenv("HOME")
  assert(
    text
      == "if [ \"${A-}\" = 'it'\\''s' ] && [ \"${B-}\" = '"
        .. home
        .. "/x' ]; then\n"
        .. "builtin cd -- '/w d' && {\nnpm run server # comment\n}\nelse\n"
        .. "echo 'Resume skipped: A, B do not match this workspace.' >&2\nfi",
    text
  )
  assert(shells.resume_text("fish", "/w", nil, "make") == "builtin cd -- '/w'; and begin\nmake\nend")
end)
check("zsh history round trip", function()
  local commands = { "newest", "multi\nline \\ end", "caf\195\169 \226\128\148 \131" }
  local text = capture.format_history("zsh", commands, 100)
  assert(text:sub(1, 9) == ": 100:0;c", text)
  local entries = capture.parse_history("zsh", "plain\n" .. text)
  assert(#entries == 4 and entries[1].command == "plain" and entries[1].time == nil)
  assert(entries[4].command == "newest" and entries[4].time == 100)
  assert(entries[3].command == commands[2] and entries[2].command == commands[3])
end)
check("bash history round trip", function()
  local text = capture.format_history("bash", { "newest", "multi\nline" }, 100)
  assert(text == "#100\nmulti\nline\n#100\nnewest\n", text)
  local entries = capture.parse_history("bash", "old one\nold two\n" .. text)
  assert(#entries == 4 and entries[2].command == "old two" and entries[2].time == nil)
  assert(entries[3].command == "multi\nline" and entries[4].command == "newest" and entries[4].time == 100)
end)

check("PowerShell history round trips multiline commands and CRLF files", function()
  local text = capture.format_history("powershell", { "Get-Date", "one\ntwo" }, 100)
  assert(text == "one`\ntwo\nGet-Date\n")
  local entries = capture.parse_history("powershell", (text:gsub("\n", "\r\n")))
  assert(#entries == 2 and entries[1].command == "one\ntwo" and entries[2].command == "Get-Date")
end)

check("PowerShell resume uses literal paths and quotes environment values", function()
  local text = shells.resume_text("powershell", "C:/Sam's [app]", { TEST = "it's here" }, "Get-Date")
  assert(text:find("Set-Location -ErrorAction Stop -LiteralPath 'C:/Sam''s [app]'", 1, true))
  assert(text:find("$env:TEST -ceq 'it''s here'", 1, true))
end)

check("foreground shell recognizes supported shell names", function()
  local function fg(name)
    return { foreground = { name = name, pid = 1 } }
  end
  assert(shells.foreground_shell(fg("C:\\Program Files\\PowerShell\\7\\pwsh.exe")) == "powershell")
  assert(shells.foreground_shell(fg("fish")) == "fish" and shells.foreground_shell(fg("-zsh")) == "zsh")
  assert(shells.foreground_shell(fg("/opt/homebrew/bin/bash")) == "bash")
  assert(shells.foreground_shell(fg("sleep")) == nil and shells.foreground_shell(fg("fishy")) == nil)
  assert(shells.foreground_shell(nil) == nil and shells.foreground_shell({}) == nil)
  assert(shells.foreground_shell({ foreground = {} }) == nil)
end)

check("util splits on NUL bytes", function()
  local parts = util.split_nul("a\0bc\0\0d")
  assert(#parts == 3 and parts[1] == "a" and parts[2] == "bc" and parts[3] == "d")
  assert(#util.split_nul("") == 0 and #util.split_nul("x") == 1)
  assert(util.has_nul("a\0b") and not util.has_nul("ab"))
end)

local function expect_throws(label, message, fn)
  check(label, function()
    local ok, err = pcall(fn)
    assert(not ok, "expected an error containing " .. message)
    assert(tostring(err):find(message, 1, true), "expected " .. message .. ", got " .. tostring(err))
  end)
end

local function make_pane(pane)
  return { pane = pane }
end

check("layout without windows is one pane", function()
  local windows = layout.build({}, make_pane)
  assert(#windows == 1 and windows[1].layout.pane ~= nil)
  assert(#layout.build(nil, make_pane) == 1)
end)
check("layout builds splits, labels, and floating panes", function()
  local windows = layout.build({
    windows = {
      {
        label = "Main",
        layout = {
          split = {
            direction = "horizontal",
            ratio = 0.3,
            before = { pane = { label = "left" } },
            after = {
              split = {
                direction = "vertical",
                ratio = 0.5,
                before = { pane = { label = "top" } },
                after = { pane = { label = "bottom" } },
              },
            },
          },
        },
        floating = {
          { bounds = { 0.1, 0.2, 0.5, 0.6 }, layout = { pane = { label = "float" } } },
        },
      },
      { layout = { pane = {} } },
    },
  }, make_pane)
  assert(#windows == 2 and windows[1].window_label == "Main" and windows[2].window_label == nil)
  local split = windows[1].layout.split
  assert(split.direction == "horizontal" and split.ratio == 0.3)
  assert(split.before.pane.label == "left")
  assert(split.after.split.direction == "vertical" and split.after.split.after.pane.label == "bottom")
  local float = windows[1].floating[1]
  assert(float.bounds[3] == 0.5 and float.layout.pane.label == "float")
  assert(#windows[2].floating == 0)
end)

local function one(node, extra)
  local window = { layout = node }
  for key, value in pairs(extra or {}) do
    window[key] = value
  end
  return { windows = { window } }
end
local function split_of(fields)
  local split = { direction = "horizontal", ratio = 0.5, before = { pane = {} }, after = { pane = {} } }
  for key, value in pairs(fields) do
    split[key] = value
  end
  return { split = split }
end
local function floating(bounds)
  return one({ pane = {} }, { floating = { { bounds = bounds, layout = { pane = {} } } } })
end
expect_throws("empty windows", "windows must be a nonempty array", function()
  layout.build({ windows = {} }, make_pane)
end)
expect_throws("node needs pane or split", "requires a pane or a split", function()
  layout.build(one({}), make_pane)
end)
expect_throws("node cannot be both", "requires a pane or a split", function()
  layout.build(one({ pane = {}, split = {} }), make_pane)
end)
expect_throws("bad split direction", "horizontal or vertical", function()
  layout.build(one(split_of({ direction = "diagonal" })), make_pane)
end)
expect_throws("split ratio of one", "between 0 and 1", function()
  layout.build(one(split_of({ ratio = 1 })), make_pane)
end)
expect_throws("split ratio of zero", "between 0 and 1", function()
  layout.build(one(split_of({ ratio = 0 })), make_pane)
end)
expect_throws("window label type", "labels must be strings", function()
  layout.build(one({ pane = {} }, { label = 5 }), make_pane)
end)
expect_throws("floating needs four bounds", "bounds as [x, y, width, height]", function()
  layout.build(floating({ 0, 0, 1 }), make_pane)
end)
expect_throws("floating bounds out of range", "between 0 and 1", function()
  layout.build(floating({ 0, 0, 1.5, 1 }), make_pane)
end)
expect_throws("floating bounds overflow the tab", "fit inside the tab", function()
  layout.build(floating({ 0.6, 0, 0.5, 0.5 }), make_pane)
end)
expect_throws("floating bounds need an area", "fit inside the tab", function()
  layout.build(floating({ 0, 0, 0, 0.5 }), make_pane)
end)
check("floating bounds may fill the tab", function()
  assert(layout.build(floating({ 0, 0, 1, 1 }), make_pane)[1].floating[1].bounds[4] == 1)
end)

check("pane_commands match labels and the default shell label", function()
  local matcher = layout.pane_commands({ ["Port forward"] = { "a" }, shell = { "b", "c" } })
  assert(matcher.take("Port forward")[1] == "a")
  assert(#matcher.take(nil) == 2)
  assert(matcher.take("other") == nil)
  matcher.finish()
end)
expect_throws("pane_commands label used twice", "unique pane label: api", function()
  local matcher = layout.pane_commands({ api = { "a" } })
  matcher.take("api")
  matcher.take("api")
end)
expect_throws("pane_commands label with no pane", "No pane in the workspace is labelled ghost", function()
  local matcher = layout.pane_commands({ api = { "a" }, ghost = {} })
  matcher.take("api")
  matcher.finish()
end)
check("pane_commands with none configured", function()
  local matcher = layout.pane_commands(nil)
  assert(matcher.take("x") == nil)
  matcher.finish()
end)

check("private_dir sets mode 700 on new and existing directories", function()
  local history = require("workspaces.history")
  local path = dir .. "/state/nested"
  history.private_dir(path)
  assert(rex.exec({ "/usr/bin/find", path, "-maxdepth", "0", "-perm", "700" }).stdout:find(path, 1, true))
  run({ "/bin/chmod", "755", path })
  history.private_dir(path)
  assert(rex.exec({ "/usr/bin/find", path, "-maxdepth", "0", "-perm", "700" }).stdout:find(path, 1, true))
end)

local join = require("workspaces.join")
local key_a = "ws_01a25e39_a0e8_7ccc_9e39_ce932cf7d531"
check("join file paths", function()
  assert(join.file_name("block:01a25e39-a0e9-71a5-aa8f-51a939f9868f") == "block_01a25e39-a0e9-71a5-aa8f-51a939f9868f")
  assert(join.file_name("a/../b c") == "a____b_c")
  assert(join.path({ state = "/s" }, "block:x") == "/s/joins/block_x")
  assert(not pcall(join.file_name, nil) and not pcall(join.file_name, ""))
end)
check("join file contents", function()
  assert(join.parse(key_a .. "\n") == key_a and join.parse(key_a) == key_a)
  assert(join.parse("ws_01a25e39") == nil and join.parse("../" .. key_a) == nil and join.parse(nil) == nil)
  assert(join.parse(key_a .. "x\n") == nil and join.parse("ws_01A25E39_a0e8_7ccc_9e39_ce932cf7d531") == nil)
end)
check("join chooses the newest live session of a workspace", function()
  local candidates = join.sort({
    { session_id = "session:01a25e2e-0000-7000-8000-000000000000", name = "api" },
    { session_id = "session:01a25e39-0000-7000-8000-000000000000", name = "web" },
    { session_id = "session:01a25e40-0000-7000-8000-000000000000", name = "api" },
  })
  assert(candidates[1].session_id:find("01a25e40", 1, true) and candidates[3].session_id:find("01a25e2e", 1, true))
  assert(join.choose(candidates, "api").session_id:find("01a25e40", 1, true))
  assert(join.choose(candidates, "web").name == "web")
  local ok, err = pcall(join.choose, candidates, "db")
  assert(not ok and err:find("No running session of the workspace db", 1, true), err)
end)
check("join refuses the pane's own session", function()
  local target = { session_id = "session:a", name = "api" }
  local ok, err = pcall(join.check, target, "session:a")
  assert(not ok and err:find("already in the workspace api", 1, true), err)
  assert(join.check(target, "session:b") == target and join.check(target, nil) == target)
end)
check("join writes a private file", function()
  local state = dir .. "/joinstate"
  local fake = { state = state, exec = run, private_dir = require("workspaces.history").private_dir }
  local path = join.write(fake, "block:x", key_a)
  assert(path == state .. "/joins/block_x" and join.read(fake, "block:x") == key_a)
  assert(rex.exec({ "/usr/bin/find", path, "-perm", "600" }).stdout:find(path, 1, true))
  assert(rex.exec({ "/usr/bin/find", state .. "/joins", "-maxdepth", "0", "-perm", "700" }).stdout ~= "")
  assert(not pcall(join.write, fake, "block:x", "ws_bad"))
  join.remove(fake, "block:x")
  assert(join.read(fake, "block:x") == nil)
end)

check("save history keeps the saved seed", function()
  local entries = { { command = "new" }, { command = "b", subtitle = "From the workspace seed" }, { command = "old" } }
  local items, commands = capture.history_items(entries, { "a", "b" })
  -- Seed preselected; missing seed command added, checked.
  assert(#items == 4 and commands[4] == "a")
  assert(items[1].selected == nil and items[2].selected == true and items[3].selected == nil)
  assert(items[4].selected == true and items[4].subtitle == "Saved in the workspace")
  assert(items[2].subtitle == "From the workspace seed")
  -- Nothing changed: the seed is kept, in seed order.
  local same = capture.order_history(commands, { "2", "4" }, { "a", "b" })
  assert(table.concat(same, ",") == "a,b", table.concat(same, ","))
  -- Unchecking removes; new commands follow in list order.
  local changed = capture.order_history(commands, { "3", "1", "2" }, { "a", "b" })
  assert(table.concat(changed, ",") == "b,new,old", table.concat(changed, ","))
  -- Duplicates collapse.
  local dup = capture.order_history({ "x", "y", "x" }, { "3", "1", "2" }, { "y" })
  assert(table.concat(dup, ",") == "y,x", table.concat(dup, ","))
  assert(#capture.order_history(commands, {}, { "a" }) == 0)
  assert(#select(1, capture.history_items({ { command = "q" } }, nil)) == 1)
end)

if stubbed then
  -- Exercise the registered handlers, including actions invoked by shell hooks.
  local actions = stub.actions
  require("workspaces").setup({ dir = dir, fish = "/test/fish", rex_cli = "/test/rex" })
  ---@type table
  local history = require("workspaces.history")
  history.state, history.history, history.data = dir .. "/state", dir .. "/history", dir .. "/fish"
  local cleanup = history.cleanup
  local applied = {}
  history.cleanup = function(apply)
    applied[#applied + 1] = apply
    return { "test-file" }
  end

  check("every workspace action rejects a remote session before doing work", function()
    local total = 0
    for name, action in pairs(actions) do
      total = total + 1
      local ctx = { server = "Windows", origin = "palette", session_id = "session:test", block_id = "block:test" }
      local ok, err = pcall(action, ctx, {})
      assert(not ok and tostring(err):find("local pane", 1, true), name .. " returned " .. tostring(err))
    end
    assert(total == 13)
  end)
  check("remote API cleanup cannot apply local deletions", function()
    local ctx = { server = "other", origin = "api" }
    local ok, err = pcall(actions.workspace_clean_history, ctx, { apply = true })
    assert(not ok and tostring(err):find("local pane", 1, true))
    assert(#applied == 0)
  end)
  check("local cleanup passes through arguments and results", function()
    applied = {}
    local preview = actions.workspace_clean_history({ origin = "palette" }, {})
    local result = actions.workspace_clean_history({ origin = "api" }, { apply = true })
    assert(not preview.applied and preview.files[1] == "test-file")
    assert(result.applied and result.files[1] == "test-file")
    assert(#applied == 2 and applied[1] == false and applied[2] == true)
  end)
  history.cleanup = cleanup

  check("stub rex.exec", function()
    local ok = assert(rex.exec({ "/bin/sh", "-c", 'printf "%s|" "$1"; echo oops >&2; exit 3', "sh", 'it\'s a "test"' }))
    assert(not ok.ok and ok.code == 3 and ok.stdout == 'it\'s a "test"|' and ok.stderr == "oops\n", ok.stdout)
    assert(assert(rex.exec({ "/bin/test", "-d", "/" })).ok)
  end)
  check("stub rex.json", function()
    local value =
      rex.json.decode('{"a": [1, 2.5, -3e2], "b": {"c": "x\\ny \\u00e9 \\ud83d\\ude00"}, "t": true, "f": false}')
    assert(value.a[2] == 2.5 and value.a[3] == -300 and value.t == true and value.f == false)
    assert(value.b.c == "x\ny \195\169 \240\159\152\128")
    local encoded = assert(rex.json.encode(value, { indent = true }))
    local again = rex.json.decode(encoded)
    assert(again.b.c == value.b.c and again.a[1] == 1)
    assert(rex.json.encode({ 1, "a" }) == '[1,"a"]' and rex.json.encode({ k = {} }) == '{"k":[]}')
    local bad, err = rex.json.decode('{"a": }')
    assert(bad == nil and err)
    assert(rex.json.decode("{} x") == nil)
  end)
end

run({ "/bin/rm", "-rf", dir })
if #failures > 0 then
  error(#failures .. " of " .. count .. " failed:\n" .. table.concat(failures, "\n"), 0)
end
if stubbed then
  print(count .. " passed")
end
return count .. " passed"
