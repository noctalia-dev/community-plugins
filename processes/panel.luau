--!nonstrict

local g_plugin_version = "3.0.0"

-- Data from the nvtop command, which is updated in real-time.
local g_data = nil

-- Set when stats.py finished with error
local g_error_message = nil

-- The PID of the stats.py process, which is used to terminate the process when the panel is closed.
local g_procs_pid = -1

-- Context for ordering processes in the panel.
local g_order_by_context = "mem"

-- Whether to show view options in the panel.
local g_show_view_options = false

-- Whether to show user processes in the panel.
local g_show_user_processes = true

-- Show applications in the processes list
local view_show_apps = noctalia.getConfig("show_apps")

-- Show processes in the processes list
local view_show_processes = noctalia.getConfig("show_processes")

-- Forward declaration of the render function to allow it to be called from other functions.
local render
local write_stats_params

-- Update time in seconds since the epoch. Used to track when the data was last updated.
local g_update_time = 0

-- Cache for processes UI tree to improve performance.
local g_processes_cache = nil

-- The PID of the process currently being viewed in the info block.
-- This var set on process row click
local g_process_view_pid = nil

-- The data of the process currently being viewed in the info block.
-- This var set on process row click
local g_process_view_data = nil

-- The text of search query
local g_search_query = ""

-- The part of search input control key. Used to set focus to the input when required.
local g_search_query_ctl_key = 0

-- The key of the info row currently being hovered. Used to change the row's appearance on hover.
local g_info_row_hover_key = ""

-- The key of the value currently being hovered in the process view. Used to change the appearance of the value on hover.
local g_process_view_hover_key = nil

local g_theme_cpu = {
    light = {
        fill = noctalia.getConfig("color_light_cpu_fill") or "primary",
        track = noctalia.getConfig("color_light_cpu_track") or  "surface",
        value = noctalia.getConfig("color_light_cpu_value") or "on_surface",
        label = noctalia.getConfig("color_light_cpu_label") or "on_primary_container",
        subtext = noctalia.getConfig("color_light_cpu_subtext") or "on_surface_variant",
    },
    dark = {
        fill = noctalia.getConfig("color_dark_cpu_fill") or "primary",
        track = noctalia.getConfig("color_dark_cpu_track") or  "surface",
        value = noctalia.getConfig("color_dark_cpu_value") or "on_surface",
        label = noctalia.getConfig("color_dark_cpu_label") or "on_primary_container",
        subtext = noctalia.getConfig("color_dark_cpu_subtext") or "on_surface_variant"
    },
}

local g_theme_mem = {
    light = {
        fill = noctalia.getConfig("color_light_mem_fill") or "primary",
        track = noctalia.getConfig("color_light_mem_track") or  "surface",
        value = noctalia.getConfig("color_light_mem_value") or "on_surface",
        label = noctalia.getConfig("color_light_mem_label") or "on_primary_container",
        subtext = noctalia.getConfig("color_light_mem_subtext") or "on_surface_variant",
    },
    dark = {
        fill = noctalia.getConfig("color_dark_mem_fill") or "primary",
        track = noctalia.getConfig("color_dark_mem_track") or  "surface",
        value = noctalia.getConfig("color_dark_mem_value") or "on_surface",
        label = noctalia.getConfig("color_dark_mem_label") or "on_primary_container",
        subtext = noctalia.getConfig("color_dark_mem_subtext") or "on_surface_variant",
    },
}

-- Get the file path for the stats data.
local function get_params_file_path()
    local path = noctalia.getenv("XDG_RUNTIME_DIR") or "/dev/shm"
    return path .. "/noctalia_tordex_procs_params"
end

-- Reset the processes cache. This is useful when the underlying data changes and the UI needs to be refreshed.
local function reset_processes_cache()
    g_processes_cache = nil
end

-- Helper function to check if a string starts with a given prefix.
local function starts_with(str: string, prefix: string): boolean
    return string.sub(str, 1, #prefix) == prefix
end

-- Format memory size in bytes to a human-readable string in M or G.
local function format_memory_size(size_in_bytes, show_B)
    show_B = show_B or false
    if size_in_bytes == nil then
        return "0" .. (show_B and " B" or "")
    end

    local size_in_units = size_in_bytes
    if size_in_units < 1024 then
        return tostring(size_in_bytes) .. (show_B and " B" or "")
    end

    size_in_units = size_in_units / 1024
    if size_in_units < 1024 then
        return string.format("%.1f K", size_in_units)
    end

    size_in_units = size_in_units / 1024
    if size_in_units < 1024 then
        return string.format("%.1f M", size_in_units)
    end

    size_in_units = size_in_units / 1024
    return string.format("%.1f G", size_in_units)
end

-- Render a message when there is no data available.
local function render_no_data_message()
    if g_data == nil then
        if g_error_message == nil then
            panel.render(ui.row({
                key = "no-data-row",
                fill = "surface_container",
                border = "outline_variant",
                padding = 16,
                radius = 12,
                gap = 8,
            },{
                ui.glyph({
                    key = "no-data-glyph",
                    name = "info-circle",
                    color = "on_surface_variant",
                    size = 20,
                }),
                ui.label({
                    key = "no-data-label",
                    text = noctalia.tr("procs.nodata"),
                    color = "on_surface_variant",
                    fontSize = 20,
                })
            }))
        else
            panel.render(ui.column({
                key = "no-data-row",
                fill = "error",
                border = "outline_variant",
                padding = 16,
                radius = 12,
                gap = 8,
            },{
                ui.row({
                    key = "no-data-row",
                    fill = "error",
                    gap = 8,
                },{
                    ui.glyph({
                        key = "no-data-glyph",
                        name = "exclamation-circle",
                        color = "on_error",
                        size = 20,
                    }),
                    ui.label({
                        key = "no-data-label",
                        text = noctalia.tr("procs.nodata"),
                        color = "on_error",
                        fontSize = 20,
                    })
                }),
                ui.label({
                    key = "no-data-label",
                    text = g_error_message,
                    color = "on_error",
                })
            }))
        end
        return true
    end
    return false
end

-- Render a single row of system information with a glyph and text.
local function render_system_info_row(glyph, text)
    local row_key = "info-row-" .. glyph

    local fill = "on_surface_variant/0.0"
    local color = "on_surface_variant"
    if row_key == g_info_row_hover_key then
        color = "on_hover"
        fill = "hover"
    end

    return ui.row({
        key = row_key,
        gap = 8,
        radius = 16,
        paddingH = 8,
        paddingV = 2,
        fill = fill,
        onClick = function()
            if noctalia.copyToClipboard(text, "text/plain") then
                noctalia.notify(noctalia.tr("procs.copied_to_clipboard"), text)
            else
                noctalia.notify(noctalia.tr("procs.copy_failed"), text)
            end
        end,
        onHover = function(state, key)
            local old_state = g_info_row_hover_key
            if state == "true" then
                g_info_row_hover_key = key
            else
                g_info_row_hover_key = ""
            end
            if old_state ~= g_info_row_hover_key then
                render()
            end
        end,
    },{
        ui.glyph({
            key = row_key .. "-glyph",
            name = glyph,
            color = color,
            size = 12,
        }),
        ui.label({
            key = row_key .. "-label",
            text = text,
            color = color,
            maxLines = 1,
            fontSize = 12,
        }),
    })
end

-- Render the system information section.
local function render_system_info()
    local children = {}

    if g_data.distro_info.pretty_name ~= nil then
        table.insert(children, render_system_info_row("device-desktop", g_data.distro_info.pretty_name))
    else
        table.insert(children, render_system_info_row("device-desktop", noctalia.tr("procs.system_info.unknown")))
    end

    if g_data.system_stats.kernel_version ~= nil then
        table.insert(children, render_system_info_row("copy", g_data.system_stats.kernel_version))
    end

    if g_data.system_stats.cpu_name ~= nil then
        table.insert(children, render_system_info_row("cpu", g_data.system_stats.cpu_name))
    end

    if g_data.system_stats.board ~= nil then
        table.insert(children, render_system_info_row("artboard", g_data.system_stats.board))
    end

    if g_data.system_stats.uptime ~= nil then
        local uptime_seconds = g_data.system_stats.uptime
        local uptime_days = math.floor(uptime_seconds / (24 * 3600))
        local uptime_hours = math.floor((uptime_seconds % (24 * 3600)) / 3600)
        local uptime_minutes = math.floor((uptime_seconds % 3600) / 60)
        local uptime_str = string.format("%d %s %d %s %d %s",
                uptime_days, noctalia.trp("days", uptime_days),
                uptime_hours, noctalia.trp("hours", uptime_hours),
                uptime_minutes, noctalia.trp("minutes", uptime_minutes))

        table.insert(children, render_system_info_row("clock", uptime_str))
    end

    return ui.column({
        key = "system-info-column",
        flexGrow = 1,
    }, children)
end

-- Render the view options section.
local function render_view_options()

    return ui.row({ flexGrow = 1 }, {
        ui.column({
            key = "view-options-column",
            gap = 8,
        },{
            ui.row({
                gap = 8,
                radius = 16,
                paddingH = 8,
            },{
                ui.label({
                    text = noctalia.tr("settings.show_apps.label"),
                    color = "on_surface_variant",
                    maxLines = 1,
                }),
                ui.spacer({ flexGrow = 1 }),
                ui.toggle({
                    key = "toggle-show-apps",
                    checked = view_show_apps,
                    onChange = function(new_value)
                        view_show_apps = new_value == "true"
                        reset_processes_cache()
                        render()
                    end
                })
            }),
            ui.row({
                gap = 8,
                radius = 16,
                paddingH = 8,
            },{
                ui.label({
                    text = noctalia.tr("settings.show_processes.label"),
                    color = "on_surface_variant",
                    maxLines = 1,
                }),
                ui.spacer({ flexGrow = 1 }),
                ui.toggle({
                    key = "toggle-show-processes",
                    checked = view_show_processes,
                    onChange = function(new_value)
                        view_show_processes = new_value == "true"
                        reset_processes_cache()
                        render()
                    end
                })
            }),
        })
    })
end

-- Render a label for a process view row.
local function render_process_view_label(text)
    return ui.label({
        text = text,
        maxLines = 1,
        fontSize = 12,
        color = "on_surface_variant",
    })
end

-- Render a value for a process view row, with optional hover and click behavior.
local function render_process_view_value(text, align, hover_key)
    local ret = ui.label({
        text = text,
        maxLines = 1,
        fontSize = 12,
        flexGrow = 1,
        textAlign = align,
        color = "on_surface"
    })

    if hover_key then
        local new_ret = ui.column({
            flexGrow = 1,
        }, {ret})
        new_ret.props.key = hover_key
        new_ret.props.onHover = function(state, key)
            local old_state = g_process_view_hover_key
            if state == "true" then
                g_process_view_hover_key = hover_key
            else
                g_process_view_hover_key = nil
            end
            if old_state ~= g_process_view_hover_key then
                render()
            end
        end
        new_ret.props.onClick = function()
            noctalia.copyToClipboard(text, "text/plain")
            noctalia.notify(noctalia.tr("procs.copied_to_clipboard"), text)
        end
        if g_process_view_hover_key == hover_key then
            ret.props.color = "on_hover"
            new_ret.props.fill = "hover"
        else
            ret.props.color = "on_surface"
            new_ret.props.fill = "on_hover/0.0"
        end
        ret = new_ret
    end
    return ret
end

-- Implementation for rendering the detailed view of a single process.
local function render_process_view()
    if g_process_view_data == nil then
        return
    end

    local children = {}
    table.insert(children,
        ui.column({
            paddingV = 1,
            gap = 2,
        }, {
            ui.button({
                key = "kill-process",
                tooltip = noctalia.tr("procs.process_buttons.kill"),
                glyph = "square-x",
                controlSize = "sm",
                variant = "destructive",
                enabled = g_process_view_data.uid == g_data.system_stats.uid,
                onClick = function()
                    noctalia.runAsync({"kill", tostring(g_process_view_pid)})
                    g_process_view_data = nil
                    g_process_view_pid = nil
                    render()
                end
            }),
            ui.button({
                key = "force-kill-process",
                tooltip = noctalia.tr("procs.process_buttons.force_kill"),
                glyph = "skull",
                controlSize = "sm",
                variant = "destructive",
                enabled = g_process_view_data.uid == g_data.system_stats.uid,
                onClick = function()
                    noctalia.runAsync({"kill", "-9", tostring(g_process_view_pid)})
                    g_process_view_data = nil
                    g_process_view_pid = nil
                    render()
                end
            }),
            ui.spacer({ flexGrow = 1 }),
            ui.button({
                key = "close-process-view",
                tooltip = noctalia.tr("procs.process_buttons.cancel"),
                glyph = "cancel",
                controlSize = "sm",
                variant = "primary",
                onClick = function()
                    g_process_view_data = nil
                    g_process_view_pid = nil
                    render()
                end
            }),
        })
    )

    table.insert(children, ui.separator({ orientation = "auto", color = "on_surface_variant" }))

    table.insert(children, ui.column({},
    {
        render_process_view_label("comm:"),
        render_process_view_label("PID:"),
        render_process_view_label("PPID:"),
        render_process_view_label("exe:"),
        render_process_view_label("cmdline:"),
        render_process_view_label("cpu:"),
    }))

    table.insert(children, ui.column({
        flexGrow = 4,
    }, {
        render_process_view_value(g_process_view_data.comm, "start", "process_view_comm"),
        render_process_view_value(tostring(g_process_view_data.pid), "start", "process_view_pid"),
        render_process_view_value(tostring(g_process_view_data.ppid), "start", "process_view_ppid"),
        render_process_view_value(g_process_view_data.exe, "start", "process_view_exe"),
        render_process_view_value(g_process_view_data.cmdline, "start", "process_view_cmdline"),
        render_process_view_value(tostring(g_process_view_data.cpu) .. "%", "start"),
    }))

    table.insert(children, ui.separator({ orientation = "auto", color = "on_surface_variant" }))

    table.insert(children, ui.column({},
    {
        render_process_view_label("private:"),
        render_process_view_label("shared:"),
        render_process_view_label("mem:"),
        render_process_view_label("swap:"),
        render_process_view_label("io read:"),
        render_process_view_label("io write:"),
    }))

    table.insert(children, ui.column({
        flexGrow = 1,
    }, {
        render_process_view_value(format_memory_size(g_process_view_data.private), "end"),
        render_process_view_value(format_memory_size(g_process_view_data.shared), "end"),
        render_process_view_value(format_memory_size(g_process_view_data.mem), "end"),
        render_process_view_value(format_memory_size(g_process_view_data.swap), "end"),
        render_process_view_value(format_memory_size(g_process_view_data.io_read, true) .. "/s", "end"),
        render_process_view_value(format_memory_size(g_process_view_data.io_write, true) .. "/s", "end"),
    }))

    table.insert(children, ui.separator({ orientation = "auto", color = "on_surface_variant" }))

    return children
end

local function render_gauge(progress, label, text1, text2, text3, theme)
    return ui.row({width = 110, height = 110, align = "center"}, {
        ui.ring({
            key = label .. "-ring",
            progress = progress,
            thickness = 10,
            track = theme["track"],
            fill = theme["fill"],
            width = 110,
            height = 110,
        }),
        ui.column({ width = 110,translateX = -110, gap = 4 }, {
            ui.label({
                key = label .. "-text1",
                text = text1 or "",
                width = 110,
                color = theme["value"],
                fontSize = 16,
                fontWeight = "bold",
                textAlign = "center"
            }),
            ui.label({
                key = label .. "-text2",
                text = text2 or "",
                fontSize = 14,
                color = theme["label"],
                width = 110,
                textAlign = "center"
            }),
            ui.label({
                key = label .. "-text3",
                text = text3 or "",
                width = 110,
                fontSize = 12,
                color = theme["subtext"],
                textAlign = "center"
            })
        })
    })
end

-- Render the system information.
local function render_info()
    local children = {}

    if g_process_view_data ~= nil then
        children = render_process_view()
    else
        if g_data.distro_info.icon_path ~= nil then
            table.insert(children, ui.image({
                key = "img-distro",
                path = g_data.distro_info.icon_path,
                width = 110,
                height = 110,
            }))
        end

        if g_show_view_options then
            table.insert(children, render_view_options())
        else
            table.insert(children, render_system_info())
        end
    end

    if g_data ~= nil and g_data["system_stats"] ~= nil then
        local system_stats = g_data["system_stats"]
        local mode
        if noctalia.isDarkMode() then
            mode = "dark"
        else
            mode = "light"
        end
        table.insert(
            children,
            render_gauge(system_stats["cpu_percent"] / 100.0, "cpu",
                            string.format("%.0f%%", system_stats["cpu_percent"]),
                            "CPU",
                            system_stats["cpu_temp"], g_theme_cpu[mode])
        )
        table.insert(
            children,
            render_gauge(system_stats["mem_percent"] / 100.0, "mem",
                            string.format("%.0fG", system_stats["mem_used"] / (1024 * 1024 * 1024)),
                            "Memory",
                            string.format("+%.0fG", system_stats["mem_free"] / (1024 * 1024 * 1024)), g_theme_mem[mode])
        )
    end

    return ui.row({
        key = "info-row",
        gap = 8,
        padding = 8,
        radius = 12,
        border = "outline_variant",
        fill = "surface_container",
        borderWidth = 1,
    }, children)
end

-- Define the process data columns to display in the panel.
local g_processes_data = {
    {
        data_key = "name",
        label = noctalia.tr("procs.process.name.label"),
        tip = noctalia.tr("procs.process.name.tip"),
        flexGrow = 4,
        textAlign = "start",
        process_value = function(value) return value end,
        sort_value = function(value) return value end
    },
    {
        data_key = "cpu",
        label = noctalia.tr("procs.process.cpu.label"),
        tip = noctalia.tr("procs.process.cpu.tip"),
        flexGrow = 1.5,
        textAlign = "end",
        process_value = function(value) return tostring(value) .. "%" end,
        sort_value = function(value) return value end
    },
    {
        data_key = "mem",
        label = noctalia.tr("procs.process.mem.label"),
        tip = noctalia.tr("procs.process.mem.tip"),
        flexGrow = 2.0,
        textAlign = "end",
        process_value = function(value) return format_memory_size(value) end,
        sort_value = function(value) return value end
    },
    {
        data_key = "swap",
        label = noctalia.tr("procs.process.swap.label"),
        tip = noctalia.tr("procs.process.swap.tip"),
        flexGrow = 2.0,
        textAlign = "end",
        process_value = function(value) return format_memory_size(value) end,
        sort_value = function(value) return value end
    },
    {
        data_key = "io",
        label = noctalia.tr("procs.process.disk.label"),
        tip = noctalia.tr("procs.process.disk.tip"),
        flexGrow = 2.0,
        textAlign = "end",
        process_value = function(value) return format_memory_size(value, true) .. "/s" end,
        sort_value = function(value) return value end
    },
    {
        data_key = "pid",
        label = noctalia.tr("procs.process.pid.label"),
        tip = noctalia.tr("procs.process.pid.tip"),
        flexGrow = 2,
        textAlign = "end",
        process_value = function(value) return tostring(value or "") end,
        sort_value = function(value) return value end
    },
    {
        data_key = "username",
        label = noctalia.tr("procs.process.username.label"),
        tip = noctalia.tr("procs.process.username.tip"),
        flexGrow = 2.0,
        textAlign = "start",
        process_value = function(value) return value end,
        sort_value = function(value) return value end
    },
}

-- Converts context value to a valid order_by key, handling the "-" prefix for descending order.
local function get_order_by(context)
    local clear_context = context
    if context:sub(1, 1) == "-" then
        clear_context = context:sub(2)
    end
    for col_idx = 1, #g_processes_data do
        local column = g_processes_data[col_idx]
        if column.data_key == clear_context then
            local ret = column.data_key
            if context:sub(1, 1) == "-" then
                ret = "-" .. column.data_key
            end
            return ret
        end
    end
    return "mem"
end

write_stats_params = function()
        local stats_params = g_order_by_context;
    if g_show_user_processes then
        stats_params = stats_params .. "\n" .. "user"
    else
        stats_params = stats_params .. "\n" .. "system"
    end
    stats_params = stats_params .. "\n" .. g_search_query

    noctalia.writeFile(get_params_file_path(), stats_params)
end

local function set_order_by(order_by)
    g_order_by_context = get_order_by(order_by)
    write_stats_params()
end

-- Render the header row for the process list, with sortable columns.
local function render_processes_header()
    local children = {}
    local order_by = get_order_by(g_order_by_context)
    for col_idx = 1, #g_processes_data do
        local column = g_processes_data[col_idx]
        local sort_indicator = ""
        if order_by == column.data_key then
            sort_indicator = "▼ "
        elseif order_by == "-" .. column.data_key then
            sort_indicator = "▲ "
        end
        table.insert(children, ui.button({
            key = "processes-header-" .. column.data_key,
            text = sort_indicator .. column.label,
            tooltip = column.tip,
            flexGrow = column.flexGrow,
            variant = "ghost",
            controlSize = "sm",
            fontSize = 10,
            selected = order_by == column.data_key or order_by == "-" .. column.data_key,
            onClick = function()
                if column.data_key == g_order_by_context then
                    set_order_by("-" .. column.data_key)
                else
                    set_order_by(column.data_key)
                end
                reset_processes_cache()
                render()
            end
        }))
    end
    return ui.row({
        key = "processes-header-row",
        gap = 8,
        fill = "surface_container",
        radius = 8,
    }, children)
end

-- Track the hover state for process rows.
local g_hover_row_key = nil

-- Track the expand/collapse state for process groups.
local g_group_expand_state = {}

-- Track the expand/collapse state for the applications section.
local g_apps_expanded = true

-- Track the expand/collapse state for the all processes section.
local g_all_processes_expanded = true

local function toggle_group_expand_state(group_key)
    if g_group_expand_state[group_key] == nil then
        g_group_expand_state[group_key] = true
    else
        g_group_expand_state[group_key] = not g_group_expand_state[group_key]
    end
end

local function is_group_expanded(group_key)
    return g_group_expand_state[group_key] == true
end

-- Render the header row for a specific type of processes (applications or all processes).
local function render_processes_type_header(is_app)
    local children = {}
    local expanded
    if is_app then
        expanded = g_apps_expanded
    else
        expanded = g_all_processes_expanded
    end

    local header_text = ""
    local row_key = "header"
    if is_app then
        header_text = noctalia.tr("procs.applications_header")
        row_key = row_key .. "-app"
    else
        header_text = noctalia.tr("procs.processes_header")
        row_key = row_key .. "-all"
    end

    if expanded then
        table.insert(children, ui.glyph({
            name = "chevron-down",
            color = "on_surface_variant",
        }))
    else
        table.insert(children, ui.glyph({
            name = "chevron-right",
            color = "on_surface_variant",
        }))
    end

    table.insert(children, ui.label({
        text = header_text,
        fontWeight = "bold",
        maxLines = 1,
        flexGrow = 1,
        color = "secondary",
    }))

    return ui.row({
            key = row_key,
            gap = 8,
            padding = 1,
            radius = 2,
            onClick = function()
                if is_app then
                    g_apps_expanded = not g_apps_expanded
                else
                    g_all_processes_expanded = not g_all_processes_expanded
                end
                reset_processes_cache()
                render()
            end
        }, children)
end

-- Update the processes list in cache based on hover state.
local function update_processes_hover_cache(default_hover_fill, default_hover_color)
    if g_processes_cache == nil then
        return
    end
    for idx = 1, #g_processes_cache do
        local rows = g_processes_cache[idx].children
        for rows_idx = 1, #rows do
            local process_row = rows[rows_idx]
            if process_row.type == "row" then
                if g_hover_row_key == process_row.props.key then
                    process_row.props.fill = default_hover_fill
                    process_row.props.borderWidth = 1
                else
                    process_row.props.fill = "surface/0.0"
                    process_row.props.borderWidth = 0
                end
                for child_idx = 1, #process_row.children do
                    local label = process_row.children[child_idx].label
                    if label ~= nil then
                        if g_hover_row_key == process_row.props.key then
                            label.props.color = default_hover_color
                        else
                            label.props.color = "on_surface"
                        end
                    end
                end
            end
        end
    end
end


-- Render the list of processes for the selected GPU, with sortable columns.
local function render_processes(processes, level, holder)
    holder = holder or false
    level = level or 0
    local key_prefix = "proc-"
    local children = {}
    local rows_holders = {}
    local children_N = 0
    local order_by = get_order_by(g_order_by_context)
    local default_hover_fill = noctalia.getConfig("process_hover_background") or "surface_container"
    local default_hover_color = noctalia.getConfig("process_hover_color") or "on_surface_variant"
    for row_idx = 1, #processes do
        local process = processes[row_idx]

        -- limit the number of rows displayed in application or group to prevent "exceeded CPU budget" error
        if not holder and row_idx > 100 then
            break
        end

        children_N = children_N + 1
        local process_key = key_prefix .. "row-" .. process.key
        local is_hovered = g_hover_row_key == process_key

        if g_process_view_pid and g_process_view_pid == process.pid then
            for key, value in process do
                    g_process_view_data[key] = value
            end
        end

        local columns_num = #g_processes_data
        local process_children = table.create(columns_num)

        for col_idx = 1, columns_num do
            local column = g_processes_data[col_idx]
            local fill = "surface/0.0"
            local color = is_hovered and default_hover_color or "on_surface"
            local fontWeight = "medium"
            if order_by == column.data_key or order_by == "-" .. column.data_key then
                fill = noctalia.getConfig("sort_column_background") or "surface_container"
                color = noctalia.getConfig("sort_column_color") or "on_surface_variant"
                fontWeight = "bold"
            end

            local value_label = ui.label({
                            key = process_key .. "-col-" .. tostring(col_idx) .. "-" .. tostring(level) .. "-label",
                            text = if process[column.data_key] ~= 0 then column.process_value(process[column.data_key]) else "—",
                            maxLines = 1,
                            flexGrow = 1,
                            color = color,
                            textAlign = column.textAlign,
                            fontWeight = fontWeight,
                        })


            if col_idx == 1 then
                local marker_glyph = nil
                if process.processes ~= nil then
                    if is_group_expanded(process.key) then
                        marker_glyph = "chevron-down"
                    else
                        marker_glyph = "chevron-right"
                    end
                end
                process_children[col_idx] = ui.column({
                    flexGrow = column.flexGrow,
                    paddingH = 2,
                    paddingV = 1,
                    fill = fill,
                    radius = 16,
                }, {
                    ui.row({
                        key = process_key .. "-col-" .. tostring(col_idx) .. "-" .. tostring(level) .. "-row",
                        flexGrow = 1,
                        gap = 4,
                    }, {
                        ui.spacer({
                            key = process_key .. "-col-" .. tostring(col_idx) .. "-" .. tostring(level) .. "-spacer",
                            width = 8 * level * (col_idx == 1 and 1 or 0),
                            flexGrow = 0,
                        }),
                        ui.glyph({
                            key = process_key .. "-col-" .. tostring(col_idx) .. "-" .. tostring(level) .. "-glyph",
                            size = 12,
                            name = marker_glyph,
                        }),
                        ui.image({
                            key = process_key .. "-col-" .. tostring(col_idx) .. "-" .. tostring(level) .. "-icon-" .. process.icon,
                            path = g_data.icons[process.icon],
                            width = 16,
                            height = 16,
                        }),
                        value_label
                    })
                })
            else
                process_children[col_idx] = ui.column({
                    key = process_key .. "-col-" .. tostring(col_idx) .. "-" .. tostring(level) .. "-column",
                    flexGrow = column.flexGrow,
                    paddingH = 8,
                    paddingV = 1,
                    fill = fill,
                    radius = 16,
                }, { value_label })
            end
            -- We don't change color for "order by" column, so don't save the reference for it
            if not (order_by == column.data_key or order_by == "-" .. column.data_key) then
                -- Save refference to the value label for update_processes_hover_cache
                process_children[col_idx].label = value_label
            end
        end

        children[children_N] = ui.row({
            key = process_key,
            gap = 8,
            paddingV = 1,
            radius = 16,
            fill = is_hovered and default_hover_fill or "surface/0.0",
            onHover = function(state, key)
                local old_state = g_hover_row_key
                if state == "true" then
                    g_hover_row_key = process_key
                else
                    g_hover_row_key = nil
                end
                if old_state ~= g_hover_row_key then
                    update_processes_hover_cache(default_hover_fill, default_hover_color)
                    render()
                end
            end,
            onClick = function()
                if process.processes ~= nil then
                    toggle_group_expand_state(process.key)
                    reset_processes_cache()
                    render()
                elseif g_process_view_pid == nil or g_process_view_pid ~= process.pid then
                    g_process_view_pid = process.pid
                    g_process_view_data = process
                    local plugin_dir = noctalia.pluginDir()
                    noctalia.runAsync({"python3", plugin_dir .. "/scripts/enrich.py", tostring(process.pid)}, function(result)
                        if result.exitCode == 0 then
                            local data = noctalia.json.decode(result.stdout)
                            if data ~= nil then
                                g_process_view_data.exe = data.exe
                                g_process_view_data.cmdline = data.cmdline
                                g_process_view_data.comm = data.comm
                                render()
                            end
                        end
                    end)
                    render()
                else
                    g_process_view_pid = nil
                    g_process_view_data = nil
                    render()
                end
            end
        }, process_children)
        if process.processes ~= nil and is_group_expanded(process.key) then
            local group_processes_children = render_processes(process.processes, level + 1, false)
            table.move(group_processes_children, 1, #group_processes_children, children_N + 1, children)
            children_N = children_N + #group_processes_children
        end
        if children_N > 100 and holder then
            rows_holders[#rows_holders + 1] = ui.column({ gap = 4 }, children)
            children = {}
            children_N = 0
        end

    end

    if children_N > 0 and holder then
        rows_holders[#rows_holders + 1] = ui.column({ gap = 4 }, children)
    end

    -- For processes within applications we return the children directly instead of the rows_holders.
    if  not holder then
        return children
    end

    return rows_holders
end

-- Render the header block for the processes panel.
local function render_header_block()
    return {
        ui.row({ key = "header", gap = 4, align = "center" }, {
            ui.glyph({ name = "device-desktop-analytics", size = 16 }),
            ui.label({
                key = "title",
                text = noctalia.tr("title"),
                fontSize = 16,
                fontWeight = "bold",
                color = "on_surface",
            }),
            ui.spacer({ key = "title-gap-2", flexGrow = 0, width = 8 }),
            ui.button({
                key = "show_user_processes",
                glyph = "user",
                text = noctalia.tr("user_processes_label"),
                variant = "default",
                controlSize = "sm",
                tooltip = noctalia.tr("user_processes_tip"),
                selected = g_show_user_processes,
                onClick = function()
                    g_show_user_processes = true
                    write_stats_params()
                    render()
                end,
            }),
            ui.button({
                key = "show_system_processes",
                glyph = "cpu",
                text = noctalia.tr("system_processes_label"),
                variant = "default",
                controlSize = "sm",
                tooltip = noctalia.tr("system_processes_tip"),
                selected = not g_show_user_processes,
                onClick = function()
                    g_show_user_processes = false
                    write_stats_params()
                    render()
                end,
            }),
            ui.spacer({ key = "title-gap-2", flexGrow = 1 }),
            ui.glyph({ name = "search", size = 16 }),
            ui.input({
                key = "search-" .. tostring(g_search_query_ctl_key),
                placeholder = noctalia.tr("search_placeholder"),
                flexGrow = 6,
                controlSize = "sm",
                value = g_search_query,
                focus = true,
                onSubmit = function(value)
                    g_search_query = value
                    write_stats_params()
                    render()
                end
            }),
            ui.button({
                key = "clear_search",
                glyph = "x",
                variant = "default",
                enabled = g_search_query ~= "",
                tooltip = noctalia.tr("tip_clear_search"),
                onClick = function()
                    g_search_query = ""
                    g_search_query_ctl_key = g_search_query_ctl_key + 1
                    write_stats_params()
                    render()
                end,
            }),
            ui.spacer({ key = "title-gap-2", flexGrow = 1 }),
            ui.button({
                key = "options",
                glyph = "adjustments-horizontal",
                variant = "ghost",
                tooltip = noctalia.tr("tip_options"),
                selected = g_show_view_options,
                onClick = function()
                    g_show_view_options = not g_show_view_options
                    render()
                end,
            }),
            ui.button({
                key = "settings",
                glyph = "settings",
                variant = "ghost",
                tooltip = noctalia.tr("tip_settings"),
                onClick = function()
                    noctalia.openSettings()
                end,
            }),
            ui.button({
                key = "close",
                glyph = "close",
                variant = "ghost",
                tooltip = noctalia.tr("tip_close"),
                onClick = function()
                    panel.close()
                end,
            }),
        }),
    }
end

-- Render the processes block with caching
local function render_processes_block()
    if g_processes_cache ~= nil then
        return g_processes_cache
    end

    local rows
    local children = {}

    if g_search_query == "" then
        if not g_show_user_processes then
            rows = render_processes(g_data.system_processes, 0, true)
            table.move(rows, 1, #rows, #children + 1, children)
        else
            local have_apps = view_show_apps
            if #g_data.applications == 0 then
                have_apps = false
            end

            if have_apps then
                local level = 0
                if view_show_processes then
                    table.insert(children, render_processes_type_header(true))
                    level = 1
                end
                if g_apps_expanded or not view_show_processes then
                    rows = render_processes(g_data.applications, level, true)
                    table.move(rows, 1, #rows, #children + 1, children)
                end
            end

            if view_show_processes then
                local level = 0
                if have_apps then
                    level = 1
                    table.insert(children, render_processes_type_header(false))
                end
                if g_all_processes_expanded or not have_apps then
                    rows = render_processes(g_data.user_processes, level, true)
                    table.move(rows, 1, #rows, #children + 1, children)
                end
            end
        end
    else
        rows = render_processes(g_data.processes, 0, true)
        table.move(rows, 1, #rows, #children + 1, children)
    end

    g_processes_cache = children
    return children
end

-- Render the entire panel
render = function()
    if render_no_data_message() then
        return
    end

    local children = render_header_block()

    local processes_block = render_processes_block()

    local info = noctalia.tr("last_update") .. ": " .. os.date("%H:%M:%S", g_update_time)
    info = info .. "   " .. noctalia.tr("total_processes") .. ": " .. tostring(g_data.total_processes)
    info = info .. " (" .. noctalia.tr("num_user_processes") .. ": " .. tostring(g_data.num_user_processes)
    info = info .. "   " .. noctalia.tr("num_system_processes") .. ": " .. tostring(g_data.num_system_processes) .. ")"

    table.insert(children, render_info())
    table.insert(children,
        ui.column({
                key = "processes-column",
                fill = "surface_container",
                border = "outline_variant",
                borderWidth = 1,
                flexGrow = 1,
                radius = 12,
                padding = 4
            }, {
                render_processes_header(),
                ui.scroll({
                    key = "processes-scroll",
                    flexGrow = 1,
                    border = "outline_variant",
                    borderWidth = 1,
                    fill = "surface",
                    radius = 10,
                    gap = 4,
                }, processes_block),
                ui.row({
                    paddingH = 12,
                    paddingV = 2,
                },{
                    ui.label({
                        key = "update-time",
                        fontSize = 12,
                        color = "on_surface_variant",
                        text = info,
                    }),
                    ui.spacer({ flexGrow = 1 }),
                    ui.label({
                        key = "version",
                        fontSize = 12,
                        color = "on_surface_variant",
                        text = "v" .. g_plugin_version,
                    }),
                })
            })
    )

    panel.render(ui.column({
        key = "main-column",
        flexGrow = 1,
        gap = 6,
    }, children))
end

-- Run scripts/stats.py to get stats updates for processes
local function run_processes_stream()
    local plugin_dir = noctalia.pluginDir()
    local cmd = "python3 " .. plugin_dir .. "/scripts/stats.py " .. tostring(noctalia.getConfig("delay"))
    g_error_message = nil
    noctalia.runStream(cmd,
        function(line)
            if line:find("tordex/procs:pid:") then
                g_procs_pid = tonumber(line:match("tordex/procs:pid:(%d+)"))
            elseif starts_with(line, "tordex/procs:ready:") then
                local filename = line:match("tordex/procs:ready:(.+)")
                noctalia.readFileAsync(filename, function(content, err)
                    if content then
                        local decoded = noctalia.json.decode(content) or nil
                        if decoded then
                            g_data = decoded
                            g_update_time = os.time()
                            reset_processes_cache()
                            render()
                        end
                    end
                end)
            elseif starts_with(line, "tordex/procs:done:") then
                local message = line:match("tordex/procs:done:(.+)")
                -- You can handle the done message here if needed
                local decoded = noctalia.json.decode(message) or nil
                if decoded then
                    if decoded.status == "error" then
                        g_error_message = decoded.message or "Unknown error"
                        g_data = nil
                        render()
                    end
                end
            end
        end)
end

-- Stop the procs process if it is running, and reset the PID to -1.
local function stop_processes_stream()
    if g_procs_pid ~= -1 then
        local cmd = "pkill -SIGINT -p " .. tostring(g_procs_pid)
        noctalia.runAsync(cmd)
        g_procs_pid = -1
    end
end

-- Handle the panel opening event, and check for a context key to sort the process list by.
function onOpen(context)
    if context ~= nil and context ~= "" then
        set_order_by(context:lower())
    else
        write_stats_params()
    end
    stop_processes_stream()
    run_processes_stream()
    if g_data == nil then
        render()
    end
end

-- Handle the panel closing event, and stop the nvtop process.
function onClose()
    stop_processes_stream()
    local params_file = get_params_file_path()
    if noctalia.fileExists(params_file) then
        noctalia.removeFile(params_file)
    end
end

render()
