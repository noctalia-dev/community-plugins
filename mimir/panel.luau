local text = require("./lib/text.luau")

local inputText = ""
local inputKey = 0
local modelIdx = 0

-- ui.scroll follow-scroll (plugin_api >= 21): stickToBottom pins the chat to the
-- newest message while the user is already at the bottom; onScroll reports when
-- they scroll away, and bumping scrollToBottomRev re-pins (after sending, not
-- while they are reading older messages).
local atBottom = true
local scrollRev = 0

-- The host charges every VM instruction to a 25 ms callback budget. Rebuilding
-- the whole transcript on every state update can trip it and get the plugin
-- auto-disabled, so rendered messages are cached by content and only the newest
-- ones are shown at first.
local messageCache = {}
local visibleMessages = 12

-- Self-contained copy: the live clipboard write happens in the button's own
-- closure on message click, using the message index captured at that render.
-- Replaces the old "show message in a textarea" flow, which depended on a
-- mimir.copy_target watcher that no copy action ever read.
local function copyMessage(idx)
  local messages = noctalia.state.get("mimir.messages") or {}
  local msg = messages[idx]
  local content = type(msg) == "table" and msg.content or nil
  if type(content) ~= "string" or content == "" then return end
  if noctalia.copyToClipboard(content, "text/plain;charset=utf-8") then
    noctalia.notify("Mimir", "Message copied to clipboard.")
  else
    noctalia.notifyError("Mimir", "Failed to copy message.")
  end
end

local function copyCodeBlock(code)
  if noctalia.copyToClipboard(code, "text/plain;charset=utf-8") then
    noctalia.notify("Mimir", "Code block copied to clipboard.")
  else
    noctalia.notifyError("Mimir", "Failed to copy code block.")
  end
end

local function toolCommand(toolCall)
  local fn = toolCall["function"]
  if not fn or type(fn.arguments) ~= "string" then return nil end
  local ok, args = pcall(noctalia.json.decode, fn.arguments)
  if ok and type(args) == "table" and type(args.command) == "string" then
    return args.command
  end
  return nil
end

local function containsCodeBlock(content)
  return content:find("```", 1, true) ~= nil or content:find("~~~", 1, true) ~= nil
end

-- Fenced code is drawn with native controls: the host markdown view does not
-- wrap code labels as wrappable text, so a long line measured at its intrinsic
-- width overflowed the panel. A stretched monospace label wraps instead.
local function codeBlockNode(seg, msgIndex, segIndex)
  return ui.column({
    key = "code-" .. msgIndex .. "-" .. segIndex,
    gap = 4,
    padding = 8,
    radius = 6,
    fill = "surface_container_low",
    align = "stretch",
  }, {
    ui.row({ align = "center", justify = "space_between", gap = 6 }, {
      ui.label({ text = seg.lang or "", fontSize = 10, color = "on_surface/0.5" }),
      ui.button({
        glyph = "copy",
        variant = "ghost",
        tooltip = "Copy code block",
        onClick = function() copyCodeBlock(seg.code) end,
      }),
    }),
    ui.label({ text = seg.code, fontFamily = "monospace", fontSize = 12, color = "on_surface" }),
  })
end

local function markdownNodes(content, msgIndex)
  local nodes = {}
  for index, seg in ipairs(text.split_markdown_code_blocks(content)) do
    if seg.is_code then
      table.insert(nodes, codeBlockNode(seg, msgIndex, index))
    else
      table.insert(nodes, ui.markdown({ text = seg.text, width = 380 }))
    end
  end
  return nodes
end

local function messageSignature(index, message)
  return table.concat({
    tostring(index),
    tostring(message.role),
    tostring(message.content or ""),
    tostring(message.tool_calls ~= nil),
    tostring(message.tool_calls and #message.tool_calls or 0),
  }, "\1")
end

local function messageNode(index, msg, commandsByToolCall, showCommands)
  local isUser = msg.role == "user"
  local content = msg.content
  local contentNodes = {}
  if type(content) == "string" and content:match("%S") then
    contentNodes = markdownNodes(content, index)
  end
  if msg.tool_calls then
    for _, toolCall in ipairs(msg.tool_calls) do
      local command = showCommands and (toolCommand(toolCall) or commandsByToolCall[toolCall.id])
      if command then
        table.insert(contentNodes, ui.column({ gap = 2, padding = 8, fill = "surface_container", radius = 6 }, {
          ui.label({ text = "Command", fontSize = 11, color = "on_surface/0.5" }),
          ui.label({ text = "$ " .. command, fontSize = 12, color = "primary", maxWidth = 380 }),
        }))
      end
    end
  end
  if #contentNodes == 0 then return nil end

  -- A right-aligned bubble has no exact width while measuring, so code inside
  -- it cannot wrap. Stretch bubbles that carry a fenced code block.
  local align = "start"
  if isUser then
    align = containsCodeBlock(type(content) == "string" and content or "") and "stretch" or "end"
  end
  return ui.column({ key = "m" .. index, gap = 4, paddingH = 4, align = align }, {
    ui.row({ gap = 4, align = "center" }, {
      ui.label({ text = isUser and "You" or "Mimir", fontSize = 11, color = "on_surface/0.5" }),
      ui.button({ glyph = "copy", variant = "ghost", tooltip = "Copy message", onClick = function() copyMessage(index) end }),
    }),
    table.unpack(contentNodes),
  })
end

function render()
  local models = noctalia.state.get("mimir.models") or {}
  local messages = noctalia.state.get("mimir.messages") or {}
  local status = noctalia.state.get("mimir.status") or "idle"
  local commandLog = noctalia.state.get("mimir.command_log") or {}
  local showCommands = noctalia.getConfig("show_commands") ~= false
  local commandsByToolCall = {}
  for _, entry in ipairs(commandLog) do
    commandsByToolCall[entry.tool_call_id] = entry.command
  end

  local statusColors = { idle = "on_surface/0.4", thinking = "primary", running_tool = "primary", searching = "primary", fetching = "primary", error = "error" }
  local statusTexts = { idle = "Ready", thinking = "Thinking...", running_tool = "Running command...", searching = "Searching web...", fetching = "Fetching page...", error = "Error" }

  local displayMsgs = {}
  local first = math.max(1, #messages - visibleMessages + 1)
  if first > 1 then
    table.insert(displayMsgs, ui.row({ gap = 6, align = "center" }, {
      ui.label({
        text = (first - 1) .. " earlier messages hidden.",
        fontSize = 10,
        color = "on_surface/0.5",
        flexGrow = 1,
      }),
      ui.button({ text = "Show more", variant = "ghost", controlSize = "sm", onClick = "onShowMore" }),
    }))
  end
  for index = first, #messages do
    local msg = messages[index]
    if msg.role ~= "system" and msg.role ~= "tool" then
      local signature = messageSignature(index, msg)
      local cached = messageCache[index]
      if cached == nil or cached.signature ~= signature then
        cached = { signature = signature, node = messageNode(index, msg, commandsByToolCall, showCommands) }
        messageCache[index] = cached
      end
      if cached.node ~= nil then
        table.insert(displayMsgs, cached.node)
      end
    end
  end

  local pendingTool = noctalia.state.get("mimir.pending_tool")
  if pendingTool and type(pendingTool) == "table" and pendingTool.commands then
    local approvalChildren = {
      ui.label({ text = "Mimir wants to run:", fontSize = 12, color = "on_surface" }),
    }
    for _, c in ipairs(pendingTool.commands) do
      table.insert(approvalChildren, ui.label({ text = c.command or "", fontSize = 12, color = "primary", maxWidth = 380 }))
    end
    table.insert(approvalChildren, ui.row({ gap = 8, align = "center" }, {
      ui.button({ text = "Approve", variant = "primary", onClick = "onApproveTool" }),
      ui.button({ text = "Deny", variant = "ghost", onClick = "onDenyTool" }),
    }))
    table.insert(displayMsgs, ui.column({ key = "tool-approval", gap = 8, padding = 12, fill = "surface_container", radius = 8 }, approvalChildren))
  end

  local busy = status ~= "idle" and status ~= "error"
  local layout = {
    ui.row({ gap = 8, padding = { left = 12, right = 12, top = 10, bottom = 4 }, align = "center" }, {
      ui.glyph({ name = "brain", size = 16, color = "primary" }),
      ui.label({ text = "Mimir", fontSize = 14, fontWeight = "bold" }),
      ui.spacer({ flexGrow = 1 }),
      ui.button({ glyph = "refresh", variant = "ghost", controlSize = "sm", tooltip = "Refresh models", onClick = "onRefreshModels" }),
      ui.button({ glyph = "plug", variant = "ghost", controlSize = "sm", tooltip = "Test connection", onClick = "onTestConnection" }),
      ui.button({ glyph = "settings", variant = "ghost", controlSize = "sm", tooltip = "Plugin settings", onClick = "onOpenSettings" }),
      ui.button({ glyph = "trash", variant = "ghost", controlSize = "sm", tooltip = "Clear conversation", onClick = "onClear" }),
      ui.button({ glyph = "close", variant = "ghost", controlSize = "sm", tooltip = "Close", onClick = "onClosePanel" }),
    }),
    ui.row({ gap = 6, padding = { left = 12, right = 12, top = 2, bottom = 6 }, align = "center" }, {
      ui.select({ options = models, selectedIndex = modelIdx, flexGrow = 1, placeholder = "No models", onChange = "onModelChange" }),
    }),
    ui.separator({ thickness = 1, color = "surface_container" }),
    ui.scroll({ flexGrow = 1, gap = 4, padding = 12, stickToBottom = true, onScroll = "onChatScroll", scrollToBottomRev = atBottom and scrollRev or nil }, displayMsgs),
    ui.separator({ thickness = 1, color = "surface_container" }),
  }
  table.insert(layout, ui.row({ gap = 8, padding = { left = 12, right = 12, top = 8, bottom = 4 }, align = "center" }, {
    ui.input({ key = "msg-input-" .. inputKey, value = inputText, placeholder = busy and "Please wait..." or "Ask me anything...", flexGrow = 1, focus = true, onChange = "onInputChange", onSubmit = "onSubmit", submitOnEnter = true }),
    busy and ui.button({ glyph = "player-stop", variant = "destructive", tooltip = "Stop", onClick = "onStopClick" })
      or ui.button({ glyph = "send", variant = "primary", tooltip = "Send", onClick = "onSendClick" }),
  }))
  table.insert(layout, ui.row({ gap = 12, padding = { left = 12, right = 12, top = 4, bottom = 12 }, align = "center" }, {
    ui.label({ text = statusTexts[status] or "Ready", fontSize = 11, color = statusColors[status] or "on_surface/0.4" }),
  }))
  panel.render(ui.column({ flexGrow = 1, gap = 0, align = "stretch" }, layout))
end

function onModelChange(index, text)
  local models = noctalia.state.get("mimir.models") or {}
  local idx = tonumber(index)
  if idx == nil and text then
    for i, m in ipairs(models) do
      if m == text then
        idx = i - 1
        break
      end
    end
  end
  if idx ~= nil and models[idx + 1] then
    modelIdx = idx
    noctalia.state.set("mimir.model", models[idx + 1])
    render()
  end
end

function onClear()
  messageCache = {}
  visibleMessages = 12
  noctalia.state.set("mimir.clear", true)
end

function onShowMore()
  visibleMessages = visibleMessages + 12
  render()
end

function onRefreshModels()
  noctalia.state.set("mimir.refresh_models", true)
end

function onTestConnection()
  noctalia.state.set("mimir.test", true)
end

function onOpenSettings()
  noctalia.openSettings("alexander/mimir")
end

function onClosePanel()
  panel.close()
end

function onStopClick()
  noctalia.state.set("mimir.stop", true)
end

function onInputChange(v)
  inputText = type(v) == "table" and (v.value or "") or v or ""
end

function onSubmit(value)
  -- Enter passes the live value; a button click passes empty strings, so use
  -- the draft captured by onInputChange in that case.
  local body = type(value) == "string" and value or (type(value) == "table" and value.value or nil)
  if type(body) ~= "string" or body == "" then body = inputText end
  inputText = ""
  if type(body) == "string" and body ~= "" then
    inputKey += 1
    atBottom = true
    scrollRev += 1
    noctalia.state.set("mimir.status", "thinking")
    noctalia.state.set("mimir.input", body)
    render()
  end
end

function onSendClick()
  onSubmit(inputText)
end

noctalia.state.watch("mimir.messages", function()
  render()
end)

noctalia.state.watch("mimir.status", function()
  render()
end)

noctalia.state.watch("mimir.models", function()
  local models = noctalia.state.get("mimir.models") or {}
  local currentModel = noctalia.state.get("mimir.model") or ""
  modelIdx = 0
  for i, m in ipairs(models) do
    if m == currentModel then
      modelIdx = i - 1
      break
    end
  end
  render()
end)

noctalia.state.watch("mimir.pending_tool", function()
  render()
end)

noctalia.state.watch("mimir.command_log", function()
  -- Command labels are injected into message nodes from this state.
  messageCache = {}
  render()
end)

function onApproveTool()
  noctalia.state.set("mimir.tool_approved", true)
end

function onDenyTool()
  noctalia.state.set("mimir.tool_denied", true)
end

function onChatScroll(offset, maxOffset)
  -- Both arrive as strings; at the bottom (or empty chat, max = 0) stay pinned.
  atBottom = tonumber(maxOffset) == 0 or tonumber(offset) >= tonumber(maxOffset) - 2
end

function onOpen()
  atBottom = true
  scrollRev += 1
  messageCache = {}
  noctalia.state.set("mimir.refresh_models", true)
  render()
end
