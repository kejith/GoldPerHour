-- Character comparison: one row per known character with its gold, the loot of the selected period, and the time and
-- gold/h of its always-on tracker. A pure function over the saved tables, so the tests can feed synthetic data.
--
-- What is stored per character decides what can be compared:
--   wealth.chars[key].money          wallet gold now
--   daily[day].chars[key]            loot value of that day  -> loot of any period
--   global.chars[key].gold / .elapsed  loot value and played time since tracking began (no per-day split)
-- The played time is not stored per day, so a gold/h of the selected period does not exist; gold/h is the total of the
-- character's whole tracked time instead.
local _, ns = ...

local CC = {}
ns.CharCompare = CC

CC.MIN_RATE_TIME = 60 -- seconds of tracked time a character needs for a gold/h figure
CC.MIN_BEST_TIME = 600 -- seconds it needs to be marked as the best gold/h (a few minutes of luck proves nothing)

local function Num(v)
    v = tonumber(v)
    if v == nil or v ~= v or v == math.huge or v == -math.huge then return 0 end
    return v
end

-- Total gold value of a character's always-on tracker (the per-category map global.chars[key].gold).
local function GlobalGold(g)
    local sum = 0
    if type(g) == "table" and type(g.gold) == "table" then
        for _, v in pairs(g.gold) do
            v = Num(v)
            if v > 0 then sum = sum + v end
        end
    end
    return sum
end

-- "Name-Realm" key split into its parts, for characters without a wealth entry.
local function SplitKey(key)
    local name, realm = tostring(key):match("^([^-]+)-(.+)$")
    return name or tostring(key), realm or ""
end

-- Builds the comparison. input: { wealth = db.wealth.chars, global = db.global.chars, daily = db.daily }.
-- opts: fromDay ("YYYY-MM-DD", first day of the period; nil = every saved day), current (key of the logged-in
-- character), elapsed(key, globalEntry) -> seconds (default: the saved elapsed time).
-- Returns { ok, count, rows, loot, money, elapsed, gold, gph, best } where ok means two or more characters, rows are
-- sorted by loot (then wallet) and carry { key, name, realm, class, money, loot, elapsed, gold, gph, current }; gph is
-- nil below MIN_RATE_TIME, and `best` is the key with the highest gph among characters with MIN_BEST_TIME or more.
function CC.Build(input, opts)
    input = type(input) == "table" and input or {}
    opts = type(opts) == "table" and opts or {}
    local wealth = type(input.wealth) == "table" and input.wealth or {}
    local global = type(input.global) == "table" and input.global or {}
    local daily = type(input.daily) == "table" and input.daily or {}
    local fromDay = type(opts.fromDay) == "string" and opts.fromDay or nil

    local loot = {}
    for dayKey, d in pairs(daily) do
        if
            type(dayKey) == "string"
            and type(d) == "table"
            and type(d.chars) == "table"
            and (not fromDay or dayKey >= fromDay)
        then
            for key, v in pairs(d.chars) do
                v = Num(v)
                if v > 0 then loot[key] = (loot[key] or 0) + v end
            end
        end
    end

    local keys, seen = {}, {}
    for key in pairs(wealth) do
        if type(key) == "string" and not seen[key] then
            seen[key] = true
            keys[#keys + 1] = key
        end
    end
    for key in pairs(global) do
        if type(key) == "string" and not seen[key] then
            seen[key] = true
            keys[#keys + 1] = key
        end
    end

    local res = { rows = {}, loot = 0, money = 0, elapsed = 0, gold = 0 }
    for _, key in ipairs(keys) do
        local w, g = wealth[key], global[key]
        w = type(w) == "table" and w or nil
        g = type(g) == "table" and g or nil
        local elapsed = Num(g and (type(opts.elapsed) == "function" and opts.elapsed(key, g) or g.elapsed))
        local gold = GlobalGold(g)
        -- A tracker entry that never recorded anything (created by a lookup) is no character of its own.
        if w or elapsed > 0 or gold > 0 or (loot[key] or 0) > 0 then
            local name, realm = SplitKey(key)
            local row = {
                key = key,
                name = w and w.name or name,
                realm = w and w.realm or realm,
                class = w and w.class or nil,
                money = Num(w and w.money),
                loot = loot[key] or 0,
                elapsed = elapsed,
                gold = gold,
                current = key == opts.current,
            }
            if row.realm == nil then row.realm = "" end
            if elapsed >= CC.MIN_RATE_TIME then row.gph = gold / elapsed * 3600 end
            res.rows[#res.rows + 1] = row
            res.loot, res.money = res.loot + row.loot, res.money + row.money
            res.elapsed, res.gold = res.elapsed + elapsed, res.gold + gold
            if row.gph and elapsed >= CC.MIN_BEST_TIME and (not res.bestRow or row.gph > res.bestRow.gph) then
                res.bestRow = row
            end
        end
    end
    table.sort(res.rows, function(a, b)
        if a.loot ~= b.loot then return a.loot > b.loot end
        if a.money ~= b.money then return a.money > b.money end
        return a.key < b.key
    end)
    res.count = #res.rows
    res.ok = res.count >= 2
    res.gph = res.elapsed >= CC.MIN_RATE_TIME and (res.gold / res.elapsed * 3600) or nil
    res.best = res.bestRow and res.bestRow.key or nil
    return res
end
