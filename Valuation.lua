-- Item valuation: multi-source auction pricing with freshness-first & outlier-safe conflict resolution,
-- per-item blacklist/overrides, non-auctionable detection, 5% AH cut, vendor floor and BoE threshold.
local ADDON, ns = ...

-- Enum.ItemBind values that can never be posted on the auction house:
-- 1 = OnAcquire (BoP), 4 = Quest, 7 = ToWoWAccount, 8 = ToBnetAccount, 9 = ToBnetAccountUntilEquipped
local NON_AUCTIONABLE_BIND = { [1] = true, [4] = true, [7] = true, [8] = true, [9] = true }

-- Enum.ItemClass values that cannot be auctioned: 10 = CurrencyToken, 12 = Questitem, 13 = Key
local NON_AUCTIONABLE_CLASS = { [10] = true, [12] = true, [13] = true }

-- Weapon (2) and Armor (4) for the optional BoE minimum value threshold.
local EQUIP_CLASS = { [2] = true, [4] = true }

local AH_CUT = 0.05
local DAY = 86400
local FRESH_LIMIT = 3 * DAY -- <= 3 days counts as fresh known-age data
local STALE_LIMIT = 7 * DAY -- > 7 days counts as stale
local ANCIENT_LIMIT = 14 * DAY -- > 14 days realm data yields to fresh region data
local TIE_WINDOW_DAY = 6 * 3600 -- 6h freshness tie window for scans within 24h
local TIE_WINDOW_OLD = DAY -- 24h tie window for older scans
local OUTLIER_RATIO = 3.0 -- reject/guard quotes diverging >= 3x from peer/median

-- Ordered list of supported price source identifiers.
ns.PRICE_SOURCE_ORDER = {
    "auto",
    "auctionator",
    "tsm",
    "recrystallize",
    "aux",
    "ahdb",
    "auctioneer",
    "wtf",
    "oe",
    "tuj",
    "auctionlite",
    "buyout",
    "vendor",
}

ns.PRICE_SOURCE_LABELS = {
    auto = "Auto (Freshest)",
    auctionator = "Auctionator",
    tsm = "TradeSkillMaster",
    recrystallize = "RECrystallize",
    aux = "Aux",
    ahdb = "AuctionDB",
    auctioneer = "Auctioneer",
    wtf = "WoWToolsForever",
    oe = "Oribos Exchange",
    tuj = "Undermine Journal",
    auctionlite = "AuctionLite",
    buyout = "GetAuctionBuyout",
    vendor = "Vendor",
}

ns.VALID_PRICE_SOURCES = {}
for _, id in ipairs(ns.PRICE_SOURCE_ORDER) do
    ns.VALID_PRICE_SOURCES[id] = true
end

-- Deterministic tie-break priority when freshness & agreement are equal (lower = preferred).
local SOURCE_PRIORITY = {
    auctionator = 1,
    tsm = 2,
    recrystallize = 3,
    aux = 4,
    ahdb = 5,
    auctioneer = 6,
    wtf = 7,
    oe = 8,
    tuj = 9,
    auctionlite = 10,
    buyout = 11,
}

local oeScratch = {}
local tujScratch = {}
local wtfSyncCache = {}

-- Midnight hands some values to addons as opaque "secrets"; never compare those.
function ns.IsSecret(value) return issecretvalue ~= nil and issecretvalue(value) end

-- Shared time and pattern helpers (loaded first, used by Wealth, Ledger and Metrics as well).
function ns.Epoch() return (time and time()) or 0 end

function ns.GameTime() return (GetTime and GetTime()) or 0 end

local Now = ns.Epoch

-- Turns a localized GlobalString format ("%s increased by %d", "%1$s ...") into a Lua pattern.
-- loose = true leaves the pattern unanchored (for searching inside a longer text).
-- Memoized: the formats are a handful of GlobalStrings that never change at runtime, and the chat handlers
-- (honor, reputation, loot, system) ask for them on every line. The table is cleared if it ever grows past a
-- small bound, so unexpected input cannot grow it without limit.
local patternCache, patternCount = { [true] = {}, [false] = {} }, 0

-- Some languages put grammar escapes into the client's format strings: "|4one:few:many;" picks a plural form and
-- "|2 name" adds "de" or "d'". A chat line may carry the escape or the resolved word, so a parser tries them all.
function ns.FormatVariants(fmt)
    if type(fmt) ~= "string" or fmt == "" then return {} end
    local variants = { fmt }
    local forms = fmt:match("|4([^;]*);")
    if forms then
        for word in forms:gmatch("[^:]+") do
            variants[#variants + 1] = (fmt:gsub("|4[^;]*;", function() return word end))
        end
    end
    if fmt:find("|2 ", 1, true) then
        for _, article in ipairs({ "de ", "d'", "d\226\128\153" }) do
            variants[#variants + 1] = (fmt:gsub("|2 ", article))
        end
    end
    return variants
end

function ns.FormatToPattern(fmt, loose)
    if type(fmt) ~= "string" or fmt == "" then return nil end
    local bucket = patternCache[loose and true or false]
    local cached = bucket[fmt]
    if cached then return cached end
    local esc = fmt:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    -- Positional specifiers ("%1$s") are escaped to "%%1%$s" above.
    esc = esc:gsub("%%%%%d+%%%$s", "(.+)")
    esc = esc:gsub("%%%%%d+%%%$d", "(%%d+)")
    esc = esc:gsub("%%%%s", "(.+)")
    esc = esc:gsub("%%%%d", "(%%d+)")
    if not loose then esc = "^" .. esc .. "$" end
    if patternCount >= 64 then
        patternCache, patternCount = { [true] = {}, [false] = {} }, 0
        bucket = patternCache[loose and true or false]
    end
    bucket[fmt] = esc
    patternCount = patternCount + 1
    return esc
end

function ns.ItemIDFromLink(link)
    if type(link) == "number" then return link end
    if type(link) ~= "string" then return nil end
    local id = link:match("item:(%d+)")
    return id and tonumber(id) or nil
end

local function ItemSuffixFromLink(link)
    if type(link) ~= "string" then return 0 end
    local _, _, _, _, _, _, suffix = link:match("item:(%d*):(%d*):(%d*):(%d*):(%d*):(%d*):(%-?%d*)")
    return tonumber(suffix) or 0
end

local function NormalizeAge(val, now)
    if type(val) ~= "number" or val < 0 then return nil end
    -- Values above 1e9 are Unix timestamps; smaller numbers are already age in seconds.
    if val > 1000000000 then
        if now <= 0 then return nil end
        return math.max(0, now - val)
    end
    return val
end

local function ValidCopper(price)
    if type(price) ~= "number" or ns.IsSecret(price) then return nil end
    price = math.floor(price + 0.5)
    if price > 0 then return price end
    return nil
end

---------------------------------------------------------------------------------------------------
-- Per-item blacklist & price overrides (db.itemOverrides[itemID])
---------------------------------------------------------------------------------------------------

function ns.GetItemOverride(itemOrLink)
    local id = ns.ItemIDFromLink(itemOrLink)
    if not id or not ns.db or type(ns.db.itemOverrides) ~= "table" then return nil end
    return ns.db.itemOverrides[id]
end

function ns.SetItemOverride(itemOrLink, mode, price, name)
    local id = ns.ItemIDFromLink(itemOrLink)
    if not id or not ns.db then return false end
    ns.db.itemOverrides = ns.db.itemOverrides or {}
    if not mode or mode == "clear" or mode == "none" then
        ns.db.itemOverrides[id] = nil
        return true
    end
    if mode == "ignore" or mode == "vendor" then
        ns.db.itemOverrides[id] = { mode = mode, name = name }
        return true
    end
    if mode == "fixed" then
        local copper = ValidCopper(tonumber(price))
        if not copper then return false end
        ns.db.itemOverrides[id] = { mode = "fixed", price = copper, name = name }
        return true
    end
    return false
end

function ns.ListItemOverrides()
    local list = {}
    if not ns.db or type(ns.db.itemOverrides) ~= "table" then return list end
    for id, ov in pairs(ns.db.itemOverrides) do
        if type(ov) == "table" and ov.mode then
            list[#list + 1] = { itemID = id, mode = ov.mode, price = ov.price, name = ov.name }
        end
    end
    table.sort(list, function(a, b) return a.itemID < b.itemID end)
    return list
end

---------------------------------------------------------------------------------------------------
-- External & companion price source adapters
---------------------------------------------------------------------------------------------------

function ns.AuctionatorAPI() return Auctionator and Auctionator.API and Auctionator.API.v1 end

local function QueryAuctionator(link, itemID, now)
    local api = ns.AuctionatorAPI()
    if not api then return nil end
    local price
    if api.GetAuctionPriceByItemLink then
        local ok, p = pcall(api.GetAuctionPriceByItemLink, ADDON, link)
        if ok then price = ValidCopper(p) end
    end
    if not price and itemID and api.GetAuctionPriceByItemID then
        local ok, p = pcall(api.GetAuctionPriceByItemID, ADDON, itemID)
        if ok then price = ValidCopper(p) end
    end
    if not price then return nil end

    local age
    if api.GetAuctionAgeByItemLink then
        local ok, days = pcall(api.GetAuctionAgeByItemLink, ADDON, link)
        if ok and type(days) == "number" and days >= 0 then age = days * DAY end
    end
    if not age and itemID and api.GetAuctionAgeByItemID then
        local ok, days = pcall(api.GetAuctionAgeByItemID, ADDON, itemID)
        if ok and type(days) == "number" and days >= 0 then age = days * DAY end
    end
    if not age and itemID and type(Auctionator.Database) == "table" and type(Auctionator.Database.db) == "table" then
        local day0 = Auctionator.Constants and tonumber(Auctionator.Constants.SCAN_DAY_0)
        local entry = Auctionator.Database.db[tostring(itemID)]
        if day0 and type(entry) == "table" and type(entry.h) == "table" then
            local maxDay
            for k in pairs(entry.h) do
                local d = tonumber(k)
                if d and (not maxDay or d > maxDay) then maxDay = d end
            end
            if maxDay and now > 0 then age = math.max(0, now - (day0 + maxDay * DAY + DAY / 2)) end
        end
    end

    return { source = "auctionator", price = price, age = age, kind = "realm", priority = SOURCE_PRIORITY.auctionator }
end

local function QueryTSM(link, itemID)
    local price, kind, subsource, recentHint
    if type(TSM_API) == "table" and type(TSM_API.GetCustomPriceValue) == "function" then
        local itemStr
        if type(TSM_API.ToItemString) == "function" then
            local ok, s = pcall(TSM_API.ToItemString, link)
            if ok and type(s) == "string" and s ~= "" then itemStr = s end
        end
        if not itemStr and itemID then itemStr = "i:" .. tostring(itemID) end
        if itemStr then
            local tries = {
                { key = "DBRecent", kind = "realm", recent = true },
                { key = "DBMinBuyout", kind = "realm", recent = true },
                { key = "DBMarket", kind = "realm", recent = false },
                { key = "DBRegionMarketAvg", kind = "region", recent = false },
            }
            for _, t in ipairs(tries) do
                local ok, p = pcall(TSM_API.GetCustomPriceValue, t.key, itemStr)
                local valid = ok and ValidCopper(p)
                if valid then
                    price, kind, subsource, recentHint = valid, t.kind, t.key, t.recent
                    break
                end
            end
        end
    elseif type(TSMAPI) == "table" and type(TSMAPI.GetItemValue) == "function" then
        for _, key in ipairs({ "DBRecent", "DBMinBuyout", "DBMarket" }) do
            local ok, p = pcall(TSMAPI.GetItemValue, TSMAPI, link, key)
            local valid = ok and ValidCopper(p)
            if valid then
                price, kind, subsource, recentHint = valid, "realm", key, (key == "DBRecent" or key == "DBMinBuyout")
                break
            end
        end
    end
    if not price then return nil end

    -- TSM_API exposes no scan timestamp, so the age stays unknown; DBRecent/DBMinBuyout set recentHint instead.
    return {
        source = "tsm",
        price = price,
        age = nil,
        kind = kind or "realm",
        subsource = subsource,
        recentHint = recentHint,
        priority = SOURCE_PRIORITY.tsm,
    }
end

local function QueryRECrystallize(link, itemID, now)
    local price, ts
    if type(RECrystallize_PriceCheck) == "function" then
        local ok, p, t = pcall(RECrystallize_PriceCheck, link)
        if ok then
            price = ValidCopper(p)
            ts = t
        end
    end
    if not price and itemID and type(RECrystallize_PriceCheckItemID) == "function" then
        local ok, p, t = pcall(RECrystallize_PriceCheckItemID, itemID)
        if ok then
            price = ValidCopper(p)
            ts = t
        end
    end
    if not price then return nil end
    -- Only a Unix timestamp is trusted as freshness; any other second return value must not read as "seconds old".
    if type(ts) ~= "number" or ts <= 1000000000 then ts = nil end
    return {
        source = "recrystallize",
        price = price,
        age = NormalizeAge(ts, now),
        kind = "realm",
        priority = SOURCE_PRIORITY.recrystallize,
    }
end

local function QueryOE(link, itemID, now)
    if type(OEMarketInfo) ~= "function" then return nil end
    wipe(oeScratch)
    local ok, res = pcall(OEMarketInfo, link, oeScratch)
    local info = (ok and type(res) == "table" and res) or (ok and next(oeScratch) and oeScratch) or nil
    if not info and itemID then
        wipe(oeScratch)
        ok, res = pcall(OEMarketInfo, itemID, oeScratch)
        info = (ok and type(res) == "table" and res) or (ok and next(oeScratch) and oeScratch) or nil
    end
    if type(info) ~= "table" then return nil end
    local price = ValidCopper(info.market)
    local kind = "realm"
    if not price then
        price = ValidCopper(info.region)
        kind = "region"
    end
    if not price then return nil end
    return {
        source = "oe",
        price = price,
        age = NormalizeAge(info.age, now),
        kind = kind,
        priority = SOURCE_PRIORITY.oe,
    }
end

local function QueryTUJ(link, itemID, now)
    if type(TUJMarketInfo) ~= "function" then return nil end
    wipe(tujScratch)
    local ok, res = pcall(TUJMarketInfo, link, tujScratch)
    local info = (ok and type(res) == "table" and res) or (ok and next(tujScratch) and tujScratch) or nil
    if not info and itemID then
        wipe(tujScratch)
        ok, res = pcall(TUJMarketInfo, itemID, tujScratch)
        info = (ok and type(res) == "table" and res) or (ok and next(tujScratch) and tujScratch) or nil
    end
    if type(info) ~= "table" then return nil end
    local price = ValidCopper(info.recent) or ValidCopper(info.market)
    local kind = "realm"
    local recentHint = ValidCopper(info.recent) ~= nil
    if not price then
        price = ValidCopper(info.globalMedian) or ValidCopper(info.globalMean)
        kind = "region"
    end
    if not price then return nil end
    return {
        source = "tuj",
        price = price,
        age = NormalizeAge(info.age, now),
        kind = kind,
        recentHint = recentHint,
        priority = SOURCE_PRIORITY.tuj,
    }
end

local function AuxFactionHistoryTable()
    local root = _G.aux_faction or _G.aux_auction_data
    if type(root) ~= "table" then return nil end
    local realm = GetRealmName and GetRealmName()
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    if realm and faction then
        local k1 = realm .. "|" .. faction
        local k2 = realm .. "-" .. faction
        local t = root[k1] or root[k2]
        if type(t) == "table" then return t.history or t end
    end
    return root.history
end

local function QueryAux(link, itemID, now)
    if not itemID then return nil end
    local suffix = ItemSuffixFromLink(link)
    local key = tostring(itemID) .. ":" .. tostring(suffix)
    local baseKey = tostring(itemID) .. ":0"

    local price, age
    local historyMod
    -- Aux keeps its modules private, so only an exposed aux.core.history is used; otherwise the SavedVariables decode below.
    if type(_G.aux) == "table" and type(_G.aux.core) == "table" and type(_G.aux.core.history) == "table" then
        historyMod = _G.aux.core.history
    end

    if historyMod then
        local fn = historyMod.value or historyMod.market_value
        if type(fn) == "function" then
            local ok, p = pcall(fn, key)
            price = ok and ValidCopper(p) or nil
            if not price and key ~= baseKey then
                ok, p = pcall(fn, baseKey)
                price = ok and ValidCopper(p) or nil
            end
        end
    end

    local htable = AuxFactionHistoryTable()
    if type(htable) == "table" then
        local rec = htable[key] or htable[baseKey]
        if type(rec) == "table" then
            if not price then price = ValidCopper(rec.daily_min_buyout) or ValidCopper(rec.market_value) end
            if type(rec.next_push) == "number" and rec.next_push > 1000000000 and now > 0 then
                -- Aux sets next_push to ~24h after the last scan day push.
                age = math.max(0, now - (rec.next_push - DAY))
            end
        elseif type(rec) == "string" then
            -- Aux serializes history strings as "<next_push>#<daily_min_buyout>#<data_points>"
            local np, dmb = rec:match("^(%d+)#(%d*)#")
            if not price then price = ValidCopper(tonumber(dmb)) end
            local nextPush = tonumber(np)
            if nextPush and nextPush > 1000000000 and now > 0 then age = math.max(0, now - (nextPush - DAY)) end
        end
    end

    if not price then return nil end
    return {
        source = "aux",
        price = price,
        age = age,
        kind = "realm",
        priority = SOURCE_PRIORITY.aux,
    }
end

-- Seconds since Auctioneer's last scan, nil when it does not say.
function ns.AuctioneerScanAge(now)
    local scan = type(AucAdvanced) == "table" and AucAdvanced.Scan
    if type(scan) ~= "table" or type(scan.GetScanStats) ~= "function" then return nil end
    local ok, stats = pcall(scan.GetScanStats)
    if not ok or type(stats) ~= "table" then return nil end
    return NormalizeAge(stats.endTime or stats.startTime or stats.timestamp, now)
end

local function QueryAuctioneer(link, _, now)
    if type(AucAdvanced) ~= "table" then return nil end
    local price
    if type(AucAdvanced.API) == "table" and type(AucAdvanced.API.GetMarketValue) == "function" then
        local ok, p = pcall(AucAdvanced.API.GetMarketValue, link)
        if ok then price = ValidCopper(p) end
    end
    if not price and type(AucAdvanced.Modules) == "table" and type(AucAdvanced.Modules.Util) == "table" then
        local app = AucAdvanced.Modules.Util.Appraiser
        if type(app) == "table" and type(app.GetPrice) == "function" then
            local ok, p = pcall(app.GetPrice, link)
            if ok then price = ValidCopper(p) end
        end
    end
    if not price then return nil end

    return {
        source = "auctioneer",
        price = price,
        age = ns.AuctioneerScanAge(now),
        kind = "realm",
        priority = SOURCE_PRIORITY.auctioneer,
    }
end

local function QueryAHDB(link, _, now)
    if type(AuctionDB) ~= "table" or type(AuctionDB.AHGetAuctionInfoByLink) ~= "function" then return nil end
    local ok, info = pcall(AuctionDB.AHGetAuctionInfoByLink, AuctionDB, link)
    if not ok or type(info) ~= "table" then return nil end
    local price = ValidCopper(info.minBuyout) or ValidCopper(info.price) or ValidCopper(info.minBid)
    if not price then return nil end
    local age = NormalizeAge(info.lastScan or info.seen or info.timestamp, now)
    return {
        source = "ahdb",
        price = price,
        age = age,
        kind = "realm",
        priority = SOURCE_PRIORITY.ahdb,
    }
end

-- The realm/faction match of the sync store only changes when the store, realm or faction change.
local wtfStoreCheck = { store = nil, realm = nil, faction = nil, ok = false }

local function WTFSyncStore()
    local s = _G.WoWToolsForever_SyncHistory
    if type(s) ~= "table" or type(s.items) ~= "table" then return nil end
    local realm = GetRealmName and GetRealmName()
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    local chk = wtfStoreCheck
    if chk.store ~= s or chk.realm ~= realm or chk.faction ~= faction then
        local ok = true
        if type(realm) == "string" and type(s.realm) == "string" and realm:lower() ~= s.realm:lower() then
            ok = false
        elseif type(faction) == "string" and type(s.faction) == "string" and faction:lower() ~= s.faction:lower() then
            ok = false
        end
        chk.store, chk.realm, chk.faction, chk.ok = s, realm, faction, ok
    end
    return chk.ok and s or nil
end
ns.WTFSyncStore = WTFSyncStore

local function QueryWTF(_, itemID, now)
    if not itemID then return nil end
    local s = WTFSyncStore()
    if not s then return nil end
    local raw = s.items[itemID] or s.items[tostring(itemID)]
    if type(raw) ~= "string" then return nil end

    local cached = wtfSyncCache[itemID]
    if not cached or cached.raw ~= raw then
        local bar = raw:find("|", 1, true)
        local last = bar and tonumber(raw:sub(1, bar - 1)) or nil
        local body = bar and raw:sub(bar + 1) or raw
        local maxDay, maxDayLow
        for part in body:gmatch("[^;]+") do
            local d, lo = part:match("^(%d+),(%d+)")
            local day, low = tonumber(d), tonumber(lo)
            if day and low and low > 0 then
                if not maxDay or day > maxDay then
                    maxDay, maxDayLow = day, low
                end
            end
        end
        cached = { raw = raw, price = ValidCopper(last) or ValidCopper(maxDayLow), maxDay = maxDay }
        wtfSyncCache[itemID] = cached
    end
    if not cached.price then return nil end

    local age
    local day0 = tonumber(s.day0)
    if day0 and cached.maxDay and now > 0 then age = math.max(0, now - (day0 + cached.maxDay * DAY + DAY / 2)) end
    return {
        source = "wtf",
        price = cached.price,
        age = age,
        kind = "realm",
        priority = SOURCE_PRIORITY.wtf,
    }
end

local function QueryAuctionLite(link)
    if type(AuctionLite) ~= "table" or type(AuctionLite.GetAuctionValue) ~= "function" then return nil end
    local ok, p = pcall(AuctionLite.GetAuctionValue, AuctionLite, link)
    local price = ok and ValidCopper(p) or nil
    if not price then return nil end
    return {
        source = "auctionlite",
        price = price,
        age = nil,
        kind = "realm",
        priority = SOURCE_PRIORITY.auctionlite,
    }
end

local function QueryGetAuctionBuyout(link)
    if type(GetAuctionBuyout) ~= "function" then return nil end
    local ok, p = pcall(GetAuctionBuyout, link)
    local price = ok and ValidCopper(p) or nil
    if not price then return nil end
    return {
        source = "buyout",
        price = price,
        age = nil,
        kind = "realm",
        priority = SOURCE_PRIORITY.buyout,
    }
end

local ADAPTERS = {
    auctionator = {
        query = QueryAuctionator,
        hasAge = true,
        available = function() return ns.AuctionatorAPI() ~= nil end,
    },
    tsm = {
        query = QueryTSM,
        hasAge = false,
        available = function()
            return (type(TSM_API) == "table" and type(TSM_API.GetCustomPriceValue) == "function")
                or (type(TSMAPI) == "table" and type(TSMAPI.GetItemValue) == "function")
        end,
    },
    recrystallize = {
        query = QueryRECrystallize,
        hasAge = true,
        available = function()
            return type(RECrystallize_PriceCheck) == "function" or type(RECrystallize_PriceCheckItemID) == "function"
        end,
    },
    aux = {
        query = QueryAux,
        hasAge = true,
        available = function() return _G.aux ~= nil or _G.aux_faction ~= nil or _G.aux_auction_data ~= nil end,
    },
    ahdb = {
        query = QueryAHDB,
        hasAge = true,
        available = function()
            return type(AuctionDB) == "table" and type(AuctionDB.AHGetAuctionInfoByLink) == "function"
        end,
    },
    auctioneer = {
        query = QueryAuctioneer,
        hasAge = true,
        available = function()
            return type(AucAdvanced) == "table"
                and type(AucAdvanced.API) == "table"
                and type(AucAdvanced.API.GetMarketValue) == "function"
        end,
    },
    wtf = { query = QueryWTF, hasAge = true, available = function() return WTFSyncStore() ~= nil end },
    oe = {
        query = QueryOE,
        hasAge = true,
        available = function() return type(OEMarketInfo) == "function" end,
    },
    tuj = {
        query = QueryTUJ,
        hasAge = true,
        available = function() return type(TUJMarketInfo) == "function" end,
    },
    auctionlite = {
        query = QueryAuctionLite,
        hasAge = false,
        available = function() return type(AuctionLite) == "table" and type(AuctionLite.GetAuctionValue) == "function" end,
    },
    buyout = {
        query = QueryGetAuctionBuyout,
        hasAge = false,
        available = function() return type(GetAuctionBuyout) == "function" end,
    },
}

local ADAPTER_LIST = {
    "auctionator",
    "tsm",
    "recrystallize",
    "aux",
    "ahdb",
    "auctioneer",
    "wtf",
    "oe",
    "tuj",
    "auctionlite",
    "buyout",
}

-- Auctionator, Auctioneer and AuctionLite register their own GetAuctionBuyout. Querying the generic function
-- as well would count the same scan twice, so both the source list and the quote collection use this check.
local BUYOUT_OWNERS = { "auctionator", "auctioneer", "auctionlite" }

local function BuyoutIsRedundant()
    for _, id in ipairs(BUYOUT_OWNERS) do
        if ADAPTERS[id].available() then return true end
    end
    return false
end

-- Returns list of currently loaded external/companion AH price sources.
function ns.DetectedPriceSources()
    local list = {}
    for _, id in ipairs(ADAPTER_LIST) do
        local ad = ADAPTERS[id]
        if ad and ad.available() and (id ~= "buyout" or not BuyoutIsRedundant()) then
            list[#list + 1] = {
                id = id,
                name = ns.PRICE_SOURCE_LABELS[id] or id,
                hasAge = ad.hasAge,
            }
        end
    end
    return list
end

function ns.HasAnyPriceSource() return #ns.DetectedPriceSources() > 0 end

-- Queries all available AH price sources for an item link.
function ns.GetAllPriceQuotes(link)
    local itemID = ns.ItemIDFromLink(link)
    local now = Now()
    local quotes = {}
    local skipBuyout = BuyoutIsRedundant()
    for _, id in ipairs(ADAPTER_LIST) do
        local ad = ADAPTERS[id]
        if ad and (id ~= "buyout" or not skipBuyout) and ad.available() then
            local q = ad.query(link, itemID, now)
            if q and q.price and q.price > 0 then quotes[#quotes + 1] = q end
        end
    end
    return quotes
end

-- Scratch lists reused by every ResolvePriceQuotes call (the result is always one of the input quotes).
local rsRealm, rsRegion, rsKnown, rsUnknown, rsRecent, rsTied, rsInliers, rsPrices = {}, {}, {}, {}, {}, {}, {}, {}
local rsFreshest = 0

-- Quotes less than 1 hour older than the freshest one tie and fall back to source priority; older ones
-- rank by age. Anchoring to the freshest quote keeps the comparator a strict weak order (a pairwise
-- "within 1 hour" check is not transitive and can make table.sort fail).
local function FreshestFirst(a, b)
    local aa = a.age or 999999999
    local ba = b.age or 999999999
    local aTied, bTied = aa - rsFreshest < 3600, ba - rsFreshest < 3600
    if aTied ~= bTied then return aTied end
    if not aTied and aa ~= ba then return aa < ba end
    return (a.priority or 99) < (b.priority or 99)
end

local function CopyList(dst, src)
    wipe(dst)
    for i = 1, #src do
        dst[i] = src[i]
    end
    return dst
end

-- Freshness-first, outlier-safe conflict resolver across multiple price quotes.
function ns.ResolvePriceQuotes(quotes)
    if not quotes or #quotes == 0 then return nil end
    if #quotes == 1 then return quotes[1] end

    -- 1. Prefer realm-local quotes over region-wide averages, unless all realm quotes are ancient (>14d)
    --    and a fresh region quote (<=2d) is available.
    local realmQuotes, regionQuotes = wipe(rsRealm), wipe(rsRegion)
    for _, q in ipairs(quotes) do
        if q.kind == "region" then
            regionQuotes[#regionQuotes + 1] = q
        else
            realmQuotes[#realmQuotes + 1] = q
        end
    end
    local pool = realmQuotes
    if #realmQuotes == 0 then
        pool = regionQuotes
    elseif #regionQuotes > 0 then
        local allRealmAncient = true
        for _, q in ipairs(realmQuotes) do
            if not q.age or q.age <= ANCIENT_LIMIT then
                allRealmAncient = false
                break
            end
        end
        if allRealmAncient then
            for _, q in ipairs(regionQuotes) do
                if q.age and q.age <= 2 * DAY then
                    pool = regionQuotes
                    break
                end
            end
        end
    end
    if #pool == 1 then return pool[1] end

    -- 2. Partition by known scan age vs unknown age.
    local known, unknown, unknownRecent = wipe(rsKnown), wipe(rsUnknown), wipe(rsRecent)
    local minAge
    for _, q in ipairs(pool) do
        if type(q.age) == "number" then
            known[#known + 1] = q
            if not minAge or q.age < minAge then minAge = q.age end
        else
            unknown[#unknown + 1] = q
            if q.recentHint then unknownRecent[#unknownRecent + 1] = q end
        end
    end

    local tied = wipe(rsTied)
    if #known > 0 then
        local tieWindow = (minAge <= DAY) and TIE_WINDOW_DAY or TIE_WINDOW_OLD
        if minAge <= FRESH_LIMIT then
            -- Fresh known-age data beats unknown-age scanners.
            for _, q in ipairs(known) do
                if (q.age - minAge) <= tieWindow then tied[#tied + 1] = q end
            end
        elseif minAge <= STALE_LIMIT then
            -- Warm known-age (3-7d): tie against recent-hint unknown scanners (e.g. TSM DBRecent).
            for _, q in ipairs(known) do
                if (q.age - minAge) <= tieWindow then tied[#tied + 1] = q end
            end
            for _, q in ipairs(unknownRecent) do
                tied[#tied + 1] = q
            end
        else
            -- All known-age data is stale (>7d): prefer active unknown-age realm scanners if present.
            if #unknown > 0 then
                CopyList(tied, (#unknownRecent > 0) and unknownRecent or unknown)
            else
                for _, q in ipairs(known) do
                    if (q.age - minAge) <= tieWindow then tied[#tied + 1] = q end
                end
            end
        end
    else
        CopyList(tied, (#unknownRecent > 0) and unknownRecent or unknown)
    end

    if #tied == 1 then return tied[1] end

    -- 3. Outlier-safe tie-breaking among freshness-tied candidates.
    if #tied == 2 then
        local a, b = tied[1], tied[2]
        local low, high = a, b
        if b.price < a.price then
            low, high = b, a
        end
        if high.price >= low.price * OUTLIER_RATIO then
            -- Guard against single-scanner AH bait/troll listings: pick the conservative lower price.
            return low
        end
    elseif #tied >= 3 then
        local prices = wipe(rsPrices)
        for i, q in ipairs(tied) do
            prices[i] = q.price
        end
        table.sort(prices)
        local mid = math.floor((#prices + 1) / 2)
        local median = (#prices % 2 == 1) and prices[mid] or ((prices[mid] + prices[mid + 1]) / 2)
        local inliers = wipe(rsInliers)
        for _, q in ipairs(tied) do
            if q.price <= median * OUTLIER_RATIO and q.price >= median / OUTLIER_RATIO then
                inliers[#inliers + 1] = q
            end
        end
        if #inliers > 0 then CopyList(tied, inliers) end
    end

    local freshest = math.huge
    for _, q in ipairs(tied) do
        freshest = math.min(freshest, q.age or 999999999)
    end
    rsFreshest = freshest
    table.sort(tied, FreshestFirst)
    return tied[1]
end

local warnedSources = {}

-- A forced source whose addon is not loaded must not silently turn every item into vendor value.
local function WarnMissingSource(mode)
    if warnedSources[mode] then return end
    warnedSources[mode] = true
    if ns.Print and ns.L and ns.L.priceSourceMissing then
        ns.Print(ns.L.priceSourceMissing:format((ns.PRICE_SOURCE_LABELS and ns.PRICE_SOURCE_LABELS[mode]) or mode))
    end
end

-- Returns: price (copper or nil), winningSource (string or nil), ageSeconds (number or nil), quoteCount (number).
function ns.AuctionPrice(link, forcedSource)
    local mode = forcedSource or (ns.Setting and ns.Setting("priceSource")) or "auto"
    if mode == "vendor" then return nil, nil, nil, 0 end

    local itemID = ns.ItemIDFromLink(link)
    local now = Now()

    if mode ~= "auto" and ADAPTERS[mode] then
        local ad = ADAPTERS[mode]
        if ad.available() then
            local q = ad.query(link, itemID, now)
            if q and q.price and q.price > 0 then return q.price, q.source, q.age, 1 end
            return nil, nil, nil, 0
        end
        -- The chosen addon is not installed (or was removed): continue with automatic selection.
        WarnMissingSource(mode)
    end

    local quotes = ns.GetAllPriceQuotes(link)
    local best = ns.ResolvePriceQuotes(quotes)
    if not best then return nil, nil, nil, 0 end
    return best.price, best.source, best.age, #quotes
end

-- Items are valued when they are looted, so the item template decides: a BoE item that was just looted is
-- unbound and tradeable. (Already bound or equipped copies are never valued by this addon.)
function ns.IsAuctionable(link, quality, classID, bindType)
    if quality == 0 then return false end
    if bindType and NON_AUCTIONABLE_BIND[bindType] then return false end
    if classID and NON_AUCTIONABLE_CLASS[classID] then return false end
    if C_Item then
        if C_Item.IsItemBindToAccount then
            local ok, bound = pcall(C_Item.IsItemBindToAccount, link)
            if ok and bound then return false end
        end
        if C_Item.IsItemBindToAccountUntilEquip then
            local ok, bound = pcall(C_Item.IsItemBindToAccountUntilEquip, link)
            if ok and bound then return false end
        end
    end
    return true
end

-- Only call once the item data is loaded.
-- Returns: value (copper), vendorPrice (copper), quality, source ("auctionator"|"tsm"|...|"custom"|"ignored"|"vendor").
local function PriceDebug(link, fmt, ...)
    if ns.DebugEnabled() then ns.Debug("price", "item %s: " .. fmt, ns.ItemIDFromLink(link), ...) end
end

function ns.ItemValue(link)
    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local name, _, quality, _, _, _, _, _, _, _, sellPrice, classID, _, bindType
    if getInfo then
        name, _, quality, _, _, _, _, _, _, _, sellPrice, classID, _, bindType = getInfo(link)
    end
    if not name then
        PriceDebug(link, "item data not loaded yet, valued at 0")
        return 0, 0, nil, "vendor"
    end
    sellPrice = sellPrice or 0

    -- Per-item blacklist / override takes highest precedence.
    local ov = ns.GetItemOverride(link)
    if ov then
        if ov.mode == "ignore" then
            return 0, 0, quality, "ignored"
        elseif ov.mode == "vendor" then
            return sellPrice, sellPrice, quality, "vendor"
        elseif ov.mode == "fixed" and type(ov.price) == "number" and ov.price > 0 then
            return ov.price, sellPrice, quality, "custom"
        end
    end

    if ns.Setting("priceSource") == "vendor" or not ns.IsAuctionable(link, quality, classID, bindType) then
        if ns.DebugEnabled() then
            PriceDebug(
                link,
                "vendor price %d (source setting %s, quality %s, not auctionable or vendor-only)",
                sellPrice,
                ns.Setting("priceSource"),
                quality
            )
        end
        return sellPrice, sellPrice, quality, "vendor"
    end
    local ah, src = ns.AuctionPrice(link)
    if not ah then
        if ns.DebugEnabled() then
            PriceDebug(
                link,
                "no auction quote, fell back to vendor price %d (source setting %s)",
                sellPrice,
                ns.Setting("priceSource")
            )
        end
        return sellPrice, sellPrice, quality, "vendor"
    end
    local minVal = ns.Setting("ahMinValue") or 0
    if minVal > 0 and classID and EQUIP_CLASS[classID] and ah < minVal then
        PriceDebug(link, "auction %d below the equipment floor %d, vendor price %d", ah, minVal, sellPrice)
        return sellPrice, sellPrice, quality, "vendor"
    end
    local effective = ns.Setting("deductAhCut") and math.floor(ah * (1 - AH_CUT) + 0.5) or ah
    if ns.Setting("vendorFloor") and sellPrice >= effective then
        PriceDebug(link, "vendor floor: vendor %d >= auction %d (source %s)", sellPrice, effective, src)
        return sellPrice, sellPrice, quality, "vendor"
    end
    PriceDebug(link, "auction value %d (source %s, raw %d, vendor %d)", effective, src, ah, sellPrice)
    return effective, sellPrice, quality, src
end
