-- Dynamic loot & gathering category registry and multi-signal classifier.
-- Categories only become visible in the HUD, tooltip and dashboard once loot is actually recorded in them.
local _, ns = ...

local CAST_WINDOW = 15 -- seconds between a profession cast and its loot window
local SLOT_ITEM = Enum and Enum.LootSlotType and Enum.LootSlotType.Item or 1

local ITEM_CLASS_TRADEGOODS = Enum and Enum.ItemClass and Enum.ItemClass.Tradegoods or 7
local ITEM_CLASS_GEM = Enum and Enum.ItemClass and Enum.ItemClass.Gem or 3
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
    [2366] = true, [2368] = true, [3570] = true, [11993] = true, [28695] = true, [50300] = true,
}
local MINING_SPELLS = {
    [2575] = true, [2576] = true, [3564] = true, [10248] = true, [29354] = true, [32606] = true, [50310] = true,
}
local SKINNING_SPELLS = {
    [8613] = true, [8617] = true, [8618] = true, [10768] = true, [32678] = true, [50305] = true,
}
local FISHING_SPELLS = {
    [7620] = true, [7731] = true, [7732] = true, [18248] = true, [33095] = true, [51294] = true,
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

-- Ordered registry of built-in categories.
-- Note: "loot" is kept as the internal key for Overworld loot for full SavedVariables compatibility.
local CATEGORY_LIST = {
    { id = "herb",        group = "profession", icon = "Interface\\Icons\\Trade_Herbalism",       color = { 0.18, 0.60, 0.22 } },
    { id = "mining",      group = "profession", icon = "Interface\\Icons\\Trade_Mining",          color = { 0.72, 0.42, 0.20 } },
    { id = "skinning",    group = "profession", icon = "Interface\\Icons\\INV_Misc_Pelt_Wolf_01", color = { 0.68, 0.52, 0.30 } },
    { id = "fishing",     group = "profession", icon = "Interface\\Icons\\Trade_Fishing",         color = { 0.20, 0.54, 0.78 } },
    { id = "enchanting",  group = "profession", icon = "Interface\\Icons\\INV_Enchant_Disenchant",color = { 0.65, 0.30, 0.95 } },
    { id = "engineering", group = "profession", icon = "Interface\\Icons\\Trade_Engineering",     color = { 0.78, 0.61, 0.25 } },
    { id = "pickpocket",  group = "profession", icon = "Interface\\Icons\\INV_Misc_Bag_11",       color = { 0.85, 0.78, 0.25 } },
    { id = "treasure",    group = "world",      icon = "Interface\\Icons\\INV_Box_01",            color = { 0.83, 0.65, 0.23 } },
    { id = "dungeon",     group = "world",      icon = "Interface\\Icons\\INV_Misc_Coin_02",      color = { 0.52, 0.38, 0.78 } },
    { id = "raid",        group = "world",      icon = "Interface\\Icons\\INV_Misc_Head_Dragon_01", color = { 0.85, 0.28, 0.28 } },
    { id = "loot",        group = "world",      icon = "Interface\\Icons\\INV_Misc_Map_01",       color = { 0.78, 0.55, 0.15 } },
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

function ns.CategoryMeta(category)
    return CATEGORY_META[category] or FALLBACK_META
end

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

local function SpellMatchesName(spellID, baseSpellID)
    if not C_Spell or not C_Spell.GetSpellName then return false end
    local baseName = C_Spell.GetSpellName(baseSpellID)
    if not baseName or ns.IsSecret(baseName) then return false end
    local castName = C_Spell.GetSpellName(spellID)
    return castName ~= nil and not ns.IsSecret(castName) and castName == baseName
end

local function ClassifyGatherSpell(spellID, db)
    if type(spellID) ~= "number" or ns.IsSecret(spellID) then return nil end
    if HERB_SPELLS[spellID] or (db and db.herbSpells and db.herbSpells[spellID]) or SpellMatchesName(spellID, HERB_GATHERING) then
        return "herb"
    end
    if MINING_SPELLS[spellID] or (db and db.miningSpells and db.miningSpells[spellID]) or SpellMatchesName(spellID, MINING_BASE) then
        return "mining"
    end
    if SKINNING_SPELLS[spellID] or SpellMatchesName(spellID, SKINNING_BASE) then
        return "skinning"
    end
    if FISHING_SPELLS[spellID] or SpellMatchesName(spellID, FISHING_BASE) then
        return "fishing"
    end
    if ENCHANTING_SPELLS[spellID] or SpellMatchesName(spellID, DISENCHANT_BASE) then
        return "enchanting"
    end
    if ENGINEERING_SPELLS[spellID] or SpellMatchesName(spellID, ENGINEERING_BASE) then
        return "engineering"
    end
    if PICKPOCKET_SPELLS[spellID] or SpellMatchesName(spellID, PICKPOCKET_BASE) then
        return "pickpocket"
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
-- only matches pure TradeGoods/Gem node loot so World Chests containing equipment stay "treasure".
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
                elseif classID ~= ITEM_CLASS_GEM then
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

    local recentKind = (lastGatherCast.kind and (GetTime() - lastGatherCast.at <= CAST_WINDOW)) and lastGatherCast.kind or nil
    if recentKind then
        if recentKind == "fishing" then return "fishing" end
        if recentKind == "herb" and AllSourcesMatch(slotCount, "GameObject") then return "herb" end
        if recentKind == "mining" and AllSourcesMatch(slotCount, "GameObject") then return "mining" end
        if recentKind == "skinning" and AllSourcesMatch(slotCount, "Creature") then return "skinning" end
        if recentKind == "enchanting" and (isFromItem or AllSourcesMatch(slotCount, "Item") or slotCount > 0) then
            return "enchanting"
        end
        if recentKind == "engineering" and (AllSourcesMatch(slotCount, "Creature") or AllSourcesMatch(slotCount, "GameObject")) then
            return "engineering"
        end
        if recentKind == "pickpocket" and AllSourcesMatch(slotCount, "Creature") then return "pickpocket" end
    end

    local worldCat = ns.WorldCategory()

    if AllSourcesMatch(slotCount, "GameObject") then
        local inferred = InferGameObjectGather(slotCount)
        if inferred then return inferred end
        -- Overworld chests & world containers get "treasure"; boss/instance chests belong to the dungeon/raid.
        return worldCat == "loot" and "treasure" or worldCat
    end

    if isFromItem or AllSourcesMatch(slotCount, "Item") then
        return worldCat == "loot" and "treasure" or worldCat
    end

    return worldCat
end
