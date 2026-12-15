-- /gph report [day|week|month]: a chat summary of the always-on daily data (db.daily) for the last day, 7 days or 30
-- days next to the period right before it. Pure functions over a table of days, so the tests can feed synthetic data
-- and a fake clock; only Report.Run reads the saved variables and prints.
local _, ns = ...

local Report = {}
ns.Report = Report

-- Days per period, like the dashboard filters (7d = today and the 6 days before).
Report.DAYS = { day = 1, week = 7, month = 30 }
Report.DEFAULT = "week"
Report.ALIASES = {
    day = "day",
    today = "day",
    d = "day",
    tag = "day",
    heute = "day",
    week = "week",
    w = "week",
    woche = "week",
    month = "month",
    m = "month",
    monat = "month",
}

-- Period name of a command argument: "" is the default, an unknown word is nil.
function Report.ParsePeriod(arg)
    arg = tostring(arg or ""):lower():match("^%s*(.-)%s*$")
    if arg == "" then return Report.DEFAULT end
    return Report.ALIASES[arg]
end

local function Num(v)
    v = tonumber(v)
    if v == nil or v ~= v or v == math.huge or v == -math.huge then return 0 end
    return v
end

-- Gold (copper) looted on one saved day: the sum over its categories.
local function DayGold(d)
    local sum = 0
    if type(d.loot) == "table" then
        for _, lb in pairs(d.loot) do
            if type(lb) == "table" then
                local v = Num(lb.v)
                if v > 0 then sum = sum + v end
            end
        end
    end
    return sum
end

-- Local calendar day key `back` days before `now`. The step starts at local noon, so a clock change (a 23 or 25
-- hour day) cannot skip or repeat a date. opts.date(fmt, ts) is the injected clock (default: the game's `date`).
local function DayKeyBack(now, back, dateFn)
    local h, m, s = tostring(dateFn("%H:%M:%S", now)):match("(%d+):(%d+):(%d+)")
    local noon = now - ((tonumber(h) or 0) * 3600 + (tonumber(m) or 0) * 60 + (tonumber(s) or 0)) + 43200
    return dateFn("%Y-%m-%d", noon - back * 86400)
end

-- Sums the days with firstKey <= key < endKey (endKey optional) and key <= lastKey (optional): days after today (a
-- clock set back) belong to no period.
local function Sum(days, firstKey, endKey, lastKey)
    local res = { gold = 0, active = 0, activeDays = 0, days = 0, bestGold = 0 }
    for key, d in pairs(days) do
        if
            type(key) == "string"
            and type(d) == "table"
            and key >= firstKey
            and (not endKey or key < endKey)
            and (not lastKey or key <= lastKey)
        then
            local gold, active = DayGold(d), math.max(0, Num(d.activeTime))
            res.days = res.days + 1
            res.gold = res.gold + gold
            res.active = res.active + active
            if gold > 0 or active > 0 then res.activeDays = res.activeDays + 1 end
            -- The earliest day wins a tie, so the result does not depend on the table order.
            if gold > res.bestGold or (gold == res.bestGold and gold > 0 and key < (res.bestDay or "")) then
                res.bestGold, res.bestDay = gold, key
            end
        end
    end
    res.hours = res.active / 3600
    res.gph = res.active >= 60 and (res.gold / res.active * 3600) or nil
    return res
end

-- Percent change from `old` to `new`, rounded; nil when there is nothing to compare with.
function Report.Change(new, old)
    if type(new) ~= "number" or type(old) ~= "number" or old <= 0 then return nil end
    return math.floor((new - old) / old * 100 + 0.5)
end

-- Builds the report of one period from the saved days ({ ["2026-12-14"] = { loot = { cat = { v = copper } },
-- activeTime = seconds }, ... }). opts: now (epoch, default time()), date (fmt, ts) -> string (default `date`).
-- Returns { period, days, current, previous, goldChange, gphChange } where current/previous hold
-- { gold, active (seconds), hours, gph (nil under a minute of time), activeDays, bestDay, bestGold }.
function Report.Build(days, period, opts)
    opts = type(opts) == "table" and opts or {}
    local n = Report.DAYS[period] or Report.DAYS[Report.DEFAULT]
    if not Report.DAYS[period] then period = Report.DEFAULT end
    days = type(days) == "table" and days or {}
    local now = Num(opts.now)
    if now <= 0 then now = time() end
    local dateFn = type(opts.date) == "function" and opts.date or date
    local curFirst = DayKeyBack(now, n - 1, dateFn)
    local prevFirst = DayKeyBack(now, 2 * n - 1, dateFn)
    local today = DayKeyBack(now, 0, dateFn)
    local cur = Sum(days, curFirst, nil, today)
    local prev = Sum(days, prevFirst, curFirst)
    return {
        period = period,
        days = n,
        first = curFirst,
        current = cur,
        previous = prev,
        goldChange = Report.Change(cur.gold, prev.gold),
        gphChange = Report.Change(cur.gph, prev.gph),
    }
end

-- "12h 05m" / "45m" of a number of seconds.
function Report.Hours(seconds)
    local minutes = math.floor(Num(seconds) / 60 + 0.5)
    if minutes >= 60 then return ("%dh %02dm"):format(math.floor(minutes / 60), minutes % 60) end
    return ("%dm"):format(minutes)
end

local function Signed(pct)
    if pct == nil then return "--" end
    return (pct > 0 and "+" or "") .. pct .. "%"
end

-- Chat lines of a report (see Report.Build). opts.L (texts) and opts.money (copper -> text) default to the addon's.
function Report.Lines(res, opts)
    opts = type(opts) == "table" and opts or {}
    local L = opts.L or ns.L
    local money = opts.money or ns.Money
    local cur, prev = res.current, res.previous
    local label = L["reportPeriod_" .. res.period] or res.period
    local prevLabel = L["reportPrev_" .. res.period] or res.period
    if cur.gold <= 0 and cur.active <= 0 then return { L.reportNoData:format(label) } end
    local lines = {}
    local rate = cur.gph and (money(cur.gph) .. "/h") or "--"
    lines[1] = L.reportMain:format(label, money(cur.gold), Report.Hours(cur.active), rate)
    if res.days > 1 then
        local best = cur.bestDay and L.reportBest:format(cur.bestDay, money(cur.bestGold)) or ""
        lines[#lines + 1] = (best ~= "" and (best .. " · ") or "") .. L.reportActive:format(cur.activeDays, res.days)
    end
    if prev.gold <= 0 and prev.active <= 0 then
        lines[#lines + 1] = L.reportPrevNone:format(prevLabel)
    else
        local prevRate = prev.gph and (money(prev.gph) .. "/h") or "--"
        lines[#lines + 1] = L.reportPrev:format(
            prevLabel,
            money(prev.gold),
            Report.Hours(prev.active),
            prevRate,
            Signed(res.goldChange),
            Signed(res.gphChange)
        )
    end
    return lines
end

-- /gph report [day|week|month]
function Report.Run(arg)
    local L = ns.L
    local period = Report.ParsePeriod(arg)
    if not period then
        ns.Print(L.reportUsage)
        return
    end
    local db = ns.db
    local res = Report.Build(db and db.daily or {}, period)
    for _, line in ipairs(Report.Lines(res)) do
        ns.Print(line)
    end
end
