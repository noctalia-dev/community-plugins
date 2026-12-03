--!nonstrict
-- Launcher provider (/sp) for Noctalia Spotify Player.
-- Search tracks right from the Noctalia launcher:
--   /sp <query>     -> play selected track on running Spotify
--   /sp + <query>   -> add selected track to queue

local common = require("./common.luau")

local searchSeq = 0

local function openPlayerRow()
  return {
    id = "action:open_panel",
    title = noctalia.tr("launcher.open_player"),
    subtitle = noctalia.tr("launcher.open_subtitle"),
    glyph = "brand-spotify",
  }
end

function onQuery(rawQuery: string)
  local trimmed = noctalia.string.trim(rawQuery)
  if trimmed == "" then
    launcher.setResults(rawQuery, {
      openPlayerRow(),
      {
        id = "",
        title = noctalia.tr("search.empty"),
        subtitle = noctalia.tr("launcher.hint_queue"),
        glyph = "search",
      },
    })
    return
  end

  local queueMode = false
  local term = trimmed
  if trimmed:sub(1, 1) == "+" then
    queueMode = true
    term = noctalia.string.trim(trimmed:sub(2))
    if term == "" then
      launcher.setResults(rawQuery, {
        {
          id = "",
          title = noctalia.tr("tracks.add_queue"),
          subtitle = noctalia.tr("search.empty"),
          glyph = "playlist-add",
        },
      })
      return
    end
  end

  searchSeq += 1
  local seq = searchSeq
  local lim = common.searchLimit()
  local qs = "/api/search?q=" .. noctalia.string.urlEncode(term) .. `&limit={lim}&wait_covers=6`

  common.httpGetJson(qs, function(data, err)
    if seq ~= searchSeq then
      return
    end
    if err ~= nil or type(data) ~= "table" then
      launcher.setResults(rawQuery, {
        openPlayerRow(),
        {
          id = "action:open_panel",
          title = noctalia.tr("launcher.not_connected"),
          subtitle = tostring(err or ""),
          glyph = "plug-connected-x",
        },
      })
      return
    end

    local tracks = data.tracks or {}
    if #tracks == 0 then
      launcher.setResults(rawQuery, {
        {
          id = "",
          title = noctalia.tr("search.no_results"),
          subtitle = term,
          glyph = "music",
        },
      })
      return
    end

    local rows = {}
    for _, t in ipairs(tracks) do
      local dur = common.formatMs(t.durationMs)
      local sub = `{t.artists or ""}`
      if t.album and t.album ~= "" then
        sub ..= ` · {t.album}`
      end
      sub ..= ` · {dur}`
      local row: { [string]: any } = {
        id = (queueMode and "queue:" or "play:") .. tostring(t.uri or ""),
        title = tostring(t.name or ""),
        subtitle = sub,
        badge = queueMode and noctalia.tr("tracks.add_queue") or nil,
      }
      if type(t.coverPath) == "string" and t.coverPath ~= "" and noctalia.fileExists(t.coverPath) then
        row.icon = t.coverPath
      else
        row.glyph = queueMode and "playlist-add" or "music"
      end
      table.insert(rows, row)
    end
    launcher.setResults(rawQuery, rows)
  end)
end

function onActivate(id: string)
  if id == "" then
    return
  end
  if id == "action:open_panel" then
    noctalia.togglePanel(common.PANEL_ID)
    return
  end
  local playUri = id:match("^play:(.+)$")
  if playUri then
    common.httpPostJson("/api/play", { uri = playUri }, function(_data, err)
      if err ~= nil then
        noctalia.notifyError(noctalia.tr("title"), err)
      end
    end)
    return
  end
  local queueUri = id:match("^queue:(.+)$")
  if queueUri then
    common.httpPostJson("/api/queue/add", { uri = queueUri }, function(_data, err)
      if err ~= nil then
        noctalia.notifyError(noctalia.tr("title"), err)
      else
        noctalia.notify(noctalia.tr("title"), noctalia.tr("tracks.added_queue"))
      end
    end)
  end
end
