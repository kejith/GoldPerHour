-- Bag summary: free slots in the general bags and the vendor value of gray (poor quality) items. Read-only: nothing
-- here touches the loot crediting or the bag growth watches. The scan is cached; BAG_UPDATE_DELAYED invalidates it.
local _, ns = ...

local Bags = {}
ns.Bags = Bags

Bags.TTL = 10 -- seconds a scan stays valid without a bag event
Bags.TTL_PENDING = 3 -- shorter while item data of a gray item is still loading
Bags.LOW_FREE = 5 -- fewer free slots than this count as "low" (the HUD tooltip row appears)

local cache, cachedAt = nil, nil

local function Plain(v) return type(v) == "number" and not ns.IsSecret(v) end

-- Highest bag index: the backpack is 0, the equipped bags follow (4 in Classic).
local function LastBag() return (type(NUM_BAG_SLOTS) == "number" and NUM_BAG_SLOTS) or 4 end

-- Sell price of one item in copper, nil while the item data is not loaded.
local function SellPrice(link)
    if not (link and C_Item and C_Item.GetItemInfo) then return nil end
    local ok, name, _, _, _, _, _, _, _, _, _, sell = pcall(C_Item.GetItemInfo, link)
    if not ok or not name then return nil end
    return Plain(sell) and sell or 0
end

-- Scans all bags once. Returns { free, total, junkValue, junkStacks, junkItems, pending, at }:
-- free/total count only general-purpose bags (an ammo pouch cannot take loot), junk is quality 0 without
-- the "no sell value" flag, pending counts gray stacks whose price was not available yet.
function Bags.Scan()
    local out = { free = 0, total = 0, junkValue = 0, junkStacks = 0, junkItems = 0, pending = 0 }
    local C = C_Container
    if not (C and C.GetContainerNumSlots) then return out end
    for bag = 0, LastBag() do
        local okN, slots = pcall(C.GetContainerNumSlots, bag)
        if okN and Plain(slots) and slots > 0 then
            local okF, free, family = false, 0, 0
            if C.GetContainerNumFreeSlots then
                okF, free, family = pcall(C.GetContainerNumFreeSlots, bag)
            end
            if okF and Plain(free) and (family == nil or family == 0) then
                out.free = out.free + free
                out.total = out.total + slots
            end
            if C.GetContainerItemInfo then
                for slot = 1, slots do
                    local ok, info = pcall(C.GetContainerItemInfo, bag, slot)
                    if ok and type(info) == "table" and info.quality == 0 and not info.hasNoValue then
                        local count = Plain(info.stackCount) and info.stackCount or 1
                        local price = SellPrice(info.hyperlink)
                        if price then
                            if price > 0 then
                                out.junkValue = out.junkValue + price * count
                                out.junkStacks = out.junkStacks + 1
                                out.junkItems = out.junkItems + count
                            end
                        else
                            out.pending = out.pending + 1
                        end
                    end
                end
            end
        end
    end
    return out
end

-- Cached scan: at most one per TTL and after every Invalidate.
function Bags.Get()
    local now = ns.GameTime()
    if
        cache
        and cachedAt
        and now >= cachedAt
        and now - cachedAt < (cache.pending > 0 and Bags.TTL_PENDING or Bags.TTL)
    then
        return cache
    end
    cache, cachedAt = Bags.Scan(), now
    return cache
end

function Bags.Invalidate()
    cache, cachedAt = nil, nil
end

-- True when the HUD tooltip should mention the bags: junk to sell or little room left.
function Bags.NeedsAttention(s) return s ~= nil and s.total > 0 and (s.junkValue > 0 or s.free < Bags.LOW_FREE) end

-- One HUD tooltip row: left label, right text ("12 of 56 free · gray 3g 20s (7)") and whether room is low; nil when
-- there is nothing worth a line.
function Bags.TooltipLine()
    local s = Bags.Get()
    if not Bags.NeedsAttention(s) then return nil end
    local L = ns.L
    local text = L.ttBagsFree:format(s.free, s.total)
    if s.junkValue > 0 then text = text .. " · " .. L.ttBagsJunk:format(ns.Money(s.junkValue), s.junkItems) end
    return L.ttBags, text, s.free < Bags.LOW_FREE
end
