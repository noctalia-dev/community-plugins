
-- ---- assertions ------------------------------------------------------------

assert(mock.tree, "loading the panel should not end without a render")
assert(find(mock.tree, function(n) return n.props.key == "al-a1" end), "newest album row missing")
assert(find(mock.tree, function(n) return n.props.key == "ar-One" end) == nil, "artist rows belong to search only")

onOpen()
assert(mock.tree, "onOpen did not render")
local row = find(mock.tree, function(n) return n.props.key == "al-a1" end)
assert(row, "onOpen lost the album rows")
row.props.onClick()
assert(mock.ran[#mock.ran - 1][1] == "playerctl", "playback should stop the old player first")
assert(mock.ran[#mock.ran][1] == "mpv", "clicking a row should start mpv")

-- typing in the search box replaces the list with artists and albums
local input = find(mock.tree, function(n) return n.kind == "input" end)
assert(input, "no search input")
input.props.onChange("one")
assert(find(mock.tree, function(n) return n.props.key == "ar-One" end), "artist row missing after search")
assert(find(mock.tree, function(n) return n.props.key == "al-a1" end), "album row missing after search")

-- the field must come back showing the query it is filtered by, otherwise the
-- tabs stay disabled by a search that looks empty
assert(find(mock.tree, function(n) return n.kind == "input" end).props.value == "one", "input not seeded with the query")

-- selecting an artist plays top songs
find(mock.tree, function(n) return n.props.key == "ar-One" end).props.onClick()
assert(mock.requests[#mock.requests]:find("getTopSongs", 1, true), "artist row should use getTopSongs")

-- clearing the query goes back to the newest list
input.props.onChange("")
assert(find(mock.tree, function(n) return n.props.key == "al-a1" end), "clearing the search lost the album list")
assert(find(mock.tree, function(n) return n.props.key == "ar-One" end) == nil, "cleared search kept artist rows")

-- the header carries a close button, like the other plugin panels
local closer = find(mock.tree, function(n) return n.kind == "button" and n.props.glyph == "close" end)
assert(closer, "no close button in the header")
closer.props.onClick()
assert(mock.closed, "close button did not close the panel")

-- the tabs stay clickable during a search and drop it
find(mock.tree, function(n) return n.kind == "button" and n.props.text == "Recent" end).props.onClick()
assert(find(mock.tree, function(n) return n.props.key == "ar-One" end) == nil, "tab switch kept the search results")
assert(mock.requests[#mock.requests]:find("type=recent", 1, true), "tab switch should load recent albums")
assert(find(mock.tree, function(n) return n.kind == "input" end).props.value == "", "tab switch left the search text behind")

-- a random tab, re-rolled on every click
find(mock.tree, function(n) return n.kind == "button" and n.props.text == "Random" end).props.onClick()
assert(mock.requests[#mock.requests]:find("type=random", 1, true), "random tab should ask the server for random albums")
assert(find(mock.tree, function(n) return n.props.key == "al-a1" end), "random tab rendered no albums")

-- a cover that arrives during a render must not rebuild the tree by itself; the
-- next tick picks it up once, and a tick with nothing pending is a no-op
update()
local before = mock.tree
update()
assert(mock.tree == before, "update() re-rendered without a change")

print("ok: panel.luau")
