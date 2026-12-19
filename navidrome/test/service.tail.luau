
-- ---- assertions ------------------------------------------------------------

local function track(id: string, positionMs: number, lengthMs: number)
	mock.player = {
		identity = "mpv",
		url = "https://example.test/rest/stream?u=admin&p=enc:733363723374&v=1.16.1&id=" .. id,
		positionMs = positionMs,
		lengthMs = lengthMs,
		status = "Playing",
	}
end

-- another player is none of our business
mock.player = { identity = "firefox", url = "", positionMs = 0, lengthMs = 0, status = "Playing" }
update()
assert(scrobbles() == 0, "must not scrobble a browser")

-- a new track reports "now playing" once
track("S1", 0, 1000)
update()
assert(scrobbles() == 1, "track start should report now-playing")
assert(lastRequest():find("submission=false", 1, true), "first scrobble must be now-playing")

-- before halfway: nothing
update()
assert(scrobbles() == 1, "a second poll must not report again")

-- past halfway: the play counts, exactly once
track("S1", 600, 1000)
update()
assert(scrobbles() == 2, "past halfway should count the play")
assert(lastRequest():find("submission=true", 1, true), "second scrobble must be a submission")
update()
assert(scrobbles() == 2, "a play must be submitted only once")

-- next track starts its own cycle
track("S2", 0, 1000)
update()
assert(scrobbles() == 3, "a new track reports now-playing again")

-- stop and restart the same track: now-playing is reported again
mock.player = nil
update()
track("S2", 0, 1000)
update()
assert(scrobbles() == 4, "after a stop the same track reports again")

-- unknown length: never submit on a guess
track("S3", 5000, 0)
update()
assert(scrobbles() == 5, "a new track reports now-playing")
update()
assert(scrobbles() == 5, "no length means no submission")

-- the threshold is half the song or four minutes, whichever comes first
track("S4", 0, 20 * 60 * 1000)
update()
assert(scrobbles() == 6, "a new track reports now-playing")
track("S4", 4 * 60 * 1000 - 1000, 20 * 60 * 1000)
update()
assert(scrobbles() == 6, "a 20 minute track must not submit before four minutes")
track("S4", 4 * 60 * 1000, 20 * 60 * 1000)
update()
assert(scrobbles() == 7, "a long track submits at four minutes, not at half")
assert(lastRequest():find("submission=true", 1, true), "the submission must be marked as one")

print("ok: service.luau")
