-- Always-on historical recording: daily loot & cashflow buckets, shared dungeon gold,
-- auction house invoices, dungeon runs, top drops and transaction ledger.
local _, ns = ...

local Ledger = {}
ns.Ledger = Ledger

local MAX_LEDGER = 1000
local MAX_RUNS = 200
local MAX_DROPS = 200
local DAILY_ITEM_RETENTION_DAYS = 90
local RUN_ITEM_LIMIT = 25 -- items kept per archived run (the run totals stay complete)
local RUN_RESUME_GAP = 1800 -- same instance after this much inactivity is a new run, not a continuation
local MAIL_GRACE = 5
local CLAIM_WINDOW = 1.5 -- the chat line of a money change comes up to ~1.0 s after it (measured in the debug log)
local QUEST_WINDOW = 2.0
local DEPOSIT_WINDOW = 4.0
local REPAIR_WINDOW = 1.5
local BANK_WINDOW = 2.0 -- PLAYER_MONEY and ACCOUNT_MONEY of one Warband bank transfer arrive within this, in any order

local db
local hooksInstalled = false
local itemNameToID = {}

-- Transient interaction state used to classify PLAYER_MONEY deltas accurately.
local ui = {
    merchant = false,
    mail = false,
    ah = false,
    taxi = false,
    trainer = false,
    trade = false,
    accountBank = false,
    bank = false, -- any bank frame (Banker, CharacterBanker): it can show the Warband money tab too
    guildBank = false,
}

local pendingMails = {}
local pendingSendMail = nil
local pendingQuest = nil
local claimedChatMoneys = {}
local recentLootMoney = {} -- loot coin booked from PLAYER_MONEY that its chat lines (one or several) may still follow
local otherIncomeQueue = {} -- unclassified positive PLAYER_MONEY events that late CHAT_MSG_MONEY lines may claim (a burst can hold several)
-- Debug log only: the last money change and the entries that left a claim queue unmatched, to see how late a chat line
-- came and whether the entry it belonged to had already expired.
local lastMoneyEvent = nil -- { delta, at }
local recentlyExpired = {} -- { name, amount, age, at }
local EXPIRED_KEEP, SUSPECT_WINDOW = 8, 5
local ahSeq = 0 -- orders post/buy actions that happen within the same clock tick
local ahPostSeq, ahPostUntil = 0, 0
local ahBuySeq, ahBuyUntil = 0, 0
local repairUntil = 0
-- Warband bank money as last reconciled while a bank frame is open, and a money change booked there that a late
-- ACCOUNT_MONEY may still reveal as a transfer: { claim, delta, base, at }.
local bankBase = nil
local bankPending = nil

-- Localized currency patterns derived from WoW's own GlobalStrings so parsing works in any client locale.
local GOLD_PATS, SILVER_PATS, COPPER_PATS

local function AmountPatterns(fmt, fallback)
    local pats = {}
    for _, variant in ipairs(ns.FormatVariants(fmt)) do
        pats[#pats + 1] = ns.FormatToPattern(variant, true)
    end
    if #pats == 0 then pats[1] = fallback end
    return pats
end

local function InitPatterns()
    GOLD_PATS = AmountPatterns(_G.GOLD_AMOUNT, "(%d+)%s*[Gg]old")
    SILVER_PATS = AmountPatterns(_G.SILVER_AMOUNT, "(%d+)%s*[Ss]il[bv]er")
    COPPER_PATS = AmountPatterns(_G.COPPER_AMOUNT, "(%d+)%s*[CKck][ou]p[pf]er")
end

local function Amount(text, pats)
    for _, pat in ipairs(pats) do
        local n = tonumber(text:match(pat))
        if n then return n end
    end
    return 0
end

function Ledger.ParseMoneyText(text)
    if type(text) ~= "string" or ns.IsSecret(text) or text == "" then return 0 end
    if not GOLD_PATS then InitPatterns() end
    -- Strip texture strings, parenthetical guild-bank deposits, and thousands separators inside numbers.
    local clean = text:gsub("|T.-|t", ""):gsub("%b()", "")
    local changed = 1
    while changed > 0 do
        clean, changed = clean:gsub("(%d)[,%.](%d%d%d)", "%1%2")
    end
    local g = Amount(clean, GOLD_PATS)
    local s = Amount(clean, SILVER_PATS)
    local c = Amount(clean, COPPER_PATS)
    return g * 10000 + s * 100 + c
end

local function CacheItemName(name, id)
    if type(name) == "string" and name ~= "" and type(id) == "number" and id > 0 then itemNameToID[name] = id end
end

local function ResolveItemID(name, link)
    if type(link) == "string" then
        local id = tonumber(link:match("item:(%d+)"))
        if id then return id end
    end
    if type(name) ~= "string" or name == "" then return nil end
    if itemNameToID[name] then return itemNameToID[name] end
    if C_Item and C_Item.GetItemInfo then
        local ok, _, itemLink = pcall(C_Item.GetItemInfo, name)
        if ok and type(itemLink) == "string" then
            local id = tonumber(itemLink:match("item:(%d+)"))
            if id then
                CacheItemName(name, id)
                return id
            end
        end
    end
    return nil
end

-- Old days lose their item detail (90 days), carry no per-faction standing detail or empty zone rows,
-- The day aggregates (totals, cashflow, zones with activity) are kept for good.
local function PruneOldDailyItems()
    if not db or not db.daily then return end
    local nowTs = time()
    local cutoff = Ledger.DayKey(nowTs - DAILY_ITEM_RETENTION_DAYS * 86400)
    -- Items worth nothing (no market and no vendor value) are only kept for a month; day totals are unaffected.
    local zeroCutoff = Ledger.DayKey(nowTs - 30 * 86400)
    for dayKey, d in pairs(db.daily) do
        if type(dayKey) == "string" and type(d) == "table" then
            if dayKey < cutoff then
                if type(d.items) == "table" then d.items = {} end
                if type(d.zones) == "table" then
                    for zone, zb in pairs(d.zones) do
                        if type(zb) == "table" and (zb.v or 0) == 0 and (zb.t or 0) < 300 then d.zones[zone] = nil end
                    end
                end
                -- repFactions keep their standing fields: the desktop app reads the oldest day's reaction.
            elseif type(d.items) == "table" then
                local old = dayKey < zeroCutoff
                for itemKey, it in pairs(d.items) do
                    if type(it) == "table" then
                        if old and (it.v or 0) == 0 and (it.vv or 0) == 0 then
                            d.items[itemKey] = nil
                        else
                            CacheItemName(it.name, it.id)
                        end
                    end
                end
            end
        end
    end
end

function Ledger.DayKey(ts) return date("%Y-%m-%d", ts or time()) end

function Ledger.EnsureDay(dayKey)
    dayKey = dayKey or Ledger.DayKey()
    local d = db.daily[dayKey]
    if not d then
        d = {
            loot = {},
            items = {},
            zones = {},
            chars = {},
            cashflow = { income = {}, expense = {} },
            ah = { sales = 0, gross = 0, cut = 0, deposit = 0, net = 0, buys = 0, buyTotal = 0 },
            activeTime = 0,
            xp = 0,
            xpSources = {},
            honor = 0,
            honorSources = {},
            hk = 0,
            rep = 0,
            repFactions = {},
        }
        db.daily[dayKey] = d
    else
        d.loot = d.loot or {}
        d.items = d.items or {}
        d.zones = d.zones or {}
        d.chars = d.chars or {}
        d.cashflow = d.cashflow or { income = {}, expense = {} }
        d.cashflow.income = d.cashflow.income or {}
        d.cashflow.expense = d.cashflow.expense or {}
        d.ah = d.ah or { sales = 0, gross = 0, cut = 0, deposit = 0, net = 0, buys = 0, buyTotal = 0 }
        d.activeTime = d.activeTime or 0
        d.xp = d.xp or 0
        d.xpSources = d.xpSources or {}
        d.honor = d.honor or 0
        d.honorSources = d.honorSources or {}
        d.hk = d.hk or 0
        d.rep = d.rep or 0
        d.repFactions = d.repFactions or {}
    end
    return d
end

function Ledger.Today()
    if not db then return nil end
    return Ledger.EnsureDay()
end

function Ledger.TodayTotals()
    if not db then return 0, 0, 0, 0 end
    local d = db.daily[Ledger.DayKey()]
    if not d then return 0, 0, 0, 0 end
    local lootTotal, inc, exp = 0, 0, 0
    for _, bucket in pairs(d.loot or {}) do
        lootTotal = lootTotal + (bucket.v or 0)
    end
    for _, v in pairs((d.cashflow and d.cashflow.income) or {}) do
        inc = inc + v
    end
    for _, v in pairs((d.cashflow and d.cashflow.expense) or {}) do
        exp = exp + v
    end
    return lootTotal, inc, exp, inc - exp
end

-- Drops the oldest entries in one pass (Lua 5.1 has no table.move).
local function TrimRing(list, maxLen)
    local n = #list
    local drop = n - maxLen
    if drop <= 0 then return end
    for i = 1, maxLen do
        list[i] = list[i + drop]
    end
    for i = maxLen + 1, n do
        list[i] = nil
    end
end

-- The reports and the dashboard tables sort and compare by `t`: an entry without a numeric timestamp (hand-edited
-- or damaged saves) would raise in every one of them, so it is dropped on load.
local function DropDamaged(list)
    local keep = 0
    local n = #list
    for i = 1, n do
        local e = list[i]
        if type(e) == "table" then
            -- A numeric string (hand-edited save) is coerced; anything else without a timestamp is dropped.
            if type(e.t) ~= "number" then e.t = tonumber(e.t) end
        end
        if type(e) == "table" and type(e.t) == "number" then
            keep = keep + 1
            list[keep] = e
        end
    end
    for i = keep + 1, n do
        list[i] = nil
    end
end

-- Rings may overshoot by a small slack so trimming happens in batches instead of on every insert;
-- Ledger.Init trims back to the exact size.
local function PushRing(list, entry, maxLen)
    list[#list + 1] = entry
    if #list > maxLen + math.max(8, math.floor(maxLen / 10)) then TrimRing(list, maxLen) end
end

local function AddLedgerEntry(dir, kind, amount, extra)
    local zone = ns.Where()
    local charKey = ns.CharKey()
    local entry = {
        t = time(),
        char = charKey,
        zone = zone,
        kind = kind,
        dir = dir,
        amount = math.floor(amount + 0.5),
    }
    if extra then
        for k, v in pairs(extra) do
            if v ~= nil then entry[k] = v end
        end
    end
    PushRing(db.ledger, entry, MAX_LEDGER)
end

-- Books a money change into the day's cashflow (when trackAlways is on) and into the running session's cash
-- (independent of trackAlways). Returns whether the session took it, so a late claim can take it back there too.
function Ledger.RecordCashflow(dir, kind, amount, extra, skipLedger)
    if not db or not amount or amount <= 0 then return false end
    amount = math.floor(amount + 0.5)
    local inSession = ns.RecordSessionCash and ns.RecordSessionCash(dir, kind, amount, extra) or false
    if not ns.Setting("trackAlways") then return inSession end
    ns.Debug("ledger", "cashflow %s %s %d%s", dir, kind, amount, skipLedger and " (no ledger row)" or "")
    local d = Ledger.EnsureDay()
    local bucket = dir == "in" and d.cashflow.income or d.cashflow.expense
    bucket[kind] = (bucket[kind] or 0) + amount
    if not skipLedger then AddLedgerEntry(dir, kind, amount, extra) end
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
    return inSession
end

-- Takes back a cashflow booking made a moment ago (a late CHAT_MSG_MONEY revealed it was loot, not "other").
-- claim: the entry QueueLateClaim made; only the books it actually reached are corrected. amount may be a part of
-- claim.amount (one of several chat lines a single money change carried): call this before reducing claim.amount.
local function UnbookCashflow(claim, amount)
    if not db then return end
    if amount >= (claim.amount or amount) then claim.done = true end
    local dir, kind, dayKey = claim.dir or "in", claim.kind or "other", claim.day
    if claim.session and ns.UnbookSessionCash then ns.UnbookSessionCash(dir, kind, amount) end
    if not claim.daily then return end
    ns.Debug("ledger", "unbook cashflow %s %s %d (day %s)", dir, kind, amount, dayKey)
    local d = db.daily and db.daily[dayKey]
    if d and d.cashflow then
        local bucket = dir == "in" and d.cashflow.income or d.cashflow.expense
        if bucket and bucket[kind] then
            bucket[kind] = math.max(0, bucket[kind] - amount)
            if bucket[kind] == 0 then bucket[kind] = nil end
        end
    end
    local rowAmount = claim.amount or amount
    for i = #db.ledger, math.max(1, #db.ledger - 5), -1 do
        local e = db.ledger[i]
        if e and e.dir == dir and e.kind == kind and e.amount == rowAmount then
            if amount < rowAmount then
                e.amount = rowAmount - amount
            else
                table.remove(db.ledger, i)
            end
            break
        end
    end
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
end

-- One piece of a booked row (count field n or count, money fields listed in `fields`) leaves at its average value.
-- Returns what was taken from each field, nil when the row holds none.
function ns.TakeOneFromRow(rows, key, countField, fields)
    local row = rows and rows[key]
    local count = type(row) == "table" and tonumber(row[countField]) or 0
    if count < 1 then return nil end
    local taken = {}
    for _, field in ipairs(fields) do
        local value = tonumber(row[field]) or 0
        taken[field] = count <= 1 and value or math.floor(value / count + 0.5)
        row[field] = math.max(0, value - taken[field])
    end
    row[countField] = count - 1
    if row[countField] < 1 then rows[key] = nil end
    return taken
end

local function Lower(t, key, by)
    if t and key and type(t[key]) == "number" then t[key] = math.max(0, t[key] - by) end
end

-- A disenchanted item is gone and its materials are booked as new loot: take the piece out of today's books, if today
-- booked it. Items of earlier days stay as they were.
function Ledger.RemoveLootItem(id, zone, charKey)
    if not db or not ns.Setting("trackAlways") then return end
    local d = db.daily[Ledger.DayKey()]
    local row = d and d.items and d.items[id]
    local taken = ns.TakeOneFromRow(d and d.items, id, "n", { "v", "vv" })
    if not taken then return end
    local lb = d.loot[row.cat]
    Lower(lb, "v", taken.v)
    Lower(lb, "vv", taken.vv)
    Lower(d.zones[zone], "v", taken.v)
    Lower(d.chars, charKey, taken.v)

    local run = db.activeRun
    if run and (not run.char or not charKey or run.char == charKey) then
        local booked = ns.TakeOneFromRow(run.items, id, "count", { "value", "vendor" })
        if booked then
            Lower(run, "lootValue", booked.value)
            Lower(run, "vendorValue", booked.vendor)
        end
    end
end

function Ledger.RecordLootItem(cat, id, link, name, quality, qty, value, vendorValue, source, zone, charKey)
    if not db or not ns.Setting("trackAlways") then
        ns.Debug("ledger", "loot item %s x%s not booked: trackAlways is off", id, qty)
        return
    end
    ns.Debug(
        "ledger",
        "loot item %s x%s [%s] value %s (vendor %s, source %s)",
        id,
        qty,
        cat,
        value,
        vendorValue,
        source
    )
    value = math.floor((value or 0) + 0.5)
    vendorValue = math.floor((vendorValue or 0) + 0.5)
    local d = Ledger.EnsureDay()
    local lb = d.loot[cat]
    if not lb then
        lb = { v = 0, vv = 0, c = 0 }
        d.loot[cat] = lb
    end
    lb.v = lb.v + value
    lb.vv = lb.vv + vendorValue

    local itemKey = id or name or "?"
    local it = d.items[itemKey]
    if not it then
        it = {
            id = id,
            name = name or (link and link:match("%[(.-)%]")) or "?",
            q = quality,
            n = 0,
            v = 0,
            vv = 0,
            cat = cat,
        }
        d.items[itemKey] = it
    end
    it.q = quality or it.q
    it.n = it.n + qty
    it.v = it.v + value
    it.vv = it.vv + vendorValue
    CacheItemName(it.name, id)

    if zone and zone ~= "" then
        local zb = d.zones[zone]
        if not zb then
            zb = { v = 0, c = 0, t = 0 }
            d.zones[zone] = zb
        end
        zb.v = zb.v + value
    end
    if charKey then d.chars[charKey] = (d.chars[charKey] or 0) + value end

    -- Active dungeon run attribution (only if the active run belongs to the current character).
    local run = db.activeRun
    if run and (not run.char or not charKey or run.char == charKey) then
        run.lastActivity = time()
        run.lootValue = (run.lootValue or 0) + value
        run.vendorValue = (run.vendorValue or 0) + vendorValue
        run.items = run.items or {}
        local ri = run.items[itemKey]
        if not ri then
            ri = { id = id, name = it.name, quality = quality, count = 0, value = 0, vendor = 0 }
            run.items[itemKey] = ri
        end
        ri.count = ri.count + qty
        ri.value = ri.value + value
        ri.vendor = ri.vendor + vendorValue
    end

    -- Top-drops highlight log + optional audio/toast alert.
    local minQ = ns.Setting("minDropQuality")
    local minV = ns.Setting("minDropValue")
    if (quality and minQ and quality >= minQ) or (minV and minV > 0 and value >= minV) then
        local drop = {
            t = time(),
            char = charKey or ns.CharKey(),
            zone = zone or ns.Where(),
            cat = cat,
            id = id,
            name = it.name,
            quality = quality,
            count = qty,
            value = value,
            vendor = vendorValue,
            source = source,
        }
        PushRing(db.drops, drop, MAX_DROPS)
        if ns.OnNotableDrop then ns.OnNotableDrop(drop, link) end
    end
    if ns.Metrics and ns.Metrics.RecordGlobalItem then
        ns.Metrics.RecordGlobalItem(cat, id, link, it.name, quality, qty, value, vendorValue, source, zone)
    end
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
end

function Ledger.RecordLootMoney(cat, copper, zone, charKey)
    if not db or not ns.Setting("trackAlways") or not copper or copper <= 0 then return end
    copper = math.floor(copper + 0.5)
    ns.Debug("ledger", "loot money %d [%s]", copper, cat)
    ns.DebugTally("lootCoinBooked", copper)
    local d = Ledger.EnsureDay()
    local lb = d.loot[cat]
    if not lb then
        lb = { v = 0, vv = 0, c = 0 }
        d.loot[cat] = lb
    end
    lb.v = lb.v + copper
    lb.vv = lb.vv + copper
    lb.c = lb.c + copper

    if zone and zone ~= "" then
        local zb = d.zones[zone]
        if not zb then
            zb = { v = 0, c = 0, t = 0 }
            d.zones[zone] = zb
        end
        zb.v = zb.v + copper
        zb.c = zb.c + copper
    end
    if charKey then d.chars[charKey] = (d.chars[charKey] or 0) + copper end

    -- Book into cashflow income (skip individual mob coin rows in db.ledger to avoid noise).
    local cfKind = (cat == "dungeon" or cat == "raid") and "dungeon" or "loot"
    Ledger.RecordCashflow("in", cfKind, copper, nil, true)

    local run = db.activeRun
    if run and (not run.char or not charKey or run.char == charKey) then
        run.lastActivity = time()
        run.coin = (run.coin or 0) + copper
        if cat == "dungeon" or cat == "raid" then run.dungeonCoin = (run.dungeonCoin or 0) + copper end
    end
    if ns.Metrics and ns.Metrics.RecordGlobalMoney then ns.Metrics.RecordGlobalMoney(cat, copper, zone) end
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
end

function Ledger.TickZone(dt)
    if not db or not ns.Setting("trackAlways") or not dt or dt <= 0 then return end
    -- An AFK player is still inside the instance: keep the run alive so it is not mistaken for a dead one.
    if db.activeRun and db.activeRun.char == ns.CharKey() then db.activeRun.lastActivity = time() end
    if UnitIsAFK then
        local afk = UnitIsAFK("player")
        if not ns.IsSecret(afk) and afk then return end
    end
    local zone = ns.Where()
    if not zone or zone == "" or zone == "?" then return end
    local d = Ledger.EnsureDay()
    local zb = d.zones[zone]
    if not zb then
        zb = { v = 0, c = 0, t = 0 }
        d.zones[zone] = zb
    end
    zb.t = zb.t + dt
end

local LOCKOUT_HOUR = 3600
local LOCKOUT_DAY = 86400
local LOCKOUT_HOUR_LIMIT = 5
local LOCKOUT_DAY_LIMIT = 30

local function PruneLockouts(nowTs)
    if not db or type(db.lockouts) ~= "table" then return end
    nowTs = nowTs or time()
    local i = 1
    while i <= #db.lockouts do
        local lo = db.lockouts[i]
        -- The game counts a new instance from the moment of entry, not from the moment of leaving.
        local ref = (type(lo) == "table") and (lo.entered or lo.left) or 0
        if (nowTs - ref) > LOCKOUT_DAY then
            table.remove(db.lockouts, i)
        else
            i = i + 1
        end
    end
end

-- Walking back into an instance the character entered less than an hour ago (wipe run, disconnect, /reload
-- after a crash) is not a new instance for the entry limit, unless the instances were reset in between.
local function HasRecentLockout(instanceID, difficulty, charKey, nowTs)
    local resetAt = db.lastInstanceReset or 0
    for i = #db.lockouts, 1, -1 do
        local lo = db.lockouts[i]
        if
            type(lo) == "table"
            and lo.char == charKey
            and lo.instanceID == (instanceID or 0)
            and (lo.difficulty or "") == (difficulty or "")
            and lo.entered
            and lo.entered > resetAt
            and (nowTs - lo.entered) < LOCKOUT_HOUR
        then
            return true
        end
    end
    return false
end

-- Returns whether the entry counts as a new instance.
local function RecordLockoutEnter(name, instanceID, difficulty, charKey, nowTs)
    if not db then return end
    db.lockouts = db.lockouts or {}
    PruneLockouts(nowTs)
    if HasRecentLockout(instanceID, difficulty, charKey, nowTs) then return false end
    db.lockouts[#db.lockouts + 1] = {
        instance = name or "?",
        instanceID = instanceID or 0,
        difficulty = difficulty or "",
        char = charKey,
        entered = nowTs,
        left = nil,
    }
    return true
end

local function StampLockoutExit(instanceID, charKey, endedTs)
    if not db or type(db.lockouts) ~= "table" then return end
    for i = #db.lockouts, 1, -1 do
        local lo = db.lockouts[i]
        if type(lo) == "table" and not lo.left and lo.instanceID == instanceID and lo.char == charKey then
            lo.left = endedTs
            return
        end
    end
end

function Ledger.GetLockoutStatus(nowTs)
    nowTs = nowTs or time()
    PruneLockouts(nowTs)
    local hourly, daily = 0, 0
    local oldestHourRef, oldestDayRef
    local list = (db and db.lockouts) or {}
    -- Counted across the whole account on purpose: overstating the used slots is safer than hiding a lockout.
    for _, lo in ipairs(list) do
        if type(lo) == "table" then
            local ref = lo.entered or lo.left or nowTs
            local age = nowTs - ref
            if age <= LOCKOUT_DAY then
                daily = daily + 1
                if not oldestDayRef or ref < oldestDayRef then oldestDayRef = ref end
            end
            if age <= LOCKOUT_HOUR then
                hourly = hourly + 1
                if not oldestHourRef or ref < oldestHourRef then oldestHourRef = ref end
            end
        end
    end
    local nextHourIn = oldestHourRef and math.max(0, (oldestHourRef + LOCKOUT_HOUR) - nowTs) or 0
    local nextDayIn = oldestDayRef and math.max(0, (oldestDayRef + LOCKOUT_DAY) - nowTs) or 0
    return {
        hourly = hourly,
        hourlyLimit = LOCKOUT_HOUR_LIMIT,
        daily = daily,
        dailyLimit = LOCKOUT_DAY_LIMIT,
        nextHourIn = nextHourIn,
        nextDayIn = nextDayIn,
        entries = list,
    }
end

-- The text of the instance limit warning, nil while more than WARN_LEFT entries are left in both windows.
local WARN_LEFT = 1
function Ledger.LockoutWarning(nowTs)
    local lo = Ledger.GetLockoutStatus(nowTs)
    local hourLeft, dayLeft = lo.hourlyLimit - lo.hourly, lo.dailyLimit - lo.daily
    if hourLeft > WARN_LEFT and dayLeft > WARN_LEFT then return nil end
    local L = ns.L
    -- With both windows short the fuller one decides; the day window takes longer to free up.
    local tightDay = dayLeft <= hourLeft
    local left = math.max(0, tightDay and dayLeft or hourLeft)
    local text = tightDay and L.lockoutWarnDay:format(lo.daily, lo.dailyLimit)
        or L.lockoutWarnHour:format(lo.hourly, lo.hourlyLimit)
    return text
        .. " "
        .. (left == 0 and L.lockoutWarnNone or L.lockoutWarnOne)
        .. " "
        .. L.lockoutWarnNext:format(ns.Metrics.FormatETA(tightDay and lo.nextDayIn or lo.nextHourIn))
end

function Ledger.ResetInstances()
    if type(ResetInstances) ~= "function" then return false end
    local ok = pcall(ResetInstances)
    if ok and db then db.lastInstanceReset = time() end
    if ok and ns.Setting("announceReset") and type(SendChatMessage) == "function" then
        local channel
        if IsInRaid and IsInRaid() then
            channel = "RAID"
        elseif IsInGroup and IsInGroup() then
            channel = "PARTY"
        end
        if channel then
            local msg = ns.L.lockoutsResetAnnounce
            pcall(SendChatMessage, "[GoldPerHour] " .. msg, channel)
        end
    end
    return ok
end

-- Dungeon / Raid instance run tracking.
local function FinalizeRun(endedTs)
    local run = db and db.activeRun
    if not run then return end
    db.activeRun = nil
    local ended = endedTs or time()
    StampLockoutExit(run.instanceID, run.char, ended)
    local elapsed = math.max(0, ended - (run.started or ended))
    local total = (run.coin or 0) + (run.lootValue or 0)
    ns.Debug(
        "session",
        "instance run ended: id %s, %ds, coin %d, loot value %d, rolls won %d%s",
        run.instanceID,
        elapsed,
        run.coin or 0,
        run.lootValue or 0,
        run.rollsWon or 0,
        (elapsed < 30 and total == 0) and " (too short and empty, not archived)" or ""
    )
    if elapsed < 30 and total == 0 then return end

    local itemList = {}
    for _, it in pairs(run.items or {}) do
        itemList[#itemList + 1] = it
    end
    table.sort(itemList, function(a, b)
        if a.value ~= b.value then return a.value > b.value end
        return (a.id or 0) < (b.id or 0)
    end)
    -- Archived runs keep only their most valuable items; coin, loot value and vendor value stay complete.
    local trimmed = #itemList - RUN_ITEM_LIMIT
    if trimmed > 0 then
        for i = #itemList, RUN_ITEM_LIMIT + 1, -1 do
            itemList[i] = nil
        end
    end

    local finished = {
        started = run.started,
        ended = ended,
        elapsed = elapsed,
        instance = run.instance,
        instanceID = run.instanceID,
        difficulty = run.difficulty,
        char = run.char,
        coin = run.coin or 0,
        dungeonCoin = run.dungeonCoin or 0,
        lootValue = run.lootValue or 0,
        vendorValue = run.vendorValue or 0,
        total = total,
        rollsWon = run.rollsWon or 0,
        items = itemList,
        itemsTrimmed = trimmed > 0 and trimmed or nil,
    }
    PushRing(db.runs, finished, MAX_RUNS)
    -- An explicit end time means that the run ended earlier (logout inside, other character): nothing to announce now.
    if not endedTs then ns.Summary.PrintRun(finished, db.runs) end
end

function Ledger.CheckInstance()
    if not db or not ns.Setting("trackAlways") or not GetInstanceInfo then return end
    local name, instanceType, _, difficultyName, _, _, _, instanceID = GetInstanceInfo()
    if ns.IsSecret(name) or ns.IsSecret(instanceType) then return end
    local charKey = ns.CharKey()
    if instanceType == "party" or instanceType == "raid" then
        local run = db.activeRun
        if run and run.instanceID == instanceID and run.char == charKey then
            local last = run.lastActivity or run.started or time()
            if (time() - last) <= RUN_RESUME_GAP then
                run.lastActivity = time()
                ns.Debug("session", "instance %s: same run continues (reload or short disconnect)", instanceID)
                return -- still in the same instance on the same character (e.g. after /reload or a short disconnect)
            end
            -- Logged out inside the instance and came back much later: the offline hours are not run time.
            FinalizeRun(last)
        end
        if db.activeRun then
            local endTs = (db.activeRun.char ~= charKey) and (db.activeRun.lastActivity or db.activeRun.started) or nil
            FinalizeRun(endTs)
        end
        local nowTs = time()
        ns.Debug("session", "instance enter: id %s, type %s, difficulty %s", instanceID, instanceType, difficultyName)
        if RecordLockoutEnter(name, instanceID, difficultyName, charKey, nowTs) and ns.Setting("lockoutWarn") then
            local warning = Ledger.LockoutWarning(nowTs)
            if warning then ns.Print(warning) end
        end
        db.activeRun = {
            started = nowTs,
            lastActivity = nowTs,
            instance = name or "?",
            instanceID = instanceID or 0,
            difficulty = difficultyName or "",
            char = charKey,
            coin = 0,
            dungeonCoin = 0,
            lootValue = 0,
            vendorValue = 0,
            rollsWon = 0,
            items = {},
        }
    elseif db.activeRun then
        local endTs = (db.activeRun.char ~= charKey) and (db.activeRun.lastActivity or db.activeRun.started) or nil
        FinalizeRun(endTs)
    end
end

-- Debug text of a claim queue: "amount@age" per entry (age in seconds), "-" when empty.
local function QueueText(queue, now)
    if #queue == 0 then return "-" end
    local parts = {}
    for i, e in ipairs(queue) do
        if i > 6 then
            parts[#parts + 1] = "..."
            break
        end
        parts[#parts + 1] = string.format("%d@%.2f", e.amount or 0, now - (e.at or 0))
    end
    return table.concat(parts, " ")
end

local function NoteExpired(name, e, now, maxAge)
    local age = now - (e.at or 0)
    ns.Debug("ledger", "queue %s: %d expired unmatched after %.3f s (window %.2f s)", name, e.amount or 0, age, maxAge)
    recentlyExpired[#recentlyExpired + 1] = { name = name, amount = e.amount, age = age, at = now, window = maxAge }
    if #recentlyExpired > EXPIRED_KEEP then table.remove(recentlyExpired, 1) end
end

local function PruneQueue(queue, now, maxAge, name)
    local i = 1
    while i <= #queue do
        if (now - (queue[i].at or 0)) > maxAge then
            if name and ns.DebugEnabled() then NoteExpired(name, queue[i], now, maxAge) end
            table.remove(queue, i)
        else
            i = i + 1
        end
    end
end

-- Remember a positive money change that was booked under a window (vendor, mailbox, trade, fallback) so a late
-- "Your share of the loot" chat line of the same amount can take it back and book the coin as loot instead.
-- inSession: the booking also reached the running session's cash (RecordCashflow's return value).
-- A record of the books a cashflow booking reached, so UnbookCashflow can take it back. nil when it reached none.
local function NewClaim(kind, dir, amount, now, inSession)
    local daily = ns.Setting("trackAlways") and true or false
    if amount <= 0 or not (daily or inSession) then return nil end
    return {
        amount = amount,
        at = now,
        day = Ledger.DayKey(),
        dir = dir,
        kind = kind,
        daily = daily,
        session = inSession and true or false,
    }
end

local function QueueLateClaim(kind, delta, now, inSession)
    if delta <= 0 then return nil end
    local claim = NewClaim(kind, "in", delta, now, inSession)
    if not claim then return nil end
    PruneQueue(otherIncomeQueue, now, CLAIM_WINDOW, "otherIncome")
    otherIncomeQueue[#otherIncomeQueue + 1] = claim
    return claim
end

-- Matches a late chat line against the unclassified gains booked a moment ago, like ConsumeRecentLootMoney: an exact
-- entry, a part of a larger one (one money change carried several split lines) or a run of entries the line adds up
-- to. The matched part is taken back from the books. Returns true when the line is covered.
local function ClaimOtherIncome(copper, now)
    PruneQueue(otherIncomeQueue, now, CLAIM_WINDOW, "otherIncome")
    for i = 1, #otherIncomeQueue do
        local e = otherIncomeQueue[i]
        if e.amount == copper then
            table.remove(otherIncomeQueue, i)
            UnbookCashflow(e, copper)
            return true
        end
    end
    -- Parts and runs only for unclassified gains: a vendor sale or a mail is one booking, and taking a part of it
    -- for an unrelated split line (whose money is still to come) would count that line twice.
    for i = 1, #otherIncomeQueue do
        local e = otherIncomeQueue[i]
        if e.kind == "other" and e.amount > copper then
            UnbookCashflow(e, copper)
            e.amount = e.amount - copper
            return true
        end
    end
    local sum, run = 0, {}
    for i = 1, #otherIncomeQueue do
        local e = otherIncomeQueue[i]
        if e.kind == "other" then
            sum = sum + e.amount
            run[#run + 1] = i
            if sum == copper and #run >= 2 then
                for j = #run, 1, -1 do
                    local taken = table.remove(otherIncomeQueue, run[j])
                    UnbookCashflow(taken, taken.amount)
                end
                return true
            end
        end
    end
    return false
end

local function ConsumeClaimedChatMoney(delta, now)
    PruneQueue(claimedChatMoneys, now, CLAIM_WINDOW, "claimedChat")
    for i = 1, #claimedChatMoneys do
        if claimedChatMoneys[i].amount == delta then
            table.remove(claimedChatMoneys, i)
            return true
        end
    end
    -- Handle batched PLAYER_MONEY summing multiple rapid CHAT_MSG_MONEY splits.
    if #claimedChatMoneys >= 2 then
        local sum = 0
        for i = 1, #claimedChatMoneys do
            sum = sum + claimedChatMoneys[i].amount
            if sum == delta then
                for _ = 1, i do
                    table.remove(claimedChatMoneys, 1)
                end
                return true
            end
        end
    end
    return false
end

-- Matches a chat line against the loot coin PLAYER_MONEY already booked a moment ago. Returns true when the line
-- is covered (nothing may be booked for it).
local function ConsumeRecentLootMoney(copper, now)
    PruneQueue(recentLootMoney, now, CLAIM_WINDOW, "recentLoot")
    for i = 1, #recentLootMoney do
        if recentLootMoney[i].amount == copper then
            table.remove(recentLootMoney, i)
            return true
        end
    end
    for i = 1, #recentLootMoney do
        local e = recentLootMoney[i]
        if e.amount > copper then
            e.amount = e.amount - copper
            return true
        end
    end
    local sum = 0
    for i = 1, #recentLootMoney do
        sum = sum + recentLootMoney[i].amount
        if sum == copper and i >= 2 then
            for _ = 1, i do
                table.remove(recentLootMoney, 1)
            end
            return true
        end
    end
    return false
end

local function MailAmount(m)
    if (m.money or 0) > 0 then return m.money end
    if m.invoiceType == "seller" then return math.max(0, (m.bid or 0) + (m.deposit or 0) - (m.consignment or 0)) end
    return 0
end

-- Matches a PLAYER_MONEY gain against the mails captured when their money was taken. Returns a list of
-- { mail, amount } (one mail, or a contiguous run of mails when the game batched several payouts into a single
-- money event), or nil when nothing matches; guessing the first mail would book an unrelated gain as its sale.
local function PopPendingMail(delta, now)
    PruneQueue(pendingMails, now, MAIL_GRACE)
    local n = #pendingMails
    if n == 0 then return nil end
    for i = 1, n do
        local m = pendingMails[i]
        if MailAmount(m) == delta then
            table.remove(pendingMails, i)
            return { { m = m, amount = delta } }
        end
    end
    local sum = 0
    for i = 1, n do
        sum = sum + MailAmount(pendingMails[i])
        if sum == delta and i >= 2 then
            local out = {}
            for _ = 1, i do
                local m = table.remove(pendingMails, 1)
                out[#out + 1] = { m = m, amount = MailAmount(m) }
            end
            return out
        end
    end
    return nil
end

-- Books one collected mail (auction payout, alt transfer or plain mail) for `amount` copper.
local function ProcessMailMoney(m, amount)
    if m.invoiceType == "seller" then
        local cut = m.consignment or 0
        local dep = m.deposit or 0
        local gross = (m.bid or 0) > 0 and m.bid
            or ((m.buyout or 0) > 0 and m.buyout)
            or math.max(0, amount - dep + cut)
        local saleNet = math.max(0, gross - cut)
        -- The day's auction counters follow the day's cashflow: without trackAlways neither is written.
        if ns.Setting("trackAlways") then
            local d = Ledger.EnsureDay()
            d.ah.sales = (d.ah.sales or 0) + 1
            d.ah.gross = (d.ah.gross or 0) + gross
            d.ah.cut = (d.ah.cut or 0) + cut
            d.ah.deposit = (d.ah.deposit or 0) + dep
            d.ah.net = (d.ah.net or 0) + saleNet
        end
        local itemID = m.itemID or ResolveItemID(m.itemName, m.itemLink)
        Ledger.RecordCashflow("in", "ah", amount, {
            item = m.itemName,
            itemID = itemID,
            count = m.count or 1,
            counterparty = m.playerName,
            gross = gross,
            cut = cut,
            deposit = dep,
        })
    elseif ns.Wealth and ns.Wealth.OnMailReceived(m.sender, amount) then
        return -- internal alt-to-alt transfer (or returned alt mail): neutral for account cashflow
    else
        Ledger.RecordCashflow("in", "mail", amount, { counterparty = m.sender, note = m.subject })
    end
end

-- CHAT_MSG_MONEY also carries the loot lines of other group members ("Name loots 5 Silver."). Only the player's own
-- lines (YOU_LOOT_MONEY, LOOT_MONEY_SPLIT and their guild-bank variants) are income; a line that fits the other-player
-- format (LOOT_MONEY) and none of the own formats is ignored. Unknown formats stay accepted.
local OWN_MONEY_KEYS = { "YOU_LOOT_MONEY", "YOU_LOOT_MONEY_GUILD", "LOOT_MONEY_SPLIT", "LOOT_MONEY_SPLIT_GUILD" }
local ownMoneyPats, otherMoneyPat

local function IsOtherPlayersMoneyLine(text)
    if ownMoneyPats == nil then
        ownMoneyPats = {}
        for _, key in ipairs(OWN_MONEY_KEYS) do
            local pat = ns.FormatToPattern(_G[key])
            if pat then ownMoneyPats[#ownMoneyPats + 1] = pat end
        end
        otherMoneyPat = ns.FormatToPattern(_G.LOOT_MONEY) or false
    end
    if not otherMoneyPat then return false end
    for _, pat in ipairs(ownMoneyPats) do
        if text:find(pat) then return false end
    end
    return text:find(otherMoneyPat) ~= nil
end
Ledger.IsOtherPlayersMoneyLine = IsOtherPlayersMoneyLine

-- Debug log only: a chat line is about to be booked as coin. Says so, and marks it as a suspected double booking when the
-- same amount was booked from a money change moments ago (its queue entry had expired, or was never made).
local function NoteBookedFromChat(copper, cat, now)
    local why
    for i = #recentlyExpired, 1, -1 do
        local e = recentlyExpired[i]
        if e.amount == copper and (now - e.at) <= SUSPECT_WINDOW then
            why = string.format(
                "entry %d of queue %s expired %.3f s old (window %.2f s) %.3f s before this line",
                e.amount,
                e.name,
                e.age,
                e.window,
                now - e.at
            )
            break
        end
    end
    if
        not why
        and lastMoneyEvent
        and lastMoneyEvent.delta == copper
        and (now - lastMoneyEvent.at) <= SUSPECT_WINDOW
    then
        why = string.format(
            "a money change of exactly this amount came %.3f s ago and is in no queue",
            now - lastMoneyEvent.at
        )
    end
    if why then
        ns.DebugMark("suspect", "chat money line %d booked as [%s] again: %s", copper, cat, why)
    else
        ns.Debug("ledger", "chat money line %d: booked as [%s] from the line", copper, cat)
    end
end

-- Handle CHAT_MSG_MONEY (covers both solo loot coins and shared party/dungeon/raid gold).
function Ledger.OnChatMsgMoney(text, lootState, onSessionMoney)
    if not db then return end
    local copper = Ledger.ParseMoneyText(text)
    if copper <= 0 then return end
    if IsOtherPlayersMoneyLine(text) then
        ns.Debug("ledger", "money line of another player ignored")
        return
    end

    local now = GetTime()
    local inLootWindow = lootState.open or now <= (lootState.moneyUntil or 0)
    local worldCat = ns.WorldCategory and ns.WorldCategory() or "loot"
    local cat = (inLootWindow and lootState.category) or worldCat
    if ns.DebugEnabled() then
        ns.Debug(
            "ledger",
            "chat money line %d: %s; loot window %s, grace %s; queues recentLoot=[%s] claimedChat=[%s] otherIncome=[%s]",
            copper,
            lastMoneyEvent
                    and string.format(
                        "%.3f s after the last money change (%+d)",
                        now - lastMoneyEvent.at,
                        lastMoneyEvent.delta
                    )
                or "no money change seen yet",
            lootState.open and "open" or "closed",
            now <= (lootState.moneyUntil or 0) and string.format("%.2f s left", lootState.moneyUntil - now) or "over",
            QueueText(recentLootMoney, now),
            QueueText(claimedChatMoneys, now),
            QueueText(otherIncomeQueue, now)
        )
    end

    -- Deduplicate if PLAYER_MONEY already fired a split-second earlier for this coin. One PLAYER_MONEY can carry the
    -- sum of several chat lines (and several PLAYER_MONEY events can precede their lines), so the booked amounts
    -- are a short queue: a line takes an exact entry, a part of a larger one, or a run of entries it adds up to.
    if ConsumeRecentLootMoney(copper, now) then
        ns.Debug("ledger", "chat money line %d: covered by the loot coin its money change booked", copper)
        return
    end

    -- PLAYER_MONEY can arrive before the chat line (shared gold in a group): it was then booked as "other"
    -- income. Take that back so the coin is counted exactly once, as loot.
    -- A covered line was already paid out by its money change: no later PLAYER_MONEY may be swallowed for it.
    if not ClaimOtherIncome(copper, now) then
        PruneQueue(claimedChatMoneys, now, CLAIM_WINDOW, "claimedChat")
        claimedChatMoneys[#claimedChatMoneys + 1] = { amount = copper, at = now, cat = cat }
    end
    local zone = ns.Where()
    local charKey = ns.CharKey()
    if ns.DebugEnabled() then NoteBookedFromChat(copper, cat, now) end
    ns.DebugTally("lootCoinByChat", copper)
    Ledger.RecordLootMoney(cat, copper, zone, charKey)
    if inLootWindow and ns.LootTracker and ns.LootTracker.OnFallbackLootMoney then
        ns.LootTracker.OnFallbackLootMoney(
            cat,
            copper,
            lootState.windowSources,
            lootState.isFromItem,
            zone,
            lootState.moneySlots
        )
    end
    if onSessionMoney then onSessionMoney(cat, copper) end
end

-- Handle LOOT_ITEM_ROLL_WON (items won via Need/Greed in groups/dungeons/raids without opening a loot window).
function Ledger.OnLootRollWon(link, qty, onSessionItem, notARoll, category)
    if not db or not link or ns.IsSecret(link) then return end
    qty = (not ns.IsSecret(qty) and type(qty) == "number" and qty > 0) and qty or 1
    local item = Item:CreateFromItemLink(link)
    if item:IsItemEmpty() then return end
    local zone = ns.Where()
    local charKey = ns.CharKey()
    local cat = category or (ns.WorldCategory and ns.WorldCategory()) or "dungeon"
    local done = false
    local function book()
        if done then return end
        done = true
        local id = item:GetItemID() or ns.ItemIDFromLink(link)
        local name = link:match("%[(.-)%]")
        local unit, vendorUnit, quality, source = ns.ItemValue(link)
        unit, vendorUnit = unit or 0, vendorUnit or 0
        if quality == nil and id and C_Item and C_Item.GetItemQualityByID then
            -- The 5 s fallback may run before the item is cached: the quality is known from its id alone.
            local okQ, q = pcall(C_Item.GetItemQualityByID, id)
            if okQ and type(q) == "number" then quality = q end
        end
        local value = unit * qty
        local vendorValue = vendorUnit * qty
        ns.Debug(
            "roll",
            "book item %s x%d [%s] %s: value %d, source %s",
            id,
            qty,
            cat,
            notARoll and "from the chat line" or "won roll",
            value,
            source
        )
        if db.activeRun and not notARoll then db.activeRun.rollsWon = (db.activeRun.rollsWon or 0) + 1 end
        Ledger.RecordLootItem(cat, id, link, name, quality, qty, value, vendorValue, source, zone, charKey)
        if onSessionItem then onSessionItem(cat, id, link, quality, qty, value, vendorValue, source, zone) end
    end
    item:ContinueOnItemLoad(book)
    -- An item the client never loads must not vanish from the books: after 5 s it is booked from its link alone.
    C_Timer.After(5, book)
end

-- The player's own "You receive loot: [item]x3." lines (CHAT_MSG_LOOT). Other players' lines, rolls, crafted and
-- pushed items (quest rewards, vendor purchases, mail) are not loot and never match. Returns link, quantity.
local OWN_LOOT_KEYS = {
    "LOOT_ITEM_SELF_MULTIPLE",
    "LOOT_ITEM_BONUS_ROLL_SELF_MULTIPLE",
    "LOOT_ITEM_SELF",
    "LOOT_ITEM_BONUS_ROLL_SELF",
}
local ownLootPats
local function BuildOwnLootPats()
    ownLootPats = {}
    for _, key in ipairs(OWN_LOOT_KEYS) do
        local fmt = _G[key]
        local pat = ns.FormatToPattern(fmt)
        if pat then
            -- Captures come in order of appearance; the link is the first %s, the quantity the first %d.
            local linkCap, qtyCap, n = nil, nil, 0
            for kind in fmt:gmatch("%%%d*%$?([sd])") do
                n = n + 1
                if kind == "s" and not linkCap then linkCap = n end
                if kind == "d" and not qtyCap then qtyCap = n end
            end
            -- Text before the first placeholder: a cheap literal test that spares the pattern match (and its capture
            -- table) for the many chat lines that are not the player's own loot.
            local prefix = fmt:match("^([^%%]*)") or ""
            if linkCap then
                ownLootPats[#ownLootPats + 1] = { pat = pat, link = linkCap, qty = qtyCap, prefix = prefix }
            end
        end
    end
end

function Ledger.ParseOwnLoot(text)
    if type(text) ~= "string" or ns.IsSecret(text) then return nil end
    if not text:find("item:", 1, true) then return nil end
    if ownLootPats == nil then BuildOwnLootPats() end
    for _, p in ipairs(ownLootPats) do
        if p.prefix == "" or text:find(p.prefix, 1, true) == 1 then
            local c1, c2, c3 = text:match(p.pat)
            local link = (p.link == 1 and c1) or (p.link == 2 and c2) or (p.link == 3 and c3) or nil
            if link and ns.ItemIDFromLink(link) then
                local raw = (p.qty == 1 and c1) or (p.qty == 2 and c2) or (p.qty == 3 and c3) or nil
                local qty = tonumber(raw) or 1
                if qty < 1 then qty = 1 end
                return link, qty
            end
        end
    end
    return nil
end

local soldSubjectPat
-- Returns the item name when `subject` is an "auction successful" mail subject, else nil.
local function SoldSubjectItem(subject)
    if type(subject) ~= "string" or ns.IsSecret(subject) then return nil end
    if soldSubjectPat == nil then soldSubjectPat = ns.FormatToPattern(_G.AUCTION_SOLD_MAIL_SUBJECT) or false end
    if not soldSubjectPat then return nil end
    return subject:match(soldSubjectPat)
end

-- Capture mailbox invoice data before TakeInboxMoney / AutoLootMailItem removes the mail.
local function CaptureInboxMail(index)
    if not index or not GetInboxHeaderInfo then return end
    local ok, _, _, sender, subject, money = pcall(GetInboxHeaderInfo, index)
    if not ok then return end
    local info = {
        at = GetTime(),
        sender = (not ns.IsSecret(sender)) and sender or nil,
        subject = (not ns.IsSecret(subject)) and subject or nil,
        money = (type(money) == "number") and money or 0,
    }
    if GetInboxInvoiceInfo then
        local okInv, invoiceType, itemName, playerName, bid, buyout, deposit, consignment, _, _, _, count =
            pcall(GetInboxInvoiceInfo, index)
        local soldItem = SoldSubjectItem(info.subject)
        if okInv and not invoiceType and soldItem and type(_G.GetInboxText) == "function" then
            -- Reading the body is what makes the client fetch the invoice of an unopened sale mail.
            pcall(_G.GetInboxText, index)
            okInv, invoiceType, itemName, playerName, bid, buyout, deposit, consignment, _, _, _, count =
                pcall(GetInboxInvoiceInfo, index)
        end
        if okInv and not invoiceType and soldItem and info.money > 0 then
            -- Still no invoice: the header payout is bid + deposit - consignment, which is enough to book the sale.
            invoiceType, itemName, bid, buyout, deposit, consignment, count = "seller", soldItem, info.money, 0, 0, 0, 1
        end
        if okInv and invoiceType then
            info.invoiceType = invoiceType
            info.itemName = (not ns.IsSecret(itemName)) and itemName or nil
            info.playerName = (not ns.IsSecret(playerName)) and playerName or nil
            info.bid = tonumber(bid) or 0
            info.buyout = tonumber(buyout) or 0
            info.deposit = tonumber(deposit) or 0
            info.consignment = tonumber(consignment) or 0
            info.count = (type(count) == "number" and count > 0) and count or 1
        end
    end
    if GetInboxItemLink then
        local okLink, link = pcall(GetInboxItemLink, index, 1)
        if okLink and link and not ns.IsSecret(link) then
            info.itemLink = link
            info.itemID = tonumber(link:match("item:(%d+)"))
        end
    end
    if info.money > 0 or info.invoiceType == "seller" then
        PruneQueue(pendingMails, info.at, MAIL_GRACE)
        pendingMails[#pendingMails + 1] = info
    end
end

function Ledger.ScanPendingInbox()
    if not db or not GetInboxNumItems or not GetInboxInvoiceInfo then return end
    local ok, numItems = pcall(GetInboxNumItems)
    if not ok or type(numItems) ~= "number" then return end
    local pendingCopper = 0
    for i = 1, numItems do
        local okInv, invoiceType, _, _, bid, _, deposit, consignment = pcall(GetInboxInvoiceInfo, i)
        if okInv and (invoiceType == "seller_temp_invoice" or invoiceType == "seller") then
            local payout = (tonumber(bid) or 0) + (tonumber(deposit) or 0) - (tonumber(consignment) or 0)
            if payout > 0 then pendingCopper = pendingCopper + payout end
        elseif GetInboxHeaderInfo then
            -- Unopened sale mails may not expose their invoice yet; the header still carries the payout.
            local okH, _, _, _, subject, money = pcall(GetInboxHeaderInfo, i)
            if okH and type(money) == "number" and money > 0 and SoldSubjectItem(subject) then
                pendingCopper = pendingCopper + money
            end
        end
    end
    local charKey = ns.CharKey()
    db.ahPending[charKey] = db.ahPending[charKey] or {}
    db.ahPending[charKey].pendingMailCopper = pendingCopper
    db.ahPending[charKey].updated = time()
end

function Ledger.ScanOwnedAuctions()
    if not db or not C_AuctionHouse or not C_AuctionHouse.GetNumOwnedAuctions then return end
    local ok, n = pcall(C_AuctionHouse.GetNumOwnedAuctions)
    if not ok or type(n) ~= "number" then return end
    local listedCopper, listedCount = 0, 0
    for i = 1, n do
        local okA, info = pcall(C_AuctionHouse.GetOwnedAuctionInfo, i)
        if okA and type(info) == "table" then
            if info.itemKey and type(info.itemKey.itemID) == "number" and C_AuctionHouse.GetItemKeyInfo then
                local okKey, keyInfo = pcall(C_AuctionHouse.GetItemKeyInfo, info.itemKey)
                if okKey and type(keyInfo) == "table" and keyInfo.itemName then
                    CacheItemName(keyInfo.itemName, info.itemKey.itemID)
                end
            end
            if info.status ~= 1 then -- status 1 = Sold
                listedCount = listedCount + 1
                local qty = (type(info.quantity) == "number" and info.quantity > 0) and info.quantity or 1
                local price = tonumber(info.buyoutAmount) or tonumber(info.bidAmount) or 0
                -- Commodities are listed per unit; non-commodity listings carry the price of the whole stack.
                local perUnit = true
                if info.itemKey and C_AuctionHouse.GetItemKeyInfo then
                    local okK, ki = pcall(C_AuctionHouse.GetItemKeyInfo, info.itemKey)
                    if okK and type(ki) == "table" and ki.isCommodity == false then perUnit = false end
                end
                listedCopper = listedCopper + (perUnit and price * qty or price)
            end
        end
    end
    local charKey = ns.CharKey()
    db.ahPending[charKey] = db.ahPending[charKey] or {}
    db.ahPending[charKey].listedCount = listedCount
    db.ahPending[charKey].listedCopper = listedCopper
    db.ahPending[charKey].updated = time()
end

function Ledger.OnQuestTurnedIn(questID, _, moneyReward)
    if not db or ns.IsSecret(moneyReward) or type(moneyReward) ~= "number" or moneyReward <= 0 then return end
    if ns.IsSecret(questID) then questID = nil end
    local now = GetTime()
    -- PLAYER_MONEY can come first: its gain was then booked as "other". Take that back instead of booking twice.
    local early
    for i = #otherIncomeQueue, 1, -1 do
        local e = otherIncomeQueue[i]
        if e.kind == "other" and e.dir == "in" and e.amount == moneyReward and (now - (e.at or 0)) <= QUEST_WINDOW then
            early = table.remove(otherIncomeQueue, i)
            break
        end
    end
    if early then
        ns.Debug("ledger", "quest reward %d arrived before the turn-in: other income taken back", moneyReward)
        UnbookCashflow(early, moneyReward)
        pendingQuest = nil
    else
        pendingQuest = { amount = moneyReward, at = now, questID = questID }
    end
    Ledger.RecordCashflow("in", "quest", moneyReward, { note = questID and ("quest:" .. tostring(questID)) or nil })
end

local function MarkAHPost()
    ahSeq = ahSeq + 1
    ahPostSeq = ahSeq
    ahPostUntil = GetTime() + DEPOSIT_WINDOW
end

local function MarkAHBuy()
    ahSeq = ahSeq + 1
    ahBuySeq = ahSeq
    ahBuyUntil = GetTime() + DEPOSIT_WINDOW
end

function Ledger.OnAuctionCreated() MarkAHPost() end

-- PlayerInteractionType value -> cause label of fees booked as "other" (false = not a fee service). Matched by
-- explicit enum names: a substring match also caught services that cost no gold (and missed the pet untrainer).
local OTHER_CAUSE_BY_TYPE = {}
local OTHER_CAUSE_ENUMS = {
    BarbersChoice = "barber",
    StableMaster = "stable",
    TalentMaster = "respec",
    SpecializationMaster = "respec",
    PetUntrainer = "respec",
}
local OTHER_CAUSES = { "guildBank", "barber", "stable", "respec" }
local respecPending = nil -- { cost, at }: CONFIRM_TALENT_WIPE has no interaction window, the fee follows the popup

-- CONFIRM_TALENT_WIPE(cost, respecType): the respec fee leaves the wallet right after the confirm click.
function Ledger.OnRespecConfirm(cost) respecPending = { cost = tonumber(cost) or 0, at = GetTime() } end

-- Window and loading screens close every service window without a HIDE event: forget all open contexts.
function Ledger.ClearContexts()
    for k in pairs(ui) do
        ui[k] = false
    end
    pendingMails, pendingSendMail = {}, nil
    respecPending = nil
    bankPending = nil
end

function Ledger.SetContext(key, active)
    ui[key] = active and true or false
    if key == "mail" and not active then
        pendingMails = {}
        pendingSendMail = nil
    end
end

function Ledger.OnPlayerInteraction(itype, shown)
    if itype == nil or not Enum or not Enum.PlayerInteractionType then return end
    local PIT = Enum.PlayerInteractionType
    if itype == PIT.AccountBanker then
        Ledger.SetContext("accountBank", shown)
    elseif itype == PIT.Banker or itype == PIT.CharacterBanker then
        -- The bank frame also shows the Warband money tab here: remember its balance to recognize transfers.
        Ledger.SetContext("bank", shown)
        bankPending = nil
        bankBase = shown and ns.Wealth and ns.Wealth.FetchAccountBank() or nil
    elseif itype == PIT.GuildBanker then
        Ledger.SetContext("guildBank", shown)
    elseif itype == PIT.Merchant or itype == PIT.Vendor then
        Ledger.SetContext("merchant", shown)
    elseif itype == PIT.Auctioneer then
        Ledger.SetContext("ah", shown)
    elseif itype == PIT.MailInfo then
        Ledger.SetContext("mail", shown)
    elseif itype == PIT.TaxiNode then
        Ledger.SetContext("taxi", shown)
    elseif itype == PIT.Trainer then
        Ledger.SetContext("trainer", shown)
    elseif itype == PIT.TradePartner then
        Ledger.SetContext("trade", shown)
    else
        -- A barber, respec or stable fee is labelled instead of vanishing into a bare "other".
        local cause = OTHER_CAUSE_BY_TYPE[itype]
        if cause == nil then
            cause = false
            for name, value in pairs(PIT) do
                if value == itype and OTHER_CAUSE_ENUMS[name] then
                    cause = OTHER_CAUSE_ENUMS[name]
                    break
                end
            end
            OTHER_CAUSE_BY_TYPE[itype] = cause
        end
        if cause then Ledger.SetContext(cause, shown) end
    end
end

-- ACCOUNT_MONEY (via Wealth.OnAccountMoney) with the new Warband balance. When it follows the PLAYER_MONEY of a
-- transfer at a bank frame, that change was booked as "other" a moment ago: take it back.
function Ledger.OnAccountMoney(bank)
    if not db or type(bank) ~= "number" or ns.IsSecret(bank) then return end
    local p = bankPending
    if not p then return end
    local amount = math.abs(p.delta)
    if (GetTime() - p.at) > BANK_WINDOW or p.claim.done or p.claim.amount ~= amount then
        bankPending = nil
        return
    end
    if bank - p.base ~= -p.delta then return end
    bankPending = nil
    bankBase = bank
    for i = #otherIncomeQueue, 1, -1 do
        if otherIncomeQueue[i] == p.claim then
            table.remove(otherIncomeQueue, i)
            break
        end
    end
    ns.Debug("ledger", "money %+d was a Warband bank transfer: booking taken back", p.delta)
    UnbookCashflow(p.claim, amount)
end

-- Master PLAYER_MONEY classifier. Returns true if the delta was already handled as loot coin.
function Ledger.OnPlayerMoney(delta, lootState, onSessionMoney)
    if not db or not delta or delta == 0 then return false end
    local now = GetTime()
    if ns.DebugEnabled() then
        lastMoneyEvent = { delta = delta, at = now }
        ns.DebugTally(delta > 0 and "moneyGained" or "moneySpent", math.abs(delta))
        local open = {}
        for key, on in pairs(ui) do
            if on then open[#open + 1] = key end
        end
        table.sort(open)
        ns.Debug(
            "ledger",
            "money change %+d, loot window %s, windows: %s",
            delta,
            lootState.open and "open" or "closed",
            #open > 0 and table.concat(open, ",") or "none"
        )
    end

    -- 1. Already handled by CHAT_MSG_MONEY a moment ago.
    if delta > 0 and ConsumeClaimedChatMoney(delta, now) then
        ns.Debug("ledger", "money %d was already booked from its chat line", delta)
        return true
    end

    -- 2. Loot window coins (when PLAYER_MONEY fires before or without CHAT_MSG_MONEY).
    -- After the window closed (MONEY_GRACE) a gain is only loot coin while nothing else explains it: no mail, vendor,
    -- trade, auction house or bank window, and no quest turn-in of exactly this amount.
    local graceFree = not ui.mail
        and #pendingMails == 0
        and not ui.merchant
        and not ui.trade
        and not ui.ah
        and not ui.guildBank
        and not ui.accountBank
        and not ui.bank
        and not (pendingQuest and (now - pendingQuest.at) <= QUEST_WINDOW and pendingQuest.amount == delta)
    if delta > 0 and lootState.category and (lootState.open or (now <= (lootState.moneyUntil or 0) and graceFree)) then
        PruneQueue(recentLootMoney, now, CLAIM_WINDOW, "recentLoot")
        recentLootMoney[#recentLootMoney + 1] = { amount = delta, at = now }
        ns.DebugTally("lootCoinByChange", delta)
        ns.Debug(
            "ledger",
            "money change %d: booked as [%s] loot coin from the change itself (loot window %s, grace %s); a chat line has %.2f s to cover it",
            delta,
            lootState.category,
            lootState.open and "open" or "closed",
            lootState.open and "-" or string.format("%.2f s left", (lootState.moneyUntil or 0) - now),
            CLAIM_WINDOW
        )
        local zone = ns.Where()
        local charKey = ns.CharKey()
        Ledger.RecordLootMoney(lootState.category, delta, zone, charKey)
        if ns.LootTracker and ns.LootTracker.OnFallbackLootMoney then
            ns.LootTracker.OnFallbackLootMoney(
                lootState.category,
                delta,
                lootState.windowSources,
                lootState.isFromItem,
                zone,
                lootState.moneySlots
            )
        end
        if onSessionMoney then onSessionMoney(lootState.category, delta) end
        return true
    end

    -- 3. Quest turn-in reward already recorded by QUEST_TURNED_IN.
    if delta > 0 and pendingQuest and (now - pendingQuest.at) <= QUEST_WINDOW and pendingQuest.amount == delta then
        pendingQuest = nil
        ns.Debug("ledger", "money %d is a quest reward, booked by the turn-in", delta)
        return false
    end

    -- 4. Mailbox incoming money (AH sale, alt transfer or regular mail).
    if delta > 0 then
        local mails = PopPendingMail(delta, now)
        if mails then
            for _, entry in ipairs(mails) do
                ProcessMailMoney(entry.m, entry.amount)
            end
            return false
        end
    end

    if delta > 0 and ui.mail then
        if ns.Wealth and ns.Wealth.OnMailReceived(nil, delta) then return false end
        QueueLateClaim("mail", delta, now, Ledger.RecordCashflow("in", "mail", delta))
        return false
    end

    -- 5. Mailbox outgoing money (alt transfer vs external mail + postage, C.O.D., or delayed confirm).
    if delta < 0 and pendingSendMail and (now - pendingSendMail.at) <= MAIL_GRACE then
        local sm = pendingSendMail
        pendingSendMail = nil
        local spent = -delta
        local sent = math.min(spent, sm.money or 0)
        local postage = math.max(0, spent - sent)
        if postage > 0 then Ledger.RecordCashflow("out", "mail", postage, { note = "postage" }) end
        if sent > 0 then
            local internal = ns.Wealth and ns.Wealth.OnMailSent(sm.recipient, sent)
            if not internal then Ledger.RecordCashflow("out", "mail", sent, { counterparty = sm.recipient }) end
        end
        return false
    end

    if delta < 0 and ui.mail then
        Ledger.RecordCashflow("out", "mail", -delta)
        return false
    end

    -- 6. Auction House spending (deposits vs purchases).
    if delta < 0 and ui.ah then
        -- Whichever AH action happened last claims the spend: a purchase right after a post is a purchase.
        local postActive = now <= ahPostUntil
        local buyActive = now <= ahBuyUntil
        if postActive and not (buyActive and ahBuySeq > ahPostSeq) then
            ahPostUntil = 0
            Ledger.RecordCashflow("out", "ahDeposit", -delta)
        else
            if buyActive then ahBuyUntil = 0 end
            if ns.Setting("trackAlways") then
                local d = Ledger.EnsureDay()
                d.ah.buys = (d.ah.buys or 0) + 1
                d.ah.buyTotal = (d.ah.buyTotal or 0) + -delta
            end
            Ledger.RecordCashflow("out", "ahBuy", -delta)
        end
        return false
    end

    -- 7. Merchant & Repair.
    if ui.merchant then
        local singleRepair = (InRepairMode and InRepairMode()) and true or false
        if delta < 0 and (now <= repairUntil or singleRepair) then
            repairUntil = 0
            Ledger.RecordCashflow("out", "repair", -delta)
        elseif delta > 0 then
            QueueLateClaim("vendor", delta, now, Ledger.RecordCashflow("in", "vendor", delta))
        else
            Ledger.RecordCashflow("out", "vendor", -delta)
        end
        return false
    end

    -- 8. Account bank transfers are internal (neutral for account cashflow).
    if ui.accountBank then return false end
    -- A bank frame shows the Warband money tab too: a change the Warband balance mirrors is a transfer. Anything
    -- else (a bank slot purchase) falls through and is booked; a late ACCOUNT_MONEY may still take it back.
    local bankNow
    if ui.bank then
        bankNow = ns.Wealth and ns.Wealth.FetchAccountBank() or nil
        if bankNow and bankBase and bankNow - bankBase == -delta then
            bankBase = bankNow
            bankPending = nil
            ns.Debug("ledger", "money %+d is a Warband bank transfer", delta)
            return false
        end
        if bankNow then bankBase = bankNow end
    end

    -- 9. Taxi, Trainer, Trade.
    if delta < 0 and ui.taxi then
        Ledger.RecordCashflow("out", "taxi", -delta)
        return false
    end
    if delta < 0 and ui.trainer then
        Ledger.RecordCashflow("out", "trainer", -delta)
        return false
    end
    if ui.trade then
        QueueLateClaim(
            "trade",
            delta,
            now,
            Ledger.RecordCashflow(delta > 0 and "in" or "out", "trade", math.abs(delta))
        )
        return false
    end

    -- 10. Fallback: never lose track of any money change. A fee service window that is open names the cause.
    local cause
    for _, key in ipairs(OTHER_CAUSES) do
        if ui[key] then
            cause = key
            break
        end
    end
    if not cause and delta < 0 and respecPending then
        if now - respecPending.at <= 120 and (respecPending.cost <= 0 or respecPending.cost == -delta) then
            cause = "respec"
            respecPending = nil
        end
    end
    local inSession =
        Ledger.RecordCashflow(delta > 0 and "in" or "out", "other", math.abs(delta), cause and { note = cause } or nil)
    local claim
    if not cause then
        -- A group coin split can fire PLAYER_MONEY before its chat line; OnChatMsgMoney may still claim it.
        claim = QueueLateClaim("other", delta, now, inSession)
    end
    if ui.bank and bankBase then
        claim = claim or NewClaim("other", delta > 0 and "in" or "out", math.abs(delta), now, inSession)
        if claim then bankPending = { claim = claim, delta = delta, base = bankBase, at = now } end
    end
    return false
end

---------------------------------------------------------------------------
-- Reports (pure functions over saved data, used by the dashboard)
---------------------------------------------------------------------------
local DAY_SECONDS = 86400

local function StartOfDay(ts, plusDays)
    local t = date("*t", ts)
    return time({ year = t.year, month = t.month, day = t.day + (plusDays or 0), hour = 0, min = 0, sec = 0 })
end

-- Local noon of a "YYYY-MM-DD" day key (nil for anything else).
local function DayKeyNoon(key)
    local y, m, d = tostring(key):match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
    if not y then return nil end
    return time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12, min = 0, sec = 0 })
end

-- Saved days that overlap [fromTs, toTs]: the daily buckets are the only complete record (loot coin is not in
-- db.ledger), so reports work on day boundaries. The effective window runs from the start of the first day to the
-- end of the last day (or now, for today). Only days that exist are visited, so an "all time" window (fromTs = 0) is
-- clamped to the first saved day instead of walking calendar days from 1970. Returns the day keys (ascending) and
-- the effective bounds.
local lastReconcileKey
local function ReportDays(fromTs, toTs)
    local now = time()
    toTs = math.min(toTs or now, now)
    fromTs = fromTs or (toTs - 30 * DAY_SECONDS)
    if fromTs > toTs then fromTs = toTs end
    local all = {}
    for key in pairs(db and db.daily or {}) do
        if DayKeyNoon(key) then all[#all + 1] = key end
    end
    table.sort(all)
    local last = math.min(StartOfDay(toTs, 1), now)
    if #all == 0 then return {}, StartOfDay(toTs), last end
    local earliestNoon = DayKeyNoon(all[1])
    local first, fromKey
    if fromTs <= earliestNoon then
        first, fromKey = StartOfDay(earliestNoon), all[1]
    else
        first, fromKey = StartOfDay(fromTs), Ledger.DayKey(fromTs)
    end
    local toKey = Ledger.DayKey(toTs)
    local keys = {}
    for _, key in ipairs(all) do
        if key >= fromKey and key <= toKey then keys[#keys + 1] = key end
    end
    return keys, first, last
end

local function AddTo(map, key, amount) map[key] = (map[key] or 0) + amount end

-- Compares what the cashflow bookings explain with what the wallets actually did.
--   income / expense  booked cashflow of the overlapping days (all kinds)
--   walletDelta       account wealth (characters + Warband bank + mail in transit) at the end minus at the start of
--                     the effective window, nil when no wealth history exists
--   unexplained       walletDelta - (income - expense): money the addon did not see (nil without history)
--   partial           true when the wealth history starts after the window: walletDelta and unexplained stay nil
--   bySource          { income = { kind = copper }, expense = { kind = copper } }
--   otherNotes        the "other" bucket split by cause (guildBank, barber, stable, respec, ...) from the
--                     transaction log, which only holds the latest entries (otherNotesPartial)
function Ledger.Reconcile(fromTs, toTs)
    local result = {
        income = 0,
        expense = 0,
        net = 0,
        bySource = { income = {}, expense = {} },
        otherNotes = { income = {}, expense = {} },
        otherNotesPartial = false,
        days = 0,
    }
    if not db then return result end
    local keys, first, last = ReportDays(fromTs, toTs)
    result.from, result.to, result.days = first, last, #keys
    for _, key in ipairs(keys) do
        local d = db.daily and db.daily[key]
        local cf = d and d.cashflow
        if cf then
            for kind, v in pairs(cf.income or {}) do
                AddTo(result.bySource.income, kind, v)
                result.income = result.income + v
            end
            for kind, v in pairs(cf.expense or {}) do
                AddTo(result.bySource.expense, kind, v)
                result.expense = result.expense + v
            end
        end
    end
    result.net = result.income - result.expense

    -- "other" by cause: the log holds only the newest entries, so an older window is incomplete.
    local log = db.ledger or {}
    result.otherNotesPartial = (#log > 0 and log[1].t > first and #log >= MAX_LEDGER) or false
    for _, e in ipairs(log) do
        if e.kind == "other" and e.t >= first and e.t <= last then
            AddTo(
                e.dir == "in" and result.otherNotes.income or result.otherNotes.expense,
                e.note or "unknown",
                e.amount or 0
            )
        end
    end

    -- A window whose first booked day lies a whole day or more before the first wealth snapshot has no known
    -- starting balance (ValueAt would read the first point), so those days would show up as "unexplained":
    -- report it as partial instead. A first snapshot on the first day itself is the normal install case.
    local history = db.wealth and db.wealth.accountHistory
    local a = ns.Wealth and ns.Wealth.ValueAt and ns.Wealth.ValueAt(history, first)
    local b = ns.Wealth and ns.Wealth.ValueAt and ns.Wealth.ValueAt(history, last)
    if a and b then
        if type(history) == "table" and history[1] and history[1][1] >= first + 86400 then
            result.partial = true
        else
            result.walletDelta = b - a
            result.unexplained = result.walletDelta - result.net
        end
    end
    if ns.DebugEnabled() then
        -- The dashboard asks again on every refresh: only a changed answer is worth a line.
        local key = string.format(
            "%s/%s/%s/%s",
            tostring(result.partial),
            tostring(result.income),
            tostring(result.expense),
            tostring(result.unexplained)
        )
        if key ~= lastReconcileKey then
            lastReconcileKey = key
            ns.Debug(
                "ledger",
                "reconcile %d days: income %d, expense %d, partial=%s, unexplained %s",
                result.days,
                result.income,
                result.expense,
                tostring(result.partial),
                tostring(result.unexplained)
            )
        end
    end
    return result
end

-- Net auction house profit per day and per item over the days that overlap [fromTs, toTs].
--   net = sold net (gross - AH cut) - purchases - deposits lost
-- A deposit is lost when it was paid at posting but not refunded with a sale (expired or cancelled listings). Day rows
-- carry the signed difference (paid - returned), the total is clamped at 0; `activeListings` = { count, copper } counts
-- the listings still up, whose deposits are not lost yet.
-- Returns { from, to, days = { { day, sales, gross, cut, salesNet, buys, purchases, depositsPaid, depositsReturned,
-- depositsLost, net } }, total = <same fields summed>, items = { { itemID, name, sales, qty, gross, cut, net } sorted by
-- net }, itemsPartial }. Purchases and deposits carry no item, so per-item values are sales only; the items come from
-- the transaction log, which only holds the latest entries (itemsPartial).
function Ledger.AhNetProfit(fromTs, toTs)
    local out = { days = {}, items = {}, itemsPartial = false }
    local total = {
        sales = 0,
        gross = 0,
        cut = 0,
        salesNet = 0,
        buys = 0,
        purchases = 0,
        depositsPaid = 0,
        depositsReturned = 0,
        depositsLost = 0,
        net = 0,
    }
    out.total = total
    if not db then return out end
    local keys, first, last = ReportDays(fromTs, toTs)
    out.from, out.to = first, last
    for _, key in ipairs(keys) do
        local d = db.daily and db.daily[key]
        if d then
            local ah = d.ah or {}
            local expense = (d.cashflow and d.cashflow.expense) or {}
            local row = {
                day = key,
                sales = ah.sales or 0,
                gross = ah.gross or 0,
                cut = ah.cut or 0,
                salesNet = ah.net or 0,
                buys = ah.buys or 0,
                purchases = expense.ahBuy or 0,
                depositsPaid = expense.ahDeposit or 0,
                depositsReturned = ah.deposit or 0,
            }
            -- Signed: a refund that arrives with a sale on a later day than the posting is credited on that later day
            -- (negative cost), so a deposit that was returned is not counted as lost on the day it was paid.
            row.depositsLost = row.depositsPaid - row.depositsReturned
            row.net = row.salesNet - row.purchases - row.depositsLost
            if row.sales > 0 or row.buys > 0 or row.purchases > 0 or row.depositsPaid > 0 then
                out.days[#out.days + 1] = row
                for field in pairs(total) do
                    total[field] = total[field] + row[field]
                end
            end
        end
    end

    -- Over the whole period a deposit is lost only when more was paid than came back; refunds for listings posted
    -- before the period are not profit of this period.
    if total.depositsLost < 0 then total.depositsLost = 0 end
    total.net = total.salesNet - total.purchases - total.depositsLost
    -- Deposits of listings that are still up are not lost yet: the saved listing snapshot of all characters.
    local listings, listedCopper = 0, 0
    for _, p in pairs(db.ahPending or {}) do
        if type(p) == "table" then
            listings = listings + (tonumber(p.listedCount) or 0)
            listedCopper = listedCopper + (tonumber(p.listedCopper) or 0)
        end
    end
    out.activeListings = { count = listings, copper = listedCopper }

    local byItem = {}
    local log = db.ledger or {}
    out.itemsPartial = (#log > 0 and log[1].t > first and #log >= MAX_LEDGER) or false
    for _, e in ipairs(log) do
        if e.kind == "ah" and e.dir == "in" and e.t >= first and e.t <= last then
            local id = e.itemID
            local name = e.item
            local key = id and ("i" .. id) or (name and ("n" .. name)) or "?"
            local it = byItem[key]
            if not it then
                it = { itemID = id, name = name, sales = 0, qty = 0, gross = 0, cut = 0, net = 0 }
                byItem[key] = it
                out.items[#out.items + 1] = it
            end
            it.sales = it.sales + 1
            it.qty = it.qty + (e.count or 1)
            it.gross = it.gross + (e.gross or 0)
            it.cut = it.cut + (e.cut or 0)
            it.net = it.net + math.max(0, (e.gross or 0) - (e.cut or 0))
        end
    end
    table.sort(out.items, function(x, y)
        if x.net ~= y.net then return x.net > y.net end
        return (x.name or "") < (y.name or "")
    end)
    return out
end

local function InstallHooks()
    if hooksInstalled or type(hooksecurefunc) ~= "function" then return end
    hooksInstalled = true

    -- Resets from the portrait menu, a group leader or another addon also end the lockout of every earlier entry.
    if type(_G.ResetInstances) == "function" then
        hooksecurefunc("ResetInstances", function()
            if db then db.lastInstanceReset = time() end
        end)
    end

    -- Collecting mail is play: a long round of auction payouts must not trip the idle auto-pause halfway.
    if type(_G.TakeInboxMoney) == "function" then
        hooksecurefunc("TakeInboxMoney", function(index)
            CaptureInboxMail(index)
            if ns.MarkActivity then ns.MarkActivity() end
        end)
    end
    if type(_G.AutoLootMailItem) == "function" then
        hooksecurefunc("AutoLootMailItem", function(index)
            CaptureInboxMail(index)
            if ns.MarkActivity then ns.MarkActivity() end
        end)
    end
    if type(_G.SendMail) == "function" then
        hooksecurefunc("SendMail", function(recipient)
            local sendMoney = GetSendMailMoney and GetSendMailMoney() or 0
            local postage = GetSendMailPrice and GetSendMailPrice() or 0
            pendingSendMail = {
                at = GetTime(),
                recipient = (not ns.IsSecret(recipient)) and recipient or nil,
                money = tonumber(sendMoney) or 0,
                postage = tonumber(postage) or 0,
            }
        end)
    end
    if type(_G.RepairAllItems) == "function" then
        hooksecurefunc("RepairAllItems", function(useGuildBank)
            if not useGuildBank then
                if GetRepairAllCost then
                    local cost = GetRepairAllCost()
                    if type(cost) == "number" and cost <= 0 then return end
                end
                repairUntil = GetTime() + REPAIR_WINDOW
            end
        end)
    end
    if type(_G.C_AuctionHouse) == "table" then
        for _, fn in ipairs({ "PostItem", "PostCommodity", "ConfirmPostItem", "ConfirmPostCommodity" }) do
            if type(_G.C_AuctionHouse[fn]) == "function" then hooksecurefunc(_G.C_AuctionHouse, fn, MarkAHPost) end
        end
        for _, fn in ipairs({ "PlaceBid", "ConfirmCommoditiesPurchase" }) do
            if type(_G.C_AuctionHouse[fn]) == "function" then hooksecurefunc(_G.C_AuctionHouse, fn, MarkAHBuy) end
        end
    end
    -- Legacy (pre-10.0 style) globals, still present on some Forever builds.
    for _, fn in ipairs({ "StartAuction", "PostAuction" }) do
        if type(_G[fn]) == "function" then hooksecurefunc(fn, MarkAHPost) end
    end
    if type(_G.PlaceAuctionBid) == "function" then hooksecurefunc("PlaceAuctionBid", MarkAHBuy) end
end

-- "<instance> has been reset." (INSTANCE_RESET_SUCCESS) reaches every group member when the leader resets, so the
-- lockout bookkeeping learns about resets it did not trigger itself (called from the CHAT_MSG_SYSTEM handler).
local resetPat
function Ledger.OnSystemMessage(text)
    if not db or type(text) ~= "string" or ns.IsSecret(text) then return end
    if resetPat == nil then resetPat = ns.FormatToPattern(_G.INSTANCE_RESET_SUCCESS) or false end
    if resetPat and text:find(resetPat) then db.lastInstanceReset = time() end
end

function Ledger.Init(database)
    db = database
    db.daily = db.daily or {}
    db.ledger = db.ledger or {}
    db.runs = db.runs or {}
    db.drops = db.drops or {}
    db.ahPending = db.ahPending or {}
    db.lockouts = db.lockouts or {}
    itemNameToID = {}
    InitPatterns()
    DropDamaged(db.ledger)
    DropDamaged(db.drops)
    TrimRing(db.ledger, MAX_LEDGER)
    TrimRing(db.runs, MAX_RUNS)
    TrimRing(db.drops, MAX_DROPS)
    PruneOldDailyItems()
    PruneLockouts(time())
    InstallHooks()
end

-- Exposed for tests to clear transient windows between reloads if needed.
function Ledger.ResetTransient()
    pendingMails, pendingSendMail, pendingQuest = {}, nil, nil
    claimedChatMoneys, recentLootMoney, otherIncomeQueue = {}, {}, {}
    bankBase, bankPending = nil, nil
    respecPending = nil
    ahPostSeq, ahPostUntil, ahBuySeq, ahBuyUntil, repairUntil = 0, 0, 0, 0, 0
    for k in pairs(ui) do
        ui[k] = false
    end
end
