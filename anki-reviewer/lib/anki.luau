--!nonstrict
-- Shared AnkiConnect client + template rendering.
-- Used by service.luau; widget/panel never talk to Anki directly.

local M = {}

local function trim(s)
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end
M.trim = trim

local function baseUrl()
	local url = noctalia.getConfig("ankiconnect_url")
	if not url or trim(url) == "" then
		url = "http://127.0.0.1:8765"
	end
	return (trim(url):gsub("/+$", ""))
end

-- Calls an AnkiConnect action. cb(result, err) fires exactly once.
-- err is a string; result is nil on error. Note that a successful call
-- can also return nil (e.g. guiCurrentCard with nothing open), so callers
-- must check err first, not result.
function M.request(action, params, cb)
	local payload = {
		action = action,
		version = 6,
		params = params or {},
	}
	local key = noctalia.getConfig("ankiconnect_key")
	if key and trim(key) ~= "" then
		payload.key = trim(key)
	end

	local done = false
	local function finish(result, err)
		if done then
			return
		end
		done = true
		cb(result, err)
	end

	local accepted = noctalia.http({
		url = baseUrl(),
		method = "POST",
		headers = { "Content-Type: application/json" },
		body = noctalia.json.encode(payload),
	}, function(response)
		if not response.ok then
			finish(nil, "AnkiConnect unreachable (HTTP " .. tostring(response.status) .. "). Is Anki running?")
			return
		end
		local data, decodeErr = noctalia.json.decode(response.body)
		if not data then
			finish(nil, decodeErr or "Bad JSON from AnkiConnect")
			return
		end
		if data.error then
			finish(nil, tostring(data.error))
			return
		end
		finish(data.result, nil)
	end)
	if not accepted then
		finish(nil, "Request to AnkiConnect was not accepted")
	end
end

-- Field values are HTML and sometimes markdown. Reduce to plain text only:
-- drop furigana readings (<rt>), line breaks become spaces, tags stripped,
-- the handful of entities Anki actually emits decoded.
function M.stripHtml(text)
	if not text then
		return ""
	end
	local s = tostring(text)
	s = s:gsub("<rt[^>]*>.-</rt>", "")
	s = s:gsub("<rp[^>]*>.-</rp>", "")
	s = s:gsub("<br%s*/?>", " ")
	s = s:gsub("</div>", " ")
	s = s:gsub("</p>", " ")
	s = s:gsub("<[^>]*>", "")
	s = s:gsub("&nbsp;", " ")
	s = s:gsub("&lt;", "<")
	s = s:gsub("&gt;", ">")
	s = s:gsub("&quot;", '"')
	s = s:gsub("&#39;", "'")
	s = s:gsub("&apos;", "'")
	s = s:gsub("&amp;", "&")
	-- Anki/media markup that is not text.
	s = s:gsub("%[sound:[^%]]*%]", "")
	s = s:gsub("{{c%d+::(.-)::.-}}", "%1")
	s = s:gsub("{{c%d+::(.-)}}", "%1")
	s = s:gsub("\\%(", ""):gsub("\\%)", ""):gsub("\\%[", ""):gsub("\\%]", "")
	-- Markdown: images dropped, links keep their text, emphasis/code/
	-- heading/quote/list markers removed, words kept.
	s = s:gsub("!%[[^%]]*%]%([^%)]*%)", "")
	s = s:gsub("%[([^%]]+)%]%([^%)]*%)", "%1")
	s = s:gsub("%*%*([^*]+)%*%*", "%1")
	s = s:gsub("__([^_]+)__", "%1")
	s = s:gsub("%*([^*]+)%*", "%1")
	s = s:gsub("~~([^~]+)~~", "%1")
	s = s:gsub("`([^`]+)`", "%1")
	s = s:gsub("^#+%s*", ""):gsub("%s#+%s+", " ")
	s = s:gsub("^>%s*", "")
	s = s:gsub("%s+", " ")
	return trim(s)
end

-- Renders a template like "<DeckName>: <Kanji><Expression>" against a
-- cardsInfo record. <DeckName>/<Deck> is the deck; any other <Token> is a
-- note field, matched case-sensitively. A field the note type does not
-- have (or an empty one) renders as nothing, so adjacent tokens act as
-- "whichever of these exists".
function M.render(template, card)
	if not template or template == "" or not card then
		return ""
	end
	local out = template:gsub("<([^<>]+)>", function(token)
		token = trim(token)
		if token == "DeckName" or token == "Deck" then
			return card.deckName or ""
		end
		local field = card.fields and card.fields[token]
		if field and field.value then
			return M.stripHtml(field.value)
		end
		return ""
	end)
	-- Tidy separators left dangling by empty tokens, e.g. "Deck: " or " : x".
	out = out:gsub("%s+", " ")
	out = trim(out)
	out = out:gsub("[:%-–—/]+$", "")
	out = trim(out)
	return out
end

-- Anki search syntax for one deck (includes subdecks).
function M.deckQuery(deckName)
	local escaped = deckName:gsub("\\", "\\\\"):gsub('"', '\\"')
	return 'deck:"' .. escaped .. '"'
end

return M
