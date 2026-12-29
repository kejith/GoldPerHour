-- Always-on Global & Session tracking for Gold, XP, Honor, and Reputation per hour,
-- including time-series samples for per-metric graphs and daily historical buckets.
local _, ns = ...

local Metrics = {}
ns.Metrics = Metrics

local SAMPLE_EVERY = 300 -- periodic sample interval (seconds of active time)
local MIN_EVENT_SAMPLE_GAP = 60 -- minimum seconds between event-triggered global samples
local MAX_SAMPLES = 288 -- cap per curve (thinned cleanly by dropping every second point)
local CLAIM_WINDOW = 1.5 -- deduplication window between currency/API and chat events
local GLOBAL_ITEM_CAP = 400 -- distinct item rows kept per category in the always-on global tracker
local QUEST_XP_WINDOW = 2.0
local CHAT_XP_WINDOW = 1.5
local PVP_RANK_FACTION_ID = (
    Constants
    and Constants.MajorFactionsConsts
    and Constants.MajorFactionsConsts.PVP_RANK_POINTS_FACTION_ID
) or 2800

local HONOR_CURRENCIES = {
    [1792] = true, -- Honor Points (Forever / Mainline)
    [1901] = true, -- Classic Honor Points (fallback)
}
if Constants and Constants.CurrencyConsts then
    if Constants.CurrencyConsts.HONOR_CURRENCY_ID then
        HONOR_CURRENCIES[Constants.CurrencyConsts.HONOR_CURRENCY_ID] = true
    end
    if Constants.CurrencyConsts.CLASSIC_HONOR_CURRENCY_ID then
        HONOR_CURRENCIES[Constants.CurrencyConsts.CLASSIC_HONOR_CURRENCY_ID] = true
    end
end

local db
local globalRunning = false
local globalStartedAt = 0
local globalPaused = 0 -- seconds of the running global clock spent AFK (not counted as played time)
local nextGlobalSample = SAMPLE_EVERY
local lastGlobalSampleAt = -999
local lastDailyTickAt = 0
local dailyActiveAccum = 0
local initialized = false

-- Baseline snapshots for delta detection
local xpSnap = { level = nil, cur = nil, max = nil, rested = 0, maxLevel = 60 }
local honorCurrencySnap = {}
local unitHonorSnap = { cur = nil, max = nil, level = nil }
local lastHK = nil
local repSnap = {} -- [factionID] = currentStanding
local pvpRankSnap = { rank = 0, points = 0, threshold = 0 }

-- Transient classification & dedup windows
local pendingQuestXP = nil -- { amount, until }
local recentChatXP = nil -- { kind, until }
local recentHonorClaims = {} -- { amount, seen = { currency|chat|unit = true }, untilT }: one claim per honor award
local chatRepPending = {} -- [faction name] = { amount, untilT }: chat gains the API has not confirmed yet
local apiRepPending = {} -- [faction name] = { amount, untilT }: API gains the chat line has not confirmed yet
local repNameToID = {} -- faction name -> id, so the chat path can resolve factions under collapsed headers

local function IsSecret(v) return ns.IsSecret and ns.IsSecret(v) or false end

local function SafeNum(v)
    if type(v) == "number" and not IsSecret(v) then return v end
    return nil
end

local function SafeStr(v)
    if type(v) == "string" and not IsSecret(v) and v ~= "" then return v end
    return nil
end

local Now = ns.GameTime
local Epoch = ns.Epoch

local function StandingLabel(reaction)
    if type(reaction) ~= "number" then return "" end
    local label = _G["FACTION_STANDING_LABEL" .. tostring(reaction)]
    if type(label) == "string" and label ~= "" then return label end
    return tostring(reaction)
end

local FormatToPattern = function(fmt) return ns.FormatToPattern(fmt) end

local function StripNumberFormatting(text)
    if type(text) ~= "string" then return "" end
    -- Plain chat lines carry neither escapes nor thousands separators: skip the substitutions for them.
    local clean = text
    if text:find("|", 1, true) then clean = text:gsub("|T.-|t", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") end
    local changed = clean:find("%d[,%.]%d%d%d") and 1 or 0
    while changed > 0 do
        clean, changed = clean:gsub("(%d)[,%.](%d%d%d)", "%1%2")
    end
    return clean
end

-- Honor arrives through up to three channels (currency event, chat line, honor bar). Each award is one claim;
-- every channel marks itself on it. A channel that reports the same amount again opens a new claim, so two
-- genuine awards of the same size in a row are both counted.
local function PruneHonorClaims(now)
    for i = #recentHonorClaims, 1, -1 do
        if recentHonorClaims[i].untilT < now then table.remove(recentHonorClaims, i) end
    end
end

-- Returns true when another channel already counted this award.
local function ClaimHonor(source, amount, now)
    PruneHonorClaims(now)
    for _, c in ipairs(recentHonorClaims) do
        if c.amount == amount and not c.seen[source] then
            c.seen[source] = true
            return true
        end
    end
    recentHonorClaims[#recentHonorClaims + 1] =
        { amount = amount, seen = { [source] = true }, untilT = now + CLAIM_WINDOW }
    return false
end

local function LivePending(list, name, now)
    local p = list[name]
    if p and p.untilT < now then
        list[name] = nil
        return nil
    end
    return p
end

-- Moves up to |delta| of the opposite channel's pending total against this gain. Returns what is left to credit.
local function ConsumePending(list, name, delta, now)
    local p = LivePending(list, name, now)
    if not p or p.amount == 0 or (p.amount > 0) ~= (delta > 0) then return delta end
    local take = math.min(math.abs(p.amount), math.abs(delta))
    if delta < 0 then take = -take end
    p.amount = p.amount - take
    if p.amount == 0 then list[name] = nil end
    return delta - take
end

local function AddPending(list, name, delta, now)
    if delta == 0 then return end
    local p = LivePending(list, name, now)
    if p and (p.amount > 0) ~= (delta > 0) then p = nil end
    if p then
        p.amount = p.amount + delta
        p.untilT = now + CLAIM_WINDOW
    else
        list[name] = { amount = delta, untilT = now + CLAIM_WINDOW }
    end
end

---------------------------------------------------------------------------
-- Formatting Helpers
---------------------------------------------------------------------------
function Metrics.FormatCompact(n)
    n = tonumber(n) or 0
    local sign = n < 0 and "-" or ""
    local a = math.abs(n)
    if a >= 1000000 then
        return ("%s%.2fM"):format(sign, a / 1000000)
    elseif a >= 100000 then
        return ("%s%.0fk"):format(sign, a / 1000)
    elseif a >= 1000 then
        return ("%s%.1fk"):format(sign, a / 1000)
    end
    return ("%s%d"):format(sign, math.floor(a + 0.5))
end

function Metrics.FormatETA(seconds)
    if type(seconds) ~= "number" or seconds <= 0 or seconds ~= seconds or seconds == math.huge then return "--" end
    if seconds < 60 then return "<1m" end
    local mins = math.floor(seconds / 60 + 0.5)
    local h = math.floor(mins / 60)
    local m = mins % 60
    if h >= 100 then return ("%dh"):format(h) end
    if h > 0 then return ("%dh %02dm"):format(h, m) end
    return ("%dm"):format(m)
end

---------------------------------------------------------------------------
-- Global Tracker Storage (per character, always-on)
---------------------------------------------------------------------------
local ensuredGlobals = setmetatable({}, { __mode = "k" })
local function EnsureGlobalTable(g)
    if ensuredGlobals[g] then return g end
    ensuredGlobals[g] = true
    g.started = g.started or Epoch()
    g.lastActive = g.lastActive or Epoch()
    g.elapsed = g.elapsed or 0
    g.gold = g.gold or {}
    g.coin = g.coin or {}
    g.items = g.items or {}
    g.zones = g.zones or {}
    g.xp = g.xp or 0
    g.xpSources = g.xpSources or {}
    g.levels = g.levels or 0
    g.level = g.level or 0
    g.xpCurrent = g.xpCurrent or 0
    g.xpMax = g.xpMax or 0
    g.xpRested = g.xpRested or 0
    g.maxLevel = g.maxLevel or 60
    g.honor = g.honor or 0
    g.honorSources = g.honorSources or {}
    g.hk = g.hk or 0
    g.pvpRank = g.pvpRank or 0
    g.pvpRankPoints = g.pvpRankPoints or 0
    g.pvpRankThreshold = g.pvpRankThreshold or 0
    g.rep = g.rep or 0
    g.repFactions = g.repFactions or {}
    g.samples = g.samples or {}
    return g
end

function Metrics.GetGlobal(charKey)
    if not db then return nil end
    db.global = db.global or {}
    db.global.chars = db.global.chars or {}
    local key = charKey or (ns.CharKey and ns.CharKey()) or "Unknown"
    local g = db.global.chars[key]
    if not g then
        g = {}
        db.global.chars[key] = g
    end
    return EnsureGlobalTable(g), key
end

function Metrics.GlobalGoldTotal(g)
    if not g or type(g.gold) ~= "table" then return 0 end
    local sum = 0
    for _, v in pairs(g.gold) do
        if type(v) == "number" then sum = sum + v end
    end
    return sum
end

function Metrics.GlobalElapsed(charKey)
    if not db then return 0 end
    local g, key = Metrics.GetGlobal(charKey)
    local activeKey = ns.CharKey and ns.CharKey()
    if globalRunning and key == activeKey then
        return (g.elapsed or 0) + math.max(0, Now() - globalStartedAt - globalPaused)
    end
    return g.elapsed or 0
end

local function ThinSamples(s)
    if #s > MAX_SAMPLES then
        local thinned = {}
        for i = 1, #s, 2 do
            thinned[#thinned + 1] = s[i]
        end
        if thinned[#thinned] ~= s[#s] then thinned[#thinned + 1] = s[#s] end
        return thinned
    end
    return s
end

function Metrics.SampleGlobal(force)
    if not db then return end
    local g = Metrics.GetGlobal()
    local t = math.floor(Metrics.GlobalElapsed())
    if not force and #g.samples > 0 and (t - lastGlobalSampleAt) < MIN_EVENT_SAMPLE_GAP then return end
    local totalGold = math.floor(Metrics.GlobalGoldTotal(g) + 0.5)
    local cats = {}
    for cat, v in pairs(g.gold or {}) do
        local rv = math.floor((v or 0) + 0.5)
        if rv > 0 then cats[cat] = rv end
    end
    local point = {
        t = t,
        ts = Epoch(),
        g = totalGold,
        c = cats,
        xp = (g.xp or 0) > 0 and math.floor(g.xp + 0.5) or nil,
        h = (g.honor or 0) > 0 and math.floor(g.honor + 0.5) or nil,
        r = (g.rep or 0) > 0 and math.floor(g.rep + 0.5) or nil,
    }
    local s = g.samples
    local last = s[#s]
    if last and last.t == t then
        s[#s] = point
    else
        s[#s + 1] = point
    end
    g.samples = ThinSamples(s)
    lastGlobalSampleAt = t
end

local function FlushDailyActive()
    if not db or dailyActiveAccum < 1 then return end
    if ns.Setting and not ns.Setting("trackAlways") then
        dailyActiveAccum = 0
        return
    end
    if ns.Ledger and ns.Ledger.EnsureDay then
        local d = ns.Ledger.EnsureDay()
        d.activeTime = (d.activeTime or 0) + math.floor(dailyActiveAccum)
    end
    dailyActiveAccum = dailyActiveAccum - math.floor(dailyActiveAccum)
end

function Metrics.StartGlobal()
    if not db then return end
    if ns.Setting and not ns.Setting("trackAlways") then return end
    local g, key = Metrics.GetGlobal()
    db.global.activeChar = key
    if globalRunning then return end
    globalRunning = true
    globalStartedAt = Now()
    globalPaused = 0
    lastDailyTickAt = globalStartedAt
    g.started = g.started or Epoch()
    g.lastActive = Epoch()
    local curElapsed = Metrics.GlobalElapsed()
    nextGlobalSample = (math.floor(curElapsed / SAMPLE_EVERY) + 1) * SAMPLE_EVERY
    if #g.samples == 0 then Metrics.SampleGlobal(true) end
end

function Metrics.StopGlobal()
    if not db then return end
    if globalRunning then
        local now = Now()
        if lastDailyTickAt > 0 and now > lastDailyTickAt then
            dailyActiveAccum = dailyActiveAccum + (now - lastDailyTickAt)
            lastDailyTickAt = now
        end
    end
    FlushDailyActive()
    if not globalRunning then return end
    local g = Metrics.GetGlobal()
    g.elapsed = Metrics.GlobalElapsed()
    g.lastActive = Epoch()
    globalRunning = false
    globalPaused = 0
    Metrics.SampleGlobal(true)
end

function Metrics.SyncGlobalTracking()
    if not db then return end
    if ns.Setting and ns.Setting("trackAlways") then
        Metrics.StartGlobal()
    else
        Metrics.StopGlobal()
    end
end

function Metrics.ResetGlobal(charKey)
    if not db then return end
    local _, key = Metrics.GetGlobal(charKey)
    local isCurrent = (key == (ns.CharKey and ns.CharKey()))
    db.global.chars[key] = EnsureGlobalTable({})
    local g = db.global.chars[key]
    if isCurrent then
        g.level = xpSnap.level or 0
        g.xpCurrent = xpSnap.cur or 0
        g.xpMax = xpSnap.max or 0
        g.xpRested = xpSnap.rested or 0
        g.maxLevel = xpSnap.maxLevel or 60
        g.pvpRank = pvpRankSnap.rank or 0
        g.pvpRankPoints = pvpRankSnap.points or 0
        g.pvpRankThreshold = pvpRankSnap.threshold or 0
        lastGlobalSampleAt = -999
        if globalRunning then
            globalStartedAt = Now()
            globalPaused = 0
            nextGlobalSample = SAMPLE_EVERY
            Metrics.SampleGlobal(true)
        elseif ns.Setting and ns.Setting("trackAlways") then
            Metrics.StartGlobal()
        end
    end
    if ns.RefreshHUD then ns.RefreshHUD() end
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
end

function Metrics.IsGlobalRunning() return globalRunning end

function Metrics.OnTicker(dt)
    if not db or not globalRunning then return end
    local g = Metrics.GetGlobal()
    g.lastActive = Epoch()
    local now = Now()
    local delta = (lastDailyTickAt > 0 and now > lastDailyTickAt) and (now - lastDailyTickAt) or (dt or 5)
    lastDailyTickAt = now
    local afk = false
    if UnitIsAFK then
        local okAfk, v = pcall(UnitIsAFK, "player")
        -- Check IsSecret before comparing: comparing a secret value errors in tainted code.
        afk = okAfk and not IsSecret(v) and v == true
    end
    if afk then
        -- Standing AFK is not played time: it must not dilute the per-hour rates.
        globalPaused = globalPaused + delta
    else
        dailyActiveAccum = dailyActiveAccum + delta
    end
    if dailyActiveAccum >= 30 then FlushDailyActive() end
    local elapsed = Metrics.GlobalElapsed()
    if elapsed >= nextGlobalSample then
        Metrics.SampleGlobal(true)
        nextGlobalSample = (math.floor(elapsed / SAMPLE_EVERY) + 1) * SAMPLE_EVERY
    end
end

---------------------------------------------------------------------------
-- Global Gold Attribution (runs in parallel with sessions)
---------------------------------------------------------------------------
function Metrics.RecordGlobalMoney(category, copper, zone)
    if not db or not copper or copper <= 0 then return end
    if ns.Setting and not ns.Setting("trackAlways") then return end
    local g = Metrics.GetGlobal()
    g.coin[category] = (g.coin[category] or 0) + copper
    g.gold[category] = (g.gold[category] or 0) + copper
    if zone and zone ~= "" then g.zones[zone] = (g.zones[zone] or 0) + copper end
    g.lastActive = Epoch()
    Metrics.SampleGlobal(false)
end

function Metrics.RemoveGlobalItem(id, zone)
    if not db or (ns.Setting and not ns.Setting("trackAlways")) then return end
    local g = Metrics.GetGlobal()
    for category, rows in pairs(g.items) do
        local taken = ns.TakeOneFromRow(rows, id, "count", { "value", "vendorValue" })
        if taken then
            g.gold[category] = math.max(0, (g.gold[category] or 0) - taken.value)
            if g.zones[zone] then g.zones[zone] = math.max(0, g.zones[zone] - taken.value) end
            return
        end
    end
end

function Metrics.RecordGlobalItem(category, id, link, name, quality, qty, value, vendorValue, source, zone)
    if not db then return end
    if ns.Setting and not ns.Setting("trackAlways") then return end
    local g = Metrics.GetGlobal()
    g.items[category] = g.items[category] or {}
    local itemKey = id or name or "?"
    local entry = g.items[category][itemKey]
    if not entry then
        -- Bound the row count: totals live in g.gold, so the lowest-value row can go without losing any gold.
        local count, minKey, minVal = 0, nil, math.huge
        for k, row in pairs(g.items[category]) do
            count = count + 1
            local v = type(row) == "table" and (row.value or 0) or 0
            if v < minVal then
                minKey, minVal = k, v
            end
        end
        if count >= GLOBAL_ITEM_CAP and minKey ~= nil then g.items[category][minKey] = nil end
        entry = {
            id = id,
            -- The full link is only kept for rows without an id; with an id it can be rebuilt from id and name.
            link = (id == nil) and link or nil,
            name = name or (type(link) == "string" and link:match("%[(.-)%]")) or "?",
            quality = quality,
            count = 0,
            value = 0,
            vendorValue = 0,
            source = source,
        }
        g.items[category][itemKey] = entry
    end
    entry.quality = quality or entry.quality
    entry.count = (entry.count or 0) + (qty or 1)
    entry.value = (entry.value or 0) + (value or 0)
    entry.vendorValue = (entry.vendorValue or 0) + (vendorValue or 0)
    entry.source = source or entry.source
    g.gold[category] = (g.gold[category] or 0) + (value or 0)
    if zone and zone ~= "" then g.zones[zone] = (g.zones[zone] or 0) + (value or 0) end
    g.lastActive = Epoch()
    Metrics.SampleGlobal(false)
end

---------------------------------------------------------------------------
-- Live Character Snapshots (XP, Honor, PvP Rank, Reputation)
---------------------------------------------------------------------------
local function RefreshXpSnapshot()
    local lvl = SafeNum(UnitLevel and UnitLevel("player"))
    local cur = SafeNum(UnitXP and UnitXP("player"))
    local mx = SafeNum(UnitXPMax and UnitXPMax("player"))
    local rested = SafeNum(GetXPExhaustion and GetXPExhaustion()) or 0
    local maxLvl = SafeNum(GetMaxPlayerLevel and GetMaxPlayerLevel()) or xpSnap.maxLevel or 60
    if lvl then xpSnap.level = lvl end
    if cur then xpSnap.cur = cur end
    if mx then xpSnap.max = mx end
    xpSnap.rested = rested
    xpSnap.maxLevel = maxLvl
    if db then
        local g = Metrics.GetGlobal()
        g.level = xpSnap.level or g.level
        g.xpCurrent = xpSnap.cur or g.xpCurrent
        g.xpMax = xpSnap.max or g.xpMax
        g.xpRested = xpSnap.rested or 0
        g.maxLevel = xpSnap.maxLevel or 60
    end
end

local function RefreshPvpRankSnapshot()
    if not (C_MajorFactions and C_MajorFactions.GetMajorFactionProgressionInfo) then return end
    local ok, info = pcall(C_MajorFactions.GetMajorFactionProgressionInfo, PVP_RANK_FACTION_ID)
    if not ok or type(info) ~= "table" then return end
    pvpRankSnap.rank = SafeNum(info.renownLevel) or 0
    pvpRankSnap.points = SafeNum(info.renownReputationEarned) or 0
    pvpRankSnap.threshold = SafeNum(info.renownLevelThreshold) or 0
    if db then
        local g = Metrics.GetGlobal()
        g.pvpRank = pvpRankSnap.rank
        g.pvpRankPoints = pvpRankSnap.points
        g.pvpRankThreshold = pvpRankSnap.threshold
    end
end

local function SnapshotHonor()
    if C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo then
        for cid in pairs(HONOR_CURRENCIES) do
            local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, cid)
            if ok and type(info) == "table" then
                local qty = SafeNum(info.quantity)
                if qty ~= nil then honorCurrencySnap[cid] = qty end
            end
        end
    end
    if UnitHonor and UnitHonorMax then
        unitHonorSnap.cur = SafeNum(UnitHonor("player"))
        unitHonorSnap.max = SafeNum(UnitHonorMax("player"))
        unitHonorSnap.level = SafeNum(UnitHonorLevel and UnitHonorLevel("player"))
    end
    if GetPVPSessionStats then
        local ok, hk = pcall(GetPVPSessionStats)
        if ok then lastHK = SafeNum(hk) or 0 end
    end
    RefreshPvpRankSnapshot()
end

local function SnapshotReputation()
    if not (C_Reputation and C_Reputation.GetNumFactions and C_Reputation.GetFactionDataByIndex) then return end
    local okN, n = pcall(C_Reputation.GetNumFactions)
    if not okN or type(n) ~= "number" then return end
    for i = 1, n do
        local ok, data = pcall(C_Reputation.GetFactionDataByIndex, i)
        if ok and type(data) == "table" and data.factionID and data.factionID ~= PVP_RANK_FACTION_ID then
            if not data.isHeader or data.isHeaderWithRep then
                local standing = SafeNum(data.currentStanding)
                if standing ~= nil then repSnap[data.factionID] = standing end
                if SafeStr(data.name) then repNameToID[data.name] = data.factionID end
            end
        end
    end
end

function Metrics.OnEnteringWorld()
    if not db then return end
    if not initialized then
        initialized = true
        RefreshXpSnapshot()
        SnapshotHonor()
        SnapshotReputation()
    else
        RefreshXpSnapshot()
        RefreshPvpRankSnapshot()
    end
    Metrics.SyncGlobalTracking()
end

---------------------------------------------------------------------------
-- Recording XP, Honor, and Reputation into Global, Daily, and Session
---------------------------------------------------------------------------
local function EnsureSessionMetrics()
    if not db or not db.session then return nil end
    local s = db.session
    s.xp = s.xp or 0
    s.xpSources = s.xpSources or {}
    s.levels = s.levels or 0
    s.honor = s.honor or 0
    s.honorSources = s.honorSources or {}
    s.hk = s.hk or 0
    s.rep = s.rep or 0
    s.repFactions = s.repFactions or {}
    return s
end

local function MarkSessionActive(s)
    ns.MarkActivity()
    s.lastActive = Epoch()
    local _, char = ns.Where()
    if char then
        s.chars = s.chars or {}
        s.chars[char] = true
    end
end

local function NotifyChange()
    if ns.RefreshHUD then ns.RefreshHUD() end
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
end

local function CreditXP(delta, source, levelsGained)
    if not db or not delta or delta <= 0 then return end
    delta = math.floor(delta + 0.5)
    source = source or "other"
    levelsGained = levelsGained or 0
    local trackAlways = not ns.Setting or ns.Setting("trackAlways")
    -- The xpSources tables that received this gain, so a late message can move exactly that gain (see MoveXPSource).
    local credited = {}

    if trackAlways then
        local g = Metrics.GetGlobal()
        g.xp = (g.xp or 0) + delta
        g.xpSources[source] = (g.xpSources[source] or 0) + delta
        g.levels = (g.levels or 0) + levelsGained
        g.lastActive = Epoch()
        credited[#credited + 1] = g.xpSources
        Metrics.SampleGlobal(false)

        if ns.Ledger and ns.Ledger.EnsureDay then
            local d = ns.Ledger.EnsureDay()
            d.xp = (d.xp or 0) + delta
            d.xpSources = d.xpSources or {}
            d.xpSources[source] = (d.xpSources[source] or 0) + delta
            credited[#credited + 1] = d.xpSources
        end
    end

    if ns.IsSessionRunning and ns.IsSessionRunning() then
        local s = EnsureSessionMetrics()
        s.xp = s.xp + delta
        s.xpSources[source] = (s.xpSources[source] or 0) + delta
        s.levels = s.levels + levelsGained
        credited[#credited + 1] = s.xpSources
        MarkSessionActive(s)
    end

    NotifyChange()
    return credited
end

local function CreditHonor(delta, source, hkDelta)
    if not db then return end
    delta = math.floor((delta or 0) + 0.5)
    hkDelta = math.floor((hkDelta or 0) + 0.5)
    if delta <= 0 and hkDelta <= 0 then return end
    source = source or "other"
    local trackAlways = not ns.Setting or ns.Setting("trackAlways")

    if trackAlways then
        local g = Metrics.GetGlobal()
        if delta > 0 then
            g.honor = (g.honor or 0) + delta
            g.honorSources[source] = (g.honorSources[source] or 0) + delta
        end
        if hkDelta > 0 then g.hk = (g.hk or 0) + hkDelta end
        g.lastActive = Epoch()
        Metrics.SampleGlobal(false)

        if ns.Ledger and ns.Ledger.EnsureDay then
            local d = ns.Ledger.EnsureDay()
            if delta > 0 then
                d.honor = (d.honor or 0) + delta
                d.honorSources = d.honorSources or {}
                d.honorSources[source] = (d.honorSources[source] or 0) + delta
            end
            if hkDelta > 0 then d.hk = (d.hk or 0) + hkDelta end
        end
    end

    if ns.IsSessionRunning and ns.IsSessionRunning() then
        local s = EnsureSessionMetrics()
        if delta > 0 then
            s.honor = s.honor + delta
            s.honorSources[source] = (s.honorSources[source] or 0) + delta
        end
        if hkDelta > 0 then s.hk = s.hk + hkDelta end
        MarkSessionActive(s)
    end

    NotifyChange()
end

local function MergeFactionBucket(tbl, key, info, delta)
    local f = tbl[key]
    if not f and delta == 0 then return end
    if not f then
        f = {
            id = info.id,
            name = info.name or tostring(key),
            gained = 0,
            net = 0,
            reaction = info.reaction,
            standing = info.standing,
            current = info.current,
            threshold = info.threshold,
            nextThreshold = info.nextThreshold,
        }
        tbl[key] = f
    end
    if info.name and info.name ~= "" then f.name = info.name end
    if info.id then f.id = info.id end
    if delta > 0 then f.gained = (f.gained or 0) + delta end
    f.net = (f.net or 0) + delta
    if info.reaction ~= nil then f.reaction = info.reaction end
    if info.standing and info.standing ~= "" then f.standing = info.standing end
    if info.current ~= nil then f.current = info.current end
    if info.threshold ~= nil then f.threshold = info.threshold end
    if info.nextThreshold ~= nil then f.nextThreshold = info.nextThreshold end
end

local function CreditRep(factionID, name, delta, reaction, standing, current, threshold, nextThreshold)
    if not db or not delta then return end
    delta = math.floor(delta + 0.5)
    local key = factionID or name or "?"
    local info = {
        id = factionID,
        name = name or tostring(key),
        reaction = reaction,
        standing = standing or StandingLabel(reaction),
        current = current,
        threshold = threshold,
        nextThreshold = nextThreshold,
    }
    local gain = delta > 0 and delta or 0
    local trackAlways = not ns.Setting or ns.Setting("trackAlways")

    if trackAlways then
        local g = Metrics.GetGlobal()
        if gain > 0 then g.rep = (g.rep or 0) + gain end
        MergeFactionBucket(g.repFactions, key, info, delta)
        if delta ~= 0 then
            g.lastActive = Epoch()
            Metrics.SampleGlobal(false)
        end

        if ns.Ledger and ns.Ledger.EnsureDay then
            local d = ns.Ledger.EnsureDay()
            if gain > 0 then d.rep = (d.rep or 0) + gain end
            d.repFactions = d.repFactions or {}
            MergeFactionBucket(d.repFactions, key, info, delta)
        end
    end

    if ns.IsSessionRunning and ns.IsSessionRunning() then
        local s = EnsureSessionMetrics()
        if gain > 0 then s.rep = s.rep + gain end
        MergeFactionBucket(s.repFactions, key, info, delta)
        if delta ~= 0 then MarkSessionActive(s) end
    end

    NotifyChange()
end

---------------------------------------------------------------------------
-- Event Handlers
---------------------------------------------------------------------------
function Metrics.OnQuestTurnedIn(_, xpReward)
    local amt = SafeNum(xpReward)
    if amt and amt > 0 then pendingQuestXP = { amount = amt, untilT = Now() + QUEST_XP_WINDOW } end
end

-- Exploration XP: "Discovered %s: %d experience gained" (ERR_ZONE_EXPLORED_XP). It is a system message, not a
-- combat XP line, so without this it would be booked as "other" (or as "mob" if a client routes it through the
-- combat XP channel).
local EXPLORE_XP_FORMAT = "Discovered %s: %d experience gained"
local exploreXpPattern = nil

-- Index of the %d among the format's specifiers in order of appearance (the capture FormatToPattern yields for it).
local function AmountCaptureIndex(fmt)
    local index = 0
    for _, kind in fmt:gmatch("%%(%d*%$?)([sd])") do
        index = index + 1
        if kind == "d" then return index end
    end
    return nil
end

local function ExploreAmount(text)
    if not SafeStr(text) then return nil end
    if not exploreXpPattern then
        local fmt = _G.ERR_ZONE_EXPLORED_XP
        if type(fmt) ~= "string" or fmt == "" then fmt = EXPLORE_XP_FORMAT end
        -- The third field is the literal text before the first placeholder: this runs for every system message and
        -- XP line, and the anchored pattern cannot match a text that does not start with it.
        exploreXpPattern = {}
        local formats = ns.FormatVariants(fmt)
        formats[#formats + 1] = EXPLORE_XP_FORMAT
        for _, variant in ipairs(formats) do
            exploreXpPattern[#exploreXpPattern + 1] =
                { FormatToPattern(variant), AmountCaptureIndex(variant), variant:match("^([^%%]*)") or "" }
        end
    end
    for _, entry in ipairs(exploreXpPattern) do
        local pat, idx, prefix = entry[1], entry[2], entry[3]
        if pat and idx and (prefix == "" or text:sub(1, #prefix) == prefix) then
            -- The amount is the capture of the %d, wherever a localized (positional) format puts it.
            local caps = { pcall(string.match, text, pat) }
            if caps[1] and caps[idx + 1] then
                local amount = tonumber((tostring(caps[idx + 1]):gsub("[^%d]", "")))
                if amount then return amount end
            end
        end
    end
    return nil
end
Metrics.ExploreAmount = ExploreAmount

local lastOtherXP = nil -- { amount, at, buckets }: the latest XP gain booked as "other", movable to "explore" if its message is late
local lastExploreMsg = nil -- { text, at }: the same message can arrive as CHAT_MSG_SYSTEM and as UI_INFO_MESSAGE

-- Moves `amount` from one XP source to another in exactly the buckets (xpSources tables) the gain was credited to,
-- so a late message never touches older XP, another day's bucket or a session that was not running at the time.
local function MoveXPSource(amount, from, to, buckets)
    if not db or not amount or amount <= 0 or from == to or type(buckets) ~= "table" then return end
    for _, tbl in ipairs(buckets) do
        local have = tbl[from] or 0
        local take = math.min(have, amount)
        if take > 0 then
            tbl[from] = have - take
            tbl[to] = (tbl[to] or 0) + take
        end
    end
end

function Metrics.OnExploreMessage(text)
    local amount = ExploreAmount(text)
    if not amount then return false end
    local now = Now()
    if lastExploreMsg and lastExploreMsg.text == text and now - lastExploreMsg.at <= 2 then
        return true -- the second delivery of a message that was already handled
    end
    lastExploreMsg = { text = text, at = now }
    if lastOtherXP and now - lastOtherXP.at <= CHAT_XP_WINDOW and lastOtherXP.amount == amount then
        -- The XP update arrived before the message: move the gain that was booked as "other".
        MoveXPSource(amount, "other", "explore", lastOtherXP.buckets)
        lastOtherXP = nil
        NotifyChange()
    else
        recentChatXP = { kind = "explore", untilT = now + CHAT_XP_WINDOW }
    end
    return true
end

function Metrics.OnChatMsgXP(text)
    if not SafeStr(text) then return end
    if Metrics.OnExploreMessage(text) then return end
    recentChatXP = { kind = "mob", untilT = Now() + CHAT_XP_WINDOW }
end

function Metrics.OnXPUpdate()
    if not db then return end
    local lvl = SafeNum(UnitLevel and UnitLevel("player"))
    local cur = SafeNum(UnitXP and UnitXP("player"))
    local mx = SafeNum(UnitXPMax and UnitXPMax("player"))
    if not (lvl and cur and mx) then return end

    local delta = 0
    local levelsGained = 0
    if xpSnap.level ~= nil and xpSnap.cur ~= nil and xpSnap.max ~= nil then
        if lvl > xpSnap.level then
            levelsGained = lvl - xpSnap.level
            delta = math.max(0, xpSnap.max - xpSnap.cur) + cur
            -- A level that is read before its XP (UnitLevel runs ahead) must not credit more than the levels left.
            if mx == xpSnap.max and cur >= xpSnap.cur then
                delta = cur - xpSnap.cur -- the XP values still belong to the old level
            elseif xpSnap.max > 0 then
                delta = math.min(delta, xpSnap.max * levelsGained)
            end
        elseif lvl == xpSnap.level and cur > xpSnap.cur then
            delta = cur - xpSnap.cur
        end
    end

    xpSnap.level, xpSnap.cur, xpSnap.max = lvl, cur, mx
    xpSnap.rested = SafeNum(GetXPExhaustion and GetXPExhaustion()) or 0
    xpSnap.maxLevel = SafeNum(GetMaxPlayerLevel and GetMaxPlayerLevel()) or xpSnap.maxLevel or 60

    local g = Metrics.GetGlobal()
    g.level = xpSnap.level
    g.xpCurrent = xpSnap.cur
    g.xpMax = xpSnap.max
    g.xpRested = xpSnap.rested
    g.maxLevel = xpSnap.maxLevel

    if delta > 0 then
        local now = Now()
        local source = "other"
        if pendingQuestXP and now <= pendingQuestXP.untilT then
            source = "quest"
            pendingQuestXP = nil
        elseif recentChatXP and now <= recentChatXP.untilT then
            source = recentChatXP.kind
            recentChatXP = nil
        end
        local credited = CreditXP(delta, source, levelsGained)
        lastOtherXP = source == "other" and { amount = math.floor(delta + 0.5), at = now, buckets = credited } or nil
    end
end

function Metrics.OnExhaustionUpdate()
    if not db then return end
    RefreshXpSnapshot()
    if ns.RefreshHUD then ns.RefreshHUD() end
end

local function ConsumeHKDelta()
    if not GetPVPSessionStats then return 0 end
    local ok, hk = pcall(GetPVPSessionStats)
    if not ok then return 0 end
    hk = SafeNum(hk)
    if hk == nil then return 0 end
    local delta = 0
    if lastHK ~= nil and hk > lastHK then delta = hk - lastHK end
    lastHK = hk
    return delta
end

local HONOR_KEYS = { "COMBATLOG_HONORGAIN", "COMBATLOG_HONORGAIN_NO_RANK" }

function Metrics.ParseHonorText(text)
    if not SafeStr(text) then return 0, false end
    local clean = StripNumberFormatting(text)
    for _, key in ipairs(HONOR_KEYS) do
        for _, fmt in ipairs(ns.FormatVariants(_G[key])) do
            local a, b, c = clean:match(FormatToPattern(fmt))
            local amt = tonumber(c) or tonumber(b) or tonumber(a)
            if amt and amt > 0 then return amt, true end
        end
    end
    for _, fmt in ipairs(ns.FormatVariants(_G.COMBATLOG_HONORAWARD)) do
        local amt = tonumber(clean:match(FormatToPattern(fmt)))
        if amt and amt > 0 then return amt, false end
    end
    -- No localized pattern matched: report nothing rather than guessing a number out of an unknown message
    -- (rank-ups, kill counts or siege text would otherwise be booked as honor).
    return 0, false
end

function Metrics.OnCurrencyUpdate(currencyType, quantity, quantityChange)
    if not db then return end
    local cid = SafeNum(currencyType)
    if not cid or not HONOR_CURRENCIES[cid] then return end

    local qty = SafeNum(quantity)
    if qty == nil and C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo then
        local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, cid)
        if ok and type(info) == "table" then qty = SafeNum(info.quantity) end
    end

    local delta = SafeNum(quantityChange)
    if delta == nil and qty ~= nil and honorCurrencySnap[cid] ~= nil then delta = qty - honorCurrencySnap[cid] end
    if qty ~= nil then honorCurrencySnap[cid] = qty end
    if not delta or delta <= 0 then return end

    local now = Now()
    local hkDelta = ConsumeHKDelta()
    if ClaimHonor("currency", delta, now) then
        if hkDelta > 0 then CreditHonor(0, "hk", hkDelta) end
        return
    end
    CreditHonor(delta, hkDelta > 0 and "hk" or "bonus", hkDelta)
end

function Metrics.OnChatMsgHonor(text)
    if not db then return end
    local amt, isHK = Metrics.ParseHonorText(text)
    local hkDelta = ConsumeHKDelta()
    local now = Now()
    if amt > 0 and ClaimHonor("chat", amt, now) then
        if hkDelta > 0 then CreditHonor(0, "hk", hkDelta) end
        return
    end
    if hkDelta == 0 and isHK then hkDelta = 1 end
    if amt <= 0 and hkDelta <= 0 then return end
    CreditHonor(amt, (isHK or hkDelta > 0) and "hk" or "bonus", hkDelta)
end

function Metrics.OnHonorXPUpdate()
    if not db then return end
    RefreshPvpRankSnapshot()
    if not (UnitHonor and UnitHonorMax) then return end
    local cur = SafeNum(UnitHonor("player"))
    local mx = SafeNum(UnitHonorMax("player"))
    local lvl = SafeNum(UnitHonorLevel and UnitHonorLevel("player"))
    if not (cur and mx) then return end

    local delta = 0
    if unitHonorSnap.cur ~= nil and unitHonorSnap.max ~= nil then
        if lvl and unitHonorSnap.level and lvl > unitHonorSnap.level then
            delta = math.max(0, unitHonorSnap.max - unitHonorSnap.cur) + cur
        elseif cur > unitHonorSnap.cur then
            delta = cur - unitHonorSnap.cur
        end
    end
    unitHonorSnap.cur, unitHonorSnap.max, unitHonorSnap.level = cur, mx, lvl
    if delta <= 0 then return end

    local now = Now()
    local hkDelta = ConsumeHKDelta()
    if ClaimHonor("unit", delta, now) then
        if hkDelta > 0 then CreditHonor(0, "hk", hkDelta) end
        return
    end
    CreditHonor(delta, hkDelta > 0 and "hk" or "bonus", hkDelta)
end

local function ProcessFactionData(data)
    if type(data) ~= "table" then return end
    local fid = SafeNum(data.factionID)
    if not fid or fid == PVP_RANK_FACTION_ID then return end
    if data.isHeader and not data.isHeaderWithRep then return end
    local cur = SafeNum(data.currentStanding)
    if cur == nil then return end

    local prev = repSnap[fid]
    repSnap[fid] = cur
    if prev ~= nil and cur ~= prev then
        local delta = cur - prev
        local name = SafeStr(data.name) or tostring(fid)
        local now = Now()
        if SafeStr(data.name) then repNameToID[name] = fid end
        -- Chat lines may already have credited all or part of this change; credit only the rest.
        local rest = ConsumePending(chatRepPending, name, delta, now)
        AddPending(apiRepPending, name, rest, now)
        delta = rest
        CreditRep(
            fid,
            name,
            delta,
            SafeNum(data.reaction),
            StandingLabel(data.reaction),
            cur,
            SafeNum(data.currentReactionThreshold),
            SafeNum(data.nextReactionThreshold)
        )
    end
end

function Metrics.OnFactionUpdate(changedFactionID)
    if not db then return end
    RefreshPvpRankSnapshot()
    if not C_Reputation then return end

    -- The event names the faction that changed: look only at that one instead of walking the whole list.
    local only = SafeNum(changedFactionID)
    if only and C_Reputation.GetFactionDataByID then
        local okOne, one = pcall(C_Reputation.GetFactionDataByID, only)
        if okOne and type(one) == "table" and SafeNum(one.factionID) then
            ProcessFactionData(one)
            return
        end
    end

    local checked = {}
    if C_Reputation.GetNumFactions and C_Reputation.GetFactionDataByIndex then
        local okN, n = pcall(C_Reputation.GetNumFactions)
        if okN and type(n) == "number" then
            for i = 1, n do
                local ok, data = pcall(C_Reputation.GetFactionDataByIndex, i)
                if ok and type(data) == "table" and data.factionID then
                    checked[data.factionID] = true
                    ProcessFactionData(data)
                end
            end
        end
    end

    local fid = SafeNum(changedFactionID)
    if fid and not checked[fid] and C_Reputation.GetFactionDataByID then
        local ok, data = pcall(C_Reputation.GetFactionDataByID, fid)
        if ok and type(data) == "table" then ProcessFactionData(data) end
    end
end

local REP_SPECS = {
    { key = "FACTION_STANDING_INCREASED", sign = 1 },
    { key = "FACTION_STANDING_INCREASED_ACCOUNT_WIDE", sign = 1 },
    { key = "FACTION_STANDING_INCREASED_GENERIC", sign = 1 },
    { key = "FACTION_STANDING_DECREASED", sign = -1 },
    { key = "FACTION_STANDING_DECREASED_ACCOUNT_WIDE", sign = -1 },
}

function Metrics.ParseRepText(text)
    if not SafeStr(text) then return nil, 0 end
    local clean = StripNumberFormatting(text)
    for _, spec in ipairs(REP_SPECS) do
        for _, fmt in ipairs(ns.FormatVariants(_G[spec.key])) do
            local a, b = clean:match(FormatToPattern(fmt))
            if a and b then
                local amt = tonumber(b)
                if amt and amt > 0 then return a, amt * spec.sign end
                amt = tonumber(a)
                if amt and amt > 0 then return b, amt * spec.sign end
            end
        end
    end
    return nil, 0
end

function Metrics.OnChatMsgFaction(text)
    if not db then return end
    local factionName, delta = Metrics.ParseRepText(text)
    if not factionName or delta == 0 then return end

    local now = Now()
    -- Only credit what UPDATE_FACTION has not already credited for this faction.
    local credit = ConsumePending(apiRepPending, factionName, delta, now)
    if credit == 0 then return end
    local fid, reaction, cur, thr, nextThr
    local function Take(data)
        fid = SafeNum(data.factionID)
        reaction = SafeNum(data.reaction)
        cur = SafeNum(data.currentStanding)
        thr = SafeNum(data.currentReactionThreshold)
        nextThr = SafeNum(data.nextReactionThreshold)
    end
    local knownID = repNameToID[factionName]
    if knownID and C_Reputation and C_Reputation.GetFactionDataByID then
        local ok, data = pcall(C_Reputation.GetFactionDataByID, knownID)
        if ok and type(data) == "table" and data.name == factionName then Take(data) end
    end
    if not fid and C_Reputation and C_Reputation.GetNumFactions and C_Reputation.GetFactionDataByIndex then
        local okN, n = pcall(C_Reputation.GetNumFactions)
        if okN and type(n) == "number" then
            for i = 1, n do
                local ok, data = pcall(C_Reputation.GetFactionDataByIndex, i)
                if ok and type(data) == "table" and data.name == factionName then
                    Take(data)
                    if fid then repNameToID[factionName] = fid end
                    break
                end
            end
        end
    end
    if fid == PVP_RANK_FACTION_ID then return end
    -- If the API already reflects this gain (compared on what is left to credit: an API diff may have taken part
    -- of the chat delta), advancing the baseline consumes the match. A pending claim would swallow the next identical gain.
    if fid and cur ~= nil and (repSnap[fid] == nil or cur - repSnap[fid] == credit) then
        repSnap[fid] = cur
    else
        AddPending(chatRepPending, factionName, credit, now)
    end
    CreditRep(fid, factionName, credit, reaction, StandingLabel(reaction), cur, thr, nextThr)
end

---------------------------------------------------------------------------
-- Unified View Snapshots for HUD & Dashboard
---------------------------------------------------------------------------
function Metrics.SortedFactions(repFactions, gainsOnly)
    local list = {}
    for _, f in pairs(repFactions or {}) do
        if type(f) == "table" and ((f.gained or 0) > 0 or (not gainsOnly and (f.net or 0) ~= 0)) then
            list[#list + 1] = f
        end
    end
    table.sort(list, function(a, b)
        if (a.gained or 0) ~= (b.gained or 0) then return (a.gained or 0) > (b.gained or 0) end
        return (a.name or "") < (b.name or "")
    end)
    return list
end

function Metrics.FactionProgress(f)
    if type(f) ~= "table" then return 0, 0, 0 end
    local cur = f.current or 0
    local lo = f.threshold or 0
    local hi = f.nextThreshold or 0
    if hi <= lo then return 1, 0, 0 end
    local earned = math.max(0, cur - lo)
    local span = hi - lo
    return math.min(1, earned / span), math.max(0, hi - cur), span
end

function Metrics.Snapshot(scope, charKey)
    if not db then return nil end
    local g = Metrics.GetGlobal(charKey)
    if scope == "global" then
        local elapsed = Metrics.GlobalElapsed(charKey)
        return {
            scope = "global",
            elapsed = elapsed,
            running = globalRunning,
            goldTotal = Metrics.GlobalGoldTotal(g),
            goldByCat = g.gold or {},
            coinByCat = g.coin or {},
            itemsByCat = g.items or {},
            zones = g.zones or {},
            xp = g.xp or 0,
            xpSources = g.xpSources or {},
            levels = g.levels or 0,
            level = g.level or xpSnap.level or 0,
            xpCurrent = g.xpCurrent or xpSnap.cur or 0,
            xpMax = g.xpMax or xpSnap.max or 0,
            xpRested = g.xpRested or xpSnap.rested or 0,
            maxLevel = g.maxLevel or xpSnap.maxLevel or 60,
            honor = g.honor or 0,
            honorSources = g.honorSources or {},
            hk = g.hk or 0,
            pvpRank = g.pvpRank or pvpRankSnap.rank or 0,
            pvpRankPoints = g.pvpRankPoints or pvpRankSnap.points or 0,
            pvpRankThreshold = g.pvpRankThreshold or pvpRankSnap.threshold or 0,
            rep = g.rep or 0,
            repFactions = g.repFactions or {},
            samples = g.samples or {},
        }
    end
    local s = EnsureSessionMetrics()
    local elapsed = ns.SessionElapsed and ns.SessionElapsed() or (db.elapsed or 0)
    local goldTotal = ns.SessionGoldTotal and ns.SessionGoldTotal() or 0
    return {
        scope = "session",
        elapsed = elapsed,
        running = ns.IsSessionRunning and ns.IsSessionRunning() or false,
        goldTotal = goldTotal,
        goldByCat = db.gold or {},
        coinByCat = db.coin or {},
        itemsByCat = db.items or {},
        zones = s.zones or {},
        xp = s.xp or 0,
        xpSources = s.xpSources or {},
        levels = s.levels or 0,
        level = xpSnap.level or g.level or 0,
        xpCurrent = xpSnap.cur or g.xpCurrent or 0,
        xpMax = xpSnap.max or g.xpMax or 0,
        xpRested = xpSnap.rested or g.xpRested or 0,
        maxLevel = xpSnap.maxLevel or g.maxLevel or 60,
        honor = s.honor or 0,
        honorSources = s.honorSources or {},
        hk = s.hk or 0,
        pvpRank = pvpRankSnap.rank or g.pvpRank or 0,
        pvpRankPoints = pvpRankSnap.points or g.pvpRankPoints or 0,
        pvpRankThreshold = pvpRankSnap.threshold or g.pvpRankThreshold or 0,
        rep = s.rep or 0,
        repFactions = s.repFactions or {},
        samples = s.samples or {},
    }
end

function Metrics.Init(database)
    db = database
    db.global = db.global or {}
    db.global.chars = db.global.chars or {}
    -- Item links are redundant next to id/name (storage): older versions stored one per row.
    for _, g in pairs(db.global.chars) do
        if type(g) == "table" and type(g.items) == "table" then
            for _, rows in pairs(g.items) do
                if type(rows) == "table" then
                    for _, row in pairs(rows) do
                        if type(row) == "table" and row.id ~= nil and row.link ~= nil then row.link = nil end
                    end
                end
            end
        end
    end
    globalRunning = false
    globalStartedAt = 0
    globalPaused = 0
    nextGlobalSample = SAMPLE_EVERY
    lastGlobalSampleAt = -999
    lastDailyTickAt = 0
    dailyActiveAccum = 0
    initialized = false
    xpSnap = { level = nil, cur = nil, max = nil, rested = 0, maxLevel = 60 }
    honorCurrencySnap = {}
    unitHonorSnap = { cur = nil, max = nil, level = nil }
    lastHK = nil
    repSnap = {}
    pvpRankSnap = { rank = 0, points = 0, threshold = 0 }
    pendingQuestXP = nil
    recentChatXP = nil
    lastOtherXP, lastExploreMsg = nil, nil
    recentHonorClaims = {}
    chatRepPending, apiRepPending, repNameToID = {}, {}, {}
end

---------------------------------------------------------------------------
-- Rolling current rate and forecast
---------------------------------------------------------------------------
-- The rate of the last ROLL_WINDOW seconds of active time (a paused session does not advance its clock, so pauses
-- are excluded by construction). It reuses the curve samples that are saved anyway: the value ROLL_WINDOW seconds
-- ago is interpolated between the two samples around that moment, the current value is exact.
local ROLL_WINDOW = 600
local ROLL_MIN = 120
local AVG_MIN = 60 -- same warm-up as the HUD's gold per hour

Metrics.ROLL_WINDOW, Metrics.ROLL_MIN = ROLL_WINDOW, ROLL_MIN

local function SampleValue(point, metric)
    if type(point) ~= "table" then return 0 end
    if metric == "xp" then return point.xp or 0 end
    if metric == "honor" then return point.h or 0 end
    if metric == "rep" then return point.r or 0 end
    if point.g then return point.g end
    local sum = 0
    for _, v in pairs(point.c or {}) do
        sum = sum + (tonumber(v) or 0)
    end
    return sum
end

-- Current total, active seconds and saved curve of a metric: "session" (default) or "global".
local function MetricSource(metric, scope)
    if scope == "global" then
        local g = Metrics.GetGlobal()
        local value
        if metric == "xp" then
            value = g.xp
        elseif metric == "honor" then
            value = g.honor
        elseif metric == "rep" then
            value = g.rep
        else
            value = Metrics.GlobalGoldTotal(g)
        end
        return value or 0, Metrics.GlobalElapsed(), g.samples
    end
    local s = db.session or {}
    local value
    if metric == "xp" then
        value = s.xp
    elseif metric == "honor" then
        value = s.honor
    elseif metric == "rep" then
        value = s.rep
    else
        value = ns.SessionGoldTotal and ns.SessionGoldTotal() or 0
    end
    return value or 0, ns.SessionElapsed and ns.SessionElapsed() or (db.elapsed or 0), s.samples
end

-- Returns the rate per hour over the last 10 active minutes, the seconds that rate covers, the total in one hour at
-- that rate, and the average rate of the whole scope. All nil while the scope has under 2 minutes of data.
-- metric: "gold" (copper/h, the default), "xp", "honor" or "rep".
function Metrics.RollingRate(metric, scope)
    if not db then return nil end
    metric = metric or "gold"
    local cur, elapsed, samples = MetricSource(metric, scope)
    if type(elapsed) ~= "number" or elapsed < ROLL_MIN then return nil end
    local target = elapsed - ROLL_WINDOW
    local baseT, baseV
    if target <= 0 then
        -- The whole scope is shorter than the window. A session starts from zero; a global tracker may not.
        local first = type(samples) == "table" and samples[1] or nil
        if scope == "global" and first and (first.t or 0) <= elapsed - ROLL_MIN then
            baseT, baseV = first.t or 0, SampleValue(first, metric)
        else
            baseT, baseV = 0, 0
        end
    else
        local before, after
        for i = 1, #(samples or {}) do
            local p = samples[i]
            local t = type(p) == "table" and tonumber(p.t) or nil
            if t then
                if t <= target then
                    before = p
                else
                    after = p
                    break
                end
            end
        end
        local beforeT = before and before.t
        local beforeV = before and SampleValue(before, metric)
        local afterT, afterV = elapsed, cur
        if after then
            afterT, afterV = after.t, SampleValue(after, metric)
        end
        if not before then
            local first = after
            if not first or elapsed - first.t < ROLL_MIN then return nil end
            baseT, baseV = first.t, afterV
        elseif afterT > beforeT then
            baseT = target
            baseV = beforeV + (afterV - beforeV) * (target - beforeT) / (afterT - beforeT)
        else
            baseT, baseV = beforeT, beforeV
        end
    end
    local span = elapsed - baseT
    if span < ROLL_MIN then return nil end
    local rate = math.max(0, cur - baseV) / span * 3600
    local avg = elapsed >= AVG_MIN and (cur / elapsed * 3600) or nil
    return rate, span, cur + rate, avg
end

-- The projected total after one more hour at the current rate (nil without a rate).
function Metrics.HourForecast(metric, scope)
    local rate, _, projected = Metrics.RollingRate(metric, scope)
    if not rate then return nil end
    return projected, rate
end

local function GoldShort(copper)
    copper = math.floor((tonumber(copper) or 0) + 0.5)
    local gold = copper / 10000
    if copper > 0 and copper < 10000 then
        -- Below one gold the g/s/c split reads better than "0g" or "0.5g".
        local s, c = math.floor(copper / 100), copper % 100
        if s > 0 and c > 0 then return ("%ds %dc"):format(s, c) end
        if s > 0 then return ("%ds"):format(s) end
        return ("%dc"):format(c)
    end
    if gold >= 1000 then return Metrics.FormatCompact(gold) .. "g" end
    if gold >= 100 or math.abs(gold - math.floor(gold + 0.5)) < 0.05 then return ("%.0fg"):format(gold) end
    return ("%.1fg"):format(gold)
end

-- "12.3g" for gold (the value is copper), a compact number for XP, honor and rep.
function Metrics.FormatAmount(metric, value)
    if metric == nil or metric == "gold" then return GoldShort(value) end
    return Metrics.FormatCompact(value)
end

local lastRateDot = {}

-- Tooltip lines of the rolling rate: { text = "Now 12.3g/h · Avg 10.1g/h", dot = "55dd55", forecast = "..." } or nil.
-- The dot is green above the average, red below it and grey within 3%.
function Metrics.RateLines(metric, scope)
    local rate, _, projected, avg = Metrics.RollingRate(metric, scope)
    if not rate then return nil end
    local L = ns.L
    local now = Metrics.FormatAmount(metric, rate) .. "/h"
    local text = avg and L.ttRateLine:format(now, Metrics.FormatAmount(metric, avg) .. "/h") or L.ttRateNow:format(now)
    local dot = "9a9a9a"
    if avg and avg > 0 then
        if rate > avg * 1.03 then
            dot = "55dd55"
        elseif rate < avg * 0.97 then
            dot = "dd5555"
        end
    end
    -- The tooltip refreshes twice a second: only a change of side is worth a log line.
    if lastRateDot[metric or "gold"] ~= dot then
        lastRateDot[metric or "gold"] = dot
        ns.Debug(
            "rate",
            "%s: %.1f/h now, %s/h average, marker %s",
            metric or "gold",
            rate,
            avg and ("%.1f"):format(avg) or "-",
            dot
        )
    end
    return {
        text = text,
        dot = dot,
        forecast = L.ttForecast:format(Metrics.FormatAmount(metric, rate), Metrics.FormatAmount(metric, projected)),
    }
end

-- Adds the rolling-rate rows (marker + "Now x · Avg y", then the one-hour forecast) to a tooltip. Returns whether
-- anything was added; nothing is added during the first two minutes. spacer puts an empty row above the block.
function Metrics.AddRateToTooltip(tip, metric, scope, spacer)
    local lines = Metrics.RateLines(metric, scope)
    if not lines then return false end
    if spacer then tip:AddLine(" ") end
    tip:AddLine(("|cff%s•|r %s"):format(lines.dot, lines.text), 0.9, 0.9, 0.9)
    tip:AddLine(lines.forecast, 0.6, 0.6, 0.6)
    return true
end

-- Plain-text rate readout for /gph status: "Gold Now 12.3g/h · Avg 10.1g/h". Nil while there is no rate.
function Metrics.RateStatusText(metric)
    local lines = Metrics.RateLines(metric)
    ns.Debug("rate", "status readout %s: %s", metric or "gold", lines and lines.text or "no rate yet")
    if not lines then return nil end
    local L = ns.L
    local label = metric == "xp" and L.metricXp
        or metric == "honor" and L.metricHonor
        or metric == "rep" and L.metricRep
        or L.metricGold
    return label .. " " .. lines.text
end

---------------------------------------------------------------------------
-- Goals: gold per hour target and daily gold goal (settings goalGoldPerHour, goalDailyGold; 0 = off)
---------------------------------------------------------------------------
-- Choices of the settings page cyclers, in gold.
ns.GOAL_CHOICES = {
    gph = { 0, 5, 10, 25, 50, 100, 250, 500 },
    daily = { 0, 50, 100, 250, 500, 1000, 2500, 5000 },
}

local GOAL_WARMUP = 60 -- seconds of session time before the gph target can count as reached

local function GoalValue(key) return math.max(0, tonumber(ns.Setting and ns.Setting(key)) or 0) end

-- Gold per hour of the session, or nil during the warm-up (same figure as the HUD headline).
local function SessionGph()
    local elapsed = ns.SessionElapsed and ns.SessionElapsed() or 0
    if elapsed < GOAL_WARMUP then return nil end
    return (ns.SessionGoldTotal and ns.SessionGoldTotal() or 0) / elapsed * 3600
end

-- Called from the 5 s ticker. Announces each goal once: the daily goal once per day (db.goalDay is saved so a /reload
-- does not repeat it), the gold per hour target once per session (db.session.goalGphDone is saved with the session).
function Metrics.CheckGoals()
    if not db then return end
    local gphGoal, dailyGoal = GoalValue("goalGoldPerHour"), GoalValue("goalDailyGold")
    if gphGoal <= 0 and dailyGoal <= 0 then return end
    local day = ns.Ledger.DayKey()
    local L = ns.L
    if dailyGoal > 0 and db.goalDay ~= day then
        local today = ns.Ledger.TodayTotals()
        if today >= dailyGoal * 10000 then
            db.goalDay = day
            ns.Debug("goal", "daily goal reached: %d of %d copper", today, dailyGoal * 10000)
            ns.Print(L.goalDailyReached:format(GoldShort(today), GoldShort(dailyGoal * 10000)))
        end
    end
    if gphGoal > 0 and db.session and not db.session.goalGphDone and ns.IsSessionRunning and ns.IsSessionRunning() then
        local rate = SessionGph()
        if rate and rate >= gphGoal * 10000 then
            db.session.goalGphDone = true
            ns.Debug("goal", "gph target reached: %.0f of %d copper/h", rate, gphGoal * 10000)
            ns.Print(L.goalGphReached:format(GoldShort(rate) .. "/h", GoldShort(gphGoal * 10000) .. "/h"))
        end
    end
end

local function GoalLine(label, current, goal, fmt)
    local pct = goal > 0 and math.floor((current or 0) / goal * 100) or 0
    local reached = current ~= nil and current >= goal
    return {
        label = label,
        text = ns.L.goalProgress:format(current and fmt(current) or "--", fmt(goal), pct),
        reached = reached,
        pct = pct,
    }
end

local GOAL_ETA_MAX = 86400 -- a goal further away than this gets no estimate

-- Time left until the daily goal at the current rate, e.g. "~35m". Nil while nothing can be said: goal reached, session
-- not running, no current rate yet (under 2 minutes of data), nothing looted lately or more than a day to go.
function Metrics.DailyGoalEta(today, goal)
    if not today or today >= goal or not (ns.IsSessionRunning and ns.IsSessionRunning()) then return nil end
    local rate = Metrics.RollingRate("gold")
    if not rate or rate <= 0 then return nil end
    local seconds = (goal - today) / rate * 3600
    if seconds > GOAL_ETA_MAX then return nil end
    local text = Metrics.FormatETA(seconds)
    return seconds < 60 and text or ("~" .. text)
end

-- Goal progress rows for the HUD tooltip: {} when no goal is set, else { { label, text, reached, pct }, ... }.
function Metrics.GoalLines()
    local lines = {}
    if not db then return lines end
    local gphGoal, dailyGoal = GoalValue("goalGoldPerHour"), GoalValue("goalDailyGold")
    if gphGoal > 0 then
        lines[#lines + 1] = GoalLine(
            ns.L.goalGphLabel,
            SessionGph(),
            gphGoal * 10000,
            function(c) return GoldShort(c) .. "/h" end
        )
    end
    if dailyGoal > 0 then
        local today = ns.Ledger.TodayTotals()
        local row = GoalLine(ns.L.goalDailyLabel, today, dailyGoal * 10000, GoldShort)
        local eta = Metrics.DailyGoalEta(today, dailyGoal * 10000)
        if eta then row.text = row.text .. " · " .. eta end
        lines[#lines + 1] = row
    end
    return lines
end

-- Adds the goal progress rows to a tooltip (green once reached). Returns whether a goal is set.
function Metrics.AddGoalsToTooltip(tip, spacer)
    local lines = Metrics.GoalLines()
    if spacer and #lines > 0 then tip:AddLine(" ") end
    for _, row in ipairs(lines) do
        if row.reached then
            tip:AddDoubleLine(row.label, row.text, 0.85, 0.85, 0.85, 0.45, 0.95, 0.55)
        else
            tip:AddDoubleLine(row.label, row.text, 0.85, 0.85, 0.85, 1, 1, 1)
        end
    end
    return #lines > 0
end

-- Short suffix for the HUD footer's "Today" figure: " (42%)" of the daily goal, "" when no daily goal is set.
function Metrics.DailyGoalSuffix(todayCopper)
    local goal = GoalValue("goalDailyGold")
    if goal <= 0 then return "" end
    return (" (%d%%)"):format(math.floor((tonumber(todayCopper) or 0) / (goal * 10000) * 100))
end

---------------------------------------------------------------------------
-- Chat report line
---------------------------------------------------------------------------
local COIN_LETTERS = { Gold = "g", Silver = "s", Copper = "c" }

local function PlainText(s)
    if type(s) ~= "string" then return tostring(s or "") end
    s = s:gsub("|T[^|]-(%a+)Icon[^|]-|t", function(coin) return COIN_LETTERS[coin] end)
    return (s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", ""):gsub("|H.-|h(.-)|h", "%1"))
end

local function DurationText(sec)
    sec = math.max(0, math.floor(sec or 0))
    if sec > 0 and sec < 60 then return ("%ds"):format(sec) end
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    if h > 0 then return ("%dh %02dm"):format(h, m) end
    return ("%dm"):format(m)
end

-- The one-line chat report of a session: name, total, gold per hour and duration, then XP, honor and reputation per
-- hour where there are any. t: an archived session entry; nil (or db.session itself) reads the running session.
function ns.BuildReportLine(t)
    local L = ns.L
    local live = (t == nil) or (db ~= nil and t == db.session)
    local s = (db and db.session) or {}
    local goldTbl = (t and t.gold) or (db and db.gold) or {}
    local total = 0
    for _, v in pairs(goldTbl) do
        total = total + (tonumber(v) or 0)
    end
    -- The live session has no elapsed field; db.elapsed only holds the time banked at the last pause. An archived
    -- entry without `elapsed` counts as zero seconds: it must not borrow the live session's time.
    local elapsed = live and (ns.SessionElapsed and ns.SessionElapsed() or (db and db.elapsed) or 0)
        or tonumber(t.elapsed)
        or 0
    local src = t or s
    local function field(name) return tonumber(src[name]) or (live and tonumber(s[name])) or 0 end
    local label = (t and t.name and t.name ~= "") and t.name or L.session
    local perHour = elapsed >= 60 and (total / elapsed * 3600) or 0
    local line = L.chatReportSummary:format(
        label,
        PlainText(ns.Money(total)),
        PlainText(ns.Money(perHour)),
        DurationText(elapsed)
    )
    if elapsed >= 60 then
        local parts = {}
        local xp, honor, rep = field("xp"), field("honor"), field("rep")
        if xp > 0 then parts[#parts + 1] = L.chatReportXp:format(Metrics.FormatCompact(xp / elapsed * 3600)) end
        if honor > 0 then
            parts[#parts + 1] = L.chatReportHonor:format(Metrics.FormatCompact(honor / elapsed * 3600))
        end
        if rep > 0 then parts[#parts + 1] = L.chatReportRep:format(Metrics.FormatCompact(rep / elapsed * 3600)) end
        if field("income") > 0 and ns.SessionCash then
            local cash = ns.SessionCash((not live) and t or nil)
            local sign = cash < 0 and "-" or ""
            parts[#parts + 1] = L.chatReportCash:format(sign .. PlainText(ns.Money(math.abs(cash) / elapsed * 3600)))
        end
        if #parts > 0 then line = line .. ", " .. table.concat(parts, ", ") end
    end
    ns.Debug("rate", "report line built (%s, %ds)", live and "live" or "archived", elapsed)
    return line
end
