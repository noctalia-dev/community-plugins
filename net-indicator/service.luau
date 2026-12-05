--!nonstrict
-- net-indicator — headless service (data owner for the two net widget
-- instances: direction = down / up).
--
-- Reads /proc/net/dev directly via noctalia.readFile (not a shelled-out
-- subprocess): spawning a runAsync subprocess every tick measurably
-- increased how often this host hit a pre-existing, unrelated libgmp
-- segfault inside Noctalia's own async-process-spawning thread
-- (LuauHost::startAsyncProcess) -- a latent engine bug this plugin has no
-- business exercising a thousand-plus times an hour just to read one file.

local TICK_MS = 3000

-- /proc/net/dev row: "iface: rxBytes rxPackets ... (6 more) txBytes ...".
local NET_ROW = "%s*([%w%.%-]+):%s+(%d+)%s+%d+%s+%d+%s+%d+%s+%d+%s+%d+%s+%d+%s+%d+%s+(%d+)"

local prevNet = nil -- { rx, tx, atMs }

local function sampleNet(netSection)
  local rx, tx = 0, 0
  for iface, rxB, txB in netSection:gmatch(NET_ROW) do
    if iface ~= "lo" then
      rx += tonumber(rxB) or 0
      tx += tonumber(txB) or 0
    end
  end

  local nowMs = os.time() * 1000
  if not prevNet then
    prevNet = { rx = rx, tx = tx, atMs = nowMs }
    return nil
  end
  local dtMs = nowMs - prevNet.atMs
  local drx = rx - prevNet.rx
  local dtx = tx - prevNet.tx
  prevNet = { rx = rx, tx = tx, atMs = nowMs }
  if dtMs <= 0 then return nil end

  -- bytes -> megabits: *8 bits/byte / 1e6 bits/Mbit, over dtMs/1000 seconds.
  local downMbit = (drx * 8 / 1000000) / (dtMs / 1000)
  local upMbit = (dtx * 8 / 1000000) / (dtMs / 1000)
  if downMbit < 0 then downMbit = 0 end
  if upMbit < 0 then upMbit = 0 end
  return downMbit, upMbit
end

local function sampleProc()
  local netText = noctalia.readFile("/proc/net/dev")
  if type(netText) == "string" then
    local downMbit, upMbit = sampleNet(netText)
    if downMbit ~= nil then
      noctalia.state.set("net_throughput", { down_mbit = downMbit, up_mbit = upMbit })
    end
  end
end

-- ── wiring ───────────────────────────────────────────────────────────────

noctalia.state.set("net_throughput", { down_mbit = 0, up_mbit = 0 })

noctalia.setUpdateInterval(TICK_MS)

function update()
  sampleProc()
end
