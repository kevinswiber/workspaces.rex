-- Minimal stand-ins for the parts of Rex's Lua API that the specs use, so they
-- run under plain luajit or lua5.4. Under `rex do` the real API is used and
-- install() does nothing. Written for Lua 5.1 syntax so GopherLua can load it.
local M = { actions = {} }

local function shell_quote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function read_all(path)
  local file = io.open(path, "rb")
  if not file then
    return ""
  end
  local text = file:read("*a")
  file:close()
  return text
end

-- Runs argv through io.popen with every argument single-quoted. Returns the
-- table that rex.exec returns: ok, code, stdout, and stderr.
local function exec(argv)
  assert(type(argv) == "table" and #argv > 0, "rex.exec requires an argv table")
  local parts = {}
  for i, arg in ipairs(argv) do
    parts[i] = shell_quote(arg)
  end
  local err_path, code_path = os.tmpname(), os.tmpname()
  local command = "{ "
    .. table.concat(parts, " ")
    .. " 2>"
    .. shell_quote(err_path)
    .. "; echo $? >"
    .. shell_quote(code_path)
    .. "; }"
  local pipe = assert(io.popen(command, "r"))
  local stdout = pipe:read("*a")
  pipe:close()
  local code = tonumber(read_all(code_path):match("%d+")) or 127
  local stderr = read_all(err_path)
  os.remove(err_path)
  os.remove(code_path)
  return { ok = code == 0, code = code, stdout = stdout, stderr = stderr }
end

local function utf8_char(code)
  if code < 0x80 then
    return string.char(code)
  end
  if code < 0x800 then
    return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40)
  end
  if code < 0x10000 then
    return string.char(0xE0 + math.floor(code / 0x1000), 0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
  end
  return string.char(
    0xF0 + math.floor(code / 0x40000),
    0x80 + math.floor(code / 0x1000) % 0x40,
    0x80 + math.floor(code / 0x40) % 0x40,
    0x80 + code % 0x40
  )
end

local escapes = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }

-- Returns the decoded value, or nil and a message. JSON null decodes to nil.
local function decode(text)
  local pos = 1
  local function fail(message)
    error({ message = message .. " at offset " .. pos }, 0)
  end
  local function skip()
    pos = text:find("[^ \t\r\n]", pos) or #text + 1
  end
  local value

  local function string_value()
    local out = {}
    pos = pos + 1
    while true do
      local char = text:sub(pos, pos)
      if char == "" then
        fail("unterminated string")
      end
      if char == '"' then
        pos = pos + 1
        return table.concat(out)
      end
      if char == "\\" then
        local esc = text:sub(pos + 1, pos + 1)
        if esc == "u" then
          local hex = text:match("^%x%x%x%x", pos + 2)
          if not hex then
            fail("bad unicode escape")
          end
          local code = tonumber(hex, 16)
          pos = pos + 6
          if code >= 0xD800 and code < 0xDC00 then
            local low = text:match("^\\u(%x%x%x%x)", pos)
            if not low then
              fail("bad surrogate pair")
            end
            code = 0x10000 + (code - 0xD800) * 0x400 + (tonumber(low, 16) - 0xDC00)
            pos = pos + 6
          end
          out[#out + 1] = utf8_char(code)
        else
          if not escapes[esc] then
            fail("bad escape")
          end
          out[#out + 1] = escapes[esc]
          pos = pos + 2
        end
      elseif char:byte() < 0x20 then
        fail("control character in string")
      else
        out[#out + 1] = char
        pos = pos + 1
      end
    end
  end

  function value()
    skip()
    local char = text:sub(pos, pos)
    if char == "{" then
      local object = {}
      pos = pos + 1
      skip()
      if text:sub(pos, pos) == "}" then
        pos = pos + 1
        return object
      end
      while true do
        skip()
        if text:sub(pos, pos) ~= '"' then
          fail("expected a string key")
        end
        local key = string_value()
        skip()
        if text:sub(pos, pos) ~= ":" then
          fail("expected ':'")
        end
        pos = pos + 1
        object[key] = value()
        skip()
        local next_char = text:sub(pos, pos)
        pos = pos + 1
        if next_char == "}" then
          return object
        end
        if next_char ~= "," then
          pos = pos - 1
          fail("expected ',' or '}'")
        end
      end
    elseif char == "[" then
      local array, n = {}, 0
      pos = pos + 1
      skip()
      if text:sub(pos, pos) == "]" then
        pos = pos + 1
        return array
      end
      while true do
        n = n + 1
        array[n] = value()
        skip()
        local next_char = text:sub(pos, pos)
        pos = pos + 1
        if next_char == "]" then
          return array
        end
        if next_char ~= "," then
          pos = pos - 1
          fail("expected ',' or ']'")
        end
      end
    elseif char == '"' then
      return string_value()
    end
    for literal, result in pairs({ ["true"] = true, ["false"] = false }) do
      if text:sub(pos, pos + #literal - 1) == literal then
        pos = pos + #literal
        return result
      end
    end
    if text:sub(pos, pos + 3) == "null" then
      pos = pos + 4
      return nil
    end
    local number = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
    if number and number ~= "" and tonumber(number) then
      pos = pos + #number
      return tonumber(number)
    end
    fail("unexpected character")
  end

  local ok, result = pcall(function()
    local decoded = value()
    skip()
    if pos <= #text then
      fail("trailing characters")
    end
    return decoded
  end)
  if ok then
    return result
  end
  if type(result) == "table" then
    return nil, result.message
  end
  return nil, tostring(result)
end

local function encode_string(text)
  local escaped = text:gsub('[%c"\\]', function(char)
    local named = ({ ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" })[char]
    return named or string.format("\\u%04x", char:byte())
  end)
  return '"' .. escaped .. '"'
end

local function is_array(value)
  local count = 0
  for _ in pairs(value) do
    count = count + 1
  end
  for i = 1, count do
    if value[i] == nil then
      return false
    end
  end
  return true
end

local function encode(value, options)
  local indent = options and options.indent
  local function write(item, depth)
    local kind = type(item)
    if kind == "string" then
      return encode_string(item)
    end
    if kind == "number" or kind == "boolean" then
      return tostring(item)
    end
    if kind ~= "table" then
      error("cannot encode a " .. kind, 0)
    end
    local pad = indent and "\n" .. string.rep("  ", depth + 1) or ""
    local close = indent and "\n" .. string.rep("  ", depth) or ""
    local items = {}
    if is_array(item) then
      if #item == 0 then
        return "[]"
      end
      for i, element in ipairs(item) do
        items[i] = pad .. write(element, depth + 1)
      end
      return "[" .. table.concat(items, ",") .. close .. "]"
    end
    local keys = {}
    for key in pairs(item) do
      keys[#keys + 1] = tostring(key)
    end
    table.sort(keys)
    for i, key in ipairs(keys) do
      items[i] = pad .. encode_string(key) .. (indent and ": " or ":") .. write(item[key], depth + 1)
    end
    return "{" .. table.concat(items, ",") .. close .. "}"
  end
  local ok, result = pcall(write, value, 0)
  if ok then
    return result
  end
  return nil, tostring(result)
end

-- Defines a global rex table when none exists. Returns true if it stubbed.
function M.install()
  if type(rex) == "table" then
    return false
  end
  ---@diagnostic disable-next-line: missing-fields
  _G.rex = {
    exec = exec,
    json = { decode = decode, encode = encode },
    action = function(spec)
      M.actions[spec.name] = spec.run
    end,
  }
  return true
end

M.exec, M.decode, M.encode = exec, decode, encode

return M
