--!strict
-- XDG Desktop Entry Exec= parsing, field-code stripping, and argv construction.
-- Decodes desktop string escapes (\s, \n, \t, \r, \\) inside the quote-aware
-- tokenizer so sequences like "dir\\" do not break double-quote state.

local utf8_lower = require("./utf8_lower.luau")

local M = {}

local trim = utf8_lower.trim

-- Strip XDG desktop field codes (%f %F %u %U %d %D %n %N %i %c %k %m) and turn %% into %.
function M.stripFieldCodes(s: string): string
  local out = string.gsub(s, "%%([fFuUdDnNickm%%])", function(ch: string): string
    if ch == "%" then
      return "%"
    end
    return ""
  end)
  return out
end

-- Quote-aware Exec= splitter that decodes desktop escapes (\s, \n, \t, \r, \\)
-- and double-quote escapes (\", \`, \$, \\) in a single pass.
function M.splitExecWords(rawExec: string): { string }
  local args: { string } = {}
  local cur: { string } = {}
  local inSingle = false
  local inDouble = false
  local len = #rawExec
  local i = 1

  while i <= len do
    local ch = string.sub(rawExec, i, i)
    if ch == "\\" and not inSingle and i < len then
      local nextCh = string.sub(rawExec, i + 1, i + 1)
      if inDouble then
        if nextCh == '"' or nextCh == "`" or nextCh == "$" or nextCh == "\\" then
          table.insert(cur, nextCh)
          i += 2
          continue
        elseif nextCh == "s" then
          table.insert(cur, " ")
          i += 2
          continue
        elseif nextCh == "n" then
          table.insert(cur, "\n")
          i += 2
          continue
        elseif nextCh == "t" then
          table.insert(cur, "\t")
          i += 2
          continue
        elseif nextCh == "r" then
          table.insert(cur, "\r")
          i += 2
          continue
        end
      else
        if nextCh == "s" then
          table.insert(cur, " ")
          i += 2
          continue
        elseif nextCh == "n" then
          table.insert(cur, "\n")
          i += 2
          continue
        elseif nextCh == "t" then
          table.insert(cur, "\t")
          i += 2
          continue
        elseif nextCh == "r" then
          table.insert(cur, "\r")
          i += 2
          continue
        elseif nextCh == "\\" or nextCh == '"' or nextCh == "'" then
          table.insert(cur, nextCh)
          i += 2
          continue
        end
      end
    end

    if ch == "'" and not inDouble then
      inSingle = not inSingle
    elseif ch == '"' and not inSingle then
      inDouble = not inDouble
    elseif (ch == " " or ch == "\t") and not inSingle and not inDouble then
      if #cur > 0 then
        table.insert(args, table.concat(cur))
        cur = {}
      end
    else
      table.insert(cur, ch)
    end
    i += 1
  end

  if #cur > 0 then
    table.insert(args, table.concat(cur))
  end

  return args
end

-- Build a clean argv array suitable for noctalia.runAsync(argv).
-- Drops standalone Flatpak file-forwarding markers (@@u, @@) and empty field-code tokens,
-- while preserving arguments that merely contain "@@" as a substring.
function M.buildArgv(rawExec: string?): { string }
  if rawExec == nil or rawExec == "" then
    return {}
  end
  local rawArgv = M.splitExecWords(rawExec)
  local argv: { string } = {}
  for i = 1, #rawArgv do
    local word = rawArgv[i]
    if word == "@@u" or word == "@@" then
      continue
    end
    local cleaned = M.stripFieldCodes(word)
    if cleaned ~= "" then
      table.insert(argv, cleaned)
    end
  end
  return argv
end

-- Format a shell-safe command string for Terminal=true entries via noctalia.runInTerminal.
function M.buildTerminalCommand(rawExec: string?): string
  local argv = M.buildArgv(rawExec)
  if #argv == 0 then
    return ""
  end
  local parts: { string } = table.create(#argv)
  for i = 1, #argv do
    local arg = argv[i]
    if arg == "" or string.find(arg, "[^%w_%-%.%/:=@,+]") ~= nil then
      parts[i] = "'" .. string.gsub(arg, "'", "'\\''") .. "'"
    else
      parts[i] = arg
    end
  end
  return trim(table.concat(parts, " "))
end

return M
