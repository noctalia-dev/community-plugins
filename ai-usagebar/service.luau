--!nonstrict

local USAGE_COMMAND = "ai-usagebar usage --json"
local shared = require("./shared.luau")
local prioritiesUnsupported = false

local function refreshIntervalMs()
    local minutes = tonumber(noctalia.getConfig("refresh_minutes")) or 5
    if minutes ~= minutes or minutes == math.huge or minutes == -math.huge then minutes = 5 end
    minutes = math.max(1, math.min(120, minutes))
    return math.floor(minutes * 60 * 1000)
end

local SECRET_VALUE = "[^%s\"',}]+"
local SECRET_PATTERNS = {}
local function caseInsensitivePattern(word)
    return (word:gsub("%a", function(c) return "[" .. c:upper() .. c .. "]" end))
end
for _, word in ipairs({ "key", "token", "secret", "password" }) do
    local name = "[%w_%-]*" .. caseInsensitivePattern(word) .. "[%w_%-]*"
    SECRET_PATTERNS[#SECRET_PATTERNS + 1] = {
        word = word,
        -- Only token counters may retain numeric values; other credential words override this exemption.
        keepsReadings = word == "token",
        quoted = "(" .. name .. "[\"']?%s*[:=]%s*)[\"'].*",
        assign = "(" .. name .. "%s*=%s*[\"']?)" .. SECRET_VALUE,
        colon = "(" .. name .. "[\"']?%s*:%s*[\"']?)(" .. SECRET_VALUE .. ")",
    }
end
local HEADER_PATTERNS = {}
for _, word in ipairs({ "authorization", "cookie" }) do
    HEADER_PATTERNS[word] = "(" .. caseInsensitivePattern(word) .. "[\"']?%s*[:=]%s*).*"
end

-- Allow short numeric token counts, but redact access_token and other credentials.
local function isTokenCounter(prefix, value)
    local label = prefix:lower():match("([%w_%-]+)[\"']?%s*:%s*[\"']?$")
    local metric = label ~= nil and (label == "token" or label:find("tokens", 1, true) ~= nil)
    return metric and #value <= 9 and value:match("^%d[%d%.,]*%%?$") ~= nil
end

local function redactColonCredential(prefix, value)
    if isTokenCounter(prefix, value) then return prefix .. value end
    return prefix .. "<redacted>"
end
-- Require a token-length suffix so a bare "sk-" in prose stays readable.
local KEY_TAIL = string.rep("[%w_%-]", 9)

local function safeText(value)
    local text = noctalia.string.trim(tostring(value or ""))
    if text:find("  ", 1, true) or text:find("[%c]") then
        text = text:gsub("%s+", " ")
    end

    -- Cap text before expensive patterns, keeping the UTF-8 boundary intact.
    if #text > 200 then
        local boundary = 200
        while boundary > 0 and text:byte(boundary + 1) >= 128 and text:byte(boundary + 1) < 192 do
            boundary = boundary - 1
        end
        text = string.sub(text, 1, boundary) .. "..."
    end

    local hasColon = text:find(":", 1, true) ~= nil
    local hasEquals = text:find("=", 1, true) ~= nil
    local hasSep = hasColon or hasEquals
    local hasSk = text:find("sk-", 1, true) ~= nil
    local hasBearer = text:find("[Bb][Ee][Aa][Rr][Ee][Rr]") ~= nil
    if not hasSep and not hasSk and not hasBearer then return text end

    -- Separators also occur in URLs and times; check each credential keyword.
    local lower = text:lower()

    if hasSep then
        local hasQuote = text:find('"', 1, true) ~= nil or text:find("'", 1, true) ~= nil
        for _, secret in ipairs(SECRET_PATTERNS) do
            if lower:find(secret.word, 1, true) then
                -- Discard the rest of a quoted diagnostic, including truncated or escaped values.
                if hasQuote then
                    text = text:gsub(secret.quoted, "%1<redacted>")
                end
                if hasEquals then
                    text = text:gsub(secret.assign, "%1<redacted>")
                end
                if hasColon then
                    text = text:gsub(secret.colon, secret.keepsReadings and redactColonCredential or "%1<redacted>")
                end
            end
        end

        for word, pattern in pairs(HEADER_PATTERNS) do
            if lower:find(word, 1, true) then text = text:gsub(pattern, "%1<redacted>") end
        end

        if hasColon and lower:find("://", 1, true) then
            text = text:gsub("(://)[^%s/@]+:[^%s/@]+(@)", "%1<redacted>%2")
        end
    end

    if hasBearer then
        text = text:gsub("([Bb][Ee][Aa][Rr][Ee][Rr]%s+)" .. SECRET_VALUE, "%1<redacted>")
    end

    -- A word boundary prevents matching "sk-" inside ordinary words.
    if hasSk then
        text = text:gsub("%f[%w](sk%-)" .. KEY_TAIL .. "[%w_%-]*", "%1<redacted>")
    end

    return text
end

local KEY_CLASS_LIMIT = 256
local keyClassCache = {}
local keyClassCount = 0

local function classifyKey(key)
    local cached = keyClassCache[key]
    if cached ~= nil then return cached end
    local lower = key:lower()
    local kind = "safe"
    if lower:find("authorization", 1, true) ~= nil or lower:find("cookie", 1, true) ~= nil then
        kind = "redact"
    else
        for _, secret in ipairs(SECRET_PATTERNS) do
            if lower:find(secret.word, 1, true) then
                if secret.keepsReadings then
                    kind = "token"
                else
                    kind = "redact"
                    break
                end
            end
        end
    end
    if keyClassCount >= KEY_CLASS_LIMIT then
        keyClassCache = {}
        keyClassCount = 0
    end
    keyClassCache[key] = kind
    keyClassCount = keyClassCount + 1
    return kind
end

-- Labels and plan names can contain credentials too.
local function scrub(value, cache)
    cache = cache or {}
    if type(value) == "string" then
        if cache[value] == nil then cache[value] = safeText(value) end
        return cache[value]
    end
    if type(value) ~= "table" then return value end
    for key, inner in pairs(value) do
        local sensitive = false
        if type(key) == "string" then
            local kind = classifyKey(key)
            if kind == "redact" then
                sensitive = true
            elseif kind == "token" then
                sensitive = not isTokenCounter(key .. ":", tostring(inner))
            end
        end
        if sensitive then value[key] = "<redacted>" else value[key] = scrub(inner, cache) end
    end
    return value
end

local function failure(code, detail)
    return { code = code, detail = safeText(detail) }
end

local function processFailure(result)
    if result == nil then return failure("spawn_failed") end
    if result.timedOut then return failure("timed_out") end

    local stderr = tostring(result.stderr or "")
    if result.exitCode == 127 then
        return failure("not_installed", stderr)
    end
    if result.exitCode ~= 0 then
        return failure("failed", stderr:find("%S") and stderr
            or ("ai-usagebar exited with code " .. tostring(result.exitCode)))
    end
    return failure("no_data", stderr)
end

-- The root counts as one node and depth 1; byte limits apply before decoding.
local MAX_JSON_BYTES = 1024 * 1024
local MAX_DOCUMENT_DEPTH = 32
local MAX_DOCUMENT_NODES = 20000
local MAX_REPORT_ACCOUNTS = 128

local function remainingDocumentBudget(value, depth, remaining)
    if depth > MAX_DOCUMENT_DEPTH or remaining < 1 then return nil end
    remaining = remaining - 1
    if type(value) == "table" then
        for _, inner in pairs(value) do
            remaining = remainingDocumentBudget(inner, depth + 1, remaining)
            if remaining == nil then return nil end
        end
    end
    return remaining
end

local function decodeDocument(stdout)
    if #stdout > MAX_JSON_BYTES then return nil, true end
    local ok, decoded = pcall(noctalia.json.decode, stdout)
    if not ok or decoded == nil then return nil, false end
    if remainingDocumentBudget(decoded, 1, MAX_DOCUMENT_NODES) == nil then return nil, true end
    return decoded, false
end

local catalogInFlight = false
local lastCatalogStartMs = nil

local function catalogPublicFields(document)
    if type(document) ~= "table" or type(document.vendors) ~= "table" then return nil end
    local vendors, count = {}, 0
    for key, vendor in pairs(document.vendors) do
        if type(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > #document.vendors
            or type(vendor) ~= "table" then return nil end
        count = count + 1
    end
    if count ~= #document.vendors then return nil end
    for _, vendor in ipairs(document.vendors) do
        if type(vendor.id) ~= "string" or #vendor.id > 80
            or not vendor.id:match("^[a-z0-9][a-z0-9_%-]*$")
            or type(vendor.name) ~= "string"
            or type(vendor.enabled) ~= "boolean"
            or type(vendor.configured) ~= "boolean"
            or type(vendor.needs_credential) ~= "boolean" then return nil end
        vendors[#vendors + 1] = {
            id = vendor.id,
            name = safeText(vendor.name),
            enabled = vendor.enabled,
            configured = vendor.configured,
            needs_credential = vendor.needs_credential,
        }
    end
    return { vendors = vendors }
end

local function loadCatalog()
    local now = noctalia.nowMs()
    if catalogInFlight or (lastCatalogStartMs ~= nil and now - lastCatalogStartMs < 2000) then return end
    catalogInFlight = true
    lastCatalogStartMs = now
    noctalia.state.set("catalog_loading", true)
    local started = noctalia.runAsync("ai-usagebar vendors --json", function(result)
        local decoded
        if result ~= nil and not result.timedOut and result.exitCode == 0 then
            decoded = decodeDocument(result.stdout or "")
        end
        local catalog = catalogPublicFields(decoded)
        if catalog ~= nil then noctalia.state.set("catalog", catalog) end
        noctalia.state.set("catalog_error", catalog == nil)
        catalogInFlight = false
        noctalia.state.set("catalog_loading", false)
    end, 5000)
    if not started then
        catalogInFlight = false
        noctalia.state.set("catalog_error", true)
        noctalia.state.set("catalog_loading", false)
    end
end

local usageInFlight = false
local refreshPending = false

local MIN_GAP_MS = 2000
local lastUsageStartMs = 0

local function queueRefresh()
    refreshPending = true
    noctalia.state.set("refresh_queued", true)
    noctalia.setUpdateInterval(250)
end

local function retainAntigravityReading(report)
    local previous = nil
    for index, entry in ipairs(report.entries) do
        if type(entry) == "table" and shared.baseProvider(entry.id) == "antigravity"
            and shared.warning(entry):lower():find("no local server found", 1, true) then
            if previous == nil then previous = noctalia.state.get("report") end
            if type(previous) ~= "table" or type(previous.entries) ~= "table" then return end
            for _, old in ipairs(previous.entries) do
                if type(old) == "table" and old.id == entry.id
                    and not shared.unavailable(old) and type(old.metrics) == "table"
                    and #old.metrics > 0 then
                    local cached = {}
                    for key, value in pairs(old) do cached[key] = value end
                    cached.stale = true
                    report.entries[index] = cached
                    break
                end
            end
        end
    end
end

local function refresh()
    if usageInFlight then
        queueRefresh()
        return
    end
    local now = noctalia.nowMs()
    if MIN_GAP_MS - (now - lastUsageStartMs) > 0 then
        queueRefresh()
        return
    end
    lastUsageStartMs = now
    refreshPending = false
    noctalia.setUpdateInterval(refreshIntervalMs())
    usageInFlight = true
    noctalia.state.set("refresh_queued", false)
    noctalia.state.set("polling", true)

    local priorities = noctalia.getConfig("show_priorities") == true and not prioritiesUnsupported
    local command = priorities and (USAGE_COMMAND .. " --priorities") or USAGE_COMMAND
    local started = noctalia.runAsync(command, function(result)
        usageInFlight = false
        noctalia.state.set("polling", false)

        local stderr = priorities and tostring(result and result.stderr or ""):lower() or ""
        if priorities and result ~= nil and not result.timedOut and result.exitCode ~= 0
            and stderr:find("--priorities", 1, true)
            and (stderr:find("unexpected argument", 1, true)
                or stderr:find("unrecognized option", 1, true) or stderr:find("unknown option", 1, true)) then
            prioritiesUnsupported = true
            noctalia.state.set("priorities_supported", false)
            queueRefresh()
            return
        end

        local decoded, tooLarge
        if result ~= nil and not result.timedOut then
            decoded, tooLarge = decodeDocument(result.stdout or "")
        end
        if type(decoded) == "table" and type(decoded.entries) == "table"
            and #decoded.entries > MAX_REPORT_ACCOUNTS then decoded, tooLarge = nil, true end
        if type(decoded) == "table" and type(decoded.entries) == "table" then
            -- Nonzero exit codes can still carry valid per-provider failures.
            local safeReport = scrub(decoded)
            retainAntigravityReading(safeReport)
            noctalia.state.set("report", safeReport)
            noctalia.state.set("error", failure(""))
        else
            noctalia.state.set("error", tooLarge and failure("too_large") or processFailure(result))
        end

        if refreshPending then refresh() end
    end, 60000)

    -- A refused spawn never invokes its callback; release the in-flight state here.
    if not started then
        usageInFlight = false
        refreshPending = false
        noctalia.state.set("refresh_queued", false)
        noctalia.state.set("polling", false)
        noctalia.state.set("error", failure("spawn_failed"))
    end
end

noctalia.state.watch("command", function(value)
    if type(value) ~= "table" then return end
    if value.action == "refresh" then refresh()
    elseif value.action == "catalog" then loadCatalog()
    elseif value.action == "diagnostics" then loadCatalog(); refresh() end
end)

function update()
    if usageInFlight then return end
    refresh()
end

function onConfigChanged()
    prioritiesUnsupported = false
    noctalia.state.set("priorities_supported", nil)
    noctalia.setUpdateInterval(refreshIntervalMs())
    refresh()
end

function onIpc(event, payload)
    if event == "refresh" then refresh() end
    if event == "catalog" then loadCatalog() end
    if event == "select" and type(payload) == "string" and payload ~= "" then
        noctalia.state.set("selected", payload)
    end
end

noctalia.setUpdateInterval(refreshIntervalMs())
refresh()
