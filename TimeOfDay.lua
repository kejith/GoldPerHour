-- Time of day / weekday analysis: when does the gold come in fastest? A pure function over the archived sessions
-- (db.history): sessions of at least 5 minutes are attributed to the 3-hour block and the weekday of their start
-- (local client time), and every row reports sum(gold) / sum(hours), never a mean of per-session rates.
local _, ns = ...

local TOD = {}
ns.TimeOfDay = TOD

TOD.BLOCK_HOURS = 3 -- hours per block of the day (must divide 24)
TOD.MIN_ELAPSED = 300 -- seconds a session needs to count: shorter ones are too noisy (same as the "best" rule)
TOD.MIN_ROW_SESSIONS = 2 -- sessions a row needs to be marked best: one lucky session proves nothing
TOD.MIN_SESSIONS = 3 -- qualifying sessions needed before the table is worth showing
-- Weekday rows are indexed like os.date("*t").wday (1 = Sunday); the table lists Monday first.
TOD.WEEKDAY_ORDER = { 2, 3, 4, 5, 6, 7, 1 }

local function Num(v)
    v = tonumber(v)
    if v == nil or v ~= v or v == math.huge or v == -math.huge then return nil end
    return v
end

-- Local broken-down time of a timestamp; follows the client's timezone (the game's `date` is os.date).
function TOD.LocalTime(ts)
    local fn = date or os.date
    local ok, t = pcall(fn, "*t", ts)
    if ok and type(t) == "table" then return t end
    return nil
end

-- Epoch second a session started at: `started`, else the end minus its length (older entries), else nil.
local function StartOf(h, elapsed)
    local started = Num(h.started)
    if started and started > 0 then return started end
    local ended = Num(h.ended) or Num(h.archived)
    if ended and ended > 0 then return ended - elapsed end
    return nil
end

-- Gross gold of one archived session in copper (the per-category map db.history[n].gold).
local function GoldOf(h)
    local sum = 0
    if type(h.gold) == "table" then
        for _, v in pairs(h.gold) do
            v = Num(v)
            if v and v > 0 then sum = sum + v end
        end
    end
    return sum
end

local function NewRows(n)
    local rows = {}
    for i = 1, n do
        rows[i] = { index = i, sessions = 0, elapsed = 0, gold = 0 }
    end
    return rows
end

local function Finish(rows, minRowSessions)
    local best
    for _, r in ipairs(rows) do
        if r.sessions > 0 and r.elapsed > 0 then
            r.gph = r.gold / r.elapsed * 3600
            if r.sessions >= minRowSessions and (not best or r.gph > best.gph) then best = r end
        end
    end
    return best and best.index or nil
end

local function Add(row, elapsed, gold, gph)
    row.sessions = row.sessions + 1
    row.elapsed = row.elapsed + elapsed
    row.gold = row.gold + gold
    if not row.bestGph or gph > row.bestGph then row.bestGph = gph end
end

-- Analysis of archived sessions. opts (all optional): minElapsed, minSessions, minRowSessions (sessions a row needs
-- to be the best one, default 2), blockHours, localtime(ts) -> a table with `hour` (0-23) and `wday` (1 = Sunday), as
-- os.date("*t", ts) returns it. A session whose wall span (end minus start) exceeds its active time by more than
-- one block is skipped: a session paused for days keeps its first start and would be attributed wrongly.
-- Returns {
--   ok         enough qualifying sessions (at least minSessions)
--   qualifying sessions that counted, skipped: sessions that did not (too short, no start time, bad data)
--   gold, elapsed, gph   totals over the qualifying sessions (gph is nil without time)
--   blocks     one row per block of the day: { index, sessions, elapsed, gold, gph, bestGph }
--   weekdays   seven rows indexed by wday, same fields
--   bestBlock, bestWeekday   index of the row with the highest weighted gold/h among rows with at least
--                            minRowSessions sessions (nil when no row has that many)
-- }
function TOD.Build(sessions, opts)
    opts = type(opts) == "table" and opts or {}
    local minElapsed = Num(opts.minElapsed) or TOD.MIN_ELAPSED
    local minSessions = Num(opts.minSessions) or TOD.MIN_SESSIONS
    local blockHours = Num(opts.blockHours) or TOD.BLOCK_HOURS
    local minRowSessions = Num(opts.minRowSessions) or TOD.MIN_ROW_SESSIONS
    if blockHours < 1 or blockHours > 24 or 24 % blockHours ~= 0 or blockHours ~= math.floor(blockHours) then
        blockHours = TOD.BLOCK_HOURS
    end
    local localtime = type(opts.localtime) == "function" and opts.localtime or TOD.LocalTime

    local res = {
        qualifying = 0,
        skipped = 0,
        gold = 0,
        elapsed = 0,
        blockHours = blockHours,
        blocks = NewRows(24 / blockHours),
        weekdays = NewRows(7),
    }
    if type(sessions) == "table" then
        for _, h in ipairs(sessions) do
            local used = false
            if type(h) == "table" then
                local elapsed = Num(h.elapsed) or 0
                local start = elapsed >= minElapsed and elapsed > 0 and StartOf(h, elapsed) or nil
                local finish = Num(h.ended) or Num(h.archived)
                if start and Num(h.started) and finish and finish - start > elapsed + blockHours * 3600 then
                    start = nil -- long pauses: the real start of the played time is unknown
                end
                local lt = start and localtime(start)
                local hour = type(lt) == "table" and Num(lt.hour) or nil
                local wday = type(lt) == "table" and Num(lt.wday) or nil
                if hour and wday and hour >= 0 and hour < 24 and wday >= 1 and wday <= 7 then
                    local gold = GoldOf(h)
                    local gph = gold / elapsed * 3600
                    Add(res.blocks[math.floor(hour / blockHours) + 1], elapsed, gold, gph)
                    Add(res.weekdays[math.floor(wday)], elapsed, gold, gph)
                    res.qualifying, res.gold, res.elapsed = res.qualifying + 1, res.gold + gold, res.elapsed + elapsed
                    used = true
                end
            end
            if not used then res.skipped = res.skipped + 1 end
        end
    end
    res.gph = res.elapsed > 0 and (res.gold / res.elapsed * 3600) or nil
    res.bestBlock = Finish(res.blocks, minRowSessions)
    res.bestWeekday = Finish(res.weekdays, minRowSessions)
    res.ok = res.qualifying >= minSessions
    return res
end

-- "00:00-03:00" label of block `index` (1-based).
function TOD.BlockLabel(index, blockHours)
    blockHours = blockHours or TOD.BLOCK_HOURS
    local from = (index - 1) * blockHours
    return ("%02d:00-%02d:00"):format(from, from + blockHours)
end
