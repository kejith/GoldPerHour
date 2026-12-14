-- RuneLite-style per-mob loot tracker engine: identifies looted mobs/sources via
-- GetLootSourceInfo, UnitNameFromGUID, unit observation & tooltip fallback, splits
-- multi-corpse AoE loot accurately, deduplicates kills per unique GUID, and stores
-- both a resettable live tracker and always-on daily history in GoldPerHourDB.
local _, ns = ...

local LootTracker = {}
ns.LootTracker = LootTracker

local MAX_RECENT = 100
local MAX_SEEN_GUIDS = 500
local MAX_DAILY_MOBS = 150
local DAILY_RETENTION_DAYS = 90
local SLOT_COIN_WINDOW = 1.5
local OBJECT_TIP_WINDOW = 5.0

local db
local guidNames = {}
local npcNames = {}
local guidOrder = {}
local lastObjectTip = { name = nil, at = 0 }

-- Separate kill-dedup rings for always-on daily history vs resettable live tracker.
local dailySeen, dailySeenOrder = {}, {}
local liveSeen, liveSeenOrder = {}, {}
local liveRecentByGuid = {}
local claimedSlotCoins = {}

local function NowClock()
    return (GetTime and GetTime()) or 0
end

local function NowEpoch()
    return (time and time()) or 0
end

-- Creature names may only heal creature cards: GameObject entry IDs overlap creature IDs, and object/container
-- cards keep the npcID of their own entity.
local CREATURE_KINDS = { mob = true, skinning = true, pickpocket = true, engineering = true }
local function IsCreatureKind(kind)
    return kind == nil or CREATURE_KINDS[kind] == true
end

local function RememberGuidName(guid, name, npcID)
    if not guid or ns.IsSecret(guid) or type(name) ~= "string" or name == "" or ns.IsSecret(name) then
        return
    end
    if _G.UNKNOWNOBJECT and name == _G.UNKNOWNOBJECT then return end
    if _G.UNKNOWN and name == _G.UNKNOWN then return end
    if not guidNames[guid] then
        guidOrder[#guidOrder + 1] = guid
        while #guidOrder > 1000 do
            local old = table.remove(guidOrder, 1)
            guidNames[old] = nil
        end
    end
    guidNames[guid] = name
    if type(npcID) == "number" and npcID > 0 then
        local prev = npcNames[npcID]
        npcNames[npcID] = name
        if db then
            db.mobNames = db.mobNames or {}
            db.mobNames[npcID] = name
            -- Auto-heal any placeholder "NPC #<id>" stored earlier.
            if prev ~= name then
                local keyPrefix = ":" .. tostring(npcID)
                local lt = db.lootTracker
                if lt and lt.live and lt.live.mobs then
                    for k, m in pairs(lt.live.mobs) do
                        if type(k) == "string" and k:sub(-#keyPrefix) == keyPrefix and m.npcID == npcID and IsCreatureKind(m.kind) then
                            m.name = name
                        end
                    end
                    for _, ev in ipairs(lt.live.recent or {}) do
                        if ev.npcID == npcID and IsCreatureKind(ev.kind) then ev.name = name end
                    end
                end
                local dayKey = ns.Ledger and ns.Ledger.DayKey and ns.Ledger.DayKey()
                local d = dayKey and db.daily and db.daily[dayKey]
                if d and d.mobs then
                    for k, m in pairs(d.mobs) do
                        if type(k) == "string" and k:sub(-#keyPrefix) == keyPrefix and m.npcID == npcID and IsCreatureKind(m.kind) then
                            m.name = name
                        end
                    end
                end
            end
        end
    end
end

local function ParseGuid(guid)
    if type(guid) ~= "string" or guid == "" or ns.IsSecret(guid) then return nil, nil end
    local srcType, rawID = guid:match("^([^-]+)%-[^-]+%-[^-]+%-[^-]+%-[^-]+%-(%d+)")
    if srcType then
        return srcType, tonumber(rawID)
    end
    return guid:match("^([^-]+)"), nil
end

function LootTracker.ObserveUnit(unit)
    if not unit or not UnitGUID or not UnitName then return end
    local okG, guid = pcall(UnitGUID, unit)
    if not okG or not guid or ns.IsSecret(guid) then return end
    local srcType, npcID = ParseGuid(guid)
    if srcType ~= "Creature" and srcType ~= "Vehicle" then return end
    local okN, name = pcall(UnitName, unit)
    if okN and name and not ns.IsSecret(name) and name ~= "" then
        RememberGuidName(guid, name, npcID)
    end
end

function LootTracker.ObserveMouseover()
    LootTracker.ObserveUnit("mouseover")
    -- Also capture hovered world GameObject name (chests, mining nodes, herbs) from GameTooltip.
    if UnitExists and not UnitExists("mouseover") and GameTooltip and GameTooltip:IsShown() then
        local line = _G.GameTooltipTextLeft1
        if line and line.GetText then
            local ok, text = pcall(line.GetText, line)
            if ok and type(text) == "string" and text ~= "" and not ns.IsSecret(text) then
                lastObjectTip.name = text
                lastObjectTip.at = NowClock()
            end
        end
    end
end

local function LookupNameByGuid(guid, npcID)
    if guidNames[guid] then return guidNames[guid] end
    if npcID and npcNames[npcID] then return npcNames[npcID] end
    if npcID and db and db.mobNames and db.mobNames[npcID] then
        npcNames[npcID] = db.mobNames[npcID]
        return db.mobNames[npcID]
    end
    if UnitNameFromGUID then
        local ok, name = pcall(UnitNameFromGUID, guid)
        if ok and type(name) == "string" and name ~= "" and not ns.IsSecret(name) then
            if (not _G.UNKNOWNOBJECT or name ~= _G.UNKNOWNOBJECT) and (not _G.UNKNOWN or name ~= _G.UNKNOWN) then
                RememberGuidName(guid, name, npcID)
                return name
            end
        end
    end
    if C_TooltipInfo and C_TooltipInfo.GetHyperlink then
        local ok, data = pcall(C_TooltipInfo.GetHyperlink, "unit:" .. guid)
        if ok and type(data) == "table" and type(data.lines) == "table" and data.lines[1] then
            local text = data.lines[1].leftText
            if type(text) == "string" and text ~= "" and not ns.IsSecret(text) then
                if (not _G.UNKNOWNOBJECT or text ~= _G.UNKNOWNOBJECT) and (not _G.UNKNOWN or text ~= _G.UNKNOWN) then
                    RememberGuidName(guid, text, npcID)
                    return text
                end
            end
        end
    end
    for _, u in ipairs({ "mouseover", "target", "softinteract" }) do
        if UnitGUID and UnitName then
            local okG, ug = pcall(UnitGUID, u)
            if okG and ug == guid then
                local okN, un = pcall(UnitName, u)
                if okN and type(un) == "string" and un ~= "" and not ns.IsSecret(un) then
                    RememberGuidName(guid, un, npcID)
                    return un
                end
            end
        end
    end
    return nil
end

function LootTracker.OnUnitEventGuid(guid)
    if not guid or ns.IsSecret(guid) then return end
    local srcType, npcID = ParseGuid(guid)
    if srcType == "Creature" or srcType == "Vehicle" then
        LookupNameByGuid(guid, npcID)
    end
end

function LootTracker.ResolveSource(guid, category, isFromItem)
    local L = ns.L or {}
    local srcType, entityID = ParseGuid(guid)
    local kind, name

    if srcType == "Creature" or srcType == "Vehicle" then
        if category == "skinning" then
            kind = "skinning"
        elseif category == "pickpocket" then
            kind = "pickpocket"
        elseif category == "engineering" then
            kind = "engineering"
        else
            kind = "mob"
        end
        name = LookupNameByGuid(guid, entityID) or (entityID and ("NPC #" .. tostring(entityID)) or (L.trackerUnknownMob or "Unknown Mob"))
    elseif srcType == "GameObject" then
        kind = "object"
        local softName
        if UnitName then
            local ok, un = pcall(UnitName, "softinteract")
            if ok and type(un) == "string" and un ~= "" and not ns.IsSecret(un) then
                softName = un
            end
        end
        if softName then
            name = softName
        elseif lastObjectTip.name and (NowClock() - lastObjectTip.at) <= OBJECT_TIP_WINDOW then
            name = lastObjectTip.name
        else
            name = (category and L[category]) or L.treasure or "Object"
        end
    elseif srcType == "Item" or isFromItem then
        kind = "container"
        name = L.trackerContainer or "Container"
    else
        kind = "other"
        name = (category and L[category]) or L.trackerUnknownMob or "Unknown"
    end

    local key
    if entityID and entityID > 0 and (kind == "mob" or kind == "skinning" or kind == "pickpocket" or kind == "engineering" or kind == "object") then
        key = kind .. ":" .. tostring(entityID)
    else
        key = kind .. ":" .. tostring(name)
    end

    return {
        guid = guid,
        key = key,
        kind = kind,
        npcID = (entityID and entityID > 0) and entityID or nil,
        name = name,
        category = category,
    }
end

-- Read GetLootSourceInfo(slot) into an ordered list of { guid = ..., qty = ... }.
function LootTracker.ReadSlotSources(slot)
    if not GetLootSourceInfo then return {} end
    local raw = { GetLootSourceInfo(slot) }
    local out = {}
    local n = #raw
    if n == 1 then
        local g = raw[1]
        if type(g) == "string" and g ~= "" and not ns.IsSecret(g) then
            out[1] = { guid = g, qty = 1 }
        end
        return out
    end
    local i = 1
    while i <= n do
        local g = raw[i]
        local q = raw[i + 1]
        if type(g) == "string" and g ~= "" and not ns.IsSecret(g) then
            local num = (not ns.IsSecret(q) and type(q) == "number" and q > 0) and q or 1
            out[#out + 1] = { guid = g, qty = num }
        end
        i = i + 2
    end
    return out
end

-- Distribute an integer totalAmount (item count or copper) across source entries so the sum is exact.
local function DistributeAmount(sources, totalAmount, isMoney)
    totalAmount = math.floor((totalAmount or 0) + 0.5)
    local count = sources and #sources or 0
    if count == 0 or totalAmount <= 0 then return {} end
    if count == 1 then
        return { { guid = sources[1].guid, amount = totalAmount } }
    end

    local sumRaw = 0
    local allOnes = true
    for _, s in ipairs(sources) do
        local q = (type(s.qty) == "number" and s.qty > 0) and s.qty or 0
        sumRaw = sumRaw + q
        if q ~= 1 then allOnes = false end
    end

    if sumRaw == totalAmount then
        local exact = {}
        for i, s in ipairs(sources) do
            exact[i] = { guid = s.guid, amount = s.qty }
        end
        return exact
    end

    local out = {}
    local assigned = 0
    if sumRaw > 0 and not (isMoney and allOnes) then
        local remainders = {}
        for i, s in ipairs(sources) do
            local share = totalAmount * (s.qty / sumRaw)
            local base = math.floor(share)
            out[i] = { guid = s.guid, amount = base }
            assigned = assigned + base
            remainders[i] = { idx = i, rem = share - base }
        end
        local left = totalAmount - assigned
        if left > 0 then
            table.sort(remainders, function(a, b)
                if a.rem ~= b.rem then return a.rem > b.rem end
                return a.idx < b.idx
            end)
            for k = 1, math.min(left, #remainders) do
                out[remainders[k].idx].amount = out[remainders[k].idx].amount + 1
            end
        end
        return out
    end

    local base = math.floor(totalAmount / count)
    local rem = totalAmount - base * count
    for i, s in ipairs(sources) do
        out[i] = { guid = s.guid, amount = base + (i <= rem and 1 or 0) }
    end
    return out
end

local function MarkSeen(set, order, token)
    if set[token] then return false end
    set[token] = true
    order[#order + 1] = token
    while #order > MAX_SEEN_GUIDS do
        local old = table.remove(order, 1)
        set[old] = nil
        if set == liveSeen then
            liveRecentByGuid[old] = nil
        end
    end
    return true
end

local function EnsureMobEntry(bucket, src, zone, nowTs)
    local m = bucket[src.key]
    if not m then
        m = {
            key = src.key,
            kind = src.kind,
            npcID = src.npcID,
            name = src.name,
            kills = 0,
            coin = 0,
            val = 0,
            vval = 0,
            zone = zone,
            last = nowTs,
            items = {},
        }
        bucket[src.key] = m
    else
        -- Upgrade placeholder name if we now have a real name.
        if src.name and src.name ~= "" and (not m.name or m.name:find("^NPC #")) then
            m.name = src.name
        end
        if src.npcID and not m.npcID then m.npcID = src.npcID end
        if zone and zone ~= "" and zone ~= "?" then m.zone = zone end
        if nowTs > (m.last or 0) then m.last = nowTs end
    end
    m.items = m.items or {}
    return m
end

local function EnsureLiveRecent(token, src, zone, nowTs)
    local lt = db.lootTracker
    local ev = liveRecentByGuid[token]
    if ev then
        if src.name and src.name ~= "" and (not ev.name or ev.name:find("^NPC #")) then
            ev.name = src.name
        end
        return ev
    end
    ev = {
        t = nowTs,
        key = src.key,
        kind = src.kind,
        npcID = src.npcID,
        name = src.name,
        zone = zone,
        coin = 0,
        val = 0,
        vval = 0,
        items = {},
    }
    liveRecentByGuid[token] = ev
    local list = lt.live.recent
    list[#list + 1] = ev
    while #list > MAX_RECENT do
        local removed = table.remove(list, 1)
        for k, v in pairs(liveRecentByGuid) do
            if v == removed then
                liveRecentByGuid[k] = nil
                break
            end
        end
    end
    return ev
end

local function AddItemToMob(m, id, name, quality, qty, value, vendorValue)
    local itemKey = id or name or "?"
    local it = m.items[itemKey]
    if not it then
        it = { id = id, name = name or "?", q = quality or 1, n = 0, v = 0, vv = 0 }
        m.items[itemKey] = it
    end
    it.q = quality or it.q
    if name and name ~= "" then it.name = name end
    it.n = (it.n or 0) + qty
    it.v = (it.v or 0) + value
    it.vv = (it.vv or 0) + vendorValue
    m.val = (m.val or 0) + value
    m.vval = (m.vval or 0) + vendorValue
end

local function AddItemToRecent(ev, id, name, quality, qty, value, vendorValue)
    ev.val = (ev.val or 0) + value
    ev.vval = (ev.vval or 0) + vendorValue
    for _, it in ipairs(ev.items) do
        if (id and it.id == id) or (not id and it.name == name) then
            it.n = (it.n or 0) + qty
            it.v = (it.v or 0) + value
            it.vv = (it.vv or 0) + vendorValue
            return
        end
    end
    ev.items[#ev.items + 1] = {
        id = id,
        name = name or "?",
        q = quality or 1,
        n = qty,
        v = value,
        vv = vendorValue,
    }
end

local function PruneDailyMobs(mobs)
    local count = 0
    for _ in pairs(mobs) do count = count + 1 end
    if count <= MAX_DAILY_MOBS then return end
    local list = {}
    for k, m in pairs(mobs) do
        list[#list + 1] = { key = k, val = m.val or 0, last = m.last or 0 }
    end
    table.sort(list, function(a, b)
        if a.val ~= b.val then return a.val < b.val end
        return a.last < b.last
    end)
    for i = 1, count - MAX_DAILY_MOBS do
        mobs[list[i].key] = nil
    end
end

local function EnsureState()
    if not db then return nil end
    db.mobNames = db.mobNames or {}
    db.lootTracker = db.lootTracker or {}
    local lt = db.lootTracker
    if lt.shown == nil then lt.shown = false end
    if lt.scope ~= "live" and lt.scope ~= "today" and lt.scope ~= "all" then lt.scope = "live" end
    if lt.view ~= "grouped" and lt.view ~= "recent" then lt.view = "grouped" end
    if lt.filter ~= "mob" and lt.filter ~= "all" then lt.filter = "mob" end
    if lt.sort ~= "recent" and lt.sort ~= "value" and lt.sort ~= "kills" then lt.sort = "recent" end
    lt.collapsed = lt.collapsed or {}
    lt.live = lt.live or {}
    lt.live.started = lt.live.started or NowEpoch()
    lt.live.mobs = lt.live.mobs or {}
    lt.live.recent = lt.live.recent or {}
    return lt
end

local function CreditSourceItem(guid, category, isFromItem, id, name, quality, qty, value, vendorValue, zone)
    if not db or not ns.Setting("trackAlways") then return end
    if not guid or qty <= 0 then return end
    local lt = EnsureState()
    local src = LootTracker.ResolveSource(guid, category, isFromItem)
    local nowTs = NowEpoch()
    local token = tostring(guid) .. "|" .. src.kind

    value = math.floor((value or 0) + 0.5)
    vendorValue = math.floor((vendorValue or 0) + 0.5)

    -- 1. Always-on daily history
    if ns.Ledger and ns.Ledger.EnsureDay then
        local d = ns.Ledger.EnsureDay()
        d.mobs = d.mobs or {}
        local dm = EnsureMobEntry(d.mobs, src, zone, nowTs)
        if MarkSeen(dailySeen, dailySeenOrder, token) then
            dm.kills = (dm.kills or 0) + 1
        end
        AddItemToMob(dm, id, name, quality, qty, value, vendorValue)
        PruneDailyMobs(d.mobs)
    end

    -- 2. Resettable live tracker
    local lm = EnsureMobEntry(lt.live.mobs, src, zone, nowTs)
    if MarkSeen(liveSeen, liveSeenOrder, token) then
        lm.kills = (lm.kills or 0) + 1
    end
    AddItemToMob(lm, id, name, quality, qty, value, vendorValue)
    local ev = EnsureLiveRecent(token, src, zone, nowTs)
    AddItemToRecent(ev, id, name, quality, qty, value, vendorValue)
end

local function CreditSourceMoney(guid, category, isFromItem, copper, zone)
    if not db or not ns.Setting("trackAlways") then return end
    copper = math.floor((copper or 0) + 0.5)
    if not guid or copper <= 0 then return end
    local lt = EnsureState()
    local src = LootTracker.ResolveSource(guid, category, isFromItem)
    local nowTs = NowEpoch()
    local token = tostring(guid) .. "|" .. src.kind

    if ns.Ledger and ns.Ledger.EnsureDay then
        local d = ns.Ledger.EnsureDay()
        d.mobs = d.mobs or {}
        local dm = EnsureMobEntry(d.mobs, src, zone, nowTs)
        if MarkSeen(dailySeen, dailySeenOrder, token) then
            dm.kills = (dm.kills or 0) + 1
        end
        dm.coin = (dm.coin or 0) + copper
        dm.val = (dm.val or 0) + copper
        dm.vval = (dm.vval or 0) + copper
        PruneDailyMobs(d.mobs)
    end

    local lm = EnsureMobEntry(lt.live.mobs, src, zone, nowTs)
    if MarkSeen(liveSeen, liveSeenOrder, token) then
        lm.kills = (lm.kills or 0) + 1
    end
    lm.coin = (lm.coin or 0) + copper
    lm.val = (lm.val or 0) + copper
    lm.vval = (lm.vval or 0) + copper
    local ev = EnsureLiveRecent(token, src, zone, nowTs)
    ev.coin = (ev.coin or 0) + copper
    ev.val = (ev.val or 0) + copper
    ev.vval = (ev.vval or 0) + copper
end

function LootTracker.NotifyChanged()
    if ns.LootTrackerUI and ns.LootTrackerUI.RefreshIfShown then
        ns.LootTrackerUI.RefreshIfShown()
    end
    if ns.Stats and ns.Stats.RefreshIfShown then
        ns.Stats.RefreshIfShown()
    end
end

function LootTracker.RecordItemSources(sources, category, isFromItem, id, name, quality, qty, unitValue, vendorUnit, zone)
    if not db or not ns.Setting("trackAlways") or not sources or #sources == 0 then return end
    local splits = DistributeAmount(sources, qty, false)
    if #splits == 0 then return end
    for _, sp in ipairs(splits) do
        if sp.amount > 0 then
            CreditSourceItem(sp.guid, category, isFromItem, id, name, quality, sp.amount,
                unitValue * sp.amount, vendorUnit * sp.amount, zone)
        end
    end
    LootTracker.NotifyChanged()
end

local function PruneClaimedCoins(now)
    local i = 1
    while i <= #claimedSlotCoins do
        if (now - (claimedSlotCoins[i].at or 0)) > SLOT_COIN_WINDOW then
            table.remove(claimedSlotCoins, i)
        else
            i = i + 1
        end
    end
end

local function ConsumeClaimedCoin(copper, now)
    PruneClaimedCoins(now)
    for i = 1, #claimedSlotCoins do
        if claimedSlotCoins[i].amount == copper then
            table.remove(claimedSlotCoins, i)
            return true
        end
    end
    if #claimedSlotCoins >= 2 then
        local sum = 0
        for i = 1, #claimedSlotCoins do
            sum = sum + claimedSlotCoins[i].amount
            if sum == copper then
                for _ = 1, i do table.remove(claimedSlotCoins, 1) end
                return true
            end
        end
    end
    return false
end

function LootTracker.RecordSlotMoney(sources, copper, category, isFromItem, zone)
    if not db or not ns.Setting("trackAlways") or not sources or #sources == 0 then return end
    copper = math.floor((copper or 0) + 0.5)
    if copper <= 0 then return end
    local now = NowClock()
    PruneClaimedCoins(now)
    claimedSlotCoins[#claimedSlotCoins + 1] = { amount = copper, at = now }

    local splits = DistributeAmount(sources, copper, true)
    for _, sp in ipairs(splits) do
        if sp.amount > 0 then
            CreditSourceMoney(sp.guid, category, isFromItem, sp.amount, zone)
        end
    end
    LootTracker.NotifyChanged()
end

-- Fallback coin attribution when PLAYER_MONEY / CHAT_MSG_MONEY fires during a loot window
-- without a preceding cleared Money slot (e.g., instant loot or simplified test harness).
function LootTracker.OnFallbackLootMoney(category, copper, windowSources, isFromItem, zone)
    if not db or not ns.Setting("trackAlways") then return end
    copper = math.floor((copper or 0) + 0.5)
    if copper <= 0 then return end
    if ConsumeClaimedCoin(copper, NowClock()) then return end
    if not windowSources or #windowSources == 0 then return end
    local splits = DistributeAmount(windowSources, copper, true)
    for _, sp in ipairs(splits) do
        if sp.amount > 0 then
            CreditSourceMoney(sp.guid, category, isFromItem, sp.amount, zone)
        end
    end
    LootTracker.NotifyChanged()
end

-- Aggregate mobs from either "live", "today", "all", or daily cutoff ("YYYY-MM-DD").
-- filterKind: "mob" (only killed & looted mobs) or "all" (mobs + skinning/pickpocket/objects/containers).
function LootTracker.Aggregate(scope, filterKind, cutoffDay)
    local lt = EnsureState()
    if not lt then
        return {}, { totalKills = 0, uniqueMobs = 0, totalValue = 0, totalCoin = 0, totalVendor = 0 }
    end

    local merged = {}
    local function mergeMob(m)
        if type(m) ~= "table" or not m.key then return end
        if filterKind == "mob" and m.kind ~= "mob" then return end
        local dst = merged[m.key]
        if not dst then
            dst = {
                key = m.key,
                kind = m.kind or "mob",
                npcID = m.npcID,
                name = m.name or "?",
                kills = 0,
                coin = 0,
                val = 0,
                vval = 0,
                zone = m.zone,
                last = m.last or 0,
                items = {},
            }
            merged[m.key] = dst
        end
        if m.name and m.name ~= "" and (dst.name == "?" or dst.name:find("^NPC #")) then
            dst.name = m.name
        end
        if m.npcID and not dst.npcID then dst.npcID = m.npcID end
        if (m.last or 0) > (dst.last or 0) then
            dst.last = m.last
            if m.zone and m.zone ~= "" then dst.zone = m.zone end
        end
        dst.kills = dst.kills + (m.kills or 0)
        dst.coin = dst.coin + (m.coin or 0)
        dst.val = dst.val + (m.val or 0)
        dst.vval = dst.vval + (m.vval or 0)
        for itemKey, it in pairs(m.items or {}) do
            if type(it) == "table" then
                local dit = dst.items[itemKey]
                if not dit then
                    dit = { id = it.id, name = it.name or "?", q = it.q or 1, n = 0, v = 0, vv = 0 }
                    dst.items[itemKey] = dit
                end
                dit.q = it.q or dit.q
                if it.name and it.name ~= "" then dit.name = it.name end
                dit.n = dit.n + (it.n or 0)
                dit.v = dit.v + (it.v or 0)
                dit.vv = dit.vv + (it.vv or 0)
            end
        end
    end

    if scope == "live" then
        for _, m in pairs(lt.live.mobs or {}) do mergeMob(m) end
    else
        local minDay = cutoffDay
        if not minDay and scope == "today" and ns.Ledger and ns.Ledger.DayKey then
            minDay = ns.Ledger.DayKey()
        end
        for dayKey, d in pairs(db.daily or {}) do
            if type(dayKey) == "string" and type(d) == "table" and type(d.mobs) == "table" then
                if not minDay or dayKey >= minDay then
                    for _, m in pairs(d.mobs) do mergeMob(m) end
                end
            end
        end
    end

    local list = {}
    local summary = { totalKills = 0, uniqueMobs = 0, totalValue = 0, totalCoin = 0, totalVendor = 0 }
    for _, m in pairs(merged) do
        local itemList = {}
        local itemVal = 0
        for _, it in pairs(m.items) do
            itemList[#itemList + 1] = it
            itemVal = itemVal + (it.v or 0)
        end
        table.sort(itemList, function(a, b)
            if (a.v or 0) ~= (b.v or 0) then return (a.v or 0) > (b.v or 0) end
            if (a.n or 0) ~= (b.n or 0) then return (a.n or 0) > (b.n or 0) end
            return tostring(a.name) < tostring(b.name)
        end)
        m.itemList = itemList
        m.itemVal = itemVal
        m.avgPerKill = m.kills > 0 and (m.val / m.kills) or m.val
        list[#list + 1] = m
        summary.totalKills = summary.totalKills + m.kills
        summary.uniqueMobs = summary.uniqueMobs + 1
        summary.totalValue = summary.totalValue + m.val
        summary.totalCoin = summary.totalCoin + m.coin
        summary.totalVendor = summary.totalVendor + m.vval
    end

    return list, summary
end

-- Smart mob grouping key: groups mob variants sharing a common zone + first word (when >= 2 distinct mobs match).
local function SmartPrefix(name)
    if type(name) ~= "string" then return nil end
    local w1, w2 = name:match("^([%a\128-\255][%a'%-\128-\255]+)%s+([%a\128-\255])")
    if w1 and w2 and #w1 >= 4 then
        return w1
    end
    return nil
end

function LootTracker.SmartGroupMobs(list)
    if not list or #list <= 1 then return list end
    local counts = {}
    for _, m in ipairs(list) do
        if m.kind == "mob" then
            local p = SmartPrefix(m.name)
            if p then
                local gk = (m.zone or "") .. "|" .. p
                counts[gk] = (counts[gk] or 0) + 1
            end
        end
    end
    local grouped, order = {}, {}
    for _, m in ipairs(list) do
        local p = (m.kind == "mob") and SmartPrefix(m.name) or nil
        local gk = p and ((m.zone or "") .. "|" .. p) or nil
        if gk and (counts[gk] or 0) >= 2 then
            local dst = grouped[gk]
            if not dst then
                dst = {
                    key = "grp:" .. gk,
                    kind = "mob",
                    name = p .. " (" .. tostring(counts[gk]) .. ")",
                    kills = 0, coin = 0, val = 0, vval = 0,
                    zone = m.zone, last = m.last or 0,
                    items = {}, isSmartGroup = true, variantCount = counts[gk], memberKeys = {},
                }
                grouped[gk] = dst
                order[#order + 1] = dst
            end
            dst.memberKeys[#dst.memberKeys + 1] = m.key
            dst.kills = dst.kills + (m.kills or 0)
            dst.coin = dst.coin + (m.coin or 0)
            dst.val = dst.val + (m.val or 0)
            dst.vval = dst.vval + (m.vval or 0)
            if (m.last or 0) > (dst.last or 0) then dst.last = m.last end
            for itemKey, it in pairs(m.items or {}) do
                local dit = dst.items[itemKey]
                if not dit then
                    dit = { id = it.id, name = it.name, q = it.q, n = 0, v = 0, vv = 0 }
                    dst.items[itemKey] = dit
                end
                dit.n = dit.n + (it.n or 0)
                dit.v = dit.v + (it.v or 0)
                dit.vv = dit.vv + (it.vv or 0)
            end
        else
            order[#order + 1] = m
        end
    end
    for _, dst in pairs(grouped) do
        local itemList, itemVal = {}, 0
        for _, it in pairs(dst.items) do
            itemList[#itemList + 1] = it
            itemVal = itemVal + (it.v or 0)
        end
        table.sort(itemList, function(a, b)
            if (a.v or 0) ~= (b.v or 0) then return (a.v or 0) > (b.v or 0) end
            return (a.n or 0) > (b.n or 0)
        end)
        dst.itemList = itemList
        dst.itemVal = itemVal
        dst.avgPerKill = dst.kills > 0 and (dst.val / dst.kills) or dst.val
    end
    return order
end

function LootTracker.SortMobs(list, mode)
    table.sort(list, function(a, b)
        if mode == "recent" then
            if (a.last or 0) ~= (b.last or 0) then return (a.last or 0) > (b.last or 0) end
            if (a.val or 0) ~= (b.val or 0) then return (a.val or 0) > (b.val or 0) end
        elseif mode == "kills" then
            if (a.kills or 0) ~= (b.kills or 0) then return (a.kills or 0) > (b.kills or 0) end
            if (a.val or 0) ~= (b.val or 0) then return (a.val or 0) > (b.val or 0) end
        else
            if (a.val or 0) ~= (b.val or 0) then return (a.val or 0) > (b.val or 0) end
            if (a.kills or 0) ~= (b.kills or 0) then return (a.kills or 0) > (b.kills or 0) end
        end
        return tostring(a.name or "") < tostring(b.name or "")
    end)
    return list
end

function LootTracker.RecentEvents(filterKind)
    local lt = EnsureState()
    if not lt then return {} end
    local out = {}
    local src = lt.live.recent or {}
    for i = #src, 1, -1 do
        local ev = src[i]
        if type(ev) == "table" and (filterKind ~= "mob" or ev.kind == "mob") then
            out[#out + 1] = ev
        end
    end
    return out
end

function LootTracker.ClearLive()
    local lt = EnsureState()
    if not lt then return end
    lt.live = { started = NowEpoch(), mobs = {}, recent = {} }
    lt.collapsed = {}
    wipe(liveSeen)
    wipe(liveSeenOrder)
    wipe(liveRecentByGuid)
    LootTracker.NotifyChanged()
end

function LootTracker.RemoveLiveMob(mobKey)
    local lt = EnsureState()
    if not lt or not mobKey then return false end
    if not lt.live.mobs[mobKey] then return false end
    lt.live.mobs[mobKey] = nil
    if lt.collapsed then lt.collapsed[mobKey] = nil end
    -- Forget the corpses of this card too, so looting a remaining slot starts a fresh card and feed entry.
    for token, ev in pairs(liveRecentByGuid) do
        if ev.key == mobKey then
            liveRecentByGuid[token] = nil
            if liveSeen[token] then
                liveSeen[token] = nil
                for i = #liveSeenOrder, 1, -1 do
                    if liveSeenOrder[i] == token then table.remove(liveSeenOrder, i) end
                end
            end
        end
    end
    local kept = {}
    for _, ev in ipairs(lt.live.recent or {}) do
        if ev.key ~= mobKey then
            kept[#kept + 1] = ev
        end
    end
    lt.live.recent = kept
    LootTracker.NotifyChanged()
    return true
end

function LootTracker.GetState()
    return EnsureState()
end

function LootTracker.Init(database)
    db = database
    EnsureState()
    -- Warm up in-memory npcID -> name cache & prune daily mobs older than 90 days.
    for id, name in pairs(db.mobNames or {}) do
        if type(id) == "number" and type(name) == "string" and name ~= "" then
            npcNames[id] = name
        end
    end
    if db.daily and ns.Ledger and ns.Ledger.DayKey then
        local cutoff = ns.Ledger.DayKey(NowEpoch() - DAILY_RETENTION_DAYS * 86400)
        for dayKey, d in pairs(db.daily) do
            if type(dayKey) == "string" and type(d) == "table" and type(d.mobs) == "table" then
                if dayKey < cutoff then
                    d.mobs = {}
                end
            end
        end
    end
end
