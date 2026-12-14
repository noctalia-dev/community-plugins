--!nonstrict
-- Display Profiles: headless service for niri.
--
-- Layouts are remembered per *setup*: the set of connected monitors, keyed by
-- each monitor's "make model serial". Saving (Save / Save setup in the popup)
-- stores every connected output's on/off, mode, scale, transform and position
-- for that set. Whenever the set of connected monitors changes:
--   * a saved setup   -> its layout is re-applied
--   * a new setup     -> defaults: every screen on, automatic position, and per
--                        output the rule / native mode at its highest refresh
--                        rate / physical-DPI scale
-- Always: if the laptop panel is the only connected output (or no screen is
-- lit at all) it is turned on.
-- Changes are runtime-only (`niri msg output ...`); nothing is written to
-- niri's config.
--
-- IPC:
--   noctalia msg plugin tiehung23/display-profiles:profiles all apply     re-apply mode/scale to every output
--   noctalia msg plugin tiehung23/display-profiles:profiles all restore   re-apply the saved layout of this setup (or defaults)
--   noctalia msg plugin tiehung23/display-profiles:profiles all save      save the current layout for this setup
--   noctalia msg plugin tiehung23/display-profiles:profiles all forget    forget the saved layout for this setup
--   noctalia msg plugin tiehung23/display-profiles:profiles all status    notify current outputs and setup key

local COMMAND_TIMEOUT_MS = 5000
local POLL_INTERVAL_MS = 15000 -- fallback in case an output event is missed

local SETUPS_PATH = "~/.config/noctalia/display-setups.json" -- layouts saved per set of monitors
local MIN_MANUAL_GAP_S = 2 -- niri+noctalia can crash on rapid back-to-back scale changes

local known = {} -- connector -> true for outputs already handled
local lastManualAt = 0
local busy = false
local pending = false
local forceAll = false
local forceSetup = false
local lastSetupKey = nil -- nil until the first refresh
local currentKeys = {} -- connector -> per-output key inside the current setup
local currentEntry = nil -- saved entry for the current setup, if any
local guardTries = 0 -- stop retrying "turn the panel on" if niri keeps refusing

local function cfg(key, fallback)
  local v = noctalia.getConfig(key)
  if v == nil then
    return fallback
  end
  return v
end

local function fmtScale(s)
  local text = string.format("%.2f", s):gsub("0+$", ""):gsub("%.$", "")
  return text
end

local function fmtRefresh(mhz)
  return string.format("%.3f", mhz / 1000)
end

local function isInternal(connector)
  return connector:match("^eDP") ~= nil or connector:match("^LVDS") ~= nil or connector:match("^DSI") ~= nil
end

-- Rule syntax: "<match> = [WxH][@Hz] [xScale]"  (match: connector, or a substring
-- of "make model serial", case-insensitive)
local function parseRule(raw)
  if type(raw) ~= "string" then
    return nil
  end
  local lhs, rhs = raw:match("^%s*(.-)%s*=%s*(.-)%s*$")
  if lhs == nil or lhs == "" then
    return nil
  end
  local rule = { match = lhs:lower() }
  local w, h = rhs:match("(%d+)[xX](%d+)")
  if w then
    rule.width, rule.height = tonumber(w), tonumber(h)
  end
  local hz = rhs:match("@%s*(%d+%.?%d*)")
  if hz then
    rule.refresh = tonumber(hz)
  end
  -- scale token must start a word ("x1.25"), so the "x1440" in "2560x1440" is not read as one
  local sc = (" " .. rhs):match("%s[xX%*]%s*(%d+%.?%d*)")
  if sc then
    rule.scale = tonumber(sc)
  end
  return rule
end

local function identOf(raw)
  return noctalia.string.trim(string.format("%s %s %s", raw.make or "", raw.model or "", raw.serial or ""))
end

local function isOutput(raw)
  return type(raw) == "table"
end

-- connector -> key of that output inside the setup ("make model serial"; two
-- identical monitors without a serial also get their connector appended)
local function outputKeys(outputs)
  local count, keys = {}, {}
  for connector, raw in pairs(outputs) do
    if isOutput(raw) then
      local id = identOf(raw)
      if id == "" then
        id = connector
      end
      keys[connector] = id
      count[id] = (count[id] or 0) + 1
    end
  end
  for connector, id in pairs(keys) do
    if count[id] > 1 then
      keys[connector] = id .. " @" .. connector
    end
  end
  return keys
end

local function setupKeyOf(keys)
  local list = {}
  for _, id in pairs(keys) do
    table.insert(list, id)
  end
  table.sort(list)
  return table.concat(list, " + ")
end

local function loadSetups()
  local text = noctalia.readFile(SETUPS_PATH)
  local data = text and noctalia.json.decode(text) or nil
  return type(data) == "table" and data or {}
end

local function writeSetups(data)
  local text = noctalia.json.encode(data, true)
  if text then
    noctalia.writeFile(SETUPS_PATH, text)
  end
end

local function savedFor(connector)
  if currentEntry == nil or type(currentEntry.outputs) ~= "table" then
    return nil
  end
  local key = currentKeys[connector]
  local saved = key and currentEntry.outputs[key] or nil
  return type(saved) == "table" and saved or nil
end

local function ruleFor(connector, raw)
  -- the layout saved for this setup wins over everything
  local saved = savedFor(connector)
  if saved ~= nil and saved.on ~= false then
    return {
      width = tonumber(saved.width),
      height = tonumber(saved.height),
      refresh = saved.mhz and tonumber(saved.mhz) / 1000 or nil,
      scale = tonumber(saved.scale),
    }
  end

  local rules = cfg("rules", {})
  if type(rules) ~= "table" then
    return nil
  end
  local ident = string.lower(string.format("%s %s %s", raw.make or "", raw.model or "", raw.serial or ""))
  local conn = connector:lower()
  local byIdent = nil
  for _, line in ipairs(rules) do
    local rule = parseRule(line)
    if rule then
      if rule.match == conn then
        return rule -- exact connector match wins
      elseif byIdent == nil and ident:find(rule.match, 1, true) then
        byIdent = rule
      end
    end
  end
  return byIdent
end

local function pickMode(raw, rule)
  local modes = raw.modes or {}
  if #modes == 0 then
    return nil
  end
  local width, height
  if rule and rule.width then
    width, height = rule.width, rule.height
  else
    for _, m in ipairs(modes) do
      if m.is_preferred then
        width, height = m.width, m.height
        break
      end
    end
    if width == nil then
      width, height = modes[1].width, modes[1].height
    end
  end

  local best = nil
  for _, m in ipairs(modes) do
    if m.width == width and m.height == height then
      if rule and rule.refresh then
        -- closest to the requested rate
        if best == nil or math.abs(m.refresh_rate / 1000 - rule.refresh) < math.abs(best.refresh_rate / 1000 - rule.refresh) then
          best = m
        end
      elseif cfg("auto_refresh", true) then
        if best == nil or m.refresh_rate > best.refresh_rate then
          best = m
        end
      elseif m.is_preferred then
        best = m
      end
    end
  end
  return best
end

local function pickScale(connector, raw, mode, rule)
  if rule and rule.scale then
    return rule.scale
  end
  if not cfg("auto_scale", true) or mode == nil then
    return nil
  end
  local size = raw.physical_size
  if type(size) ~= "table" or (tonumber(size[1]) or 0) < 50 or (tonumber(size[2]) or 0) < 50 then
    return nil -- projectors/TVs often report 0 or nonsense
  end
  local diagPx = math.sqrt(mode.width ^ 2 + mode.height ^ 2)
  local diagIn = math.sqrt(size[1] ^ 2 + size[2] ^ 2) / 25.4
  local ppi = diagPx / diagIn
  local target = isInternal(connector) and cfg("internal_ppi", 140) or cfg("external_ppi", 110)
  local scale = math.floor(ppi / target * 4 + 0.5) / 4
  return math.max(1, math.min(3, scale))
end

local function niri(args, onDone)
  local argv = { "niri", "msg", "output" }
  for _, a in ipairs(args) do
    table.insert(argv, a)
  end
  noctalia.runAsync(argv, function(res)
    onDone(res.exitCode == 0 and not res.timedOut, res.stderr)
  end, COMMAND_TIMEOUT_MS)
end

local function applyOne(connector, raw, done, override)
  local rule = override or ruleFor(connector, raw)
  local mode = pickMode(raw, rule)
  local scale = pickScale(connector, raw, mode, rule)
  local name = noctalia.string.trim(string.format("%s %s", raw.make or "", raw.model or ""))
  if name == "" then
    name = connector
  end

  local current = raw.modes and raw.current_mode ~= nil and raw.modes[raw.current_mode + 1] or nil
  local curScale = raw.logical and raw.logical.scale or nil
  local needMode = mode ~= nil and (current == nil or current.width ~= mode.width or current.height ~= mode.height or current.refresh_rate ~= mode.refresh_rate)
  local needScale = scale ~= nil and (curScale == nil or math.abs(curScale - scale) > 0.001)

  if not needMode and not needScale then
    done()
    return
  end

  local modeText = mode and string.format("%dx%d@%s", mode.width, mode.height, fmtRefresh(mode.refresh_rate)) or "?"
  local function finish(ok, err)
    if cfg("notify", true) then
      if ok then
        noctalia.notify(noctalia.tr("title"), noctalia.tr("applied", {
          name = name,
          mode = mode and string.format("%dx%d @ %dHz", mode.width, mode.height, math.floor(mode.refresh_rate / 1000 + 0.5)) or "-",
          scale = fmtScale(scale or curScale or 1),
        }))
      else
        noctalia.notify(noctalia.tr("title"), noctalia.tr("failed", { name = name, error = noctalia.string.trim(err or "") }))
      end
    end
    noctalia.log(string.format("display-profiles: %s -> %s scale %s (%s)", connector, modeText, tostring(scale), ok and "ok" or "failed"))
    done()
  end

  local function doScale()
    if needScale then
      niri({ connector, "scale", fmtScale(scale) }, finish)
    else
      finish(true)
    end
  end

  if needMode then
    niri({ connector, "mode", modeText }, function(ok, err)
      if not ok then
        finish(false, err)
      else
        doScale()
      end
    end)
  else
    doScale()
  end
end

-- niri JSON transform ("Normal", "_90", "Flipped270") -> `niri msg output transform` value
local function transformArg(t)
  if type(t) ~= "string" then
    return "normal"
  end
  local v = t:lower():gsub("^_", "")
  v = v:gsub("^flipped(%d+)$", "flipped-%1")
  return v
end

local function currentMode(raw)
  return raw.modes and raw.current_mode ~= nil and raw.modes[raw.current_mode + 1] or nil
end

-- What this output looks like right now, in the format stored in a setup
local function describe(raw)
  local m = currentMode(raw)
  if raw.logical == nil then
    return { on = false }
  end
  return {
    on = true,
    width = m and m.width or nil,
    height = m and m.height or nil,
    mhz = m and m.refresh_rate or nil,
    scale = raw.logical.scale,
    transform = transformArg(raw.logical.transform),
    x = raw.logical.x,
    y = raw.logical.y,
  }
end

-- Snapshot for the bar widget: one JSON string so it crosses entries safely.
local function publish(outputs)
  local list = {}
  for connector, raw in pairs(outputs) do
    if isOutput(raw) then
      local m = currentMode(raw)
      local name = noctalia.string.trim(string.format("%s %s", raw.make or "", raw.model or ""))
      table.insert(list, {
        connector = connector,
        name = name ~= "" and name or connector,
        width = m and m.width or 0,
        height = m and m.height or 0,
        hz = m and math.floor(m.refresh_rate / 1000 + 0.5) or 0,
        mhz = m and m.refresh_rate or 0,
        scale = raw.logical and raw.logical.scale or 1,
        enabled = raw.logical ~= nil,
        saved = savedFor(connector) ~= nil,
        modes = (function()
          local modes = {}
          for _, mode in ipairs(raw.modes or {}) do
            table.insert(modes, { w = mode.width, h = mode.height, mhz = mode.refresh_rate })
          end
          return modes
        end)(),
      })
    end
  end
  table.sort(list, function(a, b)
    return a.connector < b.connector
  end)
  noctalia.state.set("snapshot", noctalia.json.encode(list) or "[]")
  noctalia.state.set("setup", noctalia.json.encode({ key = lastSetupKey or "", saved = currentEntry ~= nil }) or "{}")
end

-- Safety net, checked on every refresh: if only the laptop panel is connected,
-- or no screen is lit at all, turn the laptop panel (else the first output) on.
local function guardSteps(outputs)
  local connected, lit, internal, first = 0, 0, nil, nil
  local onlyInternal = true
  for connector, raw in pairs(outputs) do
    if isOutput(raw) then
      connected += 1
      if raw.logical ~= nil then
        lit += 1
      end
      if isInternal(connector) then
        internal = internal or connector
      else
        onlyInternal = false
      end
      if first == nil or connector < first then
        first = connector
      end
    end
  end
  local steps = {}
  if connected == 0 then
    return steps
  end
  for connector, raw in pairs(outputs) do
    if isOutput(raw) and raw.logical == nil and onlyInternal and isInternal(connector) then
      table.insert(steps, { connector, "on" })
    end
  end
  if #steps == 0 and lit == 0 then
    table.insert(steps, { internal or first, "on" })
  end
  return steps
end

-- Steps that bring the outputs to a saved layout. Order: turn on, then
-- mode/scale/transform, then positions. The screens to turn off are returned
-- separately: they are only switched off by runOffs, after re-reading which
-- screens are actually lit, so a failed "on" never leaves every screen dark.
local function restoreSteps(outputs, entry)
  local ons, sets, moves, offs = {}, {}, {}, {}
  for connector, raw in pairs(outputs) do
    if isOutput(raw) then
      local key = currentKeys[connector]
      local s = key and type(entry.outputs) == "table" and entry.outputs[key] or nil
      if type(s) ~= "table" then
        s = { on = true } -- not in the saved layout: on, automatic
      end
      if s.on == false then
        if raw.logical ~= nil then
          table.insert(offs, { connector, "off" })
        end
      else
        local cur = describe(raw)
        if raw.logical == nil then
          table.insert(ons, { connector, "on" })
          cur = {}
        end
        if s.width and s.height and s.mhz and (cur.width ~= s.width or cur.height ~= s.height or cur.mhz ~= s.mhz) then
          table.insert(sets, { connector, "mode", string.format("%dx%d@%s", s.width, s.height, fmtRefresh(s.mhz)) })
        end
        if s.scale and (cur.scale == nil or math.abs(cur.scale - s.scale) > 0.001) then
          table.insert(sets, { connector, "scale", fmtScale(s.scale) })
          table.insert(sets, { "sleep" }) -- give niri/noctalia a moment between scale changes
        end
        if s.transform and cur.transform ~= s.transform then
          table.insert(sets, { connector, "transform", s.transform })
        end
        if s.x ~= nil and s.y ~= nil then
          if cur.x ~= s.x or cur.y ~= s.y then
            -- "--" so a negative coordinate (left of / above the origin) is not read as a flag
            table.insert(moves, { connector, "position", "set", "--", tostring(s.x), tostring(s.y) })
          end
        elseif raw.logical == nil then
          table.insert(moves, { connector, "position", "auto" })
        end
      end
    end
  end
  local steps = {}
  for _, list in ipairs({ ons, sets, moves }) do
    for _, st in ipairs(list) do
      table.insert(steps, st)
    end
  end
  return steps, offs
end

-- Defaults for a set of monitors never saved: every screen on, positions automatic.
-- Mode and scale then come from the normal per-output pass (rules / auto).
-- On the first refresh (login, shell restart) only screens being turned on are
-- positioned, so a layout set in niri's config is not overridden every time.
local function defaultSteps(outputs, firstRun)
  local ons, moves = {}, {}
  for connector, raw in pairs(outputs) do
    if isOutput(raw) then
      if raw.logical == nil then
        table.insert(ons, { connector, "on" })
      end
      if not firstRun or raw.logical == nil then
        table.insert(moves, { connector, "position", "auto" })
      end
    end
  end
  for _, st in ipairs(moves) do
    table.insert(ons, st)
  end
  return ons
end

local function runSteps(steps, done)
  local i = 0
  local function nextStep()
    i += 1
    local st = steps[i]
    if st == nil then
      done()
      return
    end
    if st[1] == "sleep" then
      noctalia.runAsync({ "sleep", "1" }, function(_res)
        nextStep()
      end, COMMAND_TIMEOUT_MS)
      return
    end
    niri(st, function(ok, err)
      noctalia.log(string.format("display-profiles: niri msg output %s (%s)", table.concat(st, " "), ok and "ok" or ("failed: " .. noctalia.string.trim(err or ""))))
      nextStep()
    end)
  end
  nextStep()
end

local function notify(key, args)
  if cfg("notify", true) then
    noctalia.notify(noctalia.tr("title"), noctalia.tr(key, args))
  end
end

local function shortName(raw, connector)
  local name = noctalia.string.trim(string.format("%s %s", raw.make or "", raw.model or ""))
  return name ~= "" and name or connector
end

local function setupLabel(outputs)
  local names = {}
  for connector, raw in pairs(outputs) do
    if isOutput(raw) then
      table.insert(names, shortName(raw, connector))
    end
  end
  table.sort(names)
  return table.concat(names, " + ")
end

-- Save what every connected output looks like now as the layout of this setup
local function saveSetup(outputs)
  local keys = outputKeys(outputs)
  local setupKey = setupKeyOf(keys)
  local entry = { label = setupLabel(outputs), saved_at = os.date("%Y-%m-%d %H:%M:%S"), outputs = {} }
  for connector, raw in pairs(outputs) do
    if isOutput(raw) then
      entry.outputs[keys[connector]] = describe(raw)
    end
  end
  local setups = loadSetups()
  setups[setupKey] = entry
  writeSetups(setups)
  currentKeys, currentEntry, lastSetupKey = keys, entry, setupKey
  noctalia.log("display-profiles: saved setup " .. setupKey)
end

local function fetchOutputs(fn)
  noctalia.runAsync({ "niri", "msg", "--json", "outputs" }, function(res)
    local outputs = res.exitCode == 0 and noctalia.json.decode(res.stdout) or nil
    fn(type(outputs) == "table" and outputs or nil)
  end, COMMAND_TIMEOUT_MS)
end

-- Switch off the screens a saved layout turns off, but only after re-reading
-- the outputs: the "on" steps before this may have failed, so count the screens
-- that are actually lit now and will stay lit. If none would be left, skip the
-- off steps entirely rather than turn off the only working screen.
local function runOffs(offs, done)
  if #offs == 0 then
    done()
    return
  end
  fetchOutputs(function(outputs)
    if outputs == nil then
      noctalia.log("display-profiles: could not re-read outputs, not turning any screen off")
      done()
      return
    end
    local turningOff = {}
    for _, st in ipairs(offs) do
      turningOff[st[1]] = true
    end
    local staying = 0
    for connector, raw in pairs(outputs) do
      if isOutput(raw) and raw.logical ~= nil and not turningOff[connector] then
        staying += 1
      end
    end
    if staying == 0 then
      noctalia.log("display-profiles: no other screen is lit, not turning any screen off")
      notify("last_screen")
      done()
      return
    end
    local steps = {}
    for _, st in ipairs(offs) do
      local raw = outputs[st[1]]
      if isOutput(raw) and raw.logical ~= nil then
        table.insert(steps, st)
      end
    end
    runSteps(steps, done)
  end)
end

local refresh

local function finishRefresh()
  busy = false
  if pending then
    pending = false
    refresh()
  end
end

refresh = function()
  if busy then
    pending = true
    return
  end
  busy = true
  local all = forceAll
  forceAll = false

  fetchOutputs(function(outputs)
    if outputs == nil then
      busy = false
      return
    end

    currentKeys = outputKeys(outputs)
    local setupKey = setupKeyOf(currentKeys)
    local setups = loadSetups()
    currentEntry = type(setups[setupKey]) == "table" and setups[setupKey] or nil
    local firstRun = lastSetupKey == nil
    local changed = setupKey ~= lastSetupKey or forceSetup
    forceSetup = false
    lastSetupKey = setupKey

    publish(outputs)

    -- 1. a different set of monitors (or the first refresh after login/start):
    --    saved layout, or defaults
    local steps, offs = {}, {}
    if changed then
      if currentEntry ~= nil then
        steps, offs = restoreSteps(outputs, currentEntry)
        noctalia.log("display-profiles: setup " .. setupKey .. " -> saved layout")
        if not firstRun then
          notify("restored", { setup = currentEntry.label or setupLabel(outputs) })
        end
      else
        steps = defaultSteps(outputs, firstRun)
        noctalia.log("display-profiles: setup " .. setupKey .. " -> defaults")
      end
    end
    -- 2. never leave the laptop panel dark when it is alone
    local guard = guardSteps(outputs)
    guardTries = #guard > 0 and guardTries + 1 or 0
    if guardTries > 3 then
      guard = {}
    end
    for _, st in ipairs(guard) do
      local dup = false
      for _, other in ipairs(steps) do
        if other[1] == st[1] and other[2] == "on" then
          dup = true
        end
      end
      if not dup then
        table.insert(steps, 1, st)
      end
    end

    if #steps > 0 or #offs > 0 then
      if changed then
        known = {} -- mode/scale pass again for every output after a setup change
      end
      runSteps(steps, function()
        runOffs(offs, function()
          busy = false
          pending = false
          refresh() -- re-read, then the per-output pass below sees the new state
        end)
      end)
      return
    end

    -- 3. per-output mode/scale for outputs not handled yet
    -- forget unplugged outputs so a re-plug is handled again
    for connector in pairs(known) do
      if outputs[connector] == nil or outputs[connector].logical == nil then
        known[connector] = nil
      end
    end

    local queue = {}
    for connector, raw in pairs(outputs) do
      -- logical == nil means the output is disabled in niri: leave it alone
      if isOutput(raw) and raw.logical ~= nil and (all or not known[connector]) then
        known[connector] = true
        table.insert(queue, { connector, raw })
      end
    end

    local i = 0
    local function nextOne()
      i += 1
      local item = queue[i]
      if item == nil then
        finishRefresh()
        return
      end
      applyOne(item[1], item[2], nextOne)
    end
    nextOne()
  end)
end

function onOutputsChanged()
  refresh()
end

function onConfigChanged()
  forceAll = true
  refresh()
end

function update()
  noctalia.setUpdateInterval(POLL_INTERVAL_MS)
  refresh()
end

local function saveNow()
  fetchOutputs(function(outputs)
    if outputs ~= nil then
      saveSetup(outputs)
      notify("setup_saved", { setup = setupLabel(outputs) })
      publish(outputs)
    end
  end)
end

local function forgetNow()
  fetchOutputs(function(outputs)
    if outputs == nil then
      return
    end
    local key = setupKeyOf(outputKeys(outputs))
    local setups = loadSetups()
    setups[key] = nil
    writeSetups(setups)
    currentEntry = nil
    notify("setup_forgotten", { setup = setupLabel(outputs) })
    forceSetup = true
    refresh()
  end)
end

function onIpc(event, _payload)
  if event == "apply" then
    forceAll = true
    refresh()
  elseif event == "restore" then
    forceSetup = true
    refresh()
  elseif event == "save" then
    saveNow()
  elseif event == "forget" then
    forgetNow()
  elseif event == "status" then
    noctalia.runAsync({ "niri", "msg", "outputs" }, function(res)
      noctalia.notify(noctalia.tr("title"), string.format("%s\n\n%s: %s (%s)", res.stdout, noctalia.tr("setup"), lastSetupKey or "?", currentEntry and noctalia.tr("panel.saved") or "-"))
    end, COMMAND_TIMEOUT_MS)
  end
end

-- Re-apply request from the bar widget (value is a nonce)
noctalia.state.watch("apply_request", function(value)
  if value ~= nil then
    forceAll = true
    refresh()
  end
end)

local function withOutput(connector, fn)
  fetchOutputs(function(outputs)
    local raw = outputs and outputs[connector] or nil
    if raw ~= nil and raw.logical ~= nil then
      fn(raw)
    end
  end)
end

local function tooSoon()
  local now = os.time()
  if now - lastManualAt < MIN_MANUAL_GAP_S then
    return true
  end
  lastManualAt = now
  return false
end

-- Manual change from the popup panel: JSON {connector, width, height, mhz, scale, save, nonce}
-- save = true: apply, then store the whole current layout for this setup
noctalia.state.watch("set_request", function(value)
  local req = type(value) == "string" and noctalia.json.decode(value) or nil
  if type(req) ~= "table" or type(req.connector) ~= "string" or tooSoon() then
    return
  end
  withOutput(req.connector, function(raw)
    local rule = {
      width = tonumber(req.width),
      height = tonumber(req.height),
      refresh = req.mhz and tonumber(req.mhz) / 1000 or nil,
      scale = tonumber(req.scale),
    }
    applyOne(req.connector, raw, function()
      if req.save then
        saveNow()
      end
      refresh()
    end, rule)
  end)
end)

-- Save the whole current layout for this setup: JSON {nonce}
noctalia.state.watch("save_request", function(value)
  if value ~= nil and not tooSoon() then
    saveNow()
  end
end)

-- Forget the saved layout for this setup: JSON {nonce}
noctalia.state.watch("forget_request", function(value)
  if value ~= nil and not tooSoon() then
    forgetNow()
  end
end)

-- Turn a screen on/off: JSON {connector, on, nonce}. Never turns off the last lit screen.
noctalia.state.watch("power_request", function(value)
  local req = type(value) == "string" and noctalia.json.decode(value) or nil
  if type(req) ~= "table" or type(req.connector) ~= "string" or tooSoon() then
    return
  end
  fetchOutputs(function(outputs)
    if outputs == nil or outputs[req.connector] == nil then
      return
    end
    if not req.on then
      local lit = 0
      for _, raw in pairs(outputs) do
        if isOutput(raw) and raw.logical ~= nil then
          lit += 1
        end
      end
      if lit <= 1 then
        notify("last_screen")
        refresh() -- republish so the popup toggle snaps back
        return
      end
    end
    niri({ req.connector, req.on and "on" or "off" }, function(ok, err)
      if not ok then
        noctalia.notify(noctalia.tr("title"), noctalia.tr("failed", { name = req.connector, error = noctalia.string.trim(err or "") }))
      end
      refresh()
    end)
  end)
end)

-- Drop this output from the saved layout of this setup and go back to automatic
noctalia.state.watch("reset_request", function(value)
  local req = type(value) == "string" and noctalia.json.decode(value) or nil
  if type(req) ~= "table" or type(req.connector) ~= "string" or tooSoon() then
    return
  end
  withOutput(req.connector, function(raw)
    local key = currentKeys[req.connector]
    local setups = loadSetups()
    local entry = setups[lastSetupKey or ""]
    if key and type(entry) == "table" and type(entry.outputs) == "table" then
      entry.outputs[key] = nil
      if next(entry.outputs) == nil then
        setups[lastSetupKey] = nil
        currentEntry = nil
      else
        currentEntry = entry
      end
      writeSetups(setups)
    end
    applyOne(req.connector, raw, function()
      refresh()
    end)
  end)
end)

noctalia.setUpdateInterval(POLL_INTERVAL_MS)
refresh()
