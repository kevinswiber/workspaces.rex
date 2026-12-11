-- Helpers that behave the same under GopherLua (Lua 5.1), LuaJIT, and Lua 5.4.
-- The "%z" pattern class only exists in Lua 5.1, so NUL handling uses plain finds.
local M = {}

function M.has_nul(text)
  return text:find("\0", 1, true) ~= nil
end

-- Splits text on NUL bytes and drops empty fields.
function M.split_nul(text)
  local parts, start = {}, 1
  while start <= #text do
    local stop = text:find("\0", start, true)
    local piece = text:sub(start, (stop or #text + 1) - 1)
    if piece ~= "" then
      parts[#parts + 1] = piece
    end
    if not stop then
      break
    end
    start = stop + 1
  end
  return parts
end

return M
