// Development only. Run with node --test and luau-web 1.5.1 available.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { LuauState } from "luau-web";

const read = name => readFileSync(new URL("../" + name, import.meta.url), "utf8");

test("catalog lists mail clients as alternatives", () => {
  assert.match(read("plugin.toml"), /dependencies = \["thunderbird or betterbird",/);
});

test("auto selection, overrides and launch arguments", async t => {
  const vm = await LuauState.createAsync();
  t.after(() => vm.destroy());
  const source = `
local available, override, launch = {}, nil, nil
local function noop() end
local noctalia = {
  string = { trim = function(x) return (x:gsub("^%s*(.-)%s*$", "%1")) end },
  commandExists = function(name) return available[name] == true end,
  getConfig = function(key) if key == "thunderbird_command" then return override end end,
  runAsync = function(cmd) launch = cmd return true end,
  getenv = noop, expandPath = tostring, pluginDir = noop, fileExists = noop,
  fileInfo = noop, readFile = noop, mkdirAll = noop, state = {watch = noop, set = noop},
}
${read("service.luau")}
assert(not command_available())
available.betterbird = true
assert(command_available() and thunderbird_command() == "betterbird")
launch_thunderbird(true)
assert(launch == "betterbird -compose")
open_addons_manager()
assert(launch == "betterbird -chrome about:addons")
available.thunderbird = true
assert(thunderbird_command() == "thunderbird")
open_addons_manager()
assert(launch == "thunderbird -chrome about:addons")
override = " betterbird "
launch_thunderbird(false)
assert(launch == "betterbird")
override = "auto"
assert(thunderbird_command() == "thunderbird")
available.thunderbird = nil
override = "thunderbird"
assert(thunderbird_command() == "thunderbird" and not command_available())
override = "/opt/betterbird/betterbird"
assert(command_available() and thunderbird_command() == override)
override = "missing"
assert(not command_available())
override = "/opt/mail wrapper"
assert(command_available() and thunderbird_command() == override)
`;
  await vm.loadstring(source, "client", true)();
});
