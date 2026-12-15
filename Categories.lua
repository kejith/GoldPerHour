-- Dynamic loot & gathering category registry and multi-signal classifier.
-- Categories only become visible in the HUD, tooltip and dashboard once loot is actually recorded in them.
local _, ns = ...

local CAST_WINDOW = 15 -- seconds between a profession cast and its loot window
local SLOT_ITEM = Enum and Enum.LootSlotType and Enum.LootSlotType.Item or 1

local ITEM_CLASS_TRADEGOODS = Enum and Enum.ItemClass and Enum.ItemClass.Tradegoods or 7
local ITEM_CLASS_GEM = Enum and Enum.ItemClass and Enum.ItemClass.Gem or 3
local ITEM_CLASS_QUEST = Enum and Enum.ItemClass and Enum.ItemClass.Questitem or 12
local SUBCLASS_METAL_STONE = 7
local SUBCLASS_HERB = 9

local HERB_GATHERING = 2366
local MINING_BASE = 2575
local SKINNING_BASE = 8613
local FISHING_BASE = 7620
local DISENCHANT_BASE = 13262
local ENGINEERING_BASE = 49383
local PICKPOCKET_BASE = 921

ns.HERB_GATHERING = HERB_GATHERING
ns.MINING_BASE = MINING_BASE

local HERB_SPELLS = {
    [2366] = true,
    [2368] = true,
    [3570] = true,
    [11993] = true,
    [28695] = true,
    [50300] = true,
}
local MINING_SPELLS = {
    [2575] = true,
    [2576] = true,
    [3564] = true,
    [10248] = true,
    [29354] = true,
    [32606] = true,
    [50310] = true,
}
local SKINNING_SPELLS = {
    [8613] = true,
    [8617] = true,
    [8618] = true,
    [10768] = true,
    [32678] = true,
    [50305] = true,
}
local FISHING_SPELLS = {
    [7620] = true,
    [7731] = true,
    [7732] = true,
    [18248] = true,
    [33095] = true,
    [51294] = true,
}
local ENCHANTING_SPELLS = {
    [13262] = true, -- Disenchant
}
local ENGINEERING_SPELLS = {
    [49383] = true, -- Engineering salvage
    [30427] = true, -- Extract Gas
}
local PICKPOCKET_SPELLS = {
    [921] = true, -- Pick Pocket
}
-- Pick Lock on a lockbox in the bags or on a locked chest. This client has no Prospecting or Milling spells.
local LOCKPICK_SPELLS = {
    [1804] = true, -- Pick Lock (Rogue)
    [6461] = true, -- Pick Lock (lockbox ranks)
    [6463] = true,
}
local LOCKPICK_BASE = 1804

-- Ordered registry of built-in categories.
-- Note: "loot" is kept as the internal key for Overworld loot for full SavedVariables compatibility.
local CATEGORY_LIST = {
    {
        id = "herb",
        group = "profession",
        icon = "Interface\\Icons\\Trade_Herbalism",
        color = { 0.18, 0.60, 0.22 },
    },
    {
        id = "mining",
        group = "profession",
        icon = "Interface\\Icons\\Trade_Mining",
        color = { 0.72, 0.42, 0.20 },
    },
    {
        id = "skinning",
        group = "profession",
        icon = "Interface\\Icons\\INV_Misc_Pelt_Wolf_01",
        color = { 0.68, 0.52, 0.30 },
    },
    {
        id = "fishing",
        group = "profession",
        icon = "Interface\\Icons\\Trade_Fishing",
        color = { 0.20, 0.54, 0.78 },
    },
    {
        id = "enchanting",
        group = "profession",
        icon = "Interface\\Icons\\INV_Enchant_Disenchant",
        color = { 0.65, 0.30, 0.95 },
    },
    {
        id = "engineering",
        group = "profession",
        icon = "Interface\\Icons\\Trade_Engineering",
        color = { 0.78, 0.61, 0.25 },
    },
    {
        id = "pickpocket",
        group = "profession",
        icon = "Interface\\Icons\\INV_Misc_Bag_11",
        color = { 0.85, 0.78, 0.25 },
    },
    {
        id = "lockpicking",
        group = "profession",
        icon = "Interface\\Icons\\INV_Misc_Key_03",
        color = { 0.55, 0.62, 0.70 },
    },
    {
        id = "treasure",
        group = "world",
        icon = "Interface\\Icons\\INV_Box_01",
        color = { 0.83, 0.65, 0.23 },
    },
    {
        id = "opening",
        group = "world",
        icon = "Interface\\Icons\\INV_Misc_Bag_10",
        color = { 0.45, 0.70, 0.62 },
    },
    {
        id = "dungeon",
        group = "world",
        icon = "Interface\\Icons\\INV_Misc_Coin_02",
        color = { 0.52, 0.38, 0.78 },
    },
    {
        id = "raid",
        group = "world",
        icon = "Interface\\Icons\\INV_Misc_Head_Dragon_01",
        color = { 0.85, 0.28, 0.28 },
    },
    {
        id = "loot",
        group = "world",
        icon = "Interface\\Icons\\INV_Misc_Map_01",
        color = { 0.78, 0.55, 0.15 },
    },
}

local CATEGORIES = {}
local CATEGORY_META = {}
for idx, def in ipairs(CATEGORY_LIST) do
    def.order = idx
    CATEGORIES[idx] = def.id
    CATEGORY_META[def.id] = def
end

local FALLBACK_META = {
    group = "world",
    order = 999,
    icon = "Interface\\Icons\\INV_Misc_Bag_08",
    color = { 0.60, 0.60, 0.60 },
}

ns.CATEGORIES = CATEGORIES
ns.CATEGORY_META = CATEGORY_META

function ns.CategoryMeta(category) return CATEGORY_META[category] or FALLBACK_META end

function ns.EnsureCategory(database, category)
    if not database or not category then return end
    database.gold = database.gold or {}
    database.coin = database.coin or {}
    database.items = database.items or {}
    if database.gold[category] == nil then database.gold[category] = 0 end
    if database.coin[category] == nil then database.coin[category] = 0 end
    if database.items[category] == nil then database.items[category] = {} end
end

-- Returns the world/instance loot category for non-profession loot.
function ns.WorldCategory()
    if GetInstanceInfo then
        local _, instanceType = GetInstanceInfo()
        if not ns.IsSecret(instanceType) then
            if instanceType == "party" then return "dungeon" end
            if instanceType == "raid" then return "raid" end
        end
    end
    return "loot"
end

-- Only stores recognized profession casts so unrelated combat/buff/mount casts never wipe the window.
local lastGatherCast = { at = 0, kind = nil }

local BASE_SPELL_KINDS = {
    { HERB_GATHERING, "herb" },
    { MINING_BASE, "mining" },
    { SKINNING_BASE, "skinning" },
    { FISHING_BASE, "fishing" },
    { DISENCHANT_BASE, "enchanting" },
    { ENGINEERING_BASE, "engineering" },
    { PICKPOCKET_BASE, "pickpocket" },
    { LOCKPICK_BASE, "lockpicking" },
}

-- Lazily cached localized spell-name -> gather kind lookup to avoid repeated C_Spell calls on every combat cast.
local baseSpellNames = nil
local baseSpellNamesComplete = false

local baseSpellAttempts, baseSpellNextTry = 0, 0

-- Spell names can be unavailable for a moment after login. Quick retries spaced in time, then at most one pass every two
-- minutes, so an ID this client does not know no longer costs a full lookup pass on every cast.
local function BaseSpellNameMap()
    if baseSpellNamesComplete then return baseSpellNames end
    if not C_Spell or not C_Spell.GetSpellName then return nil end
    baseSpellNames = baseSpellNames or {}
    local now = GetTime and GetTime() or 0
    if now < baseSpellNextTry then return baseSpellNames end
    local allFound = true
    for _, pair in ipairs(BASE_SPELL_KINDS) do
        local name = C_Spell.GetSpellName(pair[1])
        if name and not ns.IsSecret(name) and name ~= "" then
            baseSpellNames[name] = pair[2]
        else
            allFound = false
        end
    end
    baseSpellNamesComplete = allFound
    baseSpellAttempts = baseSpellAttempts + 1
    -- The retry budget is time-based: a login burst of casts cannot use it up. Quick retries (5 s) for the first
    -- dozen passes, then every two minutes.
    baseSpellNextTry = now + (baseSpellAttempts < 12 and 5 or 120)
    return baseSpellNames
end

local function ClassifyGatherSpell(spellID, db)
    if type(spellID) ~= "number" or ns.IsSecret(spellID) then return nil end
    if HERB_SPELLS[spellID] or (db and db.herbSpells and db.herbSpells[spellID]) then return "herb" end
    if MINING_SPELLS[spellID] or (db and db.miningSpells and db.miningSpells[spellID]) then return "mining" end
    if SKINNING_SPELLS[spellID] then return "skinning" end
    if FISHING_SPELLS[spellID] then return "fishing" end
    if ENCHANTING_SPELLS[spellID] then return "enchanting" end
    if ENGINEERING_SPELLS[spellID] then return "engineering" end
    if PICKPOCKET_SPELLS[spellID] then return "pickpocket" end
    if LOCKPICK_SPELLS[spellID] then return "lockpicking" end

    local nameMap = BaseSpellNameMap()
    if nameMap and C_Spell and C_Spell.GetSpellName then
        local castName = C_Spell.GetSpellName(spellID)
        if castName and not ns.IsSecret(castName) then return nameMap[castName] end
    end
    return nil
end

function ns.OnSpellCast(spellID, db)
    local kind = ClassifyGatherSpell(spellID, db)
    if kind then
        lastGatherCast.at = GetTime()
        lastGatherCast.kind = kind
    end
    return kind
end

function ns.OnSpellCastFailed(spellID, db)
    if not lastGatherCast.kind then return end
    if spellID == nil then
        ns.ClearGatherCast()
        return
    end
    local kind = ClassifyGatherSpell(spellID, db)
    if kind and kind == lastGatherCast.kind then ns.ClearGatherCast() end
end

function ns.ClearGatherCast()
    lastGatherCast.kind = nil
    lastGatherCast.at = 0
end

local function AllSourcesMatch(slotCount, expectedPrefix)
    local seen = false
    for slot = 1, slotCount do
        if LootSlotHasItem(slot) then
            local guid = GetLootSourceInfo(slot)
            if not guid or ns.IsSecret(guid) or strsplit("-", guid) ~= expectedPrefix then return false end
            seen = true
        end
    end
    return seen
end

-- Fallback for GameObject nodes whose cast spell ID was not caught:
-- matches TradeGoods/Gem/Quest node loot so World Chests containing equipment stay "treasure".
local function InferGameObjectGather(slotCount)
    if not C_Item or not C_Item.GetItemInfoInstant then return nil end
    local sawItem, sawHerb, sawOre = false, false, false
    for slot = 1, slotCount do
        if GetLootSlotType(slot) == SLOT_ITEM then
            local link = GetLootSlotLink(slot)
            if link and not ns.IsSecret(link) then
                local ok, _, _, _, _, _, classID, subClassID = pcall(C_Item.GetItemInfoInstant, link)
                if not ok or type(classID) ~= "number" then return nil end
                sawItem = true
                if classID == ITEM_CLASS_TRADEGOODS then
                    if subClassID == SUBCLASS_HERB then sawHerb = true end
                    if subClassID == SUBCLASS_METAL_STONE then sawOre = true end
                elseif classID ~= ITEM_CLASS_GEM and classID ~= ITEM_CLASS_QUEST then
                    return nil -- contains gear/consumables/etc. -> chest, not a gather node
                end
            end
        end
    end
    if not sawItem then return nil end
    if sawHerb and not sawOre then return "herb" end
    if sawOre and not sawHerb then return "mining" end
    return nil
end

function ns.ClassifyLoot(slotCount, isFromItem)
    if IsFishingLoot and IsFishingLoot() then return "fishing" end

    local recentKind = (lastGatherCast.kind and (GetTime() - lastGatherCast.at <= CAST_WINDOW)) and lastGatherCast.kind
        or nil
    if recentKind then
        if
            recentKind == "fishing"
            and not AllSourcesMatch(slotCount, "Creature")
            and not AllSourcesMatch(slotCount, "GameObject")
        then
            return "fishing"
        end
        if recentKind == "herb" and AllSourcesMatch(slotCount, "GameObject") then return "herb" end
        if recentKind == "mining" and AllSourcesMatch(slotCount, "GameObject") then return "mining" end
        if recentKind == "skinning" and AllSourcesMatch(slotCount, "Creature") then return "skinning" end
        if recentKind == "enchanting" and (isFromItem or AllSourcesMatch(slotCount, "Item")) then
            return "enchanting"
        end
        if
            recentKind == "engineering"
            and (AllSourcesMatch(slotCount, "Creature") or AllSourcesMatch(slotCount, "GameObject"))
        then
            return "engineering"
        end
        if recentKind == "pickpocket" and AllSourcesMatch(slotCount, "Creature") then return "pickpocket" end
        -- Lockpicking only applies outside instances; a boss chest in a dungeon stays with the dungeon.
        if
            recentKind == "lockpicking"
            and ns.WorldCategory() == "loot"
            and (isFromItem or AllSourcesMatch(slotCount, "Item") or AllSourcesMatch(slotCount, "GameObject"))
        then
            return "lockpicking"
        end
    end

    local worldCat = ns.WorldCategory()

    if AllSourcesMatch(slotCount, "GameObject") then
        local inferred = InferGameObjectGather(slotCount)
        if inferred then return inferred end
        -- Overworld chests & world containers get "treasure"; boss/instance chests belong to the dungeon/raid.
        return worldCat == "loot" and "treasure" or worldCat
    end

    -- Opened items (clams, bags, unpicked lockboxes): their own category outside instances.
    if isFromItem or AllSourcesMatch(slotCount, "Item") then return worldCat == "loot" and "opening" or worldCat end

    return worldCat
end
