--!nonstrict
local nav = require("./navigation.luau")
local widgets = require("./widgets.luau")
local text, dim, tr = widgets.text, widgets.dim, noctalia.tr
local devices = {}
local rowHeight, gap = 26, 8

function devices.label(view, name)
  local info = view.linkNames and view.linkNames[name]
  return info and info.name or name
end

-- Device lists expand only in the active category. Keep the rest of the
-- sidebar at fixed positions while the inner list scrolls.
function devices.list(view)
  local rows = {}
  local toggle, selected, virtualTarget
  local function deviceRow(id, name, value, active, selectDevice, tip)
    if active then
      selected = "device-" .. id
    end
    local ink = active and "primary" or dim
    return ui.row({
      key = "device-" .. id,
      height = rowHeight,
      paddingH = 7,
      align = "center",
      justify = "space_between",
      fill = active and "primary/0.14" or "on_surface/0.03",
      radius = 7,
      onClick = selectDevice,
      tooltip = tip or name,
    }, {
      text(name, 11, ink, active and "bold" or "medium", value and 86 or 154),
      value and text(value, 10, ink, "normal", 70) or nil,
    })
  end
  local function item(...)
    table.insert(rows, deviceRow(...))
  end
  if view.lines and #view.lines > 2 then
    local rank, device = widgets.parts(view.rank)
    for i = 1, #view.lines, 2 do
      local a, b = view.lines[i], view.lines[i + 1]
      local name = a.name == "" and tr("all-drives") or widgets.driveName(view, a.name)
      local info = view.devices[a.name]
      local rate = rank == "read" and a or b
      item(
        a.id,
        name,
        widgets.number(rank, rate.value),
        a.name == device,
        function()
          nav.compare = false
          if view.metric == "latency" then
            nav.change(widgets.id("latency", a.name))
          else
            nav.isolate(a.id, b.id)
          end
        end,
        name
          .. (a.name ~= "" and " · " .. a.name or "")
          .. (info and info.detail and "\n" .. info.detail or "")
          .. "\n"
          .. tr("pair")
      )
    end
  elseif view.links and (#view.links > 1 or view.interface ~= "") then
    item("all", tr("net-total"), nil, view.interface == "", function()
      nav.selectNetwork("")
    end, tr("net-scope"))
    local function link(name)
      local label = devices.label(view, name)
      item(
        "net-" .. name,
        label,
        widgets.number(view.metric, view.readings[view.metric .. ":" .. name]),
        view.interface == name,
        function()
          nav.selectNetwork(name)
        end,
        label == name and name or label .. " · " .. name
      )
    end
    local hidden, groups, order = 0, {}, {}
    for _, name in ipairs(view.links) do
      local info = view.linkNames and view.linkNames[name]
      local network = info and info.network
      if network or name:match("^veth") or name:match("^br%-") or name:match("^docker%d") then
        hidden += 1
        if nav.showVirtual then
          local group = network or ""
          if not groups[group] then
            groups[group] = {}
            table.insert(order, group)
          end
          table.insert(groups[group], name)
        elseif view.interface == name then
          link(name)
        end
      else
        link(name)
      end
    end
    table.sort(order, function(a, b)
      if a == "" or b == "" then
        return a ~= ""
      end
      return a < b
    end)
    for _, group in ipairs(order) do
      local title = group == "" and tr("virtual-links") or tr("docker-links", { network = group })
      table.insert(
        rows,
        ui.row(
          { height = rowHeight, align = "center", paddingH = 6, tooltip = title },
          { text(title, 11, dim, "bold", 153) }
        )
      )
      for _, name in ipairs(groups[group]) do
        if not virtualTarget or view.interface == name then
          virtualTarget = "device-net-" .. name
        end
        link(name)
      end
    end
    if hidden > 0 then
      toggle = deviceRow(
        "virtual",
        tr(nav.showVirtual and "hide-internal" or "show-internal", { count = tostring(hidden) }),
        nil,
        false,
        nav.toggleVirtual
      )
    end
  elseif
    view.gpus
    and #view.gpus > 1
    and table.find({ "gpu", "vram", "encode", "decode", "video" }, view.metric)
  then
    for _, gpu in ipairs(view.gpus) do
      local id = tostring(gpu.index)
      item(
        id,
        id .. " · " .. gpu.name,
        widgets.number("gpu", view.readings["gpu:" .. id]),
        gpu.index == view.selectedGPU,
        function()
          nav.selectGPU(gpu.index)
        end,
        gpu.name .. (gpu.pci and " · " .. gpu.pci or "")
      )
    end
  end
  if #rows == 0 then
    return nil
  end
  -- Constrain the scroll viewport in a parent. A standalone scroll in
  -- the flex sidebar measures its full contents and squeezes the tiles.
  -- Group headers occupy a full row so revealing a link leaves whole rows above it.
  local slots = math.min(4, #rows + (toggle and 1 or 0))
  local height = slots * rowHeight + (slots - 1) * gap + 16 -- 8px scroll inset per side
  return ui.column({ height = height, clip = true, gap = gap, align = "stretch" }, {
    ui.scroll({
      key = "devices-" .. (view.lines and "disks" or view.links and "net" or "gpu"),
      revealKey = virtualTarget or selected,
      flexGrow = 1,
      gap = gap,
      align = "stretch",
    }, rows),
    toggle,
  })
end

return devices
