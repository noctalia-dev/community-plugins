local text = ""

local function shellQuote(s)
  return "'" .. (s:gsub("'", "'\\''")) .. "'"
end

local function templateDir()
  local dir = noctalia.getConfig("template_dir")
  if dir and dir ~= "" then return noctalia.expandPath(dir) end

  local xdg = noctalia.getenv("XDG_CONFIG_HOME")
  if not xdg or xdg == "" then
    xdg = (noctalia.getenv("HOME") or "") .. "/.config"
  end
  return xdg .. "/clckwrd/templates"
end

-- nil means: use the built-in template
local function templatePath()
  local name = noctalia.getConfig("template")
  if not name or name == "" then return nil end
  local path
  if name:find("/", 1, true) then
    path = noctalia.expandPath(name)          -- picked via the file dialog
  else
    if name:sub(-4) ~= ".ron" then name = name .. ".ron" end
    path = templateDir() .. "/" .. name       -- typed template name
  end
  if noctalia.fileExists(path) then return path end
  noctalia.log("template not found: " .. path)
  return nil
end

-- No -q: clckwrd has to keep running and print a line per update.
local function buildCmd()
  local cmd = noctalia.getConfig("command")
  local path = templatePath()
  if path then cmd = cmd .. " --path " .. shellQuote(path) end
  return cmd
end

local function render()
  local props = {
    text       = text,
    fontSize   = noctalia.getConfig("font_size"),
    fontWeight = noctalia.getConfig("font_weight"),
    color      = noctalia.getConfig("color"),
    textAlign  = "center",
  }
  local family = noctalia.getConfig("typeface")
  if family and family ~= "" then props.fontFamily = family end

  desktopWidget.render(ui.column({ padding = 12, align = "center" }, {
    ui.label(props),
  }))
end

-- The editor rebuilds the widget on every keystroke. The delay debounces that:
-- a replaced widget's process group is killed before clckwrd gets started.
-- Until then, show the last line of the same command (e.g. while editing fonts).
local cmd = buildCmd()
local cacheKey = "line:" .. cmd
text = noctalia.state.get(cacheKey) or ""

noctalia.runStream("sleep 1; exec " .. cmd, function(line)
  text = line
  noctalia.state.set(cacheKey, line)
  render()
end)

function update()
  render()
end
