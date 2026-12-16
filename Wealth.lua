-- Wealth history per character, Warband/Account bank, in-transit alt mail and 3-tier history compaction.
local _, ns = ...

local Wealth = {}
ns.Wealth = Wealth

local DEBOUNCE_SECONDS = 2
local HEARTBEAT_IDLE_SECONDS = 3600
local FULL_AGE = 86400 -- every point of the last day is kept
local FINE_AGE = 7 * 86400 -- 1-7 days: one point per 10 minutes
local HOURLY_AGE = 30 * 86400
local MIN_POINT_GAP = 60 -- unforced points closer together than this replace the previous one
local TRANSIT_MAX_AGE = 30 * 86400
local COMPACT_THRESHOLD = 300
local COMPACT_MIN_INTERVAL = 3600

local db
local debounceTimer
local lastIntervalAt = 0
-- Compaction time per history list (a shared timestamp would let one list starve the others).
local compactedAt = setmetatable({}, { __mode = "k" })

local function NormalizeName(s)
    if not s or s == "" then return "" end
    -- Realm names such as "Pozzo dell'Eternita" carry an apostrophe (ASCII or typographic) the mail UI may drop.
    return (s:lower():gsub("\226\128\153", ""):gsub("[%s%-']", ""))
end

-- Returns charKey ("Name-Realm"), name, realm, classToken. The key string is cached per name/realm because
-- this runs for every ledger entry and loot event.
local keyCache = { name = nil, realm = nil, key = nil, class = nil }
function ns.CharKey()
    local name = UnitName and UnitName("player") or "?"
    if not name or ns.IsSecret(name) or name == "" then name = "?" end
    local realm = GetRealmName and GetRealmName() or ""
    if not realm or ns.IsSecret(realm) then realm = "" end
    if keyCache.name ~= name or keyCache.realm ~= realm then
        keyCache.name, keyCache.realm = name, realm
        keyCache.key = realm ~= "" and (name .. "-" .. realm) or name
        keyCache.class = nil
    end
    if not keyCache.class and UnitClass then
        local token = select(2, UnitClass("player"))
        if token and not ns.IsSecret(token) then keyCache.class = token end
    end
    return keyCache.key, name, realm, keyCache.class
end

-- Tiered compaction: <=1d keep all, 1-7d last per 10 minutes, 7-30d last per hour, >30d last per calendar day.
function Wealth.CompactHistory(list, nowTs)
    if type(list) ~= "table" or #list <= 2 then return list end
    nowTs = nowTs or time()
    local out = {}
    local lastBucketKey, lastBucketIndex

    local function push(pt, bucketKey)
        if bucketKey and bucketKey == lastBucketKey and lastBucketIndex then
            out[lastBucketIndex] = pt
        else
            out[#out + 1] = pt
            lastBucketKey = bucketKey
            lastBucketIndex = bucketKey and #out or nil
        end
    end

    for i = 1, #list do
        local pt = list[i]
        if type(pt) == "table" and type(pt[1]) == "number" and type(pt[2]) == "number" then
            local age = nowTs - pt[1]
            if i == 1 or i == #list or age <= FULL_AGE then
                -- Keep first, last, and all points within the last day (dedup identical timestamp).
                if #out > 0 and out[#out][1] == pt[1] then
                    out[#out] = pt
                else
                    push(pt, nil)
                end
            elseif age <= FINE_AGE then
                push(pt, "m:" .. tostring(math.floor(pt[1] / 600)))
            elseif age <= HOURLY_AGE then
                push(pt, "h:" .. tostring(math.floor(pt[1] / 3600)))
            else
                local day = date("%Y-%m-%d", pt[1])
                push(pt, "d:" .. tostring(day))
            end
        end
    end
    return out
end

-- Lossless slimming: runs of equal values keep only their first and last point (linear interpolation between them is
-- identical), and a history that never held any money at all is dropped entirely.
function Wealth.DedupeFlat(list)
    if type(list) ~= "table" or #list < 3 then return list end
    local allZero = true
    for i = 1, #list do
        local pt = list[i]
        if type(pt) == "table" and pt[2] ~= 0 then
            allZero = false
            break
        end
    end
    if allZero then return {} end
    local out = {}
    for i = 1, #list do
        local pt = list[i]
        local prev, nxt = list[i - 1], list[i + 1]
        local keep = true
        if type(pt) == "table" and prev and nxt and type(prev) == "table" and type(nxt) == "table" then
            if prev[2] == pt[2] and nxt[2] == pt[2] then keep = false end
        end
        if keep then out[#out + 1] = pt end
    end
    -- A leading run of zeros before the first real balance carries no information.
    while #out >= 2 and out[1][2] == 0 and out[2][2] == 0 do
        table.remove(out, 1)
    end
    return out
end

-- Points added with `force` (login, forgetting a character) are never collapsed into by later rapid changes.
local forcedPoints = setmetatable({}, { __mode = "k" })

local function AppendPoint(list, ts, money, force)
    local last = list[#list]
    if last then
        if last[1] == ts then
            last[2] = money
            return false
        end
        if not force and last[2] == money and (ts - last[1]) < HEARTBEAT_IDLE_SECONDS then return false end
        -- Rapid changes (vendor runs, loot splits) collapse into one point. The gap is measured against the point
        -- BEFORE the last one: the collapsed point keeps its own timestamp (it must not slide forward, or steady
        -- farming with gaps under MIN_POINT_GAP would never emit a new point). The first point stays the baseline.
        local prev = list[#list - 1]
        if
            not force
            and prev
            and #list > 1
            and not forcedPoints[last]
            and (ts - prev[1]) < MIN_POINT_GAP
            and ts > last[1]
        then
            last[2] = money
            return false
        end
    end
    local pt = { ts, money }
    if force then forcedPoints[pt] = true end
    list[#list + 1] = pt
    return true
end

function Wealth.FetchAccountBank()
    if not (C_Bank and C_Bank.FetchDepositedMoney and Enum and Enum.BankType and Enum.BankType.Account ~= nil) then
        return nil
    end
    local ok, amount = pcall(C_Bank.FetchDepositedMoney, Enum.BankType.Account)
    if ok and type(amount) == "number" and not ns.IsSecret(amount) and amount >= 0 then return amount end
    return nil
end

local function PruneTransit(nowTs)
    if not db or not db.wealth then return end
    local transit = db.wealth.transit
    local i = 1
    while i <= #transit do
        local entry = transit[i]
        if not entry or (nowTs - (entry.sentAt or 0)) > TRANSIT_MAX_AGE then
            table.remove(transit, i)
        else
            i = i + 1
        end
    end
end

function Wealth.Init(database)
    db = database
    db.wealth = db.wealth or {}
    local w = db.wealth
    w.chars = w.chars or {}
    w.accountBank = w.accountBank or { money = 0, updated = 0, history = {} }
    w.accountBank.history = w.accountBank.history or {}
    w.transit = w.transit or {}
    w.accountHistory = w.accountHistory or {}
    w.nextTransitId = w.nextTransitId or 1

    local nowTs = time()
    PruneTransit(nowTs)
    -- One-time slimming of series written by older versions (flat runs, all-zero Warband history).
    if (w.dedupeVersion or 0) < 1 then
        for _, c in pairs(w.chars) do
            if type(c) == "table" and type(c.history) == "table" then c.history = Wealth.DedupeFlat(c.history) end
        end
        w.accountHistory = Wealth.DedupeFlat(w.accountHistory)
        w.accountBank.history = Wealth.DedupeFlat(w.accountBank.history)
        w.dedupeVersion = 1
    end
    for _, c in pairs(w.chars) do
        if type(c) == "table" and type(c.history) == "table" and #c.history > COMPACT_THRESHOLD then
            c.history = Wealth.CompactHistory(c.history, nowTs)
            compactedAt[c.history] = nowTs
        end
    end
    if #w.accountHistory > COMPACT_THRESHOLD then
        w.accountHistory = Wealth.CompactHistory(w.accountHistory, nowTs)
        compactedAt[w.accountHistory] = nowTs
    end
    if #w.accountBank.history > COMPACT_THRESHOLD then
        w.accountBank.history = Wealth.CompactHistory(w.accountBank.history, nowTs)
        compactedAt[w.accountBank.history] = nowTs
    end
end

function Wealth.Total()
    if not db or not db.wealth then return 0, 0, 0, 0 end
    local w = db.wealth
    local charsTotal = 0
    for _, c in pairs(w.chars) do
        if type(c) == "table" and type(c.money) == "number" then charsTotal = charsTotal + c.money end
    end
    local bankMoney = (w.accountBank and type(w.accountBank.money) == "number") and w.accountBank.money or 0
    local transitTotal = 0
    for _, tr in ipairs(w.transit) do
        if type(tr) == "table" and type(tr.amount) == "number" then transitTotal = transitTotal + tr.amount end
    end
    return charsTotal + bankMoney + transitTotal, charsTotal, bankMoney, transitTotal
end

function Wealth.CharMoney(charKey)
    if not db or not db.wealth then return 0 end
    charKey = charKey or ns.CharKey()
    local c = db.wealth.chars[charKey]
    return (c and c.money) or 0
end

-- Value of a history list `{ {t, money}, ... }` at `ts`: the latest point at or before `ts`. A time before the first
-- point reads as the first point (nothing is known earlier, so no change is assumed). Returns nil for an empty list.
function Wealth.ValueAt(list, ts)
    if type(list) ~= "table" or #list == 0 then return nil end
    local value = list[1][2]
    for i = 1, #list do
        local pt = list[i]
        if pt[1] > ts then break end
        value = pt[2]
    end
    return value
end

-- Compute wealth change relative to `seconds` ago using a history list `{ {t, money}, ... }`.
function Wealth.Delta(list, seconds, currentVal)
    if type(list) ~= "table" or #list == 0 then return nil end
    local cutoff = time() - seconds
    local baseline = list[1][2]
    for i = #list, 1, -1 do
        if list[i][1] <= cutoff then
            baseline = list[i][2]
            break
        end
    end
    if currentVal == nil then currentVal = list[#list][2] end
    return currentVal - baseline
end

local function EnsureCharEntry(nowTs)
    local key, name, realm, classToken = ns.CharKey()
    if name == "?" or key == "?" then return nil, nil end
    local entry = db.wealth.chars[key]
    if not entry then
        entry = { name = name, realm = realm, class = classToken, money = 0, updated = nowTs, history = {} }
        db.wealth.chars[key] = entry
    else
        entry.name = name
        if realm ~= "" then entry.realm = realm end
        if classToken then entry.class = classToken end
        entry.history = entry.history or {}
    end
    return key, entry
end

local function MaybeCompact(list, nowTs)
    if #list > COMPACT_THRESHOLD and (nowTs - (compactedAt[list] or 0)) >= COMPACT_MIN_INTERVAL then
        local out = Wealth.CompactHistory(list, nowTs)
        compactedAt[out] = nowTs
        compactedAt[list] = nowTs
        return out
    end
    return list
end

function Wealth.Record(reason)
    if not db or not db.wealth then return end
    local money = GetMoney and GetMoney() or nil
    if type(money) ~= "number" or ns.IsSecret(money) then return end
    local nowTs = time()
    PruneTransit(nowTs)

    local _, entry = EnsureCharEntry(nowTs)
    if not entry then return end
    entry.money = money
    entry.updated = nowTs
    local force = (reason == "login" and #entry.history == 0)
    -- GetMoney can still report 0 right after login; do not chart a bogus drop to nothing.
    local suspectZero = (
        money == 0
        and reason == "login"
        and (entry.history[#entry.history] or {})[2] ~= nil
        and entry.history[#entry.history][2] > 0
    )
    local charPoint = false
    if not suspectZero and AppendPoint(entry.history, nowTs, money, force) then
        charPoint = true
        local before = #entry.history
        entry.history = MaybeCompact(entry.history, nowTs)
        if #entry.history ~= before then
            ns.Debug("wealth", "character history compacted %d -> %d points", before, #entry.history)
        end
    end

    local bank = Wealth.FetchAccountBank()
    if bank ~= nil then
        -- Avoid overwriting a known positive Warband balance with a transient 0 before ACCOUNT_MONEY fires on login.
        if not (bank == 0 and reason == "login" and (db.wealth.accountBank.money or 0) > 0) then
            db.wealth.accountBank.money = bank
            db.wealth.accountBank.updated = nowTs
            local bh = db.wealth.accountBank.history
            -- A Warband bank that never held money gets no series at all.
            if (bank > 0 or #bh > 0) and AppendPoint(bh, nowTs, bank, false) then
                db.wealth.accountBank.history = MaybeCompact(bh, nowTs)
            end
        end
    end

    local total = Wealth.Total()
    local forceAcc = (reason == "login" and #db.wealth.accountHistory == 0)
    local accPoint = false
    if AppendPoint(db.wealth.accountHistory, nowTs, total, forceAcc) then
        accPoint = true
        local before = #db.wealth.accountHistory
        db.wealth.accountHistory = MaybeCompact(db.wealth.accountHistory, nowTs)
        if #db.wealth.accountHistory ~= before then
            ns.Debug("wealth", "account history compacted %d -> %d points", before, #db.wealth.accountHistory)
        end
    end
    ns.Debug(
        "wealth",
        "record (%s): money %d%s, account %d, points: character %s (%d), account %s (%d)",
        reason,
        money,
        suspectZero and " [suspect zero at login, not charted]" or "",
        total,
        charPoint and "added" or "collapsed",
        #entry.history,
        accPoint and "added" or "collapsed",
        #db.wealth.accountHistory
    )
    lastIntervalAt = nowTs
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
end

local function ScheduleRecord()
    if debounceTimer and debounceTimer.Cancel then
        debounceTimer:Cancel()
        debounceTimer = nil
    end
    if C_Timer and C_Timer.NewTimer then
        debounceTimer = C_Timer.NewTimer(DEBOUNCE_SECONDS, function()
            debounceTimer = nil
            Wealth.Record("change")
        end)
    else
        Wealth.Record("change")
    end
end

function Wealth.OnMoneyChanged()
    if not db or not db.wealth then return end
    local money = GetMoney and GetMoney() or nil
    if type(money) == "number" and not ns.IsSecret(money) then
        local nowTs = time()
        local _, entry = EnsureCharEntry(nowTs)
        if entry then
            entry.money = money
            entry.updated = nowTs
        end
    end
    ScheduleRecord()
end

function Wealth.OnAccountMoney()
    if not db or not db.wealth then return end
    local bank = Wealth.FetchAccountBank()
    if bank ~= nil then
        db.wealth.accountBank.money = bank
        db.wealth.accountBank.updated = time()
        -- A deposit or withdrawal at a bank frame may have been booked as cashflow by its PLAYER_MONEY first.
        if ns.Ledger and ns.Ledger.OnAccountMoney then ns.Ledger.OnAccountMoney(bank) end
    end
    ScheduleRecord()
end

function Wealth.OnTicker()
    if not db or not db.wealth then return end
    local interval = ns.Setting("wealthInterval") or 300
    if interval < 60 then interval = 60 end
    if (time() - lastIntervalAt) >= interval then Wealth.Record("interval") end
end

-- Flush any pending debounced snapshot into history using already-cached money (safe during PLAYER_LOGOUT).
function Wealth.FlushPending()
    local hadPending = debounceTimer ~= nil
    if debounceTimer and debounceTimer.Cancel then
        debounceTimer:Cancel()
        debounceTimer = nil
    end
    if not hadPending or not db or not db.wealth then return end
    local nowTs = time()
    local _, entry = EnsureCharEntry(nowTs)
    if entry and type(entry.money) == "number" then AppendPoint(entry.history, nowTs, entry.money, false) end
    if
        db.wealth.accountBank
        and type(db.wealth.accountBank.money) == "number"
        and (db.wealth.accountBank.updated or 0) > 0
    then
        local bh = db.wealth.accountBank.history
        if db.wealth.accountBank.money > 0 or #bh > 0 then
            AppendPoint(bh, nowTs, db.wealth.accountBank.money, false)
        end
    end
    local total = Wealth.Total()
    AppendPoint(db.wealth.accountHistory, nowTs, total, false)
    lastIntervalAt = nowTs
end

-- True when `realm` is connected to the current realm (connected realms share chat, mail and the auction house).
local function IsConnectedRealm(realm)
    if not realm or realm == "" then return false end
    local fn = (C_AutoComplete and C_AutoComplete.GetAutoCompleteRealms) or GetAutoCompleteRealms
    if type(fn) ~= "function" then return false end
    local ok, realms = pcall(fn)
    if not ok or type(realms) ~= "table" then return false end
    local want = NormalizeName(realm)
    for _, r in ipairs(realms) do
        if NormalizeName(r) == want then return true end
    end
    return false
end

function Wealth.FindOwnChar(recipient)
    if not db or not db.wealth or not recipient or recipient == "" then return nil end
    local _, _, myRealm = ns.CharKey()
    local target = NormalizeName(recipient)
    local hasRealm = recipient:find("-", 1, true) ~= nil
    local targetWithRealm = hasRealm and target or NormalizeName(recipient .. "-" .. myRealm)
    local sameName, sameNameCount = nil, 0
    for key, c in pairs(db.wealth.chars) do
        if NormalizeName(key) == target or NormalizeName(key) == targetWithRealm then return key end
        if c and c.name and NormalizeName(c.name) == target and not hasRealm then
            if (c.realm or "") == myRealm then return key end
            sameName, sameNameCount = key, sameNameCount + 1
        end
    end
    -- A bare name that exists only on one other realm of this account is that character, but only when that realm
    -- is connected to this one or the character has an open transfer in transit (a stranger sharing the name on
    -- this realm must not be taken for an alt).
    if sameNameCount == 1 then
        local c = db.wealth.chars[sameName]
        if c and IsConnectedRealm(c.realm) then return sameName end
        for _, t in ipairs(db.wealth.transit or {}) do
            if t.to == sameName or t.from == sameName then return sameName end
        end
    end
    return nil
end

-- Track gold mailed to another character on the same account so account wealth does not dip.
function Wealth.OnMailSent(recipient, copper)
    if not db or not db.wealth or not copper or copper <= 0 then return false, nil end
    local toKey = Wealth.FindOwnChar(recipient)
    local fromKey = ns.CharKey()
    if not toKey or toKey == fromKey then return false, nil end
    local id = db.wealth.nextTransitId or 1
    db.wealth.nextTransitId = id + 1
    db.wealth.transit[#db.wealth.transit + 1] = {
        id = id,
        from = fromKey,
        to = toKey,
        amount = copper,
        sentAt = time(),
    }
    ns.Debug("wealth", "mail to an own character: %d copper in transit (#%d)", copper, id)
    return true, toKey
end

-- Resolve an in-transit alt transfer when the receiving character loots the mail,
-- or when returned/expired mail arrives back at the original sender.
function Wealth.OnMailReceived(sender, copper)
    if not db or not db.wealth or not copper or copper <= 0 then return false end
    local myKey = ns.CharKey()
    local senderKey = sender and Wealth.FindOwnChar(sender) or nil
    local senderNorm = sender and NormalizeName(sender) or ""

    local function matchesChar(charKey)
        return (not sender or sender == "")
            or (senderKey and charKey == senderKey)
            or (NormalizeName(charKey) == senderNorm)
            or (db.wealth.chars[charKey] and NormalizeName(db.wealth.chars[charKey].name) == senderNorm)
    end

    for i, tr in ipairs(db.wealth.transit) do
        if tr.amount == copper then
            if tr.to == myKey and matchesChar(tr.from) then
                table.remove(db.wealth.transit, i)
                ns.Debug("wealth", "mail of %d copper arrived: transit #%s resolved", copper, tr.id)
                return true
            end
            if tr.from == myKey and matchesChar(tr.to) then
                table.remove(db.wealth.transit, i)
                ns.Debug("wealth", "mail of %d copper came back: transit #%s resolved", copper, tr.id)
                return true
            end
        end
    end
    return false
end

-- Removes a character that no longer exists (deleted, transferred) from the account totals and history.
-- The current character cannot be forgotten. Returns true when something was removed.
function Wealth.ForgetCharacter(key)
    if not db or not db.wealth or type(key) ~= "string" or key == "" then return false end
    if key == ns.CharKey() then return false end
    local w = db.wealth
    local removed = false
    if w.chars[key] ~= nil then
        w.chars[key] = nil
        removed = true
    end
    if db.ahPending and db.ahPending[key] ~= nil then
        db.ahPending[key] = nil
        removed = true
    end
    if db.global and db.global.chars and db.global.chars[key] ~= nil then
        db.global.chars[key] = nil
        removed = true
    end
    local i = 1
    while i <= #w.transit do
        local tr = w.transit[i]
        if type(tr) == "table" and (tr.from == key or tr.to == key) then
            table.remove(w.transit, i)
            removed = true
        else
            i = i + 1
        end
    end
    if removed then
        AppendPoint(w.accountHistory, time(), (Wealth.Total()), true)
        if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
    end
    return removed
end
