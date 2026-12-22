--!nonstrict
-- Speak Selection, run by the service: reads the selected text aloud one
-- sentence at a time, so it can pause, skip a sentence either way, and change
-- speed. It publishes "speech" in noctalia.state for the controller and the
-- keyboard, and calls `onChange` whenever that changes.

local Speech = require("./speech.luau")

local M = {}

local status = "idle" -- "idle", "speaking" or "paused"
local sentences = {}
local index = 1
local factor = 1 -- the controller's speed, on top of the rate setting
local engine = nil
local voice = "" -- the voice setting as it suits `engine`
local current = nil -- the process speaking the current sentence: { path, pid, halted, after, failed }
local loading = false -- reading the selection
-- Bumped by every start, stop, pause, skip and speed change. A step queued
-- before the latest one (a restart after a stop, a selection read) is dropped.
local epoch = 0
local onChange = function() end

local function publish()
    noctalia.state.set("speech", {
        status = status,
        index = index,
        count = #sentences,
        speed = Speech.speedLabel(factor),
        engine = Speech.engine(noctalia.getConfig("speech_voice") or "") ~= nil,
    })
    onChange()
end

local function speed()
    local rate = math.clamp(tonumber(noctalia.getConfig("speech_rate")) or 0, -100, 100)
    return math.clamp(2 ^ (rate / 100) * factor, 0.25, 4)
end

local function finish()
    status = "idle"
    sentences = {}
    index = 1
    publish()
end

-- Only signal our own eSpeak NG or aplay child. It may already have exited.
local function stopProcess(process, after)
    local launched = noctalia.runAsync({ "kill", process.pid }, function(result)
        after(not result.timedOut)
    end, 2000)
    if not launched then
        after(false)
    end
end

-- A stop still running, and what to run once it finishes.
local stopping = false
local waiting = nil

-- Ends the current sentence, then runs `after` once it has stopped. A process
-- that has not reported its pid yet is stopped as soon as it does. While a stop
-- is still running, only the newest `after` runs, once it finishes, so nothing
-- starts speaking before the old sentence is stopped.
local function halt(after)
    local process = current
    current = nil
    if stopping then
        waiting = after
        return
    end
    if not process then
        if after then
            after()
        end
        return
    end
    stopping = true
    waiting = after
    local settled = false
    local function stopped(ok)
        if settled then
            return
        end
        settled = true
        stopping = false
        local nextStep = waiting
        waiting = nil
        if not ok then
            -- The old sentence may still be speaking, so start nothing new.
            epoch += 1
            loading = false
            noctalia.notifyError(noctalia.tr("speech.title"), noctalia.tr("speech.stop_failed"))
            finish()
        elseif nextStep then
            nextStep()
        end
    end
    if not process.path then
        -- Still waiting for mktemp. Its callback will discard the empty file.
        stopped(true)
    elseif process.pid then
        stopProcess(process, stopped)
    else
        process.halted = true
        process.after = stopped
        -- Gives up if the process never reports its pid or ends. Once the pid
        -- is in, stopping it settles this instead.
        local watching = noctalia.runAsync({ "sleep", "3" }, function()
            if not process.pid then
                stopped(false)
            end
        end, 5000)
        if not watching then
            stopped(false)
        end
    end
end

-- Wraps `step` so it runs only if nothing has started, stopped or paused since.
local function later(step)
    local mine = epoch
    return function(...)
        if mine == epoch then
            step(...)
        end
    end
end

local speakCurrent

local function onLine(process, line)
    local pid = string.match(line, "^pid (%d+)$")
    if pid then
        process.pid = pid
        if process.halted then
            stopProcess(process, process.after)
        end
    elseif line == "failed" then
        process.failed = true
    elseif string.sub(line, 1, 4) == "done" then
        if not process.pid then
            noctalia.removeFile(process.path)
        end
        if process.halted and not process.pid and process.after then
            -- Ended before it could be stopped.
            process.after(true)
        end
        if process ~= current then
            return
        end
        current = nil
        if process.failed or line ~= "done 0" then
            -- Not stopped by us, so the engine or the audio failed.
            noctalia.notifyError(noctalia.tr("speech.title"), noctalia.tr("speech.failed"))
            finish()
        elseif index < #sentences then
            index += 1
            speakCurrent()
        else
            finish()
        end
    end
end

speakCurrent = function()
    if not sentences[index] then
        finish()
        return
    end
    -- runStream has no stdin parameter. Stage one sentence in an owner-only
    -- runtime file. Only its path reaches the shell, never the selection.
    local process = {}
    current = process
    local function failed()
        current = nil
        noctalia.notifyError(noctalia.tr("speech.title"), noctalia.tr("speech.failed"))
        finish()
    end
    local dir = noctalia.getenv("XDG_RUNTIME_DIR")
    if not dir or string.sub(dir, 1, 1) ~= "/" then
        failed()
        return
    end
    local template = dir .. "/accessibility-keyboard.XXXXXXXXXX"
    local launched = noctalia.runAsync({ "mktemp", template }, function(result)
        -- Noctalia trims the output, so there may be no newline at the end.
        local path = result.exitCode == 0 and string.match(result.stdout, "^(/[^\n]+)\n?$")
        if process ~= current then
            if path then
                noctalia.removeFile(path)
            end
            return
        end
        if not path then
            failed()
            return
        end
        process.path = path
        local command = Speech.command(engine, path, speed(), voice)
        if not noctalia.writeFile(path, sentences[index] .. "\n") or not noctalia.runStream(command, function(line)
            onLine(process, line)
        end) then
            noctalia.removeFile(path)
            failed()
        end
    end, 2000)
    if not launched then
        failed()
        return
    end
    status = "speaking"
    publish()
end

local function hasText(text)
    return type(text) == "string" and string.find(text, "%S") ~= nil
end

-- The primary selection (the text selected last), or the clipboard if that is
-- empty.
local function readSelection(done)
    local function fromClipboard()
        local launched = noctalia.runAsync({ "wl-paste", "--no-newline", "--type", "text" }, function(clipboard)
            done(clipboard.exitCode == 0 and clipboard.stdout or "")
        end, 2000)
        if not launched then
            done("")
        end
    end
    local primary = { "wl-paste", "--primary", "--no-newline", "--type", "text" }
    local launched = noctalia.runAsync(primary, function(result)
        if result.exitCode == 0 and hasText(result.stdout) then
            done(result.stdout)
        else
            fromClipboard()
        end
    end, 2000)
    if not launched then
        fromClipboard()
    end
end

local function start()
    local setting = noctalia.getConfig("speech_voice") or ""
    engine = Speech.engine(setting)
    voice = Speech.voiceFor(engine, setting)
    if not engine then
        noctalia.notifyError(noctalia.tr("speech.title"), noctalia.tr("speech.no_engine"))
        publish()
        return
    end
    epoch += 1
    loading = true
    -- `loading` stays set until speaking starts, so pressing again cancels.
    readSelection(later(function(text)
        local split = hasText(text) and Speech.split(text) or {}
        if #split == 0 then
            loading = false
            noctalia.notify(noctalia.tr("speech.title"), noctalia.tr("speech.nothing"))
            return
        end
        halt(later(function()
            loading = false
            sentences = split
            index = 1
            speakCurrent()
        end))
    end))
end

function M.stop()
    epoch += 1
    loading = false
    halt(nil)
    finish()
end

-- The shortcut and the keyboard's speak button: speak the selection, or stop
-- if already speaking (or still reading the selection).
function M.toggle()
    if status == "idle" and not loading then
        start()
    else
        M.stop()
    end
end

function M.playPause()
    if status == "speaking" then
        -- Paused first: a stop that fails at once ends speaking instead.
        epoch += 1
        status = "paused"
        publish()
        halt(nil)
    elseif status == "paused" then
        -- Picks up at the start of the paused sentence. Speaking already, so a
        -- skip or speed change before the old sentence has stopped restarts
        -- at the new spot.
        epoch += 1
        status = "speaking"
        publish()
        halt(later(speakCurrent))
    else
        M.toggle()
    end
end

local function jump(to)
    if status == "idle" then
        return
    end
    if to > #sentences then
        M.stop()
        return
    end
    index = math.max(1, to)
    epoch += 1
    if status == "speaking" then
        halt(later(speakCurrent))
    else
        publish()
    end
end

function M.back()
    jump(index - 1)
end

function M.forward()
    jump(index + 1)
end

-- Steps through the controller's speeds; speaking restarts the sentence.
function M.nextSpeed()
    local position = table.find(Speech.FACTORS, factor) or 0
    factor = Speech.FACTORS[position % #Speech.FACTORS + 1]
    if status == "speaking" then
        epoch += 1
        halt(later(speakCurrent))
    else
        publish()
    end
end

function M.status()
    return status
end

function M.setOnChange(callback)
    onChange = callback
end

M.publish = publish

-- Stops a sentence still playing when the service unloads.
function M.shutdown()
    epoch += 1
    if current then
        if current.pid then
            noctalia.runAsync({ "kill", current.pid })
        elseif current.path then
            noctalia.removeFile(current.path)
        end
        current = nil
    end
end

return M
