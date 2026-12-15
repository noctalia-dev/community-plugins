--!nonstrict
-- Panel entry: declarative pop-up panel for Zypper Updater (zypper + Flatpak).
-- Renders summary cards, categorized update lists, and execution triggers.

local enableZypper = noctalia.getConfig("enable_zypper") ~= false
local enableFlatpak = noctalia.getConfig("enable_flatpak") ~= false

local function getPluginVersion()
  local text = noctalia.readFile("plugin.toml")
  if type(text) ~= "string" then
    return ""
  end
  return ("\n" .. text):match('\nversion%s*=%s*"([^"]+)"') or ""
end

local updateState = noctalia.state.get("update_state")

-- A plugin whose service never started looks exactly like a slow one: the panel renders
-- from the last state file and every button writes into the void. Compare the service
-- heartbeat instead of guessing.
local SERVICE_STALE_SECONDS = 180
local optimisticChecking = false
-- Set when a button was pressed with "Run Updates in Terminal" on; the panel closes once
-- the service reports that the update really started (see armClose below).
local pendingClose = false

local function formatAge(seconds)
  if not seconds or seconds <= 0 then
    return "0 min"
  end
  local minutes = math.floor(seconds / 60)
  if minutes < 60 then
    return tostring(minutes) .. " min"
  elseif minutes < 1440 then
    return tostring(math.floor(minutes / 60)) .. " h"
  end
  return tostring(math.floor(minutes / 1440)) .. " d"
end

local function serviceStale()
  local heartbeat = updateState and updateState.service_heartbeat
  if not heartbeat then
    return true
  end
  return os.time() - heartbeat > SERVICE_STALE_SECONDS
end

-- A terminal update never reports back: once `zypper dup` exits, the shell only learns
-- about it through the next check. If that check has not come around (or the state file
-- still says "updating" from a previous session) the panel would otherwise keep the old
-- list and grey out its buttons forever. Older state files have no updating_since, so
-- the last check time is the fallback.
local UPDATING_STALE_SECONDS = 900

local function updatingStale(state)
  if not state then
    return false
  end
  local busy = state.status == "UPDATING"
    or (state.zypper and state.zypper.status == "updating")
    or (state.flatpak and state.flatpak.status == "updating")
  if not busy then
    return false
  end
  local since = state.updating_since or 0
  if since <= 0 then
    since = state.last_check_timestamp or 0
  end
  return since > 0 and (os.time() - since) > UPDATING_STALE_SECONDS
end

local excludedZypper = {}
local excludedFlatpak = {}

-- openSUSE's own repos say nothing about origin ("repo-oss", "repo-update"); only
-- third-party ones (packman, mozilla, hardware vendors) are worth a badge.
local officialRepos = {
  ["repo-oss"] = true,
  ["repo-non-oss"] = true,
  ["repo-update"] = true,
  ["repo-update-non-oss"] = true,
  ["repo-debug"] = true,
  ["oss"] = true,
  ["non-oss"] = true,
  ["update"] = true,
  ["Main Repository (OSS)"] = true,
  ["Main Repository (NON-OSS)"] = true,
  ["Main Update Repository"] = true,
}

-- Mirror aliases carry the mirror's own name ("mirror-oss", "download.opensuse.org-oss"),
-- so the trailing component is the reliable part. Anything else (packman-essentials,
-- system_packagemanager, vendor repos) is third-party and keeps its badge.
local function isOfficialRepo(repo)
  if not repo or repo == "" then
    return true
  end
  if officialRepos[repo] then
    return true
  end
  local lower = repo:lower()
  return lower:match("^repo%-") ~= nil
    or lower:match("%-oss$") ~= nil
    or lower:match("%-non%-oss$") ~= nil
    or lower:match("%-update$") ~= nil
    or lower:match("%-debug$") ~= nil
end

local zypperCollapsed = false
local flatpakCollapsed = false
local searchQuery = ""

local render -- forward declaration

local function formatBytes(bytes)
  if not bytes or bytes <= 0 then
    return "0 B"
  end
  local units = { "B", "KiB", "MiB", "GiB", "TiB" }
  local b = tonumber(bytes) or 0
  local uIndex = 1
  while b >= 1024 and uIndex < #units do
    b = b / 1024
    uIndex = uIndex + 1
  end
  if uIndex == 1 then
    return string.format("%d %s", b, units[uIndex])
  else
    return string.format("%.1f %s", b, units[uIndex])
  end
end

local function parseSizeToBytes(sizeStr)
  if not sizeStr or type(sizeStr) ~= "string" or sizeStr == "" then
    return 0
  end
  local s = sizeStr:gsub(",", ".")
  local numStr, unit = s:match("([%d%.]+).-([%a]+)")
  if not numStr or not unit then
    return 0
  end
  local num = tonumber(numStr)
  if not num or num <= 0 then
    return 0
  end
  unit = string.upper(unit)
  if unit == "B" or unit == "BYTES" then
    return math.floor(num)
  elseif unit == "KIB" then
    return math.floor(num * 1024)
  elseif unit == "KB" or unit == "K" then
    return math.floor(num * 1000)
  elseif unit == "MIB" then
    return math.floor(num * 1024 * 1024)
  elseif unit == "MB" or unit == "M" then
    return math.floor(num * 1000 * 1000)
  elseif unit == "GIB" then
    return math.floor(num * 1024 * 1024 * 1024)
  elseif unit == "GB" or unit == "G" then
    return math.floor(num * 1000 * 1000 * 1000)
  elseif unit == "TIB" then
    return math.floor(num * 1024 * 1024 * 1024 * 1024)
  elseif unit == "TB" or unit == "T" then
    return math.floor(num * 1000 * 1000 * 1000 * 1000)
  end
  return math.floor(num)
end

local function getPackageDownloadBytes(pkg)
  if not pkg then
    return 0
  end
  if pkg.download_bytes and pkg.download_bytes > 0 then
    return pkg.download_bytes
  end
  if pkg.download_formatted and pkg.download_formatted ~= "" then
    local b = parseSizeToBytes(pkg.download_formatted)
    if b > 0 then
      return b
    end
  end
  return 0
end

local function getZypperKey(pkg)
  if not pkg then
    return ""
  end
  if pkg.name and pkg.arch and pkg.arch ~= "" then
    return pkg.name .. "." .. pkg.arch
  end
  return pkg.name or ""
end

-- The same ref can be installed system-wide and per user; those are two deployments with
-- their own selection state, so the installation is part of the key.
local function getFlatpakKey(pkg)
  if not pkg then
    return ""
  end
  if pkg.ref and pkg.ref ~= "" then
    if pkg.scope and pkg.scope ~= "" then
      return pkg.scope .. ":" .. pkg.ref
    end
    return pkg.ref
  end
  if pkg.id and pkg.id ~= "" then
    return pkg.id
  end
  return pkg.name or ""
end

-- Native arch (usually x86_64) comes from the service; only odd ones (i686, noarch
-- on an arch-specific build) deserve a badge. Fall back to the most common arch in
-- the list when the service has not reported one yet.
local function machineArch(state)
  if state and state.system_arch and state.system_arch ~= "" then
    return state.system_arch
  end
  local counts = {}
  local best, bestCount = "", 0
  for _, pkg in ipairs((state and state.zypper and state.zypper.packages) or {}) do
    local arch = pkg.arch
    if arch and arch ~= "" then
      counts[arch] = (counts[arch] or 0) + 1
      if counts[arch] > bestCount then
        best = arch
        bestCount = counts[arch]
      end
    end
  end
  return best
end

local function pruneExclusions(state)
  if not state then
    return
  end

  if state.zypper and state.zypper.packages then
    local currentKeys = {}
    for _, pkg in ipairs(state.zypper.packages) do
      currentKeys[getZypperKey(pkg)] = true
    end
    for k in pairs(excludedZypper) do
      if not currentKeys[k] then
        excludedZypper[k] = nil
      end
    end
  else
    excludedZypper = {}
  end

  if state.flatpak and state.flatpak.packages then
    local currentFpKeys = {}
    for _, pkg in ipairs(state.flatpak.packages) do
      currentFpKeys[getFlatpakKey(pkg)] = true
    end
    for k in pairs(excludedFlatpak) do
      if not currentFpKeys[k] then
        excludedFlatpak[k] = nil
      end
    end
  else
    excludedFlatpak = {}
  end
end

local function toggleExcludeZypper(key)
  if excludedZypper[key] then
    excludedZypper[key] = nil
  else
    excludedZypper[key] = true
  end
  if render then
    render()
  end
end

local function toggleExcludeFlatpak(id)
  if excludedFlatpak[id] then
    excludedFlatpak[id] = nil
  else
    excludedFlatpak[id] = true
  end
  if render then
    render()
  end
end

local function toggleAllZypper(packages)
  local anyExcluded = false
  for _, pkg in ipairs(packages) do
    if excludedZypper[getZypperKey(pkg)] then
      anyExcluded = true
      break
    end
  end
  if anyExcluded then
    for _, pkg in ipairs(packages) do
      excludedZypper[getZypperKey(pkg)] = nil
    end
  else
    for _, pkg in ipairs(packages) do
      excludedZypper[getZypperKey(pkg)] = true
    end
  end
  if render then
    render()
  end
end

local function toggleAllFlatpak(packages)
  local anyExcluded = false
  for _, pkg in ipairs(packages) do
    if excludedFlatpak[getFlatpakKey(pkg)] then
      anyExcluded = true
      break
    end
  end
  if anyExcluded then
    for _, pkg in ipairs(packages) do
      excludedFlatpak[getFlatpakKey(pkg)] = nil
    end
  else
    for _, pkg in ipairs(packages) do
      excludedFlatpak[getFlatpakKey(pkg)] = true
    end
  end
  if render then
    render()
  end
end

local function tr(key, params)
  local text = noctalia.tr(key) or key
  if params and type(params) == "table" then
    for k, v in pairs(params) do
      text = text:gsub("{" .. k .. "}", tostring(v))
    end
  end
  return text
end

-- Overview metrics for the pending updates (zypper, Flatpak, total).
local function summaryCard(state, total)
  local zypperCount = state and state.zypper and state.zypper.count or 0
  local flatpakCount = state and state.flatpak and state.flatpak.count or 0
  return ui.row({
    key = "status-card-summary",
    padding = 8,
    paddingH = 10,
    fill = "surface",
    radius = 8,
    align = "center",
    gap = 8,
    }, {
    ui.row({
      key = "summary-zypper-chip",
      flexGrow = 1,
      padding = 6,
      paddingH = 10,
      fill = "surface_container",
      radius = 6,
      align = "center",
      justify = "space_between",
    }, {
      ui.label({ text = tr("summary.zypper"), fontSize = 11, color = "on_surface_variant" }),
      ui.label({ text = tostring(zypperCount), fontSize = 12, fontWeight = "bold", color = "primary" }),
    }),
    ui.row({
      key = "summary-flatpak-chip",
      flexGrow = 1,
      padding = 6,
      paddingH = 10,
      fill = "surface_container",
      radius = 6,
      align = "center",
      justify = "space_between",
    }, {
      ui.label({ text = tr("summary.flatpak"), fontSize = 11, color = "on_surface_variant" }),
      ui.label({ text = tostring(flatpakCount), fontSize = 12, fontWeight = "bold", color = "secondary" }),
    }),
    ui.row({
      key = "summary-total-chip",
      flexGrow = 1,
      padding = 6,
      paddingH = 10,
      fill = "surface_container",
      radius = 6,
      align = "center",
      justify = "space_between",
    }, {
      ui.label({ text = tr("summary.total"), fontSize = 11, color = "on_surface_variant" }),
      ui.label({ text = tostring(total), fontSize = 12, fontWeight = "bold", color = "on_surface" }),
    }),
    })
end

-- The reason an update could not be started (or failed), on its own so it can sit above
-- the pending list instead of replacing it.
local function errorCard(state)
  local errMsg = (state and state.error_message) or tr("status.zypper_error")
  return ui.row({
    key = "status-card-error",
    padding = 12,
    paddingH = 14,
    fill = "surface",
    radius = 8,
    align = "center",
    gap = 10,
  }, {
    ui.glyph({ name = "alert-circle", size = 18, color = "error" }),
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({
        text = errMsg,
        fontSize = 12,
        color = "error",
        maxLines = 2,
      }),
    }),
  })
end

local function statusCard(state)
  local status = optimisticChecking and "CHECKING" or (state and state.status or "IDLE")
  local total = state and state.total_count or 0

  if status == "CHECKING" then
    -- A cold refresh can legitimately take minutes; label it so the panel does not look
    -- frozen.
    local zypperStatus = state and state.zypper and state.zypper.status or nil
    local checkingText = tr("status.checking")
    if zypperStatus == "refreshing" then
      checkingText = tr("status.refreshing_metadata")
    end
    return ui.row({
      key = "status-card-checking",
      padding = 12,
      paddingH = 14,
      fill = "surface",
      radius = 8,
      align = "center",
      gap = 10,
    }, {
      ui.glyph({ name = "refresh", size = 18, color = "primary" }),
      ui.label({
        text = checkingText,
        fontSize = 13,
        fontWeight = "semibold",
        color = "on_surface",
        flexGrow = 1,
      }),
    })
  elseif status == "UPDATING" then
    local zypperStatus = state.zypper and state.zypper.status or "idle"
    local flatpakStatus = state.flatpak and state.flatpak.status or "idle"

    local zypperText = tr("status.zypper_" .. zypperStatus)
    local flatpakText = tr("status.flatpak_" .. flatpakStatus)

    return ui.column({
      key = "status-card-updating",
      padding = 12,
      paddingH = 14,
      fill = "surface",
      radius = 8,
      gap = 6,
    }, {
      ui.row({ align = "center", gap = 10 }, {
        ui.glyph({ name = "refresh", size = 18, color = "primary" }),
        ui.label({
          text = tr("status.updating"),
          fontSize = 13,
          fontWeight = "semibold",
          color = "on_surface",
          flexGrow = 1,
        }),
      }),
      ui.row({ align = "center", gap = 16, paddingH = 28 }, {
        ui.label({ text = zypperText, fontSize = 11, color = "on_surface_variant" }),
        ui.label({ text = flatpakText, fontSize = 11, color = "on_surface_variant" }),
      }),
    })
  elseif status == "ERROR" then
    -- The error has to stay readable even while packages are still pending: a terminal that
    -- refused to launch leaves the list untouched, and hiding the reason behind the
    -- summary card is what made "nothing happened" the only visible outcome.
    if total > 0 then
      return ui.column({ key = "status-card-error-with-updates", gap = 6, align = "stretch" }, {
        errorCard(state),
        summaryCard(state, total),
      })
    end
    return errorCard(state)
  elseif total == 0 then
    -- Clean state: everything up to date
    return ui.column({
      key = "status-card-clean",
      padding = 20,
      paddingH = 16,
      fill = "surface",
      radius = 8,
      align = "center",
      justify = "center",
      gap = 8,
    }, {
      ui.glyph({ name = "check", size = 28, color = "secondary" }),
      ui.label({
        text = tr("status.everything_up_to_date"),
        fontSize = 14,
        fontWeight = "semibold",
        color = "on_surface",
      }),
    })
  else
    return summaryCard(state, total)
  end
end



local function renderZypperSection(state)
  local zypper = state and state.zypper
  local packages = (zypper and zypper.packages) or {}
  local isBusy = state and (state.status == "CHECKING" or state.status == "UPDATING")

  if not enableZypper then
    return nil, 0, 0
  end

  local selectedCount = 0
  local selectedBytes = 0
  for _, pkg in ipairs(packages) do
    if not excludedZypper[getZypperKey(pkg)] then
      selectedCount = selectedCount + 1
      selectedBytes = selectedBytes + getPackageDownloadBytes(pkg)
    end
  end

  local zypperTitle
  if #packages == 0 then
    zypperTitle = "zypper"
  elseif selectedCount == #packages then
    zypperTitle = tr("sections.zypper", { count = #packages })
  else
    zypperTitle = tr("sections.zypper_selected", { selected = selectedCount, total = #packages })
  end
  if selectedBytes > 0 then
    zypperTitle = zypperTitle .. " (" .. formatBytes(selectedBytes) .. ")"
  end

  local allSelected = #packages > 0 and selectedCount == #packages

  local headerChildren = {
    ui.button({
      key = "btn-collapse-zypper",
      glyph = zypperCollapsed and "chevron-right" or "chevron-down",
      variant = "ghost",
      controlSize = "sm",
      tooltip = zypperCollapsed and tr("actions.expand") or tr("actions.collapse"),
      onClick = function()
        zypperCollapsed = not zypperCollapsed
        render()
      end,
    }),
    ui.label({
      text = zypperTitle,
      fontSize = 12,
      fontWeight = "bold",
      color = "on_surface",
      flexGrow = 1,
    }),
  }

  if #packages > 0 then
    table.insert(headerChildren, ui.button({
      key = "btn-toggle-all-zypper",
      glyph = allSelected and "square-check" or "square",
      variant = "ghost",
      controlSize = "sm",
      tooltip = allSelected and tr("actions.deselect_all") or tr("actions.select_all"),
      enabled = not isBusy,
      onClick = function()
        toggleAllZypper(packages)
      end,
    }))
  end

  local items = {}
  local header = ui.row({ key = "zypper-section-header", align = "center", gap = 8, paddingV = 4 }, headerChildren)
  table.insert(items, header)

  local q = searchQuery:lower():match("^%s*(.-)%s*$") or ""
  local visibleCount = 0
  local nativeArch = machineArch(state)

  if not zypperCollapsed then

    for idx, pkg in ipairs(packages) do
      local isMatch = (q == "")
        or (pkg.name and pkg.name:lower():find(q, 1, true) ~= nil)
        or (pkg.repo and pkg.repo:lower():find(q, 1, true) ~= nil)
        or (pkg.evr and pkg.evr:lower():find(q, 1, true) ~= nil)

      if isMatch then
        visibleCount = visibleCount + 1
        local pkgKey = getZypperKey(pkg)
        local isExcluded = excludedZypper[pkgKey] == true
        local arch = (pkg.arch ~= nativeArch) and (pkg.arch or "") or ""
        local repo = ""
        if not isOfficialRepo(pkg.repo) then
          repo = pkg.repo
        end
        local badgeColor = isExcluded and "on_surface_variant" or "primary"
        local badgeChildren = {}
        if arch ~= "" then
          table.insert(badgeChildren, ui.label({
            text = repo ~= "" and (arch .. " ·") or arch,
            fontSize = 10,
            color = badgeColor .. "/0.6",
            fontWeight = "semibold",
          }))
        end
        if repo ~= "" then
          table.insert(badgeChildren, ui.label({
            text = repo,
            maxWidth = 160,
            maxLines = 1,
            fontSize = 10,
            color = badgeColor,
            fontWeight = "semibold",
          }))
        end

        -- zypper does not expose download sizes without a privileged dry-run, so the
        -- row carries the version transition instead: what is installed → what is coming.
        local subtitle
        if pkg.old_evr and pkg.old_evr ~= "" and pkg.evr and pkg.evr ~= "" and pkg.old_evr ~= pkg.evr then
          subtitle = pkg.old_evr .. " → " .. pkg.evr
        else
          subtitle = pkg.evr or ""
        end

        local nameRowChildren = {
          ui.label({
            text = pkg.name or "Unknown",
            fontSize = 12,
            fontWeight = "semibold",
            color = isExcluded and "on_surface_variant" or "on_surface",
          }),
        }
        if isExcluded then
          table.insert(nameRowChildren, ui.label({
            text = "(" .. tr("status.skipped") .. ")",
            fontSize = 10,
            color = "on_surface_variant",
          }))
        end

        table.insert(items, ui.row({
          key = "zypper-pkg-" .. tostring(idx) .. "-" .. pkgKey,
          padding = 8,
          paddingH = 12,
          fill = isExcluded and "surface_container" or "surface",
          radius = 6,
          align = "center",
          gap = 8,
          onClick = function()
            if not isBusy then
              toggleExcludeZypper(pkgKey)
            end
          end,
        }, {
          ui.glyph({
            name = isExcluded and "square" or "square-check",
            size = 18,
            color = isExcluded and "on_surface_variant" or "primary",
          }),
          ui.column({ gap = 2, flexGrow = 1 }, {
            ui.row({ align = "center", gap = 6 }, nameRowChildren),
            ui.label({
              text = subtitle,
              fontSize = 11,
              color = "on_surface_variant",
              maxLines = 1,
            }),
          }),
          ui.row({ align = "center", gap = 4 }, badgeChildren),
        }))
      end
    end

    if q ~= "" and visibleCount == 0 and #packages > 0 then
      table.insert(items, ui.label({
        key = "zypper-no-match",
        text = tr("search.no_matches", { query = searchQuery }),
        fontSize = 11,
        color = "on_surface_variant",
        padding = 8,
      }))
    end
  end

  return items, selectedCount, selectedBytes
end

local function renderFlatpakSection(state)
  local flatpak = state and state.flatpak
  local packages = (flatpak and flatpak.packages) or {}
  local isBusy = state and (state.status == "CHECKING" or state.status == "UPDATING")

  if not enableFlatpak then
    return nil, 0, 0
  end

  local selectedCount = 0
  local selectedBytes = 0
  for _, pkg in ipairs(packages) do
    if not excludedFlatpak[getFlatpakKey(pkg)] then
      selectedCount = selectedCount + 1
      selectedBytes = selectedBytes + getPackageDownloadBytes(pkg)
    end
  end

  local flatpakTitle
  if #packages == 0 then
    flatpakTitle = "Flatpak"
  elseif selectedCount == #packages then
    flatpakTitle = tr("sections.flatpak", { count = #packages })
  else
    flatpakTitle = tr("sections.flatpak_selected", { selected = selectedCount, total = #packages })
  end
  if selectedBytes > 0 then
    flatpakTitle = flatpakTitle .. " (" .. formatBytes(selectedBytes) .. ")"
  end

  local allSelected = #packages > 0 and selectedCount == #packages

  local headerChildren = {
    ui.button({
      key = "btn-collapse-flatpak",
      glyph = flatpakCollapsed and "chevron-right" or "chevron-down",
      variant = "ghost",
      controlSize = "sm",
      tooltip = flatpakCollapsed and tr("actions.expand") or tr("actions.collapse"),
      onClick = function()
        flatpakCollapsed = not flatpakCollapsed
        render()
      end,
    }),
    ui.label({
      text = flatpakTitle,
      fontSize = 12,
      fontWeight = "bold",
      color = "on_surface",
      flexGrow = 1,
    }),
  }

  if #packages > 0 then
    table.insert(headerChildren, ui.button({
      key = "btn-toggle-all-flatpak",
      glyph = allSelected and "square-check" or "square",
      variant = "ghost",
      controlSize = "sm",
      tooltip = allSelected and tr("actions.deselect_all") or tr("actions.select_all"),
      enabled = not isBusy,
      onClick = function()
        toggleAllFlatpak(packages)
      end,
    }))
  end

  local items = {}
  local header = ui.row({ key = "flatpak-section-header", align = "center", gap = 8, paddingV = 4 }, headerChildren)
  table.insert(items, header)

  -- Runtime updates are hidden by default, but "0 updates" must not read as "nothing to
  -- do" when `flatpak update` would still download a few hundred megabytes.
  local hiddenRuntimes = (flatpak and flatpak.hidden_runtimes) or 0
  if hiddenRuntimes > 0 then
    table.insert(items, ui.label({
      key = "flatpak-hidden-runtimes",
      text = tr("sections.flatpak_hidden_runtimes", { count = hiddenRuntimes }),
      fontSize = 10,
      color = "on_surface_variant",
      paddingH = 12,
      paddingV = 2,
    }))
  end

  local q = searchQuery:lower():match("^%s*(.-)%s*$") or ""
  local visibleCount = 0

  -- Only worth labelling when both installations show up, otherwise every row would say
  -- the same thing.
  local scopeSystem, scopeUser = false, false
  for _, pkg in ipairs(packages) do
    if pkg.scope == "user" then
      scopeUser = true
    elseif pkg.scope == "system" then
      scopeSystem = true
    end
  end
  local showScope = scopeSystem and scopeUser

  if not flatpakCollapsed then

    for idx, pkg in ipairs(packages) do
      local pkgKey = getFlatpakKey(pkg)
      local isMatch = (q == "")
        or (pkg.name and pkg.name:lower():find(q, 1, true) ~= nil)
        or (pkg.id and pkg.id:lower():find(q, 1, true) ~= nil)
        or (pkg.ref and pkg.ref:lower():find(q, 1, true) ~= nil)

      if isMatch then
        visibleCount = visibleCount + 1
        local isExcluded = excludedFlatpak[pkgKey] == true

        -- When there is no appstream name the title falls back to the app id, so the
        -- subtitle must not repeat the same string.
        local idText = pkg.id or ""
        if pkg.name and pkg.name == idText then
          idText = ""
        end
        local subtitle = idText
        if subtitle == "" then
          subtitle = pkg.branch or ""
        end
        if pkg.origin and pkg.origin ~= "" then
          subtitle = subtitle ~= "" and (subtitle .. " · " .. pkg.origin) or pkg.origin
        end
        if pkg.is_runtime then
          subtitle = (subtitle ~= "" and (subtitle .. " · ") or "") .. tr("sections.runtime")
        end
        if showScope then
          local scopeLabel = (pkg.scope == "user") and tr("sections.scope_user") or tr("sections.scope_system")
          subtitle = (subtitle ~= "" and (subtitle .. " · ") or "") .. scopeLabel
        end

        local sizeLabel = (pkg.download_formatted and pkg.download_formatted ~= "") and pkg.download_formatted or (pkg.install_formatted or "")

        local nameRowChildren = {
          ui.label({
            text = pkg.name or "Unknown",
            fontSize = 12,
            fontWeight = "semibold",
            color = isExcluded and "on_surface_variant" or "on_surface",
          }),
        }
        if isExcluded then
          table.insert(nameRowChildren, ui.label({
            text = "(" .. tr("status.skipped") .. ")",
            fontSize = 10,
            color = "on_surface_variant",
          }))
        end

        table.insert(items, ui.row({
          key = "flatpak-pkg-" .. tostring(idx) .. "-" .. pkgKey,
          padding = 8,
          paddingH = 12,
          fill = isExcluded and "surface_container" or "surface",
          radius = 6,
          align = "center",
          gap = 8,
          onClick = function()
            if not isBusy then
              toggleExcludeFlatpak(pkgKey)
            end
          end,
        }, {
          ui.glyph({
            name = isExcluded and "square" or "square-check",
            size = 18,
            color = isExcluded and "on_surface_variant" or "secondary",
          }),
          ui.column({ gap = 2, flexGrow = 1 }, {
            ui.row({ align = "center", gap = 6 }, nameRowChildren),
            ui.label({
              text = subtitle,
              fontSize = 11,
              color = "on_surface_variant",
            }),
          }),
          ui.column({ align = "end", gap = 2 }, {
            ui.label({
              text = sizeLabel,
              fontSize = 11,
              fontWeight = "bold",
              color = isExcluded and "on_surface_variant" or "secondary",
            }),
            ui.label({
              text = pkg.version or "",
              fontSize = 10,
              color = "on_surface_variant",
              fontWeight = "semibold",
            }),
          }),
        }))
      end
    end

    if q ~= "" and visibleCount == 0 and #packages > 0 then
      table.insert(items, ui.label({
        key = "flatpak-no-match",
        text = tr("search.no_matches", { query = searchQuery }),
        fontSize = 11,
        color = "on_surface_variant",
        padding = 8,
      }))
    end
  end

  return items, selectedCount, selectedBytes
end

render = function()
  enableZypper = noctalia.getConfig("enable_zypper") ~= false
  enableFlatpak = noctalia.getConfig("enable_flatpak") ~= false

  local state = updateState
  local isBusy = state and (state.status == "CHECKING" or state.status == "UPDATING")
  local total = state and state.total_count or 0
  local pluginVersion = getPluginVersion()

  local header = ui.row({ align = "center", gap = 8 }, {
    ui.glyph({ name = "package", size = 16, color = "primary" }),
    ui.row({ key = "panel-title-block", align = "center", gap = 6 }, {
      ui.label({
        key = "panel-title",
        text = tr("title"),
        fontSize = 15,
        fontWeight = "bold",
        color = "on_surface",
      }),
      ui.label({
        key = "panel-version",
        text = pluginVersion ~= "" and ("v" .. pluginVersion) or "",
        fontSize = 11,
        color = "on_surface_variant",
      }),
    }),
    ui.spacer({ key = "header-spacer", flexGrow = 1 }),
    ui.button({
      key = "header-refresh",
      glyph = "refresh",
      variant = "ghost",
      -- Deliberately not tied to isBusy: a state stuck on "updating" (terminal update
      -- already finished) used to disable this button, so a refresh was impossible.
      enabled = not (state and state.status == "CHECKING"),
      tooltip = tr("actions.check_now"),
      onClick = "onCheckNow",
    }),
    ui.button({
      key = "header-settings",
      glyph = "settings",
      variant = "ghost",
      tooltip = tr("actions.open_settings"),
      onClick = "onOpenSettings",
    }),
    ui.button({
      key = "header-close",
      glyph = "close",
      variant = "ghost",
      tooltip = tr("actions.close"),
      onClick = "onClosePanel",
    }),
  })

  local rebootBanner = nil
  if state and state.reboot_required then
    rebootBanner = ui.row({
      key = "reboot-banner",
      padding = 8,
      paddingH = 12,
      fill = "tertiary/0.15",
      radius = 8,
      align = "center",
      gap = 8,
    }, {
      ui.glyph({ name = "rotate-clockwise", size = 16, color = "tertiary" }),
      ui.label({
        text = tr("status.reboot_required"),
        fontSize = 12,
        fontWeight = "semibold",
        color = "tertiary",
        flexGrow = 1,
      }),
    })
  end

  local card = statusCard(state)

  local searchBar = nil
  if total > 0 or searchQuery ~= "" then
    local searchChildren = {
      ui.input({
        key = "pkg-search-input",
        value = searchQuery,
        placeholder = tr("actions.search_placeholder"),
        flexGrow = 1,
        controlSize = "sm",
        onChange = "onSearchChange",
      }),
    }
    if searchQuery ~= "" then
      table.insert(searchChildren, ui.button({
        key = "btn-clear-search",
        glyph = "close",
        variant = "ghost",
        controlSize = "sm",
        tooltip = tr("actions.clear_search"),
        onClick = "onClearSearch",
      }))
    end
    searchBar = ui.row({ key = "search-row", align = "center", gap = 6 }, searchChildren)
  end

  -- Package list rows
  local scrollItems = {}
  local zypperItems, zypperSelCount, zypperSelBytes = renderZypperSection(state)
  if zypperItems then
    for _, item in ipairs(zypperItems) do
      table.insert(scrollItems, item)
    end
  end

  local flatpakItems, fpSelCount, fpSelBytes = renderFlatpakSection(state)
  if flatpakItems then
    for _, item in ipairs(flatpakItems) do
      table.insert(scrollItems, item)
    end
  end

  local listContainer
  if #scrollItems > 0 then
    listContainer = ui.scroll({ key = "packages-scroll", flexGrow = 1, gap = 6 }, scrollItems)
  else
    listContainer = ui.column({ key = "empty-filler", flexGrow = 1 }, {})
  end

  local totalSelected = (zypperSelCount or 0) + (fpSelCount or 0)
  local totalSelectedBytes = (zypperSelBytes or 0) + (fpSelBytes or 0)

  local btnText
  if totalSelected == total then
    if totalSelectedBytes > 0 then
      btnText = tr("actions.update_all_size", { count = total, size = formatBytes(totalSelectedBytes) })
    else
      btnText = tr("actions.update_all")
    end
  else
    if totalSelectedBytes > 0 then
      btnText = tr("actions.update_selected_size", { count = totalSelected, size = formatBytes(totalSelectedBytes) })
    else
      btnText = tr("actions.update_selected", { count = totalSelected })
    end
  end

  local footerChildren = {}

  -- No heartbeat means the background service is not running: say so, because otherwise
  -- every button silently does nothing and the stale list looks like a normal one.
  if serviceStale() then
    table.insert(footerChildren, ui.row({
      key = "service-down-hint",
      align = "center",
      gap = 6,
      paddingV = 2,
    }, {
      ui.glyph({ name = "alert-triangle", size = 13, color = "error" }),
      ui.label({
        text = tr("status.service_unresponsive"),
        fontSize = 10,
        color = "on_surface_variant",
        flexGrow = 1,
        maxLines = 3,
      }),
    }))
  end

  -- An update that has been "in progress" for a quarter of an hour is far more likely a
  -- terminal dup that finished without telling us. Say how to clear it.
  if updatingStale(state) then
    table.insert(footerChildren, ui.row({
      key = "updating-stale-hint",
      align = "center",
      gap = 6,
      paddingV = 2,
    }, {
      ui.glyph({ name = "refresh", size = 13, color = "tertiary" }),
      ui.label({
        text = tr("status.updating_stale_hint"),
        fontSize = 10,
        color = "on_surface_variant",
        flexGrow = 1,
        maxLines = 3,
      }),
    }))
  end

  -- zypper reads a root-owned metadata cache; when the refresh through the helper failed
  -- the numbers above can be older than the repos, so say it instead of pretending.
  -- Two ways the numbers above can be older than the repos: the refresh failed, or nobody
  -- refreshed for a long time (interval checks read the cache when it looks current). Both
  -- are worth a line, because "no updates" is otherwise indistinguishable from "old data".
  -- packagekitd holding the zypp lock does not stop us from reading the cache: the list
  -- can be perfectly current while `sudo zypper dup` still refuses to run. Without this
  -- line the panel's "everything is up to date" is the only thing the user sees.
  if enableZypper and state and state.zypper
    and state.zypper.lock_holder == "packagekit" and not isBusy then
    table.insert(footerChildren, ui.row({
      key = "packagekit-lock-hint",
      align = "center",
      gap = 6,
      paddingV = 2,
    }, {
      ui.glyph({ name = "lock", size = 13, color = "tertiary" }),
      ui.label({
        text = tr("status.packagekit_lock"),
        fontSize = 10,
        color = "on_surface_variant",
        flexGrow = 1,
        maxLines = 3,
      }),
      ui.button({
        key = "btn-stop-packagekit",
        text = tr("actions.stop_packagekit"),
        glyph = "close",
        variant = "ghost",
        controlSize = "sm",
        enabled = not isBusy,
        tooltip = tr("actions.stop_packagekit_tooltip"),
        onClick = "onStopPackageKit",
      }),
    }))
  end

  local metaAge = state and state.zypper and state.zypper.metadata_age
  local metadataOld = metaAge and metaAge > 900
  if enableZypper and state and state.zypper
    and (state.zypper.metadata_stale or metadataOld) and not isBusy then
    -- Show why the refresh failed: without it the hint is unfalsifiable from the panel.
    local staleText
    if state.zypper.metadata_stale then
      staleText = tr("status.metadata_stale")
      local staleDetail = state.zypper.refresh_error
      if staleDetail and staleDetail ~= "" then
        staleText = staleText .. "  —  " .. staleDetail
      end
    else
      staleText = tr("status.metadata_old", { age = formatAge(metaAge) })
    end
    -- The reason only: the plugin no longer offers a privileged one-off refresh, so the fix
    -- named in the text is the one that keeps working (install the helper). The text comes
    -- from the service, so the two cannot disagree.
    table.insert(footerChildren, ui.row({
      key = "metadata-stale-hint",
      align = "center",
      gap = 6,
      paddingV = 2,
    }, {
      ui.glyph({ name = "alert-circle", size = 13, color = "tertiary" }),
      ui.label({
        text = staleText,
        fontSize = 10,
        color = "on_surface_variant",
        flexGrow = 1,
        maxLines = 4,
      }),
    }))
  end

  -- Another zypper-updater copy writing the same state key shows up here: the panel would
  -- otherwise render a list that this plugin never produced.
  local writerId = state and state.plugin_id
  if writerId and writerId ~= "" and writerId ~= "hjtan9809/zypper-updater" then
    table.insert(footerChildren, ui.label({
      key = "foreign-state-hint",
      text = tr("status.foreign_state", { id = writerId }),
      fontSize = 10,
      color = "tertiary",
      paddingV = 2,
      maxLines = 2,
    }))
  end

  local runningVersion = state and state.service_version
  if runningVersion and runningVersion ~= "" and pluginVersion ~= ""
    and runningVersion ~= pluginVersion then
    table.insert(footerChildren, ui.label({
      key = "version-mismatch-hint",
      text = tr("status.version_mismatch", { service = runningVersion, plugin = pluginVersion }),
      fontSize = 10,
      color = "tertiary",
      paddingV = 2,
      maxLines = 2,
    }))
  end

  table.insert(footerChildren, ui.separator({ orientation = "horizontal" }))
  table.insert(footerChildren, ui.row({ align = "center", gap = 8 }, {
    ui.button({
      key = "btn-update-all",
      text = btnText,
      glyph = "download",
      variant = "primary",
      flexGrow = 1,
      enabled = (totalSelected > 0 and not isBusy),
      onClick = "onUpdateAll",
    }),
  }))

  local footer = ui.column({ gap = 8 }, footerChildren)

  local panelChildren = {
    header,
  }
  if rebootBanner then
    table.insert(panelChildren, rebootBanner)
  end
  table.insert(panelChildren, card)
  if searchBar then
    table.insert(panelChildren, searchBar)
  end
  table.insert(panelChildren, listContainer)
  table.insert(panelChildren, footer)

  panel.render(ui.column({ flexGrow = 1, gap = 6, align = "stretch" }, panelChildren))
end

function onSearchChange(text)
  searchQuery = text or ""
  render()
end

function onClearSearch()
  searchQuery = ""
  render()
end

local lastAutoCheck = 0

function onOpen(_context)
  updateState = noctalia.state.get("update_state")
  -- A panel reopened by hand is not waiting for a close any more.
  pendingClose = false
  pruneExclusions(updateState)
  searchQuery = ""
  render()
  -- Opening the panel after a terminal update is the moment the user expects the list to
  -- be current. Ask the service once (throttled) instead of waiting for the next tick.
  if updatingStale(updateState) and os.time() - lastAutoCheck > 120 then
    lastAutoCheck = os.time()
    noctalia.state.set("service_command", { action = "check_now", ts = os.time() })
  end
end

function onClose()
  -- Panel close hook
end

function onCheckNow()
  optimisticChecking = not serviceStale()
  render()
  noctalia.state.set("service_command", { action = "check_now", ts = os.time() })
end

-- The terminal takes over from here; the panel's own progress view only matters for pkexec runs.
function acknowledgeClick()
  optimisticChecking = not serviceStale()
  render()
end

-- With the run going to a terminal, a panel floating above it only gets in the way - but
-- only once the update is really running. `runInTerminal` can refuse to launch, and the
-- service reports that by publishing an error while keeping the list; closing on the click
-- itself made that error invisible. So the close is armed here and executed on the state
-- change that says "an update started".
local function armClose()
  if noctalia.getConfig("update_in_terminal") == false then
    return
  end
  pendingClose = true
end

-- Releases the zypp lock packagekitd keeps after its own transaction, then re-checks so
-- the panel reflects the state that has just become reachable.
function onStopPackageKit()
  -- One command only: the panel writes a single state key, so a second write in the same
  -- callback would replace this one before the service saw it. The service schedules the
  -- re-check by itself once the terminal has had time to stop the daemon.
  noctalia.state.set("service_command", {
    action = "stop_packagekit",
    ts = os.time(),
  })
  -- No panel.close(): the user stays here to watch the list refresh.
  acknowledgeClick()
end

function onUpdateAll()
  acknowledgeClick()
  local excludedZypperList = {}
  local seenZypper = {}
  if updateState and updateState.zypper and updateState.zypper.packages then
    for _, pkg in ipairs(updateState.zypper.packages) do
      local k = getZypperKey(pkg)
      if excludedZypper[k] and not seenZypper[k] then
        seenZypper[k] = true
        table.insert(excludedZypperList, k)
      end
    end
  end

  local selectedFlatpakList = {}
  if updateState and updateState.flatpak and updateState.flatpak.packages then
    for _, pkg in ipairs(updateState.flatpak.packages) do
      local k = getFlatpakKey(pkg)
      if not excludedFlatpak[k] then
        table.insert(selectedFlatpakList, k)
      end
    end
  end

  noctalia.state.set("service_command", {
    action = "update_all",
    excluded_zypper = excludedZypperList,
    selected_flatpak = selectedFlatpakList,
    ts = os.time(),
  })
  armClose()
end

function onUpdateZypper()
  acknowledgeClick()
  local excludedZypperList = {}
  local seenZypper = {}
  if updateState and updateState.zypper and updateState.zypper.packages then
    for _, pkg in ipairs(updateState.zypper.packages) do
      local k = getZypperKey(pkg)
      if excludedZypper[k] and not seenZypper[k] then
        seenZypper[k] = true
        table.insert(excludedZypperList, k)
      end
    end
  end

  noctalia.state.set("service_command", {
    action = "update_zypper",
    excluded_zypper = excludedZypperList,
    ts = os.time(),
  })
  armClose()
end

function onUpdateFlatpak()
  acknowledgeClick()
  local selectedFlatpakList = {}
  if updateState and updateState.flatpak and updateState.flatpak.packages then
    for _, pkg in ipairs(updateState.flatpak.packages) do
      local k = getFlatpakKey(pkg)
      if not excludedFlatpak[k] then
        table.insert(selectedFlatpakList, k)
      end
    end
  end

  noctalia.state.set("service_command", {
    action = "update_flatpak",
    selected_flatpak = selectedFlatpakList,
    ts = os.time(),
  })
  armClose()
end

function onOpenSettings()
  noctalia.openSettings()
end

function onClosePanel()
  panel.close()
end

-- Subscribe to state changes from background service
noctalia.state.watch("update_state", function(newState)
  updateState = newState
  optimisticChecking = false
  pruneExclusions(newState)
  if pendingClose then
    pendingClose = false
    -- A refused launch (and a failed update) arrives as an error with the packages still
    -- pending: keep the panel open so the reason is readable, buttons still usable.
    local status = newState and newState.status
    if status ~= "ERROR" then
      panel.close()
      return
    end
  end
  render()
end)

render()