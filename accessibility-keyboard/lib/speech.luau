--!nonstrict
-- Speak Selection: which text-to-speech engine to use, how selected text is
-- split into sentences, and the shell command that speaks one sentence.

local M = {}

-- Longer selections are cut here, so a huge selection cannot stall the shell.
M.MAX_CHARS = 20000

-- The speeds the controller's rate button steps through.
M.FACTORS = { 1, 1.25, 1.5, 2, 0.5, 0.75 }

local DEFAULT_PIPER_RATE = 22050

local function isPiperModel(voice)
    return string.sub(voice, -5) == ".onnx" and noctalia.fileExists(voice)
end

-- The engine to speak with, or nil when none is installed. A Piper voice model
-- in the voice setting picks Piper; otherwise speech-dispatcher, which follows
-- the system's voice setup, then espeak-ng.
-- The voice setting as `engine` takes it: a Piper model path means nothing to
-- the other engines, which then use their default voice.
function M.voiceFor(engine, voice)
    if engine ~= "piper" and string.sub(voice, -5) == ".onnx" then
        return ""
    end
    return voice
end

function M.engine(voice)
    if isPiperModel(voice) and noctalia.commandExists("piper") and noctalia.commandExists("aplay") then
        return "piper"
    end
    if noctalia.commandExists("spd-say") then
        return "speech-dispatcher"
    end
    if noctalia.commandExists("espeak-ng") then
        return "espeak-ng"
    end
    return nil
end

local SPACE = string.byte(" ")
local NEWLINE = string.byte("\n")
local ENDS = { [string.byte(".")] = true, [string.byte("!")] = true, [string.byte("?")] = true }
local CLOSERS = {
    [string.byte('"')] = true,
    [string.byte("'")] = true,
    [string.byte(")")] = true,
    [string.byte("]")] = true,
}

local function isSpace(byte)
    return byte == SPACE or byte == NEWLINE or (byte ~= nil and byte < 32) or byte == 127
end

-- Splits text into sentences in one pass. A sentence ends at ".", "!" or "?"
-- (with any closing quotes or brackets) before a space, or at a line break.
-- Control characters become spaces and runs of spaces collapse to one.
function M.split(text)
    text = string.sub(text, 1, M.MAX_CHARS)
    local sentences = {}
    local bytes = {}

    local function flush()
        if #bytes > 0 then
            if bytes[#bytes] == SPACE then
                table.remove(bytes)
            end
            if #bytes > 0 then
                table.insert(sentences, string.char(table.unpack(bytes)))
            end
        end
        bytes = {}
    end

    local i, n = 1, #text
    while i <= n do
        local byte = string.byte(text, i)
        if byte == NEWLINE then
            flush()
        elseif isSpace(byte) then
            if #bytes > 0 and bytes[#bytes] ~= SPACE then
                table.insert(bytes, SPACE)
            end
        else
            table.insert(bytes, byte)
            if ENDS[byte] then
                local j = i + 1
                while j <= n and (ENDS[string.byte(text, j)] or CLOSERS[string.byte(text, j)]) do
                    table.insert(bytes, string.byte(text, j))
                    j += 1
                end
                i = j - 1
                if j > n or isSpace(string.byte(text, j)) then
                    flush()
                end
            end
        end
        i += 1
        -- string.char takes a limited number of arguments.
        if #bytes >= 4000 then
            flush()
        end
    end
    flush()
    return sentences
end

local function quote(value)
    return "'" .. (string.gsub(value, "'", "'\\''")) .. "'"
end

local function piperSampleRate(model)
    local config = noctalia.readFile(model .. ".json")
    local decoded = config and noctalia.json.decode(config)
    local rate = type(decoded) == "table" and type(decoded.audio) == "table" and tonumber(decoded.audio.sample_rate)
    return rate and math.floor(rate) or DEFAULT_PIPER_RATE
end

-- The shell command that speaks one sentence at `speed` (1 is normal). It
-- prints "pid <n>" for the process to kill to stop the speech, "failed" if
-- Piper fails, and "done <exit status>" when it ends.
function M.command(engine, sentence, speed, voice)
    local text = quote(sentence)
    local run
    if engine == "speech-dispatcher" then
        local rate = math.clamp(math.floor(100 * math.log(speed, 2) + 0.5), -100, 100)
        -- A client can, rarely, keep waiting for a message that was stopped;
        -- timeout ends it long after any sentence could still be playing.
        run = "timeout 1800 spd-say -w -r " .. rate .. (voice ~= "" and (" -y " .. quote(voice)) or "") .. " -- " .. text
    elseif engine == "espeak-ng" then
        local wordsPerMinute = math.clamp(math.floor(175 * speed + 0.5), 80, 500)
        run = "espeak-ng -s " .. wordsPerMinute .. (voice ~= "" and (" -v " .. quote(voice)) or "") .. " -- " .. text
    else
        -- aplay's exit status hides Piper's, so a Piper failure is reported on
        -- the stream's own output (file descriptor 3).
        run = "exec 3>&1; { printf '%s' "
            .. text
            .. " | piper --model "
            .. quote(voice)
            .. " --length_scale "
            .. string.format("%.2f", 1 / speed)
            .. " --output_raw 2>/dev/null || echo failed >&3; } | aplay -q -t raw -f S16_LE -c 1 -r "
            .. piperSampleRate(voice)
    end
    -- In a pipeline, $! is the last command, so killing it ends the speech.
    return run .. ' & echo "pid $!"; wait $!; echo "done $?"'
end

-- The controller's label for a speed factor, like "1.25×".
function M.speedLabel(factor)
    local text = string.format("%.2f", factor)
    text = string.gsub(text, "0$", "")
    text = string.gsub(text, "%.0$", "")
    return text .. "×"
end

return M
