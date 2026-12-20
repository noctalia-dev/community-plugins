--!nonstrict

local MAX_MESSAGES_PER_TOPIC = 100
local MAX_RECONNECT_MS = 30000
local MAX_UPLOAD_BYTES = 15 * 1000 * 1000
local MAX_DOWNLOAD_BYTES = 64 * 1024 * 1024
local OWN_ECHO_TTL_MS = 15000
local OWN_ID_TTL_MS = 60000
local UPLOAD_TIMEOUT_MS = 60000

local topicsById = {}
local streams = {}
local generations = {}
local retryAt = {}
local retryCount = {}
local statusByTopic = noctalia.state.get("ntfy.status") or {}
local messagesByTopic = noctalia.state.get("ntfy.messages") or {}
local unreadByTopic = noctalia.state.get("ntfy.unread") or {}
local dismissedMessageIds = noctalia.state.get("ntfy.dismissed_messages") or {}
local activeTopicId = noctalia.state.get("ntfy.active_topic") or ""
local lastOutgoingId = noctalia.state.get("ntfy.last_outgoing") or ""
local lastRemoveRequestId = noctalia.state.get("ntfy.last_remove_request") or ""
local lastFileOutgoingId = noctalia.state.get("ntfy.last_file_outgoing") or ""
local lastDownloadId = noctalia.state.get("ntfy.last_download") or ""
local pendingOwnByTopic = {}
local ownMessageIdsByTopic = {}
local uploadCounter = 0

local function dataPath()
	local directory, err = noctalia.pluginDataDir()
	if directory == nil then
		noctalia.log("Could not access plugin data directory: " .. tostring(err))
		return nil
	end
	return directory .. "/topics.json"
end

local function loadTopics()
	local path = dataPath()
	if path == nil or not noctalia.fileExists(path) then
		return {}
	end

	local raw, err = noctalia.readFile(path)
	if raw == nil then
		noctalia.log("Could not read topic configuration: " .. tostring(err))
		return {}
	end

	local decoded, decodeErr = noctalia.json.decode(raw)
	if type(decoded) ~= "table" or type(decoded.topics) ~= "table" then
		noctalia.log("Could not decode topic configuration: " .. tostring(decodeErr))
		return {}
	end
	return decoded.topics
end

local function copyMap(map)
	local result = {}
	for key, value in pairs(map) do
		result[key] = value
	end
	return result
end

local function setStatus(topicId, status)
	statusByTopic = copyMap(statusByTopic)
	statusByTopic[topicId] = status
	noctalia.state.set("ntfy.status", statusByTopic)
end

local function setUnread(topicId, count)
	unreadByTopic = copyMap(unreadByTopic)
	unreadByTopic[topicId] = count
	noctalia.state.set("ntfy.unread", unreadByTopic)
end

local function fingerprint(topic)
	return table.concat({
		topic.server or "",
		topic.topic or "",
		topic.auth or "none",
		topic.token or "",
		topic.username or "",
		topic.password or "",
	}, "\n")
end

local function validTopic(topic)
	return type(topic) == "table"
		and type(topic.id) == "string"
		and type(topic.server) == "string"
		and type(topic.topic) == "string"
end

local function addHeader(request, header)
	request.headers = request.headers or {}
	table.insert(request.headers, header)
end

local function addAuthentication(request, topic)
	if topic.auth == "token" and type(topic.token) == "string" and topic.token ~= "" then
		addHeader(request, "Authorization: Bearer " .. topic.token)
	elseif topic.auth == "basic" then
		request.basic_username = topic.username or ""
		request.basic_password = topic.password or ""
	end
end

local function stopTopic(topicId)
	generations[topicId] = (generations[topicId] or 0) + 1
	local stream = streams[topicId]
	streams[topicId] = nil
	retryAt[topicId] = nil
	retryCount[topicId] = nil
	if stream ~= nil and stream.handle ~= nil then
		stream.handle.stop()
	end
end

local function requestFor(topic, method, body)
	local request = {
		url = topic.server .. "/" .. noctalia.string.urlEncode(topic.topic),
		method = method,
	}
	if body ~= nil then
		request.body = body
	end
	addAuthentication(request, topic)
	return request
end

local function cleanFilename(value)
	local filename = tostring(value or ""):gsub("\\", "/"):match("([^/]+)$") or ""
	filename = filename:gsub("[%c]", "_"):gsub("^%s+", ""):gsub("%s+$", "")
	if filename == "" or filename == "." or filename == ".." then
		return "attachment"
	end
	if #filename > 180 then
		filename = string.sub(filename, 1, 180)
	end
	return filename
end

local function curlConfigQuote(value)
	local escaped = tostring(value):gsub("\\", "\\\\"):gsub('"', '\\"')
	return '"' .. escaped .. '"'
end

local function curlUploadPath(path)
	local expanded = noctalia.expandPath(path)
	if expanded:sub(1, 1) == "/" then
		return expanded
	end
	local directory = noctalia.pluginDir()
	if directory == nil then
		return nil
	end
	return directory .. "/" .. expanded
end

local function originOf(url)
	local origin = type(url) == "string" and url:match("^(https?://[^/%?#]+)") or nil
	if origin == nil or origin:find("@", 1, true) or origin:find("[%c%s]") then
		return nil
	end
	return string.lower(origin)
end

local function resolveAttachmentUrl(topic, value)
	if type(value) ~= "string" then
		return nil
	end

	local url = noctalia.string.trim(value)
	if url:find("[%c%s]") or url:match("^//") then
		return nil
	end

	if not url:match("^https?://") then
		local origin = originOf(topic.server)
		if origin == nil then
			return nil
		end
		if url:sub(1, 1) == "/" then
			url = origin .. url
		else
			url = topic.server .. "/" .. url:gsub("^/+", "")
		end
	end

	if originOf(url) == nil then
		return nil
	end
	return url
end

local function addPendingOwnEcho(topicId, requestId, messageText, filename)
	local pending = pendingOwnByTopic[topicId] or {}
	table.insert(pending, {
		requestId = requestId,
		message = messageText,
		filename = filename,
		expiresAt = noctalia.nowMs() + OWN_ECHO_TTL_MS,
	})
	pendingOwnByTopic[topicId] = pending
end

local function removePendingOwnEcho(topicId, requestId)
	local pending = pendingOwnByTopic[topicId]
	if pending == nil then
		return
	end
	for index = #pending, 1, -1 do
		if pending[index].requestId == requestId then
			table.remove(pending, index)
		end
	end
end

local function rememberOwnMessageId(topicId, response)
	if type(response) ~= "table" then
		return
	end
	local body = type(response.body) == "string" and response.body or response.stdout
	if type(body) ~= "string" then
		return
	end
	local decoded = noctalia.json.decode(body)
	if type(decoded) ~= "table" or type(decoded.id) ~= "string" or decoded.id == "" then
		return
	end
	local ids = ownMessageIdsByTopic[topicId] or {}
	ids[decoded.id] = noctalia.nowMs() + OWN_ID_TTL_MS
	ownMessageIdsByTopic[topicId] = ids
end

local function isOwnEcho(topicId, message)
	local now = noctalia.nowMs()
	local ids = ownMessageIdsByTopic[topicId] or {}
	for id, expiresAt in pairs(ids) do
		if expiresAt <= now then
			ids[id] = nil
		elseif id == message.id then
			ids[id] = nil
			return true
		end
	end

	local pending = pendingOwnByTopic[topicId] or {}
	for index = #pending, 1, -1 do
		if pending[index].expiresAt <= now then
			table.remove(pending, index)
		end
	end
	for index, item in ipairs(pending) do
		local matchesText = type(item.message) == "string"
			and item.message ~= ""
			and item.message == message.message
		local matchesAttachment = type(item.filename) == "string"
			and type(message.attachment) == "table"
			and cleanFilename(message.attachment.name) == item.filename
		if matchesText or matchesAttachment then
			table.remove(pending, index)
			return true
		end
	end
	return false
end

local function setOperationResult(key, requestId, ok, errorKey, extra)
	local result = {
		id = requestId,
		ok = ok,
		error = errorKey or "",
	}
	if type(extra) == "table" then
		for name, value in pairs(extra) do
			result[name] = value
		end
	end
	noctalia.state.set(key, result)
end

local function removeMessage(payload)
	if type(payload) ~= "table"
		or type(payload.id) ~= "string"
		or payload.id == ""
		or type(payload.topicId) ~= "string"
		or type(payload.messageId) ~= "string"
	then
		return
	end
	if payload.id == lastRemoveRequestId then
		return
	end
	lastRemoveRequestId = payload.id
	noctalia.state.set("ntfy.last_remove_request", lastRemoveRequestId)

	local topic = topicsById[payload.topicId]
	if topic == nil then
		return
	end

	dismissedMessageIds = copyMap(dismissedMessageIds)
	local topicDismissed = copyMap(dismissedMessageIds[payload.topicId] or {})
	topicDismissed[payload.messageId] = true
	dismissedMessageIds[payload.topicId] = topicDismissed
	noctalia.state.set("ntfy.dismissed_messages", dismissedMessageIds)

	local remaining = {}
	for _, message in ipairs(messagesByTopic[payload.topicId] or {}) do
		if message.id ~= payload.messageId then
			table.insert(remaining, message)
		end
	end
	messagesByTopic = copyMap(messagesByTopic)
	messagesByTopic[payload.topicId] = remaining
	noctalia.state.set("ntfy.messages", messagesByTopic)
end

local function addMessage(topicId, message)
	if type(message.id) ~= "string" or message.id == "" then
		message.id = tostring(message.time or os.time()) .. ":" .. tostring(message.message or "")
	end
	local topicDismissed = dismissedMessageIds[topicId]
	if type(topicDismissed) == "table" and topicDismissed[message.id] then
		return
	end
	message.isOwn = isOwnEcho(topicId, message)

	local list = messagesByTopic[topicId] or {}
	for _, previous in ipairs(list) do
		if previous.id == message.id then
			return
		end
	end

	table.insert(list, message)
	while #list > MAX_MESSAGES_PER_TOPIC do
		table.remove(list, 1)
	end

	messagesByTopic = copyMap(messagesByTopic)
	messagesByTopic[topicId] = list
	noctalia.state.set("ntfy.messages", messagesByTopic)

	if activeTopicId ~= topicId then
		setUnread(topicId, (tonumber(unreadByTopic[topicId]) or 0) + 1)
	end

	local topic = topicsById[topicId]
	if message.isOwn then
		return
	end

	local title = type(message.title) == "string" and message.title ~= "" and message.title or (topic and topic.topic or "ntfy")
	local body = type(message.message) == "string" and message.message or ""
	if #body > 240 then
		body = string.sub(body, 1, 237) .. "..."
	end
	noctalia.notify(title, body)
end

local function connectTopic(topicId)
	local topic = topicsById[topicId]
	if topic == nil or streams[topicId] ~= nil then
		return
	end

	local generation = (generations[topicId] or 0) + 1
	generations[topicId] = generation
	local record = { generation = generation, fingerprint = fingerprint(topic) }
	streams[topicId] = record
	setStatus(topicId, "status.connecting")

	local request = requestFor(topic, "GET")
	request.url = request.url .. "/json"
	local handle = noctalia.httpStream(request, function(line)
		if streams[topicId] ~= record then
			return
		end

		local event = noctalia.json.decode(line)
		if type(event) ~= "table" or type(event.event) ~= "string" then
			return
		end

		if event.event == "open" then
			retryCount[topicId] = 0
			setStatus(topicId, "status.connected")
		elseif event.event == "message" then
			addMessage(topicId, {
				id = event.id,
				time = event.time,
				topic = event.topic,
				title = event.title,
				message = event.message,
				priority = event.priority,
				tags = event.tags,
				attachment = event.attachment,
			})
		elseif event.event == "error" then
			setStatus(topicId, "status.stream_error")
		end
	end, function(result)
		if streams[topicId] ~= record then
			return
		end

		streams[topicId] = nil
		local status = "status.reconnecting"
		if type(result) == "table" and tonumber(result.status) == 401 then
			status = "status.auth_error"
		elseif type(result) == "table" and tonumber(result.status) ~= nil and tonumber(result.status) >= 400 then
			status = "status.server_error"
		end
		setStatus(topicId, status)

		local attempt = (retryCount[topicId] or 0) + 1
		retryCount[topicId] = attempt
		local delay = math.min(1000 * (2 ^ math.min(attempt - 1, 5)), MAX_RECONNECT_MS)
		retryAt[topicId] = noctalia.nowMs() + delay
	end)

	if handle == nil then
		if streams[topicId] == record then
			streams[topicId] = nil
			setStatus(topicId, "status.start_retry")
			local attempt = (retryCount[topicId] or 0) + 1
			retryCount[topicId] = attempt
			retryAt[topicId] = noctalia.nowMs()
				+ math.min(1000 * (2 ^ math.min(attempt - 1, 5)), MAX_RECONNECT_MS)
		end
		return
	end

	record.handle = handle
end

local function reconcileTopics(value)
	if type(value) ~= "table" then
		return
	end

	local incoming = {}
	for _, topic in ipairs(value) do
		if validTopic(topic) then
			incoming[topic.id] = topic
		end
	end

	for topicId, current in pairs(topicsById) do
		local nextTopic = incoming[topicId]
		if nextTopic == nil or fingerprint(nextTopic) ~= fingerprint(current) then
			stopTopic(topicId)
			if nextTopic == nil then
				statusByTopic = copyMap(statusByTopic)
				statusByTopic[topicId] = nil
				messagesByTopic = copyMap(messagesByTopic)
				messagesByTopic[topicId] = nil
				unreadByTopic = copyMap(unreadByTopic)
				unreadByTopic[topicId] = nil
				dismissedMessageIds = copyMap(dismissedMessageIds)
				dismissedMessageIds[topicId] = nil
				pendingOwnByTopic[topicId] = nil
				ownMessageIdsByTopic[topicId] = nil
			end
		end
	end

	for topicId in pairs(statusByTopic) do
		if incoming[topicId] == nil then
			statusByTopic[topicId] = nil
		end
	end
	for topicId in pairs(messagesByTopic) do
		if incoming[topicId] == nil then
			messagesByTopic[topicId] = nil
		end
	end
	for topicId in pairs(unreadByTopic) do
		if incoming[topicId] == nil then
			unreadByTopic[topicId] = nil
		end
	end
	for topicId in pairs(dismissedMessageIds) do
		if incoming[topicId] == nil then
			dismissedMessageIds[topicId] = nil
		end
	end

	topicsById = incoming
	noctalia.state.set("ntfy.status", statusByTopic)
	noctalia.state.set("ntfy.messages", messagesByTopic)
	noctalia.state.set("ntfy.unread", unreadByTopic)
	noctalia.state.set("ntfy.dismissed_messages", dismissedMessageIds)

	for topicId in pairs(topicsById) do
		if streams[topicId] == nil then
			connectTopic(topicId)
		end
	end
end

local function publish(payload)
	if type(payload) ~= "table" or type(payload.id) ~= "string" or payload.id == "" then
		return
	end
	if payload.id == lastOutgoingId then
		return
	end

	lastOutgoingId = payload.id
	noctalia.state.set("ntfy.last_outgoing", lastOutgoingId)

	local topic = topicsById[payload.topicId]
	if topic == nil or type(payload.message) ~= "string" or payload.message == "" then
		noctalia.state.set("ntfy.send_result", {
			id = payload.id,
			ok = false,
			error = "error.no_topic_message",
		})
		return
	end

	local request = requestFor(topic, "POST", payload.message)
	request.headers = request.headers or {}
	table.insert(request.headers, "Content-Type: text/plain; charset=utf-8")
	addPendingOwnEcho(payload.topicId, payload.id, payload.message, nil)

	local accepted = noctalia.http(request, function(response)
		local ok = type(response) == "table" and response.ok == true
		if ok then
			rememberOwnMessageId(payload.topicId, response)
		else
			removePendingOwnEcho(payload.topicId, payload.id)
		end
		noctalia.state.set("ntfy.send_result", {
			id = payload.id,
			ok = ok,
			status = type(response) == "table" and response.status or 0,
			error = ok and "" or "error.publish_failed",
		})
	end)
	if not accepted then
		removePendingOwnEcho(payload.topicId, payload.id)
		noctalia.state.set("ntfy.send_result", {
			id = payload.id,
			ok = false,
			error = "error.request_start",
		})
	end
end

local function uniqueDownloadPath(filename)
	local directory = "~/Downloads"
	local made, mkdirErr = noctalia.mkdirAll(directory)
	if not made then
		return nil, mkdirErr
	end

	local name, extension = filename:match("^(.*)(%.[^.]*)$")
	if name == nil then
		name = filename
		extension = ""
	end
	local path = directory .. "/" .. filename
	local suffix = 1
	while noctalia.fileExists(path) do
		path = directory .. "/" .. name .. " (" .. tostring(suffix) .. ")" .. extension
		suffix += 1
	end
	return path, nil
end

local function sendFile(payload)
	if type(payload) ~= "table" or type(payload.id) ~= "string" or payload.id == "" then
		return
	end
	if payload.id == lastFileOutgoingId then
		return
	end
	lastFileOutgoingId = payload.id
	noctalia.state.set("ntfy.last_file_outgoing", lastFileOutgoingId)

	local topic = topicsById[payload.topicId]
	if topic == nil or type(payload.path) ~= "string" or payload.path == "" then
		setOperationResult("ntfy.file_result", payload.id, false, "error.file_path")
		return
	end

	local info, infoErr = noctalia.fileInfo(payload.path)
	if info == nil then
		noctalia.state.set("ntfy.file_result", {
			id = payload.id,
			ok = false,
			error = "error.file_read",
			detail = tostring(infoErr or ""),
		})
		return
	end
	if info.isDir then
		setOperationResult("ntfy.file_result", payload.id, false, "error.file_directory")
		return
	end
	if info.size > MAX_UPLOAD_BYTES then
		setOperationResult("ntfy.file_result", payload.id, false, "error.file_too_large")
		return
	end

	if payload.path:find("[%c]") then
		setOperationResult("ntfy.file_result", payload.id, false, "error.file_path")
		return
	end

	if not noctalia.commandExists("curl") then
		setOperationResult("ntfy.file_result", payload.id, false, "error.curl_missing")
		return
	end

	local uploadPath = curlUploadPath(payload.path)
	if uploadPath == nil then
		setOperationResult("ntfy.file_result", payload.id, false, "error.file_read")
		return
	end
	-- noctalia.http currently reads request bodies as C strings, truncating NUL bytes.
	local filename = cleanFilename(uploadPath)
	local dataDirectory, dataErr = noctalia.pluginDataDir()
	if dataDirectory == nil then
		noctalia.state.set("ntfy.file_result", {
			id = payload.id,
			ok = false,
			error = "error.upload_config",
			detail = tostring(dataErr or ""),
		})
		return
	end

	uploadCounter += 1
	local configPath = dataDirectory
		.. "/.ntfy-upload-"
		.. tostring(noctalia.nowMs())
		.. "-"
		.. tostring(uploadCounter)
		.. ".curl"
	local configLines = {
		"url = " .. curlConfigQuote(topic.server .. "/" .. noctalia.string.urlEncode(topic.topic)),
		'request = "PUT"',
		"header = " .. curlConfigQuote("Filename: " .. filename),
		'header = "Content-Type: application/octet-stream"',
		"data-binary = " .. curlConfigQuote("@" .. uploadPath),
		"fail",
		"silent",
		"show-error",
	}
	if topic.auth == "token" then
		table.insert(configLines, "header = " .. curlConfigQuote("Authorization: Bearer " .. (topic.token or "")))
	elseif topic.auth == "basic" then
		table.insert(configLines, "user = " .. curlConfigQuote((topic.username or "") .. ":" .. (topic.password or "")))
	end

	local configOk, configErr = noctalia.writeFile(configPath, table.concat(configLines, "\n") .. "\n")
	if not configOk then
		noctalia.state.set("ntfy.file_result", {
			id = payload.id,
			ok = false,
			error = "error.upload_config",
			detail = tostring(configErr or ""),
		})
		return
	end

	addPendingOwnEcho(payload.topicId, payload.id, nil, filename)
	local accepted = noctalia.runAsync({ "curl", "--disable", "--config", configPath }, function(result)
		noctalia.removeFile(configPath)
		local ok = type(result) == "table" and result.exitCode == 0 and result.timedOut ~= true
		if ok then
			rememberOwnMessageId(payload.topicId, result)
		else
			removePendingOwnEcho(payload.topicId, payload.id)
		end
		local errorKey = ok and "" or (result and result.timedOut and "error.upload_timeout" or "error.file_send_failed")
		setOperationResult(
			"ntfy.file_result",
			payload.id,
			ok,
			errorKey,
			{ filename = filename }
		)
	end, UPLOAD_TIMEOUT_MS)
	if not accepted then
		noctalia.removeFile(configPath)
		removePendingOwnEcho(payload.topicId, payload.id)
		setOperationResult("ntfy.file_result", payload.id, false, "error.upload_start")
	end
end

local function downloadAttachment(payload)
	if type(payload) ~= "table" or type(payload.id) ~= "string" or payload.id == "" then
		return
	end
	if payload.id == lastDownloadId then
		return
	end
	lastDownloadId = payload.id
	noctalia.state.set("ntfy.last_download", lastDownloadId)

	local topic = topicsById[payload.topicId]
	local url = topic ~= nil and resolveAttachmentUrl(topic, payload.url) or nil
	if url == nil then
		setOperationResult("ntfy.download_result", payload.id, false, "error.download_url")
		noctalia.notifyError(noctalia.tr("download.title"), noctalia.tr("error.download_url"))
		return
	end
	if tonumber(payload.size) ~= nil and tonumber(payload.size) > MAX_DOWNLOAD_BYTES then
		setOperationResult("ntfy.download_result", payload.id, false, "error.download_too_large")
		noctalia.notifyError(noctalia.tr("download.title"), noctalia.tr("error.download_too_large"))
		return
	end

	local filename = cleanFilename(payload.name or "attachment")
	local request = { url = url, method = "GET" }
	if originOf(url) == originOf(topic.server) then
		addAuthentication(request, topic)
	end

	local accepted = noctalia.http(request, function(response)
		if type(response) ~= "table" or response.ok ~= true or type(response.body) ~= "string" then
			setOperationResult("ntfy.download_result", payload.id, false, "error.download_failed")
			noctalia.notifyError(noctalia.tr("download.title"), noctalia.tr("error.download_failed"))
			return
		end
		if #response.body > MAX_DOWNLOAD_BYTES then
			setOperationResult("ntfy.download_result", payload.id, false, "error.download_too_large")
			noctalia.notifyError(noctalia.tr("download.title"), noctalia.tr("error.download_too_large"))
			return
		end

		local path, pathErr = uniqueDownloadPath(filename)
		if path == nil then
			setOperationResult("ntfy.download_result", payload.id, false, "error.download_directory")
			noctalia.notifyError(noctalia.tr("download.title"), tostring(pathErr or ""))
			return
		end
		local written, writeErr = noctalia.writeFile(path, response.body)
		if not written then
			setOperationResult("ntfy.download_result", payload.id, false, "error.download_write")
			noctalia.notifyError(noctalia.tr("download.title"), tostring(writeErr or ""))
			return
		end

		setOperationResult("ntfy.download_result", payload.id, true, "", { path = path, filename = filename })
		noctalia.notify(
			noctalia.tr("download.title"),
			noctalia.tr("download.saved", { filename = filename, path = path })
		)
	end)
	if not accepted then
		setOperationResult("ntfy.download_result", payload.id, false, "error.download_start")
		noctalia.notifyError(noctalia.tr("download.title"), noctalia.tr("error.download_start"))
	end
end

local function setActiveTopic(topicId)
	activeTopicId = type(topicId) == "string" and topicId or ""
	if activeTopicId ~= "" then
		setUnread(activeTopicId, 0)
	end
end

noctalia.setUpdateInterval(1000)
noctalia.state.watch("ntfy.topics", reconcileTopics)
noctalia.state.watch("ntfy.outgoing", publish)
noctalia.state.watch("ntfy.file_outgoing", sendFile)
noctalia.state.watch("ntfy.download_outgoing", downloadAttachment)
noctalia.state.watch("ntfy.remove_message", removeMessage)
noctalia.state.watch("ntfy.active_topic", setActiveTopic)

reconcileTopics(loadTopics())
publish(noctalia.state.get("ntfy.outgoing"))
sendFile(noctalia.state.get("ntfy.file_outgoing"))
downloadAttachment(noctalia.state.get("ntfy.download_outgoing"))
removeMessage(noctalia.state.get("ntfy.remove_message"))

function update()
	local now = noctalia.nowMs()
	for topicId in pairs(topicsById) do
		if streams[topicId] == nil and (retryAt[topicId] == nil or now >= retryAt[topicId]) then
			retryAt[topicId] = nil
			connectTopic(topicId)
		end
	end
end

function onExit()
	local topicIds = {}
	for topicId in pairs(streams) do
		table.insert(topicIds, topicId)
	end
	for _, topicId in ipairs(topicIds) do
		stopTopic(topicId)
	end
end
