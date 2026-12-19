
-- ---- assertions ------------------------------------------------------------

-- an empty query lists the newest albums instead of calling search
onQuery("")
assert(mock.resultQuery == "", "results must echo the query they answer")
assert(has({ "Solo" }), "newest albums missing for an empty query")
assert(mock.requests[1]:find("getAlbumList2", 1, true), "empty query should not run a search")

-- a query returns albums and artists together
onQuery("one")
assert(has({ "Solo", "One" }), "search should return albums and artists")
assert(mock.requests[#mock.requests]:find("search3", 1, true), "typed query should use search3")

-- selecting results
local function idOf(title)
	for _, result in ipairs(mock.results) do
		if result.title == title then
			return result.id
		end
	end
end
onActivate(idOf("Solo"))
assert(mock.ran[#mock.ran][1] == "mpv", "selecting an album should start mpv")
onActivate(idOf("One"))
assert(mock.requests[#mock.requests]:find("getTopSongs", 1, true), "selecting an artist should play top songs")

print("ok: launcher.luau")
