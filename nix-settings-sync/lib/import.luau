--!nonstrict
-- The other direction: writes settings.toml from the Nix file (sync) and removes the
-- `strip_keys` from it. Both go through commit(), which validates the new file with
-- `noctalia config validate` and renames it over settings.toml; Noctalia watches that
-- file and reloads it on its own.

local toml = require("./toml.luau")
local exporter = require("./export.luau")

local M = {}

local COMMAND_TIMEOUT_MS = 30000
local TMP_NAME = ".nix-settings-sync.import.toml"
local BACKUP_NAME = "settings.before-import.toml"

-- Renders the file's `.settings` as TOML, one dotted line per value. Done in Nix because
-- Nix knows an int from a float, which JSON decoded in Luau does not. `pkgs` is a stub:
-- only `.settings` is evaluated, so nixpkgs is not needed.
local EXPR = [=[
{ file }:
let
  b = builtins;
  key = k: if b.match "[A-Za-z0-9_-]+" k != null then k else b.toJSON k;
  float = v: let s = b.toJSON v; in if b.match "-?[0-9]+" s != null then s + ".0" else s;
  inline = v:
    if b.isAttrs v then
      if v == { } then "{}"
      else "{ " + b.concatStringsSep ", " (map (k: "${key k} = ${inline v.${k}}") (b.attrNames v)) + " }"
    else if b.isList v then
      if v == [ ] then "[]" else "[ " + b.concatStringsSep ", " (map inline v) + " ]"
    else if b.isString v then b.toJSON v
    else if b.isBool v then (if v then "true" else "false")
    else if b.isFloat v then float v
    else if b.isInt v then toString v
    else throw "nix-settings-sync: unsupported value";
  lines = path: v:
    if b.isAttrs v && v != { } then b.concatLists (map (k: lines (path ++ [ (key k) ]) v.${k}) (b.attrNames v))
    else [ "${b.concatStringsSep "." path} = ${inline v}\n" ];
  settings = (import file { pkgs = { writeShellScriptBin = _: _: { }; }; }).settings;
in
if settings == { } then "" else b.concatStringsSep "" (lines [ ] settings)
]=]

local function firstLines(text, n)
	local lines = {}
	for line in string.gmatch(noctalia.string.trim(text or ""), "[^\n]+") do
		table.insert(lines, line)
		if #lines == n then
			break
		end
	end
	return table.concat(lines, "\n")
end

-- The file's settings as a root table node, or nil, err.
local function fetch(target, checkpoint, await)
	if not noctalia.commandExists("nix-instantiate") then
		return nil, noctalia.tr("errors.no_nix")
	end
	local result = await(function(done)
		return noctalia.runAsync(
			{ "nix-instantiate", "--eval", "--strict", "--json", "--expr", EXPR, "--argstr", "file", target },
			done,
			COMMAND_TIMEOUT_MS
		)
	end)
	if not result or result.timedOut then
		return nil, noctalia.tr("errors.timeout_import", { command = "nix-instantiate --eval" })
	end
	if result.exitCode ~= 0 or result.stdoutTruncated then
		local reason = result.stdoutTruncated and "output too large" or firstLines(result.stderr, 6)
		return nil, noctalia.tr("errors.eval", { path = target, error = reason })
	end
	local ok, text = pcall(noctalia.json.decode, result.stdout)
	if not ok or type(text) ~= "string" then
		return nil, noctalia.tr("errors.eval", { path = target, error = "unexpected output" })
	end
	local root, parseErr = toml.parse(text, checkpoint)
	if not root then
		return nil, noctalia.tr("errors.eval", { path = target, error = parseErr })
	end
	return root
end

local function graft(root, path, node)
	local tbl = root
	for n = 1, #path - 1 do
		local child = tbl.map[path[n]]
		if child == nil or child.t ~= "table" then
			if child == nil then
				table.insert(tbl.keys, path[n])
			end
			child = { t = "table", map = {}, keys = {} }
			tbl.map[path[n]] = child
		end
		tbl = child
	end
	local last = path[#path]
	if tbl.map[last] == nil then
		table.insert(tbl.keys, last)
	end
	tbl.map[last] = node
end

-- Replaces settings.toml with `root`. `source` is the file's signature from when the
-- caller read it: when it changed since (a save in the GUI), nothing is written.
-- Returns true, or false and an error message, or false, nil, true for "changed, try again".
local function commit(root, source, checkpoint, await)
	local path = exporter.settingsPath()
	local dir = string.match(path, "^(.*)/[^/]*$")
	local text = toml.render(root, checkpoint)

	local made, mkdirErr = noctalia.mkdirAll(dir)
	if not made then
		return false, noctalia.tr("errors.write_state", { path = dir, error = tostring(mkdirErr) })
	end
	local tmp = dir .. "/" .. TMP_NAME
	local written, writeErr = noctalia.writeFile(tmp, text)
	if not written then
		return false, noctalia.tr("errors.write_state", { path = tmp, error = tostring(writeErr) })
	end

	if noctalia.commandExists("noctalia") then
		local result = await(function(done)
			return noctalia.runAsync({ "noctalia", "config", "validate", tmp }, done, COMMAND_TIMEOUT_MS)
		end)
		if result and result.timedOut then
			noctalia.removeFile(tmp)
			return false, noctalia.tr("errors.timeout_import", { command = "noctalia config validate" })
		end
		if result and result.exitCode ~= 0 then
			noctalia.removeFile(tmp)
			local reason = firstLines((result.stdout or "") .. "\n" .. (result.stderr or ""), 6)
			return false, noctalia.tr("errors.rejected", { error = reason })
		end
	end

	if exporter.signature(path) ~= source then
		noctalia.removeFile(tmp)
		return false, nil, true
	end

	local dataDir = noctalia.pluginDataDir()
	local previous = noctalia.fileExists(path) and noctalia.readFile(path)
	if dataDir and previous then
		noctalia.writeFile(dataDir .. "/" .. BACKUP_NAME, previous)
	end

	local renamed, renameErr = noctalia.renameFile(tmp, path)
	if not renamed then
		noctalia.removeFile(tmp)
		return false, noctalia.tr("errors.write_state", { path = path, error = tostring(renameErr) })
	end
	return true
end

-- Makes settings.toml match the Nix file at `target`. The paths that never reach the
-- file (`local_keys`, the wallpaper paths) keep their current values.
function M.import(cfg, target, source, checkpoint, await)
	local incoming, err = fetch(target, checkpoint, await)
	if not incoming then
		return false, err
	end
	exporter.take(incoming, exporter.patterns(cfg, true), checkpoint)

	local state, stateErr = exporter.readState(checkpoint)
	if not state then
		return false, stateErr
	end
	for _, entry in exporter.take(state, exporter.patterns(cfg, false), checkpoint) do
		graft(incoming, entry.path, entry.node)
	end
	return commit(incoming, source, checkpoint, await)
end

-- Removes the `strip_keys` from settings.toml.
function M.strip(cfg, source, checkpoint, await)
	local state, err = exporter.readState(checkpoint)
	if not state then
		return false, err
	end
	exporter.take(state, exporter.compilePatterns(cfg.stripKeys), checkpoint)
	return commit(state, source, checkpoint, await)
end

return M
