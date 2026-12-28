-- Pure Todo.txt parsing + string mutation helpers.
-- No noctalia imports: shared by widget.luau and panel.luau, trivially testable.
--
-- Conventions (todo.txt spec):
--   - Every non-empty, non-comment line is a task.
--   - A task is completed when its line (after leading whitespace) starts with "x ".
--   - Lines starting with "#" are comments (skipped).
--
local M = {}

-- Count open/total tasks and return the task list.
-- Returns (tasks, openCount, totalCount).
-- task = { line = 1-based file line number, text = display text (x stripped), done = bool }
function M.parse(content)
  if not content or content == "" then
    return {}, 0, 0
  end

  local tasks, open, total = {}, 0, 0
  local pos, len, fileLineNum = 1, #content, 0
  while pos <= len do
    fileLineNum = fileLineNum + 1
    local nl = content:find("\n", pos, false)
    local line = nl and content:sub(pos, nl - 1) or content:sub(pos)

    local trimmed = line:match("^%s*(.-)%s*$") or ""
    if trimmed ~= "" and not trimmed:match("^#") then
      total = total + 1

      local stripped = line:match("^%s*(.-)$") or ""
      local done = (stripped:match("^x[ \t]") ~= nil) or (stripped == "x")
      local display = stripped
      if done then
        display = stripped:sub(3) -- strip the "x " (or bare "x") prefix
      end

      tasks[#tasks + 1] = { line = fileLineNum, text = display, done = done }
      if not done then open = open + 1 end
    end

    pos = nl and nl + 1 or len + 1
  end

  return tasks, open, total
end

-- Apply `transform(lineNum, line) -> newLine` to each line of `content`,
-- preserving newlines exactly. `newLine` may be a string (replace) or nil (keep line).
local function mapLines(content, transform)
  local out = {}
  local n, pos, len = 0, 1, #content
  while pos <= len do
    local nl = content:find("\n", pos, false)
    local line = nl and content:sub(pos, nl - 1) or content:sub(pos)
    n = n + 1

    local replaced = line
    if transform then
      local newLine = transform(n, line)
      if newLine ~= nil then
        replaced = newLine
      end
    end

    if nl then
      table.insert(out, replaced)
      table.insert(out, "\n")
      pos = nl + 1
    else
      table.insert(out, replaced)
      pos = len + 1
    end
  end
  return table.concat(out, "")
end

-- Toggle the done state of the task on the given 1-based file line number.
-- Adds "x " to an open task, removes it from a completed one.
function M.toggleDone(content, lineNum)
  return mapLines(content, function(n, line)
    if n ~= lineNum then return line end

    local leadingWs = line:match("^%s*")
    local stripped = line:sub(#leadingWs + 1)
    local wasDone = (stripped:match("^x[ \t]") ~= nil) or (stripped == "x")

    if wasDone then
      -- return it: drop the x prefix
      if stripped == "x" then
        return leadingWs
      end
      return leadingWs .. stripped:sub(3)
    else
      -- complete it: add the x prefix
      return leadingWs .. "x " .. stripped
    end
  end)
end

-- Append `text` as a new task line, preserving the file's trailing-newline convention.
function M.append(content, text)
  if not content or content == "" then
    return text .. "\n"
  end
  if content:sub(-1) == "\n" then
    return content .. text .. "\n"
  else
    return content .. "\n" .. text .. "\n"
  end
end

return M
