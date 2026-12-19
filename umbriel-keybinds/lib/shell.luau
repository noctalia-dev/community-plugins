--!nonstrict
-- Shared shell-ish text helpers for keybind actions and .desktop Exec lines.

local M = {}

function M.trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.stripQuotes(text)
  text = M.trim(text)
  text = text:gsub('^"', ""):gsub('"$', "")
  text = text:gsub("^'", ""):gsub("'$", "")
  return text
end

function M.baseName(path)
  path = M.stripQuotes(path):gsub("[/\\]+$", "")
  return path:match("[^/\\]+$") or path
end

-- Split a command into shell-ish tokens, keeping quoted values together.
function M.tokenize(text)
  local tokens = {}
  local current = nil
  local quote = nil
  local index = 1
  text = tostring(text or "")

  while index <= #text do
    local char = text:sub(index, index)
    if quote then
      if char == quote then
        quote = nil
      elseif current then
        current = current .. char
      else
        current = ""
      end
    elseif char == '"' or char == "'" then
      quote = char
      if not current then current = "" end
    elseif char == " " or char == "\t" or char == "\n" or char == "\r" then
      if current then
        tokens[#tokens + 1] = current
        current = nil
      end
    elseif current then
      current = current .. char
    else
      current = char
    end
    index = index + 1
  end

  if current then tokens[#tokens + 1] = current end
  return tokens
end

local function lower(text)
  return tostring(text or ""):lower()
end

local SHELLS = { sh = true, bash = true, zsh = true, fish = true, ksh = true }

local TRANSPARENT_WRAPPERS = {
  nohup = { args = {} },
  setsid = { args = {} },
  command = { args = {} },
  exec = { args = { ["-a"] = true } },
  nice = { args = { ["-n"] = true, ["--adjustment"] = true }, numeric = true },
  stdbuf = { args = {
    ["-i"] = true, ["-o"] = true, ["-e"] = true,
    ["--input"] = true, ["--output"] = true, ["--error"] = true,
  } },
  chrt = { args = {}, numeric = true },
  ionice = { args = {
    ["-c"] = true, ["--class"] = true,
    ["-n"] = true, ["--classdata"] = true,
  } },
  env = { args = {
    ["-u"] = true, ["--unset"] = true,
    ["-C"] = true, ["--chdir"] = true,
    ["-S"] = true, ["--split-string"] = true,
  }, assignments = true, split = true },
  ["systemd-run"] = { args = {
    ["--unit"] = true, ["-u"] = true, ["-p"] = true, ["--property"] = true,
    ["--description"] = true, ["--slice"] = true,
    ["--working-directory"] = true, ["--uid"] = true, ["--gid"] = true,
    ["--setenv"] = true, ["-E"] = true, ["--nice"] = true,
    ["--chdir"] = true, ["--on-active"] = true, ["--on-boot"] = true,
    ["--timer-property"] = true,
  } },
}

local function tail(tokens, first)
  local out = {}
  for index = first, #tokens do out[#out + 1] = tokens[index] end
  return out
end

local function optionAction(token, args)
  if token == "--" then return "end" end
  if token == "" then return "none" end
  if args[token] then return "next" end
  if token:sub(1, 2) == "--" then
    local name = token:match("^([^=]+)=")
    if name and args[name] then return "self" end
    return "self"
  end
  if token:sub(1, 1) == "-" and token ~= "-" then
    if #token > 2 then
      local short = token:sub(1, 2)
      if args[short] then return "self" end
    end
    return "self"
  end
  return "none"
end

local function expandedTokens(value, rest)
  local out = {}
  for _, token in ipairs(M.tokenize(value)) do out[#out + 1] = token end
  for index = 1, #rest do out[#out + 1] = rest[index] end
  return out
end

-- Re-enter env option/assignment handling on a split-string expansion instead
-- of classifying the first expanded token directly as the program.
local function envSplitTokens(value, rest)
  local out = { "env" }
  for _, token in ipairs(expandedTokens(value, rest)) do out[#out + 1] = token end
  return out
end

local function unwrapTransparent(tokens, def)
  local index = 2
  while tokens[index] do
    local raw = M.stripQuotes(tokens[index])
    if raw == "--" then
      index = index + 1
      break
    elseif def.assignments and raw:match("^[%w_]+=") then
      index = index + 1
    elseif raw:sub(1, 1) == "-" and raw ~= "-" then
      local action = optionAction(raw, def.args)
      if action == "next" then
        if def.split then
          local value
          if raw == "-S" or raw == "--split-string" then
            value = tokens[index + 1]
          elseif raw:sub(1, #"--split-string=") == "--split-string=" then
            value = raw:sub(#"--split-string=" + 1)
          elseif raw:sub(1, 2) == "-S" and #raw > 2 then
            value = raw:sub(3)
          end
          if value then
            return envSplitTokens(value, tail(tokens, index + 2))
          end
        end
        index = index + 2
      elseif action == "end" then
        index = index + 1
        break
      else
        if def.split then
          local value
          if raw:sub(1, #"--split-string=") == "--split-string=" then
            value = raw:sub(#"--split-string=" + 1)
          elseif raw:sub(1, 2) == "-S" and #raw > 2 then
            value = raw:sub(3)
          end
          if value then
            return envSplitTokens(value, tail(tokens, index + 1))
          end
        end
        index = index + 1
      end
    else
      break
    end
  end
  if def.numeric and tokens[index] then
    local token = M.stripQuotes(tokens[index])
    if token:match("^[+-]?%d+$") then index = index + 1 end
  end
  return tail(tokens, index)
end

-- Pure wrapper unwrapping shared by format and desktop. Returns a
-- classification and the tokens starting at the real command:
--   kind = "program" | "app" | "desktop" | "shell" | "empty"
function M.unwrap(tokens)
  local current = {}
  for index = 1, #(tokens or {}) do current[index] = tokens[index] end
  if #current == 0 then return { kind = "empty", tokens = {} } end

  local guard = 0
  while #current > 0 and guard < 32 do
    guard = guard + 1
    local firstRaw = M.stripQuotes(current[1] or "")
    local first = M.baseName(firstRaw):lower()

    if SHELLS[first] then
      return { kind = "shell", tokens = current }
    end

    local def = TRANSPARENT_WRAPPERS[first]
    if def then
      current = unwrapTransparent(current, def)
      if #current == 0 then return { kind = "empty", tokens = {} } end
    elseif first == "flatpak" or first == "snap" then
      local index = 2
      while current[index] and M.baseName(M.stripQuotes(current[index])):lower() ~= "run" do
        index = index + 1
      end
      if not current[index] then return { kind = "empty", tokens = {} } end
      index = index + 1
      while current[index] do
        local token = M.stripQuotes(current[index])
        if token == "--" then
          index = index + 1
          break
        elseif token:sub(1, 1) == "-" or token:match("=") or token:match("^%d+$") then
          index = index + 1
        else
          break
        end
      end
      local remaining = tail(current, index)
      if #remaining == 0 then return { kind = "empty", tokens = {} } end
      return { kind = "app", tokens = remaining }
    elseif first == "gtk-launch" then
      local index = 2
      while current[index] and M.stripQuotes(current[index]):sub(1, 1) == "-" do
        index = index + 1
      end
      local remaining = tail(current, index)
      if #remaining == 0 then return { kind = "empty", tokens = {} } end
      return { kind = "desktop", tokens = remaining }
    elseif first == "gio" then
      if current[2] and M.baseName(M.stripQuotes(current[2])):lower() == "launch" then
        local index = 3
        while current[index] and M.stripQuotes(current[index]):sub(1, 1) == "-" do
          index = index + 1
        end
        local remaining = tail(current, index)
        if #remaining == 0 then return { kind = "empty", tokens = {} } end
        return { kind = "desktop", tokens = remaining }
      end
      return { kind = "program", tokens = current }
    elseif first == "uwsm" then
      local index = 2
      while current[index] do
        local token = M.stripQuotes(current[index])
        local name = M.baseName(token):lower()
        if token == "--" then
          index = index + 1
          break
        elseif name == "app" or name == "run" then
          index = index + 1
          if current[index] == "--" then index = index + 1 end
          break
        elseif token:sub(1, 1) == "-" then
          index = index + 1
        else
          break
        end
      end
      current = tail(current, index)
      if #current == 0 then return { kind = "empty", tokens = {} } end
    else
      return { kind = "program", tokens = current }
    end
  end

  if #current == 0 then return { kind = "empty", tokens = {} } end
  return { kind = "program", tokens = current }
end

return M
