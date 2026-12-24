--!nonstrict
-- Shared theme palettes (4 glowing manhwa HUD presets + Native Noctalia) & pure-UI components.

local Theme = {}

Theme.PRESETS = {
    { id = "manhwa_cyan",   label = "Cyan",    accent = "#56EEFF" },
    { id = "shadow_violet", label = "Violet",  accent = "#C48AFF" },
    { id = "emerald",       label = "Emerald", accent = "#4CF5B8" },
    { id = "crimson",       label = "Crimson", accent = "#FF5C84" },
    { id = "noctalia",      label = "Native",  accent = "#A0B8D8" },
}

local PALETTES = {
    manhwa_cyan = {
        id = "manhwa_cyan",
        isManhwa = true,
        auraFill = "#00D8FF22",
        auraBorder = "#00E5FF66",
        bodyFill = "#062958EA",
        panelFill = "#062958EE",
        frameBorder = "#6CF4FF",
        cardFill = "#041B3BD9",
        cardFillStrong = "#05224AE6",
        cardBorder = "#2EDBFF66",
        inputFill = "#02132CEB",
        inputBorder = "#3BE0FF88",
        btnFill = "#06254FD9",
        btnBorder = "#35D6FF66",
        btnText = "#C8F3FF",
        btnPrimaryFill = "#0899DCEE",
        btnPrimaryBorder = "#8CF9FF",
        btnPrimaryText = "#FFFFFF",
        btnDangerFill = "#2C1026C8",
        btnDangerBorder = "#FF5E7E66",
        btnDangerText = "#FF8FA3",
        accent = "#56EEFF",
        accentBright = "#C4FDFF",
        accentSoft = "#00E0FF38",
        text = "#EBFBFF",
        textBright = "#FFFFFF",
        muted = "#8FD3F4",
        track = "#021530E6",
        xpFill = "#52F0FF",
        gold = "#FFE26A",
        success = "#5CFFB5",
        danger = "#FF6B84",
        radarAccent = "#00E0FF",
        radarWeb = "#56E8FF",
        radarText = "#FFFFFF",
        radarMuted = "#96DAF8",
        radius = 6,
        cardRadius = 4,
    },
    shadow_violet = {
        id = "shadow_violet",
        isManhwa = true,
        auraFill = "#A855FF24",
        auraBorder = "#C07CFF66",
        bodyFill = "#180F38EC",
        panelFill = "#180F38F0",
        frameBorder = "#C78BFF",
        cardFill = "#11092BD9",
        cardFillStrong = "#190E3CE8",
        cardBorder = "#A66BFF66",
        inputFill = "#0B061EEB",
        inputBorder = "#B37BFF88",
        btnFill = "#1D1142D9",
        btnBorder = "#9F6BFF66",
        btnText = "#E2CCFF",
        btnPrimaryFill = "#7C3AEDEE",
        btnPrimaryBorder = "#DEC0FF",
        btnPrimaryText = "#FFFFFF",
        btnDangerFill = "#331024C8",
        btnDangerBorder = "#FF5E7E66",
        btnDangerText = "#FF8FA3",
        accent = "#C48AFF",
        accentBright = "#EEDBFF",
        accentSoft = "#A855FF38",
        text = "#F6EEFF",
        textBright = "#FFFFFF",
        muted = "#B89CE0",
        track = "#0B0520E6",
        xpFill = "#BC7CFF",
        gold = "#FFE26A",
        success = "#5CFFB5",
        danger = "#FF6B84",
        radarAccent = "#B66BFF",
        radarWeb = "#B882FF",
        radarText = "#FFFFFF",
        radarMuted = "#C0A4E8",
        radius = 6,
        cardRadius = 4,
    },
    emerald = {
        id = "emerald",
        isManhwa = true,
        auraFill = "#10F0A020",
        auraBorder = "#3DF5B866",
        bodyFill = "#062D28EC",
        panelFill = "#062D28F0",
        frameBorder = "#5CF7C2",
        cardFill = "#041F1CD9",
        cardFillStrong = "#062925E8",
        cardBorder = "#2EE0A866",
        inputFill = "#021614EB",
        inputBorder = "#3CE8B288",
        btnFill = "#07302BD9",
        btnBorder = "#34DCA866",
        btnText = "#C8FFEE",
        btnPrimaryFill = "#0D9E72EE",
        btnPrimaryBorder = "#94FFE0",
        btnPrimaryText = "#FFFFFF",
        btnDangerFill = "#2E1120C8",
        btnDangerBorder = "#FF5E7E66",
        btnDangerText = "#FF8FA3",
        accent = "#4CF5B8",
        accentBright = "#C4FFEA",
        accentSoft = "#10F0A038",
        text = "#ECFFF8",
        textBright = "#FFFFFF",
        muted = "#8CD6BE",
        track = "#021816E6",
        xpFill = "#42F5B3",
        gold = "#FFE26A",
        success = "#6CFFB8",
        danger = "#FF6B84",
        radarAccent = "#26F0A8",
        radarWeb = "#4CF0B8",
        radarText = "#FFFFFF",
        radarMuted = "#94DAC2",
        radius = 6,
        cardRadius = 4,
    },
    crimson = {
        id = "crimson",
        isManhwa = true,
        auraFill = "#FF386424",
        auraBorder = "#FF5C8066",
        bodyFill = "#2A0B18EC",
        panelFill = "#2A0B18F0",
        frameBorder = "#FF6E90",
        cardFill = "#1C0711D9",
        cardFillStrong = "#260A17E8",
        cardBorder = "#FF4D7766",
        inputFill = "#14040CEB",
        inputBorder = "#FF5E8488",
        btnFill = "#300E1ED9",
        btnBorder = "#FF547C66",
        btnText = "#FFD0DC",
        btnPrimaryFill = "#C91C4AEE",
        btnPrimaryBorder = "#FFA8BE",
        btnPrimaryText = "#FFFFFF",
        btnDangerFill = "#3D0A18C8",
        btnDangerBorder = "#FF5E7E88",
        btnDangerText = "#FF9EB5",
        accent = "#FF6B8E",
        accentBright = "#FFD4DF",
        accentSoft = "#FF386438",
        text = "#FFF0F4",
        textBright = "#FFFFFF",
        muted = "#E09EB0",
        track = "#16050DE6",
        xpFill = "#FF5C84",
        gold = "#FFE26A",
        success = "#5CFFB5",
        danger = "#FF6B84",
        radarAccent = "#FF4772",
        radarWeb = "#FF6E90",
        radarText = "#FFFFFF",
        radarMuted = "#E2A2B4",
        radius = 6,
        cardRadius = 4,
    },
    noctalia = {
        id = "noctalia",
        isManhwa = false,
        auraFill = "primary/0.12",
        auraBorder = "primary/0.42",
        bodyFill = "surface/0.95",
        panelFill = "surface/0.92",
        frameBorder = "primary",
        cardFill = "surface_container/0.48",
        cardFillStrong = "surface_container/0.72",
        cardBorder = "primary/0.32",
        inputFill = "surface/0.85",
        inputBorder = "primary/0.50",
        btnFill = "surface_container/0.80",
        btnBorder = "outline_variant",
        btnText = "on_surface",
        btnPrimaryFill = "primary",
        btnPrimaryBorder = "primary",
        btnPrimaryText = "on_primary",
        btnDangerFill = "error/0.18",
        btnDangerBorder = "error/0.55",
        btnDangerText = "error",
        accent = "primary",
        accentBright = "primary",
        accentSoft = "primary/0.20",
        text = "on_surface",
        textBright = "on_surface",
        muted = "on_surface_variant",
        track = "surface_container",
        xpFill = "primary",
        gold = "tertiary",
        success = "primary",
        danger = "error",
        radius = 8,
        cardRadius = 6,
    },
}

function Theme.get(stateOrMode)
    local mode = nil
    if type(stateOrMode) == "table" then
        mode = stateOrMode.theme
    elseif type(stateOrMode) == "string" then
        mode = stateOrMode
    end
    if not mode or not PALETTES[mode] then
        mode = "manhwa_cyan"
    end
    return PALETTES[mode]
end

-- 5-tier GitHub-style consistency heatmap color ramps per HUD theme preset (0=empty .. 4=peak)
local HEATMAP_RAMPS = {
    manhwa_cyan   = { "#031834C8", "#07457AD9", "#0874B8E6", "#0BB0F0F2", "#6CF6FFFF" },
    shadow_violet = { "#0E0824C8", "#2E1666D9", "#5524A8E6", "#883EEBF2", "#CFA0FFFF" },
    emerald       = { "#031A17C8", "#074A3ED9", "#0A7D65E6", "#14B88CF2", "#6BFFCBFF" },
    crimson       = { "#18060EC8", "#4C1026D9", "#82183DE6", "#C42454F2", "#FF7298FF" },
    noctalia      = { "surface_container/0.34", "primary/0.26", "primary/0.50", "primary/0.76", "primary" },
}

function Theme.heatmapColors(t)
    return HEATMAP_RAMPS[t and t.id or "manhwa_cyan"] or HEATMAP_RAMPS.manhwa_cyan
end

-- Distinct 8-tier Rank color scheme (E -> SSS)
local RANK_STYLES = {
    E   = { text = "#B8D0E4", border = "#7BA4C4AA", fill = "#142A44D9", activeFill = "#3A5A78EE", activeBorder = "#D2E6F7", aura = "#7BA4C455" },
    D   = { text = "#5CF2C2", border = "#3CE0AEBB", fill = "#0A3A38D9", activeFill = "#128C72EE", activeBorder = "#8CFFE0", aura = "#3CE0AE66" },
    C   = { text = "#4DD6FF", border = "#4DD6FFCC", fill = "#083862D9", activeFill = "#0A8AD6EE", activeBorder = "#9CEBFF", aura = "#4DD6FF66" },
    B   = { text = "#94ACFF", border = "#7C98FFCC", fill = "#182564D9", activeFill = "#3D55C9EE", activeBorder = "#C2D0FF", aura = "#7C98FF66" },
    A   = { text = "#D694FF", border = "#C778FFDD", fill = "#341862D9", activeFill = "#7C36C9EE", activeBorder = "#EBC4FF", aura = "#C778FF66" },
    S   = { text = "#FFE05C", border = "#FFD43BEE", fill = "#4A3408D9", activeFill = "#B8840EEE", activeBorder = "#FFF099", aura = "#FFD43B66" },
    SS  = { text = "#FF9A47", border = "#FF8C2EEE", fill = "#522108D9", activeFill = "#C95512EE", activeBorder = "#FFC085", aura = "#FF8C2E66" },
    SSS = { text = "#FF5C84", border = "#FF4D79FF", fill = "#560D26E6", activeFill = "#C91A48EE", activeBorder = "#FF9EB8", aura = "#FF4D7977" },
}

function Theme.rankStyle(rank)
    return RANK_STYLES[rank] or RANK_STYLES.E
end

function Theme.rankPill(t, rank, labelText, compact)
    local rs = Theme.rankStyle(rank)
    return ui.column({
        fill = rs.fill,
        border = rs.border,
        borderWidth = 1,
        radius = t.cardRadius,
        paddingH = compact and 6 or 8,
        paddingV = compact and 2 or 3,
        align = "center",
        justify = "center",
    }, {
        ui.label({
            text = labelText or (tostring(rank) .. "-RANK"),
            fontSize = compact and 10 or 11,
            fontWeight = "bold",
            color = rs.text,
        }),
    })
end

function Theme.accentRail(t, alignRight)
    local dashes = {
        ui.box({ width = 10, height = 3, fill = t.accentBright, radius = 1 }),
        ui.box({ width = 7,  height = 3, fill = t.accent,       radius = 1 }),
        ui.box({ width = 5,  height = 3, fill = t.accent,       radius = 1 }),
    }
    local line = ui.box({ flexGrow = 1, height = 2, fill = t.accent, radius = 1 })

    if alignRight then
        return ui.row({ gap = 5, align = "center" }, { line, dashes[1], dashes[2], dashes[3] })
    end
    return ui.row({ gap = 5, align = "center" }, { dashes[3], dashes[2], dashes[1], line })
end

function Theme.button(t, opts)
    opts = opts or {}
    local variant = opts.variant or "default"
    local disabled = opts.disabled == true

    local fill = t.btnFill
    local border = t.btnBorder
    local borderWidth = 1
    local textColor = t.btnText
    local fontWeight = opts.fontWeight or "bold"

    if variant == "primary" then
        fill = opts.customFill or t.btnPrimaryFill
        border = opts.customBorder or t.btnPrimaryBorder
        borderWidth = 1.5
        textColor = opts.customText or t.btnPrimaryText
    elseif variant == "danger" then
        fill = opts.customFill or t.btnDangerFill
        border = opts.customBorder or t.btnDangerBorder
        textColor = opts.customText or t.btnDangerText
    else
        if opts.customFill then fill = opts.customFill end
        if opts.customBorder then border = opts.customBorder end
        if opts.customText then textColor = opts.customText end
    end

    local padH = opts.width and 0 or (opts.paddingH or (opts.compact and 6 or 10))
    local padV = opts.height and 0 or (opts.paddingV or (opts.compact and 5 or 7))

    local boxProps = {
        fill = fill,
        border = border,
        borderWidth = borderWidth,
        radius = t.cardRadius,
        paddingH = padH,
        paddingV = padV,
        align = "center",
        justify = "center",
    }
    if not disabled and opts.onClick then boxProps.onClick = opts.onClick end
    if disabled then boxProps.opacity = 0.35 end
    if opts.key then boxProps.key = opts.key end
    if opts.flexGrow then boxProps.flexGrow = opts.flexGrow end
    if opts.width then boxProps.width = opts.width end
    if opts.height then boxProps.height = opts.height end
    if opts.minWidth then boxProps.minWidth = opts.minWidth end
    if opts.tooltip then boxProps.tooltip = opts.tooltip end

    local contentNode
    if opts.glyph then
        contentNode = ui.glyph({
            name = opts.glyph,
            size = opts.glyphSize or 14,
            color = textColor,
        })
    else
        contentNode = ui.label({
            text = opts.text or "",
            fontSize = opts.fontSize or 12,
            fontWeight = fontWeight,
            color = textColor,
        })
    end

    return ui.column(boxProps, { contentNode })
end

function Theme.input(t, props)
    props = props or {}
    local innerProps = {}
    for k, v in pairs(props) do
        if k ~= "flexGrow" and k ~= "width" then
            innerProps[k] = v
        end
    end
    innerProps.frameVisible = false

    local wrapProps = {
        fill = t.inputFill,
        border = t.inputBorder,
        borderWidth = 1,
        radius = t.cardRadius,
        paddingH = 10,
        paddingV = 6,
    }
    if props.flexGrow then wrapProps.flexGrow = props.flexGrow end
    if props.width then wrapProps.width = props.width end

    return ui.column(wrapProps, {
        ui.input(innerProps),
    })
end

local function firstInitial(name)
    local s = tostring(name or "P")
    local ch = string.match(s, "[%w]")
    return string.upper(ch or "P")
end

function Theme.avatar(t, opts)
    opts = opts or {}
    local size = opts.size or 48
    local shape = (opts.shape == "circle") and "circle" or "square"
    local radius = (shape == "circle") and math.floor(size / 2) or 8
    local rs = Theme.rankStyle(opts.rank or "E")
    local hasImg = type(opts.avatarPath) == "string" and opts.avatarPath ~= ""
    local innerSize = math.max(16, size - 4)
    local innerRadius = (shape == "circle") and math.floor(innerSize / 2) or math.max(2, radius - 2)

    local frameProps = {
        width = size,
        height = size,
        radius = radius,
        fill = hasImg and t.cardFill or rs.fill,
        border = opts.border or rs.border,
        borderWidth = 1.5,
        align = "center",
        justify = "center",
        clip = true,
    }
    if opts.key then frameProps.key = opts.key end
    if opts.onClick then frameProps.onClick = opts.onClick end
    if opts.tooltip then frameProps.tooltip = opts.tooltip end

    local inner
    if hasImg then
        inner = ui.image({
            path = opts.avatarPath,
            width = innerSize,
            height = innerSize,
            radius = innerRadius,
            fit = "cover",
        })
    else
        inner = ui.label({
            text = firstInitial(opts.playerName),
            fontSize = math.floor(size * 0.42),
            fontWeight = "bold",
            color = rs.text,
        })
    end

    return ui.column(frameProps, { inner })
end

function Theme.wrapFrame(t, opts, children)
    opts = opts or {}
    local padH = opts.paddingH or 16
    local padV = opts.paddingV or 14
    local gap = opts.gap or 10

    local framedChildren = {}
    if opts.showRails ~= false then
        table.insert(framedChildren, Theme.accentRail(t, true))
    end
    for _, ch in ipairs(children) do
        table.insert(framedChildren, ch)
    end
    if opts.showRails ~= false then
        table.insert(framedChildren, Theme.accentRail(t, false))
    end

    local innerProps = {
        fill = opts.isPanel and t.panelFill or t.bodyFill,
        border = opts.borderColor or t.frameBorder,
        borderWidth = opts.borderWidth or 2,
        radius = t.radius,
        paddingH = padH,
        paddingV = padV,
        gap = gap,
        flexGrow = 1,
    }
    if opts.align then innerProps.align = opts.align end
    if opts.justify then innerProps.justify = opts.justify end

    local outerProps = {
        fill = t.auraFill,
        border = opts.auraColor or t.auraBorder,
        borderWidth = 1,
        radius = t.radius + 3,
        padding = 3,
    }
    if opts.width then outerProps.width = opts.width end
    if opts.height then
        outerProps.height = opts.height
        innerProps.height = opts.height - 8
    end

    return ui.column(outerProps, {
        ui.column(innerProps, framedChildren),
    })
end

return Theme
