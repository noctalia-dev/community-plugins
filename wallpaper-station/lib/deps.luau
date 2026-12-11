--!nonstrict
local M = {}

M.TOOLS = { "awww", "awww-daemon", "ffmpeg", "ffprobe", "python3", "find", "hyprctl", "gio" }

M.INSTALL = {
  awww = { fedora = "sudo dnf install awww", arch = "sudo pacman -S awww" },
  ffmpeg = { fedora = "sudo dnf install ffmpeg", arch = "sudo pacman -S ffmpeg" },
  python3 = { fedora = "sudo dnf install python3", arch = "sudo pacman -S python" },
  find = { fedora = "sudo dnf install findutils", arch = "sudo pacman -S findutils" },
  hyprctl = { fedora = "sudo dnf install hyprland", arch = "sudo pacman -S hyprland" },
  gio = { fedora = "sudo dnf install glib2", arch = "sudo pacman -S glib2" },
}

-- Pure: maps tool presence and environment to feature availability plus the reason a
-- disabled feature shows. Reasons are translation keys under `reason.`.
function M.evaluate(found, env)
  env = env or {}
  local f = {}
  local function feature(name, ok, reason, tool)
    f[name] = { ok = ok, reason = (not ok) and reason or nil, tool = (not ok) and tool or nil }
  end
  local awww = found.awww == true and found["awww-daemon"] == true
  local ffmpeg = found.ffmpeg == true and found.ffprobe == true
  feature("awww", awww, "reason.no_awww", "awww")
  feature("gifs", awww, "reason.no_awww", "awww")
  feature("thumbnails", found.ffmpeg == true, "reason.no_ffmpeg_thumbs", "ffmpeg")
  feature("converter", ffmpeg, "reason.no_ffmpeg", "ffmpeg")
  feature("gif_optimize", ffmpeg and awww, ffmpeg and "reason.no_awww" or "reason.no_ffmpeg", ffmpeg and "awww" or "ffmpeg")
  feature("crop", ffmpeg and found.python3 == true, ffmpeg and "reason.no_python" or "reason.no_ffmpeg", ffmpeg and "python3" or "ffmpeg")
  feature("scan", found.find == true, "reason.no_find", "find")
  feature("trash", found.gio == true, "reason.no_gio", "gio")
  local hypr = env.compositor == "hyprland"
  feature("fullscreen", hypr, "reason.compositor_unsupported", nil)
  feature("fullscreen_check", hypr and found.hyprctl == true, hypr and "reason.no_hyprctl" or "reason.compositor_unsupported", hypr and "hyprctl" or nil)
  local hasKey = type(env.apiKey) == "string" and env.apiKey ~= ""
  feature("wallhaven", not env.offline, "reason.offline", nil)
  feature("nsfw", hasKey and not env.offline, env.offline and "reason.offline" or "reason.no_key", nil)
  feature("collections", hasKey and not env.offline, env.offline and "reason.offline" or "reason.no_key", nil)
  return f
end

-- awww and hybrid need awww; without it everything goes through Noctalia.
function M.effectiveRenderer(setting, features)
  if setting == "noctalia" then
    return "noctalia"
  end
  if features.awww == nil or not features.awww.ok then
    return "noctalia"
  end
  if setting == "awww" then
    return "awww"
  end
  return "hybrid"
end

function M.detect()
  local found = {}
  for _, tool in ipairs(M.TOOLS) do
    found[tool] = noctalia.commandExists(tool) == true
  end
  return found
end

-- "fedora", "arch" or nil, from the text of /etc/os-release (ID, then ID_LIKE).
function M.distroFamily(osRelease)
  if type(osRelease) ~= "string" then
    return nil
  end
  local ids = {}
  for key, value in string.gmatch(osRelease, "([%u_]+)=([^\n]*)") do
    if key == "ID" or key == "ID_LIKE" then
      for id in string.gmatch(string.gsub(value, "[\"']", ""), "%S+") do
        table.insert(ids, id)
      end
    end
  end
  for _, id in ipairs(ids) do
    if id == "fedora" or id == "arch" then
      return id
    end
  end
  return nil
end

-- The install command for a missing tool on this distro, or nil when it is not known.
function M.installHint(tool, family)
  local hint = M.INSTALL[tool == "awww-daemon" and "awww" or (tool == "ffprobe" and "ffmpeg" or tool)]
  if hint == nil or family == nil then
    return nil
  end
  return hint[family]
end

return M
