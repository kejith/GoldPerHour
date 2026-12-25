-- RuneLite-style per-mob loot tracker engine: identifies looted mobs/sources via
-- GetLootSourceInfo, UnitNameFromGUID, unit observation & tooltip fallback, splits
-- multi-corpse AoE loot accurately, deduplicates kills per unique GUID, and stores
-- both a resettable live tracker and always-on daily history in GoldPerHourDB.
local _, ns = ...

local LootTracker = {}
ns.LootTracker = LootTracker

local MAX_RECENT = 50
local MAX_SEEN_GUIDS = 2000 -- recent corpses remembered; a 40-man raid or battleground kills hundreds
local MAX_DAILY_MOBS = 150
local MAX_LIVE_MOBS = 300 -- cards of the live tracker; a long session in many zones would otherwise grow without bound
local DAILY_RETENTION_DAYS = 90
-- Daily mob cards older than this keep only their best items (storage); the card totals stay exact.
local DAILY_FULL_ITEM_DAYS = 7
local DAILY_TRIMMED_ITEMS = 10
-- Feed events older than the newest few keep just the items their row shows.
local RECENT_FULL_ITEM_EVENTS = 20
local RECENT_TRIMMED_ITEMS = 4
local SLOT_COIN_WINDOW = 1.5
local OBJECT_TIP_WINDOW = 5.0
-- GameObject GUIDs (herb/ore nodes, chests) can be reused after a respawn, so their kill tokens expire.
local OBJECT_TOKEN_TTL = 600
local MAX_PERSISTED_TOKENS = 200

local db
local guidNames = {}
local npcNames = {}
local guidOrder, guidHead, guidTail = {}, 1, 0
local lastObjectTip = { name = nil, at = 0 }
local objectNames = {} -- [object guid] = { name, at }: names read when the loot window opened
local OBJECT_NAME_KEEP = 600 -- seconds a noted object name is kept

-- Separate kill-dedup rings for always-on daily history vs resettable live tracker.
-- A ring keeps tokens in insertion order with O(1) eviction (head index instead of table.remove(t, 1)).
local function NewSeen(onEvict)
    return { set = {}, at = {}, keys = {}, ring = {}, head = 1, tail = 0, seq = 0, onEvict = onEvict }
end
local dailySeen = NewSeen()
local liveRecentByGuid = {}
local liveSeen = NewSeen(function(token) liveRecentByGuid[token] = nil end)
local claimedSlotCoins = {}
local fallbackCoins = {} -- coin credited from a money event before its slot cleared: { amount, at }

local function NowClock() return (GetTime and GetTime()) or 0 end

local function NowEpoch() return (time and time()) or 0 end

-- Creature names may only heal creature cards: GameObject entry IDs overlap creature IDs, and object/container
-- cards keep the npcID of their own entity.
local CREATURE_KINDS = { mob = true, skinning = true, pickpocket = true, engineering = true }
local function IsCreatureKind(kind) return kind == nil or CREATURE_KINDS[kind] == true end

-- Texts a card shows when the real name is unknown. They are stored with a neutral marker (`fb`) and localized
-- when displayed, so switching the addon language never splits one card into two.
local FALLBACK_NAMES = {
    ["Container"] = true,
    ["Behälter"] = true,
    ["Unknown Mob"] = true,
    ["Unbekannter Mob"] = true,
    ["Object"] = true,
    ["Unknown"] = true,
    ["Treasure"] = true,
    ["Truhen"] = true,
}
local function IsPlaceholderName(name)
    if type(name) ~= "string" or name == "" then return true end
    if name:find("^NPC #") then return true end
    if FALLBACK_NAMES[name] then return true end
    local L = ns.L
    return L ~= nil and (name == L.trackerContainer or name == L.trackerUnknownMob or name == L.treasure)
end

-- Names of looted NPCs that were unknown when they were looted (killed by someone else, no nameplate): asked from the
-- client by ID when a card is shown. The first question often gets no answer because the client fetches the creature
-- from the server, so it is repeated a few times.
local NPC_ASK_WAIT, NPC_ASK_TRIES = 2, 4
local npcAsked = {}
local function NpcName(npcID)
    if type(npcID) ~= "number" or npcID <= 0 then return nil end
    local known = npcNames[npcID] or (db and db.mobNames and db.mobNames[npcID])
    if known then return known end
    if not (C_TooltipInfo and C_TooltipInfo.GetHyperlink) then return nil end
    local asked, now = npcAsked[npcID], NowClock()
    if asked and (asked.n >= NPC_ASK_TRIES or now - asked.at < NPC_ASK_WAIT) then return nil end
    npcAsked[npcID] = { n = (asked and asked.n or 0) + 1, at = now }
    local ok, data = pcall(C_TooltipInfo.GetHyperlink, ("unit:Creature-0-0-0-0-%d-0000000000"):format(npcID))
    local line = ok and type(data) == "table" and type(data.lines) == "table" and data.lines[1]
    local text = line and line.leftText
    if type(text) ~= "string" or ns.IsSecret(text) or text == "" then return nil end
    if text == _G.UNKNOWNOBJECT or text == _G.UNKNOWN or IsPlaceholderName(text) then return nil end
    npcNames[npcID] = text
    if db then
        db.mobNames = db.mobNames or {}
        db.mobNames[npcID] = text
    end
    return text
end

-- Name of a stored or aggregated card as it should be shown now.
function LootTracker.DisplayName(m)
    local L = ns.L or {}
    if m.fb == "npc" then
        return NpcName(m.npcID) or (L.trackerNpcFmt or "NPC #%d"):format(m.npcID or 0)
    elseif m.fb then
        return L[m.fb] or m.name or "?"
    end
    return m.name or "?"
end

local function RememberGuidName(guid, name, npcID)
    if not guid or ns.IsSecret(guid) or type(name) ~= "string" or ns.IsSecret(name) or name == "" then return end
    if _G.UNKNOWNOBJECT and name == _G.UNKNOWNOBJECT then return end
    if _G.UNKNOWN and name == _G.UNKNOWN then return end
    if not guidNames[guid] then
        guidTail = guidTail + 1
        guidOrder[guidTail] = guid
        while guidTail - guidHead + 1 > 1000 do
            guidNames[guidOrder[guidHead]] = nil
            guidOrder[guidHead] = nil
            guidHead = guidHead + 1
        end
    end
    guidNames[guid] = name
    if type(npcID) == "number" and npcID > 0 then
        local prev = npcNames[npcID]
        npcNames[npcID] = name
        if db then
            -- Auto-heal any placeholder "NPC #<id>" stored earlier.
            local healed = false
            if prev ~= name then
                local keyPrefix = ":" .. tostring(npcID)
                local function heal(m)
                    m.name = name
                    m.fb = nil
                    healed = true
                    LootTracker.revision = (LootTracker.revision or 0) + 1
                end
                local lt = db.lootTracker
                if lt and lt.live and lt.live.mobs then
                    for k, m in pairs(lt.live.mobs) do
                        if
                            type(k) == "string"
                            and k:sub(-#keyPrefix) == keyPrefix
                            and m.npcID == npcID
                            and IsCreatureKind(m.kind)
                        then
                            heal(m)
                        end
                    end
                    for _, ev in ipairs(lt.live.recent or {}) do
                        if ev.npcID == npcID and IsCreatureKind(ev.kind) then
                            ev.name = name
                            ev.fb = nil
                        end
                    end
                end
                local dayKey = ns.Ledger and ns.Ledger.DayKey and ns.Ledger.DayKey()
                local d = dayKey and db.daily and db.daily[dayKey]
                if d and d.mobs then
                    for k, m in pairs(d.mobs) do
                        if
                            type(k) == "string"
                            and k:sub(-#keyPrefix) == keyPrefix
                            and m.npcID == npcID
                            and IsCreatureKind(m.kind)
                        then
                            heal(m)
                        end
                    end
                end
            end
            -- Names are persisted only for NPCs that were actually looted (see CreditSource*), so passing
            -- critters and town NPCs do not grow the saved variable without bound.
            db.mobNames = db.mobNames or {}
            if healed or db.mobNames[npcID] ~= nil then db.mobNames[npcID] = name end
        end
    end
end

local function ParseGuid(guid)
    if type(guid) ~= "string" or ns.IsSecret(guid) or guid == "" then return nil, nil end
    local srcType, rawID = guid:match("^([^-]+)%-[^-]+%-[^-]+%-[^-]+%-[^-]+%-(%d+)")
    if srcType then return srcType, tonumber(rawID) end
    return guid:match("^([^-]+)"), nil
end

function LootTracker.ObserveUnit(unit)
    if not unit or not UnitGUID or not UnitName then return end
    local okG, guid = pcall(UnitGUID, unit)
    if not okG or not guid or ns.IsSecret(guid) then return end
    -- Nameplates, mouseover and target changes see the same few units over and over: a known one needs no work.
    if guidNames[guid] then return end
    local srcType, npcID = ParseGuid(guid)
    if srcType ~= "Creature" and srcType ~= "Vehicle" then return end
    local okN, name = pcall(UnitName, unit)
    if okN and name and not ns.IsSecret(name) and name ~= "" then RememberGuidName(guid, name, npcID) end
end

function LootTracker.ObserveMouseover()
    LootTracker.ObserveUnit("mouseover")
    -- Also capture hovered world GameObject name (chests, mining nodes, herbs) from GameTooltip.
    if UnitExists and not UnitExists("mouseover") and GameTooltip and GameTooltip:IsShown() then
        local line = _G.GameTooltipTextLeft1
        if line and line.GetText then
            local ok, text = pcall(line.GetText, line)
            if ok and type(text) == "string" and not ns.IsSecret(text) and text ~= "" then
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
        if ok and type(name) == "string" and not ns.IsSecret(name) and name ~= "" then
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
            if type(text) == "string" and not ns.IsSecret(text) and text ~= "" then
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
            if okG and not ns.IsSecret(ug) and ug ~= nil and ug == guid then
                local okN, un = pcall(UnitName, u)
                if okN and type(un) == "string" and not ns.IsSecret(un) and un ~= "" then
                    RememberGuidName(guid, un, npcID)
                    return un
                end
            end
        end
    end
    return nil
end

-- PARTY_KILL (attackerGUID, targetGUID) and UNIT_DIED (unitGUID) land here. Only the cheap name lookup runs for
-- deaths we already know, because raids produce hundreds of them.
function LootTracker.OnUnitEventGuid(guid, attackerGUID)
    if not guid or ns.IsSecret(guid) then return end
    local srcType, npcID = ParseGuid(guid)
    if srcType == "Creature" or srcType == "Vehicle" then
        if not guidNames[guid] then LookupNameByGuid(guid, npcID) end
        if attackerGUID ~= nil then LootTracker.OnPartyKill(attackerGUID, guid) end
    end
end

-- Name of the game object being looted right now: the soft-interact target, else a fresh tooltip line.
local function CurrentObjectName()
    if UnitName then
        local ok, un = pcall(UnitName, "softinteract")
        if ok and type(un) == "string" and not ns.IsSecret(un) and un ~= "" then return un end
    end
    if lastObjectTip.name and (NowClock() - lastObjectTip.at) <= OBJECT_TIP_WINDOW then return lastObjectTip.name end
    return nil
end

-- Called when a loot window opens: remembers the names of its game object sources for the later item credits.
function LootTracker.NoteWindowSources(sources)
    if type(sources) ~= "table" then return end
    local now = NowClock()
    for guid, noted in pairs(objectNames) do
        if now - noted.at > OBJECT_NAME_KEEP then objectNames[guid] = nil end
    end
    for _, src in ipairs(sources) do
        local guid = src.guid
        if type(guid) == "string" and not ns.IsSecret(guid) and not objectNames[guid] then
            if ParseGuid(guid) == "GameObject" then
                local name = CurrentObjectName()
                if name then objectNames[guid] = { name = name, at = now } end
            end
        end
    end
end

function LootTracker.ResolveSource(guid, category, isFromItem)
    local L = ns.L or {}
    local srcType, entityID = ParseGuid(guid)
    local kind, name, fb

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
        name = LookupNameByGuid(guid, entityID)
        if not name then
            if entityID then
                fb = "npc"
                name = (L.trackerNpcFmt or "NPC #%d"):format(entityID)
            else
                fb = "trackerUnknownMob"
                name = L.trackerUnknownMob or "Unknown Mob"
            end
        end
    elseif srcType == "GameObject" then
        kind = "object"
        -- The name read when the loot window opened wins: items are credited later, when the node may be gone and
        -- the soft target already points at the next one.
        local noted = objectNames[guid]
        local liveName = (not noted) and CurrentObjectName() or nil
        if noted then
            name = noted.name
        elseif liveName then
            name = liveName
        else
            fb = (category and L[category]) and category or "treasure"
            name = L[fb] or "Object"
        end
    elseif srcType == "Item" or isFromItem then
        kind = "container"
        fb = "trackerContainer"
        name = L.trackerContainer or "Container"
    else
        kind = "other"
        fb = (category and L[category]) and category or "trackerUnknownMob"
        name = L[fb] or "Unknown"
    end

    -- Keys never contain localized text: cards of containers or unnamed sources keep one key per kind.
    local key
    if
        entityID
        and entityID > 0
        and (kind == "mob" or kind == "skinning" or kind == "pickpocket" or kind == "engineering" or kind == "object")
    then
        key = kind .. ":" .. tostring(entityID)
    elseif fb then
        key = kind .. ":" .. (kind == "container" and "container" or fb)
    else
        key = kind .. ":" .. tostring(name)
    end

    return {
        guid = guid,
        key = key,
        kind = kind,
        npcID = (entityID and entityID > 0) and entityID or nil,
        name = name,
        fb = fb,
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
        if type(g) == "string" and not ns.IsSecret(g) and g ~= "" then out[1] = { guid = g, qty = 1 } end
        return out
    end
    local i = 1
    while i <= n do
        local g = raw[i]
        local q = raw[i + 1]
        if type(g) == "string" and not ns.IsSecret(g) and g ~= "" then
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
    if count == 1 then return { { guid = sources[1].guid, amount = totalAmount } } end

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

-- Returns true when `token` is new (a kill to count). With `ttl`, a token older than that many seconds counts again.
local function MarkSeen(seen, token, ttl, key)
    local now = NowClock()
    if seen.set[token] then
        if not (ttl and (now - (seen.at[token] or 0)) > ttl) then return false end
    end
    seen.seq = seen.seq + 1
    seen.set[token] = seen.seq
    seen.at[token] = now
    seen.keys[token] = key
    seen.tail = seen.tail + 1
    seen.ring[seen.tail] = { token, seen.seq }
    while seen.tail - seen.head + 1 > MAX_SEEN_GUIDS do
        local old = seen.ring[seen.head]
        seen.ring[seen.head] = nil
        seen.head = seen.head + 1
        -- Only evict when this ring entry is still the current one for the token.
        if old and seen.set[old[1]] == old[2] then
            seen.set[old[1]] = nil
            seen.at[old[1]] = nil
            seen.keys[old[1]] = nil
            if seen.onEvict then seen.onEvict(old[1]) end
        end
    end
    return true
end

local function ForgetSeen(seen, token)
    seen.set[token] = nil
    seen.at[token] = nil
    seen.keys[token] = nil
end

local function ResetSeen(seen)
    seen.set, seen.at, seen.keys, seen.ring, seen.head, seen.tail = {}, {}, {}, {}, 1, 0
end

local function EnsureMobEntry(bucket, src, zone, nowTs)
    local m = bucket[src.key]
    if not m then
        m = {
            key = src.key,
            kind = src.kind,
            npcID = src.npcID,
            name = src.name,
            fb = src.fb,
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
        -- Upgrade a placeholder or fallback name (also one stored by an older version) once a real one is known.
        if src.name and src.name ~= "" and not src.fb and (m.fb or not m.name or IsPlaceholderName(m.name)) then
            m.name = src.name
            m.fb = nil
        elseif src.fb and not m.fb and IsPlaceholderName(m.name) then
            m.fb = src.fb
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
        if src.name and src.name ~= "" and not src.fb and (ev.fb or not ev.name or IsPlaceholderName(ev.name)) then
            ev.name = src.name
            ev.fb = nil
        end
        return ev
    end
    ev = {
        t = nowTs,
        key = src.key,
        kind = src.kind,
        npcID = src.npcID,
        name = src.name,
        fb = src.fb,
        token = token,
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
        if removed.token and liveRecentByGuid[removed.token] == removed then liveRecentByGuid[removed.token] = nil end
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

-- Trims a day to the cap. The most valuable cards stay; of the rest the one seen longest ago goes first, so a card
-- that only holds kills (nothing looted, value 0) is not the first to be lost just because it is worth nothing.
-- `keepKey` (the card that was just credited) is never evicted, otherwise a new low-value mob would vanish
-- immediately and its kill would be lost for good.
local KEEP_TOP_VALUE = 50
local function PruneDailyMobs(mobs, keepKey, cap)
    cap = cap or MAX_DAILY_MOBS
    local count = 0
    for _ in pairs(mobs) do
        count = count + 1
    end
    if count <= cap then return nil end
    local list = {}
    for k, m in pairs(mobs) do
        if k ~= keepKey then list[#list + 1] = { key = k, val = m.val or 0, last = m.last or 0 } end
    end
    table.sort(list, function(a, b)
        if a.val ~= b.val then return a.val > b.val end
        return a.last > b.last
    end)
    local candidates = {}
    for i = KEEP_TOP_VALUE + 1, #list do
        candidates[#candidates + 1] = list[i]
    end
    table.sort(candidates, function(a, b)
        if a.last ~= b.last then return a.last < b.last end
        return a.val < b.val
    end)
    local evicted = {}
    for i = 1, math.min(count - cap, #candidates) do
        mobs[candidates[i].key] = nil
        evicted[#evicted + 1] = candidates[i].key
    end
    return evicted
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
    -- View options of the floating window: item order inside a card, zone filter, window opacity and position lock.
    if lt.itemSort ~= "value" and lt.itemSort ~= "count" and lt.itemSort ~= "unit" then lt.itemSort = "value" end
    if type(lt.zone) ~= "string" then lt.zone = "" end
    if lt.alpha ~= 1 and lt.alpha ~= 0.85 and lt.alpha ~= 0.7 and lt.alpha ~= 0.5 then lt.alpha = 1 end
    lt.locked = lt.locked and true or false
    lt.collapsed = lt.collapsed or {}
    lt.live = lt.live or {}
    lt.live.started = lt.live.started or NowEpoch()
    lt.live.mobs = lt.live.mobs or {}
    lt.live.recent = lt.live.recent or {}
    return lt
end

-- Kill-dedup token of a source. Resettable GameObjects use a token TTL, creatures never repeat their GUID.
local function TokenTtl(src) return src.kind == "object" and OBJECT_TOKEN_TTL or nil end

-- Remember the recent creature tokens in the saved variables so a /reload while standing at a corpse does not count
-- the same kill twice.
local function PersistToken(token, src)
    if src.kind == "object" then return end
    local lt = db and db.lootTracker
    if not lt then return end
    local list = lt.seenTokens
    if type(list) ~= "table" then
        list = {}
        lt.seenTokens = list
    end
    list[#list + 1] = token
    if #list > MAX_PERSISTED_TOKENS + 50 then
        local fresh = {}
        for i = #list - MAX_PERSISTED_TOKENS + 1, #list do
            fresh[#fresh + 1] = list[i]
        end
        lt.seenTokens = fresh
    end
end

local function RememberNpcName(src)
    if src.npcID and src.name and not src.fb and CREATURE_KINDS[src.kind] and db then
        db.mobNames = db.mobNames or {}
        db.mobNames[src.npcID] = src.name
    end
end

-- Counts the kill once per corpse in both the daily history and the live tracker.
local function CountKill(dm, lm, token, src)
    local ttl = TokenTtl(src)
    if dm and MarkSeen(dailySeen, token, ttl, src.key) then
        dm.kills = (dm.kills or 0) + 1
        PersistToken(token, src)
    end
    if lm and MarkSeen(liveSeen, token, ttl, src.key) then lm.kills = (lm.kills or 0) + 1 end
end

local function DailyEntry(src, zone, nowTs)
    if not (ns.Ledger and ns.Ledger.EnsureDay) then return nil, nil end
    local d = ns.Ledger.EnsureDay()
    d.mobs = d.mobs or {}
    return EnsureMobEntry(d.mobs, src, zone, nowTs), d.mobs
end

-- Keeps the live tracker at MAX_LIVE_MOBS cards (the daily history has its own cap): the most valuable cards stay,
-- of the rest the one seen longest ago goes first; `keepKey` (the card just credited) is never evicted.
local function PruneLiveMobs(lt, keepKey)
    local evicted = PruneDailyMobs(lt.live.mobs, keepKey, MAX_LIVE_MOBS)
    if evicted and lt.collapsed then
        for _, key in ipairs(evicted) do
            lt.collapsed[key] = nil
        end
    end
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
    ns.Debug("tracker", "item %s x%s credited to a %s source (npc %s), value %d", id, qty, src.kind, src.npcID, value)
    RememberNpcName(src)

    local dm, dmobs = DailyEntry(src, zone, nowTs)
    local lm = EnsureMobEntry(lt.live.mobs, src, zone, nowTs)
    CountKill(dm, lm, token, src)
    if dm then
        AddItemToMob(dm, id, name, quality, qty, value, vendorValue)
        PruneDailyMobs(dmobs, src.key)
    end
    AddItemToMob(lm, id, name, quality, qty, value, vendorValue)
    PruneLiveMobs(lt, src.key)
    local ev = EnsureLiveRecent(token, src, zone, nowTs)
    AddItemToRecent(ev, id, name, quality, qty, value, vendorValue)
    LootTracker.revision = (LootTracker.revision or 0) + 1
end

local function CreditSourceMoney(guid, category, isFromItem, copper, zone)
    if not db or not ns.Setting("trackAlways") then return end
    copper = math.floor((copper or 0) + 0.5)
    if not guid or copper <= 0 then return end
    local lt = EnsureState()
    local src = LootTracker.ResolveSource(guid, category, isFromItem)
    local nowTs = NowEpoch()
    local token = tostring(guid) .. "|" .. src.kind
    ns.Debug("tracker", "money %d credited to a %s source (npc %s)", copper, src.kind, src.npcID)
    RememberNpcName(src)

    local dm, dmobs = DailyEntry(src, zone, nowTs)
    local lm = EnsureMobEntry(lt.live.mobs, src, zone, nowTs)
    CountKill(dm, lm, token, src)
    if dm then
        dm.coin = (dm.coin or 0) + copper
        dm.val = (dm.val or 0) + copper
        dm.vval = (dm.vval or 0) + copper
        PruneDailyMobs(dmobs, src.key)
    end
    lm.coin = (lm.coin or 0) + copper
    lm.val = (lm.val or 0) + copper
    lm.vval = (lm.vval or 0) + copper
    PruneLiveMobs(lt, src.key)
    local ev = EnsureLiveRecent(token, src, zone, nowTs)
    ev.coin = (ev.coin or 0) + copper
    ev.val = (ev.val or 0) + copper
    ev.vval = (ev.vval or 0) + copper
    LootTracker.revision = (LootTracker.revision or 0) + 1
end

-- A creature killed by the player or a group member (PARTY_KILL), counted even if nothing of it is looted, so drop
-- rates per kill are not inflated by empty corpses (important in dungeon groups with personal loot). The same GUID
-- looted later is not counted again because both paths share one token.
function LootTracker.OnPartyKill(attackerGUID, targetGUID)
    if not db or not ns.Setting("trackAlways") then return end
    if not targetGUID or ns.IsSecret(targetGUID) then return end
    local srcType, npcID = ParseGuid(targetGUID)
    if srcType ~= "Creature" or not npcID then return end
    local lt = EnsureState()
    local src = LootTracker.ResolveSource(targetGUID, nil, false)
    if src.kind ~= "mob" then return end
    ns.Debug("tracker", "kill counted: npc %s", npcID)
    local zone = ns.Where and ns.Where() or nil
    local nowTs = NowEpoch()
    local token = tostring(targetGUID) .. "|" .. src.kind
    RememberNpcName(src)
    local dm, dmobs = DailyEntry(src, zone, nowTs)
    local lm = EnsureMobEntry(lt.live.mobs, src, zone, nowTs)
    CountKill(dm, lm, token, src)
    if dm then PruneDailyMobs(dmobs, src.key) end
    PruneLiveMobs(lt, src.key)
    LootTracker.revision = (LootTracker.revision or 0) + 1
    LootTracker.NotifyChanged()
end

-- The UIs coalesce bursts themselves (an AoE loot clears many slots in the same frame); `now` skips that
-- delay after a click.
function LootTracker.NotifyChanged(now)
    if ns.LootTrackerUI and ns.LootTrackerUI.RefreshIfShown then ns.LootTrackerUI.RefreshIfShown(now) end
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown(now) end
end

function LootTracker.RecordItemSources(
    sources,
    category,
    isFromItem,
    id,
    name,
    quality,
    qty,
    unitValue,
    vendorUnit,
    zone
)
    if not db or not ns.Setting("trackAlways") or not sources or #sources == 0 then return end
    local splits = DistributeAmount(sources, qty, false)
    ns.Debug("tracker", "item %s x%s over %d window sources -> %d shares", id, qty, #sources, #splits)
    if #splits == 0 then return end
    for _, sp in ipairs(splits) do
        if sp.amount > 0 then
            CreditSourceItem(
                sp.guid,
                category,
                isFromItem,
                id,
                name,
                quality,
                sp.amount,
                unitValue * sp.amount,
                vendorUnit * sp.amount,
                zone
            )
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
                for _ = 1, i do
                    table.remove(claimedSlotCoins, 1)
                end
                return true
            end
        end
    end
    return false
end

-- In a group the coin slot shows the whole corpse coin while the money event carries only the player's share. The
-- slot was already credited in full, so a smaller amount is taken off the claimed slot instead of being credited
-- again (otherwise the card would show slot + share).
local function AbsorbShareIntoSlotCoin(copper, now)
    if not (IsInGroup and IsInGroup()) then return false end
    PruneClaimedCoins(now)
    for i = 1, #claimedSlotCoins do
        local c = claimedSlotCoins[i]
        if c.amount >= copper then
            c.amount = c.amount - copper
            if c.amount <= 0 then table.remove(claimedSlotCoins, i) end
            return true
        end
    end
    return false
end

-- The opposite order (money event first, slot clears after): the slot only adds what the event did not credit yet.
local function TakeFallbackCoin(copper, now)
    local i = 1
    while i <= #fallbackCoins do
        if (now - (fallbackCoins[i].at or 0)) > SLOT_COIN_WINDOW then
            table.remove(fallbackCoins, i)
        else
            i = i + 1
        end
    end
    for j = 1, #fallbackCoins do
        if fallbackCoins[j].amount == copper then
            table.remove(fallbackCoins, j)
            return 0, true
        end
    end
    -- Only in a group can the event carry less than the slot (the player's share); the largest such entry is the
    -- closest match. Alone, a different amount belongs to another corpse.
    if IsInGroup and IsInGroup() then
        local best
        for j = 1, #fallbackCoins do
            local a = fallbackCoins[j].amount
            if a < copper and (not best or a > fallbackCoins[best].amount) then best = j end
        end
        if best then
            local took = table.remove(fallbackCoins, best).amount
            return copper - took, true
        end
    end
    return copper, false
end

function LootTracker.RecordSlotMoney(sources, copper, category, isFromItem, zone)
    if not db or not ns.Setting("trackAlways") or not sources or #sources == 0 then return end
    copper = math.floor((copper or 0) + 0.5)
    if copper <= 0 then return end
    local now = NowClock()
    PruneClaimedCoins(now)
    local credit, absorbed = TakeFallbackCoin(copper, now)
    if not absorbed then claimedSlotCoins[#claimedSlotCoins + 1] = { amount = copper, at = now } end
    if credit <= 0 then return end

    local splits = DistributeAmount(sources, credit, true)
    for _, sp in ipairs(splits) do
        if sp.amount > 0 then CreditSourceMoney(sp.guid, category, isFromItem, sp.amount, zone) end
    end
    LootTracker.NotifyChanged()
end

-- The not yet cleared money slot of the open loot window that holds exactly `copper` (lowest slot first), or nil.
-- moneySlots: [slot] = { copper, sources } of the loot state; a slot already matched by an earlier event is skipped.
local function MatchMoneySlot(moneySlots, copper)
    if type(moneySlots) ~= "table" then return nil end
    local bestSlot, best
    for slot, entry in pairs(moneySlots) do
        if
            type(slot) == "number"
            and type(entry) == "table"
            and entry.copper == copper
            and not entry.fallbackTaken
            and type(entry.sources) == "table"
            and #entry.sources > 0
            and (not bestSlot or slot < bestSlot)
        then
            bestSlot, best = slot, entry
        end
    end
    return best
end

-- Fallback coin attribution when PLAYER_MONEY / CHAT_MSG_MONEY fires during a loot window
-- without a preceding cleared Money slot (e.g., instant loot or simplified test harness).
-- moneySlots: the loot state's uncleared money slots. A slot of exactly this amount names the corpse that dropped
-- the coin (its sources carry per-source copper); only without one is the coin spread over all window sources.
function LootTracker.OnFallbackLootMoney(category, copper, windowSources, isFromItem, zone, moneySlots)
    if not db or not ns.Setting("trackAlways") then return end
    copper = math.floor((copper or 0) + 0.5)
    if copper <= 0 then return end
    local now = NowClock()
    if ConsumeClaimedCoin(copper, now) then
        ns.Debug("tracker", "coin %d: already credited by its cleared slot", copper)
        return
    end
    if AbsorbShareIntoSlotCoin(copper, now) then
        ns.Debug("tracker", "coin %d: absorbed into the group coin slot already credited", copper)
        return
    end
    local slot = MatchMoneySlot(moneySlots, copper)
    local sources = windowSources
    if slot then
        slot.fallbackTaken = true
        sources = slot.sources
    end
    ns.Debug(
        "tracker",
        "coin %d: no slot credit left, credited from the money event (%s, %d sources)",
        copper,
        slot and "matched an uncleared slot" or "spread over the window sources",
        sources and #sources or 0
    )
    if not sources or #sources == 0 then return end
    fallbackCoins[#fallbackCoins + 1] = { amount = copper, at = now }
    local splits = DistributeAmount(sources, copper, true)
    for _, sp in ipairs(splits) do
        if sp.amount > 0 then CreditSourceMoney(sp.guid, category, isFromItem, sp.amount, zone) end
    end
    LootTracker.NotifyChanged()
end

-- Aggregate mobs from either "live", "today", "all", or daily cutoff ("YYYY-MM-DD").
-- filterKind: "mob" (only killed & looted mobs) or "all" (mobs + skinning/pickpocket/objects/containers).
local aggCache = { map = {}, rev = nil, day = nil }

local function CopySummary(t)
    return {
        totalKills = t.totalKills,
        uniqueMobs = t.uniqueMobs,
        totalValue = t.totalValue,
        totalCoin = t.totalCoin,
        totalVendor = t.totalVendor,
    }
end

local AggregateUncached

-- The result is cached per (scope, filter, cutoff) until the next credit bumps `LootTracker.revision`. Callers get
-- their own list (they sort it in place) but share the card tables, which they must treat as read-only.
function LootTracker.Aggregate(scope, filterKind, cutoffDay)
    local rev = LootTracker.revision or 0
    local lang = ns.L and ns.L.trackerContainer or ""
    local day = (scope ~= "live" and ns.Ledger and ns.Ledger.DayKey and ns.Ledger.DayKey()) or ""
    local ck = tostring(scope) .. "|" .. tostring(filterKind) .. "|" .. tostring(cutoffDay) .. "|" .. day .. "|" .. lang
    -- Entries of an older revision or day can never be hit again (the revision is part of the validity, the day of
    -- the key), so drop them all instead of letting every (scope, cutoff, day) key stay in memory.
    if aggCache.rev ~= rev or (day ~= "" and aggCache.day and aggCache.day ~= day) then aggCache.map = {} end
    aggCache.rev = rev
    if day ~= "" then aggCache.day = day end
    local c = aggCache.map[ck]
    if not c or c.rev ~= rev then
        local list, summary = AggregateUncached(scope, filterKind, cutoffDay)
        c = { rev = rev, list = list, summary = summary }
        aggCache.map[ck] = c
    end
    local out = {}
    for i, m in ipairs(c.list) do
        out[i] = m
    end
    return out, CopySummary(c.summary)
end

AggregateUncached = function(scope, filterKind, cutoffDay)
    local lt = EnsureState()
    if not lt then return {}, { totalKills = 0, uniqueMobs = 0, totalValue = 0, totalCoin = 0, totalVendor = 0 } end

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
                fb = m.fb,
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
        -- A real name wins over a fallback one, whichever day or bucket it comes from.
        if m.name and m.name ~= "" and not m.fb and (dst.fb or dst.name == "?" or IsPlaceholderName(dst.name)) then
            dst.name = m.name
            dst.fb = nil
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
        if m.itemsTrimmed then dst.itemsTrimmed = true end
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
        for _, m in pairs(lt.live.mobs or {}) do
            mergeMob(m)
        end
    else
        local minDay = cutoffDay
        if not minDay and scope == "today" and ns.Ledger and ns.Ledger.DayKey then minDay = ns.Ledger.DayKey() end
        for dayKey, d in pairs(db.daily or {}) do
            if type(dayKey) == "string" and type(d) == "table" and type(d.mobs) == "table" then
                if not minDay or dayKey >= minDay then
                    for _, m in pairs(d.mobs) do
                        mergeMob(m)
                    end
                end
            end
        end
    end

    local list = {}
    local summary = { totalKills = 0, uniqueMobs = 0, totalValue = 0, totalCoin = 0, totalVendor = 0 }
    for _, m in pairs(merged) do
        if m.fb then m.name = LootTracker.DisplayName(m) end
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
-- Leading words that describe an individual (size, age, temper) instead of a family; "Young Wolf" and "Young Boar"
-- must not end up on one card.
local GROUP_STOPWORDS = {
    the = true,
    young = true,
    old = true,
    elder = true,
    ancient = true,
    greater = true,
    lesser = true,
    great = true,
    giant = true,
    little = true,
    small = true,
    large = true,
    dire = true,
    mangy = true,
    rabid = true,
    feral = true,
    wild = true,
    dark = true,
    lost = true,
    angry = true,
    starving = true,
    -- German (deDE) forms, folded to lower case: a young wolf and a young plainstrider are different mobs there too.
    junger = true,
    junge = true,
    junges = true,
    alter = true,
    alte = true,
    altes = true,
    ["älterer"] = true,
    ["ältere"] = true,
    uralter = true,
    uralte = true,
    ["großer"] = true,
    ["große"] = true,
    kleiner = true,
    kleine = true,
    riesiger = true,
    riesige = true,
    wilder = true,
    wilde = true,
    ["räudiger"] = true,
    ["räudige"] = true,
    ["tollwütiger"] = true,
    ["tollwütige"] = true,
    ["wütender"] = true,
    ["wütende"] = true,
    dunkler = true,
    dunkle = true,
    verlorener = true,
    verlorene = true,
    hungriger = true,
    hungrige = true,
    schrecklicher = true,
    schreckliche = true,
}
-- The other languages list theirs in their locale file; mob names follow the client, not the addon setting.
do
    local locale = GetLocale()
    if locale == "esMX" then locale = "esES" end
    for _, word in ipairs(ns.mobAdjectives and ns.mobAdjectives[locale] or {}) do
        GROUP_STOPWORDS[word] = true
    end
end

local function SmartPrefix(name)
    if type(name) ~= "string" then return nil end
    local w1, w2 = name:match("^([%a\128-\255][%a'%-\128-\255]+)%s+([%a\128-\255])")
    if w1 and w2 and #w1 >= 4 and not GROUP_STOPWORDS[LootTracker.FoldText(w1)] then return w1 end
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
                    name = p,
                    badge = counts[gk],
                    kills = 0,
                    coin = 0,
                    val = 0,
                    vval = 0,
                    zone = m.zone,
                    last = m.last or 0,
                    items = {},
                    isSmartGroup = true,
                    variantCount = counts[gk],
                    memberKeys = {},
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
            if m.itemsTrimmed then dst.itemsTrimmed = true end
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
        if type(ev) == "table" and (filterKind ~= "mob" or ev.kind == "mob") then out[#out + 1] = ev end
    end
    return out
end

function LootTracker.ClearLive()
    local lt = EnsureState()
    if not lt then return end
    lt.live = { started = NowEpoch(), mobs = {}, recent = {} }
    lt.collapsed = {}
    ResetSeen(liveSeen)
    wipe(liveRecentByGuid)
    LootTracker.revision = (LootTracker.revision or 0) + 1
    LootTracker.NotifyChanged(true)
end

function LootTracker.RemoveLiveMob(mobKey)
    local lt = EnsureState()
    if not lt or not mobKey then return false end
    if not lt.live.mobs[mobKey] then return false end
    lt.live.mobs[mobKey] = nil
    if lt.collapsed then lt.collapsed[mobKey] = nil end
    -- Forget the corpses of this card too, so looting a remaining slot starts a fresh card and feed entry.
    for token, ev in pairs(liveRecentByGuid) do
        if ev.key == mobKey then liveRecentByGuid[token] = nil end
    end
    for token, key in pairs(liveSeen.keys) do
        if key == mobKey then ForgetSeen(liveSeen, token) end
    end
    local kept = {}
    for _, ev in ipairs(lt.live.recent or {}) do
        if ev.key ~= mobKey then kept[#kept + 1] = ev end
    end
    lt.live.recent = kept
    LootTracker.revision = (LootTracker.revision or 0) + 1
    LootTracker.NotifyChanged(true)
    return true
end

-- View filters of the floating window (search text, zone, item order). They only shape what is shown: the saved
-- data and the aggregate cache stay untouched, and the search text itself is never saved.
LootTracker.search = ""

-- Lua 5.1 lower() only folds ASCII; fold the Latin-1 letters of UTF-8 text too (typing "ÄLTER" finds "Älterer").
function LootTracker.FoldText(text)
    text = tostring(text or ""):lower()
    text = text:gsub("\195([\128-\158])", function(c)
        if c == "\151" then return nil end -- the multiplication sign has no lower-case form
        return "\195" .. string.char(c:byte() + 32)
    end)
    -- Cyrillic capitals (U+0400-042F) -> lower case (U+0430-045F).
    text = text:gsub("\208([\128-\175])", function(c)
        local b = c:byte()
        if b >= 160 then return "\209" .. string.char(b - 32) end -- U+0420-042F
        if b >= 144 then return "\208" .. string.char(b + 32) end -- U+0410-041F
        return "\209" .. string.char(b + 16) -- U+0400-040F
    end)
    return text
end

-- Distinct zones of the cards, sorted by name.
function LootTracker.ZonesOf(list)
    local seen, out = {}, {}
    for _, m in ipairs(list or {}) do
        local z = m.zone
        if type(z) == "string" and z ~= "" and not seen[z] then
            seen[z] = true
            out[#out + 1] = z
        end
    end
    table.sort(out)
    return out
end

local ITEM_ORDER = {
    count = function(a, b)
        if (a.n or 0) ~= (b.n or 0) then return (a.n or 0) > (b.n or 0) end
        return (a.v or 0) > (b.v or 0)
    end,
    unit = function(a, b)
        local ua, ub = (a.v or 0) / math.max(1, a.n or 0), (b.v or 0) / math.max(1, b.n or 0)
        if ua ~= ub then return ua > ub end
        return (a.n or 0) > (b.n or 0)
    end,
}

-- Returns the cards that pass the search and zone filter (item lists narrowed to the matching items when the card
-- name itself does not match, items re-ordered by `itemSort`) and, when a filter is active, a summary of exactly
-- those cards. Cards are copied before they change, because the aggregate cache hands out shared tables.
function LootTracker.ApplyViewFilter(list, search, zone, itemSort)
    local needle = LootTracker.FoldText(search):match("^%s*(.-)%s*$")
    local wantZone = zone
    if zone == "@here" then wantZone = GetRealZoneText and GetRealZoneText() or "" end
    local zoneActive = type(wantZone) == "string" and wantZone ~= ""
    local order = ITEM_ORDER[itemSort]
    if needle == "" and not zoneActive and not order then return list, nil end

    local out = {}
    local summary = { totalKills = 0, uniqueMobs = 0, totalValue = 0, totalCoin = 0, totalVendor = 0 }
    for _, m in ipairs(list) do
        local keep = true
        local card = m
        if zoneActive and m.zone ~= wantZone then keep = false end
        if keep and needle ~= "" and not LootTracker.FoldText(m.name):find(needle, 1, true) then
            local hits = {}
            for _, it in ipairs(m.itemList or {}) do
                if LootTracker.FoldText(it.name):find(needle, 1, true) then hits[#hits + 1] = it end
            end
            if #hits == 0 then
                keep = false
            else
                card = {}
                for k, v in pairs(m) do
                    card[k] = v
                end
                card.itemList = hits
                card.coin = 0 -- the coin tile is not an item match
                -- The header and the summary show the matching items only.
                card.val, card.vval = 0, 0
                for _, it in ipairs(hits) do
                    card.val = card.val + (it.v or 0)
                    card.vval = card.vval + (it.vv or 0)
                end
            end
        end
        if keep then
            if order then
                if card == m then
                    card = {}
                    for k, v in pairs(m) do
                        card[k] = v
                    end
                end
                local sorted = {}
                for i, it in ipairs(card.itemList or {}) do
                    sorted[i] = it
                end
                table.sort(sorted, order)
                card.itemList = sorted
            end
            out[#out + 1] = card
            summary.totalKills = summary.totalKills + (m.kills or 0)
            summary.uniqueMobs = summary.uniqueMobs + 1
            summary.totalValue = summary.totalValue + (card.val or 0)
            summary.totalCoin = summary.totalCoin + (card.coin or 0)
            summary.totalVendor = summary.totalVendor + (card.vval or 0)
        end
    end
    if needle == "" and not zoneActive then return out, nil end
    return out, summary
end

function LootTracker.GetState() return EnsureState() end

-- Merges `src` into `dst` (kills, coin, value and drop tables of one card).
local function MergeCard(dst, src)
    dst.kills = (dst.kills or 0) + (src.kills or 0)
    dst.coin = (dst.coin or 0) + (src.coin or 0)
    dst.val = (dst.val or 0) + (src.val or 0)
    dst.vval = (dst.vval or 0) + (src.vval or 0)
    if (src.last or 0) > (dst.last or 0) then
        dst.last = src.last
        if src.zone then dst.zone = src.zone end
    end
    dst.items = dst.items or {}
    for k, it in pairs(src.items or {}) do
        local d = dst.items[k]
        if not d then
            dst.items[k] = it
        else
            d.n = (d.n or 0) + (it.n or 0)
            d.v = (d.v or 0) + (it.v or 0)
            d.vv = (d.vv or 0) + (it.vv or 0)
        end
    end
end

-- Older versions keyed container cards by their localized name ("container:Container", "container:Behälter"), so
-- switching the language split them. Fold them into the neutral key.
local function MigrateBucket(mobs)
    if type(mobs) ~= "table" then return end
    local stale = {}
    for k, m in pairs(mobs) do
        if type(m) == "table" and m.kind == "container" and k ~= "container:container" then stale[#stale + 1] = k end
    end
    for _, k in ipairs(stale) do
        local m = mobs[k]
        mobs[k] = nil
        local dst = mobs["container:container"]
        if not dst then
            m.key = "container:container"
            m.fb = "trackerContainer"
            mobs["container:container"] = m
        else
            MergeCard(dst, m)
        end
    end
    local c = mobs["container:container"]
    if c then c.fb = c.fb or "trackerContainer" end
end

-- Keeps the `keep` most valuable items of a list/map; returns the survivors (array) and how many were dropped.
local function TopItems(items, keep)
    local arr = {}
    for k, it in pairs(items) do
        if type(it) == "table" then arr[#arr + 1] = { k = k, it = it } end
    end
    table.sort(arr, function(a, b)
        local av, bv = a.it.v or 0, b.it.v or 0
        if av ~= bv then return av > bv end
        local avv, bvv = a.it.vv or 0, b.it.vv or 0
        if avv ~= bvv then return avv > bvv end
        return tostring(a.k) < tostring(b.k)
    end)
    local out = {}
    for i = 1, math.min(keep, #arr) do
        out[#out + 1] = arr[i]
    end
    return out, math.max(0, #arr - keep)
end

-- Old daily cards: items collapse to the top N by value and the card is flagged `itemsTrimmed`.
-- Returns the number of dropped item rows.
function LootTracker.TrimOldDaily(nowTs)
    if not (db and db.daily and ns.Ledger and ns.Ledger.DayKey) then return 0 end
    local cutoff = ns.Ledger.DayKey((nowTs or NowEpoch()) - DAILY_FULL_ITEM_DAYS * 86400)
    local dropped = 0
    for dayKey, d in pairs(db.daily) do
        if type(dayKey) == "string" and dayKey < cutoff and type(d) == "table" and type(d.mobs) == "table" then
            for _, m in pairs(d.mobs) do
                if type(m) == "table" and type(m.items) == "table" then
                    -- Count first: most old mobs hold no more than the limit, and sorting them would only allocate.
                    local count = 0
                    for _, it in pairs(m.items) do
                        if type(it) == "table" then count = count + 1 end
                    end
                    local keepList, extra
                    if count > DAILY_TRIMMED_ITEMS then
                        keepList, extra = TopItems(m.items, DAILY_TRIMMED_ITEMS)
                    end
                    if extra and extra > 0 then
                        local kept = {}
                        for _, e in ipairs(keepList) do
                            kept[e.k] = e.it
                        end
                        m.items = kept
                        m.itemsTrimmed = true
                        dropped = dropped + extra
                    end
                end
            end
        end
    end
    return dropped
end

-- Feed events beyond the newest few keep only the items their row can show.
function LootTracker.TrimOldRecent()
    local lt = db and db.lootTracker
    local list = lt and lt.live and lt.live.recent
    if type(list) ~= "table" then return end
    for i = 1, #list - RECENT_FULL_ITEM_EVENTS do
        local ev = list[i]
        if type(ev) == "table" and type(ev.items) == "table" and #ev.items > RECENT_TRIMMED_ITEMS then
            local keepList = TopItems(ev.items, RECENT_TRIMMED_ITEMS)
            local kept = {}
            for _, e in ipairs(keepList) do
                kept[#kept + 1] = e.it
            end
            ev.items = kept
        end
    end
end

function LootTracker.Init(database)
    db = database
    local lt = EnsureState()
    LootTracker.revision = (LootTracker.revision or 0) + 1
    -- Neutral container keys (see MigrateBucket) and the set of NPCs that actually have cards.
    local used = {}
    local function scan(mobs)
        MigrateBucket(mobs)
        for _, m in pairs(mobs or {}) do
            if type(m) == "table" and type(m.npcID) == "number" then used[m.npcID] = true end
        end
    end
    scan(lt.live.mobs)
    for _, d in pairs(db.daily or {}) do
        if type(d) == "table" then scan(d.mobs) end
    end
    -- Names are only kept for NPCs with a card; older versions stored every creature that was ever hovered.
    for id in pairs(db.mobNames) do
        if not used[id] then db.mobNames[id] = nil end
    end
    for id, name in pairs(db.mobNames) do
        if type(id) == "number" and type(name) == "string" and name ~= "" then npcNames[id] = name end
    end
    -- Corpses seen before a /reload must not be counted twice when looted again.
    ResetSeen(dailySeen)
    ResetSeen(liveSeen)
    wipe(liveRecentByGuid)
    if type(lt.seenTokens) == "table" then
        local hasLive = next(lt.live.mobs) ~= nil
        for _, token in ipairs(lt.seenTokens) do
            if type(token) == "string" then
                MarkSeen(dailySeen, token)
                if hasLive then MarkSeen(liveSeen, token) end
            end
        end
    end
    -- Prune daily mobs older than the retention window.
    if db.daily and ns.Ledger and ns.Ledger.DayKey then
        local cutoff = ns.Ledger.DayKey(NowEpoch() - DAILY_RETENTION_DAYS * 86400)
        for dayKey, d in pairs(db.daily) do
            if type(dayKey) == "string" and type(d) == "table" and type(d.mobs) == "table" then
                if dayKey < cutoff then d.mobs = {} end
            end
        end
    end
    LootTracker.TrimOldDaily()
    while #lt.live.recent > MAX_RECENT do
        table.remove(lt.live.recent, 1)
    end
    PruneLiveMobs(lt, nil)
    LootTracker.TrimOldRecent()
end
