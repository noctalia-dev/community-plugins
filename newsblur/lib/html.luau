--!nonstrict
-- lib/html.luau
-- Small, defensive HTML -> Markdown converter for story_content. Raw HTML is
-- never handed to ui.markdown: scripts, styles, frames, forms and event
-- handlers are removed, links keep only http(s), images become alt text.
local M = {}

local MAX_INPUT = 512 * 1024
local MAX_OUTPUT = 256 * 1024

local ENTITIES = {
	amp = "&",
	lt = "<",
	gt = ">",
	quot = '"',
	apos = "'",
	nbsp = " ",
	ndash = "-",
	mdash = "-",
	hellip = "...",
	lsquo = "'",
	rsquo = "'",
	ldquo = '"',
	rdquo = '"',
	laquo = '"',
	raquo = '"',
	bull = "*",
	middot = "*",
	copy = "(c)",
	reg = "(r)",
	trade = "(tm)",
	deg = " deg",
	euro = "EUR",
	pound = "GBP",
	yen = "JPY",
	times = "x",
	divide = "/",
}

local function decodeEntities(text)
	if type(text) ~= "string" or text == "" then
		return text
	end
	text = text:gsub("&#[xX](%x+);", function(hex)
		local code = tonumber(hex, 16)
		if code == nil or code < 9 or code > 0x10FFFF or (code >= 0xD800 and code <= 0xDFFF) then
			return ""
		end
		return utf8.char(code)
	end)
	text = text:gsub("&#(%d+);", function(dec)
		local code = tonumber(dec)
		if code == nil or code < 9 or code > 0x10FFFF or (code >= 0xD800 and code <= 0xDFFF) then
			return ""
		end
		return utf8.char(code)
	end)
	text = text:gsub("&([%a][%w]-);", function(name)
		local found = ENTITIES[name:lower()]
		if found ~= nil then
			return found
		end
		return "&" .. name .. ";"
	end)
	return text
end

local function stripTags(text)
	text = text:gsub("<[^>]->", "")
	return text
end

local function resolveUrl(raw, base)
	local url = raw
	if type(url) ~= "string" then
		return nil
	end
	url = noctalia.string.trim(url)
	if url == "" then
		return nil
	end
	if url:match("^[Hh][Tt][Tt][Pp][Ss]?://") then
		return url
	end
	if url:match("^//") then
		return "https:" .. url
	end
	if url:match("^[%a][%w+.-]*:") then
		return nil
	end
	if type(base) ~= "string" or base == "" then
		return nil
	end
	local origin = base:match("^(https?://[^/]+)")
	if origin == nil then
		return nil
	end
	if url:match("^/") then
		return origin .. url
	end
	local prefix = base:match("^(.*/)") or (origin .. "/")
	return prefix .. url
end

local function escapeLinkText(text)
	return (text:gsub("%[", "\\["):gsub("%]", "\\]"))
end

local function escapeMarkdownBracketsOutsideTags(html)
	return (html:gsub("([^<>]+)", function(text)
		return (text:gsub("%[", "\\["):gsub("%]", "\\]"))
	end))
end

local function inline(html, base)
	html = html:gsub("<([^>]*)>", function(tag)
		return "<" .. tag .. ">"
	end)

	-- Links: keep http(s); everything else collapses to its text.
	html = html:gsub("<a%s+([^>]*)>(.-)</a>", function(attrs, inner)
		local href = attrs:match("[Hh][Rr][Ee][Ff]%s*=%s*\"([^\"]*)\"")
			or attrs:match("[Hh][Rr][Ee][Ff]%s*=%s*'([^']*)'")
			or attrs:match("[Hh][Rr][Ee][Ff]%s*=%s*([^%s>]+)")
		local text = stripTags(inner)
		if href ~= nil then
			local url = resolveUrl(href, base)
			if url ~= nil then
				return "[" .. escapeLinkText(text) .. "](" .. url .. ")"
			end
		end
		return text
	end)

	-- Images never load; the alt text is a bracketed note.
	html = html:gsub("<img%s+([^>]*)>", function(attrs)
		local alt = attrs:match("[Aa][Ll][Tt]%s*=%s*\"([^\"]*)\"")
			or attrs:match("[Aa][Ll][Tt]%s*=%s*'([^']*)'")
			or attrs:match("[Aa][Ll][Tt]%s*=%s*([^%s>]+)")
		if alt ~= nil and alt ~= "" then
			return "[" .. escapeLinkText(decodeEntities(alt)) .. "]"
		end
		return ""
	end)

	html = html:gsub("<[Ss][Tt][Rr][Oo][Nn][Gg][^>]*>(.-)</[Ss][Tt][Rr][Oo][Nn][Gg]>", "**%1**")
	html = html:gsub("<[Bb][^>]*>(.-)</[Bb]>", "**%1**")
	html = html:gsub("<[Ee][Mm][^>]*>(.-)</[Ee][Mm]>", "*%1*")
	html = html:gsub("<[Ii][^>]*>(.-)</[Ii]>", "*%1*")
	html = html:gsub("<[Dd][Ee][Ll][^>]*>(.-)</[Dd][Ee][Ll]>", "~~%1~~")
	html = html:gsub("<[Cc][Oo][Dd][Ee][^>]*>(.-)</[Cc][Oo][Dd][Ee]>", "`%1`")

	html = stripTags(html)
	html = decodeEntities(html)
	return html
end

local function collapse(text)
	text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
	text = text:gsub("[\t ]+", " ")
	text = text:gsub(" *\n *", "\n")
	text = text:gsub("\n\n\n+", "\n\n")
	return noctalia.string.trim(text)
end

-- HTML -> Markdown. `base` resolves relative links (story_permalink/feed_link).
function M.toMarkdown(html, base)
	if type(html) ~= "string" or html == "" then
		return ""
	end
	if #html > MAX_INPUT then
		html = html:sub(1, MAX_INPUT)
	end
	-- A single input is guaranteed lowercase tag names, so the patterns below
	-- stay readable. Attribute values are untouched.
	html = html:gsub("<(%/?)([%a][%w:-]*)([^>]*)>", function(close, name, attrs)
		return "<" .. close .. name:lower() .. attrs .. ">"
	end)

	html = html:gsub("<!%-%-.-%-%->", "")
	html = html:gsub("<script[^>]*>.-</script>", "")
	html = html:gsub("<style[^>]*>.-</style>", "")
	html = html:gsub("<noscript[^>]*>.-</noscript>", "")
	html = html:gsub("<iframe[^>]*>.-</iframe>", "")
	html = html:gsub("<iframe[^>]*/?>", "")
	html = html:gsub("<object[^>]*>.-</object>", "")
	html = html:gsub("<embed[^>]*/?>", "")
	html = html:gsub("<svg[^>]*>.-</svg>", "")
	html = html:gsub("<form[^>]*>.-</form>", "")
	html = html:gsub("<head[^>]*>.-</head>", "")

	local plainFallback = escapeLinkText(collapse(decodeEntities(stripTags(html))))

	local preBlocks = {}
	html = html:gsub("<pre[^>]*>(.-)</pre>", function(inner)
		local text = decodeEntities(stripTags(inner))
		text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
		text = text:gsub("^\n+", ""):gsub("\n+$", "")
		preBlocks[#preBlocks + 1] = text
		return "\n\n\0PRE" .. tostring(#preBlocks) .. "\0\n\n"
	end)

	-- Ordered lists get numbers; each list restarts at one.
	html = html:gsub("<ol[^>]*>(.-)</ol>", function(block)
		local n = 0
		block = block:gsub("<li[^>]*>", function()
			n = n + 1
			return "\n" .. tostring(n) .. ". "
		end)
		return block
	end)

	html = html:gsub("<h1[^>]*>", "\n\n# ")
	html = html:gsub("<h2[^>]*>", "\n\n## ")
	html = html:gsub("<h3[^>]*>", "\n\n### ")
	html = html:gsub("<h4[^>]*>", "\n\n#### ")
	html = html:gsub("<h5[^>]*>", "\n\n##### ")
	html = html:gsub("<h6[^>]*>", "\n\n###### ")
	html = html:gsub("</h[1-6]>", "\n\n")
	html = html:gsub("<li[^>]*>", "\n- ")
	html = html:gsub("</li>", "")
	html = html:gsub("<blockquote[^>]*>", "\n\n> ")
	html = html:gsub("</blockquote>", "\n\n")
	html = html:gsub("<br%s*/?>", "\n")
	html = html:gsub("<hr[^>]*>", "\n\n---\n\n")
	html = html:gsub("<p[^>]*>", "\n\n")
	html = html:gsub("</p>", "\n\n")
	html = html:gsub("<div[^>]*>", "\n\n")
	html = html:gsub("</div>", "\n\n")
	html = html:gsub("</tr>", "\n")
	html = html:gsub("<td[^>]*>", " ")
	html = html:gsub("<th[^>]*>", " ")
	html = html:gsub("<table[^>]*>", "\n\n")
	html = html:gsub("</table>", "\n\n")

	html = escapeMarkdownBracketsOutsideTags(html)
	html = inline(html, base)
	html = collapse(html)

	for i, block in ipairs(preBlocks) do
		html = html:gsub("%zPRE" .. tostring(i) .. "%z", function()
			return "\n\n```\n" .. block .. "\n```\n\n"
		end)
	end

	html = collapse(html)
	if html == "" then
		html = plainFallback
	end
	if #html > MAX_OUTPUT then
		html = html:sub(1, MAX_OUTPUT)
	end
	return html
end

-- Plain-text fallback for a converter result that lost everything.
function M.toPlain(html)
	if type(html) ~= "string" then
		return ""
	end
	return collapse(decodeEntities(stripTags(html)))
end

return M
