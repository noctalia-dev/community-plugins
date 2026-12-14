--!nonstrict
-- lib/token.luau
-- Token resolution and parsing.
-- Order: TODOIST_API_TOKEN -> token_file -> token setting.
-- Never logged, never published, never written to the cache file.
local M = {}

function M.parseTokenText(raw)
	if type(raw) ~= "string" then
		return nil
	end
	for line in raw:gmatch("[^\r\n]+") do
		local t = noctalia.string.trim(line)
		if t ~= "" and t:sub(1, 1) ~= "#" then
			t = t:gsub("^export%s+", "")
			local value = t:match("^[A-Za-z_][A-Za-z0-9_]*%s*=%s*(.+)$")
			if value ~= nil then
				t = value
			end
			t = t:gsub('^"%s*(.*)%s*"$', "%1")
			t = t:gsub("^'%s*(.*)%s*'$", "%1")
			t = noctalia.string.trim(t)
			if t ~= "" then
				return t
			end
		end
	end
	return nil
end

function M.readTokenFile(path)
	if type(path) ~= "string" or noctalia.string.trim(path) == "" then
		return nil
	end
	local raw = noctalia.readFile(noctalia.expandPath(noctalia.string.trim(path)))
	return M.parseTokenText(raw)
end

function M.resolve(cfg)
	local env = noctalia.getenv("TODOIST_API_TOKEN")
	if type(env) == "string" and noctalia.string.trim(env) ~= "" then
		return noctalia.string.trim(env), "env"
	end
	local fromFile = M.readTokenFile(cfg("token_file"))
	if fromFile then
		return fromFile, "file"
	end
	local s = cfg("token")
	if type(s) == "string" and noctalia.string.trim(s) ~= "" then
		return noctalia.string.trim(s), "setting"
	end
	return nil, nil
end

return M
