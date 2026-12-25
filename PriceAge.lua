-- Age of the auction data behind the item values, and the warning when it is older than a day (setting priceAgeWarn).
-- The age is that of the newest scan as a whole, not of a single item: an item nobody lists keeps its old price date
-- however often the auction house is scanned. Sources without a usable scan time (TSM, for example) stay unknown.
local _, ns = ...

local PriceAge = {}
ns.PriceAge = PriceAge

local DAY = 86400

PriceAge.WARN_AFTER = DAY -- seconds after which the data counts as old
PriceAge.WARN_GAP = 4 * 3600 -- seconds between two warnings (kept across /reload and login)
PriceAge.LOGIN_DELAY = 8 -- seconds after login; the price addons load their data first
PriceAge.CACHE = 60 -- seconds a result is kept (the HUD tooltip asks twice a second)
PriceAge.SAMPLE = 400 -- items looked at to find the day of the last scan
PriceAge.COMMON = 0.1 -- share of those items a day needs: a few searched items are no scan
PriceAge.MIDNIGHT_SLACK = 6 * 3600 -- see AuctionatorAge

-- Sources that do not come from the player's own visit to the auction house.
local NOT_SCANNED = { wtf = true, oe = true, tuj = true }

-- The newest day on which a real share of the items was seen last. dayOf(value) returns an item's latest day.
local function LastScanDay(items, dayOf)
    local counts, total = {}, 0
    for _, value in pairs(items) do
        local day = dayOf(value)
        if day then
            counts[day] = (counts[day] or 0) + 1
            total = total + 1
            if total >= PriceAge.SAMPLE then break end
        end
    end
    local newest
    for day, count in pairs(counts) do
        if count >= total * PriceAge.COMMON and (not newest or day > newest) then newest = day end
    end
    -- Items spread thinly over many days: no day stands out, so the newest one has to do.
    if not newest then
        for day in pairs(counts) do
            if not newest or day > newest then newest = day end
        end
    end
    return newest
end

-- Only the day is known: count from its noon, like the item quotes in Valuation.lua.
local function AgeOfDay(day0, day, now) return math.max(0, now - (day0 + day * DAY + DAY / 2)) end

local function AuctionatorDay(entry)
    if type(entry) ~= "table" or type(entry.h) ~= "table" then return nil end
    local newest
    for key in pairs(entry.h) do
        local day = tonumber(key)
        if day and (not newest or day > newest) then newest = day end
    end
    return newest
end

-- Returns age, isEmpty. Auctionator stores the time of the last scan once per account and already when the scan
-- starts, but the prices per realm. So the time only counts when this realm has prices of that day. Prices of a scan
-- shortly after midnight are filed under the day before when the player was logged in since then.
local function AuctionatorAge(now)
    local A = Auctionator
    local items = type(A) == "table" and type(A.Database) == "table" and A.Database.db
    local day0 = type(A) == "table" and type(A.Constants) == "table" and tonumber(A.Constants.SCAN_DAY_0)
    if type(items) ~= "table" or not day0 then return nil end
    if next(items) == nil then return nil, true end
    local day = LastScanDay(items, AuctionatorDay)
    if not day then return nil end
    local saved = type(A.SavedState) == "table" and A.SavedState or {}
    local at = 0
    for _, key in ipairs({ "TimeOfLastBrowseScan", "TimeOfLastReplicateScan", "TimeOfLastGetAllScan" }) do
        at = math.max(at, tonumber(saved[key]) or 0)
    end
    local dayStart = day0 + day * DAY
    if at >= dayStart and at < dayStart + DAY + PriceAge.MIDNIGHT_SLACK then return math.max(0, now - at) end
    return AgeOfDay(day0, day, now)
end

-- "last|day,low,high,offers;day,...", oldest day first
local function SyncDay(raw) return type(raw) == "string" and tonumber(raw:match("(%d+),[^;|]*$")) or nil end

-- The synced store only changes on /reload, so its day is looked up once.
local syncStore, syncDay
local function SyncAge(now)
    local store = ns.WTFSyncStore()
    local day0 = store and tonumber(store.day0)
    if not day0 then return nil end
    if syncStore ~= store then
        syncStore, syncDay = store, LastScanDay(store.items, SyncDay)
    end
    if not syncDay then return nil end
    -- The data cannot be newer than the file that holds it.
    local generated = tonumber(store.generated) or 0
    return math.max(AgeOfDay(day0, syncDay, now), generated > 0 and now - generated or 0)
end

local READERS = {
    { id = "auctionator", age = AuctionatorAge },
    { id = "auctioneer", age = function(now) return ns.AuctioneerScanAge(now) end },
    { id = "wtf", age = SyncAge },
}

local function Read(mode, now)
    if now <= 0 or mode == "vendor" then return nil end
    local loaded, own = {}, false
    local detected = ns.DetectedPriceSources()
    for _, s in ipairs(detected) do
        loaded[s.id] = true
    end
    if not loaded[mode] then mode = "auto" end -- a chosen addon that is gone falls back to Auto, like the prices do
    for _, s in ipairs(detected) do
        if (mode == "auto" or mode == s.id) and not NOT_SCANNED[s.id] then own = true end
    end
    local best, empty
    for _, r in ipairs(READERS) do
        if loaded[r.id] and (mode == "auto" or mode == r.id) then
            local ok, age, isEmpty = pcall(r.age, now)
            if ok and type(age) == "number" and (not best or age < best.age) then
                best = { age = age, source = r.id, canScan = own }
            elseif ok and isEmpty then
                empty = { empty = true, source = r.id, canScan = true }
            end
        end
    end
    if best then return best end
    -- "No data yet" only when no other addon could have some.
    return (mode ~= "auto" or #detected == 1) and empty or nil
end

local cache = { at = -math.huge }

-- The newest auction data that the chosen price source has: { age (seconds), source, canScan }, or { empty = true, ... }
-- when the price addon has never scanned, or nil when the age is unknown or no auction prices are used.
function PriceAge.Get()
    local mode, now = ns.Setting("priceSource") or "auto", ns.GameTime()
    if cache.mode ~= mode or now - cache.at >= PriceAge.CACHE or now < cache.at then
        cache.mode, cache.at, cache.status = mode, now, Read(mode, ns.Epoch())
    end
    return cache.status
end

function PriceAge.Invalidate() cache.at = -math.huge end

function PriceAge.IsOld(status) return status ~= nil and (status.empty or status.age > PriceAge.WARN_AFTER) or false end

-- "35m", "30h", "3d": hours up to two days, because the limit is 24 hours.
function PriceAge.Format(age)
    if age < 3600 then return ns.L.ageMinutes:format(math.floor(age / 60)) end
    if age < 2 * DAY then return ns.L.ageHours:format(math.floor(age / 3600)) end
    return ns.L.ageDays:format(math.floor(age / DAY))
end

-- "5h old (Auctionator)"
function PriceAge.Text(status)
    if status.empty then return ns.L.priceAgeEmpty end
    return ns.L.priceAgeOld:format(PriceAge.Format(status.age), ns.PRICE_SOURCE_LABELS[status.source])
end

function PriceAge.Hint(status) return status.canScan and ns.L.priceAgeHintScan or ns.L.priceAgeHintSync end

function PriceAge.AddToTooltip(tip)
    local status = PriceAge.Get()
    if not status then return end
    local old = PriceAge.IsOld(status)
    tip:AddDoubleLine(ns.L.priceAgeLabel, PriceAge.Text(status), 0.6, 0.6, 0.6, 1, old and 0.3 or 1, old and 0.3 or 1)
    if old then tip:AddLine(PriceAge.Hint(status), 0.6, 0.6, 0.6, true) end
end

-- One chat line when the data is old. Called after login and when a session starts. Returns true when it warned.
function PriceAge.CheckWarn()
    local db = ns.db
    if not db or not ns.Setting("priceAgeWarn") then return false end
    PriceAge.Invalidate()
    local status = PriceAge.Get()
    if not status then return false end
    if not PriceAge.IsOld(status) then
        db.priceAgeWarned = nil
        return false
    end
    local now, last = ns.Epoch(), tonumber(db.priceAgeWarned)
    if last and now >= last and now - last < PriceAge.WARN_GAP then return false end
    db.priceAgeWarned = now
    ns.Print(ns.L.priceAgeLabel .. ": " .. PriceAge.Text(status) .. ". " .. PriceAge.Hint(status))
    return true
end

function PriceAge.OnLogin()
    if C_Timer and C_Timer.After then C_Timer.After(PriceAge.LOGIN_DELAY, PriceAge.CheckWarn) end
end
