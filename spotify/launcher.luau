--!nonstrict

local helper = noctalia.pluginDir() .. "/spotify_backend.py"
local SEARCH_TIMEOUT_MS = 100000
local PLAY_TIMEOUT_MS = 75000
local plural = { track = "tracks", album = "albums", playlist = "playlists" }
local queryGeneration = 0

local function shellQuote(value)
  return "'" .. string.gsub(value, "'", "'\"'\"'") .. "'"
end

local function failureResult(query, title, detail)
  launcher.setResults(query, {
    {
      id = "error",
      title = title,
      subtitle = detail,
      glyph = "alert-triangle",
    },
  })
end

function onQuery(text)
  queryGeneration = queryGeneration + 1
  local generation = queryGeneration
  local query = noctalia.string.trim(text)
  local kind = "track"
  local prefix, term = string.match(query, "^([a-zA-Z]+):(.*)$")
  prefix = prefix and string.lower(prefix)
  if prefix == "album" or prefix == "playlist" then
    kind = prefix
    query = noctalia.string.trim(term)
  end

  if query == "" then
    local title = "Type a Spotify search"
    local subtitle = "Search tracks, or use album: Discovery / playlist: Synthwave"
    local prompt = " "
    if kind ~= "track" then
      title = "Enter a Spotify " .. kind .. " search"
      subtitle = "Type a name after " .. kind .. ":"
      prompt = kind .. ": "
    end
    launcher.setResults(text, {
      {
        id = "hint",
        title = title,
        subtitle = subtitle,
        query = prompt,
        glyph = "brand-spotify",
      },
    })
    return
  end

  launcher.setResults(text, {
    {
      id = "loading",
      title = "Searching Spotify " .. plural[kind] .. "…",
      subtitle = query,
      glyph = "loader",
    },
  })

  local command = "python3 " .. shellQuote(helper) .. " search " .. shellQuote(kind) .. " " .. shellQuote(query)
  local accepted = noctalia.runAsync(command, function(result)
    if generation ~= queryGeneration then
      return
    end
    if result.timedOut then
      failureResult(text, "Spotify search timed out", "Spotify or its artwork servers took too long to respond.")
      return
    end
    if result.exitCode ~= 0 then
      local detail = noctalia.string.trim(result.stderr)
      if detail == "" then
        detail = "Spotify did not return search results."
      end
      failureResult(text, "Spotify search failed", detail)
      return
    end

    local payload, decodeError = noctalia.json.decode(result.stdout)
    if type(payload) ~= "table" then
      failureResult(text, "Spotify search failed", decodeError or "Invalid response")
      return
    end

    local results = {}
    for _, item in ipairs(payload) do
      table.insert(results, {
        id = item.id,
        title = item.title,
        subtitle = item.subtitle,
        icon = item.icon,
        glyph = "brand-spotify",
      })
    end

    if #results == 0 then
      table.insert(results, {
        id = "empty",
        title = "No Spotify " .. plural[kind] .. " found",
        subtitle = query,
        glyph = "search-off",
      })
    end
    launcher.setResults(text, results)
  end, SEARCH_TIMEOUT_MS)

  if not accepted then
    failureResult(text, "Spotify search unavailable", "Could not start the search helper.")
  end
end

function onActivate(id)
  if id == "hint" or id == "loading" or id == "empty" or id == "error" then
    return
  end
  local kind, itemId = string.match(id, "^([a-z]+):([A-Za-z0-9]+)$")
  if not kind or not plural[kind] then
    noctalia.notifyError("Spotify playback failed", "Invalid Spotify result identifier.")
    return
  end

  local command = "python3 " .. shellQuote(helper) .. " play " .. shellQuote(kind) .. " " .. shellQuote(itemId)
  local accepted = noctalia.runAsync(command, function(result)
    if result.timedOut then
      noctalia.notifyError("Spotify playback timed out", "Spotify did not respond before the playback deadline.")
      return
    end
    if result.exitCode ~= 0 then
      local detail = noctalia.string.trim(result.stderr)
      if detail == "" then
        detail = "Spotify could not start this " .. kind .. "."
      end
      noctalia.notifyError("Spotify playback failed", detail)
    end
  end, PLAY_TIMEOUT_MS)
  if not accepted then
    noctalia.notifyError("Spotify playback failed", "Could not start the playback helper.")
  end
end
