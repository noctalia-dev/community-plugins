--!nonstrict

local DEFAULT_SERVER = "https://ntfy.sh"
local CONFIG_FILENAME = "topics.json"

local topics = {}
local panelOpen = false
local selectedTopicId = nil
local isAddingTopic = false
local editingTopicId = nil
local formGeneration = 0
local formServer = DEFAULT_SERVER
local formTopic = ""
local formAuthIndex = 0
local formToken = ""
local formUsername = ""
local formPassword = ""
local formError = ""
local confirmRemove = false
local draft = ""
local composerGeneration = 0
local filePath = ""
local filePathGeneration = 0
local fileRequestCounter = 0
local downloadRequestCounter = 0
local messageRemoveCounter = 0
local lastFileRequestId = nil
local submittedFilePath = nil
local fileStatusKey = ""
local messagesByTopic = {}
local statusByTopic = {}
local unreadByTopic = {}
local lastSendResult = nil
local copiedMessageId = nil

local function tr(key, substitutions)
	return noctalia.tr(key, substitutions)
end

local authOptions = {
	tr("auth.none"),
	tr("auth.bearer"),
	tr("auth.basic"),
}

local function dataPath()
	local directory, err = noctalia.pluginDataDir()
	if directory == nil then
		return nil, err
	end
	return directory .. "/" .. CONFIG_FILENAME
end

local function readTopics()
	local path, pathErr = dataPath()
	if path == nil then
		return {}, pathErr
	end
	if not noctalia.fileExists(path) then
		return {}, nil
	end

	local raw, readErr = noctalia.readFile(path)
	if raw == nil then
		return {}, readErr
	end
	local decoded, decodeErr = noctalia.json.decode(raw)
	if type(decoded) ~= "table" or type(decoded.topics) ~= "table" then
		return {}, decodeErr or tr("error.invalid_config")
	end
	return decoded.topics, nil
end

local function saveTopics(nextTopics)
	local path, pathErr = dataPath()
	if path == nil then
		return false, pathErr
	end
	local encoded, encodeErr = noctalia.json.encode({ version = 1, topics = nextTopics }, true)
	if encoded == nil then
		return false, encodeErr
	end
	local ok, writeErr = noctalia.writeFile(path, encoded)
	if not ok then
		return false, writeErr
	end
	return true, nil
end

local function topicId(server, topic)
	return server .. "|" .. topic
end

local function publishTopics()
	noctalia.state.set("ntfy.topics", topics)
end

local function setActiveTopic()
	noctalia.state.set("ntfy.active_topic", not isAddingTopic and (selectedTopicId or "") or "")
end

local function chooseTopic(topicId)
	selectedTopicId = topicId
	isAddingTopic = false
	editingTopicId = nil
	confirmRemove = false
	setActiveTopic()
	render()
end

local function beginAddTopic()
	isAddingTopic = true
	editingTopicId = nil
	formGeneration += 1
	formServer = DEFAULT_SERVER
	if selectedTopicId ~= nil then
		for _, topic in ipairs(topics) do
			if topic.id == selectedTopicId then
				formServer = topic.server
				break
			end
		end
	end
	formTopic = ""
	formAuthIndex = 0
	formToken = ""
	formUsername = ""
	formPassword = ""
	formError = ""
	confirmRemove = false
	setActiveTopic()
	render()
end

local function beginEditTopic()
	for _, topic in ipairs(topics) do
		if topic.id == selectedTopicId then
			isAddingTopic = true
			editingTopicId = topic.id
			formGeneration += 1
			formServer = topic.server or DEFAULT_SERVER
			formTopic = topic.topic or ""
			formAuthIndex = topic.auth == "token" and 1 or (topic.auth == "basic" and 2 or 0)
			formToken = topic.token or ""
			formUsername = topic.username or ""
			formPassword = topic.password or ""
			formError = ""
			confirmRemove = false
			setActiveTopic()
			render()
			return
		end
	end
end

local function saveTopic()
	local server = noctalia.string.trim(formServer):gsub("/+$", "")
	local topicName = noctalia.string.trim(formTopic)

	if not server:match("^https?://[^%s]+$") or server:find("[?#]") then
		formError = tr("error.server_url")
		render()
		return
	end
	local authority = server:match("^https?://([^/]+)")
	if authority == nil or authority:find("@", 1, true) then
		formError = tr("error.url_credentials")
		render()
		return
	end
	if #topicName == 0 or #topicName > 64 or not topicName:match("^[%w_-]+$") then
		formError = tr("error.topic_name")
		render()
		return
	end

	local auth = formAuthIndex == 1 and "token" or (formAuthIndex == 2 and "basic" or "none")
	local topic = {
		id = topicId(server, topicName),
		server = server,
		topic = topicName,
		auth = auth,
	}
	if auth == "token" then
		topic.token = noctalia.string.trim(formToken)
		if topic.token == "" or topic.token:find("[\r\n]") then
			formError = tr("error.token")
			render()
			return
		end
	elseif auth == "basic" then
		topic.username = noctalia.string.trim(formUsername)
		topic.password = formPassword
		if topic.username == "" or topic.password == ""
			or topic.username:find("[\r\n]") or topic.password:find("[\r\n]") then
			formError = tr("error.basic_auth")
			render()
			return
		end
	end

	local nextTopics = {}
	local found = false
	for _, existing in ipairs(topics) do
		if existing.id == editingTopicId or existing.id == topic.id then
			if not found then
				table.insert(nextTopics, topic)
				found = true
			end
		else
			table.insert(nextTopics, existing)
		end
	end
	if not found then
		table.insert(nextTopics, topic)
	end

	local ok, err = saveTopics(nextTopics)
	if not ok then
		formError = tr("error.save_topic", { error = tostring(err) })
		render()
		return
	end

	topics = nextTopics
	selectedTopicId = topic.id
	isAddingTopic = false
	editingTopicId = nil
	formError = ""
	confirmRemove = false
	publishTopics()
	setActiveTopic()
	render()
end

local function removeTopic()
	if not confirmRemove then
		confirmRemove = true
		render()
		return
	end

	local nextTopics = {}
	for _, topic in ipairs(topics) do
		if topic.id ~= selectedTopicId then
			table.insert(nextTopics, topic)
		end
	end
	local ok, err = saveTopics(nextTopics)
	if not ok then
		formError = tr("error.remove_topic", { error = tostring(err) })
		render()
		return
	end

	topics = nextTopics
	selectedTopicId = topics[1] and topics[1].id or nil
	confirmRemove = false
	publishTopics()
	setActiveTopic()
	render()
end

local function sendMessage(text)
	local message = type(text) == "string" and text or draft
	message = noctalia.string.trim(message)
	if message == "" or selectedTopicId == nil then
		return
	end

	composerGeneration += 1
	draft = ""
	lastSendResult = nil
	noctalia.state.set("ntfy.outgoing", {
		id = tostring(noctalia.nowMs()) .. ":" .. tostring(composerGeneration),
		topicId = selectedTopicId,
		message = message,
	})
	render()
end

local function sendFile()
	local path = noctalia.string.trim(filePath)
	if path == "" or selectedTopicId == nil then
		return
	end

	fileRequestCounter += 1
	lastFileRequestId = tostring(noctalia.nowMs()) .. ":file:" .. tostring(fileRequestCounter)
	submittedFilePath = path
	fileStatusKey = "file.sending"
	noctalia.state.set("ntfy.file_outgoing", {
		id = lastFileRequestId,
		topicId = selectedTopicId,
		path = path,
	})
	render()
end

local function requestDownload(topicId, message)
	local attachment = message.attachment
	if type(attachment) ~= "table" or type(attachment.url) ~= "string" then
		return
	end

	downloadRequestCounter += 1
	noctalia.state.set("ntfy.download_outgoing", {
		id = tostring(noctalia.nowMs()) .. ":download:" .. tostring(downloadRequestCounter),
		topicId = topicId,
		messageId = message.id,
		url = attachment.url,
		name = attachment.name,
		size = attachment.size,
	})
end

local function requestMessageRemoval(topicId, message)
	if type(message.id) ~= "string" or message.id == "" then
		return
	end
	messageRemoveCounter += 1
	noctalia.state.set("ntfy.remove_message", {
		id = tostring(noctalia.nowMs()) .. ":remove:" .. tostring(messageRemoveCounter),
		topicId = topicId,
		messageId = message.id,
	})
end

local function copyMessage(message)
	local parts = {}
	if type(message.title) == "string" and message.title ~= "" then
		table.insert(parts, message.title)
	end
	if type(message.message) == "string" and message.message ~= "" then
		table.insert(parts, message.message)
	end
	local copied = noctalia.copyToClipboard(table.concat(parts, "\n"), "text/plain")
	copiedMessageId = copied and message.id or nil
	render()
end

local function formatTime(timestamp)
	local seconds = tonumber(timestamp) or os.time()
	return noctalia.formatTime("{:%Y-%m-%d %H:%M}", seconds)
end

local function displayTopic(topic)
	local host = topic.server:match("^https?://([^/]+)") or topic.server
	local count = tonumber(unreadByTopic[topic.id]) or 0
	local unread = count > 0 and tr("topic.unread_count", { count = count }) or ""
	return tr("topic.option", { topic = topic.topic, host = host, unread = unread })
end

local function formatBytes(value)
	local bytes = tonumber(value)
	if bytes == nil then
		return ""
	elseif bytes >= 1024 * 1024 then
		return string.format("%.1f MB", bytes / (1024 * 1024))
	elseif bytes >= 1024 then
		return string.format("%.0f KB", bytes / 1024)
	end
	return tostring(bytes) .. " B"
end

local function messageNode(message, index, topicId)
	local title = type(message.title) == "string" and message.title ~= "" and message.title or ""
	local header = {}
	if title ~= "" then
		table.insert(header, ui.label({
			text = title,
			fontWeight = "bold",
			flexGrow = 1,
			color = "on_surface",
		}))
	else
		table.insert(header, ui.spacer({ flexGrow = 1 }))
	end
	table.insert(header, ui.label({
		text = formatTime(message.time),
		fontSize = 11,
		color = "on_surface_variant",
	}))
	table.insert(header, ui.button({
		glyph = copiedMessageId == message.id and "check" or "copy",
		tooltip = copiedMessageId == message.id and tr("action.copied") or tr("action.copy"),
		variant = "ghost",
		onClick = function()
			copyMessage(message)
		end,
	}))
	local attachment = message.attachment
	if type(attachment) == "table" and type(attachment.url) == "string" then
		table.insert(header, ui.button({
			glyph = "download",
			tooltip = tr("action.download"),
			variant = "ghost",
			onClick = function()
				requestDownload(topicId, message)
			end,
		}))
	end
	table.insert(header, ui.button({
		glyph = "trash",
		tooltip = tr("action.remove_message"),
		variant = "ghost",
		onClick = function()
			requestMessageRemoval(topicId, message)
		end,
	}))

	local children = {
		ui.row({ align = "center", gap = 8 }, header),
		ui.label({
			text = tostring(message.message or ""),
			color = "on_surface",
			maxLines = 8,
		}),
	}

	if type(attachment) == "table" and type(attachment.url) == "string" then
		local attachmentLabel = tostring(attachment.name or tr("attachment.file"))
		local size = formatBytes(attachment.size)
		if size ~= "" then
			attachmentLabel = attachmentLabel .. " · " .. size
		end
		table.insert(children, ui.row({ gap = 8, align = "center" }, {
			ui.glyph({ name = "paperclip", size = 14, color = "on_surface_variant" }),
			ui.label({ text = attachmentLabel, flexGrow = 1, color = "on_surface_variant", maxLines = 1 }),
		}))
	end

	return ui.column({
		key = "message-" .. tostring(index),
		gap = 5,
		padding = 12,
		fill = "surface_container_high",
		radius = 10,
		border = "outline_variant",
		borderWidth = 1,
	}, children)
end

local function addForm()
	local fields = {
		ui.label({
			text = editingTopicId and tr("form.edit_title") or tr("form.add_title"),
			fontSize = 17,
			fontWeight = "bold",
			color = "on_surface",
		}),
		ui.label({ text = tr("form.server"), color = "on_surface_variant" }),
		ui.input({
			key = "server-" .. tostring(formGeneration),
			value = formServer,
			placeholder = DEFAULT_SERVER,
			onChange = "onServerChanged",
		}),
		ui.label({ text = tr("form.topic"), color = "on_surface_variant" }),
		ui.input({
			key = "topic-" .. tostring(formGeneration),
			value = formTopic,
			placeholder = tr("form.topic_placeholder"),
			onChange = "onTopicChanged",
			onSubmit = "onSaveTopic",
		}),
		ui.label({ text = tr("form.authentication"), color = "on_surface_variant" }),
		ui.select({
			options = authOptions,
			selectedIndex = formAuthIndex,
			onChange = "onAuthChanged",
		}),
	}

	if formAuthIndex == 1 then
		table.insert(fields, ui.label({ text = tr("form.bearer_token"), color = "on_surface_variant" }))
		table.insert(fields, ui.input({
			key = "token-" .. tostring(formGeneration),
			value = formToken,
			placeholder = tr("form.token_placeholder"),
			password = true,
			onChange = "onTokenChanged",
		}))
	elseif formAuthIndex == 2 then
		table.insert(fields, ui.label({ text = tr("form.username"), color = "on_surface_variant" }))
		table.insert(fields, ui.input({
			key = "username-" .. tostring(formGeneration),
			value = formUsername,
			placeholder = tr("form.username_placeholder"),
			onChange = "onUsernameChanged",
		}))
		table.insert(fields, ui.label({ text = tr("form.password"), color = "on_surface_variant" }))
		table.insert(fields, ui.input({
			key = "password-" .. tostring(formGeneration),
			value = formPassword,
			placeholder = tr("form.password_placeholder"),
			password = true,
			onChange = "onPasswordChanged",
		}))
	end

	if formServer:match("^http://") then
		table.insert(fields, ui.label({
			text = tr("form.http_warning"),
			color = "error",
			maxLines = 2,
		}))
	end

	if formError ~= "" then
		table.insert(fields, ui.label({ text = formError, color = "error", maxLines = 3 }))
	end
	table.insert(fields, ui.spacer({ flexGrow = 1 }))
	table.insert(fields, ui.row({ gap = 8, justify = "end" }, {
		ui.button({ text = tr("action.cancel"), variant = "outline", onClick = "onCancelTopic" }),
		ui.button({ text = tr("action.save_topic"), variant = "primary", onClick = "onSaveTopicClicked" }),
	}))
	return ui.column({ flexGrow = 1, gap = 10 }, fields)
end

function render()
	if not panelOpen then
		return
	end

	local options = {}
	local selectedIndex = #topics
	for index, topic in ipairs(topics) do
		table.insert(options, displayTopic(topic))
		if topic.id == selectedTopicId and not isAddingTopic then
			selectedIndex = index - 1
		end
	end
	table.insert(options, tr("topic.add_option"))
	if isAddingTopic then
		selectedIndex = #topics
	end
	local topicSelector = ui.select({
		options = options,
		selectedIndex = selectedIndex,
		placeholder = tr("topic.select_placeholder"),
		onChange = "onTopicSelected",
	})

	local header = ui.row({ gap = 8, align = "center" }, {
		ui.glyph({ name = "message-circle", size = 18, color = "primary" }),
		ui.label({ text = tr("panel.title"), fontSize = 18, fontWeight = "bold", flexGrow = 1, color = "on_surface" }),
		ui.button({ glyph = "close", tooltip = tr("action.close"), onClick = "onCloseClicked" }),
	})

	local body
	if isAddingTopic then
		body = addForm()
	elseif #topics == 0 then
		local emptyChildren = {
			ui.glyph({ name = "message-circle", size = 36, color = "primary" }),
			ui.label({ text = tr("panel.no_topics"), fontSize = 18, fontWeight = "bold", color = "on_surface" }),
			ui.label({ text = tr("panel.empty_topics"), color = "on_surface_variant" }),
		}
		if formError ~= "" then
			table.insert(emptyChildren, ui.label({ text = formError, color = "error", maxLines = 3 }))
		end
		table.insert(emptyChildren, ui.button({ text = tr("action.add_topic"), variant = "primary", onClick = "onAddTopic" }))
		body = ui.column({ flexGrow = 1, gap = 12, align = "center", justify = "center" }, emptyChildren)
	else
		local selectedTopic = nil
		for _, topic in ipairs(topics) do
			if topic.id == selectedTopicId then
				selectedTopic = topic
				break
			end
		end
		if selectedTopic == nil then
			selectedTopic = topics[1]
			selectedTopicId = selectedTopic.id
			setActiveTopic()
		end

		local actions = {
			ui.label({
				text = tr(statusByTopic[selectedTopic.id] or "status.waiting"),
				color = statusByTopic[selectedTopic.id] == "status.connected" and "primary" or "on_surface_variant",
				flexGrow = 1,
			}),
			ui.button({ text = tr("action.edit"), variant = "ghost", onClick = "onEditTopic" }),
		}
		if confirmRemove then
			table.insert(actions, ui.button({ text = tr("action.confirm_remove"), variant = "destructive", onClick = "onRemoveTopic" }))
			table.insert(actions, ui.button({ text = tr("action.cancel"), variant = "outline", onClick = "onCancelRemove" }))
		else
			table.insert(actions, ui.button({ glyph = "trash", tooltip = tr("action.remove_topic"), variant = "ghost", onClick = "onRemoveTopic" }))
		end

		local messageRows = {}
		for index, message in ipairs(messagesByTopic[selectedTopic.id] or {}) do
			table.insert(messageRows, messageNode(message, index, selectedTopic.id))
		end
		if #messageRows == 0 then
			table.insert(messageRows, ui.column({ flexGrow = 1, align = "center", justify = "center", gap = 6 }, {
				ui.label({ text = tr("panel.no_messages"), fontWeight = "medium", color = "on_surface" }),
				ui.label({ text = tr("panel.empty_messages"), color = "on_surface_variant" }),
			}))
		end

		local fileInputRow = ui.row({ gap = 8, align = "center" }, {
			ui.input({
				key = "file-path-" .. tostring(filePathGeneration),
				value = filePath,
				flexGrow = 1,
				placeholder = tr("file.path_placeholder"),
				onChange = "onFilePathChanged",
				onSubmit = "onSendFile",
			}),
			ui.button({
				text = tr("action.send_file"),
				glyph = "paperclip",
				variant = "outline",
				enabled = noctalia.string.trim(filePath) ~= "",
				onClick = "onSendFileClicked",
			}),
		})

		local chatChildren = {
			ui.row({ gap = 6, align = "center" }, actions),
			ui.scroll({
				key = "messages-" .. selectedTopic.id,
				flexGrow = 1,
				gap = 8,
				padding = 8,
				fill = "surface_container_low",
				radius = 12,
				stickToBottom = true,
				scrollToBottomRev = #(messagesByTopic[selectedTopic.id] or {}),
			}, messageRows),
			ui.row({ gap = 8, align = "end" }, {
				ui.input({
					key = "composer-" .. tostring(composerGeneration),
					value = draft,
					flexGrow = 1,
					placeholder = tr("composer.placeholder"),
					multiline = true,
					submitOnEnter = true,
					height = 76,
					onChange = "onDraftChanged",
					onSubmit = "onSend",
				}),
				ui.button({
					text = tr("action.send"),
					glyph = "send",
					variant = "primary",
					enabled = noctalia.string.trim(draft) ~= "",
					onClick = "onSendClicked",
				}),
			}),
		}
		if lastSendResult and lastSendResult.ok == false then
			table.insert(chatChildren, ui.label({
				text = tr(lastSendResult.error or "error.publish_failed"),
				color = "error",
			}))
		end
		table.insert(chatChildren, fileInputRow)
		if fileStatusKey ~= "" then
			table.insert(chatChildren, ui.label({
				text = tr(fileStatusKey),
				color = fileStatusKey:match("^error%.") and "error" or "on_surface_variant",
			}))
		end
		body = ui.column({ flexGrow = 1, gap = 10 }, chatChildren)
	end

	panel.render(ui.column({ flexGrow = 1, gap = 12 }, {
		header,
		topicSelector,
		body,
	}))
end

function onOpen()
	panelOpen = true
	formError = ""
	local loaded, err = readTopics()
	topics = loaded
	if err ~= nil then
		formError = tr("error.read_topics", { error = tostring(err) })
	end

	messagesByTopic = noctalia.state.get("ntfy.messages") or {}
	statusByTopic = noctalia.state.get("ntfy.status") or {}
	unreadByTopic = noctalia.state.get("ntfy.unread") or {}
	lastSendResult = noctalia.state.get("ntfy.send_result")

	local selectionStillExists = false
	for _, topic in ipairs(topics) do
		if topic.id == selectedTopicId then
			selectionStillExists = true
			break
		end
	end
	if not selectionStillExists then
		selectedTopicId = topics[1] and topics[1].id or nil
	end
	publishTopics()
	setActiveTopic()
	render()
end

function onClose()
	panelOpen = false
	noctalia.state.set("ntfy.active_topic", "")
end

function onTopicSelected(index)
	local selected = tonumber(index) or #topics
	if selected >= #topics then
		beginAddTopic()
	else
		chooseTopic(topics[selected + 1] and topics[selected + 1].id or nil)
	end
end

function onAddTopic()
	beginAddTopic()
end

function onEditTopic()
	beginEditTopic()
end

function onRemoveTopic()
	removeTopic()
end

function onCancelRemove()
	confirmRemove = false
	render()
end

function onCancelTopic()
	isAddingTopic = false
	editingTopicId = nil
	formError = ""
	setActiveTopic()
	render()
end

function onServerChanged(value)
	formServer = value
	render()
end

function onTopicChanged(value)
	formTopic = value
end

function onAuthChanged(index)
	formAuthIndex = tonumber(index) or 0
	formError = ""
	render()
end

function onTokenChanged(value)
	formToken = value
end

function onUsernameChanged(value)
	formUsername = value
end

function onPasswordChanged(value)
	formPassword = value
end

function onSaveTopicClicked()
	saveTopic()
end

function onSaveTopic(value)
	if type(value) == "string" then
		formTopic = value
	end
	saveTopic()
end

function onDraftChanged(value)
	draft = value
	render()
end

function onSend(value)
	sendMessage(value)
end

function onSendClicked()
	sendMessage(draft)
end

function onFilePathChanged(value)
	filePath = value
	fileStatusKey = ""
	render()
end

function onSendFile(value)
	if type(value) == "string" then
		filePath = value
	end
	sendFile()
end

function onSendFileClicked()
	sendFile()
end

function onCloseClicked()
	panel.close()
end

noctalia.state.watch("ntfy.messages", function(value)
	messagesByTopic = type(value) == "table" and value or {}
	render()
end)

noctalia.state.watch("ntfy.status", function(value)
	statusByTopic = type(value) == "table" and value or {}
	render()
end)

noctalia.state.watch("ntfy.unread", function(value)
	unreadByTopic = type(value) == "table" and value or {}
	render()
end)

noctalia.state.watch("ntfy.send_result", function(value)
	lastSendResult = type(value) == "table" and value or nil
	render()
end)

noctalia.state.watch("ntfy.file_result", function(value)
	if type(value) ~= "table" or value.id ~= lastFileRequestId then
		return
	end
	fileStatusKey = value.ok and "file.sent" or (value.error or "error.file_send_failed")
	if value.ok and filePath == submittedFilePath then
		filePath = ""
		filePathGeneration += 1
	end
	render()
	end)
