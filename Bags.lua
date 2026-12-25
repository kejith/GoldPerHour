-- Bag summary: free slots in the general bags, the vendor value of gray (poor quality) items and the optional "bags
-- almost full" warning and the look for a disenchanted item. Nothing here touches the loot crediting or the bag growth watches. The scan is cached;
-- BAG_UPDATE_DELAYED invalidates it. The only thing that changes the bags is SellJunk (setting autoSellJunk, off by
-- default), and it leaves the choice of the items to the client.
local _, ns = ...

local Bags = {}
ns.Bags = Bags

Bags.TTL = 10 -- seconds a scan stays valid without a bag event
Bags.TTL_PENDING = 3 -- shorter while item data of a gray item is still loading
Bags.LOW_FREE = 5 -- fewer free slots than this count as "low" (the HUD tooltip row appears)
Bags.WARN_COOLDOWN = 60 -- seconds between two "bags almost full" chat lines
Bags.WARN_HYSTERESIS = 1 -- free slots above the threshold needed to re-arm the warning (stops flapping at the edge)
Bags.WARN_CHOICES = { 0, 2, 3, 5, 10 } -- values of the setting bagWarnSlots (0 = off)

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

---------------------------------------------------------------------------
-- "Bags almost full" warning (setting bagWarnSlots, 0 = off)
---------------------------------------------------------------------------
-- Free and total slots of the general bags without looking at any item: the cheap check that runs on every bag event.
function Bags.FreeCount()
    local free, total = 0, 0
    local C = C_Container
    if not (C and C.GetContainerNumSlots and C.GetContainerNumFreeSlots) then return 0, 0 end
    for bag = 0, LastBag() do
        local okN, slots = pcall(C.GetContainerNumSlots, bag)
        if okN and Plain(slots) and slots > 0 then
            local okF, f, family = pcall(C.GetContainerNumFreeSlots, bag)
            if okF and Plain(f) and (family == nil or family == 0) then
                free = free + f
                total = total + slots
            end
        end
    end
    return free, total
end

-- armed: the last check was above the threshold, so the next drop to it is a new edge. nil = no check yet: the first
-- check only records the state (a login with nearly full bags is no news). lastWarnAt: time of the last chat line.
local warnArmed, lastWarnAt = nil, nil

-- Text of the chat line: "Bags almost full: 2 free slots, gray items worth 3g 20s" (gray part only when there is any).
function Bags.WarnText(free, junkValue)
    local L = ns.L
    local text
    if free <= 0 then
        text = L.bagWarnFull
    elseif free == 1 then
        text = L.bagWarnOne
    else
        text = L.bagWarnLow:format(free)
    end
    if junkValue and junkValue > 0 then text = text .. L.bagWarnJunk:format(ns.Money(junkValue)) end
    return text
end

local function CheckWarn(afterVendor)
    local threshold = tonumber(ns.Setting and ns.Setting("bagWarnSlots")) or 0
    if threshold <= 0 then
        warnArmed = nil -- off: forget the state, so switching it on starts with a fresh baseline
        return false
    end
    local free, total = Bags.FreeCount()
    if total <= 0 then return false end -- bags not loaded yet (login)
    local low = free <= threshold
    if warnArmed == nil then
        warnArmed = not low
        return false
    end
    if not warnArmed then
        -- Re-arm above the threshold plus a margin, or at once after a vendor visit (selling one stack is enough).
        if not low and (afterVendor or free > threshold + Bags.WARN_HYSTERESIS) then warnArmed = true end
        return false
    end
    if not low or afterVendor then return false end
    if MerchantFrame and MerchantFrame.IsShown and MerchantFrame:IsShown() then return false end -- shopping: report after closing
    local now = ns.GameTime()
    if lastWarnAt and now >= lastWarnAt and now - lastWarnAt < Bags.WARN_COOLDOWN then
        return false -- still armed: the next bag event after the cooldown reports it
    end
    warnArmed, lastWarnAt = false, now
    local junk = Bags.Get().junkValue
    ns.Print(Bags.WarnText(free, junk))
    if ns.PlayDropSound then ns.PlayDropSound() end -- honours the existing sound setting and its throttle
    return true
end

-- Called from BAG_UPDATE_DELAYED (after Invalidate) and, with afterVendor, when a merchant window closes. Cheap
-- (a handful of container calls, no item scan) and does nothing while the setting is off. Returns true when it warned.
function Bags.CheckWarn(afterVendor)
    local ok, warned = pcall(CheckWarn, afterVendor)
    if not ok and ns.Debug then ns.Debug("bag", "warn check failed: %s", tostring(warned)) end
    return ok and warned or false
end

-- Test helper: forget the edge state and the cooldown.
function Bags.ResetWarn()
    warnArmed, lastWarnAt = nil, nil
end

---------------------------------------------------------------------------
-- Selling gray items at a merchant (setting autoSellJunk)
---------------------------------------------------------------------------
Bags.SELL_CHECK = 1 -- seconds between two looks at the bags while the client sells
Bags.SELL_CHECKS = 10 -- looks before giving up on further sales
local sellRun = 0 -- a newer merchant visit ends the reporting of the one before
local sellFailSaid = false

-- Reports what really left the bags: the client sells over several moments and may leave items it does not want to
-- sell. Done once nothing changed between two looks (the first sale gets three looks to show up).
local function ReportSale(run, before, last, checks)
    if run ~= sellRun then return end
    local now = Bags.Scan()
    local sold = before.junkItems - now.junkItems
    if checks < Bags.SELL_CHECKS and (now.junkItems ~= last or (sold <= 0 and checks < 3)) then
        C_Timer.After(Bags.SELL_CHECK, function() ReportSale(run, before, now.junkItems, checks + 1) end)
        return
    end
    ns.Debug("bag", "gray items: %d sold after %d looks, %d left", sold, checks, now.junkItems)
    if sold > 0 then
        ns.Print(ns.L.junkSold:format(sold, ns.Money(math.max(0, before.junkValue - now.junkValue))))
    elseif not sellFailSaid then
        sellFailSaid = true
        ns.Print(ns.L.junkNotSold)
    end
end

-- Called when a merchant window opens. Uses the client's own "sell all junk", which respects the bags the player took
-- out of it; no item is ever picked here. Holding Shift skips it once. Returns whether a sale was started.
function Bags.SellJunk()
    if not ns.Setting("autoSellJunk") then return false end
    if IsShiftKeyDown and IsShiftKeyDown() then return false end
    local M = C_MerchantFrame
    if not (M and M.SellAllJunkItems and M.GetNumJunkItems and C_Timer and C_Timer.After) then return false end
    if M.IsSellAllJunkEnabled and not M.IsSellAllJunkEnabled() then return false end
    local count = M.GetNumJunkItems()
    if not Plain(count) or count <= 0 then return false end
    local before = Bags.Scan()
    if before.junkItems <= 0 then return false end
    sellRun = sellRun + 1
    local run = sellRun
    local ok, err = pcall(M.SellAllJunkItems)
    ns.Debug("bag", "sell gray items: client counts %d, bags hold %d, ok=%s %s", count, before.junkItems, ok, err or "")
    C_Timer.After(Bags.SELL_CHECK, function() ReportSale(run, before, before.junkItems, 1) end)
    return ok
end

---------------------------------------------------------------------------
-- Which item a disenchant destroyed
---------------------------------------------------------------------------
Bags.DE_TIMEOUT = 60 -- seconds after the cast to wait for the item to leave the bags
local ITEM_CLASS_WEAPON, ITEM_CLASS_ARMOR = 2, 4
local disenchant = nil -- { before = counts, castGUID, deadline (set once the cast succeeded) }

-- How many of each item that can be disenchanted (green to epic weapons and armor) the bags hold, by item id.
local function GearCounts()
    local C = C_Container
    local instant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
    if not (C and C.GetContainerNumSlots and C.GetContainerItemInfo and instant) then return nil end
    local counts = {}
    for bag = 0, LastBag() do
        local okN, slots = pcall(C.GetContainerNumSlots, bag)
        if okN and Plain(slots) then
            for slot = 1, slots do
                local ok, info = pcall(C.GetContainerItemInfo, bag, slot)
                local link = ok and type(info) == "table" and info.hyperlink
                local quality = link and info.quality
                if link and not ns.IsSecret(link) and Plain(quality) and quality >= 2 and quality <= 4 then
                    local id = ns.ItemIDFromLink(link)
                    local okI, _, _, _, _, _, classID = pcall(instant, link)
                    if id and okI and (classID == ITEM_CLASS_WEAPON or classID == ITEM_CLASS_ARMOR) then
                        counts[id] = (counts[id] or 0) + (Plain(info.stackCount) and info.stackCount or 1)
                    end
                end
            end
        end
    end
    return counts
end

-- Once the cast has succeeded: the one item that is gone from the bags is the disenchanted one. More than one gone
-- says nothing certain, so nothing is reported.
function Bags.CheckDisenchant()
    local d = disenchant
    if not (d and d.deadline) then return nil end
    if ns.GameTime() > d.deadline then
        disenchant = nil
        ns.Debug("bag", "disenchant: no item left the bags in time")
        return nil
    end
    local now = GearCounts()
    if not now then return nil end
    local gone, id = 0, nil
    for itemID, count in pairs(d.before) do
        local less = count - (now[itemID] or 0)
        if less > 0 then
            gone, id = gone + less, itemID
        end
    end
    if gone == 0 then return nil end
    disenchant = nil
    if gone > 1 then
        ns.Debug("bag", "disenchant: %d items left the bags, nothing taken off", gone)
        return nil
    end
    ns.Debug("bag", "disenchant: item %s left the bags", id)
    ns.OnDisenchanted(id)
    return id
end

function Bags.DisenchantStarted(castGUID)
    Bags.CheckDisenchant() -- settle the one before while its item is the only one missing
    local before = GearCounts()
    disenchant = before and { before = before, castGUID = castGUID } or nil
end

function Bags.DisenchantSucceeded(castGUID)
    local d = disenchant
    if not d or (d.castGUID and castGUID and d.castGUID ~= castGUID) then return end
    d.deadline = ns.GameTime() + Bags.DE_TIMEOUT
    Bags.CheckDisenchant()
end

-- A failed second press while the cast runs carries its own castGUID and must not end the first one.
function Bags.DisenchantFailed(castGUID)
    local d = disenchant
    if not d or d.deadline or (d.castGUID and castGUID and d.castGUID ~= castGUID) then return end
    disenchant = nil
end
