--!nonstrict
-- Shared NVibrant logic. Three separate things are kept apart:
--   * the preference (state.json): only the level the user picked;
--   * the applied state (noctalia.state "applied"): what apply.sh actually managed to set this session. A partial
--     result (some outputs took it, some did not) is kept as `partial = true`;
--   * the live-preview flag (noctalia.state "preview"): session-local, "on" once the user switched the effect on in
--     this session. It lets the slider preview while the toggle is on, and it is gone after a restart.
-- The widget and the panel show the applied state, so a failed apply never looks like "on"; nothing about "on" is
-- stored, so a restart never leaves the panel showing off while the slider still changes the screen.
local M = {}

local MAX = 1023
local running = false
local queued = nil -- { value = n, done = fn } waiting for the running apply to finish

local function statePath()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/state.json") or nil
end

function M.load()
  local path = statePath()
  local state = { level = 512 }
  if path then
    local text = noctalia.readFile(path)
    if text then
      local ok, data = pcall(noctalia.json.decode, text)
      if ok and type(data) == "table" then
        state.level = math.clamp(tonumber(data.level) or 512, 0, MAX)
      end
    end
  end
  return state
end

function M.save(state)
  local path = statePath()
  if path then
    noctalia.writeFile(path, noctalia.json.encode({ level = state.level }))
  end
end

local function appliedData()
  local raw = noctalia.state.get("applied")
  if type(raw) ~= "string" then return nil end
  local ok, data = pcall(noctalia.json.decode, raw)
  if ok and type(data) == "table" then return data end
  return nil
end

-- true while saturation is applied in this session on at least one output. A partial result counts as on, also
-- after a partial reset: some output may still be saturated, and switching off then means retrying the reset.
function M.appliedOn()
  local data = appliedData()
  return data ~= nil and (data.on == true or data.partial == true)
end

-- true when the last apply (or reset) reached only some of the outputs
function M.appliedPartial()
  local data = appliedData()
  return data ~= nil and data.partial == true
end

-- session-local: the user switched the effect on in this session, so the slider previews it live
function M.previewOn()
  return noctalia.state.get("preview") == "1"
end

local function report(code)
  if code == 3 then
    noctalia.notifyError(noctalia.tr("toast.no_display.title"), noctalia.tr("toast.no_display.body"))
  elseif code == 5 or code == 6 then
    noctalia.notifyError(noctalia.tr("toast.no_ctm.title"), noctalia.tr("toast.no_ctm.body"))
  else
    noctalia.notifyError(noctalia.tr("toast.failed.title"), noctalia.tr("toast.failed.body"))
  end
end

-- Applies `value` to every display; `done(ok)` is called with the result. While an apply runs, only the latest
-- request is kept (a dragged slider produces many), and its callback is the one that fires.
local function run(value, done)
  if running then
    queued = { value = value, done = done }
    return
  end
  running = true
  local started = noctalia.runAsync({ "bash", noctalia.pluginDir() .. "/apply.sh", tostring(value) }, function(result)
    running = false
    local ok = result.exitCode == 0
    local partial = result.exitCode == 7
    if ok then
      noctalia.state.set("applied", noctalia.json.encode({ on = value > 0, level = value }))
    elseif partial then
      -- some outputs took the change and some did not: say so instead of showing a clean on/off
      noctalia.state.set("applied", noctalia.json.encode({ on = value > 0, level = value, partial = true }))
      noctalia.notifyError(noctalia.tr("toast.partial.title"), noctalia.tr("toast.partial.body"))
    else
      report(result.exitCode)
    end
    -- the finished request reports first; only then does the queued one start
    if done then done(ok, partial) end
    if queued ~= nil then
      local q = queued
      queued = nil
      run(q.value, q.done)
    end
  end)
  if not started then
    running = false
    report(-1)
    if done then done(false, false) end
  end
end

-- Apply a level to the display (0 resets) without touching the stored preference.
function M.apply(value, done)
  run(math.clamp(math.floor(value + 0.5), 0, MAX), done)
end

-- Switch on or off. The session-local preview flag follows the toggle once the change reached at least one output
-- (a partial result still changed the screen); a total failure leaves it as it was.
function M.setEnabled(on, done)
  local state = M.load()
  M.apply(on and state.level or 0, function(ok, partial)
    if ok or partial then noctalia.state.set("preview", on and "1" or "0") end
    if done then done(ok) end
  end)
end

function M.toggle(done)
  M.setEnabled(not M.appliedOn(), done)
end

M.MAX = MAX
return M
