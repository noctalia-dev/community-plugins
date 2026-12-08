--!nonstrict
-- Headless [[service]] entry: polls the Tibber API on an interval and
-- publishes the parsed price model to the plugin's shared state, where the
-- bar widget, panel and desktop widget watch it.
--
--   noctalia.http(...)            POST the GraphQL query (honors offline mode)
--   noctalia.state.set(key, val)   publish "tibber.prices" / "tibber.meta"
--   noctalia.state.watch(...)      "tibber.refresh" forces an immediate fetch
--
-- Failed requests are retried after 60 s (as in duxtibber) instead of waiting
-- for the full refresh interval, so a not-yet-up network recovers quickly. The
-- same retry covers day rollover, where the cached data has no current slot.

local model = require("./model.luau")

local TICK_MS = 30 * 1000
local RETRY_MS = 60 * 1000

noctalia.setUpdateInterval(TICK_MS)

local nextFetch = 0
local fetching = false

local function refreshMs()
  local v = tonumber(noctalia.getConfig("refresh_minutes")) or 15
  return v * 60 * 1000
end

-- Personal access token from the plugin settings; empty falls back to the
-- public demo token.
local function apiToken()
  local configured = noctalia.getConfig("api_token")
  if type(configured) == "string" then
    local token = noctalia.string.trim(configured)
    if token ~= "" then
      return token
    end
  end
  return model.DEMO_TOKEN
end

local function publishMeta(meta)
  noctalia.state.set("tibber.meta", meta)
end

local function fetch()
  if fetching then
    return
  end
  fetching = true
  local now = noctalia.nowMs()
  local token = apiToken()
  local demo = token == model.DEMO_TOKEN
  local body = noctalia.json.encode({ query = model.QUERY })
  local accepted = noctalia.http({
    url = model.API_URL,
    method = "POST",
    headers = {
      "Content-Type: application/json",
      "Authorization: Bearer " .. token,
    },
    body = body or "",
  }, function(response)
    fetching = false
    local at = noctalia.nowMs()
    if response.ok and response.status == 200 then
      local parsed = model.parse(response.body)
      if parsed.error then
        nextFetch = at + RETRY_MS
        noctalia.log("tibber: " .. parsed.error)
        publishMeta({ ok = false, fetchedAt = at, error = parsed.error, demo = demo })
      else
        local current = model.current(parsed.prices, at)
        nextFetch = at + (current and refreshMs() or RETRY_MS)
        noctalia.state.set("tibber.prices", parsed)
        publishMeta({ ok = true, fetchedAt = at, demo = demo })
      end
    else
      local reason = response.ok and ("HTTP " .. tostring(response.status)) or "request failed"
      local detail = response.ok and model.apiError(response.body) or nil
      if detail then
        reason = reason .. ": " .. detail
      end
      nextFetch = at + RETRY_MS
      noctalia.log("tibber: " .. reason)
      publishMeta({ ok = false, fetchedAt = at, error = reason, demo = demo })
    end
  end)
  if not accepted then
    fetching = false
    nextFetch = now + RETRY_MS
    publishMeta({ ok = false, fetchedAt = now, error = "request rejected (offline mode?)", demo = demo })
  end
end

function update()
  if noctalia.nowMs() >= nextFetch then
    fetch()
  end
end

-- UI entries set this to force a refetch (panel refresh button).
noctalia.state.watch("tibber.refresh", function()
  nextFetch = 0
  fetch()
end)

-- Settings changed: refetch immediately with the new interval.
function onConfigChanged()
  nextFetch = 0
  fetch()
end

publishMeta({ ok = false, fetchedAt = 0, error = "loading", demo = apiToken() == model.DEMO_TOKEN })
fetch()
