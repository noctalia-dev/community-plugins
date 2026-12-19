--!nonstrict
-- The parts of the noctalia API the plugin touches, recording what was asked for
-- so the assertions can inspect it. Responses are decoded tables; the host does
-- the real JSON.

local mock = {
	requests = {},
	written = {},
	ran = {},
	downloads = {},
	exists = {},
	tree = nil,
	results = nil,
	logs = {},
	pendingDownloads = {},
	files = {},
	commandFails = false,
	timeouts = {},
	player = nil,
	config = {
		server = "https://example.test/",
		user = "admin",
		password_command = "echo s3cr3t",
	},
}

local function album(id, name, artist)
	return { id = id, name = name, artist = artist, coverArt = "al-" .. id .. "_x" }
end

local function envelope(payload)
	payload["status"] = "ok"
	payload["version"] = "1.16.1"
	return { ["subsonic-response"] = payload }
end

-- A single album comes back as a bare object on purpose: some servers collapse
-- one-element arrays, and the plugin has to normalise that.
mock.http = function(request, cb)
	table.insert(mock.requests, request.url)
	local body
	if request.url:find("type=recent", 1, true) then
		body = envelope({ albumList2 = { album = { album("a2", "Two", "Zwei"), album("a3", "Three", "Drei") } } })
	elseif request.url:find("getAlbumList2", 1, true) then
		body = envelope({ albumList2 = { album = album("a1", "Solo", "One") } })
	elseif request.url:find("search3", 1, true) then
		body = envelope({
			searchResult3 = { artist = { { id = "ar1", name = "One" } }, album = album("a1", "Solo", "One") },
		})
	elseif request.url:find("getAlbum?", 1, true) then
		body = envelope({
			album = {
				coverArt = "al-a1_x",
				song = {
					{ id = "s1", title = "Song One", artist = "Artist One" },
					{ id = "s2", title = "Song Two", artist = "Artist Two" },
				},
			},
		})
	elseif request.url:find("getTopSongs", 1, true) then
		body = envelope({ topSongs = { song = { { id = "t1", coverArt = "al-t1_x" } } } })
	else
		body = envelope({ status = "failed", error = { message = "unrouted: " .. request.url } })
	end
	cb({ ok = true, status = 200, body = body })
	return true
end

local noctalia = {
	getConfig = function(key)
		return mock.config[key]
	end,
	string = {
		urlEncode = function(s)
			return (tostring(s):gsub("[^%w%-%._~]", function(c)
				return string.format("%%%02X", string.byte(c))
			end))
		end,
		trim = function(s)
			return (tostring(s):gsub("^%s+", ""):gsub("%s+$", ""))
		end,
	},
	json = { decode = function(value) return value end },
	expandPath = function(path)
		return (tostring(path):gsub("^~/", "/home/test/"))
	end,
	log = function(message)
		table.insert(mock.logs, message)
	end,
	nowMs = function()
		mock.now = (mock.now or 0) + 5
		return mock.now
	end,
	notify = function(title, body)
		print("[notify] " .. title .. ": " .. tostring(body))
	end,
	notifyError = function(title, body)
		print("[error] " .. title .. ": " .. tostring(body))
	end,
	mediaPlayer = function()
		return mock.player
	end,
	setUpdateInterval = function(ms)
		mock.interval = ms
	end,
	readFile = function(path)
		if mock.files[path] ~= nil then
			return mock.files[path]
		end
		return nil, "no such file"
	end,
	pluginDataDir = function() return "/data" end,
	fileExists = function(path) return mock.exists[path] == true end,
	mkdirAll = function() return true end,
	writeFile = function(path, content)
		mock.written[path] = content
		return true
	end,
	download = function(url, dest, cb)
		table.insert(mock.downloads, { url = url, dest = dest })
		if mock.deferDownloads then
			-- Held open on purpose: lets a test see how many are in flight.
			table.insert(mock.pendingDownloads, { dest = dest, cb = cb })
			return true
		end
		mock.exists[dest] = true
		cb(true)
		return true
	end,
	runAsync = function(cmd, cb, timeoutMs)
		table.insert(mock.ran, cmd)
		table.insert(mock.timeouts, timeoutMs)
		if cb then
			if mock.commandFails then
				cb({ exitCode = 1, stdout = "", stderr = "pinentry failed\n" })
			else
				cb({ exitCode = 0, stdout = "s3cr3t\n", stderr = "" })
			end
		end
		return true
	end,
	http = mock.http,
}

local function node(kind)
	return function(props, children)
		return { kind = kind, props = props or {}, children = children or {} }
	end
end

local ui = {
	column = node("column"),
	row = node("row"),
	label = node("label"),
	glyph = node("glyph"),
	image = node("image"),
	box = node("box"),
	button = node("button"),
	input = node("input"),
	scroll = node("scroll"),
}

local panel = {
	render = function(tree)
		mock.tree = tree
	end,
	setWantsSecondTicks = function() end,
	close = function()
		mock.closed = true
	end,
}

local launcher = {
	setResults = function(query, results)
		mock.resultQuery = query
		mock.results = results
	end,
}

function mock.completeDownload()
	local job = table.remove(mock.pendingDownloads, 1)
	if job then
		mock.exists[job.dest] = true
		job.cb(true)
	end
end

return {
	noctalia = noctalia,
	ui = ui,
	panel = panel,
	launcher = launcher,
	state = mock,
}
