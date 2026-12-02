--!nonstrict

local model = require("./lib/model.luau")

local MAX_RESULTS = 100
local PREVIEW_CHARS = 6000
local LEFT_WIDTH = 300
local IMAGE_WIDTH = 560
local IMAGE_HEIGHT = 420
local REVEAL_SECONDS = 15
local CREATE_FIELD_LIMIT = 7
local INSERT = 'gopass insert -f "$1" < "$2"; rc=$?; rm -f "$2"; exit $rc'

local function card_style()
  local fill = noctalia.isDarkMode() and "surface_container_highest/0.7" or "surface_container_highest/0.6"
  return fill, { text = "on_surface", muted = "on_surface_variant", accent = "primary" }
end

local data_dir = noctalia.pluginDataDir()
if data_dir then
  for _, name in ipairs(noctalia.listDir(data_dir) or {}) do
    if name == "type.txt" or name == "new-secret.txt"
      or name:match("^new%-secret%-") or name:match("^add%-field%-") or name:match("^password%-") then
      noctalia.removeFile(data_dir .. "/" .. name)
    end
  end
end

local secrets, clips, visible = {}, {}, {}
local source, query, selected = "clip", "", 1
local input_key, refresh_token, entry_token = 0, 0, 0
local generating, gen_token = false, 0
local open = false
local loading, load_failed = false, false
local clicked = nil
local reveal_name, reveal_value, reveal_token = nil, nil, 0
local entry_cache = {}
local pending_select, pending_delete, delete_busy = nil, nil, false
local create = { open = false, key = 0, path = "", value = "", kind = "password", reveal = false, error = "", focus = "path", busy = false, overwrite = false, fields = {}, field_seq = 0 }
local field = { open = false, key = 0, mode = "add", target = nil, name = "", value = "", reveal = false, error = "", focus = "name", busy = false }
local field_delete = nil
local password_edit = { open = false, key = 0, value = "", reveal = false, error = "", busy = false }

local render, refresh, request_delete

local function tr(key, subst) return noctalia.tr(key, subst) end
local function trim(value) return noctalia.string.trim(value or "") end
local function err_text(result)
  if result == nil or type(result.stderr) ~= "string" then return "" end
  return trim(result.stderr):sub(1, 200)
end
local function notify_error(title, body) noctalia.notifyError(title, body) end

local function run(argv, done)
  local function finish(result)
    if done then done(result, result ~= nil and result.exitCode == 0) end
  end
  if not noctalia.runAsync(argv, finish) then finish(nil) end
end

local function normalize_history(value)
  local list = {}
  if type(value) ~= "table" then return list end
  for _, entry in ipairs(value) do
    if type(entry) == "table" and type(entry.ts) == "number" then
      local item
      if type(entry.text) == "string" then
        item = model.text_item(entry.text, entry.ts)
      elseif type(entry.image) == "table" and type(entry.image.path) == "string" then
        item = model.image_item(entry.image, entry.ts)
      end
      if item then
        item.pinned = entry.pinned == true
        list[#list + 1] = item
      end
    end
  end
  return model.sort_pinned(list)
end

local function age_label(ts)
  local age = model.age(ts, noctalia.nowMs())
  if age == nil then return "" end
  if age.key == "now" then return tr("panel.age.now") end
  return tr("panel.age." .. age.key, { count = tostring(age.count) })
end

local function selected_item() return visible[selected] end

local function rebuild()
  local previous = selected_item()
  local previous_id = previous and previous.id or nil
  visible = model.filter(source == "clip" and clips or secrets, query, noctalia.fuzzyScore, MAX_RESULTS)
  selected = 1
  if previous_id then
    for i, item in ipairs(visible) do
      if item.id == previous_id then selected = i break end
    end
  end
  selected = math.min(selected, math.max(#visible, 1))
end

local function write_secret_digest(text)
  local seconds = math.max(0, math.floor(tonumber(noctalia.getConfig("copy_clear_seconds")) or 45))
  noctalia.state.set("secret_digest", model.hash(text))
  noctalia.state.set("secret_clear_at", seconds > 0 and (noctalia.nowMs() + seconds * 1000) or 0)
end

local function paste_after_close(focus)
  local prefix = ""
  if type(focus) == "number" then
    prefix = "niri msg action focus-window --id " .. math.floor(focus) .. " >/dev/null 2>&1; sleep 0.2; "
  end
  run({ "sh", "-c", prefix .. "if command -v wtype >/dev/null 2>&1; then wtype -M ctrl -k v -m ctrl; else ydotool key 29:1 47:1 47:0 29:0; fi" })
end

local function close_and_paste(paste, focus)
  panel.close()
  if paste then paste_after_close(focus) end
end

local function copy(value, mime, sensitive)
  if not noctalia.copyToClipboard(value, mime) then
    notify_error(tr("notify.copy_failed"), tr("panel.title"))
    return false
  end
  if sensitive then write_secret_digest(value) end
  return true
end

local function copy_text(text, sensitive, paste, focus)
  if not copy(text, "text/plain", sensitive) then return end
  close_and_paste(paste, focus)
end

local function copy_image(item, paste, focus)
  local mimes = { png = "image/png", jpg = "image/jpeg", webp = "image/webp" }
  local mime = mimes[item.image.ext] or "image/png"
  run({ "sh", "-c", 'wl-copy --type "$2" < "$1"', "sh", item.image.path, mime }, function(_, ok)
    if not ok then
      notify_error(tr("notify.image_copy_failed"), tr("panel.image"))
      return
    end
    close_and_paste(paste, focus)
  end)
end

local function type_text(text)
  local dir = noctalia.pluginDataDir()
  if not dir then
    notify_error(tr("notify.type_failed"), tr("panel.title"))
    return
  end
  local path = dir .. "/type.txt"
  if not noctalia.writeFile(path, text) then
    notify_error(tr("notify.type_failed"), tr("panel.title"))
    return
  end
  panel.close()
  run({ "sh", "-c", 'sleep 0.2; if command -v wtype >/dev/null 2>&1; then wtype - < "$1"; else ydotool type -f "$1"; fi; rm -f "$1"', "sh", path }, function(_, ok)
    if not ok then
      noctalia.removeFile(path)
      notify_error(tr("notify.type_failed"), tr("panel.title"))
    end
  end)
end

local function with_secret(name, callback)
  run({ "gopass", "show", "-o", name }, function(result, ok)
    if not ok then
      notify_error(tr("notify.read_failed"), tr("notify.read_failed_body", { name = name, error = err_text(result) }))
      return
    end
    local value = (result.stdout or ""):gsub("\r?\n$", "")
    if value == "" then
      notify_error(tr("notify.empty_secret"), name)
      return
    end
    callback(value)
  end)
end

local function with_entry(name, callback)
  local cached = entry_cache[name]
  if cached ~= nil then callback(cached) return end
  run({ "gopass", "show", "-n", name }, function(result, ok)
    if not ok then callback(nil, err_text(result)) return end
    local entry = model.parse_entry(result.stdout)
    entry_cache[name] = entry
    callback(entry)
  end)
end

local function apply_entry(item, entry)
  item.entry = entry
  item.fields = entry.fields
  item.username = model.field_by_key(entry.fields, "username")
  if item.username ~= nil and item.username ~= "" then item.search = item.title .. " " .. item.username end
  item.entry_error = nil
end

local function load_entry(item, force)
  if item == nil or item.kind ~= "secret" then return end
  local name = item.payload.name
  if force then entry_cache[name] = nil end
  entry_token = entry_token + 1
  local token = entry_token
  local cached = entry_cache[name]
  if cached ~= nil then
    apply_entry(item, cached)
    render()
    return
  end
  item.entry_error = nil
  render()
  local started = noctalia.runAsync({ "sleep", "0.15" }, function()
    if token ~= entry_token or not open then return end
    with_entry(name, function(entry, reason)
      if token ~= entry_token or not open then return end
      if entry ~= nil then apply_entry(item, entry) else item.entry_error = reason ~= "" and reason or tr("notify.read_failed") end
      render()
    end)
  end)
  if not started then
    item.entry_error = tr("notify.read_failed")
    render()
  end
end

local function copy_field(value, sensitive, label)
  if type(value) ~= "string" or value == "" then return end
  if not copy(value, "text/plain", sensitive) then return end
  noctalia.notify(tr("panel.title"), tr("panel.field.copy_done", { field = label }))
end

local function reset_field()
  field = { open = false, key = field.key + 1, mode = "add", target = nil, name = "", value = "", reveal = false, error = "", focus = "name", busy = false }
  password_edit = { open = false, key = password_edit.key + 1, value = "", reveal = false, error = "", busy = false }
  field_delete = nil
  generating, gen_token = false, gen_token + 1
end

local function hide_reveal(redraw)
  reveal_token = reveal_token + 1
  reveal_name, reveal_value = nil, nil
  if redraw ~= false and open then render() end
end

local function reveal(item, value)
  local token = reveal_token + 1
  reveal_token = token
  reveal_name, reveal_value = item.payload.name, value
  render()
  local started = noctalia.runAsync({ "sleep", tostring(REVEAL_SECONDS) }, function()
    if token == reveal_token then hide_reveal() end
  end)
  if not started then hide_reveal() end
end

local function toggle_reveal(item)
  if item == nil or item.kind ~= "secret" then return end
  if field.open or password_edit.open then return end
  if reveal_name == item.payload.name then hide_reveal() return end
  local cached = entry_cache[item.payload.name]
  if cached ~= nil and cached.password ~= "" then reveal(item, cached.password) return end
  local token = reveal_token + 1
  reveal_token = token
  reveal_name, reveal_value = nil, nil
  with_secret(item.payload.name, function(value)
    if token == reveal_token and open then reveal(item, value) end
  end)
end

local function activate(item, action)
  if item == nil then return end
  local chosen = action or noctalia.getConfig("default_action") or "copy"
  local paste = chosen == "paste"
  local focus = paste and noctalia.state.get("focus_window") or nil
  if item.kind == "image" then copy_image(item, paste, focus) return end
  if item.kind == "text" then
    if chosen == "type" then type_text(item.payload.text) else copy_text(item.payload.text, false, paste, focus) end
    return
  end
  with_secret(item.payload.name, function(value)
    if chosen == "type" then type_text(value) else copy_text(value, true, paste, focus) end
  end)
end

local function activate_current(action) activate(selected_item(), action) end

local function delete_current()
  local item = selected_item()
  if item == nil then return end
  if item.source == "secret" then
    hide_reveal(false)
    request_delete(item.payload.name)
    return
  end
  if item.kind == "image" then
    noctalia.state.set("history_delete", { image_hash = item.image.hash })
  else
    noctalia.state.set("history_delete", { text = item.payload.text })
  end
  noctalia.notify(tr("panel.title"), tr("panel.deleted"))
end

local function toggle_pin()
  local item = selected_item()
  if item == nil or item.source ~= "clip" then return end
  if item.kind == "image" then
    noctalia.state.set("history_pin", { image_hash = item.image.hash })
  else
    noctalia.state.set("history_pin", { text = item.payload.text })
  end
end

local function reset_create(is_open)
  create = {
    open = is_open == true,
    key = create.key + 1,
    path = "",
    value = "",
    kind = "password",
    reveal = false,
    error = "",
    focus = "path",
    busy = false,
    overwrite = false,
    field_seq = 1,
    fields = { { id = 1, key = "", value = "" } },
  }
  generating, gen_token = false, gen_token + 1
end

local function write_secret(prefix, name, content, done)
  local dir = noctalia.pluginDataDir()
  if not dir then done(false, "start") return end
  local temp = dir .. "/" .. prefix .. "-" .. tostring(noctalia.nowMs()) .. ".txt"
  if not noctalia.writeFile(temp, content) then done(false, "write") return end
  run({ "sh", "-c", INSERT, "sh", name, temp }, function(result, ok)
    noctalia.removeFile(temp)
    local reason = err_text(result)
    done(ok, ok and "" or (reason ~= "" and reason or "save"))
  end)
end

local function create_error(key)
  create.error = tr(key)
  render()
end

local function save_error(reason, key)
  return (reason == "start" or reason == "write" or reason == "save") and tr(key) or reason
end

local function write_entry(name, prefix, mutate, done)
  run({ "gopass", "show", "-n", name }, function(result, ok)
    if not ok then done(false, "read") return end
    write_secret(prefix, name, mutate(result.stdout), done)
  end)
end

local function field_error(key)
  field.error = tr(key)
  render()
end

local function save_created()
  if create.busy then return end
  local name = trim(create.path)
  local bad_name = name == "" or name:sub(1, 1) == "/"
  for segment in name:gmatch("[^/]+") do
    if segment == ".." then bad_name = true end
  end
  if bad_name then create_error("panel.create_error_path") return end
  if create.value == "" then create_error("panel.create_error_value") return end
  if loading or load_failed then create_error("panel.create_error_loading") return end
  local fields = {}
  local seen = {}
  for _, row in ipairs(create.fields) do
    local key = trim(row.key)
    if row.value ~= "" then
      if key == "" or key:match("^[%w_%.%-]+$") == nil then
        create_error("panel.field.error_key")
        return
      end
      if seen[key:lower()] then
        create_error("panel.field.error_duplicate")
        return
      end
      seen[key:lower()] = true
      fields[#fields + 1] = { key = key, value = row.value }
    end
  end

  local content = model.build_entry(create.value, fields)
  if create.kind == "key" then content = model.append_field(content, "kind", "key") end

  local function insert_created()
    create.busy = true
    create.error = ""
    render()
    write_secret("new-secret", name, content, function(ok, reason)
      create.busy = false
      if ok then
        reset_create()
        pending_select = name
        query = ""
        input_key = input_key + 1
        noctalia.notify(tr("panel.title"), tr("panel.created", { name = name }))
        refresh()
        return
      end
      if reason == "start" then
        create.error = tr("panel.create_error_start")
      elseif reason == "write" then
        create.error = tr("panel.create_error_write")
      elseif reason == "save" then
        create.error = tr("panel.create_error_save")
      else
        create.error = reason
      end
      render()
    end)
  end

  if not create.overwrite then
    create.busy = true
    create.error = ""
    render()
    run({ "gopass", "ls", "--flat" }, function(result, ok)
      create.busy = false
      if not ok then
        create.error = tr("panel.create_error_start")
        render()
        return
      end
      for _, existing in ipairs(model.parse_list(result.stdout)) do
        if existing == name then
          create.overwrite = true
          create.error = tr("panel.create_error_exists", { name = name })
          render()
          return
        end
      end
      insert_created()
    end)
    return
  end
  insert_created()
end

local function save_field(item)
  if field.busy or item == nil or item.kind ~= "secret" then return end
  local key = trim(field.name)
  if key == "" or key:match("^[%w_%.%-]+$") == nil then field_error("panel.field.error_key") return end
  if field.value == "" then field_error("panel.field.error_value") return end
  local mode, target, value = field.mode, field.target, field.value
  if mode == "edit" then
    for _, existing in ipairs(item.entry and item.entry.fields or {}) do
      if existing.key:lower() == key:lower() and existing.key:lower() ~= (target or ""):lower() then
        field_error("panel.field.error_duplicate")
        return
      end
    end
  end
  local name = item.payload.name
  field.busy = true
  field.error = ""
  render()
  write_entry(name, "add-field", function(raw)
    if mode == "edit" then return model.set_field(raw, target, key, value) end
    return model.append_field(raw, key, value)
  end, function(inserted, reason)
    field.busy = false
    if inserted then
      entry_cache[name] = nil
      reset_field()
      noctalia.notify(tr("panel.title"), tr(mode == "edit" and "panel.field.updated" or "panel.field.added", { key = key }))
      load_entry(item, true)
      return
    end
    field.error = reason == "read" and tr("panel.field.error_read") or save_error(reason, "panel.field.error_save")
    render()
  end)
end

local function delete_field(item, key)
  if field.busy or item == nil or item.kind ~= "secret" or key == nil then return end
  local name = item.payload.name
  field.busy = true
  field_delete = key
  render()
  write_entry(name, "add-field", function(raw) return model.delete_field(raw, key) end, function(deleted, reason)
    field.busy = false
    if deleted then
      field_delete = nil
      entry_cache[name] = nil
      noctalia.notify(tr("panel.title"), tr("panel.field.deleted", { key = key }))
      load_entry(item, true)
      return
    end
    if reason == "read" then
      notify_error(tr("panel.field.error_read"), name)
    else
      notify_error(tr("panel.field.delete_failed"), save_error(reason, "panel.field.error_save"))
    end
    render()
  end)
end

local function open_field(item, entry_field)
  if item == nil or item.kind ~= "secret" then return end
  reset_field()
  field = {
    open = true,
    key = field.key,
    mode = entry_field ~= nil and "edit" or "add",
    target = entry_field ~= nil and entry_field.key or nil,
    name = entry_field ~= nil and entry_field.key or "",
    value = entry_field ~= nil and entry_field.value or "",
    error = "",
    focus = entry_field ~= nil and "value" or "name",
    reveal = false,
    busy = false,
  }
  hide_reveal(false)
  render()
end

local function save_password(item)
  if password_edit.busy or item == nil or item.kind ~= "secret" then return end
  if password_edit.value == "" then
    password_edit.error = tr("panel.create_error_value")
    render()
    return
  end
  local name = item.payload.name
  local value = password_edit.value
  password_edit.busy = true
  password_edit.error = ""
  render()
  write_entry(name, "password", function(raw) return model.set_password(raw, value) end, function(changed, reason)
    password_edit.busy = false
    if changed then
      entry_cache[name] = nil
      reset_field()
      noctalia.notify(tr("panel.title"), tr("panel.password.updated"))
      load_entry(item, true)
      return
    end
    password_edit.error = reason == "read" and tr("panel.field.error_read") or save_error(reason, "panel.password.error_save")
    render()
  end)
end

local function open_password_edit(item)
  if create.open or item == nil or item.kind ~= "secret" then return end
  reset_field()
  password_edit = { open = true, key = password_edit.key, value = "", reveal = false, error = "", busy = false }
  hide_reveal(false)
  render()
end

local function open_create()
  if source ~= "secret" then return end
  reset_create(true)
  input_key = input_key + 1
  pending_delete = nil
  clicked = nil
  reset_field()
  hide_reveal(false)
  render()
end

local function cancel_create()
  reset_create()
  input_key = input_key + 1
  reset_field()
  hide_reveal(false)
  render()
end

local function with(base, extra)
  for k, v in pairs(extra or {}) do base[k] = v end
  return base
end

local function label(text, extra) return ui.label(with({ text = text }, extra)) end

local function glyph(name, size, color) return ui.glyph({ name = name, size = size, color = color }) end
local function row(children, extra) return ui.row(extra or {}, children) end
local function col(children, extra) return ui.column(extra or {}, children) end
local function scroll(children, extra) return ui.scroll(extra or {}, children) end

local function button(text, on_click, extra)
  return ui.button(with({ text = text, variant = "secondary", onClick = on_click }, extra))
end

local function icon(glyph_name, tooltip, on_click, extra)
  return ui.button(with({ glyph = glyph_name, variant = "ghost", tooltip = tooltip, onClick = on_click }, extra))
end

local function toggle_input_reveal(state)
  state.reveal = state.reveal ~= true
  state.key = state.key + 1
  render()
end

local function input(key, value, placeholder, focus, on_change, on_submit, extra, box_extra)
  local reveal = extra and extra.reveal
  local props = with({ key = key, value = value, placeholder = placeholder, focus = focus, frameVisible = false, controlSize = "sm", onChange = on_change, onSubmit = on_submit }, extra)
  props.reveal = nil
  local box = with({ fill = "on_surface/0.08", radius = 8, paddingH = 10, paddingV = 5, border = "outline_variant/0.35", borderWidth = 1, align = "stretch" }, box_extra)
  if reveal == nil then return col({ ui.input(props) }, box) end
  props.password = reveal.value ~= true
  if box.flexGrow == nil then box.flexGrow = 1 end
  return row({
    col({ ui.input(props) }, box),
    icon(reveal.value == true and "eye-off" or "eye", tr(reveal.value == true and "panel.hide" or "panel.reveal"), reveal.on_toggle,
      { enabled = props.enabled ~= false }),
  }, { gap = 6, align = "center" })
end

local GENERATORS = {
  password = [[openssl rand -base64 48 | tr -d "=+/\n" | cut -c1-24]],
  key = [[openssl rand -base64 32 | tr -d "\n"]],
}

local function entry_kind(entry)
  if entry == nil then return "password" end
  local value = model.field_by_key(entry.fields, "kind")
  if type(value) == "string" and value:lower() == "key" then return "key" end
  return "password"
end

local function generate(kind, done)
  local command = GENERATORS[kind]
  if command == nil or generating then return end
  generating = true
  gen_token = gen_token + 1
  local token = gen_token
  render()
  run({ "sh", "-c", command }, function(result, ok)
    if token ~= gen_token then return end
    generating = false
    local value = ok and ((result.stdout or ""):gsub("%s+", "")) or ""
    done(value ~= "" and value or nil)
  end)
end

local function accept_generated(state, value)
  if value == nil then
    state.error = tr("panel.generate.failed")
  else
    state.value = value
    state.error = ""
  end
  state.key = state.key + 1
  render()
end

local function generate_row(state, stored_kind)
  local enabled = not generating and not state.busy
  return row({
    button(tr("panel.generate.password"), function() generate("password", function(value) accept_generated(state, value) end) end,
      { glyph = "dice", variant = stored_kind == "password" and "primary" or "ghost", controlSize = "sm", enabled = enabled }),
    button(tr("panel.generate.key"), function() generate("key", function(value) accept_generated(state, value) end) end,
      { glyph = "key", variant = stored_kind == "key" and "primary" or "ghost", controlSize = "sm", enabled = enabled }),
  }, { gap = 6, align = "center" })
end

local function form_pane(title, fields, error, actions, opts)
  local children = { label(title, { fontSize = 14, fontWeight = "bold", color = opts.title_color }) }
  for _, item in ipairs(fields) do children[#children + 1] = item end
  if error ~= "" then children[#children + 1] = label(error, { fontSize = 11, color = "error", maxLines = 3 }) end
  local buttons = {}
  for _, b in ipairs(actions) do buttons[#buttons + 1] = b end
  buttons[#buttons + 1] = ui.spacer({ flexGrow = 1 })
  children[#children + 1] = row(buttons, { gap = 8, align = "center" })
  local props = with({ key = opts.key, flexGrow = opts.flexGrow or 0, gap = 10, align = "stretch" }, opts)
  props.title_color = nil
  return col(children, props)
end

local function item_meta(item)
  if item.kind == "secret" then
    if item.username ~= nil and item.username ~= "" then
      if item.subtitle ~= "" then return tr("panel.meta.secret_user", { user = item.username, folder = item.subtitle }) end
      return tr("panel.meta.secret_user_plain", { user = item.username })
    end
    if item.subtitle ~= "" then return tr("panel.meta.secret", { folder = item.subtitle }) end
    return tr("panel.meta.secret_plain")
  end
  local age = age_label(item.ts)
  local prefix = age ~= "" and (age .. " · ") or ""
  if item.kind == "image" then
    local size = model.size_label(item.image.size)
    local ext = string.upper(item.image.ext or "")
    if (item.image.width or 0) > 0 and (item.image.height or 0) > 0 then
      return tr("panel.meta.image_size", { age = prefix .. size .. " · " .. ext, width = tostring(item.image.width), height = tostring(item.image.height) })
    end
    return prefix .. size .. " · " .. ext
  end
  return tr("panel.meta.text", { age = prefix, size = model.size_label(#item.payload.text), lines = tostring(model.line_count(item.payload.text)) })
end

local function focus_row(item, index, click_id)
  if selected ~= index then
    hide_reveal(false)
    reset_field()
  end
  clicked = click_id
  selected = index
  render()
  load_entry(item)
end

local function render_row(item, index)
  local known = item.kind == "secret" and (item.entry or entry_cache[item.payload.name]) or nil
  local title = label(item.kind == "image" and tr("panel.image") or item.title, { maxLines = 1, fontWeight = index == selected and "medium" or "regular" })
  local title_line = entry_kind(known) == "key"
    and row({ title, label(tr("panel.kind.key"), { fontSize = 10, color = "on_surface_variant" }) }, { gap = 6, align = "center" })
    or title
  local children = {
    glyph(item.kind == "image" and "photo" or item.kind == "secret" and "key" or "file-text", 16, item.kind == "secret" and "primary" or "on_surface_variant"),
    col({
      title_line,
      label(item_meta(item), { fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }, { gap = 1, flexGrow = 1 }),
  }
  if item.pinned == true then children[#children + 1] = glyph("pin-filled", 12, "primary") end
  return ui.row({
    key = "row-" .. item.id,
    gap = 10,
    align = "center",
    paddingH = 10,
    paddingV = 8,
    radius = 8,
    fill = index == selected and "primary/0.18" or nil,
    onClick = function()
      if create.open then return end
      if clicked == item.id and selected == index then
        activate(item, "paste")
      else
        focus_row(item, index, item.id)
      end
    end,
    onHover = function(state)
      if create.open then return end
      if state == "true" and selected ~= index then focus_row(item, index, nil) end
    end,
  }, children)
end

local function empty_list()
  local title, hint
  if source == "secret" and loading then
    title = tr("panel.loading")
  elseif source == "secret" and load_failed then
    title, hint = tr("panel.error_gopass"), tr("panel.error_gopass_hint")
  elseif query ~= "" then
    title = tr("panel.empty_search")
  elseif source == "clip" then
    title, hint = tr("panel.empty_clipboard"), tr("panel.empty_hint")
  else
    title, hint = tr("panel.empty_secrets"), tr("panel.empty_secrets_hint")
  end
  local children = { label(title, { fontWeight = "medium", textAlign = "center" }) }
  if hint then children[#children + 1] = label(hint, { fontSize = 11, color = "on_surface_variant", textAlign = "center" }) end
  return col(children, { flexGrow = 1, justify = "center", align = "center", gap = 4, paddingH = 18 })
end

local function preview_body(item)
  local fill, colors = card_style()
  local is_image, is_text = item.kind == "image", item.kind == "text"
  local path, ok = "assets/clear.png", false
  if is_image then
    ok = noctalia.fileExists(item.image.path)
    if ok then path = item.image.path end
  end
  local image_children
  if is_image and not ok then
    image_children = { label(tr("panel.image_missing"), { color = "on_surface_variant" }) }
  else
    image_children = { ui.image({ key = "preview-image", path = path, width = is_image and IMAGE_WIDTH or 1, height = is_image and IMAGE_HEIGHT or 1, fit = "contain", radius = 8 }) }
  end
  local text = is_text and item.payload.text or ""
  local shown = model.truncate(text, PREVIEW_CHARS)
  local text_children = { label(shown, { fontSize = 13, color = colors.text }) }
  if is_text and #shown < #text then text_children[#text_children + 1] = label(tr("panel.truncated"), { fontSize = 11, color = colors.muted }) end
  return col({
    col(image_children, { key = "preview-image-wrap", flexGrow = is_image and 1 or 0, height = is_image and nil or 0, align = "center", justify = "center" }),
    scroll(text_children, { key = "preview-text-scroll", visible = is_text, flexGrow = is_text and 1 or 0, align = "stretch" }),
  }, { key = "preview-card", flexGrow = 1, fill = fill, border = "outline_variant/0.25", borderWidth = 1, radius = 12, padding = 14, align = "stretch" })
end

local function preview_footer(item)
  local actions = {
    button(tr("panel.copy"), function() activate_current("copy") end, { glyph = "copy", variant = "primary", controlSize = "sm" }),
    button(tr("panel.paste"), function() activate_current("paste") end, { glyph = "clipboard", controlSize = "sm" }),
  }
  if item.kind ~= "image" then actions[#actions + 1] = button(tr("panel.type"), function() activate_current("type") end, { glyph = "keyboard", controlSize = "sm" }) end
  actions[#actions + 1] = button(item.pinned == true and tr("panel.unpin") or tr("panel.pin"), toggle_pin, { glyph = item.pinned == true and "pin-filled" or "pin", controlSize = "sm" })
  actions[#actions + 1] = button(tr("panel.delete"), delete_current, { glyph = "trash", variant = "destructive", controlSize = "sm" })
  return row(actions, { gap = 6, align = "center" })
end

local function confirm_row(key, text, on_confirm, on_cancel, enabled)
  return row({
    label(text, { fontSize = 12, flexGrow = 1, maxLines = 2 }),
    button(tr("panel.delete"), on_confirm, { variant = "destructive", controlSize = "sm", enabled = enabled }),
    button(tr("panel.cancel"), on_cancel, { variant = "ghost", controlSize = "sm" }),
  }, { key = key, gap = 8, align = "center", fill = "error/0.15", border = "error", borderWidth = 1, radius = 8, paddingH = 10, paddingV = 6 })
end

local function delete_confirm_row(item)
  return confirm_row("confirm-delete", tr("panel.delete_secret_confirm", { name = item.payload.name }),
    function() request_delete(pending_delete) end, function()
      pending_delete = nil
      render()
    end)
end

local function field_row(key, value, sensitive, copy_value, colors, row_id, on_edit, on_delete, reveal)
  local text_col = col({
    label(key, { fontSize = 10, color = colors.muted, maxLines = 1 }),
    label(value, { fontSize = 12, fontFamily = "monospace", color = colors.text, maxLines = 1 }),
  }, { gap = 1, flexGrow = 1 })
  local copy_icon = icon("copy", tr("panel.field.copy"), function() copy_field(copy_value, sensitive, key) end)
  local edit_icon = on_edit ~= nil and icon("pencil", tr("panel.field.edit"), on_edit) or nil
  local delete_icon = on_delete ~= nil and icon("trash", tr("panel.field.remove"), on_delete) or nil
  local icons
  if reveal ~= nil then
    icons = {
      copy_icon,
      edit_icon,
      icon(reveal.shown == true and "eye-off" or "eye",
        tr(reveal.shown == true and "panel.hide" or "panel.reveal"), reveal.on_toggle),
    }
  else
    icons = { copy_icon, edit_icon, delete_icon }
  end
  local children = { text_col }
  for _, child in ipairs(icons) do
    if child ~= nil then children[#children + 1] = child end
  end
  return row(children, { key = row_id or ("row-field-" .. key), gap = 4, align = "center", fill = "on_surface/0.06", radius = 8, paddingH = 10, paddingV = 6 })
end

local function field_delete_confirm(item)
  return confirm_row("confirm-field-delete",
    tr("panel.field.delete_confirm", { key = field_delete }) .. " " .. tr("panel.field.delete_warning"),
    function() delete_field(item, field_delete) end, function()
      field_delete = nil
      render()
    end, not field.busy)
end

local function form_actions(on_save, busy)
  return {
    button(tr("panel.field.save"), on_save, { variant = "primary", enabled = not busy, controlSize = "sm" }),
    button(tr("panel.field.cancel"), function()
      reset_field()
      render()
    end, { variant = "ghost", controlSize = "sm" }),
  }
end

local function field_pane(item)
  local fill, colors = card_style()
  local fields = {
    input("field-name-" .. tostring(field.key), field.name, tr("panel.field.key"), field.focus == "name",
      function(value) field.name = value end,
      function(value)
        field.name = value
        field.focus = "value"
        field.key = field.key + 1
        render()
      end,
      { enabled = not field.busy }),
    input("field-value-" .. tostring(field.key), field.value, tr("panel.field.value"), field.focus == "value",
      function(value) field.value = value end,
      function(value)
        field.value = value
        save_field(item)
      end,
      { enabled = not field.busy, reveal = { value = field.reveal, on_toggle = function() toggle_input_reveal(field) end } }),
    generate_row(field),
  }
  return form_pane(tr(field.mode == "edit" and "panel.field.edit_title" or "panel.field.add_title"), fields, field.error,
    form_actions(function() save_field(item) end, field.busy),
    { key = "field-pane-" .. item.id .. "-" .. tostring(field.key), width = "100%", fill = fill, border = "outline_variant/0.25", borderWidth = 1, radius = 12, padding = 16, title_color = colors.text })
end

local function password_edit_pane(item)
  local fill, colors = card_style()
  local fields = {
    input("password-edit-" .. tostring(password_edit.key), password_edit.value, tr("panel.password.new_placeholder"), true,
      function(value) password_edit.value = value end,
      function(value)
        password_edit.value = value
        save_password(item)
      end,
      { enabled = not password_edit.busy, reveal = { value = password_edit.reveal, on_toggle = function() toggle_input_reveal(password_edit) end } }),
    generate_row(password_edit, entry_kind(item.entry)),
    label(tr("panel.password.hint"), { fontSize = 11, color = colors.muted, maxLines = 2 }),
  }
  return form_pane(tr("panel.password.edit_title"), fields, password_edit.error,
    form_actions(function() save_password(item) end, password_edit.busy),
    { key = "password-pane-" .. item.id .. "-" .. tostring(password_edit.key), width = "100%", fill = fill, border = "outline_variant/0.25", borderWidth = 1, radius = 12, padding = 16, title_color = colors.text })
end

local function secret_fields(item)
  if password_edit.open then return password_edit_pane(item) end
  if field.open then return field_pane(item) end
  local fill, colors = card_style()
  local entry = item.entry
  local revealed = reveal_name == item.payload.name and reveal_value ~= nil
  local rows = {}
  if entry ~= nil then
    rows[1] = field_row(tr(entry_kind(entry) == "key" and "panel.kind.key" or "panel.kind.password"), revealed and reveal_value or string.rep("•", 8), true, entry.password, colors, "row-password",
      function() open_password_edit(item) end, nil, { shown = revealed, on_toggle = function() toggle_reveal(item) end })
    for _, entry_field in ipairs(entry.fields) do
      rows[#rows + 1] = field_row(entry_field.key, entry_field.value, false, entry_field.value, colors, nil,
        function() open_field(item, entry_field) end,
        function()
          field_delete = entry_field.key
          render()
        end)
    end
  end
  local header = {
    label(entry ~= nil and #entry.fields > 0 and tr("panel.fields") or "", { fontSize = 12, fontWeight = "medium", color = colors.muted }),
    ui.spacer({ flexGrow = 1 }),
  }
  if revealed then header[#header + 1] = label(tr("panel.reveal_hint"), { fontSize = 10, color = colors.muted }) end
  header[#header + 1] = button(tr("panel.field.add"), function() open_field(item) end, { glyph = "plus", variant = "ghost", controlSize = "sm" })
  local children = { row(header, { gap = 8, align = "center" }) }
  if entry == nil and item.entry_error == nil then
    children[#children + 1] = label(tr("panel.field.loading"), { fontSize = 11, color = colors.muted })
  elseif item.entry_error ~= nil then
    children[#children + 1] = label(tr("panel.field.error", { error = item.entry_error }), { fontSize = 11, color = "error", maxLines = 2 })
  end
  if #rows > 0 then children[#children + 1] = scroll(rows, { flexGrow = 1, gap = 6, align = "stretch" }) end
  return col(children, {
    key = "secret-fields-" .. item.id,
    width = "100%",
    height = math.min(220, math.max(110, 70 + #rows * 46)),
    fill = fill,
    border = "outline_variant/0.25",
    borderWidth = 1,
    radius = 12,
    padding = 14,
    gap = 8,
    align = "stretch",
  })
end

local function secret_actions(item)
  local fill, colors = card_style()
  local function pair(first, second) return row({ first, second }, { gap = 6, align = "stretch" }) end
  local children = {
    row({
      glyph("lock", 24, colors.accent),
      col({
        label(tr("panel.secret_hidden"), { fontWeight = "medium", fontSize = 14, color = colors.text }),
        label(tr("panel.secret_hint"), { fontSize = 11, color = colors.muted, maxLines = 4 }),
      }, { gap = 2, flexGrow = 1 }),
    }, { gap = 10, align = "center" }),
    ui.separator({}),
    pair(
      button(tr("panel.copy_secret"), function() activate_current("copy") end, { glyph = "copy", variant = "primary", flexGrow = 1, contentAlign = "start" }),
      button(tr("panel.paste_secret"), function() activate_current("paste") end, { glyph = "clipboard", flexGrow = 1, contentAlign = "start" })
    ),
    pair(
      button(tr("panel.type_secret"), function() activate_current("type") end, { glyph = "keyboard", flexGrow = 1, contentAlign = "start" }),
      button(tr("panel.delete_secret"), delete_current, { glyph = "trash", variant = "destructive", flexGrow = 1, contentAlign = "start" })
    ),
  }
  return col(children, { key = "secret-actions", flexGrow = 0, fill = fill, border = "outline_variant/0.25", borderWidth = 1, radius = 12, padding = 16, gap = 10, align = "stretch" })
end

local function preview_pane(item)
  if item == nil then
    local fill, colors = card_style()
    return col({
      glyph("search", 30, colors.muted),
      label(tr("panel.preview_empty_title"), { fontWeight = "medium", color = colors.text }),
      label(tr("panel.preview_empty_hint"), { fontSize = 12, color = colors.muted, textAlign = "center" }),
    }, { key = "preview-empty", flexGrow = 1, fill = fill, border = "outline_variant/0.25", borderWidth = 1, radius = 12, padding = 20, justify = "center", align = "center", gap = 6 })
  end
  local children = {
    row({
      col({
        label(item.kind == "image" and tr("panel.image_item") or item.kind == "secret" and item.title or tr("panel.text_item"), { fontSize = 14, fontWeight = "bold", maxLines = 1 }),
        label(item_meta(item), { fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
      }, { gap = 2, flexGrow = 1 }),
      icon("close", tr("panel.close"), function() panel.close() end),
    }, { align = "center", gap = 8 }),
  }
  if item.kind == "secret" then
    children[#children + 1] = secret_fields(item)
    if field_delete ~= nil then children[#children + 1] = field_delete_confirm(item) end
    children[#children + 1] = secret_actions(item)
    if pending_delete == item.payload.name then children[#children + 1] = delete_confirm_row(item) end
  else
    children[#children + 1] = preview_body(item)
    children[#children + 1] = preview_footer(item)
  end
  return col(children, { key = "preview-" .. item.id, flexGrow = 1, gap = 10, align = "stretch" })
end

local function fill_create_field(entry, value)
  if value == nil then
    create.error = tr("panel.generate.failed")
  else
    entry.value = value
    create.error = ""
  end
  create.key = create.key + 1
  render()
end

local function create_kind_row()
  local function choose(kind)
    return function()
      if create.busy or create.kind == kind then return end
      create.kind = kind
      create.key = create.key + 1
      render()
    end
  end
  return row({
    button(tr("panel.kind.password"), choose("password"), { variant = create.kind == "password" and "primary" or "ghost", controlSize = "sm", enabled = not create.busy }),
    button(tr("panel.kind.key"), choose("key"), { variant = create.kind == "key" and "primary" or "ghost", controlSize = "sm", enabled = not create.busy }),
  }, { gap = 6, align = "center" })
end

local function add_create_field()
  if create.busy or #create.fields >= CREATE_FIELD_LIMIT then return end
  create.field_seq = create.field_seq + 1
  local id = create.field_seq
  create.fields[#create.fields + 1] = { id = id, key = "", value = "" }
  create.focus = "field:" .. id
  create.key = create.key + 1
  render()
end

local function create_field_row(entry, index)
  local id = entry.id
  return row({
    input("create-field-key-" .. tostring(create.key) .. "-" .. tostring(id), entry.key, tr("panel.field.key"), create.focus == "field:" .. id,
      function(value) entry.key = value end,
      function(value)
        entry.key = value
        create.focus = "value:" .. id
        create.key = create.key + 1
        render()
      end,
      { enabled = not create.busy },
      { flexGrow = 1 }),
    input("create-field-value-" .. tostring(create.key) .. "-" .. tostring(id), entry.value, tr("panel.field.value"),
      create.focus == "value:" .. id,
      function(value) entry.value = value end,
      function(value)
        entry.value = value
        local next_entry = create.fields[index + 1]
        if next_entry ~= nil then
          create.focus = "field:" .. next_entry.id
          create.key = create.key + 1
          render()
        else
          save_created()
        end
      end,
      { enabled = not create.busy },
      { flexGrow = 1 }),
    icon("dice", tr("panel.generate.password"), function()
      generate("password", function(value) fill_create_field(entry, value) end)
    end, { enabled = not create.busy and not generating }),
    icon("key", tr("panel.generate.key"), function()
      generate("key", function(value) fill_create_field(entry, value) end)
    end, { enabled = not create.busy and not generating }),
    icon("close", tr("panel.field.remove"), function()
      table.remove(create.fields, index)
      create.focus = nil
      create.key = create.key + 1
      render()
    end, { enabled = not create.busy }),
  }, { gap = 6, align = "center" })
end

local function create_fields_section()
  local rows = {}
  for index, entry in ipairs(create.fields) do
    rows[#rows + 1] = create_field_row(entry, index)
  end
  local children = {
    row({
      label(tr("panel.fields"), { fontSize = 12, fontWeight = "medium", color = "on_surface_variant" }),
      ui.spacer({ flexGrow = 1 }),
      button(tr("panel.field.add"), add_create_field, { glyph = "plus", variant = "ghost", controlSize = "sm", enabled = not create.busy and #create.fields < CREATE_FIELD_LIMIT }),
    }, { gap = 8, align = "center" }),
  }
  if #rows > 0 then
    children[#children + 1] = scroll(rows, { height = math.min(150, #rows * 44 + 4), gap = 6, align = "stretch" })
  end
  return col(children, { gap = 8, align = "stretch" })
end

local function create_pane()
  local fields = {
    input("create-path-" .. tostring(create.key), create.path, tr("panel.create_path_placeholder"), create.focus == "path",
      function(value)
        create.path = value
        create.overwrite = false
      end,
      function(value)
        create.path = value
        create.focus = "password"
        create.key = create.key + 1
        render()
      end,
      { enabled = not create.busy }),
    create_kind_row(),
    input("create-password-" .. tostring(create.key), create.value, tr("panel.create_password_placeholder"), create.focus == "password",
      function(value) create.value = value end,
      function(value)
        create.value = value
        local first = create.fields[1]
        create.focus = first ~= nil and ("field:" .. first.id) or nil
        create.key = create.key + 1
        render()
      end,
      { enabled = not create.busy, reveal = { value = create.reveal, on_toggle = function() toggle_input_reveal(create) end } }),
    generate_row(create),
    create_fields_section(),
  }
  return form_pane(tr("panel.create_title"), fields, create.error, {
    button(create.overwrite and tr("panel.create_overwrite") or tr("panel.create_save"), save_created, { variant = "primary", enabled = not create.busy, controlSize = "sm" }),
    button(tr("panel.create_cancel"), cancel_create, { variant = "ghost", controlSize = "sm" }),
  }, { key = "create-pane", flexGrow = 1 })
end

local function reset_selection()
  selected, clicked, pending_delete = 1, nil, nil
  hide_reveal(false)
  reset_field()
end

local function set_query(value)
  query = type(value) == "string" and value or ""
  reset_selection()
  rebuild()
  render()
  if source == "secret" then load_entry(selected_item()) end
end

local function show_source(next)
  if source == next then return end
  source, query = next, ""
  input_key = input_key + 1
  reset_selection()
  reset_create()
  visible = {}
  rebuild()
  render()
  if next == "secret" then load_entry(selected_item()) else entry_token = entry_token + 1 end
end

render = function()
  local rows = {}
  for index, item in ipairs(visible) do rows[#rows + 1] = render_row(item, index) end
  local current = selected_item()
  local list = #rows == 0 and empty_list() or scroll(rows, { flexGrow = 1, gap = 2, revealKey = current and ("row-" .. current.id) or "" })
  local tabs = row({
    button(tr("panel.tab.clipboard") .. "  " .. tostring(#clips), function() show_source("clip") end, { variant = source == "clip" and "primary" or "ghost", controlSize = "sm" }),
    button(tr("panel.tab.secrets") .. "  " .. tostring(#secrets), function() show_source("secret") end, { variant = source == "secret" and "primary" or "ghost", controlSize = "sm" }),
  }, { gap = 6, align = "center" })
  local left = {
    tabs,
    input("query_" .. tostring(input_key), query, source == "clip" and tr("panel.placeholder_clip") or tr("panel.placeholder_secret"), not create.open, set_query, function() activate_current(nil) end),
    list,
  }
  if source == "secret" then
    left[#left + 1] = row({
      button(tr("panel.new_secret"), open_create, { glyph = "plus", flexGrow = 1, enabled = not create.open, controlSize = "sm" }),
      icon("refresh", tr("panel.refresh"), refresh),
    }, { gap = 6, align = "center" })
  end
  panel.render(row({
    col(left, { width = LEFT_WIDTH, gap = 10, align = "stretch" }),
    ui.separator({ orientation = "vertical" }),
    col({ create.open and source == "secret" and create_pane() or preview_pane(current) }, { flexGrow = 1, gap = 10, align = "stretch" }),
  }, { flexGrow = 1, gap = 14, align = "stretch" }))
end

refresh = function()
  if not open then return end
  hide_reveal(false)
  entry_cache = {}
  entry_token = entry_token + 1
  reset_field()
  loading, load_failed = true, false
  refresh_token = refresh_token + 1
  local token = refresh_token
  if not noctalia.commandExists("gopass") then
    loading, secrets, load_failed = false, {}, true
    rebuild()
    render()
    return
  end
  rebuild()
  render()
  run({ "gopass", "ls", "--flat" }, function(result, ok)
    if token ~= refresh_token or not open then return end
    loading = false
    if not ok then
      secrets, load_failed = {}, true
    else
      local list = {}
      for _, name in ipairs(model.parse_list(result.stdout)) do list[#list + 1] = model.secret_item(name) end
      table.sort(list, function(a, b) return a.title < b.title end)
      secrets = list
    end
    rebuild()
    if pending_select ~= nil and source == "secret" then
      local target = "secret:" .. pending_select
      for i, item in ipairs(visible) do
        if item.id == target then selected = i break end
      end
      pending_select = nil
    end
    render()
    if source == "secret" then load_entry(selected_item()) end
  end)
end

request_delete = function(name)
  if delete_busy then return end
  if pending_delete ~= name then
    pending_delete = name
    render()
    return
  end
  delete_busy = true
  run({ "gopass", "rm", "-f", name }, function(result, ok)
    delete_busy = false
    if not ok then
      notify_error(tr("notify.delete_failed"), tr("notify.delete_failed_body", { name = name, error = err_text(result) }))
      render()
      return
    end
    pending_delete = nil
    noctalia.notify(tr("panel.title"), tr("panel.deleted_secret", { name = name }))
    refresh()
  end)
end

function onOpen(context)
  open = true
  input_key = input_key + 1
  source = "clip"
  query = type(context) == "string" and context or ""
  visible = {}
  delete_busy = false
  reset_selection()
  reset_create()
  clips = normalize_history(noctalia.state.get("history"))
  refresh()
end

function onClose()
  open = false
  reset_field()
  reset_create()
  hide_reveal()
end

local function move(delta)
  if #visible == 0 then return end
  clicked = nil
  hide_reveal(false)
  reset_field()
  selected = math.min(math.max(selected + delta, 1), #visible)
  render()
  load_entry(selected_item())
end

function onKey(chord, pressed)
  if pressed == false or pressed == "false" then return end
  if create.open then
    if chord == "Ctrl+n" then cancel_create() end
    return
  end
  if field.open and (chord == "Up" or chord == "Down") then
    return
  end
  if chord == "Up" then
    move(-1)
  elseif chord == "Down" then
    move(1)
  elseif chord == "Ctrl+Return" then
    activate_current("type")
  elseif chord == "Ctrl+d" then
    delete_current()
  elseif chord == "Ctrl+p" then
    toggle_pin()
  elseif chord == "Ctrl+n" then
    open_create()
  elseif chord == "Ctrl+1" then
    show_source("clip")
  elseif chord == "Ctrl+2" then
    show_source("secret")
  end
end

function onRefresh() refresh() end
function onIpc(event, _payload)
  if event == "refresh" then refresh() end
end

noctalia.state.watch("history", function(value)
  clips = normalize_history(value)
  if open then
    rebuild()
    render()
  end
end)
