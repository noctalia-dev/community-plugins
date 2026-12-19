--!nonstrict
local stream = {}
function stream.publish(root, cursor)
  if root then
    local payload = cursor
        and (cursor.anchor or cursor.snapped) .. " " .. cursor.snapped .. " " .. cursor.index
      or ""
    noctalia.writeFile(root .. "/pointer", payload)
  end
end

function stream.surface(root, width, height, overlay)
  local chart = ui.pixelStream({
    key = "chart",
    path = root .. "/plot",
    width = width,
    height = height,
    radius = 6,
    fit = "stretch",
  })
  -- Noctalia hit-tests the topmost child, including plain labels. Keep a
  -- transparent pointer surface above both the chart and its moving tooltip.
  local input = ui.pixelStream({
    key = "chart-input",
    path = root .. "/input",
    width = width,
    height = height,
    translateY = -height,
    fit = "stretch",
    onPointerMove = "plotMove",
    onPointerDown = "plotDown",
    onPointerUp = "plotUp",
    onPointerCancel = "plotCancel",
  })
  return ui.column(
    { width = width, height = height },
    { ui.column({ width = width, height = height }, { chart, overlay }), input }
  )
end
return stream
