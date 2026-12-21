--!nonstrict
-- Headless fetcher: logs in to LibreLinkUp, polls the latest glucose reading and
-- publishes it to the plugin's shared state under "glucose". The bar widget only
-- renders that state, so any number of bars share one poll.
--
-- LibreLinkUp has no official API; this follows the community-documented one
-- (see pylibrelinkup): POST /llu/auth/login, GET /llu/connections, with the
-- `product`/`version` headers and, since late 2025, an `account-id` header
-- holding sha256(user id).

local DEFAULT_BASE = "https://api.libreview.io"
local API_VERSION = "4.16.0"
local TICK_MS = 5000
local MAX_BACKOFF_S = 15 * 60
local MANUAL_MIN_GAP_MS = 10000

-- ── SHA-256 (needed for the account-id header; the runtime has no hash API) ──

local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local band, bor, bxor, bnot = bit32.band, bit32.bor, bit32.bxor, bit32.bnot
local rrot, rshift = bit32.rrotate, bit32.rshift
local M32 = 4294967296

local function sha256(msg: string): string
  local len = #msg
  local bitlen = len * 8
  local tail = table.create(8)
  for i = 7, 0, -1 do
    tail[8 - i] = string.char(math.floor(bitlen / 2 ^ (8 * i)) % 256)
  end
  msg = msg .. "\128" .. string.rep("\0", (55 - len) % 64) .. table.concat(tail)

  local h0, h1, h2, h3 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
  local h4, h5, h6, h7 = 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
  local w = table.create(64, 0)

  for chunk = 1, #msg, 64 do
    for i = 0, 15 do
      local a, b, c, d = string.byte(msg, chunk + i * 4, chunk + i * 4 + 3)
      w[i + 1] = ((a * 256 + b) * 256 + c) * 256 + d
    end
    for i = 17, 64 do
      local x, y = w[i - 15], w[i - 2]
      local s0 = bxor(rrot(x, 7), rrot(x, 18), rshift(x, 3))
      local s1 = bxor(rrot(y, 17), rrot(y, 19), rshift(y, 10))
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % M32
    end

    local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
    for i = 1, 64 do
      local S1 = bxor(rrot(e, 6), rrot(e, 11), rrot(e, 25))
      local ch = bxor(band(e, f), band(bnot(e), g))
      local t1 = (h + S1 + ch + K[i] + w[i]) % M32
      local S0 = bxor(rrot(a, 2), rrot(a, 13), rrot(a, 22))
      local maj = bxor(band(a, b), band(a, c), band(b, c))
      local t2 = (S0 + maj) % M32
      h, g, f, e = g, f, e, (d + t1) % M32
      d, c, b, a = c, b, a, (t1 + t2) % M32
    end

    h0, h1, h2, h3 = (h0 + a) % M32, (h1 + b) % M32, (h2 + c) % M32, (h3 + d) % M32
    h4, h5, h6, h7 = (h4 + e) % M32, (h5 + f) % M32, (h6 + g) % M32, (h7 + h) % M32
  end

  return string.format("%08x%08x%08x%08x%08x%08x%08x%08x", h0, h1, h2, h3, h4, h5, h6, h7)
end

-- Self-test against the FIPS 180-2 vector; a wrong hash would look like an auth error.
if sha256("abc") ~= "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" then
  noctalia.log("libre-glucose: SHA-256 self-test FAILED")
end

-- ── Time helpers ─────────────────────────────────────────────────────────────

-- Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm).
local function daysFromCivil(y: number, m: number, d: number): number
  if m <= 2 then y -= 1 end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local mp = (m + 9) % 12
  local doy = math.floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

-- LibreLinkUp's FactoryTimestamp is UTC, US-style: "12/22/2026 3:04:05 PM".
local function parseFactoryTimestamp(s: string?): number?
  if type(s) ~= "string" then return nil end
  local mo, d, y, hh, mi, ss, ampm = s:match("^(%d+)/(%d+)/(%d+)%s+(%d+):(%d+):(%d+)%s*([AaPp]?[Mm]?)")
  if not mo then return nil end
  local h = tonumber(hh)
  ampm = ampm:upper()
  if ampm == "PM" and h < 12 then h += 12 end
  if ampm == "AM" and h == 12 then h = 0 end
  return daysFromCivil(tonumber(y), tonumber(mo), tonumber(d)) * 86400 + h * 3600 + tonumber(mi) * 60 + tonumber(ss)
end

-- ── Session (token cached on disk so reloads/restarts don't re-login) ────────

local session = nil -- { email, base, token, expires, accountId }
local sessionPath = nil
do
  local dir = noctalia.pluginDataDir()
  if dir then sessionPath = dir .. "/session.json" end
end

local function loadSession()
  if not sessionPath then return end
  local raw = noctalia.readFile(sessionPath)
  if not raw then return end
  local s = noctalia.json.decode(raw)
  if type(s) == "table" and type(s.token) == "string" then session = s end
end

local function saveSession()
  if not sessionPath then return end
  if session then
    noctalia.writeFile(sessionPath, noctalia.json.encode(session) or "")
  else
    noctalia.removeFile(sessionPath)
  end
end

-- ── Fetch state machine ──────────────────────────────────────────────────────

local busy = false
local failures = 0
local nextFetchMs = 0
local lastManualMs = 0
local authBlocked = nil -- error string; stops automatic retries (avoid account lockout)
local base = DEFAULT_BASE
local lastReading = nil -- last good reading, kept across failures

local function cfg(key: string, fallback: any): any
  local v = noctalia.getConfig(key)
  if v == nil then return fallback end
  return v
end

local function publish(err: string?)
  local out = {
    failures = failures,
    error = err,
    authBlocked = authBlocked ~= nil,
    updatedMs = noctalia.nowMs(),
  }
  if lastReading then
    for k, v in lastReading do out[k] = v end
  end
  noctalia.state.set("glucose", out)
end

local function headers(withAuth: boolean): { string }
  local h = {
    "Accept: application/json",
    "Content-Type: application/json",
    "Cache-Control: no-cache",
    "User-Agent: LibreLinkUp/" .. API_VERSION .. " (Android)",
    "product: llu.android",
    "version: " .. API_VERSION,
  }
  if withAuth and session then
    table.insert(h, "Authorization: Bearer " .. session.token)
    table.insert(h, "account-id: " .. session.accountId)
  end
  return h
end

local function scheduleRetry(minDelayS: number?)
  local poll = cfg("poll_seconds", 60)
  local delay = math.min(poll * 2 ^ math.max(failures - 1, 0), MAX_BACKOFF_S)
  if minDelayS then delay = math.max(delay, minDelayS) end
  nextFetchMs = noctalia.nowMs() + delay * 1000
end

local function fail(err: string, minDelayS: number?)
  failures += 1
  noctalia.log("libre-glucose: " .. err)
  scheduleRetry(minDelayS)
  busy = false
  publish(err)
end

local function blockAuth(err: string)
  authBlocked = err
  session = nil
  saveSession()
  failures += 1
  busy = false
  noctalia.log("libre-glucose: " .. err .. " (automatic retries paused; click the widget to retry)")
  publish(err)
end

local fetchConnections -- forward

local function login(email: string, password: string, redirects: number)
  local body = noctalia.json.encode({ email = email, password = password })
  local started = noctalia.http({
    url = base .. "/llu/auth/login",
    method = "POST",
    headers = headers(false),
    body = body,
  }, function(res)
    if not res.ok then return fail("network error during login") end
    if res.status == 429 then return fail("rate limited by LibreLinkUp (login)", 300) end
    local doc = noctalia.json.decode(res.body or "")
    if type(doc) ~= "table" then return fail("unexpected login response (HTTP " .. tostring(res.status) .. ")") end
    local data = doc.data
    if type(data) == "table" and data.redirect and type(data.region) == "string" then
      if redirects > 0 then return fail("too many region redirects") end
      base = "https://api-" .. string.lower(data.region) .. ".libreview.io"
      return login(email, password, redirects + 1)
    end
    if type(data) == "table" and type(data.step) == "table" then
      local t = tostring(data.step.type)
      if t == "tou" then return blockAuth("accept the new Terms of Use in the LibreLinkUp app") end
      if t == "pp" then return blockAuth("accept the new Privacy Policy in the LibreLinkUp app") end
      return blockAuth("LibreLinkUp requires an action in the app (" .. t .. ")")
    end
    if doc.status == 2 or res.status == 401 then return blockAuth("login rejected: check the email setting and the keyring password") end
    if type(data) ~= "table" or type(data.authTicket) ~= "table" or type(data.user) ~= "table" then
      local msg = type(doc.error) == "table" and doc.error.message or ("status " .. tostring(doc.status))
      return fail("login failed: " .. tostring(msg))
    end
    session = {
      email = email,
      base = base,
      token = data.authTicket.token,
      expires = tonumber(data.authTicket.expires) or 0,
      accountId = sha256(tostring(data.user.id)),
    }
    saveSession()
    noctalia.log("libre-glucose: logged in (" .. base .. ")")
    fetchConnections(true)
  end)
  if not started then fail("could not start HTTP request (offline mode?)") end
end

-- The password lives only in the Secret Service keyring (GNOME Keyring, KWallet,
-- KeePassXC…), stored with:
--   secret-tool store --label="LibreLinkUp" service librelinkup account <email>
-- It is looked up on each login (rare: the token is cached) and never written to disk.
local KEYRING_TIMEOUT_MS = 60000 -- leaves time for an unlock prompt if the keyring is locked

local function startLogin()
  local email = noctalia.string.trim(tostring(cfg("email", "")))
  if email == "" then
    busy = false
    failures += 1
    nextFetchMs = math.huge -- wait for onConfigChanged
    publish("set your LibreLinkUp email in the plugin settings")
    return
  end
  local argv = { "secret-tool", "lookup", "service", "librelinkup", "account", email }
  local started = noctalia.runAsync(argv, function(result)
    local password = result and result.exitCode == 0 and result.stdout or ""
    password = password:gsub("\r?\n$", "") -- strip only the trailing newline, not spaces
    if password == "" then
      if result and result.timedOut then return fail("keyring lookup timed out (keyring locked?)") end
      return blockAuth("no LibreLinkUp password in the keyring for " .. email
        .. " (run: secret-tool store --label=LibreLinkUp service librelinkup account " .. email .. ")")
    end
    login(email, password, 0)
  end, KEYRING_TIMEOUT_MS)
  if not started then
    blockAuth("could not run secret-tool (is libsecret installed?)")
  end
end

fetchConnections = function(freshLogin: boolean)
  local started = noctalia.http({
    url = base .. "/llu/connections",
    headers = headers(true),
  }, function(res)
    if not res.ok then return fail("network error") end
    if res.status == 429 then return fail("rate limited by LibreLinkUp", 300) end
    local doc = noctalia.json.decode(res.body or "")
    local unauthorized = res.status == 401 or (type(doc) == "table" and doc.status == 401)
    if unauthorized then
      session = nil
      saveSession()
      if freshLogin then return fail("session rejected right after login") end
      return startLogin() -- token expired/revoked: log in again now
    end
    if type(doc) ~= "table" or type(doc.data) ~= "table" then
      return fail("unexpected connections response (HTTP " .. tostring(res.status) .. ")")
    end
    local wanted = noctalia.string.trim(tostring(cfg("patient_id", "")))
    local conn = nil
    for _, c in doc.data do
      if wanted == "" or c.patientId == wanted then
        conn = c
        break
      end
    end
    if not conn then
      return fail(wanted == "" and "this account follows nobody" or "patient id not found among connections")
    end
    local m = conn.glucoseMeasurement
    if type(m) ~= "table" or tonumber(m.ValueInMgPerDl) == nil then
      return fail("no glucose measurement (sensor not active?)")
    end
    local mgdl = tonumber(m.ValueInMgPerDl)
    local mmol
    if tonumber(m.GlucoseUnits) == 0 and tonumber(m.Value) then
      mmol = tonumber(m.Value) -- exactly what the phone app shows
    else
      mmol = math.floor(mgdl / 18.0182 * 10 + 0.5) / 10
    end
    lastReading = {
      mgdl = mgdl,
      mmol = mmol,
      trend = tonumber(m.TrendArrow) or 0,
      readingTs = parseFactoryTimestamp(m.FactoryTimestamp),
      localTime = m.Timestamp,
      fetchedMs = noctalia.nowMs(),
    }
    failures = 0
    busy = false
    nextFetchMs = noctalia.nowMs() + cfg("poll_seconds", 60) * 1000
    publish(nil)
  end)
  if not started then fail("could not start HTTP request (offline mode?)") end
end

local function fetch()
  if busy or authBlocked then return end
  busy = true
  local email = noctalia.string.trim(tostring(cfg("email", "")))
  local nowS = noctalia.nowMs() / 1000
  if session and session.email == email and (session.expires == 0 or session.expires > nowS + 60) then
    base = session.base or DEFAULT_BASE
    fetchConnections(false)
  else
    session = nil
    startLogin()
  end
end

local function manualRefresh()
  local now = noctalia.nowMs()
  if now - lastManualMs < MANUAL_MIN_GAP_MS then return end
  lastManualMs = now
  authBlocked = nil
  nextFetchMs = 0
  fetch()
end

-- ── Entry callbacks ──────────────────────────────────────────────────────────

loadSession()
publish(nil)
noctalia.setUpdateInterval(TICK_MS)

function update()
  if noctalia.nowMs() >= nextFetchMs then fetch() end
end

function onConfigChanged()
  local email = noctalia.string.trim(tostring(cfg("email", "")))
  if session and session.email ~= email then
    session = nil
    saveSession()
  end
  -- Credentials may have been fixed: lift the auth block and fetch right away.
  authBlocked = nil
  failures = 0
  nextFetchMs = 0
  publish(nil)
end

-- Widget click publishes "refresh"; also: noctalia msg plugin frigaut/libre-glucose:fetcher all refresh
noctalia.state.watch("refresh", function()
  manualRefresh()
end)

function onIpc(event, _payload)
  if event == "refresh" then
    lastManualMs = 0
    manualRefresh()
  elseif event == "logout" then
    session = nil
    saveSession()
    noctalia.log("libre-glucose: cached session cleared")
  end
end
