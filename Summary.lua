-- One-line chat summaries: how a finished session or dungeon run went compared to the earlier ones. The figures are
-- pure functions over the saved history; only the Print* functions talk to the chat. Also the average of the current zone.
local _, ns = ...

local Summary = {}
ns.Summary = Summary

Summary.MIN_ELAPSED = 60 -- seconds before a rate says anything
Summary.MIN_COMPARE = 300 -- seconds of a session before it is compared (and counts for the average)
Summary.MIN_SESSIONS = 3 -- earlier sessions needed for a comparison
Summary.MIN_RUNS = 2 -- earlier runs of the same instance needed for a comparison

local function Num(v) return type(v) == "number" and v == v and v or 0 end

local function SessionGold(entry)
    local gold = 0
    for _, v in pairs(type(entry.gold) == "table" and entry.gold or {}) do
        gold = gold + Num(v)
    end
    return gold
end

-- Compares gold and seconds with a list of { gold, elapsed }: percent against the weighted average, and whether the
-- rate beats every one of them. Nil with fewer than minCount entries or without any gold in them.
function Summary.Compare(gold, elapsed, earlier, minCount)
    if #earlier < minCount then return nil end
    local sumGold, sumTime, best = 0, 0, 0
    for _, e in ipairs(earlier) do
        sumGold, sumTime = sumGold + e.gold, sumTime + e.elapsed
        best = math.max(best, e.gold / e.elapsed)
    end
    if sumGold <= 0 then return nil end
    local rate, avg = gold / elapsed, sumGold / sumTime
    local pct = (rate / avg - 1) * 100
    return { pct = math.floor(pct + 0.5), best = rate > best, count = #earlier }
end

-- Figures of an archived session against the other ones of the history; nil when there is nothing worth a line.
function Summary.Session(entry, history)
    if type(entry) ~= "table" then return nil end
    local gold, elapsed = SessionGold(entry), Num(entry.elapsed)
    if gold <= 0 or elapsed < Summary.MIN_ELAPSED then return nil end
    local out = { gold = gold, elapsed = elapsed, gph = gold / elapsed * 3600 }
    if elapsed >= Summary.MIN_COMPARE then
        local earlier = {}
        for _, h in ipairs(type(history) == "table" and history or {}) do
            if type(h) == "table" and h ~= entry and Num(h.elapsed) >= Summary.MIN_COMPARE then
                earlier[#earlier + 1] = { gold = SessionGold(h), elapsed = h.elapsed }
            end
        end
        out.compare = Summary.Compare(gold, elapsed, earlier, Summary.MIN_SESSIONS)
    end
    return out
end

-- Figures of a finished run against the earlier runs of the same instance and difficulty.
function Summary.Run(run, runs)
    if type(run) ~= "table" then return nil end
    local gold, elapsed = Num(run.total), Num(run.elapsed)
    if gold <= 0 or elapsed < Summary.MIN_ELAPSED then return nil end
    local earlier = {}
    for _, r in ipairs(type(runs) == "table" and runs or {}) do
        if
            type(r) == "table"
            and r ~= run
            and r.instanceID == run.instanceID
            and (r.difficulty or "") == (run.difficulty or "")
            and Num(r.elapsed) >= Summary.MIN_ELAPSED
        then
            earlier[#earlier + 1] = { gold = Num(r.total), elapsed = r.elapsed }
        end
    end
    return {
        instance = run.instance or "?",
        gold = gold,
        elapsed = elapsed,
        gph = gold / elapsed * 3600,
        compare = Summary.Compare(gold, elapsed, earlier, Summary.MIN_RUNS),
    }
end

local function Signed(pct) return (pct >= 0 and "+" or "") .. pct .. "%" end

function Summary.SessionText(s)
    local L = ns.L
    local text = L.summarySession:format(ns.Money(s.gold), ns.Report.Hours(s.elapsed), ns.Money(s.gph) .. "/h")
    local c = s.compare
    if not c then return text end
    return text .. " " .. (c.best and L.summaryBest or L.summaryVsAverage:format(Signed(c.pct)))
end

-- Called with the entry that Reset() just archived.
function Summary.PrintSession(entry, history)
    local s = Summary.Session(entry, history)
    if s then ns.Print(Summary.SessionText(s)) end
end

function Summary.RunText(s)
    local L = ns.L
    local text = L.summaryRun:format(s.instance, ns.Money(s.gold), ns.Report.Hours(s.elapsed), ns.Money(s.gph) .. "/h")
    local c = s.compare
    if not c then return text end
    return text
        .. " "
        .. (c.best and L.summaryRunBest:format(c.count + 1) or L.summaryRunAverage:format(Signed(c.pct), c.count))
end

-- Called when the player just left an instance. A ghost on the way back to its corpse has not finished the run.
function Summary.PrintRun(run, runs)
    if not ns.Setting("runSummary") then return end
    local dead = UnitIsDeadOrGhost and UnitIsDeadOrGhost("player")
    if ns.IsSecret(dead) or dead then return end
    local s = Summary.Run(run, runs)
    if s then ns.Print(Summary.RunText(s)) end
end

Summary.ZONE_DAYS = 30 -- days before today that the zone average covers
Summary.ZONE_MIN = 1800 -- seconds of recorded time a zone needs for an average

-- Average gold per hour (copper) of a zone over the daily data from firstKey up to, but without, todayKey; nil with too
-- little time.
function Summary.ZoneAverage(daily, zone, firstKey, todayKey)
    local gold, seconds = 0, 0
    for key, day in pairs(type(daily) == "table" and daily or {}) do
        if type(key) == "string" and key >= firstKey and key < todayKey and type(day) == "table" then
            local z = type(day.zones) == "table" and day.zones[zone]
            if type(z) == "table" then
                gold, seconds = gold + Num(z.v), seconds + Num(z.t)
            end
        end
    end
    if seconds < Summary.ZONE_MIN then return nil end
    return gold / seconds * 3600
end

-- The average of the zone the player is in. Past days do not change, so one scan per zone and day is enough (the HUD
-- tooltip asks twice a second).
local zoneCache = {}
function Summary.CurrentZoneAverage()
    local zone = ns.Where()
    if not ns.db or not zone or zone == "" or zone == "?" then return nil end
    local today = ns.Ledger.DayKey()
    if zoneCache.zone ~= zone or zoneCache.day ~= today or zoneCache.daily ~= ns.db.daily then
        local first = ns.Ledger.DayKey(time() - Summary.ZONE_DAYS * 86400)
        zoneCache.zone, zoneCache.day, zoneCache.daily = zone, today, ns.db.daily
        zoneCache.gph = Summary.ZoneAverage(ns.db.daily, zone, first, today)
    end
    return zoneCache.gph
end

function Summary.AddZoneToTooltip(tip)
    local gph = Summary.CurrentZoneAverage()
    if not gph then return end
    local text = ns.Metrics.FormatAmount("gold", gph) .. "/h"
    tip:AddDoubleLine(ns.L.ttZoneAverage:format(Summary.ZONE_DAYS), text, 0.85, 0.85, 0.85, 1, 1, 1)
end
