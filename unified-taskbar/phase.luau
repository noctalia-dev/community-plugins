-- Optional phase markers for temporary Noctalia host diagnostics.
-- This module deliberately has no production dependency: ordinary hosts, or hosts without
-- both explicit opt-in flags, receive no marker calls and no phase state is retained.
local Phase = {}

function Phase.new(host)
    local marker = type(host) == "table" and host.diagnosticPhase or nil
    local enabled = type(marker) == "function"
        and type(host.getenv) == "function"
        and host.getenv("NOCTALIA_SCRIPT_DIAGNOSTICS") == "1"
        and host.getenv("NOCTALIA_TASKBAR_PHASE_DIAGNOSTICS") == "1"
    if not enabled then
        return nil
    end
    local metrics = {
        raw_classifications = 0,
        raw_known_shapes = 0,
        host_decodes = 0,
        reducer_applications = 0,
        publications = 0,
    }
    local activeName = nil
    local activeAt = nil
    local elapsed = {}

    local function mark(name)
        if activeName ~= nil then
            local duration = os.clock() - activeAt
            elapsed[activeName] = (elapsed[activeName] or 0) + duration
        end
        activeName = name
        activeAt = os.clock()
        marker(name)
    end

    local function stop()
        if activeName ~= nil then
            local duration = os.clock() - activeAt
            elapsed[activeName] = (elapsed[activeName] or 0) + duration
            activeName = nil
            activeAt = nil
        end
        marker()
    end

    local function count(name, amount)
        metrics[name] = (metrics[name] or 0) + (amount or 1)
    end

    local function report()
        local result = {counts = {}, elapsed = {}}
        for name, value in pairs(metrics) do result.counts[name] = value end
        for name, value in pairs(elapsed) do result.elapsed[name] = value end
        return result
    end

    return {
        enabled = true,
        metrics = metrics,
        mark = mark,
        stop = stop,
        count = count,
        report = report,
    }
end

return Phase
