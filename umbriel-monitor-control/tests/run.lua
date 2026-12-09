-- Run with any Lua 5.x once installed:  lua tests/run.lua
-- Exercises config.luau (the pure patching module) against fixture text.
-- The plugin's Luau `require("./config.luau")` is a no-op here; we load the
-- module from source with the extension swapped.

-- Lua 5.1 has loadstring; 5.2+ moved string chunks into load(). Both spellings
-- take (source, chunkname) in the same order.
local compile = loadstring or load

local function loadModule(name)
  local script = arg and arg[0] or "run.lua"
  local path = script:gsub("tests/run%.lua$", "")
  if path == script then
    path = "./"
  end
  local file = assert(io.open(path .. name, "r"))
  local src = file:read("*a")
  file:close()
  -- strip the Luau attribute line; load the module body as a Lua chunk
  src = src:gsub("^%-%!%S+%c*", "")
  return assert(compile(src, name))()
end

local config = loadModule("config.luau")
local layout = loadModule("layout.luau")
local passed, failed = 0, 0

local function check(name, cond)
  if cond then
    passed = passed + 1
    print("ok    " .. name)
  else
    failed = failed + 1
    print("FAIL  " .. name)
  end
end

local FIXTURE = table.concat({
  "[general]",
  'mod_key = "Super"',
  "",
  "[output.eDP-1]",
  "enabled = true",
  'mode = "1920x1080@120"                        # WIDTHxHEIGHT',
  "position = [0, 0]                             # Logical top-left",
  "scale = 1.0",
  'transform = "normal"                          # normal, 90, 180, 270, or a flipped variant',
  "",
  "[output.DP-1]",
  "enabled = true                                # False removes the output",
  'mode = "2560x1440@144"',
  "position = [-2560, 0]",
  "scale = 1.0",
  "#vrr = \"fullscreen\"",
  "",
  "[output.DP-1.layout.scrolling]",
  "default_width_fraction = 0.4",
  "",
  '[output."AOC CQ32G4 0x1F"]',
  'mode = "1920x1080@60"',
  "",
  "[layout.master]",
  'position = "left"',
  "",
}, "\n")

-- mode replacement keeps comments and touches only the target section
local out = config.patchConfig(FIXTURE, "DP-1", { mode = "1920x1080@120" })
check("mode replaced", out:find('mode = "1920x1080@120"', 1, true) ~= nil)
check("old mode gone from DP-1", out:find('mode = "2560x1440@144"') == nil)
local hits = 0
for _ in out:gmatch('mode = "1920x1080@120"') do hits = hits + 1 end
check("both eDP-1 and DP-1 now hold 120@1080", hits == 2)
check("layout.master position untouched", out:find('position = "left"') ~= nil)
check("trailing comment survives", out:find("# WIDTHxHEIGHT") ~= nil)
check("commented vrr untouched", out:find('#vrr = "fullscreen"') ~= nil)

-- position replacement lands inside the right section, not a later one
out = config.patchConfig(FIXTURE, "DP-1", { x = 1920, y = 0 })
local dpBlock = out:match("%[output%.DP%-1%](.-)%[output%.DP%-1%.")
check("position in DP-1", dpBlock ~= nil and dpBlock:find("position = %[1920, 0%]") ~= nil)
check("no stray position at EOF", not out:sub(-80):find("1920, 0"))

-- stop boundary: the nested [output.DP-1.layout.scrolling] header ends the
-- base section, so keys must not be appended below it; and exactly one
-- position line may be injected.
out = config.patchConfig(FIXTURE, "DP-1", { x = 5, y = 6 })
local injected = "position = %[5, 6%]"
local occurrences = 0
for _ in out:gmatch(injected) do occurrences = occurrences + 1 end
local at = out:find(injected)
local nested = out:find("%[output%.DP%-1%.layout%.scrolling%]")
check("append stays inside section", at ~= nil and nested ~= nil and at < nested)
check("exactly one position injected", occurrences == 1)

-- trailing inline comments on the replaced line survive verbatim: the comment
-- must be re-attached with exactly one '#' (an earlier version added a second
-- one and grew it on every patch)
out = config.patchConfig(FIXTURE, "eDP-1", { mode = "800x600@60" })
local eModeLine = out:match('mode = "800x600@60"[^\n]*')
check("inline comment preserved verbatim", eModeLine == 'mode = "800x600@60" # WIDTHxHEIGHT')
check("no doubled comment", out:find("# #", 1, true) == nil)
check("commented vrr still untouched", out:find('#vrr = "fullscreen"') ~= nil)

-- regression: patching the same commented key repeatedly must not grow hashes
local repeated = config.patchConfig(FIXTURE, "eDP-1", { mode = "1280x720@60" })
repeated = config.patchConfig(repeated, "eDP-1", { mode = "800x600@60" })
repeated = config.patchConfig(repeated, "eDP-1", { mode = "1024x768@60" })
local repeatedLine = repeated:match('mode = "1024x768@60"[^\n]*')
local hashes = select(2, repeatedLine:gsub("#", "#"))
check("comment survives repeated patches", repeatedLine == 'mode = "1024x768@60" # WIDTHxHEIGHT')
check("comment hash count stays 1", hashes == 1)

-- the same for a commented position line
out = config.patchConfig(FIXTURE, "eDP-1", { x = 100, y = 200 })
local ePosLine = out:match("position = %[100, 200%][^\n]*")
check("position comment preserved verbatim", ePosLine == "position = [100, 200] # Logical top-left")

-- a '#' inside a quoted value is not a comment and must survive as a value
local quotedHash = "[output.DP-2]\nmode = \"custom#x\"\n"
out = config.patchConfig(quotedHash, "DP-2", { mode = "1024x768@60" })
check("hash inside quotes is not a comment", out:find('mode = "1024x768@60"', 1, true) ~= nil
  and out:find("custom#x", 1, true) == nil)

-- quoted monitor-name header, case-insensitive like Umbriel
out = config.patchConfig(FIXTURE, "aoc cq32g4 0x1f", { mode = "640x480@60" })
check("quoted header matched", out:find('mode = "640x480@60"', 1, true) ~= nil)

-- missing section is appended as a fresh [output.X] at end of file
out = config.patchConfig(FIXTURE, "HDMI-A-1", { mode = "3840x2160@60" })
check("fresh section appended", out:find("%[output%.HDMI%-A%-1%]%s*mode = \"3840x2160@60\"") ~= nil)

-- hzText: snap-to-int and fraction formats
check("hz 143999 -> 144", config.hzText(143999) == "144")
check("hz 120213 -> 120.21", config.hzText(120213) == "120.21")
check("hz 59940 -> 59.94", config.hzText(59940) == "59.94")
check("hz 60000 -> 60", config.hzText(60000) == "60")

-- empty name rejected before touching text
local bad, reason = config.patchConfig(FIXTURE, "", { mode = "x" })
check("empty name rejected", bad == nil and reason ~= nil)

-- ── transform: the rotate option ─────────────────────────────────────────────

-- replacing an existing transform keeps its trailing comment verbatim
out = config.patchConfig(FIXTURE, "eDP-1", { transform = "90" })
check("transform replaced", out:find('transform = "90"', 1, true) ~= nil)
check("old transform gone from eDP-1", out:find('transform = "normal"') == nil)
local eTransform = out:match('transform = "90"[^\n]*')
check("transform comment preserved verbatim",
  eTransform == 'transform = "90" # normal, 90, 180, 270, or a flipped variant')
check("transform patch leaves the mode alone", out:find('mode = "1920x1080@120"', 1, true) ~= nil)

-- a section without a transform gets one appended inside its own section,
-- before the nested header that ends it
out = config.patchConfig(FIXTURE, "DP-1", { transform = "flipped-90" })
local dpBlock = out:match("%[output%.DP%-1%](.-)%[output%.DP%-1%.")
check("transform appended inside DP-1",
  dpBlock ~= nil and dpBlock:find('transform = "flipped%-90"') ~= nil)

-- every value of Umbriel's vocabulary is written; anything else never is
local allWritten = true
for _, value in ipairs(config.TRANSFORMS) do
  local patched = config.patchConfig(FIXTURE, "DP-1", { transform = value })
  if patched == nil or patched:find('transform = "' .. value .. '"', 1, true) == nil then
    allWritten = false
  end
end
check("every vocabulary value is written", allWritten)
check("an unknown transform changes nothing",
  config.patchConfig(FIXTURE, "DP-1", { transform = "clockwise" }) == FIXTURE)
check("a number is not a transform",
  config.patchConfig(FIXTURE, "DP-1", { transform = 90 }) == FIXTURE)

check("isTransform accepts the whole vocabulary", (function()
  for _, value in ipairs(config.TRANSFORMS) do
    if not config.isTransform(value) then
      return false
    end
  end
  return true
end)())
check("isTransform rejects an unknown value", config.isTransform("clockwise") == false)
check("isTransform rejects nil", config.isTransform(nil) == false)
check("isTransform rejects a number", config.isTransform(90) == false)

-- rotation buttons + flip toggle: a transform splits into degrees and a mirror
-- flag, and composes back to exactly the same value
local function parts(value)
  local degrees, flipped = config.transformParts(value)
  return tostring(degrees) .. (flipped and "f" or "")
end
check("parts: normal is 0", parts("normal") == "0")
check("parts: 90 is 90", parts("90") == "90")
check("parts: 270 is 270", parts("270") == "270")
check("parts: flipped is 0 mirrored", parts("flipped") == "0f")
check("parts: flipped-180 is 180 mirrored", parts("flipped-180") == "180f")
check("parts: nil reads as 0", parts(nil) == "0")
check("parts: an unknown value reads as 0", parts("clockwise") == "0")
check("compose: 0 is normal", config.composeTransform(0, false) == "normal")
check("compose: 0 mirrored is flipped", config.composeTransform(0, true) == "flipped")
check("compose: 90 is 90", config.composeTransform(90, false) == "90")
check("compose: 270 mirrored is flipped-270", config.composeTransform(270, true) == "flipped-270")
check("compose: an odd angle is refused", config.composeTransform(45, false) == nil)
check("compose: a missing angle is refused", config.composeTransform(nil, false) == nil)
check("every transform round-trips through its parts", (function()
  for _, value in ipairs(config.TRANSFORMS) do
    local degrees, flipped = config.transformParts(value)
    if config.composeTransform(degrees, flipped) ~= value then
      return false
    end
  end
  return true
end)())
check("rotations x flip cover all eight transforms", (function()
  local seen, count = {}, 0
  for _, degrees in ipairs(config.ROTATIONS) do
    for _, flipped in ipairs({ false, true }) do
      local value = config.composeTransform(degrees, flipped)
      if not config.isTransform(value) or seen[value] then
        return false
      end
      seen[value] = true
      count = count + 1
    end
  end
  return count == #config.TRANSFORMS
end)())

-- scale: Umbriel's range, short labels, TOML floats, and the live value kept
check("isScale accepts 1.25", config.isScale(1.25))
check("isScale accepts the bounds", config.isScale(0.25) and config.isScale(4))
check("isScale rejects out of range", not config.isScale(0.2) and not config.isScale(4.5))
check("isScale rejects a string", not config.isScale("2"))
check("isScale rejects NaN", not config.isScale(0 / 0))
check("scaleText 1 is 1", config.scaleText(1) == "1")
check("scaleText 1.5 is 1.5", config.scaleText(1.5) == "1.5")
check("scaleText 1.25 is 1.25", config.scaleText(1.25) == "1.25")
check("scaleToml 2 is 2.0", config.scaleToml(2) == "2.0")
check("scaleToml 1.75 is 1.75", config.scaleToml(1.75) == "1.75")
check("scaleSteps: a 1080p panel stops at 1.5", (function()
  local steps = config.scaleSteps(1, 1920, 1080)
  return #steps == 3 and steps[1] == 1 and steps[3] == 1.5
end)())
check("scaleSteps: a 4K panel goes to 3", (function()
  local steps = config.scaleSteps(1, 3840, 2160)
  return steps[#steps] == 3 and #steps == #config.SCALE_PRESETS
end)())
check("scaleSteps: a rotated panel counts its short side", #config.scaleSteps(1, 1080, 1920) == 3)
check("scaleSteps keeps an odd live scale, in order", (function()
  local steps = config.scaleSteps(1.6, 2560, 1440)
  return #steps == 5 and steps[4] == 1.6 and steps[3] == 1.5 and steps[5] == 2
end)())
check("scaleSteps keeps a live scale the size would hide", (function()
  local steps = config.scaleSteps(2, 1920, 1080)
  return steps[#steps] == 2
end)())
check("scaleSteps without a size offers up to 2", (function()
  local steps = config.scaleSteps(1, nil, nil)
  return steps[#steps] == 2
end)())
check("patch writes a scale float", (function()
  local out = config.patchConfig("[output.eDP-1]\nmode = \"1920x1080@60\"", "eDP-1", { scale = 2 })
  return out ~= nil and string.find(out, "scale = 2.0", 1, true) ~= nil
end)())
check("patch refuses an out-of-range scale", (function()
  local out = config.patchConfig("[output.eDP-1]", "eDP-1", { scale = 9 })
  return out ~= nil and string.find(out, "scale", 1, true) == nil
end)())

-- slider steps, curated: the HDMI monitor and laptop panel from a real
-- `umbriel outputs --json` (an AOC CQ32G4 that also takes 4K, and a 1080p
-- 120 Hz panel)
local function m(w, h, mhz, flags)
  local mode = { width = w, height = h, refresh_mhz = mhz }
  for key, value in pairs(flags or {}) do
    mode[key] = value
  end
  return mode
end
local AOC = {
  m(640, 480, 59929), m(640, 480, 59940), m(640, 480, 120008), m(720, 576, 50000),
  m(800, 600, 60317), m(1024, 768, 60004), m(1280, 720, 59943), m(1280, 1024, 60020),
  m(1280, 1440, 59913), m(1920, 1080, 50000), m(1920, 1080, 59939), m(1920, 1080, 60000),
  m(1920, 1080, 119879), m(2560, 1440, 60000, { preferred = true, current = true }),
  m(2560, 1440, 120000), m(2560, 1440, 144001), m(3840, 2160, 50000), m(3840, 2160, 59940),
}
local res = config.resolutionSteps(AOC)
check("resolutionSteps keeps the native shape from 1080p up", #res == 3)
check("resolutionSteps smallest first", res[1].key == "1920x1080" and res[2].key == "2560x1440"
  and res[3].key == "3840x2160")
check("resolutionSteps of nothing is empty", #config.resolutionSteps(nil) == 0)
check("resolutionSteps keeps an odd current size", (function()
  local modes = { m(2560, 1440, 60000, { preferred = true }), m(1920, 1080, 60000), m(1280, 1024, 60020, { current = true }) }
  local list = config.resolutionSteps(modes)
  return #list == 3 and list[1].key == "1280x1024"
end)())
check("resolutionSteps of a small display offers its native size", (function()
  local list = config.resolutionSteps({ m(1366, 768, 60000, { preferred = true }), m(1024, 768, 60000) })
  return #list == 1 and list[1].key == "1366x768"
end)())
check("resolutionSteps stops at the limit", (function()
  local modes = {}
  for _, h in ipairs({ 1080, 1152, 1440, 1620, 1800, 2160, 2880 }) do
    table.insert(modes, m(h * 16 / 9, h, 60000))
  end
  return #config.resolutionSteps(modes) == config.RESOLUTION_LIMIT
end)())
check("resolutionLabel names 4K", config.resolutionLabel("3840x2160") == "4K")
check("resolutionLabel names 1440p", config.resolutionLabel("2560x1440") == "1440p")
check("resolutionLabel names an ultrawide 5K2K", config.resolutionLabel("5120x2160") == "5K2K")
check("resolutionLabel passes junk through", config.resolutionLabel("wide") == "wide")

local hz = config.refreshSteps(AOC, "2560x1440")
check("refreshSteps slowest first", #hz == 3 and hz[1].label == "60" and hz[2].label == "120" and hz[3].label == "144")
check("refreshSteps keep the mode line", hz[3].mode.refresh_mhz == 144001)
local hd = config.refreshSteps(AOC, "1920x1080")
check("refreshSteps merge 59.94 into 60 and drop 50", #hd == 2 and hd[1].mode.refresh_mhz == 60000)
local uhd = config.refreshSteps(AOC, "3840x2160")
check("refreshSteps: 59.94 alone is one 60 Hz step", #uhd == 1 and uhd[1].label == "60")
check("refreshSteps fall back to slow rates when that is all", (function()
  local list = config.refreshSteps({ m(1920, 1080, 50000), m(1920, 1080, 30000) }, "1920x1080")
  return #list == 2 and list[1].label == "30"
end)())
check("refreshSteps of an unknown size is empty", #config.refreshSteps(AOC, "800x601") == 0)
check("nearestRefresh keeps an offered rate", config.nearestRefresh(hz, 120000) == 2)
check("nearestRefresh picks the closest", config.nearestRefresh(hz, 143998) == 3)
check("nearestRefresh of an empty list is nil", config.nearestRefresh({}, 60000) == nil)
check("modeId spells WxH@Hz", config.modeId(hz[1].mode) == "2560x1440@60")

-- what to call a display, and its specs line
check("title: a laptop panel is the built-in display",
  config.displayTitle({ name = "eDP-1", make = "AU Optronics", model = "0xED8F" }, "Built-in Display") == "Built-in Display")
check("title: LVDS and DSI are built in too", config.isBuiltIn("LVDS-1") and config.isBuiltIn("DSI-1"))
check("title: an external is its model", config.displayTitle({ name = "HDMI-A-1", make = "AOC", model = "CQ32G4" }) == "CQ32G4")
check("title: a hex model falls back to the make", config.displayTitle({ name = "DP-1", make = "BOE", model = "0x0BCA" }) == "BOE")
check("title: nothing known is the connector", config.displayTitle({ name = "DP-2", make = "", model = "" }) == "DP-2")
check("ppi of the laptop panel", config.pixelDensity(1920, 1080, 340, 190) == 144)
check("ppi of the AOC", config.pixelDensity(2560, 1440, 700, 390) == 93)
check("ppi without a size is nil", config.pixelDensity(1920, 1080, 0, 0) == nil)
check("ppi of a size with the wrong shape is nil", config.pixelDensity(1920, 1080, 160, 160) == nil)
check("ppi of a TV's made-up size is nil", config.pixelDensity(1920, 1080, 16, 9) == nil)
check("specs line", config.displaySpecs(m(1920, 1080, 120213), { width_mm = 340, height_mm = 190 })
  == "1920×1080 · 120 Hz · 144 ppi")
check("specs line without a size", config.displaySpecs(m(1920, 1080, 59940), nil) == "1920×1080 · 60 Hz")

-- mode, position and transform together, on a fresh section
out = config.patchConfig(FIXTURE, "HDMI-A-1", { mode = "3840x2160@60", x = -2160, y = -2160, transform = "90" })
check("fresh section takes mode, position and transform",
  out:find("%[output%.HDMI%-A%-1%]%s*mode = \"3840x2160@60\"%s*position = %[%-2160, %-2160%]%s*transform = \"90\"") ~= nil)

-- idempotence, on the commented transform line
local tOnce = config.patchConfig(FIXTURE, "eDP-1", { transform = "270" })
local tTwice = config.patchConfig(tOnce, "eDP-1", { transform = "270" })
check("transform patch is idempotent", tOnce == tTwice)

-- idempotence: patching with the same mode yields identical text, on a plain
-- key and on a comment-carrying one
local once = config.patchConfig(FIXTURE, "DP-1", { mode = "1280x720@60" })
local twice = config.patchConfig(once, "DP-1", { mode = "1280x720@60" })
check("idempotent", once == twice)

local cOnce = config.patchConfig(FIXTURE, "eDP-1", { mode = "1280x720@60" })
local cTwice = config.patchConfig(cOnce, "eDP-1", { mode = "1280x720@60" })
check("idempotent on commented key", cOnce == cTwice)

-- ── layout.luau: the arrangement map the panel draws ─────────────────────────

local function output(name, x, y, w, h, enabled, scale, transform)
  return {
    name = name,
    enabled = enabled ~= false,
    position = { x = x, y = y },
    scale = scale or 1.0,
    transform = transform,
    modes = {
      { width = w, height = h, refresh_mhz = 143999, current = false },
      { width = w, height = h, refresh_mhz = 59940, current = true },
    },
  }
end

-- stacked: DP-1 above, eDP-1 below - the live setup on the target machine
local stacked = { output("DP-1", 0, -1440, 2560, 1440), output("eDP-1", 0, 0, 1920, 1080) }
local rects = layout.rects(stacked)
check("one rect per enabled output", #rects == 2)
check("logical size comes from the current mode", rects[1].w == 2560 and rects[1].h == 1440)
check("negative y kept", rects[1].y == -1440)
local minX, minY, maxX, maxY = layout.bounds(rects)
check("bounds cover the stack", minX == 0 and minY == -1440 and maxX == 2560 and maxY == 1080)

check("disabled outputs are not drawn", #layout.rects({ output("DP-1", 0, 0, 100, 100, false) }) == 0)
check("no usable mode, no rect", #layout.rects({ { name = "X", enabled = true, modes = {} } }) == 0)
check("scale divides the mode", (function()
  local scaled = layout.rects({ output("DP-1", 0, 0, 2560, 1440, true, 2.0) })[1]
  return scaled.w == 1280 and scaled.h == 720
end)())

-- rotation: a 90/270 transform swaps the drawn extents, flipped or not - and
-- nothing else does
check("swap: 90", layout.swapsExtents("90") == true)
check("swap: 270", layout.swapsExtents("270") == true)
check("swap: flipped-90", layout.swapsExtents("flipped-90") == true)
check("swap: flipped-270", layout.swapsExtents("flipped-270") == true)
check("no swap: normal", layout.swapsExtents("normal") == false)
check("no swap: 180", layout.swapsExtents("180") == false)
check("no swap: flipped", layout.swapsExtents("flipped") == false)
check("no swap: flipped-180", layout.swapsExtents("flipped-180") == false)
check("no swap: nil", layout.swapsExtents(nil) == false)

local portraitRect = layout.rects({ output("DP-1", 0, 0, 2560, 1440, true, 1.0, "flipped-90") })[1]
check("flipped-90 draws the extents swapped", portraitRect.w == 1440 and portraitRect.h == 2560)
local upsideDownRect = layout.rects({ output("DP-1", 0, 0, 2560, 1440, true, 1.0, "180") })[1]
check("180 keeps the extents", upsideDownRect.w == 2560 and upsideDownRect.h == 1440)
local normalRect = layout.rects({ output("DP-1", 0, 0, 2560, 1440, true, 1.0, "normal") })[1]
check("normal keeps the extents", normalRect.w == 2560 and normalRect.h == 1440)
-- a rotated output and its rotated neighbour tile correctly: the snap slots and
-- the map both work in the rotated (swapped) space
local portraitStack = layout.rects({
  output("DP-1", 0, -2560, 2560, 1440, true, 1.0, "90"),
  output("eDP-1", 0, 0, 1920, 1080),
})
check("a rotated monitor is measured in swapped extents", portraitStack[1].w == 1440 and portraitStack[1].h == 2560)
-- a rotated monitor snaps against its own swapped extents: a 2560x1440 panel
-- turned on its side is 1440 wide and 2560 tall, so the slot above a
-- 1080-tall laptop is at -2560, not -1440
local portraitSlots = layout.slots(
  { x = 0, y = -2560, w = portraitStack[1].w, h = portraitStack[1].h },
  { { x = 0, y = 0, w = 1920, h = 1080 } })
check("snap slots use the rotated height", (function()
  for _, slot in ipairs(portraitSlots) do
    if slot.x == 0 and slot.y == -2560 and slot.h == 2560 then
      return true
    end
  end
  return false
end)())

local map = layout.map(rects, 400, 150)
check("stacked arrangement is two bands", #map.bands == 2)
check("upper band holds the monitor above", map.bands[1].items[1].name == "DP-1")
check("lower band holds the monitor below", map.bands[2].items[1].name == "eDP-1")
check("above draws smaller y than below", map.bands[1].items[1].y < map.bands[2].items[1].y)
check("map keeps the arrangement inside the canvas", (function()
  for _, item in ipairs(map.items) do
    if item.x < 0 or item.y < 0 or item.x + item.w > 400 or item.y + item.h > 150 then
      return false
    end
  end
  return true
end)())
check("aspect ratio preserved (height is the constraint)",
  math.abs(map.scale - math.min(400 / 2560, 150 / 2520)) < 1e-9)

-- side by side: one band, ordered left to right
local side = layout.rects({ output("DP-1", 0, 0, 2560, 1440), output("eDP-1", 2560, 0, 1920, 1080) })
local sideMap = layout.map(side, 400, 150)
check("side-by-side arrangement is one band", #sideMap.bands == 1)
check("items ordered left to right", sideMap.bands[1].items[1].name == "DP-1"
  and sideMap.bands[1].items[2].name == "eDP-1")
check("second monitor starts where the first ends",
  sideMap.bands[1].items[2].x >= sideMap.bands[1].items[1].x + sideMap.bands[1].items[1].w - 1)

-- a single monitor is centred, and a tiny one still gets a drawable box
local alone = layout.map(layout.rects({ output("eDP-1", 0, 0, 1920, 1080) }), 400, 150)
check("single monitor centred", math.abs(alone.items[1].x - (400 - alone.items[1].w) / 2) <= 1)
check("single monitor fills the height", alone.items[1].h == 150)
local tiny = layout.map(layout.rects({ output("TINY", 0, 0, 1920, 1080), output("MICRO", 1920, 0, 1, 1) }), 400, 150)
check("tiny monitor keeps a drawable box", tiny.items[2].w >= layout.MIN_PX and tiny.items[2].h >= layout.MIN_PX)
check("empty arrangement draws nothing", #layout.map({}, 400, 150).bands == 0)

-- the drawing plan: offsets that a flex layout turns back into absolute
-- positions. Every offset must be non-negative, and replaying them must land
-- each monitor exactly where the map put it.
local function replayPlan(plan)
  local ok = true
  local cursorY = 0
  for _, row in ipairs(plan.rows) do
    if row.offsetY < 0 then
      ok = false
    end
    cursorY = cursorY + row.offsetY
    local cursorX = 0
    for _, item in ipairs(row.items) do
      if item.offsetX < 0 or item.offsetY < 0 or item.offsetY + item.h > row.height then
        ok = false
      end
      cursorX = cursorX + item.offsetX
      if cursorX ~= item.x or cursorY + item.offsetY ~= item.y then
        ok = false
      end
      cursorX = cursorX + item.w
    end
    cursorY = cursorY + row.height
  end
  return ok, cursorY
end

local stackedPlan = layout.plan(map)
check("stacked plan replays to the map positions", replayPlan(stackedPlan))
check("stacked plan fills the canvas height", select(2, replayPlan(stackedPlan)) == 150)
check("one plan row per band", #stackedPlan.rows == #map.bands)
check("upper row starts at the canvas top", stackedPlan.rows[1].offsetY == 0)
check("lower row starts where the upper one ends", stackedPlan.rows[2].offsetY == 0)
-- the two live monitors sit at x = 0, so they must share a left edge: this is
-- the alignment the panel reproduces with a non-flexible spacer
check("stacked monitors at the same x share a left edge", map.items[1].x == map.items[2].x)

local sidePlan = layout.plan(sideMap)
check("side-by-side plan replays to the map positions", replayPlan(sidePlan))
check("side-by-side plan is one row", #sidePlan.rows == 1)
check("first monitor sits at the row start", sidePlan.rows[1].items[1].offsetX == sidePlan.rows[1].items[1].x)
check("second monitor offsets past the first", sidePlan.rows[1].items[2].offsetX == 0)

-- two monitors with empty space between them: the gap has to survive as a
-- spacer, otherwise the map would draw them edge to edge
local gapped = layout.rects({ output("A", 0, 0, 1000, 1000), output("B", 1500, 0, 1000, 1000) })
local gappedPlan = layout.plan(layout.map(gapped, 1000, 100))
check("a gap between monitors becomes a spacer", gappedPlan.rows[1].items[2].offsetX == 50)
check("gapped plan replays to the map positions", replayPlan(gappedPlan))

-- ── typed coordinates: only whole numbers ever reach the config ──────────────

check("coordinate accepts an integer", layout.coordinate("1440") == 1440)
check("coordinate accepts a signed integer", layout.coordinate("-1440") == -1440)
check("coordinate accepts an explicit plus", layout.coordinate("+15") == 15)
check("coordinate trims spaces", layout.coordinate("  -2560  ") == -2560)
check("coordinate accepts zero", layout.coordinate("0") == 0)
check("coordinate accepts a number from state", layout.coordinate(-2560) == -2560)
check("coordinate rejects empty", (select(1, layout.coordinate(""))) == nil)
check("coordinate rejects whitespace", (select(1, layout.coordinate("   "))) == nil)
check("coordinate rejects words", (select(1, layout.coordinate("left"))) == nil)
check("coordinate rejects fractions", (select(1, layout.coordinate("12.5"))) == nil)
check("coordinate rejects exponents", (select(1, layout.coordinate("1e3"))) == nil)
check("coordinate rejects trailing junk", (select(1, layout.coordinate("12px"))) == nil)
check("coordinate rejects out of range", (select(1, layout.coordinate("100001"))) == nil)
check("coordinate rejects a fractional number", (select(1, layout.coordinate(12.5))) == nil)
check("coordinate reasons are returned", (select(2, layout.coordinate("left"))) ~= nil)

-- ── drag and snap: the slots a dragged monitor can land in ────────────────────

local function hasSlot(list, x, y)
  for _, slot in ipairs(list) do
    if slot.x == x and slot.y == y then
      return slot
    end
  end
  return nil
end

local function overlapsAny(slot, others)
  for _, other in ipairs(others) do
    if slot.x < other.x + other.w and other.x < slot.x + slot.w
      and slot.y < other.y + other.h and other.y < slot.y + slot.h then
      return true
    end
  end
  return false
end

-- the live machine: HDMI-A-1 (2560x1440) stacked above eDP-1 (1920x1080)
local liveHdmi = { name = "HDMI-A-1", x = 1560, y = -2880, w = 2560, h = 1440 }
local liveEdp = { name = "eDP-1", x = 1560, y = -1440, w = 1920, h = 1080 }
local hdmiSlots = layout.slots(liveHdmi, { liveEdp })

check("the current spot is kept as the stay slot", (function()
  local stay = hasSlot(hdmiSlots, 1560, -2880)
  return stay ~= nil and stay.stay == true
end)())
check("right of the laptop, tops level", hasSlot(hdmiSlots, 3480, -1440) ~= nil)
check("right of the laptop, centred", hasSlot(hdmiSlots, 3480, -1620) ~= nil)
check("right of the laptop, bottoms level", hasSlot(hdmiSlots, 3480, -1800) ~= nil)
check("left of the laptop, tops level", hasSlot(hdmiSlots, -1000, -1440) ~= nil)
check("above the laptop, centred", hasSlot(hdmiSlots, 1240, -2880) ~= nil)
check("above the laptop, right edges level", hasSlot(hdmiSlots, 920, -2880) ~= nil)
check("below the laptop, left edges level", hasSlot(hdmiSlots, 1560, -360) ~= nil)
check("side slots are marked h, stacked ones v", (function()
  return hasSlot(hdmiSlots, 3480, -1440).axis == "h" and hasSlot(hdmiSlots, 1560, -360).axis == "v"
end)())
check("no slot overlaps the neighbour", (function()
  for _, slot in ipairs(hdmiSlots) do
    if not slot.stay and overlapsAny(slot, { liveEdp }) then
      return false
    end
  end
  return true
end)())
check("every slot carries the dragged monitor's size", (function()
  for _, slot in ipairs(hdmiSlots) do
    if slot.w ~= 2560 or slot.h ~= 1440 then
      return false
    end
  end
  return true
end)())

-- same-size monitors: the three alignments collapse into one slot per side
local twin = layout.slots({ x = 0, y = 0, w = 1920, h = 1080 }, { { x = 1920, y = 0, w = 1920, h = 1080 } })
check("same-size neighbours give one slot per side plus the stay slot", #twin == 4)

-- three monitors in a row: a slot that would sit on the third one is dropped
local rowOthers = { { x = 0, y = 0, w = 1920, h = 1080 }, { x = 1920, y = 0, w = 1920, h = 1080 } }
local rowSlots = layout.slots({ x = 5000, y = 5000, w = 1920, h = 1080 }, rowOthers)
check("slots between two monitors are dropped", hasSlot(rowSlots, 1920, 0) == nil)
check("no slot overlaps any other monitor", (function()
  for _, slot in ipairs(rowSlots) do
    if not slot.stay and overlapsAny(slot, rowOthers) then
      return false
    end
  end
  return true
end)())
check("slots are whole pixels", (function()
  local odd = layout.slots({ x = 0, y = 0, w = 1001, h = 701 }, { { x = 0, y = 701, w = 1920, h = 1080 } })
  for _, slot in ipairs(odd) do
    if slot.x ~= math.floor(slot.x) or slot.y ~= math.floor(slot.y) then
      return false
    end
  end
  return true
end)())
check("a lone monitor only has its stay slot", #layout.slots({ x = 0, y = 0, w = 10, h = 10 }, {}) == 1)

-- ── the map frame: room for every slot, and stable while it still fits ───────

local liveRects = { liveHdmi, liveEdp }
local frame = layout.frame(liveRects, 390, 240, 8)
check("frame fits every slot inside the canvas", (function()
  for _, rect in ipairs(liveRects) do
    local others = {}
    for _, other in ipairs(liveRects) do
      if other ~= rect then
        table.insert(others, other)
      end
    end
    if not layout.frameHolds(frame, layout.slots(rect, others), 390, 240) then
      return false
    end
  end
  return true
end)())
check("frameHolds sees a rect pushed off the canvas",
  not layout.frameHolds(frame, { { x = 100000, y = 0, w = 10, h = 10 } }, 390, 240))
check("a fixed frame overrides fitting", (function()
  local fixed = layout.map(liveRects, 390, 240, 0, { scale = 0.05, offsetX = 10, offsetY = 200 })
  return fixed.scale == 0.05 and fixed.offsetX == 10
end)())

local insetMap = layout.map({ { name = "A", x = 0, y = 0, w = 2560, h = 1440 } }, 400, 200, 30)
check("an inset map leaves a margin on the limiting axis",
  insetMap.items[1].x >= 30 and insetMap.items[1].x + insetMap.items[1].w <= 370)

print(("\n%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
