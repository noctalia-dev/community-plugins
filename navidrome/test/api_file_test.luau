--!nonstrict
-- The password coming from a file rather than a command: nothing may be spawned,
-- so no pinentry window can appear over the shell.
local host = require("./lib/mock")
local api = require("./lib/api")

local mock = host.state

-- Nothing configured is an instruction, not a request to "//rest".
mock.config.server = ""
local unset
api.init(function(err) unset = err end)
assert(unset ~= nil, "an unset server must report what is missing")
assert(#mock.requests == 0, "an unset server must not send a request: " .. tostring(mock.requests[1]))

mock.config.server = "https://example.test/"
mock.config.password_file = "/run/secrets/navidrome-password"
mock.config.password_command = ""

-- An unusable file is an error the caller can show, not a panel stuck forever.
local failed
api.init(function(err) failed = err end)
assert(failed ~= nil, "an unusable password file must report an error, not stay queued")

-- "~" is expanded: settings hold what a user types.
mock.config.password_file = "~/.config/navidrome/password"
mock.files["/home/test/.config/navidrome/password"] = "s3cr3t\n"
local ready = false
api.init(function() ready = true end)
assert(ready, "a password file must resolve synchronously")

api.albums("newest", function(albums)
	assert(#albums == 1, "albums call failed")
end)
assert(#mock.ran == 0, "reading the password must not spawn a process, got " .. tostring(#mock.ran))
assert(mock.requests[1]:find("p=enc:733363723374", 1, true), "file password not used: " .. mock.requests[1])

print("ok: api.luau (password file)")
