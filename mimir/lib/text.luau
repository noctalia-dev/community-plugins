-- Pure markdown helpers for the Mimir panel. No host APIs, no side effects.

local M = {}

--[[
  Split markdown into segments alternating between plain text and fenced code:
    { is_code = false, text = "..." }
    { is_code = true,  lang = "lua", code = "print('hi')" }
  Text without fences is the common case, so it takes a plain find fast path
  instead of scanning every line inside a CPU-budgeted plugin callback.
]]
function M.split_markdown_code_blocks(markdown: string?)
  if type(markdown) ~= "string" or markdown == "" then
    return { { is_code = false, text = "" } }
  end
  if markdown:find("```", 1, true) == nil and markdown:find("~~~", 1, true) == nil then
    return { { is_code = false, text = markdown } }
  end

  local segments = {}
  local open = false
  local lang = ""
  local buffer = {}
  local plain = {}
  local function flush_plain()
    if #plain > 0 then
      table.insert(segments, { is_code = false, text = table.concat(plain, "\n") })
      plain = {}
    end
  end
  for line in (markdown .. "\n"):gmatch("([^\n]*)\n") do
    local stripped = (line:gsub("^%s*(.-)%s*$", "%1"))
    if not open then
      local fence = stripped:match("^```(.*)$") or stripped:match("^~~~(.*)$")
      if fence ~= nil then
        flush_plain()
        open = true
        lang = (fence:gsub("^%s*(.-)%s*$", "%1"))
        buffer = {}
      else
        table.insert(plain, line)
      end
    elseif stripped:match("^```%s*$") or stripped:match("^~~~%s*$") then
      flush_plain()
      table.insert(segments, { is_code = true, lang = lang, code = table.concat(buffer, "\n") })
      open = false
      lang = ""
      buffer = {}
    else
      table.insert(buffer, line)
    end
  end
  if open and #buffer > 0 then
    table.insert(segments, { is_code = true, lang = lang, code = table.concat(buffer, "\n") })
  else
    flush_plain()
  end
  return segments
end

return M
