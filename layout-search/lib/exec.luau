--!strict
-- XDG Desktop Entry Exec= parsing, field-code stripping, and argv construction.
-- Decodes desktop string escapes (\s, \n, \t, \r, \\) inside the quote-aware
-- tokenizer so sequences like "dir\\" do not break double-quote state.

local utf8_lower = require("./utf8_lower.luau")

local M = {}

local trim = utf8_lower.trim

-- Strip XDG desktop field codes (%f %F %u %U %d %D %n %N %i %c %k %m) and turn %% into %.
-- Expands %c to displayName and %k to desktopPath when provided.
function M.stripFieldCodes(s: string, displayName: string?, desktopPath: string?): string
  local out = string.gsub(s, "%%([fFuUdDnNickm%%])", function(ch: string): string
    if ch == "%" then
      return "%"
    elseif ch == "c" then
      return if displayName ~= nil and displayName ~= "" then displayName else ""
    elseif ch == "k" then
      return if desktopPath ~= nil and desktopPath ~= "" then desktopPath else ""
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
  local hasToken = false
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
          hasToken = true
          i += 2
          continue
        elseif nextCh == "s" then
          table.insert(cur, " ")
          hasToken = true
          i += 2
          continue
        elseif nextCh == "n" then
          table.insert(cur, "\n")
          hasToken = true
          i += 2
          continue
        elseif nextCh == "t" then
          table.insert(cur, "\t")
          hasToken = true
          i += 2
          continue
        elseif nextCh == "r" then
          table.insert(cur, "\r")
          hasToken = true
          i += 2
          continue
        end
      else
        if nextCh == "s" then
          table.insert(cur, " ")
          hasToken = true
          i += 2
          continue
        elseif nextCh == "n" then
          table.insert(cur, "\n")
          hasToken = true
          i += 2
          continue
        elseif nextCh == "t" then
          table.insert(cur, "\t")
          hasToken = true
          i += 2
          continue
        elseif nextCh == "r" then
          table.insert(cur, "\r")
          hasToken = true
          i += 2
          continue
        elseif nextCh == "\\" or nextCh == '"' or nextCh == "'" or nextCh == " " then
          table.insert(cur, nextCh)
          hasToken = true
          i += 2
          continue
        end
      end
    end

    if ch == "'" and not inDouble then
      inSingle = not inSingle
      hasToken = true
    elseif ch == '"' and not inSingle then
      inDouble = not inDouble
      hasToken = true
    elseif (ch == " " or ch == "\t") and not inSingle and not inDouble then
      if hasToken then
        table.insert(args, table.concat(cur))
        cur = {}
        hasToken = false
      end
    else
      table.insert(cur, ch)
      hasToken = true
    end
    i += 1
  end

  if hasToken then
    table.insert(args, table.concat(cur))
  end

  return args
end

-- Build a clean argv array suitable for noctalia.runAsync(argv).
-- Drops standalone Flatpak file-forwarding markers (@@u, @@) and empty field-code tokens,
-- while preserving explicit empty quoted arguments and arguments that merely contain "@@".
function M.buildArgv(rawExec: string?, displayName: string?, desktopPath: string?): { string }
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
    if word == "" then
      table.insert(argv, "")
    else
      local cleaned = M.stripFieldCodes(word, displayName, desktopPath)
      if cleaned ~= "" then
        table.insert(argv, cleaned)
      end
    end
  end
  return argv
end

-- Format a shell-safe command string for Terminal=true entries via noctalia.runInTerminal.
function M.buildTerminalCommand(rawExec: string?, displayName: string?, desktopPath: string?): string
  local argv = M.buildArgv(rawExec, displayName, desktopPath)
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
