--!nonstrict
-- The search over the full texts of the pinned items, run by the service outside
-- the job queue: one text per host callback and one read in flight, whatever
-- the number of requests, because the host allows 4 pending reads for the whole
-- service. A run belongs to one request over one list: a newer request or a
-- changed list replaces it, and a read that comes back for a replaced run only
-- lets the new one start.
-- Request { query, seq, src }, answer { src, req, rev, ids, partial }: ids in
-- list order, req the seq of the request, rev the list the search ran on,
-- partial = true when some text was not searched (nil otherwise).
-- deps: list() -> pins, rev() -> n, read(pin, cb) -> false when refused, cb(text
--       or nil), answer(result), now() -> ms, log(msg).
local M = {}
M.__index = M

-- A plain find can cost the size of the text times the size of the query: on 1
-- MiB of one repeated character a debug host takes 14 ms for 256 bytes, 19 for
-- 512 and 63 for 4096, of the 25 ms of one callback. The panel does not send a
-- longer query, and it is refused here.
M.MAX_QUERY_BYTES = 256
-- The host drops the answer of a read when its mailbox is full.
local LOST_READ_MS = 10000

local function isSpace(byte)
  return byte == 32 or (byte >= 9 and byte <= 13)
end

-- Whitespace off both ends. The end is walked byte by byte: `%s+$` is
-- quadratic on a long run of spaces inside the query.
function M.trim(s)
  local _, blank = s:find("^%s*")
  local last = #s
  while last > blank and isSpace(s:byte(last)) do
    last -= 1
  end
  return s:sub(blank + 1, last)
end

-- What is looked for: "" means no search. Case folding is ASCII only.
function M.needle(query)
  return string.lower(M.trim(query))
end

function M.new(deps)
  return setmetatable({
    deps = deps,
    wanted = nil, -- { needle, seq, src } of the request not answered yet
    run = nil, -- { wanted, rev, pins, at, ids } of the search going on
    readAt = nil, -- when the read in flight started
    readNo = 0, -- the number of that read: an older one is ignored
  }, M)
end

local function parse(payload)
  if type(payload) ~= "table" or type(payload.query) ~= "string" then
    return nil, "no query"
  elseif type(payload.seq) ~= "number" or type(payload.src) ~= "string" then
    return nil, "no seq or src"
  elseif #payload.query > M.MAX_QUERY_BYTES then
    return nil, "the query is too long"
  end
  return { needle = M.needle(payload.query), seq = payload.seq, src = payload.src }
end

-- An empty query stops the search and has no answer.
function M:request(payload)
  local wanted, why = parse(payload)
  if wanted == nil then
    self.deps.log("rejected search: " .. why)
    return
  end
  self.wanted = wanted.needle ~= "" and wanted or nil
  self:restart()
end

-- The list was replaced: a search going on starts over, an answered one is the
-- panel's to ask again.
function M:listChanged()
  if self.wanted ~= nil then
    self:restart()
  end
end

function M:restart()
  self.run = nil
  if self.wanted ~= nil then
    self.run = { wanted = self.wanted, rev = self.deps.rev(), pins = self.deps.list(), at = 1, ids = {}, partial = nil }
  end
  if self.readAt == nil then
    self:step()
  end
end

-- Reads the next text of the run, or answers when there is none left.
function M:step()
  local run = self.run
  if run == nil then
    return
  end
  while run.pins[run.at] ~= nil and run.pins[run.at].kind ~= "text" do
    run.at += 1
  end
  local pin = run.pins[run.at]
  if pin ~= nil then
    return self:read(run, pin)
  end
  self:finish(run)
end

function M:finish(run)
  self.run, self.wanted = nil, nil
  self.deps.answer({ src = run.wanted.src, req = run.wanted.seq, rev = run.rev, ids = run.ids, partial = run.partial })
end

function M:read(run, pin)
  local number = self.readNo + 1
  self.readNo, self.readAt = number, self.deps.now()
  local started = self.deps.read(pin, function(text)
    if number ~= self.readNo then
      return
    end
    self.readAt = nil
    if run == self.run then
      run.at += 1
      if not self:match(run, pin, text) then
        return self:finish(run)
      end
    end
    self:step()
  end)
  if not started then
    self.readAt = nil -- every read slot is taken: tick() goes on
  end
end

-- False when the match was stopped (by the CPU budget, which raises). The search
-- ends there: five stopped callbacks in a minute make the host disable the
-- whole service.
function M:match(run, pin, text)
  if text == nil then
    self.deps.log("search: the text of " .. pin.id .. " cannot be read")
    run.partial = true
    return true
  end
  local ok, hit = pcall(function()
    return string.lower(text):find(run.wanted.needle, 1, true) ~= nil
  end)
  if not ok then
    self.deps.log("search: stopped at the text of " .. pin.id)
    run.partial = true
    return false
  end
  if hit then
    table.insert(run.ids, pin.id)
  end
  return true
end

-- Called from update(): goes on after a refused or lost read.
function M:tick()
  if self.readAt ~= nil and self.deps.now() - self.readAt > LOST_READ_MS then
    self.readNo += 1
    self.readAt = nil
  end
  if self.readAt == nil then
    self:step()
  end
end

return M
