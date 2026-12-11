-- Run from the plugin directory: lua tests/scrub_test.lua (or luajit).

local SOURCE = "service.luau"

-- Source slices depend on declaration markers; update them when moving functions.
local function loadSlice(endMarker, returns)
    local file = io.open(SOURCE, "r")
    if file == nil then
        error("run this from the plugin directory: " .. SOURCE .. " not found")
    end
    local source = file:read("*a")
    file:close()

    local chunk = source:match("(local SECRET_VALUE.-)\n" .. endMarker)
    if chunk == nil then
        error("could not find " .. returns .. " in " .. SOURCE .. "; update the markers here")
    end

    -- The only host API the sliced code touches.
    local env = {
        string = string,
        ipairs = ipairs,
        pairs = pairs,
        type = type,
        tostring = tostring,
        noctalia = { string = { trim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end } },
    }
    return load(chunk .. "\nreturn " .. returns, SOURCE, "t", env)()
end

-- Load redaction and process-failure helpers without starting the poller.
local safeText, scrub = loadSlice("local function failure", "safeText, scrub")
local classify = loadSlice("local usageInFlight", "processFailure")

-- Each case names the material that must not survive.
local SECRETS = {
    { 'password="synthetic first second"', "first second" },
    { "client_secret='synthetic first second'", "first second" },
    { '{"access_token": "synthetic first second"}', "first second" },
    { 'password="synthetic \\" second"', "second" },
    { 'password="synthetic ' .. string.rep('x', 250), "synthetic" },
    { 'Cookie: session=synthetic-session-value; other=private', "synthetic-session-value" },
    { 'Set-Cookie: session=synthetic-session-value; HttpOnly', "synthetic-session-value" },
    { 'Authorization: Digest username="synthetic-user", response="synthetic-response"', "synthetic-response" },
    { "GET /v1/usage?api_key=sk-ant-abc123456 failed", "abc123456" },
    { "request token=eyJhbGciOiJIUzI1NiJ9.SIGNATURE failed", "SIGNATURE" },
    { "client_secret=hunter2 rejected", "hunter2" },
    { "Authorization: Bearer sk-ant-api03-REALKEY", "REALKEY" },
    { '{"api_key": "sk-ant-api03-REALKEY"}', "REALKEY" },
    { '{"token":"eyJhbGciOiJIUzI1NiJ9.PAYLOAD.SIG"}', "PAYLOAD" },
    { "-H 'X-Api-Key: sk-ant-api03-REALKEY'", "REALKEY" },
    { "curl https://user:hunter2@api.anthropic.com/v1/usage", "hunter2" },
    { "authorization: bearer sk-ant-api03-REALKEY", "REALKEY" },
    -- The numeric exemption that keeps "Tokens: 45000" readable is offered to
    -- `token` alone, and never to a long run of digits.
    { "password: 1234", "1234" },
    -- A padded separator is how the CLI's own config file spells it.
    { 'api_key = "sk-ant-api03-REALKEY"', "REALKEY" },
    { "export ANTHROPIC_API_KEY = sk-ant-api03-REALKEY", "REALKEY" },
    { "secret: 99", "99" },
    { "api_key: 123456789012345", "123456789012345" },
    { "OPENAI_API_KEY sk-proj-REALKEYVALUE not accepted", "REALKEY" },
    { "password=hunter2", "hunter2" },
    -- TOML and shell diagnostics may quote assignments with single quotes.
    { "api_key='single-quoted-api-value'", "single-quoted-api-value" },
    { "password='single-quoted-password'", "single-quoted-password" },
    -- Authorization schemes do not necessarily use a field containing key/token.
    { "Authorization: Basic dXNlcjpwYXNz", "dXNlcjpwYXNz" },
    -- Numeric token counters may stay visible; access_token must always be redacted.
    { "access_token: 123456789", "123456789" },
    { "refresh_token: 987654", "987654" },
    -- A label ending in `token` is no licence on its own: this value is long and
    -- hexadecimal, which no quota reading ever is.
    { "api_token: 9f8e7d6c5b4a3f2e1d0c", "9f8e7d6c5b4a3f2e1d0c" },
    -- Credential words override the token-counter exemption.
    { "api_key_tokens: 42", "42" },
    { "secret_tokens: 500", "500" },
    { "password_tokens: 500", "500" },
    -- The cap runs before the patterns, so a secret in a runaway line has to
    -- survive the truncation.
    { "api_key=sk-ant-REALKEY123 " .. string.rep("noise ", 60), "REALKEY123" },
}

-- Redaction must preserve quota readings.
local BENIGN = {
    "Claude Pro",
    "Session (5h)",
    "Weekly (7d)",
    "69% of the window elapsed",
    "Resets in 4h 01m at 12:40",
    "62% of monthly limit consumed",
    "10pts under",
    "https://github.com/akitaonrails/ai-usagebar",
    "ai-usagebar exited with code 2",
    "2026-08-20T11:29:59.872624Z",
    "Desk-top mode",
    "ChatGPT Free",
    -- The colon form of the redaction is also how the CLI labels a reading.
    "Tokens: 45000 / 100000",
    "tokens_used: 1500",
    "Session tokens: 98%",
    "Prompt tokens: 1,024",
    -- The CLI names its counters after what it counted, so the exemption has to
    -- reach past the three labels it was first written for.
    "input_tokens: 45000",
    "output_tokens: 900",
    "total_tokens: 45900",
    "cache_read_tokens: 12000",
}

local failures = 0

local function fail(message)
    failures = failures + 1
    io.write("FAIL  ", message, "\n")
end

local structured = scrub({ nested = {
    access_token = "synthetic-structured-secret",
    API_KEY = "synthetic-api-key",
    password = { value = "synthetic-nested-password" },
    Authorization = "Digest synthetic-auth",
    cookie = "session=synthetic-cookie",
    input_tokens = 45000,
    tokens_used = "1500",
    api_key_tokens = 42,
} })
for _, name in ipairs({ "access_token", "API_KEY", "password", "Authorization", "cookie", "api_key_tokens" }) do
    if structured.nested[name] ~= "<redacted>" then fail("sensitive field not redacted: " .. name) end
end
if structured.nested.input_tokens ~= 45000 or structured.nested.tokens_used ~= "1500" then
    fail("structured token counts must retain their values and types")
end

-- The CLI uses `ok` for healthy entries and `error` for failures.
local healthy = classify({ exitCode = 0, stdout = "not json", stderr = "" })
if healthy.code ~= "no_data" then
    fail("malformed successful output should be no_data")
end
local missing = classify({ exitCode = 127, stderr = "comando não encontrado" })
if missing.code ~= "not_installed" then
    fail("exit code 127 should mean not_installed regardless of shell language")
end

for _, case in ipairs(SECRETS) do
    local input, material = case[1], case[2]
    local output = safeText(input)
    if output:find(material, 1, true) then
        fail(material .. " survived: " .. output)
    end
end

for _, input in ipairs(BENIGN) do
    local output = safeText(input)
    if output ~= input then
        fail("mangled a normal reading: " .. input .. " -> " .. output)
    end
end

-- A runaway line would push a bar capsule off the screen.
local long = safeText(string.rep("x", 500))
if #long > 210 then
    fail("long text was not capped: " .. #long .. " characters")
end

-- Count gsub input bytes: Lua instruction hooks miss work inside the C pattern matcher.
local function sampleReport()
    local entries = {}
    for _, vendor in ipairs({ "anthropic", "openai", "zai", "openrouter" }) do
        local metrics = {}
        for index = 1, 6 do
            metrics[index] = {
                label = "Session (5h)",
                value = "62% of monthly limit consumed",
                detail = "Resets in 4h 01m at 12:40",
                reset_at = "2026-08-20T11:29:59.872624Z",
                severity = "normal",
                percent = 62,
            }
        end
        entries[#entries + 1] = {
            id = vendor,
            name = vendor,
            display_name = "Claude Pro",
            plan = "Claude Pro",
            status = "ok",
            stale = false,
            fetched_at = "2026-08-20T11:29:59.872624Z",
            metrics = metrics,
            sections = { { type = "session" }, { type = "weekly" } },
            error = "credentials error: " .. vendor .. ": no API key. Either set an API key in a"
                .. " valid environment variable or set `api_key` under [" .. vendor .. "] in the"
                .. " config file. " .. string.rep("Retry later. ", 40),
        }
    end
    return { entries = entries }
end

local calls, bytes = 0, 0
local realGsub = string.gsub
string.gsub = function(subject, ...)
    calls = calls + 1
    bytes = bytes + #subject
    return realGsub(subject, ...)
end
scrub(sampleReport())
string.gsub = realGsub

-- Repeated labels and reset details should only be scrubbed once per report.
-- Value reuse and text fast paths keep this fixture below 8 KB of pattern input.
local MAX_BYTES = 8000
if bytes > MAX_BYTES then
    fail("the redaction patterns were handed " .. bytes .. " bytes of a four-vendor report"
        .. " in " .. calls .. " gsub calls, past the " .. MAX_BYTES .. " bytes this callback"
        .. " budgets for")
end

if failures > 0 then
    io.write(failures, " failure(s)\n")
    os.exit(1)
end

-- Capping display text must not split a multibyte character.
local cappedUnicode=safeText(string.rep('á',110))
assert(cappedUnicode==string.rep('á',100)..'...', 'two-byte text remains intact at the cap')
local cappedFourBytes=safeText('a'..string.rep('🦈',60))
assert(cappedFourBytes=='a'..string.rep('🦈',49)..'...', 'four-byte text is capped before the next codepoint')

-- Key classification is reusable, while the token-count exemption is per value.
do
    for _, value in ipairs({42, "synthetic-token", 900, "1234567890"}) do
        local actual = scrub({input_tokens=value, api_key_tokens=value, password_tokens=value})
        local numericReading = type(value) == "number"
        assert(actual.input_tokens == (numericReading and value or "<redacted>"),
            "a cached token key must not retain a previous value's exemption")
        assert(actual.api_key_tokens == "<redacted>" and actual.password_tokens == "<redacted>",
            "credential keywords must override the token-count exemption")
    end
    local lowerCalls = 0
    local originalLower = string.lower
    string.lower = function(value)
        lowerCalls = lowerCalls + 1
        return originalLower(value)
    end
    scrub({budget_probe=42})
    local cold = lowerCalls
    scrub({budget_probe=42})
    assert(cold > 0 and lowerCalls == cold, "repeated keys must reuse their classification")
    for index = 1, 300 do scrub({["budget_probe_" .. index]=42}) end
    local before = lowerCalls
    scrub({budget_probe=42})
    assert(lowerCalls > before, "the bounded key cache must discard old classifications")
    string.lower = originalLower
end

io.write("ok: ", #SECRETS, " secrets redacted, ", #BENIGN, " readings untouched, length capped, ",
    calls, " gsub calls over ", bytes, " bytes per report\n")
