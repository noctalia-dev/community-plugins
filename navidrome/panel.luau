--!strict
-- Album browser: newest / recently played, or a search across albums and artists.
-- A row plays on click; the mpv transport in the header goes through MPRIS.

local api = require("./lib/api.luau")

type Album = api.Album
type Artist = api.Artist

type Now = {
	title: string,
	sub: string,
	status: string?,
}

-- getAlbumList2 takes these as `type`; random re-rolls on every load, so clicking
-- the tab again is the shuffle button.
local TABS = { "newest", "recent", "random" }
local tab = "newest"
local query = ""
local albums: { Album } = {}
local artists: { Artist } = {}
local status = "Connecting…"
local ready = false
local seq = 0
-- Bumped when a tab switch drops the search: ui.input seeds its text once, so a
-- fresh key is how the field gets emptied along with `query`.
local formGen = 0
local nowText = ""
-- A cover arriving is not a reason to rebuild the tree: Random always shows fresh
-- albums, so every row starts a download and re-rendering per download replaces
-- the tree dozens of times in a row -- a click landing on a replaced node is
-- dropped. Coalesce it into the once-a-second tick instead.
local coversDirty = false

local render: () -> ()

local function subtitle(album: Album): string
	local parts: { string } = {}
	if album.artist and album.artist ~= "" then
		table.insert(parts, album.artist)
	end
	if album.year and album.year ~= 0 then
		table.insert(parts, tostring(album.year))
	end
	return table.concat(parts, " · ")
end

local function albumRow(album: Album)
	local cover = api.cover(album.coverArt, function()
		coversDirty = true
	end)
	local art = ui.box({ width = 44, height = 44, radius = 6, fill = "surface_container/0.6" })
	if cover then
		art = ui.image({ path = cover, width = 44, height = 44, radius = 6, fit = "cover" })
	end
	return ui.row({
		key = "al-" .. album.id,
		gap = 10,
		align = "center",
		padding = 6,
		radius = 8,
		onClick = function()
			api.playAlbum(album.id, function(ok, err)
				if not ok then
					noctalia.notifyError("Navidrome", err)
				end
			end)
		end,
	}, {
		art,
		ui.column({ gap = 2, flexGrow = 1 }, {
			ui.label({ text = album.name, maxLines = 1 }),
			ui.label({ text = subtitle(album), fontSize = 12, color = "on_surface/0.6", maxLines = 1 }),
		}),
		ui.glyph({ name = "player-play", size = 16, color = "primary" }),
	})
end

local function artistRow(artist: Artist)
	return ui.row({
		key = "ar-" .. artist.name,
		gap = 10,
		align = "center",
		padding = 6,
		radius = 8,
		onClick = function()
			api.playArtist(artist.name)
		end,
	}, {
		-- ui.box takes no children, so the round placeholder is a column.
		ui.column({
			width = 44,
			height = 44,
			radius = 22,
			fill = "surface_container/0.6",
			align = "center",
			justify = "center",
		}, {
			ui.glyph({ name = "user", size = 18, color = "on_surface/0.6" }),
		}),
		ui.column({ gap = 2, flexGrow = 1 }, {
			ui.label({ text = artist.name, maxLines = 1 }),
			ui.label({ text = "Artist · top songs", fontSize = 12, color = "on_surface/0.6", maxLines = 1 }),
		}),
		ui.glyph({ name = "player-play", size = 16, color = "primary" }),
	})
end

local function transport(glyph: string, action: string)
	return ui.button({
		glyph = glyph,
		variant = "ghost",
		onClick = function()
			noctalia.runAsync({ "playerctl", "-p", "mpv", action })
		end,
	})
end

-- What the header shows, so update() can tell a real change from a tick.
local function nowSnapshot(): Now
	local player = noctalia.mediaPlayer()
	if player == nil or string.find(string.lower(player.identity or ""), "mpv", 1, true) == nil then
		return { title = "Nothing playing", sub = "Pick an album below" }
	end
	local sub: string? = nil
	if #(player.artists or {}) > 0 then
		sub = table.concat(player.artists, ", ")
	end
	if player.album ~= "" then
		sub = (sub and (sub .. " · ") or "") .. player.album
	end
	return {
		title = if player.title ~= "" then player.title else "mpv",
		sub = sub or "mpv",
		status = player.status,
	}
end

local function header()
	local now = nowSnapshot()
	nowText = now.title .. now.sub .. (now.status or "")
	local buttons: { any } = {}
	if now.status then
		-- No previous button: mpv's playlist-prev just restarts the first track, and
		-- the media widget already has the full transport.
		buttons = {
			transport(if now.status == "Playing" then "player-pause" else "player-play", "play-pause"),
			transport("player-skip-forward", "next"),
		}
	end
	local cells: { any } = {
		ui.glyph({ name = "disc", size = 20, color = "primary" }),
		ui.column({ gap = 2, flexGrow = 1 }, {
			ui.label({ text = now.title, fontWeight = "bold", maxLines = 1 }),
			ui.label({ text = now.sub, fontSize = 12, color = "on_surface/0.6", maxLines = 1 }),
		}),
	}
	for _, button in ipairs(buttons) do
		table.insert(cells, button)
	end
	-- Same affordance the other panels carry; Escape and outside-click still work.
	table.insert(cells, ui.button({
		glyph = "close",
		variant = "ghost",
		tooltip = "Close",
		onClick = function()
			panel.close()
		end,
	}))
	return ui.row({ gap = 8, align = "center", paddingH = 6 }, cells)
end

local function loadList()
	if not ready then
		return
	end
	seq = seq + 1
	local mine = seq
	status = "Loading…"
	albums, artists = {}, {}
	render()
	api.albums(tab, function(list, err)
		if mine ~= seq then
			return
		end
		if err then
			status = err
		else
			albums = list or {}
			status = ""
		end
		render()
	end)
end

local function onSearch(value: string)
	query = noctalia.string.trim(value or "")
	seq = seq + 1
	local mine = seq
	if query == "" then
		loadList()
		return
	end
	status = "Searching…"
	render()
	api.search(query, function(foundArtists, foundAlbums, err)
		if mine ~= seq then
			return
		end
		if err then
			status = err
			artists, albums = {}, {}
		else
			artists = foundArtists or {}
			albums = foundAlbums or {}
			status = if #artists + #albums == 0 then "No matches" else ""
		end
		render()
	end)
end

local function onTab(value: number)
	local kind = TABS[value + 1]
	if kind then
		tab = kind
	end
	query = ""
	formGen = formGen + 1
	loadList()
end

local function tabButtons(): { any }
	local buttons: { any } = {}
	for index, kind in ipairs(TABS) do
		table.insert(buttons, ui.button({
			text = kind:sub(1, 1):upper() .. kind:sub(2),
			variant = "ghost",
			selected = tab == kind,
			onClick = function()
				onTab(index - 1)
			end,
		}))
	end
	return buttons
end

render = function()
	local rows: { any } = {}
	for _, artist in ipairs(artists) do
		table.insert(rows, artistRow(artist))
	end
	for _, album in ipairs(albums) do
		table.insert(rows, albumRow(album))
	end
	if #rows == 0 then
		table.insert(rows, ui.column({ padding = 8 }, {
			ui.label({ text = if status ~= "" then status else "No albums", color = "on_surface/0.6" }),
		}))
	end
	panel.render(ui.column({ gap = 10, padding = 12 }, {
		header(),
		ui.input({
			key = "search-" .. formGen,
			-- Seeds the field with the last search: the input is uncontrolled, so a
			-- reopened panel would otherwise show an empty field while `query` still
			-- filters the list.
			value = query,
			-- Focus on open: typing a search is the first thing anyone does here.
			focus = true,
			placeholder = "Search albums and artists",
			submitOnEnter = true,
			onChange = onSearch,
		}),
		ui.row({ gap = 6 }, tabButtons()),
		ui.scroll({ flexGrow = 1 }, rows),
	}))
end

-- A failed connection is shown where "Connecting…" was and is retried on the
-- next open: a missed pinentry prompt must not wedge the panel until reload.
local function connect()
	api.init(function(err)
		if err then
			status = err
			render()
			return
		end
		ready = true
		if query == "" then
			loadList()
		else
			onSearch(query)
		end
	end)
end

function onOpen()
	panel.setWantsSecondTicks(true)
	render()
	if ready then
		if query == "" then
			loadList()
		else
			onSearch(query)
		end
	else
		connect()
	end
end

-- Follow the player while the panel is open, but only repaint when what the
-- header shows actually changed -- a re-render rebuilds every row.
-- `noctalia msg plugin xsteadfastx/navidrome:albums all tab random` picks a tab and
-- `... all refresh` reloads the current one (entry, target, event, payload). How
-- the panel is driven when there is no pointer to click with.
function onIpc(event: string, payload: string?)
	if event == "refresh" then
		loadList()
		return
	end
	if event ~= "tab" or payload == nil then
		return
	end
	for index, kind in ipairs(TABS) do
		if kind == payload then
			onTab(index - 1)
			return
		end
	end
end

function update()
	if not ready then
		return
	end
	if coversDirty then
		coversDirty = false
		render()
		return
	end
	local now = nowSnapshot()
	if now.title .. now.sub .. (now.status or "") ~= nowText then
		render()
	end
end

connect()
