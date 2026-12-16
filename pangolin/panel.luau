--!nonstrict
-- Pangolin attached popout panel (400x540): connection controls, private aliases,
-- site peers, and standalone CLI tunnel configuration.

local STATE_KEY = "pangolin.snapshot"
local COMMAND_KEY = "pangolin.cmd"
local RESULT_KEY = "pangolin.result"

local MAX_LABEL_CHIPS = 4

local snapshot = noctalia.state.get(STATE_KEY) or {
  installed = false,
  desktopClientInstalled = false,
  available = false,
  loading = true,
  busy = false,
  connected = false,
  registered = false,
  terminated = false,
  loggedIn = false,
  version = "",
  agent = "",
  isDesktopAgent = false,
  orgId = "",
  userEmail = "",
  dashboardUrl = "",
  ipv4 = "",
  ipv4Addresses = {},
  dnsServers = {},
  routes = {},
  mtu = 0,
  peers = {},
  onlineCount = 0,
  peerCount = 0,
  aliases = {},
  aliasCount = 0,
  clientConfig = {
    loaded = false,
    orgId = "",
    serverSettings = "none",
    items = {},
    hasOrgOverrides = false,
  },
  error = "",
  updatedAt = 0,
  revision = 0,
}

local tab = "resources" -- "resources" | "sites" | "config"
local configScope = "global" -- "global" | "org" | "" (invalidated; requires explicit selection)
local configOrgId = ""
local configScopeNotice = false
local filterText = ""
local filterKey = 0
local configInputRev = 0
local lastConfigSig = ""
local mtuDraft = "1280"
local upstreamDnsDraft = ""
local matchDomainsDraft = ""
local requestCounter = 0
local feedback = ""
local feedbackError = false
local showCloseButton = true
local panelOpen = false

local render

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function nextRequestId()
  requestCounter += 1
  return `panel-{requestCounter}`
end

local function send(action, values)
  local command = { action = action, requestId = nextRequestId() }
  if type(values) == "table" then
    for k, v in pairs(values) do
      command[k] = v
    end
  end
  noctalia.state.set(COMMAND_KEY, command)
  return command.requestId
end

local function lower(s)
  return string.lower(tostring(s or ""))
end

local function currentOrgId()
  if type(snapshot.orgId) ~= "string" then
    return ""
  end
  return noctalia.string.trim(snapshot.orgId)
end

local function hasValidSelectedScope()
  if configScope == "global" then
    return true
  end
  if configScope == "org" then
    local activeOrg = currentOrgId()
    return activeOrg ~= "" and configOrgId ~= "" and configOrgId == activeOrg
  end
  return false
end

local function cfgItem(key)
  local cfg = snapshot.clientConfig
  if type(cfg) == "table" and type(cfg.items) == "table" and type(cfg.items[key]) == "table" then
    return cfg.items[key]
  end
  return {
    key = key,
    effective = "",
    source = "default",
    serverManaged = false,
  }
end

local function resetConfigDraftsFromSnapshot(force)
  local cfg = snapshot.clientConfig
  local activeOrg = currentOrgId()
  if type(cfg) ~= "table" or not cfg.loaded then
    if force then
      lastConfigSig = ""
      mtuDraft = "1280"
      upstreamDnsDraft = ""
      matchDomainsDraft = ""
      configInputRev += 1
    end
    return
  end

  local cfgOrg = type(cfg.orgId) == "string" and noctalia.string.trim(cfg.orgId) or ""
  local cfgStaleForOrg = activeOrg ~= "" and cfgOrg ~= "" and cfgOrg ~= activeOrg
  if cfgStaleForOrg then
    if force then
      lastConfigSig = ""
      mtuDraft = "1280"
      upstreamDnsDraft = ""
      matchDomainsDraft = ""
      configInputRev += 1
    end
    return
  end

  local mtuVal = cfgItem("up.mtu").effective
  if mtuVal == "" then
    mtuVal = "1280"
  end
  local upstreamVal = cfgItem("up.upstream_dns").effective
  local matchVal = cfgItem("up.match_domains_dns").effective

  local sig = `{activeOrg}|{cfgOrg}|{mtuVal}|{upstreamVal}|{matchVal}`
  if force or sig ~= lastConfigSig then
    lastConfigSig = sig
    mtuDraft = mtuVal
    upstreamDnsDraft = upstreamVal
    matchDomainsDraft = matchVal
    configInputRev += 1
  end
end

local function syncConfigDrafts()
  resetConfigDraftsFromSnapshot(false)
end

local function reconcileConfigScope()
  local activeOrg = currentOrgId()
  if configScope == "org" then
    if activeOrg == "" or configOrgId == "" or configOrgId ~= activeOrg then
      configScope = ""
      configOrgId = ""
      configScopeNotice = true
      resetConfigDraftsFromSnapshot(true)
    end
  elseif configOrgId ~= "" then
    configOrgId = ""
  end
end

local function sendConfigSet(keyName, value)
  reconcileConfigScope()
  if configScope == "global" then
    send("config_set", {
      key = keyName,
      value = value,
      scope = "global",
    })
    return
  end
  if configScope == "org" and configOrgId ~= "" and configOrgId == currentOrgId() then
    send("config_set", {
      key = keyName,
      value = value,
      scope = "org",
      orgId = configOrgId,
    })
    return
  end
  configScopeNotice = true
  feedback = tr("panel.config.scope_reselect")
  feedbackError = true
  if panelOpen then
    render()
  end
end

local function haystackContains(needle, parts)
  if needle == "" then
    return true
  end
  for _, part in ipairs(parts) do
    local p = lower(part)
    if p ~= "" and p:find(needle, 1, true) ~= nil then
      return true
    end
  end
  return false
end

local function matchesAliasFilter(alias)
  local q = noctalia.string.trim(filterText)
  if q == "" then
    return true
  end
  local parts = { alias.host }
  if type(alias.labels) == "table" then
    for _, label in ipairs(alias.labels) do
      table.insert(parts, label)
    end
  end
  for raw in q:gmatch("%S+") do
    local neg = false
    local term = raw
    if term:sub(1, 1) == "!" then
      neg = true
      term = term:sub(2)
    end
    term = lower(term)
    if term ~= "" then
      local hit = haystackContains(term, parts)
      if neg then
        if hit then
          return false
        end
      else
        if not hit then
          return false
        end
      end
    end
  end
  return true
end

local function badgePill(text, bgRole, fgRole)
  return ui.row({
    fill = bgRole,
    radius = 6,
    paddingH = 7,
    paddingV = 2,
    align = "center",
  }, {
    ui.label({
      text = text,
      fontSize = 10,
      fontWeight = "medium",
      color = fgRole,
      maxLines = 1,
    }),
  })
end

local function sourceBadge(source)
  if source == "server" then
    return badgePill(tr("panel.config.source_server"), "primary_container", "on_primary_container")
  elseif source == "org" then
    return badgePill(tr("panel.config.source_org"), "surface_container_high", "on_surface")
  elseif source == "global" then
    return badgePill(tr("panel.config.source_global"), "surface_container_high", "on_surface_variant")
  end
  return nil
end

local function headerSection()
  local statusPill
  if not snapshot.installed then
    statusPill = badgePill(tr("tooltip.missing"), "error_container", "on_error_container")
  elseif snapshot.busy then
    statusPill = badgePill(tr("panel.busy"), "surface_container_high", "on_surface_variant")
  elseif snapshot.connected then
    statusPill = badgePill(tr("panel.connected"), "primary_container", "on_primary_container")
  else
    statusPill = badgePill(tr("panel.disconnected"), "surface_container_high", "on_surface_variant")
  end

  local rowChildren = {
    ui.image({
      path = noctalia.isDarkMode() and "icons/pangolin-dark.svg" or "icons/pangolin-light.svg",
      width = 18,
      height = 18,
      fit = "contain",
      opacity = snapshot.connected and 1 or 0.7,
    }),
    ui.label({
      text = tr("title"),
      fontSize = 15,
      fontWeight = "bold",
      color = "on_surface",
    }),
    statusPill,
    ui.spacer({ flexGrow = 1 }),
    ui.button({
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("actions.refresh"),
      onClick = "onRefresh",
    }),
    ui.button({
      glyph = "settings",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("actions.settings"),
      onClick = "onSettings",
    }),
  }

  if showCloseButton then
    table.insert(rowChildren, ui.button({
      glyph = "close",
      variant = "ghost",
      controlSize = "sm",
      onClick = "onCloseClicked",
    }))
  end

  return ui.row({ gap = 6, align = "center" }, rowChildren)
end

local function connectionCard()
  if not snapshot.installed then
    return ui.column({
      gap = 6,
      padding = 10,
      fill = "surface_container",
      radius = 10,
      border = "outline_variant",
      borderWidth = 1,
    }, {
      ui.row({ gap = 8, align = "center" }, {
        ui.glyph({ name = "alert-triangle", size = 18, color = "error" }),
        ui.label({ text = tr("panel.missing_title"), fontWeight = "bold", color = "error", flexGrow = 1 }),
      }),
      ui.label({
        text = tr("panel.missing_body"),
        fontSize = 11,
        color = "on_surface_variant",
        maxLines = 3,
      }),
    })
  end

  if not snapshot.loggedIn and not snapshot.connected and not snapshot.loading then
    local isCompanion = snapshot.companionMode == true
    local headerChildren = {
      ui.glyph({ name = "user-plus", size = 18, color = "primary" }),
      ui.label({ text = tr("panel.logged_out_title"), fontWeight = "bold", flexGrow = 1 }),
    }
    if isCompanion then
      table.insert(headerChildren, badgePill(tr("panel.agent_desktop"), "surface_container_high", "on_surface"))
    end

    local cardItems = {
      ui.row({ gap = 8, align = "center" }, headerChildren),
      ui.label({
        text = isCompanion and tr("panel.companion_logged_out_body") or tr("panel.logged_out_body"),
        fontSize = 11,
        color = "on_surface_variant",
        maxLines = 4,
      }),
    }

    if isCompanion then
      if snapshot.desktopClientInstalled then
        table.insert(cardItems, ui.row({ gap = 6 }, {
          ui.button({
            text = tr("actions.open_client"),
            glyph = "external-link",
            variant = "primary",
            controlSize = "sm",
            onClick = "onOpenDesktopClient",
          }),
        }))
      end
    else
      table.insert(cardItems, ui.row({ gap = 6 }, {
        ui.button({
          text = tr("actions.login"),
          glyph = "terminal-2",
          variant = "primary",
          controlSize = "sm",
          onClick = "onLogin",
        }),
      }))
    end

    return ui.column({
      gap = 8,
      padding = 10,
      fill = "surface_container",
      radius = 10,
      border = "outline_variant",
      borderWidth = 1,
    }, cardItems)
  end

  local titleText = snapshot.orgId ~= "" and snapshot.orgId or tr("title")
  local subtitleText = snapshot.userEmail
  if subtitleText == "" then
    if snapshot.loading then
      subtitleText = tr("panel.loading")
    elseif snapshot.connected then
      subtitleText = tr("panel.connected")
    else
      subtitleText = tr("panel.disconnected")
    end
  end

  local topChildren = {
    ui.column({ flexGrow = 1, gap = 1 }, {
      ui.label({ text = titleText, fontWeight = "bold", fontSize = 13, maxLines = 1 }),
      ui.label({ text = subtitleText, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
  }

  if snapshot.agent ~= "" then
    if snapshot.isDesktopAgent then
      table.insert(topChildren, badgePill(tr("panel.agent_desktop"), "surface_container_high", "on_surface"))
    else
      table.insert(topChildren, badgePill(tr("panel.agent_cli"), "surface_container_high", "on_surface_variant"))
    end
  end

  table.insert(topChildren, ui.toggle({
    checked = snapshot.connected == true,
    enabled = not snapshot.busy and not snapshot.loading,
    onChange = "onToggleConnection",
  }))

  local cardChildren = {
    ui.row({ gap = 8, align = "center" }, topChildren),
  }

  local metaChildren = {}
  if snapshot.ipv4 ~= "" then
    table.insert(metaChildren, ui.row({
      gap = 4,
      paddingH = 7,
      paddingV = 3,
      fill = "surface_container_low",
      radius = 6,
      border = "outline_variant",
      borderWidth = 1,
      align = "center",
      tooltip = tr("actions.copy_ip"),
      onClick = "onCopyTunnelIp",
    }, {
      ui.glyph({ name = "copy", size = 11, color = "on_surface_variant" }),
      ui.label({ text = snapshot.ipv4, fontSize = 11, fontWeight = "medium", color = "on_surface" }),
    }))
  end

  if type(snapshot.dnsServers) == "table" and #snapshot.dnsServers > 0 then
    table.insert(metaChildren, ui.label({
      text = `{tr("panel.dns_label")} {snapshot.dnsServers[1]}`,
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 1,
    }))
  end

  if (tonumber(snapshot.mtu) or 0) > 0 then
    table.insert(metaChildren, ui.label({
      text = `{tr("panel.mtu_label")} {tostring(snapshot.mtu)}`,
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 1,
    }))
  end

  if #metaChildren > 0 then
    table.insert(cardChildren, ui.row({ gap = 8, align = "center" }, metaChildren))
  end

  if snapshot.isDesktopAgent and snapshot.connected then
    local desktopRow = {
      ui.label({
        text = tr("panel.desktop_hint"),
        fontSize = 10,
        color = "on_surface_variant",
        flexGrow = 1,
        maxLines = 2,
      }),
    }
    if snapshot.desktopClientInstalled then
      table.insert(desktopRow, ui.button({
        key = "open-desktop-client",
        text = tr("actions.open_client"),
        glyph = "external-link",
        variant = "outline",
        controlSize = "sm",
        onClick = "onOpenDesktopClient",
      }))
    end
    table.insert(cardChildren, ui.row({ gap = 8, align = "center" }, desktopRow))
  end

  if type(snapshot.error) == "string" and snapshot.error ~= "" then
    table.insert(cardChildren, ui.label({
      text = snapshot.error,
      fontSize = 11,
      color = "error",
      maxLines = 2,
    }))
  end

  return ui.column({
    gap = 6,
    padding = 10,
    fill = "surface_container",
    radius = 10,
    border = "outline_variant",
    borderWidth = 1,
  }, cardChildren)
end

local function emptyState(glyphName, message)
  return ui.column({
    key = "empty-" .. tab,
    align = "center",
    justify = "center",
    padding = 20,
    gap = 6,
    flexGrow = 1,
  }, {
    ui.glyph({ name = glyphName, size = 28, color = "on_surface_variant" }),
    ui.label({
      text = message,
      fontSize = 12,
      color = "on_surface_variant",
      textAlign = "center",
      maxLines = 3,
    }),
  })
end

local function aliasRow(alias)
  local host = alias.host
  local children = {
    ui.row({ gap = 4, align = "center" }, {
      ui.label({
        text = host,
        fontSize = 12,
        fontWeight = "medium",
        color = "on_surface",
        flexGrow = 1,
        maxLines = 1,
      }),
      ui.button({
        key = "copy-" .. host,
        glyph = "copy",
        variant = "ghost",
        controlSize = "sm",
        tooltip = tr("actions.copy_host"),
        onClick = function()
          send("copy", { text = host })
        end,
      }),
      ui.button({
        key = "open-" .. host,
        glyph = "external-link",
        variant = "ghost",
        controlSize = "sm",
        tooltip = tr("actions.open_https"),
        onClick = function()
          send("open_https", { host = host })
        end,
      }),
      ui.button({
        key = "ssh-" .. host,
        glyph = "terminal-2",
        variant = "ghost",
        controlSize = "sm",
        tooltip = tr("actions.ssh"),
        onClick = function()
          send("ssh", { host = host })
        end,
      }),
    }),
  }

  local labels = alias.labels
  if type(labels) == "table" and #labels > 0 then
    local chips = {}
    local limit = math.min(#labels, MAX_LABEL_CHIPS)
    for i = 1, limit do
      table.insert(chips, ui.row({
        fill = "surface_container_high",
        radius = 4,
        paddingH = 6,
        paddingV = 1,
      }, {
        ui.label({
          text = labels[i],
          fontSize = 10,
          color = "on_surface_variant",
          maxLines = 1,
        }),
      }))
    end
    if #labels > MAX_LABEL_CHIPS then
      table.insert(chips, ui.label({
        text = `+{#labels - MAX_LABEL_CHIPS}`,
        fontSize = 10,
        color = "on_surface_variant",
      }))
    end
    table.insert(children, ui.row({ gap = 4, align = "center" }, chips))
  end

  return ui.column({
    key = "alias-" .. host,
    gap = 4,
    paddingH = 8,
    paddingV = 6,
    fill = "surface_container_low",
    radius = 8,
    border = "outline_variant",
    borderWidth = 1,
  }, children)
end

local function resourcesTabBody()
  local rows = {}
  local aliases = type(snapshot.aliases) == "table" and snapshot.aliases or {}
  for _, alias in ipairs(aliases) do
    if matchesAliasFilter(alias) then
      table.insert(rows, aliasRow(alias))
    end
  end

  local listNode
  if snapshot.loading and #aliases == 0 then
    listNode = emptyState("loader", tr("panel.loading"))
  elseif #aliases == 0 then
    listNode = emptyState("network", tr("panel.empty_aliases"))
  elseif #rows == 0 then
    listNode = emptyState("search", tr("panel.empty_filter"))
  else
    listNode = ui.column({ key = "aliases-list", gap = 6, align = "stretch" }, rows)
  end

  return ui.column({ key = "tab-resources", flexGrow = 1, gap = 8 }, {
    ui.row({ gap = 6, align = "center" }, {
      ui.input({
        key = `pangolin-filter-{filterKey}`,
        value = filterText,
        placeholder = tr("panel.filter_placeholder"),
        flexGrow = 1,
        controlSize = "sm",
        onChange = "onFilterChange",
      }),
      ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        visible = filterText ~= "",
        tooltip = tr("panel.clear_filter"),
        onClick = "onClearFilter",
      }),
    }),
    ui.scroll({
      key = "scroll-resources",
      flexGrow = 1,
      gap = 6,
      align = "stretch",
    }, { listNode }),
  })
end

local function peerCard(peer)
  local transportText
  local transportBg = "surface_container_high"
  local transportFg = "on_surface_variant"

  if not peer.connected then
    transportText = tr("panel.peer_offline")
  elseif peer.isLocal then
    transportText = tr("panel.peer_local")
    transportBg = "primary_container"
    transportFg = "on_primary_container"
  elseif peer.isRelay then
    transportText = tr("panel.peer_relay")
  else
    transportText = tr("panel.peer_direct")
    transportBg = "primary_container"
    transportFg = "on_primary_container"
  end

  local metaParts = {}
  if peer.endpoint ~= "" then
    table.insert(metaParts, peer.endpoint)
  end
  if peer.connected then
    local rtt = tonumber(peer.rtt) or 0
    if rtt > 0 then
      table.insert(metaParts, `{tostring(rtt)} ms`)
    end
  end

  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.box({
        width = 7,
        height = 7,
        radius = 4,
        fill = peer.connected and "primary" or "on_surface_variant",
      }),
      ui.label({
        text = peer.name,
        fontSize = 12,
        fontWeight = "medium",
        color = "on_surface",
        flexGrow = 1,
        maxLines = 1,
      }),
      badgePill(transportText, transportBg, transportFg),
    }),
  }

  if #metaParts > 0 then
    table.insert(children, ui.label({
      text = table.concat(metaParts, " · "),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 1,
    }))
  end

  return ui.column({
    key = "peer-" .. tostring(peer.id),
    gap = 4,
    paddingH = 8,
    paddingV = 6,
    fill = "surface_container_low",
    radius = 8,
    border = "outline_variant",
    borderWidth = 1,
  }, children)
end

local function networkSummaryCard()
  local routes = type(snapshot.routes) == "table" and snapshot.routes or {}
  local dnsServers = type(snapshot.dnsServers) == "table" and snapshot.dnsServers or {}
  local hasVersion = type(snapshot.version) == "string" and snapshot.version ~= ""

  if #routes == 0 and #dnsServers == 0 and not hasVersion then
    return nil
  end

  local rows = {
    ui.label({
      text = tr("panel.network_heading"),
      fontSize = 11,
      fontWeight = "semibold",
      color = "on_surface_variant",
    }),
  }

  if #routes > 0 then
    table.insert(rows, ui.row({ gap = 8, align = "start" }, {
      ui.label({ text = tr("panel.routes_label"), fontSize = 11, color = "on_surface_variant", width = 58 }),
      ui.label({ text = table.concat(routes, ", "), fontSize = 11, color = "on_surface", flexGrow = 1, maxLines = 3 }),
    }))
  end

  if #dnsServers > 0 then
    table.insert(rows, ui.row({ gap = 8, align = "start" }, {
      ui.label({ text = tr("panel.dns_label"), fontSize = 11, color = "on_surface_variant", width = 58 }),
      ui.label({ text = table.concat(dnsServers, ", "), fontSize = 11, color = "on_surface", flexGrow = 1, maxLines = 2 }),
    }))
  end

  if hasVersion then
    table.insert(rows, ui.row({ gap = 8, align = "start" }, {
      ui.label({ text = tr("panel.version_label"), fontSize = 11, color = "on_surface_variant", width = 58 }),
      ui.label({ text = `v{snapshot.version}`, fontSize = 11, color = "on_surface", flexGrow = 1, maxLines = 1 }),
    }))
  end

  return ui.column({
    key = "network-summary",
    gap = 4,
    paddingH = 8,
    paddingV = 7,
    fill = "surface_container",
    radius = 8,
    border = "outline_variant",
    borderWidth = 1,
  }, rows)
end

local function sitesTabBody()
  local rows = {}
  local peers = type(snapshot.peers) == "table" and snapshot.peers or {}
  for _, peer in ipairs(peers) do
    table.insert(rows, peerCard(peer))
  end

  local netCard = networkSummaryCard()
  if netCard ~= nil then
    table.insert(rows, netCard)
  end

  local content
  if snapshot.loading and #rows == 0 then
    content = emptyState("loader", tr("panel.loading"))
  elseif #rows == 0 then
    content = emptyState("world", tr("panel.empty_sites"))
  else
    content = ui.column({ key = "sites-list", gap = 6, align = "stretch" }, rows)
  end

  return ui.scroll({
    key = "scroll-sites",
    flexGrow = 1,
    gap = 6,
    align = "stretch",
  }, { content })
end

local function configToggleRow(keyName, titleText, descText)
  local item = cfgItem(keyName)
  local checked = item.effective == "true"
  local locked = item.serverManaged == true
  local busy = snapshot.busy == true
  local scopeReady = hasValidSelectedScope()

  local titleRow = {
    ui.label({
      text = titleText,
      fontSize = 12,
      fontWeight = "medium",
      color = "on_surface",
      flexGrow = 1,
      maxLines = 1,
    }),
  }
  local badge = sourceBadge(item.source)
  if badge ~= nil then
    table.insert(titleRow, badge)
  end

  return ui.row({
    key = "cfg-toggle-" .. keyName,
    gap = 8,
    align = "center",
  }, {
    ui.column({ flexGrow = 1, gap = 1 }, {
      ui.row({ gap = 6, align = "center" }, titleRow),
      ui.label({
        text = descText,
        fontSize = 10,
        color = "on_surface_variant",
        maxLines = 2,
      }),
    }),
    ui.toggle({
      key = "toggle-" .. keyName,
      checked = checked,
      enabled = not busy and not locked and scopeReady,
      onChange = function(val)
        sendConfigSet(keyName, val == "true")
      end,
    }),
  })
end

local function configInputRow(keyName, titleText, placeholderText, valueText, onChangeName, onSaveName)
  local item = cfgItem(keyName)
  local locked = item.serverManaged == true
  local busy = snapshot.busy == true
  local scopeReady = hasValidSelectedScope()

  local headerRow = {
    ui.label({
      text = titleText,
      fontSize = 11,
      fontWeight = "medium",
      color = "on_surface",
      flexGrow = 1,
      maxLines = 1,
    }),
  }
  local badge = sourceBadge(item.source)
  if badge ~= nil then
    table.insert(headerRow, badge)
  end

  return ui.column({ key = "cfg-input-" .. keyName, gap = 4 }, {
    ui.row({ gap = 6, align = "center" }, headerRow),
    ui.row({ gap = 6, align = "center" }, {
      ui.input({
        key = `cfg-{keyName}-{configInputRev}`,
        value = valueText,
        placeholder = placeholderText,
        flexGrow = 1,
        controlSize = "sm",
        enabled = not busy and not locked and scopeReady,
        onChange = onChangeName,
        onSubmit = onSaveName,
      }),
      ui.button({
        key = "save-" .. keyName,
        text = tr("actions.save"),
        variant = "outline",
        controlSize = "sm",
        enabled = not busy and not locked and scopeReady,
        onClick = onSaveName,
      }),
    }),
  })
end

local function configTabBody()
  if not snapshot.installed then
    return emptyState("alert-triangle", tr("panel.missing_body"))
  end

  if not snapshot.loggedIn and not snapshot.loading then
    return emptyState("user-plus", tr("panel.logged_out_body"))
  end

  local cfg = snapshot.clientConfig
  if type(cfg) ~= "table" or not cfg.loaded then
    return emptyState("loader", tr("panel.loading"))
  end

  reconcileConfigScope()
  local busy = snapshot.busy == true
  local activeOrg = currentOrgId()
  local hasOrg = activeOrg ~= ""
  local cfgOrg = type(cfg.orgId) == "string" and noctalia.string.trim(cfg.orgId) or ""
  if hasOrg and cfgOrg ~= "" and cfgOrg ~= activeOrg then
    return emptyState("loader", tr("panel.loading"))
  end
  local exitItem = cfgItem("up.exit_node_resource_id")
  local exitLabel = exitItem.effective ~= ""
    and tr("panel.config.exit_active", { id = exitItem.effective })
    or tr("actions.exit_node")

  local scopeButtons = {
    ui.label({
      text = tr("panel.config.scope_label"),
      fontSize = 11,
      color = "on_surface_variant",
      flexGrow = 1,
    }),
    ui.button({
      key = "scope-global",
      text = tr("panel.config.scope_global"),
      variant = configScope == "global" and "primary" or "ghost",
      controlSize = "sm",
      onClick = "onScopeGlobal",
    }),
  }
  if hasOrg then
    table.insert(scopeButtons, ui.button({
      key = "scope-org",
      text = tr("panel.config.scope_org"),
      variant = configScope == "org" and "primary" or "ghost",
      controlSize = "sm",
      onClick = "onScopeOrg",
    }))
  end

  local accountActions = {
    ui.button({
      key = "btn-select-org",
      text = tr("actions.switch_org"),
      glyph = "world",
      variant = "outline",
      controlSize = "sm",
      flexGrow = 1,
      enabled = not busy,
      onClick = "onSelectOrg",
    }),
    ui.button({
      key = "btn-select-exit",
      text = exitLabel,
      glyph = "network",
      variant = "outline",
      controlSize = "sm",
      flexGrow = 1,
      enabled = not busy,
      onClick = "onSelectExitNode",
    }),
  }

  local scopeCardChildren = {
    ui.row({ gap = 6, align = "center" }, scopeButtons),
  }

  if configScopeNotice or not hasValidSelectedScope() then
    table.insert(scopeCardChildren, ui.label({
      key = "scope-reselect-notice",
      text = tr("panel.config.scope_reselect"),
      fontSize = 10,
      color = "error",
      maxLines = 2,
    }))
  end

  table.insert(scopeCardChildren, ui.row({ gap = 6, align = "center" }, accountActions))

  if cfg.hasOrgOverrides and hasOrg then
    table.insert(scopeCardChildren, ui.button({
      key = "btn-reset-org-config",
      text = tr("actions.reset_org_config"),
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      enabled = not busy,
      onClick = "onResetOrgConfig",
    }))
  end

  local cards = {
    ui.column({
      key = "cfg-scope-card",
      gap = 6,
      paddingH = 8,
      paddingV = 7,
      fill = "surface_container_low",
      radius = 8,
      border = "outline_variant",
      borderWidth = 1,
    }, scopeCardChildren),

    ui.column({
      key = "cfg-toggles-card",
      gap = 8,
      paddingH = 8,
      paddingV = 8,
      fill = "surface_container_low",
      radius = 8,
      border = "outline_variant",
      borderWidth = 1,
    }, {
      ui.label({
        text = tr("panel.config.tunnel_heading"),
        fontSize = 11,
        fontWeight = "semibold",
        color = "on_surface_variant",
      }),
      configToggleRow("up.override_dns", tr("panel.config.override_dns"), tr("panel.config.override_dns_desc")),
      configToggleRow("up.tunnel_dns", tr("panel.config.tunnel_dns"), tr("panel.config.tunnel_dns_desc")),
      configToggleRow("up.prefer_local_routes", tr("panel.config.prefer_local"), tr("panel.config.prefer_local_desc")),
      configToggleRow("up.exit_node_takes_precedence", tr("panel.config.exit_precedence"), tr("panel.config.exit_precedence_desc")),
    }),

    ui.column({
      key = "cfg-network-card",
      gap = 8,
      paddingH = 8,
      paddingV = 8,
      fill = "surface_container_low",
      radius = 8,
      border = "outline_variant",
      borderWidth = 1,
    }, {
      ui.label({
        text = tr("panel.config.network_heading"),
        fontSize = 11,
        fontWeight = "semibold",
        color = "on_surface_variant",
      }),
      configInputRow("up.mtu", tr("panel.config.mtu"), "1280", mtuDraft, "onMtuChange", "onSaveMtu"),
      configInputRow(
        "up.upstream_dns",
        tr("panel.config.upstream_dns"),
        tr("panel.config.upstream_dns_placeholder"),
        upstreamDnsDraft,
        "onUpstreamDnsChange",
        "onSaveUpstreamDns"
      ),
      configInputRow(
        "up.match_domains_dns",
        tr("panel.config.match_domains"),
        tr("panel.config.match_domains_placeholder"),
        matchDomainsDraft,
        "onMatchDomainsChange",
        "onSaveMatchDomains"
      ),
    }),
  }

  if snapshot.isDesktopAgent and snapshot.connected then
    table.insert(cards, ui.label({
      text = tr("panel.config.desktop_note"),
      fontSize = 10,
      color = "on_surface_variant",
      maxLines = 2,
    }))
  elseif snapshot.connected then
    table.insert(cards, ui.label({
      text = tr("panel.config.reconnect_note"),
      fontSize = 10,
      color = "on_surface_variant",
      maxLines = 2,
    }))
  end

  return ui.scroll({
    key = "scroll-config",
    flexGrow = 1,
    gap = 6,
    align = "stretch",
  }, { ui.column({ key = "config-cards", gap = 6, align = "stretch" }, cards) })
end

local function feedbackBar()
  local text = ""
  local isErr = false
  if snapshot.busy then
    text = tr("panel.busy")
  elseif feedback ~= "" then
    text = feedback
    isErr = feedbackError
  end
  if text == "" then
    return nil
  end
  return ui.row({
    key = "feedback-bar",
    paddingH = 8,
    paddingV = 5,
    radius = 6,
    fill = isErr and "error_container" or "surface_container_high",
    align = "center",
  }, {
    ui.label({
      text = text,
      fontSize = 11,
      color = isErr and "on_error_container" or "on_surface",
      flexGrow = 1,
      maxLines = 2,
    }),
  })
end

local function footerSection()
  local busy = snapshot.busy == true
  local hasDashboard = type(snapshot.dashboardUrl) == "string" and snapshot.dashboardUrl ~= ""
  return ui.row({ gap = 6, align = "center" }, {
    ui.button({
      text = tr("actions.reset_dns"),
      glyph = "world-off",
      variant = "outline",
      controlSize = "sm",
      enabled = not busy and snapshot.installed == true,
      onClick = "onResetDns",
    }),
    ui.button({
      text = tr("actions.dashboard"),
      glyph = "external-link",
      variant = "outline",
      controlSize = "sm",
      flexGrow = 1,
      enabled = hasDashboard,
      onClick = "onOpenDashboard",
    }),
    ui.button({
      text = tr("actions.refresh"),
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      onClick = "onRefresh",
    }),
  })
end

render = function()
  local aliasCount = tonumber(snapshot.aliasCount) or 0
  local onlineCount = tonumber(snapshot.onlineCount) or 0
  local peerCount = tonumber(snapshot.peerCount) or 0

  local bodyNode
  if tab == "resources" then
    bodyNode = resourcesTabBody()
  elseif tab == "sites" then
    bodyNode = sitesTabBody()
  else
    bodyNode = configTabBody()
  end

  local rootChildren = {
    headerSection(),
    connectionCard(),
    ui.row({ gap = 4, align = "center" }, {
      ui.button({
        text = tr("panel.tab_resources", { count = aliasCount }),
        variant = tab == "resources" and "primary" or "ghost",
        controlSize = "sm",
        flexGrow = 1,
        onClick = "onTabResources",
      }),
      ui.button({
        text = tr("panel.tab_sites", { online = onlineCount, total = peerCount }),
        variant = tab == "sites" and "primary" or "ghost",
        controlSize = "sm",
        flexGrow = 1,
        onClick = "onTabSites",
      }),
      ui.button({
        text = tr("panel.tab_config"),
        variant = tab == "config" and "primary" or "ghost",
        controlSize = "sm",
        flexGrow = 1,
        onClick = "onTabConfig",
      }),
    }),
    bodyNode,
  }

  local fb = feedbackBar()
  if fb ~= nil then
    table.insert(rootChildren, fb)
  end

  table.insert(rootChildren, footerSection())

  panel.render(ui.column({ flexGrow = 1, gap = 8 }, rootChildren))
end

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) ~= "table" then
    return
  end
  snapshot = value
  reconcileConfigScope()
  syncConfigDrafts()
  if panelOpen then
    render()
  end
end)

noctalia.state.watch(RESULT_KEY, function(result)
  if type(result) ~= "table" then
    return
  end
  if type(result.requestId) == "string" and result.requestId:match("^panel%-") then
    feedback = tostring(result.message or "")
    feedbackError = result.ok ~= true
    if panelOpen then
      render()
    end
  end
end)

function onOpen(_context)
  panelOpen = true
  showCloseButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  feedback = ""
  feedbackError = false
  local current = noctalia.state.get(STATE_KEY)
  if type(current) == "table" then
    snapshot = current
    reconcileConfigScope()
    syncConfigDrafts()
  end
  send("refresh")
  render()
end

function onClose()
  panelOpen = false
end

function onCloseClicked()
  panel.close()
end

function onSettings()
  noctalia.openSettings()
end

function onRefresh()
  send("refresh")
end

function onLogin()
  send("login")
end

function onOpenDesktopClient()
  send("open_desktop_client")
end

function onToggleConnection(value)
  if value == "true" then
    send("up")
  else
    send("down")
  end
end

function onCopyTunnelIp()
  if type(snapshot.ipv4) == "string" and snapshot.ipv4 ~= "" then
    send("copy", { text = snapshot.ipv4 })
  end
end

function onResetDns()
  send("reset_dns")
end

function onOpenDashboard()
  send("open_dashboard")
end

function onTabResources()
  if tab ~= "resources" then
    tab = "resources"
    render()
  end
end

function onTabSites()
  if tab ~= "sites" then
    tab = "sites"
    render()
  end
end

function onTabConfig()
  if tab ~= "config" then
    tab = "config"
    reconcileConfigScope()
    syncConfigDrafts()
    render()
  end
end

function onScopeGlobal()
  if configScope ~= "global" or configOrgId ~= "" or configScopeNotice then
    configScope = "global"
    configOrgId = ""
    configScopeNotice = false
    if feedback == tr("panel.config.scope_reselect") then
      feedback = ""
      feedbackError = false
    end
    syncConfigDrafts()
    render()
  end
end

function onScopeOrg()
  local activeOrg = currentOrgId()
  if activeOrg == "" then
    reconcileConfigScope()
    render()
    return
  end
  if configScope ~= "org" or configOrgId ~= activeOrg or configScopeNotice then
    configScope = "org"
    configOrgId = activeOrg
    configScopeNotice = false
    if feedback == tr("panel.config.scope_reselect") then
      feedback = ""
      feedbackError = false
    end
    syncConfigDrafts()
    render()
  end
end

function onSelectOrg()
  send("select_org")
end

function onSelectExitNode()
  send("select_exit_node")
end

function onResetOrgConfig()
  local activeOrg = currentOrgId()
  if activeOrg == "" then
    return
  end
  send("config_reset", { orgId = activeOrg })
end

function onMtuChange(value)
  reconcileConfigScope()
  if not hasValidSelectedScope() then
    return
  end
  mtuDraft = type(value) == "string" and value or ""
end

function onSaveMtu(value)
  reconcileConfigScope()
  if not hasValidSelectedScope() then
    sendConfigSet("up.mtu", "")
    return
  end
  if type(value) == "string" then
    mtuDraft = value
  end
  sendConfigSet("up.mtu", mtuDraft)
end

function onUpstreamDnsChange(value)
  reconcileConfigScope()
  if not hasValidSelectedScope() then
    return
  end
  upstreamDnsDraft = type(value) == "string" and value or ""
end

function onSaveUpstreamDns(value)
  reconcileConfigScope()
  if not hasValidSelectedScope() then
    sendConfigSet("up.upstream_dns", "")
    return
  end
  if type(value) == "string" then
    upstreamDnsDraft = value
  end
  sendConfigSet("up.upstream_dns", upstreamDnsDraft)
end

function onMatchDomainsChange(value)
  reconcileConfigScope()
  if not hasValidSelectedScope() then
    return
  end
  matchDomainsDraft = type(value) == "string" and value or ""
end

function onSaveMatchDomains(value)
  reconcileConfigScope()
  if not hasValidSelectedScope() then
    sendConfigSet("up.match_domains_dns", "")
    return
  end
  if type(value) == "string" then
    matchDomainsDraft = value
  end
  sendConfigSet("up.match_domains_dns", matchDomainsDraft)
end

function onFilterChange(value)
  filterText = type(value) == "string" and value or ""
  render()
end

function onClearFilter()
  filterText = ""
  filterKey += 1
  render()
end
