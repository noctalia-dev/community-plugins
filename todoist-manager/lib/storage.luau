--!nonstrict
-- lib/storage.luau
-- Shared atomic JSON persistence in pluginDataDir() with 600 permissions.
local M = {}

function M.filePath(name)
	local dir = noctalia.pluginDataDir()
	if type(dir) ~= "string" or dir == "" then
		return nil
	end
	return dir .. "/" .. name
end

function M.loadJson(filename, schema)
	local path = M.filePath(filename)
	if path == nil or not noctalia.fileExists(path) then
		return nil
	end
	local raw = noctalia.readFile(path)
	if type(raw) ~= "string" or raw == "" then
		return nil
	end
	local ok, data = pcall(noctalia.json.decode, raw)
	if not ok or type(data) ~= "table" or data.schema ~= schema then
		return nil
	end
	return data
end

function M.saveJson(filename, payload)
	local path = M.filePath(filename)
	local tmp = M.filePath(filename .. ".tmp")
	if path == nil or tmp == nil or type(payload) ~= "table" then
		return false
	end
	local encoded = noctalia.json.encode(payload)
	if type(encoded) ~= "string" then
		return false
	end
	if not noctalia.writeFile(tmp, encoded) then
		return false
	end
	if not noctalia.renameFile(tmp, path) then
		return false
	end
	noctalia.runAsync({ "chmod", "600", path })
	return true
end

function M.remove(filename)
	local path = M.filePath(filename)
	if path ~= nil and noctalia.fileExists(path) then
		noctalia.removeFile(path)
	end
end

return M
