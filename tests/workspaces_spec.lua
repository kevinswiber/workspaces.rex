-- Workspace file validation tests. They need Rex's Lua API (rex.exec,
-- rex.json), so run them with: rex do tests/workspaces_spec.lua
local root = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/tests/[^/]+$") or "."
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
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
  for name, text in pairs(entries) do write(name, text) end
  local ok, result = pcall(files.load, store)
  if ok then return result[1] end
  return nil, tostring(result)
end

local failures, count = {}, 0
local function expect_error(label, entries, message)
  count = count + 1
  local workspace, err = load(entries)
  if workspace or not err:find(message, 1, true) then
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
  ["a.history.txt"] = "one\n\n  \ntwo\r\n",
}, function(w)
  assert(#w.history.seed == 2 and w.history.seed[2] == "two")
end)
expect_error("old history array", { ["a.json"] = '{"cwd": "~", "history": ["one"]}' }, "history is now an object")
expect_error("seed with shared", { ["a.json"] = '{"cwd": "~", "history": {"seed": ["one"]}}' },
  'history.seed requires "mode": "isolated"')
expect_error("inherit with shared", { ["a.json"] = '{"cwd": "~", "history": {"mode": "shared", "inherit": true}}' },
  'history.inherit requires "mode": "isolated"')
expect_error("sidecar with shared", { ["a.json"] = '{"cwd": "~"}', ["a.history.txt"] = "one\n" },
  'a.history.txt requires "mode": "isolated"')
expect_error("unknown mode", { ["a.json"] = '{"cwd": "~", "history": {"mode": "isolatd"}}' },
  'history.mode must be "shared" or "isolated"')
expect_error("unknown history field", { ["a.json"] = '{"cwd": "~", "history": {"mod": "isolated"}}' },
  "history has an unknown field: mod")
expect_error("relative cwd", { ["a.json"] = '{"cwd": "src"}' }, "cwd must be an absolute path")
expect_error("startup_in_new_panes without startup", { ["a.json"] = '{"startup_in_new_panes": true}' },
  "startup_in_new_panes requires a startup command")

expect("shell defaults to the plugin's shell", { ["a.json"] = '{"cwd": "~"}' }, function(w)
  assert(w.shell == "fish")
end)
expect("workspace shell overrides the plugin's", { ["a.json"] = '{"cwd": "~", "shell": "zsh"}' }, function(w)
  assert(w.shell == "zsh")
end)
expect("bash is a workspace shell", { ["a.json"] = '{"cwd": "~", "shell": "bash"}' }, function(w)
  assert(w.shell == "bash")
end)
expect_error("unknown shell", { ["a.json"] = '{"cwd": "~", "shell": "tcsh"}' },
  'shell must be "fish", "zsh", or "bash"')
expect_error("shell must be a string", { ["a.json"] = '{"cwd": "~", "shell": true}' },
  'shell must be "fish", "zsh", or "bash"')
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
  if not ok then failures[#failures + 1] = label .. ": " .. tostring(problem) end
end

check("quoting", function()
  assert(shells.quote("fish", [[it's a \ path]]) == [['it\'s a \\ path']])
  assert(shells.quote("zsh", "it's") == [['it'\''s']])
end)
check("resume text checks the environment", function()
  local text = shells.resume_text("zsh", "/w d", { B = "~/x", A = "it's" }, "npm run server # comment")
  local home = os.getenv("HOME")
  assert(text == "if [ \"${A-}\" = 'it'\\''s' ] && [ \"${B-}\" = '" .. home .. "/x' ]; then\n"
    .. "builtin cd -- '/w d' && {\nnpm run server # comment\n}\nelse\n"
    .. "echo 'Resume skipped: A, B do not match this workspace.' >&2\nfi", text)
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

run({ "/bin/rm", "-rf", dir })
if #failures > 0 then error(#failures .. " of " .. count .. " failed:\n" .. table.concat(failures, "\n"), 0) end
return count .. " passed"
