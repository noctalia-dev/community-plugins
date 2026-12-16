--------------------------------------------------------------------------
--- Ollama Chat Plugin
--------------------------------------------------------------------------
local MAX_PERSONA_BYTES = 64 * 1024

local models = {}
local selectedIndex = 0
local modelsLoading = false

local messages = {}
local status = ""

local startText = ""
local inputRev = 0
local scrollRevision = 0
local busy = false

local persona = nil
local personaNote = ""

local render
local sendMessage

--------------------------------------------------------------------------
--- String and JSON helpers
--------------------------------------------------------------------------

local function trim(s)
	s = tostring(s or "")
	s = string.gsub(s, "^%s+", "")
	s = string.gsub(s, "%s+$", "")
	return s
end

local function shortText(s, maxLen)
	s = trim(tostring(s or ""))
	maxLen = maxLen or 240
	if #s <= maxLen then
		return s
	end
	return string.sub(s, 1, maxLen) .. "..."
end

local function decodeJson(body)
	if type(body) ~= "string" or body == "" then
		return nil, "empty response"
	end

	local ok, data, err = pcall(function()
		return noctalia.json.decode(body)
	end)

	if not ok then
		return nil, tostring(data)
	end
	if data == nil then
		return nil, err or "invalid JSON"
	end
	return data
end

local function encodeJson(value)
	local ok, encoded, err = pcall(function()
		return noctalia.json.encode(value)
	end)

	if not ok then
		return nil, tostring(encoded)
	end
	if encoded == nil then
		return nil, err or "could not encode JSON"
	end
	return encoded
end

--------------------------------------------------------------------------
--- Ollama endpoint helpers
--------------------------------------------------------------------------

local function stripTrailingSlashes(url)
	return (string.gsub(url, "/+$", ""))
end

local function configuredBaseUrl()
	local url = trim(noctalia.getConfig("ollama_base_url") or "")
	if url == "" then
		url = "http://127.0.0.1:11434"
	end
	return stripTrailingSlashes(url)
end

local function apiRoot()
	local root = configuredBaseUrl()
	if string.find(root, "/api$") then
		return root
	end
	return root .. "/api"
end

local function endpoint(path)
	return apiRoot() .. path
end

local function isDirectCloud()
	local root = string.lower(configuredBaseUrl())
	return root == "https://ollama.com" or root == "https://ollama.com/api"
end

local function apiKey()
	return trim(noctalia.getConfig("api_key") or "")
end

local function requestHeaders(includeContentType)
	local headers = { "Accept: application/json" }

	if includeContentType then
		table.insert(headers, "Content-Type: application/json")
	end
	if isDirectCloud() then
		local key = apiKey()
		if key ~= "" then
			table.insert(headers, "Authorization: Bearer " .. key)
		end
	end
	return headers
end

local function responseError(res)
	if type(res) ~= "table" then
		return "Unknown response"
	end

	local data, decodeErr = decodeJson(res.body or "")
	local statusText = "HTTP " .. tostring(res.status or "unknown")

	if data and type(data.error) == "string" and data.error ~= "" then
		return shortText(data.error)
	end

	if data == nil and decodeErr and decodeErr ~= "" then
		return statusText .. ": " .. shortText(decodeErr)
	end

	if res.ok then
		return statusText .. ": response missing expected fields"
	end

	return statusText
end

--------------------------------------------------------------------------
--- Persona file helpers
--------------------------------------------------------------------------

local function extension(path)
	local ext = string.match(path, "%.[^./]+$")
	return ext and string.lower(ext) or ""
end

local function fileName(path)
	return string.match(path, "[^/]+$") or path
end

local function personaFromText(path, text)
	if extension(path) ~= ".json" then
		return text, nil
	end

	local data, err = decodeJson(text)
	if not data then
		return nil, err or "invalid persona JSON"
	end
	if type(data) ~= "table" then
		return nil, "persona JSON root is not an object"
	end

	for _, field in ipairs({ "system", "prompt", "persona", "description" }) do
		local value = data[field]
		if type(value) == "string" and trim(value) ~= "" then
			return trim(value), nil
		end
	end

	return nil, "persona JSON has no recognized string field"
end

local function loadPersona()
	local path = trim(noctalia.getConfig("persona_file") or "")

	if path == "" then
		persona = nil
		personaNote = ""
		return
	end

	path = noctalia.expandPath(path)

	local started = noctalia.readFileAsync(path, function(contents, err)
		if contents == nil then
			persona = nil
			personaNote = "Persona file could not be read: " .. shortText(err or "unknown error")
			render()
			return
		end

		if #contents > MAX_PERSONA_BYTES then
			persona = nil
			personaNote = "Persona file is too large; maximum is 64 KiB."
			render()
			return
		end

		local personaText, parseErr = personaFromText(path, contents)
		if personaText == nil then
			persona = nil
			personaNote = "Invalid persona file: " .. shortText(parseErr or "unknown error")
			render()
			return
		end

		personaText = trim(personaText)
		if personaText == "" then
			persona = nil
			personaNote = "Persona file is empty"
		else
			persona = personaText
			personaNote = "Persona: " .. fileName(path)
		end

		render()
	end)

	if not started then
		persona = nil
		personaNote = "Could not start reading the persona file"
		render()
	end
end

--------------------------------------------------------------------------
--- Model and message helpers
--------------------------------------------------------------------------

local function clampSelectedIndex()
	if #models == 0 then
		selectedIndex = 0
		return
	end
	if selectedIndex < 0 then
		selectedIndex = 0
	end
	if selectedIndex > (#models - 1) then
		selectedIndex = #models - 1
	end
end

local function currentModel()
	if #models == 0 then
		return nil
	end
	return models[selectedIndex + 1]
end

local function clearChat()
	messages = {}
	startText = ""
	inputRev = inputRev + 1
	scrollRevision = scrollRevision + 1
	render()
end

local function modeLabel()
	return isDirectCloud() and "Ollama Cloud API" or "Local Ollama"
end

local function requestMessages()
	local out = {}

	if persona and persona ~= "" then
		table.insert(out, {
			role = "system",
			content = persona,
		})
	end

	for _, msg in ipairs(messages) do
		local isUser = msg.role == "user"
		local isRealAssistant = msg.role == "assistant" and msg.displayModel ~= "System"

		if (isUser or isRealAssistant) and type(msg.content) == "string" and msg.content ~= "" then
			table.insert(out, {
				role = msg.role,
				content = msg.content,
			})
		end
	end

	return out
end

local function messageRow(i, msg)
	local who = "Model"
	if msg.role == "user" then
		who = "You"
	elseif msg.displayModel then
		who = tostring(msg.displayModel)
	end

	local contentText = tostring(msg.content or "")
	if trim(contentText) == "" then
		contentText = "(empty message)"
	end

	local contentControl
	if msg.role == "assistant" and msg.displayModel ~= "System" then
		contentControl = ui.markdown({ text = contentText })
	else
		contentControl = ui.label({ text = contentText })
	end

	return ui.column({ key = "msg-" .. i, gap = 2, align = "stretch" }, {
		ui.label({
			text = who,
			fontWeight = "bold",
			color = "primary",
		}),
		contentControl,
	})
end

--------------------------------------------------------------------------
--- Network operations
--------------------------------------------------------------------------

local function loadModels()
	if modelsLoading then
		return
	end

	local previousModel = currentModel()

	modelsLoading = true
	status = "Loading models..."
	render()

	local accepted = noctalia.http({
		url = endpoint("/tags"),
		method = "GET",
		headers = requestHeaders(false),
	}, function(res)
		modelsLoading = false

		if type(res) ~= "table" or not res.ok then
			status = "Could not load models: " .. responseError(res)
			render()
			return
		end

		local data, err = decodeJson(res.body or "")
		if not data or type(data.models) ~= "table" then
			status = "Invalid /api/tags response: " .. shortText(err or "missing models array")
			render()
			return
		enddrawer.luau

		local newModels = {}
		for _, m in ipairs(data.models) do
			if type(m) == "table" then
				local name = m.name or m.model
				if type(name) == "string" and name ~= "" then
					table.insert(newModels, name)
				end
			end
		end

		table.sort(newModels)
		models = newModels
		selectedIndex = 0

		if previousModel then
			for i, name in ipairs(models) do
				if name == previousModel then
					selectedIndex = i - 1
					break
				end
			end
		end

		clampSelectedIndex()

		if #models == 0 then
			if isDirectCloud() then
				status = "No cloud models found."
			else
				status = "No local models found. Use 'ollama pull <model>' in a terminal."
			end
		elseif isDirectCloud() and apiKey() == "" then
			status = "Cloud API mode: set an API key in plugin settings before sending."
		else
			status = ""
		end

		render()
	end)

	if not accepted then
		modelsLoading = false
		status = "Could not start model list request."
		render()
	end
end

sendMessage = function()
	local text = trim(startText)
	local model = currentModel()

	if text == "" or busy or model == nil then
		return
	end

	if isDirectCloud() and apiKey() == "" then
		table.insert(messages, {
			role = "assistant",
			content = "Error: Ollama Cloud API requires an API key in plugin settings.",
			displayModel = "System",
		})
		scrollRevision = scrollRevision + 1
		render()
		return
	end

	table.insert(messages, {
		role = "user",
		content = text,
	})

	local payload = {
		model = model,
		messages = requestMessages(),
		stream = true,
		think = false,
	}

	local body, encodeErr = encodeJson(payload)
	if not body then
		table.insert(messages, {
			role = "assistant",
			content = "Error: could not encode request: " .. shortText(encodeErr or "unknown error"),
			displayModel = "System",
		})
		scrollRevision = scrollRevision + 1
		render()
		return
	end

	startText = ""
	inputRev = inputRev + 1
	scrollRevision = scrollRevision + 1
	busy = true
	status = ""
	render()

	local reply = { role = "assistant", content = "", displayModel = model }
	local gotContent = false
	table.insert(messages, reply)

	local handle = noctalia.httpStream({
		url = endpoint("/chat"),
		method = "POST",
		headers = requestHeaders(true),
		body = body,
	}, function(line)
	   local data = decodeJson(line)
	   if data and type(data.error) == "string" then
			reply.content = "Error: " .. data.error
			reply.displayModel = "System"
			gotContent = true
	   elseif data and type(data.error) == "table" and type(data.message.content) == "string" then
			local chunk = data.message.content
			reply.content = reply.content .. chunk
			if trim(chunk) ~= "" then
				gotContent = true
			end
		end
		scrollRevision = scrollRevision + 1
		render()
	  end, function(result)
	  busy = false
	  if not gotContent or trim(reply.content) == "" then
		local statusText = tostring((result and result.status) or "?")
		reply.content = "Error: HTTP " .. statusText .. ": empty model response"
		reply.displayModel = "System"
		status = "Last request failed."
	  end

	  scrollRevision = scrollRevision + 1
	  render()
	end)

	if handle == nil then
		busy = false
		reply.content = "Error: could not start chat request."
		reply.displayModel = "System"
		status = "Last request failed."
		scrollRevision = scrollRevision + 1
		render()
	end
end

--------------------------------------------------------------------------
--- UI building
--------------------------------------------------------------------------

local function headerArea()
	local children = {
		ui.label({
			text = "Ollama Chat - " .. modeLabel(),
			fontSize = 16,
			fontWeight = "bold",
			color = "on_surface",
		}),
	}

	if #models == 0 then
		table.insert(
			children,
			ui.label({
				text = status ~= "" and status or "No models available.",
				color = "on_surface/0.6",
			})
		)
	else
		table.insert(
			children,
			ui.select({
				key = "model-selector",
				options = models,
				selectedIndex = selectedIndex,
				placeholder = "Choose a model",
				flexGrow = 1,
				onChange = function(index, _text)
					selectedIndex = tonumber(index) or 0
					clampSelectedIndex()
					clearChat()
				end,
			})
		)
	end

	if #models > 0 and status ~= "" then
		table.insert(
			children,
			ui.label({
				text = status,
				color = "on_surface/0.6",
			})
		)
	end

	if personaNote ~= "" then
		table.insert(
			children,
			ui.label({
				key = "persona-note",
				text = personaNote,
				color = "on_surface/0.6",
			})
		)
	end

	return ui.column({
		key = "header",
		gap = 6,
		align = "stretch",
	}, children)
end

local function chatArea()
	local rows = {}

	if #messages == 0 then
		table.insert(
			rows,
			ui.label({
				key = "empty-chat",
				text = "Type to start chatting.",
				color = "on_surface/0.6",
			})
		)
	end

	for i, msg in ipairs(messages) do
		table.insert(rows, messageRow(i, msg))
	end

	if busy then
		table.insert(
			rows,
			ui.label({
				key = "thinking",
				text = "Thinking...",
				color = "on_surface/0.6",
			})
		)
	end

	return ui.scroll({
		key = "chat-scroll",
		flexGrow = 1,
		gap = 10,
		padding = 8,
		radius = 8,
		fill = "surface_container/0.6",
		border = "outline_variant",
		borderWidth = 1,
		stickToBottom = true,
		scrollToBottomRev = scrollRevision,
	}, rows)
end

local function composerArea()
	local inputEnabled = not busy and currentModel() ~= nil
	local sendEnabled = inputEnabled
	local refreshEnabled = not busy and not modelsLoading
	local clearEnabled = not busy and #messages > 0

	return ui.column({
		key = "composer",
		gap = 6,
		align = "stretch",
	}, {
		ui.input({
			key = "draft-" .. inputRev,
			placeholder = "Message " .. (currentModel() or "a model"),
			multiline = true,
			submitOnEnter = true,
			height = 80,
			focus = true,
			enabled = inputEnabled,
			onChange = function(text)
				startText = text or ""
			end,
			onSubmit = function(text)
				startText = text or startText
				sendMessage()
			end,
		}),

		ui.row({ gap = 6, align = "center" }, {
			ui.button({
				text = "Send",
				variant = "primary",
				enabled = sendEnabled,
				onClick = function()
					sendMessage()
				end,
			}),
			ui.button({
				text = "Clear",
				enabled = clearEnabled,
				onClick = function()
					clearChat()
				end,
			}),
			ui.button({
				text = "Refresh",
				variant = "ghost",
				enabled = refreshEnabled,
				onClick = function()
					loadModels()
				end,
			}),
		}),
	})
end

render = function()
	panel.render(ui.column({
		flexGrow = 1,
		gap = 8,
		padding = 8,
		align = "stretch",
	}, {
		headerArea(),
		chatArea(),
		composerArea(),
	}))
end

--------------------------------------------------------------------------
--- Panel lifecycle
--------------------------------------------------------------------------

function onOpen(_context)
	loadPersona()

	if #models == 0 and not modelsLoading then
		loadModels()
	else
		render()
	end
end

function onClose() end
