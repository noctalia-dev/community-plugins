--!nonstrict
local K = require("./lib/kit.luau")
local rec, render = nil, nil
local tool
for _, t in ipairs({ "gpu-screen-recorder", "wf-recorder", "wl-screenrec" }) do
    if not tool and K.has(t) then
        tool = t
    end
end
local folder = noctalia.expandPath(K.cfg("folder", "~/Videos"))

local function start()
    local out = noctalia.focusedOutputName()
    noctalia.mkdirAll(folder)
    local file = folder .. "/recording_" .. os.date("%Y%m%d_%H%M%S") .. ".mp4"
    local audio = K.cfg("audio", true)
    local cmd
    if tool == "gpu-screen-recorder" then
        cmd = { tool, "-w", out, "-f", "60", "-o", file }
        if audio then
            table.insert(cmd, "-a")
            table.insert(cmd, "default_output")
        end
    else
        cmd = { tool, "-o", out, "-f", file }
        if audio then
            table.insert(cmd, "--audio")
        end
    end
    K.run(cmd)
    rec = { file = file, at = os.time() }
    noctalia.state.set("recording", rec)
    render()
end
local function stop()
    -- The file name is unique, so only this recording is stopped. SIGINT lets it finish the file.
    K.run({ "pkill", "-INT", "-f", "--", rec.file })
    local file = rec.file
    rec = nil
    noctalia.state.set("recording", false)
    noctalia.notify("Recording saved", file)
    render()
end

function render()
    K.show(
        "video",
        "Recorder",
        {
            not tool and K.empty("video-off", "Install gpu-screen-recorder, wf-recorder or wl-screenrec to use this.")
                or K.row({
                    K.icon(rec and "player-stop-filled" or "player-record-filled", function()
                        if rec then
                            stop()
                        else
                            start()
                        end
                    end, {
                        width = 56,
                        height = 56,
                        glyphSize = 26,
                        variant = rec and "destructive" or "primary",
                    }),
                    K.col(
                        {
                            K.text(
                                rec and K.hms(os.time() - rec.at) or "Ready",
                                24,
                                rec and "error" or "on_surface",
                                "bold"
                            ),
                            K.line(rec and "Recording" or "Saves to " .. folder, 210, 11, K.muted),
                        },
                        { gap = 0 }
                    ),
                }, { gap = 14 }),
        },
        { right = { K.icon("folder", function()
            K.run({ "xdg-open", folder })
        end) } }
    )
end

rec = noctalia.state.get("recording") or nil
K.every(1, function()
    if rec then
        render()
    end
end)
render()
function update()
    K.tick()
end
