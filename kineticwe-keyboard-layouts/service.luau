--!nonstrict
-- KineticWE keyboard layout bridge service.
--
-- Watches the compositor's /Layouts DBus interface (org.kde.KeyboardLayouts)
-- and publishes a single plain-data table on noctalia.state key
-- "keyboard_layout" for the widget entry:
--
--   { ok = true, current = 1,
--     layouts = { { code = "us", short = "", name = "English (US)" },
--                 { code = "latam", short = "lat", name = "Spanish (Latin American)" } },
--     qdbus = "qdbus-qt6" }
--   { ok = false, reason = "missing-qdbus" | "missing-interface" }
--
-- "current" is the zero-based index of the active layout. Each layout's
-- fields come straight from getLayoutsList(): code, short display name
-- (KineticWE's [Layout] DisplayNames entry, often empty), and long name.

local QDBUS = nil
local refreshing = false
local refreshQueued = false
local lastPublished = nil

local function findQdbus()
  for _, name in ipairs({ "qdbus-qt6", "qdbus6", "qdbus" }) do
    if noctalia.commandExists(name) then
      return name
    end
  end
  return nil
end

local function publish(state)
  noctalia.state.set("keyboard_layout", state)
  lastPublished = state
end

-- getLayoutsList has type a(sss) and qdbus can only print it with --literal:
--   [Argument: a(sss) {[Argument: (sss) "us", "", "English (US)"], ...}]
-- The quoted strings arrive in code/short/name triples, in list order.
local function parseLayoutsList(out)
  local tokens = {}
  for s in string.gmatch(out, '"([^"]*)"') do
    table.insert(tokens, s)
  end
  local layouts = {}
  local i = 1
  while i + 2 <= #tokens do
    table.insert(layouts, { code = tokens[i], short = tokens[i + 1], name = tokens[i + 2] })
    i = i + 3
  end
  return layouts
end

local function signatureOf(layouts, current)
  local parts = { tostring(current) }
  for _, layout in ipairs(layouts) do
    table.insert(parts, layout.code .. "/" .. layout.short .. "/" .. layout.name)
  end
  return table.concat(parts, ",")
end

local function finishRefresh()
  refreshing = false
  if refreshQueued then
    refreshQueued = false
    refresh()
  end
end

function refresh()
  if refreshing then
    -- Coalesce signal bursts into a single follow-up query.
    refreshQueued = true
    return
  end
  refreshing = true

  if QDBUS == nil then
    QDBUS = findQdbus()
    if QDBUS == nil then
      publish({ ok = false, reason = "missing-qdbus" })
      finishRefresh()
      return
    end
  end

  noctalia.runAsync(QDBUS .. " org.kde.KWin /Layouts org.kde.KeyboardLayouts.getLayout", function(res)
    if res.exitCode ~= 0 then
      publish({ ok = false, reason = "missing-interface" })
      finishRefresh()
      return
    end
    local current = tonumber(noctalia.string.trim(res.stdout))
    if current == nil then
      publish({ ok = false, reason = "missing-interface" })
      finishRefresh()
      return
    end
    noctalia.runAsync(
      QDBUS .. " --literal org.kde.KWin /Layouts org.kde.KeyboardLayouts.getLayoutsList",
      function(res2)
        if res2.exitCode ~= 0 then
          publish({ ok = false, reason = "missing-interface" })
          finishRefresh()
          return
        end
        local layouts = parseLayoutsList(res2.stdout)
        local signature = signatureOf(layouts, current)
        local unchanged = lastPublished
          and lastPublished.ok
          and lastPublished.signature == signature
        if not unchanged then
          publish({ ok = true, current = current, layouts = layouts, qdbus = QDBUS, signature = signature })
        end
        finishRefresh()
      end
    )
  end)
end

local function onMonitorLine(line)
  -- Any of: member=layoutChanged, member=layoutListChanged. Re-query rather
  -- than parse arguments: it is cheap and always yields a consistent snapshot.
  if string.find(line, "member=") then
    refresh()
  end
end

local function startMonitor()
  if not noctalia.commandExists("dbus-monitor") then
    noctalia.log("dbus-monitor not found; falling back to polling only")
    return
  end
  noctalia.runStream(
    "dbus-monitor --session"
      .. " \"type='signal',interface='org.kde.KeyboardLayouts'\"",
    onMonitorLine
  )
end

-- Startup: query immediately, then keep a slow poll as a self-healing net
-- (recovers when the monitor dies or the compositor gains /Layouts after a
-- rebuild). Signal-driven refreshes make updates feel instant.
refresh()
startMonitor()
noctalia.setUpdateInterval(5000)

function update()
  refresh()
end
