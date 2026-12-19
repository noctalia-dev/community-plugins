--!nonstrict
-- Availability hints distinguish missing tools from gaps in a pinned frame.
local tr = noctalia.tr
local status = {}
function status.label(section, key)
  return tr(section .. "." .. key:gsub("Pressure$", "-pressure"))
end
function status.scan()
  status.hasGPU = noctalia.commandExists("nvtop")
  status.hasTCP = noctalia.commandExists("ss")
  status.hasUdev = noctalia.commandExists("udevadm")
  status.hasDocker = noctalia.commandExists("docker")
end
function status.gpuReason(view, key)
  if not noctalia.getConfig("gpu") then
    return tr("status.gpu-off")
  elseif view.gpuPaused then
    return tr("status.gpu-battery")
  elseif not status.hasGPU then
    return tr("status.needs-gpu")
  elseif not view.usage.adapter and view.gpus then
    return tr(view.pinned and "status.no-gpu-at-pin" or "status.gpu-unavailable")
  elseif (key == "encode" or key == "decode" or key == "video") and view.usage.adapter then
    return tr("status.no-video")
  elseif key == "vram" and view.usage.adapter then
    return tr("status.no-vram")
  end
  return tr("status.no-gpu")
end
function status.networkMessage()
  if not noctalia.getConfig("tcp") then
    return tr("status.tcp-off")
  end
  return tr(status.hasTCP and "status.no-tcp" or "status.needs-tcp")
end
function status.note(view, key)
  if key == "ram" and view.preferPSS then
    return tr("pss-tip")
  end
  if key == "cpu" then
    return tr(
      "note.cpu",
      { count = tostring(#view.ids), share = string.format("%.2f%%", 100 / #view.ids) }
    )
  elseif
    (key == "gpu" or key == "vram" or key == "encode" or key == "decode" or key == "video")
    and not view.usage[key]
  then
    return status.gpuReason(view, key)
  elseif (key == "up" or key == "down") and not view.tcp and not view.docker then
    return status.networkMessage()
  end
  return status.label("note", key)
end
function status.missingGraphics(view, key)
  return (key == "gpu" or key == "vram" or key == "encode" or key == "decode" or key == "video")
    and not view.usage[key]
    and not view.hasData
end

return status
