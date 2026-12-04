--!nonstrict
-- icons.luau - a Tabler glyph for a menu label, picked from its words
--
-- Two-word phrases win over single words ("New Private Window" -> spy, not
-- the "new" icon), then the leftmost known word. Lookups are table hits on
-- the label's words, memoized per label: Noctalia meters callbacks at every
-- Luau loop back-edge and pattern step, and a long menu (bookmarks, recent
-- files) renders hundreds of rows.

local M = {}

local PHRASES = {
    ["private window"] = "spy", ["incognito window"] = "spy",
    ["new tab"] = "browser-plus", ["new window"] = "app-window",
    ["new folder"] = "folder-plus", ["new file"] = "file-plus",
    ["open location"] = "link", ["open url"] = "link",
    ["open file"] = "folder-open", ["open folder"] = "folder-open",
    ["close tab"] = "x", ["close window"] = "x",
    ["save as"] = "device-floppy", ["select all"] = "select-all",
    ["zoom in"] = "zoom-in", ["zoom out"] = "zoom-out",
    ["actual size"] = "zoom-reset", ["reset zoom"] = "zoom-reset",
    ["full screen"] = "maximize", ["enter full"] = "maximize",
    ["keyboard shortcuts"] = "keyboard", ["log out"] = "logout",
    ["sign out"] = "logout", ["get info"] = "info-circle",
    ["page source"] = "code", ["find again"] = "search",
    ["next tab"] = "arrow-right", ["previous tab"] = "arrow-left",
    ["picture in"] = "picture-in-picture",
    -- browser developer tools
    ["browser tools"] = "tools", ["style editor"] = "palette",
    ["storage inspector"] = "database", ["responsive design"] = "devices",
    ["task manager"] = "activity",
    ["unicode input"] = "keyboard", ["bring all"] = "stack-front",
    ["as icons"] = "layout-grid", ["as list"] = "list",
    ["as columns"] = "layout-columns",
    ["shut down"] = "power", ["power off"] = "power",
    ["clear formatting"] = "clear-formatting", ["member list"] = "users",
    ["incoming call"] = "phone-incoming", ["quick switcher"] = "arrows-exchange",
    ["as read"] = "checks", ["as unread"] = "mail",
}

local WORDS = {
    new = "file-plus", open = "folder-open", reopen = "history",
    recent = "history", history = "history", close = "x", quit = "power",
    exit = "power", save = "device-floppy", export = "file-export",
    import = "file-import", print = "printer", share = "share",
    send = "send", undo = "arrow-back-up", redo = "arrow-forward-up",
    cut = "cut", copy = "copy", paste = "clipboard", delete = "trash",
    remove = "trash", trash = "trash", find = "search", search = "search",
    replace = "replace", settings = "settings", preferences = "settings",
    options = "settings", configure = "settings", fullscreen = "maximize",
    reload = "refresh", refresh = "refresh", restart = "reload",
    relaunch = "reload", back = "arrow-left", forward = "arrow-right",
    home = "home", bookmark = "bookmark", bookmarks = "bookmark",
    download = "download", downloads = "download", upload = "upload",
    help = "help", documentation = "book", manual = "book",
    about = "info-circle", info = "info-circle", properties = "info-circle",
    minimize = "minimize", maximize = "maximize", zoom = "zoom-in",
    sidebar = "layout-sidebar", toolbar = "layout-navbar",
    toolbars = "layout-navbar", caret = "cursor-text",
    inspector = "zoom-code", console = "terminal-2", debugger = "bug",
    debugging = "bug", network = "network", performance = "gauge",
    eyedropper = "color-picker", toolbox = "tools",
    troubleshoot = "first-aid-kit", troubleshooting = "stethoscope",
    emoji = "mood-smile", suspend = "zzz", sleep = "zzz", hibernate = "zzz",
    shutdown = "power", poweroff = "power",
    server = "server", servers = "server", group = "users-group",
    groups = "users-group", message = "message", messages = "messages",
    chat = "messages", chats = "messages",
    strikethrough = "strikethrough", monospace = "code", spoiler = "eye-off",
    quote = "quote", folder = "folder", folders = "folder",
    italics = "italic", comment = "message-dots", comments = "message-dots",
    checklist = "checklist", metadata = "tag", property = "tag", properties = "tag",
    pin = "pin", pins = "pin", pinned = "pin", mention = "at", mentions = "at",
    members = "users", deafen = "headphones-off", undeafen = "headphones-off",
    call = "phone", calls = "phone", voice = "headset", audio = "headset",
    gif = "gif", gifs = "gif", sticker = "sticker", stickers = "sticker",
    soundboard = "speakerphone", hotkey = "keyboard", hotkeys = "keyboard",
    keybind = "keyboard", keybinds = "keyboard",
    window = "app-window", windows = "app-window", tab = "browser",
    tabs = "browser", terminal = "terminal", split = "layout-columns",
    font = "typography", bold = "bold", italic = "italic",
    underline = "underline", shortcuts = "keyboard", keyboard = "keyboard",
    rename = "pencil", edit = "pencil", lock = "lock", logout = "logout",
    mute = "volume-off", play = "player-play", pause = "player-pause",
    stop = "player-stop", next = "player-track-next",
    previous = "player-track-prev", screenshot = "screenshot",
    developer = "code", inspect = "code", extensions = "puzzle",
    addons = "puzzle", plugins = "puzzle", report = "bug", bug = "bug",
    account = "user", profile = "user", profiles = "users",
    sync = "refresh", update = "download", updates = "download",
    view = "eye", show = "eye", hide = "eye-off", image = "photo",
    images = "photo", link = "link", links = "link", calendar = "calendar",
    mail = "mail", email = "mail", contacts = "address-book",
    clipboard = "clipboard", scrollback = "list", sort = "arrows-sort",
    filter = "filter",
}

local cache = {}

function M.forLabel(label)
    if label == nil or label == "" then return nil end
    local hit = cache[label]
    if hit ~= nil then return hit or nil end
    -- GTK/Qt mnemonics ("_File", "&Open") are not part of the word
    local words = {}
    for word in string.lower(label):gmatch("%a+") do
        words[#words + 1] = word
    end
    local glyph = nil
    for i = 1, #words - 1 do
        glyph = PHRASES[words[i] .. " " .. words[i + 1]]
        if glyph ~= nil then break end
    end
    if glyph == nil then
        for i = 1, #words do
            glyph = WORDS[words[i]]
            if glyph ~= nil then break end
        end
    end
    cache[label] = glyph or false
    return glyph
end

return M
