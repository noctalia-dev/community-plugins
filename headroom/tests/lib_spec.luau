--!nonstrict
-- Tests for shared plugin modules.

local t = require("./support/t")
local env = require("./support/env")

local host = env.host()
local mods = env.modules(host)
local scheduler = mods.require("lib/scheduler.luau")
local notify = mods.require("lib/notify.luau")
local model = mods.require("lib/model.luau")

t.group("theme", function()
  t.test("creates a hollow ring on first render", function()
    local gaugeHost = env.host()
    local theme = env.modules(gaugeHost).require("lib/theme.luau")
    local path = theme.hollowRing(42, "primary", "#303030")

    t.eq(path, "/data/rings/ring-42-88aaff-303030.svg")
    local svg = gaugeHost.files[path]
    t.ok(svg and svg:find('fill="none"', 1, true), "ring has a transparent center")
    t.ok(svg and svg:find('stroke-dasharray="42 100"', 1, true), "arc shows the requested percentage")
  end)
end)

t.group("bar", function()
  t.test("draws the gauge in the widget's ring style", function()
    local host = env.host()
    env.claudeCreds(host, "tok-a")
    env.serveClaude(host, { ["tok-a"] = "a" })
    env.start(host, "service.luau")
    local bar = env.start(host, "bar.luau")

    local function filled(node)
      return node.type == "glyph" and node.props.name:match("^percentage%-")
    end
    local function hollow(node)
      return node.type == "image" and node.props.path:match("/rings/ring%-")
    end

    t.eq(#env.find(host.barTree, filled), 1, "filled by default")
    host.config.ring_style = "hollow"
    bar.call("update")
    t.eq(#env.find(host.barTree, hollow), 1, "hollow when chosen")
    t.eq(#env.find(host.barTree, filled), 0, "no filled glyph alongside it")
    host.config.ring_style = "filled"
    bar.call("update")
    t.eq(#env.find(host.barTree, filled), 1, "filled again")
  end)

  t.test("renders tracks and reset bars in the configured amount direction", function()
    local host = env.host()
    host.config.bar_style = "track_value"
    host.config.window = "both"
    host.config.display = "remaining"
    env.codexAuth(host)
    local payload = env.decode(host, env.fixture("codex_usage.json"))
    local session = payload.rate_limit.primary_window
    session.used_percent = 93
    session.reset_at = host.clock + 9000
    payload.rate_limit.secondary_window.reset_at = host.clock + 453600
    env.serve(host, {
      ["/wham/usage"] = host.globals.noctalia.json.encode(payload),
    })
    env.start(host, "service.luau")
    local bar = env.start(host, "bar.luau")
    local function nodes(kind)
      return env.find(host.barTree, function(node) return node.type == kind end)
    end
    local bars = nodes("progress")
    t.eq(#bars, 2)
    t.eq(bars[1].props.progress, 0.07)
    t.eq(bars[1].props.marker, 0.5)
    t.eq(bars[1].props.fill, "error")
    t.eq(bars[1].props.track, "on_surface/0.18", "critical tone keeps the unused track neutral")
    t.eq(bars[2].props.progress, 0.92)
    t.eq(bars[2].props.marker, 0.75)
    t.eq(host.tooltip[1].value, "7% left")

    local function hasLabel(text)
      return #env.find(host.barTree, function(node)
        return node.type == "label" and node.props.text == text
      end) > 0
    end
    t.ok(hasLabel("7%") and hasLabel("92%"))
    host.config.bar_style = "track"
    host.config.display = "used"
    bar.call("update")
    bars = nodes("progress")
    t.eq(bars[1].props.progress, 0.93)
    t.eq(bars[2].props.marker, 0.25)
    t.eq(host.tooltip[1].value, "93% used")
    t.eq(#nodes("label"), 0)

    host.config.bar_style = "ring"
    host.config.ring_style = "reset_bar"
    host.config.display = "remaining"
    host.vertical = true
    bar.call("update")
    local rings = nodes("ring")
    t.eq(#rings, 1)
    t.eq(rings[1].props.progress, 0.07)
    t.eq(nodes("progress")[1].props.progress, 0.5)
    t.eq(#nodes("label"), 0)
    host.config.bar_style = "full"
    bar.call("update")
    t.ok(hasLabel("7") and hasLabel("92"), "the existing ring-and-percentage style shows both readings")

    host.clock += 9000
    bar.call("update")
    t.eq(nodes("ring")[1].props.progress, 0, "an expired window clears its old reading")
    t.eq(#nodes("progress"), 0, "an expired window has no reset bar")
  end)
end)

t.group("scheduler", function()
  -- Random runs of every event the service sends it. Invariants:
  --   at most one request per entry is current, and only its reply counts;
  --   a throttled entry is never fetched before its wait is over;
  --   a request with no reply ends within the timeout.
  t.test("invariants over random event sequences", function()
    local seed = 7
    local function rand(n: number): number
      seed = (seed * 1103515245 + 12345) % 2147483648
      return seed % n + 1
    end
    for _ = 1, 200 do
      local entry = scheduler.new()
      local now = 0
      local out = {} -- generations of requests sent
      local throttledUntil = nil
      for _ = 1, 60 do
        local op = rand(7)
        now += rand(120)
        local lost = scheduler.expired(entry, now)
        if lost then
          t.ok(scheduler.finish(entry, entry.generation, now, 300, lost), "timeout ends the request")
        end
        if op == 1 and scheduler.isDue(entry, now) then
          t.ok(throttledUntil == nil or now >= throttledUntil, "never fetched while throttled")
          table.insert(out, scheduler.start(entry, now))
        elseif op == 2 and #out > 0 then
          local generation = out[rand(#out)]
          local code = ({ "network", "rate_limited", "auth", nil })[rand(4)]
          local accepted = scheduler.finish(entry, generation, now, 300, code and model.err(code) or nil)
          t.ok(not accepted or generation == out[#out], "only the latest request's reply counts")
          if accepted then
            throttledUntil = if code == "rate_limited" then entry.nextAt else nil
          end
        elseif op == 3 then
          scheduler.force(entry, now)
        elseif op == 4 then
          scheduler.cap(entry, now, rand(600))
        elseif op == 5 then
          scheduler.abandon(entry, now) -- the sign-in changed
        end
        t.ok(entry.state ~= "inflight" or now - entry.since < scheduler.TIMEOUT_SECONDS + 120, "no request outlives its timeout by a tick")
      end
    end
  end)
end)

t.group("notifications", function()
  local function opts(now: number)
    return {
      critical = 90,
      enabled = true,
      credits = true,
      interval = 300,
      now = now,
      tr = host.globals.noctalia.tr,
      trp = host.globals.noctalia.trp,
      duration = function(s)
        return `{s}s`
      end,
    }
  end
  local function snap(percent: number, resetsAt: number, credits)
    return { windows = { { id = "weekly", label = "Weekly", usedPercent = percent, resetsAt = resetsAt } }, resetCredits = credits }
  end

  t.test("one warning per cycle, whatever the jitter; the reset only when it is news", function()
    local latches = {}
    t.eq(#notify.messages("Claude", snap(92, 1000), latches, opts(0)), 1)
    t.eq(#notify.messages("Claude", snap(95, 1000.4), latches, opts(10)), 0, "same cycle, jittered")
    t.eq(#notify.messages("Claude", snap(80, 1001), latches, opts(20)), 0, "dipped, same cycle")
    t.eq(#notify.messages("Claude", snap(91, 1000), latches, opts(30)), 0, "back over, same cycle")
    local reset = notify.messages("Claude", snap(5, 605800), latches, opts(1100))
    t.eq(#reset, 1)
    t.ok(reset[1].title:find("has reset"), "reset message")

    -- A cycle that ended a week ago is not announced.
    local old = {}
    notify.messages("Claude", snap(95, 1000), old, opts(0))
    t.eq(#notify.messages("Claude", snap(5, 605800), old, opts(600000)), 0)
  end)

  t.test("a credit about to expire is announced once", function()
    local latches = {}
    local credits = { { count = 1, label = "Weekly limit reset", expiresAt = 200000 } }
    t.eq(#notify.messages("Codex", snap(10, 1000, credits), latches, opts(0)), 0, "more than two days left")
    t.eq(#notify.messages("Codex", snap(10, 1000, credits), latches, opts(100000)), 1)
    t.eq(#notify.messages("Codex", snap(10, 1000, credits), latches, opts(100300)), 0)
    -- One reply without the credit list (a failed read) does not re-arm it.
    t.eq(#notify.messages("Codex", snap(10, 1000, nil), latches, opts(100600)), 0)
    t.eq(#notify.messages("Codex", snap(10, 1000, credits), latches, opts(100900)), 0)
  end)
end)

return nil
