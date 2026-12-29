--!nonstrict
-- Provider contract: listUrl(market), parse(decodedJson) -> items or nil,error.
-- Pure transforms: no filesystem, networking, shell commands, or UI.
local M = { id = "bing", label = "Bing" }

function M.market(value)
  if type(value) == "string" and value:match("^%a%a%-%a%a$") then
    return value:lower()
  end
  return "en-us"
end

function M.listUrl(market)
  return "https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=8&mkt=" .. M.market(market)
end

local function text(value)
  return type(value) == "string" and value or ""
end

function M.parse(data)
  if type(data) ~= "table" or type(data.images) ~= "table" then
    return nil, "Missing Bing images list"
  end
  local items, seen = {}, {}
  for _, image in ipairs(data.images) do
    if type(image) == "table" then
      local base, date = text(image.urlbase), text(image.startdate)
      -- Accept Bing's own image path only. Never trust arbitrary remote paths
      -- for downloads or local filenames.
      local id = base:match("^/th%?id=(OHR%.[%w_%-]+)$")
      if id and date:match("^%d%d%d%d%d%d%d%d$") and not seen[id] then
        seen[id] = true
        local credit = text(image.copyright)
        local title = text(image.title)
        if title == "" then title = credit end
        local link = text(image.copyrightlink)
        if not link:match("^https://[%w.-]+%.bing%.com/") and not link:match("^https://bing%.com/") then
          link = ""
        end
        items[#items + 1] = {
          id = id, source = M.id, title = title, credit = credit, link = link,
          date = date:sub(1, 4) .. "-" .. date:sub(5, 6) .. "-" .. date:sub(7, 8),
          thumbnailUrl = "https://www.bing.com" .. base .. "_640x360.jpg",
          imageUrl = "https://www.bing.com" .. base .. "_UHD.jpg",
          fallbackUrl = "https://www.bing.com" .. base .. "_1920x1080.jpg",
        }
      end
    end
  end
  if #items == 0 then return nil, "No usable Bing images" end
  return items
end

return M
