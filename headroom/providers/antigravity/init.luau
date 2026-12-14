--!nonstrict
-- Google Antigravity (the `agy` CLI and the Antigravity apps share one quota).
--
-- Credentials: the Google session Antigravity saves through go-keyring, read
-- with `secret-tool lookup service gemini username antigravity` (Secret
-- Service), or the `agy` CLI's file ~/.gemini/antigravity-cli/antigravity-oauth-token.
-- Read-only, like every adapter.
--
-- Google access tokens live for an hour and only Antigravity can renew them, so
-- an expired session is handed back to Antigravity: we run `agy models` (the
-- lightest authenticated command; no prompt, no TTY), which makes agy refresh
-- its own keyring entry, then read it again (lib/renew: at most once per 10
-- minutes, so a dead session does not spawn agy on every refresh).
--
-- Endpoints: POST https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary
-- (cloudcode-pa returns untouched 100% buckets for consumer accounts), and
-- https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist for the plan
-- name (at most every 6 hours). Undocumented. The quota endpoint gates Gemini
-- model groups on a versioned Antigravity Hub User-Agent (bare "antigravity"
-- only returns 3p Claude & GPT buckets). Plans without Antigravity quota get
-- 403 SUBSCRIPTION_REQUIRED, reported as no_plan rather than as a sign-in
-- problem.
--
-- Fallback: `agy -p /usage --output-format json` prints the same groups and
-- buckets (snake_case) without a model turn, and works where the endpoint
-- above refuses: free-tier accounts (403 SUBSCRIPTION_REQUIRED), no readable
-- session (no secret-tool, no token file) or a session agy could not renew.
-- agy reads and renews its own session for it.

local provider = require("../../lib/provider.luau")
local model = require("../../lib/model.luau")
local time = require("../../lib/time.luau")
local jwt = require("../../lib/jwt.luau")
local renew = require("../../lib/renew.luau")

local E = model.ErrorCode

local CODE_ASSIST_URL = "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist"
local CLIENT_METADATA = '{"metadata":{"ideType":"ANTIGRAVITY","platform":"PLATFORM_UNSPECIFIED","pluginType":"GEMINI"}}'
-- The plan changes rarely; ask for it at most this often.
local PLAN_TTL = 6 * 3600
-- Antigravity's live consumer quota lives on daily-cloudcode-pa; cloudcode-pa
-- returns untouched 100% buckets for consumer accounts.
local QUOTA_URL = "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"
-- A versioned Antigravity Hub UA is required; bare "antigravity" omits Gemini
-- groups and only returns 3p (Claude & GPT) buckets.
local QUOTA_USER_AGENT = "antigravity/hub/2.24.0 (aidev_client; os_type=linux; arch=amd64; cl=1000335682)"
local SESSION_SECONDS = model.SESSION_SECONDS
local WEEK_SECONDS = model.WEEK_SECONDS

local KEYRING_LOOKUP = { "secret-tool", "lookup", "service", "gemini", "username", "antigravity" }
local TOKEN_FILE = "~/.gemini/antigravity-cli/antigravity-oauth-token"
local CLI_SETTINGS = "~/.gemini/antigravity-cli/settings.json"
local LOCAL_AGY = "~/.local/bin/agy"

-- Module state lives as long as the service.
local renewSession = renew.new(600, 30000)
-- A lookup that times out may be waiting on a locked keyring's unlock prompt,
-- and one that fails may be a prompt the user dismissed; asking again would
-- raise it on every refresh. So after either the keyring rests and only the
-- token file is read: KEYRING_REST after a timeout, KEYRING_MISS_REST after a
-- failure (which is also how "not signed in yet" looks, so not for long).
-- After the endpoint says the account has no plan, go straight to the CLI for
-- this long instead of asking it again on every refresh.
local NO_PLAN_REST = PLAN_TTL
local noPlanUntil = -math.huge
local USAGE_TIMEOUT_MS = 30000
local KEYRING_REST = 30 * 60
local KEYRING_MISS_REST = 5 * 60
local keyringRestUntil = -math.huge
-- The plan name, for the token it was read with: another sign-in asks again.
local planCache: { value: string?, at: number, auth: string? } = { value = nil, at = -math.huge, auth = nil }

type Session = { accessToken: string, expiry: any }

-- Accepts go-keyring's "go-keyring-base64:" wrapper, a { token = {...} }
-- envelope or a flat token object, with snake_case or camelCase keys.
local function parseSession(raw: string?, ctx): Session?
  if type(raw) ~= "string" then
    return nil
  end
  raw = raw:match("^%s*(.-)%s*$")
  local wrapped = raw:match("^go%-keyring%-base64:(.*)$")
  if wrapped then
    raw = jwt.base64Decode(wrapped)
    if raw == nil then
      return nil
    end
  end
  local data = ctx.decodeJson(raw)
  if type(data) ~= "table" then
    return nil
  end
  local token = if type(data.token) == "table" then data.token else data
  local access = token.access_token or token.accessToken
  if type(access) ~= "string" or access == "" then
    return nil
  end
  return { accessToken = access, expiry = token.expiry or token.expires_at or token.expiresAt }
end

local function readSession(ctx, done: (Session?) -> ())
  local function fromFile()
    local path = ctx.expandPath(TOKEN_FILE)
    if not ctx.fileExists(path) then
      done(nil)
      return
    end
    local raw = ctx.readFile(path)
    done(parseSession(raw, ctx))
  end
  if not ctx.which("secret-tool") or ctx.now() < keyringRestUntil then
    fromFile()
    return
  end
  ctx.run(KEYRING_LOOKUP, 5000, function(result)
    local session = result and result.exitCode == 0 and parseSession(result.stdout, ctx) or nil
    if session then
      done(session)
      return
    end
    keyringRestUntil = ctx.now() + (if result == nil then KEYRING_REST else KEYRING_MISS_REST)
    fromFile()
  end)
end

local function agyCommand(ctx): string?
  return renew.findCommand(ctx, "agy", { LOCAL_AGY })
end

local function isFresh(session: Session?, now: number): boolean
  return session ~= nil and not time.isExpired(session.expiry, now)
end

-- Asks agy to renew its own session; done(true) when it ran successfully.
-- `env` sets one variable for this run only: agy otherwise may launch its
-- background updater.
local function renewWithAgy(ctx, done: (boolean) -> ())
  local agy = agyCommand(ctx)
  if agy == nil then
    done(false)
    return
  end
  renewSession(ctx, { "env", "AGY_CLI_DISABLE_AUTO_UPDATE=true", agy, "models" }, done)
end

local function isThirdPartyGroup(name: string): boolean
  return name:find("Claude", 1, true) ~= nil or name:find("GPT", 1, true) ~= nil
end

local function groupMatchesFilter(name: any, filter: string): boolean
  if filter == "all" then
    return true
  end
  local s = if type(name) == "string" then name else ""
  if filter == "gemini" then
    return s:find("Gemini", 1, true) ~= nil and not isThirdPartyGroup(s)
  elseif filter == "claude_gpt" then
    return isThirdPartyGroup(s)
  end
  return true
end

local function groupLabel(name: any): string
  name = if type(name) == "string" then name else ""
  if name:lower() == "gemini models" then
    return "Gemini"
  elseif isThirdPartyGroup(name) then
    return "Claude & GPT"
  end
  return name
end

-- Exposed for tests: quota summary -> Snapshot. The API reports what is left;
-- every other provider reports what is spent, so it is inverted here. Takes
-- the endpoint's camelCase reply or `agy -p /usage --output-format json`
-- (snake_case, under command.data).
local function parse(data, ctx): (model.Snapshot?, model.ProviderError?)
  local body = if type(data.response) == "table" then data.response else data
  if type(body.command) == "table" and type(body.command.data) == "table" then
    body = body.command.data
  end
  local groups = body.groups
  if type(groups) ~= "table" then
    return nil, model.err(E.Parse, "no quota groups")
  end
  local filter = if ctx and ctx.config then ctx.config("antigravity_models", "all") else "all"
  local windows = {}
  local validBuckets = 0
  for _, group in groups do
    local groupName = group.displayName or group.name
    local matches = groupMatchesFilter(groupName, filter)
    local label = groupLabel(groupName)
    for _, bucket in (if type(group.buckets) == "table" then group.buckets else {}) do
      local remaining = tonumber(bucket.remainingFraction or bucket.remaining_fraction)
      local id = tostring(bucket.bucketId or bucket.id or "")
      local cadence = bucket.window
      local weekly = cadence == "weekly" or id:sub(-6) == "weekly"
      local session = cadence == "5h" or id:sub(-2) == "5h"
      -- A missing fraction is unknown usage, not 0%: skip it rather than reassure.
      if remaining == nil or remaining ~= remaining or remaining < 0 or remaining > 1 or not (weekly or session) then
        continue
      end
      validBuckets += 1
      if not matches then
        continue
      end
      local kind = if weekly then "weekly" else "session"
      table.insert(windows, model.window({
        id = if id ~= "" then id else `{label}:{kind}`,
        kind = kind,
        label = `{label} · {ctx.tr(`window.{kind}`)}`,
        usedPercent = (1 - remaining) * 100,
        resetsAt = time.parseIso8601(bucket.resetTime or bucket.reset_time),
        periodSeconds = if weekly then WEEK_SECONDS else SESSION_SECONDS,
      }))
    end
  end
  if validBuckets == 0 then
    return nil, model.err(E.Parse, "no usable quota buckets")
  end
  return model.snapshot({ plan = nil, windows = windows, notes = {}, fetchedAt = ctx.now() }), nil
end

-- "Google AI Pro" from loadCodeAssist; paidTier wins over currentTier, which
-- reads "free-tier" even for paid Google AI accounts.
local function planFrom(data): string?
  for _, key in { "paidTier", "currentTier" } do
    local tier = data[key]
    if type(tier) == "table" and type(tier.name) == "string" and tier.name ~= "" then
      return tier.name
    end
  end
  return nil
end

-- Best effort: a failure leaves the plan unknown and never fails the fetch.
local function withPlan(ctx, headers, done: (string?) -> ())
  local auth = headers["Authorization"]
  if planCache.auth == auth and ctx.now() - planCache.at < PLAN_TTL then
    done(planCache.value)
    return
  end
  ctx.postJson(CODE_ASSIST_URL, headers, CLIENT_METADATA, function(data, err)
    if err == nil then
      planCache = { value = planFrom(data), at = ctx.now(), auth = auth }
    end
    done(if planCache.auth == auth then planCache.value else nil)
  end)
end

-- Google answers 403 SUBSCRIPTION_REQUIRED when the account's plan has no
-- Antigravity quota: a plan problem, not a sign-in problem.
local function classify(status: number, body: string): string?
  if status == 403 and string.find(body, "SUBSCRIPTION_REQUIRED", 1, true) then
    return E.NoPlan
  end
  return nil
end

-- Asks agy itself: `agy -p /usage` runs a local command, not a model turn.
local function usageFromAgy(ctx, done)
  local agy = agyCommand(ctx)
  if agy == nil then
    done(nil, model.err(E.NotConfigured))
    return
  end
  local argv = { "env", "AGY_CLI_DISABLE_AUTO_UPDATE=true", agy, "-p", "/usage", "--output-format", "json" }
  ctx.run(argv, USAGE_TIMEOUT_MS, function(result)
    if result == nil or result.exitCode ~= 0 then
      done(nil, model.err(E.Expired))
      return
    end
    local data = ctx.decodeJson(result.stdout or "")
    if type(data) ~= "table" or (data.status ~= nil and data.status ~= "SUCCESS") then
      done(nil, model.err(E.Parse, "agy /usage gave no usage"))
      return
    end
    done(parse(data, ctx))
  end)
end

-- The CLI when agy is there, else the error the endpoint path ended with.
local function orAgy(ctx, err, done)
  if agyCommand(ctx) == nil then
    done(nil, err)
    return
  end
  usageFromAgy(ctx, function(snapshot, cliErr)
    if snapshot then
      done(snapshot, nil)
    else
      -- "No plan" from the endpoint says more than a failed CLI run.
      done(nil, if err.code == E.NoPlan then err else cliErr)
    end
  end)
end

local function query(ctx, session: Session, done)
  local headers = {
    ["Authorization"] = `Bearer {session.accessToken}`,
    ["User-Agent"] = QUOTA_USER_AGENT,
  }
  ctx.postJson(QUOTA_URL, headers, "{}", function(data, err)
    if err then
      if err.code == E.NoPlan then
        noPlanUntil = ctx.now() + NO_PLAN_REST
      end
      done(nil, err)
      return
    end
    local snapshot, parseErr = parse(data, ctx)
    if snapshot == nil then
      done(nil, parseErr)
      return
    end
    withPlan(ctx, headers, function(plan)
      snapshot.plan = plan
      done(snapshot, nil)
    end)
  end, classify)
end

return provider.define({
  id = "antigravity",
  name = "Antigravity",
  brand = {
    logo = "providers/antigravity/logo.svg",
  },

  isConfigured = function(ctx)
    return ctx.fileExists(ctx.expandPath(CLI_SETTINGS))
      or ctx.fileExists(ctx.expandPath(TOKEN_FILE))
      or agyCommand(ctx) ~= nil
  end,

  signInHint = function(ctx)
    return ctx.tr("providers.antigravity.hint")
  end,

  fetch = function(ctx, done)
    -- Every failure of the endpoint path gets one try through the CLI.
    local function viaApi(session: Session)
      query(ctx, session, function(snapshot, err)
        if snapshot then
          done(snapshot, nil)
        else
          orAgy(ctx, err, done)
        end
      end)
    end
    if ctx.now() < noPlanUntil and agyCommand(ctx) ~= nil then
      usageFromAgy(ctx, done)
      return
    end
    readSession(ctx, function(session)
      if session == nil then
        orAgy(ctx, model.err(E.NotConfigured), done)
      elseif isFresh(session, ctx.now()) then
        viaApi(session)
      else
        renewWithAgy(ctx, function(renewed)
          if not renewed then
            orAgy(ctx, model.err(E.Expired), done)
            return
          end
          readSession(ctx, function(again)
            if isFresh(again, ctx.now()) then
              viaApi(again)
            else
              orAgy(ctx, model.err(E.Expired), done)
            end
          end)
        end)
      end
    end)
  end,

  parse = parse,
})
