--!nonstrict
local M = {}

-- The host reuses an unkeyed node of the same type in place and only applies the props a
-- render sets, so a reused row keeps a flexGrow (or opacity) it no longer has; that spread
-- the grid's header rows down the panel. Setting both on every node makes each render
-- complete.
function M.normalize(node)
  if type(node) ~= "table" then
    return node
  end
  local p = node.props
  if type(p) == "table" then
    if p.flexGrow == nil then
      p.flexGrow = 0
    end
    if p.opacity == nil then
      p.opacity = 1
    end
  end
  for _, child in ipairs(node.children or {}) do
    M.normalize(child)
  end
  return node
end

-- The host sizes a label from its text and applies `width` only to containers, so a label's
-- own width is ignored and the next control starts wherever the text ends. A fixed-width
-- column around it makes a real column; maxWidth keeps long text inside it.
function M.cell(width, props)
  props.maxWidth = props.maxWidth or width
  if props.maxLines == nil then
    props.maxLines = 1
  end
  props.width = nil
  return ui.column({ width = width }, { ui.label(props) })
end

-- A wrapping label inside a fixed-width card is measured before the card hands it a width,
-- so it measures as one line and the card comes out shorter than its content (buttons hung
-- below the welcome card). Giving every label in the card's column its inner width as
-- maxWidth makes measure and paint wrap the same way. Columns are followed; rows are not
-- (a label sharing a row has less than the full width).
function M.fitText(children, innerWidth)
  for _, child in ipairs(children or {}) do
    if type(child) == "table" and type(child.props) == "table" then
      if child.type == "label" and child.props.maxWidth == nil and child.props.width == nil then
        child.props.maxWidth = innerWidth
      elseif child.type == "column" and child.props.width == nil then
        local pad = (child.props.padding or 0) * 2
        M.fitText(child.children, innerWidth - pad)
      end
    end
  end
  return children
end

-- A control that cannot act now: Noctalia shows no tooltip on a disabled button, so it
-- stays clickable, looks dimmed, and a click says why in a short notification instead
-- (final check, F2). props: a ui.button props table; reason: the text; title: the
-- notification title (the button's text by default). Without a reason it is left alone.
M.BLOCKED_OPACITY = 0.45
function M.blocked(props, reason, title)
  if reason == nil or reason == "" then
    return props
  end
  props.enabled = true
  props.opacity = M.BLOCKED_OPACITY
  props.tooltip = reason
  local heading = title or props.text or ""
  props.onClick = function()
    noctalia.notify(heading ~= "" and heading or reason, heading ~= "" and reason or "")
  end
  return props
end

return M
