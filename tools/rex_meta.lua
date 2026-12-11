-- Generates lua-language-server types for `rex.session.<method>` and `rex.client.<method>` from
-- the document that `rex api list --json` prints.
--
--   luajit tools/rex_meta.lua LIST.json ["rex VERSION"] > meta/rex_methods.lua
--
-- `tools/update-rex-meta.sh` does that against a scratch Rex server. Rex's other Lua functions
-- are not in that document; `meta/rex_api.lua` describes them by hand.
--
-- Rex names a helper after each server method: `rex.session.view{}` calls `session.view` and
-- `rex.client.perform{}` calls `client.perform`. A session helper fills in `session_id` and a
-- client helper fills in `client_id`, so those arguments are optional here. A `session.` method
-- that takes no `session_id` (such as `session.list`) acts on no session and gets no
-- declaration: call it with `rex.call`.

local M = {}

--- The helper namespaces: which server methods each covers, the class that holds them in
--- `meta/rex_api.lua`, and the argument its helpers fill in.
M.GROUPS = {
  { prefix = "session", class = "RexSession", fills = "session_id", needs_fill = true },
  { prefix = "client", class = "RexClient", fills = "client_id", needs_fill = false },
}

local SCALARS = { string = "string", integer = "integer", number = "number", boolean = "boolean" }

---@param t table
---@return string[]
local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  return keys
end

--- `new_split` and `view-layout-node` as `NewSplit` and `ViewLayoutNode`.
---@param s string
---@return string
local function camel(s)
  local out = {}
  for word in tostring(s):gmatch("%w+") do
    out[#out + 1] = word:sub(1, 1):upper() .. word:sub(2)
  end
  return table.concat(out)
end

---@param s any
---@return string
local function one_line(s)
  return (tostring(s):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

---@param v any
---@return string
local function literal(v)
  if type(v) ~= "string" then
    return tostring(v)
  end
  return '"' .. v:gsub('[\\"]', "\\%0") .. '"'
end

---@param list string[]
---@param seen table<string, boolean>
---@param item string
local function add_unique(list, seen, item)
  if not seen[item] then
    seen[item] = true
    list[#list + 1] = item
  end
end

local type_of

--- The type of an object schema. One with properties becomes the class `name`, declared in
--- `ctx.classes` ahead of the classes of its own properties.
---@param schema table
---@param name string
---@param ctx table
---@return string
local function object_type(schema, name, ctx)
  local props = schema.properties
  if type(props) ~= "table" or next(props) == nil then
    if type(schema.additionalProperties) == "table" then
      local value, nullable = type_of(schema.additionalProperties, name .. "Value", ctx)
      return "table<string, " .. value .. (nullable and "?" or "") .. ">"
    end
    return "table"
  end
  if schema["$anchor"] ~= nil then
    ctx.anchors[tostring(schema["$anchor"])] = name
  end
  local required = {}
  for _, key in ipairs(type(schema.required) == "table" and schema.required or {}) do
    required[key] = true
  end
  local slot = #ctx.classes + 1
  ctx.classes[slot] = ""
  local lines = { "---@class " .. name }
  local keys = sorted_keys(props)
  -- Required fields first.
  for pass = 1, 2 do
    for _, key in ipairs(keys) do
      if (required[key] == true) == (pass == 1) then
        local prop = props[key]
        -- Lua accepts a block handle wherever the request takes a block ID.
        -- new_split's anchor_id can identify either a block or a split.
        local block_id = ctx.fills ~= nil
          and (
            key == "block_id"
            or key == "block_ids"
            or key:match("_block_id$") ~= nil
            or (name == "RexSessionNewSplitArgs" and key == "anchor_id")
          )
        local field_type, nullable = type_of(prop, name .. camel(key), ctx, block_id)
        local filled = name == ctx.root and key == ctx.fills
        -- Lua drops nil keys. A required input has to be supplied even if its
        -- wire type allows null; a null in a result is an absent Lua field.
        local optional = not required[key] or filled or (ctx.fills == nil and nullable)
        local desc = type(prop) == "table" and prop.description and one_line(prop.description) or ""
        if filled then
          desc = desc .. (desc == "" and "" or " ") .. "Filled in when left out."
        end
        local field = key:match("^[%a_][%w_]*$") and key or ("[" .. literal(key) .. "]")
        lines[#lines + 1] = ("---@field %s%s %s%s"):format(
          field,
          optional and "?" or "",
          field_type,
          desc == "" and "" or (" " .. desc)
        )
      end
    end
  end
  ctx.classes[slot] = table.concat(lines, "\n")
  return name
end

--- The lua-language-server type for a JSON Schema, and whether the schema allows null.
---@param schema any
---@param name string the class name to use if the schema is an object with properties
---@param ctx table
---@param block_id? boolean whether an input string (or array element) accepts a block handle
---@return string
---@return boolean nullable
function type_of(schema, name, ctx, block_id)
  if type(schema) ~= "table" then
    return "any", false
  end
  if schema["$ref"] ~= nil then
    local anchor = tostring(schema["$ref"]):gsub("^#", "")
    return ctx.anchors[anchor] or "table", false
  end
  local parts, seen, nullable = {}, {}, false
  if type(schema.anyOf) == "table" then
    for i, option in ipairs(schema.anyOf) do
      local option_type, option_nullable = type_of(option, name .. "Option" .. i, ctx, block_id)
      nullable = nullable or option_nullable
      add_unique(parts, seen, option_type)
    end
    return table.concat(parts, "|"), nullable
  end
  local types = schema.type
  if type(types) ~= "table" then
    types = { types }
  end
  for _, t in ipairs(types) do
    if t == "null" then
      nullable = true
    elseif t == "object" then
      add_unique(parts, seen, object_type(schema, name, ctx))
    elseif t == "array" then
      local item, item_nullable = type_of(schema.items, name .. "Item", ctx, block_id)
      if item_nullable then
        item = item .. "?"
      end
      if item:find("[|?]") then
        item = "(" .. item .. ")"
      end
      add_unique(parts, seen, item .. "[]")
    elseif t == "string" and type(schema.enum) == "table" and #schema.enum > 0 then
      for _, value in ipairs(schema.enum) do
        add_unique(parts, seen, literal(value))
      end
    else
      add_unique(parts, seen, SCALARS[t] or "any")
      if block_id and t == "string" then
        add_unique(parts, seen, "RexBlockHandle")
      end
    end
  end
  if #parts == 0 then
    parts[1] = "any"
  end
  return table.concat(parts, "|"), nullable
end

--- The type of a method's arguments or result, with the classes it needs appended to `classes`.
--- A reference may come before the object it names, so the names are collected first.
---@param schema any
---@param name string
---@param fills? string the argument the helper fills in
---@param classes string[]
---@return string
local function root_type(schema, name, fills, classes)
  local names = { anchors = {}, classes = {}, root = name, fills = fills }
  type_of(schema, name, names)
  return (type_of(schema, name, { anchors = names.anchors, classes = classes, root = name, fills = fills }))
end

---@param schema any
---@return boolean
local function has_properties(schema)
  return type(schema) == "table" and type(schema.properties) == "table" and next(schema.properties) ~= nil
end

--- The declaration of one helper: its argument and result classes, then the function.
---@param group table one of `M.GROUPS`
---@param short string the method's name without its prefix
---@param method table the method's entry in the document
---@return string
local function declare(group, short, method)
  local base = "Rex" .. camel(group.prefix) .. camel(short)
  local blocks = {}
  local args_type, args_optional = "table", true
  if has_properties(method.input_schema) then
    args_type = root_type(method.input_schema, base .. "Args", group.fills, blocks)
    for _, key in ipairs(type(method.input_schema.required) == "table" and method.input_schema.required or {}) do
      if key ~= group.fills then
        args_optional = false
      end
    end
  end
  local result_type = "table"
  if has_properties(method.output_schema) then
    result_type = root_type(method.output_schema, base .. "Result", nil, blocks)
  end
  local lines = {}
  if method.description ~= nil and one_line(method.description) ~= "" then
    lines[#lines + 1] = "---" .. one_line(method.description)
  end
  lines[#lines + 1] = ("---@param args%s %s"):format(args_optional and "?" or "", args_type)
  lines[#lines + 1] = ("---@return %s? result"):format(result_type)
  lines[#lines + 1] = "---@return string? error"
  lines[#lines + 1] = ("function %s.%s(args) end"):format(group.class, short)
  blocks[#blocks + 1] = table.concat(lines, "\n")
  return table.concat(blocks, "\n\n")
end

--- The methods of `doc` that `group` has helpers for, by short name.
---@param doc table
---@param group table
---@return table<string, table>
local function helpers(doc, group)
  local found = {}
  for _, method in ipairs(type(doc.methods) == "table" and doc.methods or {}) do
    local name = type(method) == "table" and method.name
    local short = type(name) == "string" and name:match("^" .. group.prefix .. "%.([%a_][%w_]*)$")
    if short then
      local props = type(method.input_schema) == "table" and method.input_schema.properties
      if not group.needs_fill or (type(props) == "table" and props[group.fills] ~= nil) then
        found[short] = method
      end
    end
  end
  return found
end

--- The text of `meta/rex_methods.lua` for the document `rex api list --json` printed.
---@param doc table
---@param opts? {version?: string}
---@return string
function M.generate(doc, opts)
  local out = {
    "---@meta",
    "-- LuaLS types for `rex.session.<method>` and `rex.client.<method>`.",
    "-- Generated by tools/rex_meta.lua from `rex api list --json`" .. (opts and opts.version and (" (" .. one_line(
      opts.version
    ) .. ")") or "") .. ".",
    "-- Do not edit: run tools/update-rex-meta.sh instead. `meta/rex_api.lua` has the rest of the API.",
  }
  for _, group in ipairs(M.GROUPS) do
    local found = helpers(doc, group)
    out[#out + 1] = ""
    out[#out + 1] = ("-- rex.%s.<method>: %s"):format(
      group.prefix,
      group.needs_fill and ("the `" .. group.prefix .. ".` methods that take `" .. group.fills .. "`")
        or ("every `" .. group.prefix .. ".` method")
    )
    out[#out + 1] = ""
    out[#out + 1] = "---@class " .. group.class
    out[#out + 1] = "local " .. group.class .. " = {}"
    for _, short in ipairs(sorted_keys(found)) do
      out[#out + 1] = ""
      out[#out + 1] = declare(group, short, found[short])
    end
  end
  return table.concat(out, "\n") .. "\n"
end

local ESCAPES = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }

---@param code integer a Unicode code point
---@return string
local function utf8_char(code)
  if code < 0x80 then
    return string.char(code)
  elseif code < 0x800 then
    return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40)
  elseif code < 0x10000 then
    return string.char(0xE0 + math.floor(code / 0x1000), 0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
  end
  return string.char(
    0xF0 + math.floor(code / 0x40000),
    0x80 + math.floor(code / 0x1000) % 0x40,
    0x80 + math.floor(code / 0x40) % 0x40,
    0x80 + code % 0x40
  )
end

--- Decodes JSON text, so the generator needs nothing but a Lua interpreter. `null` decodes to
--- nil: an object member or array item that is null is left out.
---@param text string
---@return any value nil when `text` is not JSON (or is `null`)
---@return string? error
function M.json_decode(text)
  local pos = 1
  local value

  ---@param message string
  local function fail(message)
    error(message .. " at byte " .. pos, 0)
  end

  local function skip()
    pos = text:find("[^ \t\r\n]", pos) or (#text + 1)
  end

  --- The string whose opening quote is at `pos`.
  ---@return string
  local function string_at()
    local out = {}
    pos = pos + 1
    while true do
      local stop = text:find('["\\]', pos)
      if not stop then
        fail("unterminated string")
      end
      ---@cast stop integer
      out[#out + 1] = text:sub(pos, stop - 1)
      if text:sub(stop, stop) == '"' then
        pos = stop + 1
        return table.concat(out)
      end
      local esc = text:sub(stop + 1, stop + 1)
      pos = stop
      if esc == "u" then
        local hex = text:match("^%x%x%x%x", stop + 2)
        if not hex then
          fail("bad \\u escape")
        end
        local code = assert(tonumber(hex, 16))
        pos = stop + 6
        if code >= 0xD800 and code < 0xDC00 then
          -- The first half of a surrogate pair: the second half follows.
          local low = text:match("^\\u([dD][c-fC-F]%x%x)", pos)
          if not low then
            fail("unpaired surrogate")
          end
          code = 0x10000 + (code - 0xD800) * 0x400 + (assert(tonumber(low, 16)) - 0xDC00)
          pos = pos + 6
        end
        out[#out + 1] = utf8_char(code)
      elseif ESCAPES[esc] then
        out[#out + 1] = ESCAPES[esc]
        pos = stop + 2
      else
        fail("bad escape")
      end
    end
  end

  --- What follows a member or an item: true after a comma, false after `close`.
  ---@param close string
  ---@return boolean more
  local function separator(close)
    skip()
    local char = text:sub(pos, pos)
    if char ~= "," and char ~= close then
      fail("expected ',' or '" .. close .. "'")
    end
    pos = pos + 1
    return char == ","
  end

  function value()
    skip()
    local char = text:sub(pos, pos)
    if char == '"' then
      return string_at()
    elseif char == "{" or char == "[" then
      local close = char == "{" and "}" or "]"
      local out = {}
      pos = pos + 1
      skip()
      if text:sub(pos, pos) == close then
        pos = pos + 1
        return out
      end
      repeat
        if char == "[" then
          out[#out + 1] = value()
        else
          skip()
          if text:sub(pos, pos) ~= '"' then
            fail("expected a member name")
          end
          local key = string_at()
          skip()
          if text:sub(pos, pos) ~= ":" then
            fail("expected ':'")
          end
          pos = pos + 1
          out[key] = value()
        end
      until not separator(close)
      return out
    end
    local word = text:match("^[%w%.%+%-]+", pos) or ""
    local result
    if word == "true" then
      result = true
    elseif word == "false" then
      result = false
    elseif word ~= "null" then
      result = word:match("^%-?%d+%.?%d*[eE]?[%+%-]?%d*$") and tonumber(word)
      if not result then
        fail("unexpected text")
      end
    end
    pos = pos + #word
    return result
  end

  local ok, result = pcall(function()
    local decoded = value()
    skip()
    if pos <= #text then
      fail("text after the value")
    end
    return decoded
  end)
  if not ok then
    return nil, tostring(result)
  end
  return result
end

---@param argv string[]
local function main(argv)
  if not argv[1] then
    io.stderr:write('usage: tools/rex_meta.lua LIST.json ["rex VERSION"] > meta/rex_methods.lua\n')
    os.exit(2)
  end
  local file, open_err = io.open(argv[1], "r")
  if not file then
    io.stderr:write(tostring(open_err) .. "\n")
    os.exit(1)
  end
  local text = file:read("*a")
  file:close()
  local doc, err = M.json_decode(text)
  if type(doc) ~= "table" or type(doc.methods) ~= "table" then
    io.stderr:write(argv[1] .. " is not the output of `rex api list --json`: " .. tostring(err or "no methods") .. "\n")
    os.exit(1)
  end
  io.write(M.generate(doc, { version = argv[2] }))
end

-- Run as a script (not loaded with `require`): `arg[0]` is this file.
if type(arg) == "table" and type(arg[0]) == "string" and arg[0]:match("rex_meta%.lua$") then
  main(arg)
end

return M
