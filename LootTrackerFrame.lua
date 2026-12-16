-- Optional RuneLite-style floating Loot Tracker window (/gph tracker).
-- Displays killed & looted mobs as collapsible cards with an item icon grid, coin tile,
-- kill counts, total gold value, and a live recent-kills feed. Styled with ns.StatsUI.THEME.
local _, ns = ...

local TrackerUI = {}
ns.LootTrackerUI = TrackerUI

local DEFAULT_W, DEFAULT_H = 324, 466
local MIN_W, MIN_H = 316, 306
local MAX_W, MAX_H = 560, 840

local TITLE_H = 30
local SUMMARY_H = 28
local CTRL_ROW_H = 22
local CTRL_H = CTRL_ROW_H * 3 + 9
local FOOT_H = 22

local CARD_HEAD_H = 24
local CARD_GAP = 6
local TILE_SIZE = 30
local TILE_GAP = 4
local GRID_PAD_X = 6
local GRID_PAD_Y = 5
local FEED_ROW_H = 24

local ICON_BAG = "Interface\\Icons\\INV_Misc_Bag_08"
local ICON_COIN = "Interface\\Icons\\INV_Misc_Coin_01"
local ICON_UNKNOWN = "Interface\\Icons\\INV_Misc_QuestionMark"
local feedIconCache = {} -- [itemID] = icon file id; kept out of the saved feed events

local QUALITY_RGB = ns.StatsUI.QUALITY_RGB
local KindTag = ns.StatsUI.KindTag

local db
local frame
local curW, curH = DEFAULT_W, DEFAULT_H
local scrollOffset = 0
local contentHeight = 0

local titleFS, collapseBtn, historyBtn, clearBtn
local summaryFrame, summaryLeft, summaryRight, summaryData
local scopeBtns, filterBtn, viewBtns, sortBtn
local listPanel, scrollFrame, scrollChild, scrollTrack, scrollThumb, emptyFS, footLeft, footRight

-- Controls added later (search, zone, item order, lock, opacity); one table keeps the file-level local count down.
local ctl = {}
local headerPool = {}
local cardBgPool = {}
local tilePool = {}
local feedPool = {}

local function ClampSize(w, h) return ns.StatsUI.ClampWindow(w, h, MIN_W, MIN_H, MAX_W, MAX_H, DEFAULT_W, DEFAULT_H) end

local function SavePlace()
    local lt = ns.LootTracker and ns.LootTracker.GetState()
    if not lt or not frame then return end
    local point, _, relPoint, x, y = frame:GetPoint()
    if point then lt.pos = { point, relPoint, math.floor(x + 0.5), math.floor(y + 0.5) } end
    lt.size = { curW, curH }
end

local function FormatCount(n)
    n = math.floor((n or 0) + 0.5)
    if n >= 100000 then return ("%dk"):format(math.floor(n / 1000)) end
    if n >= 1000 then return ("%.1fk"):format(n / 1000) end
    return tostring(n)
end

local function ViewportHeight()
    local UI = ns.StatsUI
    local pad = UI.PAD
    local top = TITLE_H + SUMMARY_H + CTRL_H + 14
    return math.max(80, curH - top - FOOT_H - pad)
end

local function UpdateScrollbar()
    if not scrollTrack or not scrollThumb or not scrollFrame then return end
    local viewH = ViewportHeight()
    local maxScroll = math.max(0, contentHeight - viewH)
    if scrollOffset > maxScroll then scrollOffset = maxScroll end
    if scrollOffset < 0 then scrollOffset = 0 end
    if scrollFrame.SetVerticalScroll then scrollFrame:SetVerticalScroll(scrollOffset) end
    if maxScroll <= 0 then
        scrollTrack:Hide()
        scrollThumb:Hide()
        return
    end
    scrollTrack:Show()
    scrollThumb:Show()
    local trackH = math.max(24, viewH - 6)
    local thumbH = math.max(24, math.floor(trackH * (viewH / contentHeight)))
    local travel = math.max(1, trackH - thumbH)
    local offset = math.floor(travel * (scrollOffset / maxScroll))
    scrollThumb:SetHeight(thumbH)
    scrollThumb:ClearAllPoints()
    scrollThumb:SetPoint("TOP", scrollTrack, "TOP", 0, -offset)
end

local function ShowMobTooltip(owner, mob)
    local L = ns.L
    local lt = ns.LootTracker.GetState()
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    ns.StatsUI.FillMobTooltip(mob, {
        extended = true,
        hint = (lt and lt.scope == "live") and L.trackerCardHintLive or L.trackerCardHint,
    })
    GameTooltip:Show()
end

local function ShowTileTooltip(owner, tileData)
    local L = ns.L
    local mob = tileData.mob
    local kills = (mob and mob.kills and mob.kills > 0) and mob.kills or 1
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    if tileData.isCoin then
        GameTooltip:SetText(L.coins, 1, 0.82, 0)
        GameTooltip:AddDoubleLine(L.statsTotal, ns.Money(tileData.coin or 0), 0.85, 0.85, 0.85, 1, 1, 1)
        GameTooltip:AddDoubleLine(L.trackerAvgKill, ns.Money((tileData.coin or 0) / kills), 0.85, 0.85, 0.85, 1, 1, 1)
        GameTooltip:Show()
        return
    end
    local it = tileData.item
    if it.id and GameTooltip.SetItemByID then
        GameTooltip:SetItemByID(it.id)
    else
        local q = QUALITY_RGB[it.q or 1] or QUALITY_RGB[1]
        GameTooltip:SetText(it.name or "?", q[1], q[2], q[3])
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine(
        L.trackerDropped,
        ("%dx (%s / %s)"):format(
            it.n or 0,
            (ns.StatsUI.FormatRateN((it.n or 0) / kills, mob and mob.kills)),
            L.trackerKillUnit
        ),
        0.75,
        0.75,
        0.75,
        1,
        1,
        1
    )
    if (it.n or 0) > 1 then
        GameTooltip:AddDoubleLine(L.trackerUnitVal, ns.Money((it.v or 0) / it.n), 0.75, 0.75, 0.75, 1, 1, 1)
    end
    local lowKills = (mob and mob.kills) or 0
    if lowKills < ns.StatsUI.LOW_SAMPLE_KILLS then
        GameTooltip:AddLine(L.trackerLowSample:format(lowKills, ns.StatsUI.LOW_SAMPLE_KILLS), 0.60, 0.60, 0.60, true)
    end
    GameTooltip:AddDoubleLine(L.statsTotal, ns.Money(it.v or 0), 0.75, 0.75, 0.75, 1, 0.82, 0)
    if (it.vv or 0) > 0 then
        GameTooltip:AddDoubleLine(L.vendorGuaranteed, ns.Money(it.vv), 0.75, 0.75, 0.75, 0.66, 0.60, 0.54)
    end
    if it.id and ns.GetItemOverride then
        local ov = ns.GetItemOverride(it.id)
        if ov then
            local ovTxt = ov.mode == "ignore" and L.overrideIgnored
                or ov.mode == "vendor" and L.overrideVendor
                or (ov.mode == "fixed" and L.overrideFixed:format(ns.Money(ov.price or 0)))
                or ""
            if ovTxt ~= "" then GameTooltip:AddDoubleLine(L.prices, ovTxt, 0.75, 0.75, 0.75, 1, 0.75, 0.3) end
        end
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(L.shiftLinkHint, 0.60, 0.60, 0.60)
        GameTooltip:AddLine(L.overrideHint, 0.60, 0.60, 0.60)
        GameTooltip:AddLine(L.overrideFutureHint, 0.60, 0.60, 0.60, true)
    end
    GameTooltip:Show()
end

local function ShowFeedTooltip(owner, ev)
    local L = ns.L
    local UI = ns.StatsUI
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    GameTooltip:SetText(ns.LootTracker.DisplayName(ev), 1, 0.82, 0)
    if ev.zone and ev.zone ~= "" then
        GameTooltip:AddLine(ev.zone .. " · " .. date("%H:%M:%S", ev.t or 0), 0.66, 0.60, 0.54)
    end
    if (ev.coin or 0) > 0 then GameTooltip:AddDoubleLine(L.coins, ns.Money(ev.coin), 0.85, 0.85, 0.85, 1, 1, 1) end
    for _, it in ipairs(ev.items or {}) do
        local qty = (it.n and it.n > 1) and (" x" .. tostring(it.n)) or ""
        GameTooltip:AddDoubleLine(
            UI.ItemText(it.id, it.name, it.q) .. UI.ColorText("a8998a", qty),
            ns.Money(it.v or 0),
            1,
            1,
            1,
            1,
            1,
            1
        )
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine(L.statsTotal, ns.Money(ev.val or 0), 0.85, 0.85, 0.85, 1, 0.82, 0)
    GameTooltip:Show()
end

local function AcquireCardBg(idx)
    local bg = cardBgPool[idx]
    if bg then
        bg:Show()
        return bg
    end
    local UI = ns.StatsUI
    bg = CreateFrame("Frame", nil, scrollChild)
    bg.box = UI.frameBox(bg, UI.THEME.card, UI.THEME.borderSubtle)
    bg:SetFrameLevel((scrollChild:GetFrameLevel() or 1) + 1)
    cardBgPool[idx] = bg
    return bg
end

local function AcquireHeader(idx)
    local btn = headerPool[idx]
    if btn then
        btn:Show()
        return btn
    end
    local UI = ns.StatsUI
    local THEME = UI.THEME
    btn = CreateFrame("Button", nil, scrollChild)
    btn:SetHeight(CARD_HEAD_H)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:SetFrameLevel((scrollChild:GetFrameLevel() or 1) + 2)
    btn.bg = UI.solid(btn, "BACKGROUND", THEME.bar, -2)
    btn.bg:SetAllPoints()
    btn.hl = UI.solid(btn, "HIGHLIGHT", THEME.hover, 1)
    btn.hl:SetAllPoints()
    btn.accent = UI.solid(btn, "ARTWORK", THEME.goldSoft, 1)
    btn.accent:SetPoint("TOPLEFT", 0, 0)
    btn.accent:SetPoint("BOTTOMLEFT", 0, 0)
    btn.accent:SetWidth(2)
    btn.sep = UI.divider(btn, "BOTTOMLEFT", 0, 0, "BOTTOMRIGHT", 0, 0, THEME.line)

    btn.chev = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    btn.chev:SetPoint("LEFT", 6, 0)
    btn.chev:SetWidth(12)
    btn.chev:SetJustifyH("CENTER")
    btn.chev:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])

    btn.valFS = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    btn.valFS:SetPoint("RIGHT", -6, 0)
    btn.valFS:SetJustifyH("RIGHT")
    btn.valFS:SetWordWrap(false)

    btn.nameFS = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    btn.nameFS:SetPoint("LEFT", btn.chev, "RIGHT", 2, 0)
    btn.nameFS:SetPoint("RIGHT", btn.valFS, "LEFT", -6, 0)
    btn.nameFS:SetJustifyH("LEFT")
    btn.nameFS:SetWordWrap(false)

    btn:SetScript("OnClick", function(self, mouseBtn)
        local m = self.mobData
        local lt = ns.LootTracker and ns.LootTracker.GetState()
        if not m or not lt then return end
        if mouseBtn == "RightButton" and lt.scope == "live" then
            -- Removing a card is permanent for the live tracker, so it asks first. On the history scopes a right-click
            -- just expands or collapses the card like a left-click.
            ns.StatsUI.Confirm(ns.L.trackerRemoveConfirm:format(ns.StatsUI.MobTitle(m)), function()
                if m.isSmartGroup then
                    for _, key in ipairs(m.memberKeys or {}) do
                        ns.LootTracker.RemoveLiveMob(key)
                    end
                else
                    ns.LootTracker.RemoveLiveMob(m.key)
                end
            end)
            return
        end
        lt.collapsed[m.key] = not lt.collapsed[m.key] or nil
        TrackerUI.Refresh()
    end)
    btn:SetScript("OnEnter", function(self)
        if self.mobData then ShowMobTooltip(self, self.mobData) end
    end)
    btn:SetScript("OnLeave", function() GameTooltip:Hide() end)

    headerPool[idx] = btn
    return btn
end

local function AcquireTile(idx)
    local tile = tilePool[idx]
    if tile then
        tile:Show()
        return tile
    end
    local UI = ns.StatsUI
    local THEME = UI.THEME
    tile = CreateFrame("Button", nil, scrollChild)
    tile:SetSize(TILE_SIZE, TILE_SIZE)
    tile:SetFrameLevel((scrollChild:GetFrameLevel() or 1) + 3)
    tile.box = UI.frameBox(tile, THEME.panel, THEME.borderSubtle)

    tile.icon = tile:CreateTexture(nil, "ARTWORK")
    tile.icon:SetPoint("TOPLEFT", 2, -2)
    tile.icon:SetPoint("BOTTOMRIGHT", -2, 2)
    tile.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    tile.hl = UI.solid(tile, "HIGHLIGHT", THEME.hover, 2)
    tile.hl:SetAllPoints()

    tile.qtyBg = UI.solid(tile, "OVERLAY", { 0, 0, 0, 0.72 }, 1)
    tile.qtyBg:SetPoint("BOTTOMRIGHT", -1, 1)
    tile.qtyBg:SetHeight(11)
    tile.qtyBg:Hide()

    tile.qtyFS = tile:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
    tile.qtyFS:SetPoint("BOTTOMRIGHT", -2, 2)
    tile.qtyFS:SetJustifyH("RIGHT")
    tile.qtyFS:SetWordWrap(false)

    tile:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    tile:SetScript("OnClick", function(self, btn)
        local td = self.tileData
        if not td or td.isCoin or not td.item or not td.item.id then return end
        local it = td.item
        if btn == "LeftButton" and IsShiftKeyDown and IsShiftKeyDown() then
            ns.InsertItemLink(it.id)
            return
        end
        if
            btn == "RightButton"
            and IsAltKeyDown
            and IsAltKeyDown()
            and ns.StatsUI.CycleItemOverride(it.id, it.name)
        then
            if GameTooltip and GameTooltip:IsOwned(self) then ShowTileTooltip(self, td) end
        end
    end)
    tile:SetScript("OnEnter", function(self)
        if self.tileData then ShowTileTooltip(self, self.tileData) end
    end)
    tile:SetScript("OnLeave", function(self)
        if GameTooltip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
    end)

    tilePool[idx] = tile
    return tile
end

local function AcquireFeedRow(idx)
    local row = feedPool[idx]
    if row then
        row:Show()
        return row
    end
    local UI = ns.StatsUI
    local THEME = UI.THEME
    row = CreateFrame("Button", nil, scrollChild)
    row:SetHeight(FEED_ROW_H)
    row:SetFrameLevel((scrollChild:GetFrameLevel() or 1) + 2)
    row.stripe = UI.solid(row, "BACKGROUND", THEME.stripe, -2)
    row.stripe:SetAllPoints()
    row.hl = UI.solid(row, "HIGHLIGHT", THEME.hover, 1)
    row.hl:SetAllPoints()

    row.timeFS = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.timeFS:SetPoint("LEFT", 6, 0)
    row.timeFS:SetWidth(36)
    row.timeFS:SetJustifyH("LEFT")
    row.timeFS:SetWordWrap(false)

    row.valFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.valFS:SetPoint("RIGHT", -6, 0)
    row.valFS:SetJustifyH("RIGHT")
    row.valFS:SetWordWrap(false)

    row.textFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.textFS:SetPoint("LEFT", row.timeFS, "RIGHT", 4, 0)
    row.textFS:SetPoint("RIGHT", row.valFS, "LEFT", -6, 0)
    row.textFS:SetJustifyH("LEFT")
    row.textFS:SetWordWrap(false)

    row:SetScript("OnEnter", function(self)
        if self.evData then ShowFeedTooltip(self, self.evData) end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)

    feedPool[idx] = row
    return row
end

local function HidePools()
    for _, w in ipairs(cardBgPool) do
        w:Hide()
    end
    for _, w in ipairs(headerPool) do
        w:Hide()
    end
    for _, w in ipairs(tilePool) do
        w:Hide()
    end
    for _, w in ipairs(feedPool) do
        w:Hide()
    end
end

local function SetSummary(summary)
    local L = ns.L
    local UI = ns.StatsUI
    summaryData = summary
    if not summaryLeft or not summaryRight then return end
    local text = L.trackerSummary:format(summary.totalKills or 0, summary.uniqueMobs or 0)
    -- Gold per hour of the live tracker, once there is at least a minute of data to avoid wild early values.
    local lt = ns.LootTracker.GetState()
    if lt and lt.scope == "live" and lt.view ~= "recent" and lt.live and lt.live.started then
        local elapsed = (time and time() or 0) - lt.live.started
        if elapsed >= 60 and (summary.totalValue or 0) > 0 then
            text = text .. " · " .. L.trackerRateFmt:format(UI.ShortMoney((summary.totalValue or 0) / elapsed * 3600))
        end
    end
    summaryLeft:SetText(text)
    summaryRight:SetText(UI.ColorText("ffd100", ns.Money(summary.totalValue or 0)))
end

-- The zone the view really filters by: "@here" follows the player's zone (and filters nothing while the client does not
-- report one), "@none" selects the cards without a zone, anything else is a zone name.
function TrackerUI.EffectiveZone(zone)
    if zone == "@here" then return (GetRealZoneText and GetRealZoneText()) or "" end
    return zone or ""
end

-- A card without a zone: none recorded, or the "?" placeholder stored while the client reported no zone name.
function TrackerUI.NoZone(zone) return type(zone) ~= "string" or zone == "" or zone == "?" end

function TrackerUI.ZoneFilterActive(lt) return TrackerUI.EffectiveZone(lt.zone) ~= "" end

function TrackerUI.ZoneLabel(zone)
    local L = ns.L
    if zone == "@here" then return L.trackerZoneHere end
    if zone == "@none" then return L.trackerZoneNone end
    if zone == "" or zone == nil then return L.trackerZoneAll end
    return zone
end

local ALPHA_STEPS = { 1, 0.85, 0.7, 0.5 }
local ITEM_SORTS = { "value", "count", "unit" }

function TrackerUI.OptionsChanged(lt)
    return TrackerUI.ZoneFilterActive(lt) or lt.itemSort ~= "value" or lt.alpha < 1 or lt.locked and true or false
end

-- One line for the options tooltip: what is set right now.
function TrackerUI.OptionsSummary(lt)
    local L = ns.L
    local itemSort = lt.itemSort == "count" and L.trackerItemSortCount
        or lt.itemSort == "unit" and L.trackerItemSortUnit
        or L.trackerItemSortValue
    local parts = { TrackerUI.ZoneLabel(lt.zone), itemSort, ("%d%%"):format(math.floor(lt.alpha * 100 + 0.5)) }
    if lt.locked then parts[#parts + 1] = L.trackerLocked end
    return table.concat(parts, " · ")
end

-- Entries of the options menu for UI.PopupMenu (the zone and item order sections only matter for the card view).
function TrackerUI.OptionEntries(lt)
    local L = ns.L
    local out = {}
    local function pick(field, value, text, extra)
        local e = {
            text = text,
            checked = lt[field] == value,
            onClick = function()
                lt[field] = value
                if field == "zone" then scrollOffset = 0 end
                TrackerUI.Refresh()
            end,
        }
        for k, v in pairs(extra or {}) do
            e[k] = v
        end
        out[#out + 1] = e
    end
    out[#out + 1] = {
        text = lt.locked and L.trackerUnlock or L.trackerLock,
        checked = lt.locked and true or false,
        onClick = function()
            lt.locked = not lt.locked
            TrackerUI.Refresh()
        end,
    }
    out[#out + 1] = { text = L.trackerOpacity, header = true }
    for _, a in ipairs(ALPHA_STEPS) do
        pick("alpha", a, ("%d%%"):format(math.floor(a * 100 + 0.5)))
    end
    if lt.view == "grouped" then
        out[#out + 1] = { text = L.trackerItemSortTitle, header = true }
        for _, v in ipairs(ITEM_SORTS) do
            pick(
                "itemSort",
                v,
                v == "count" and L.trackerItemSortCount
                    or v == "unit" and L.trackerItemSortUnit
                    or L.trackerItemSortValue
            )
        end
        -- The zone list comes last: it is the only part that grows (and scrolls).
        out[#out + 1] = { text = L.trackerZoneTitle, header = true }
        pick("zone", "", L.trackerZoneAll)
        local here = TrackerUI.EffectiveZone("@here") ~= ""
        pick("zone", "@here", here and L.trackerZoneHere or L.trackerZoneHereUnknown, { disabled = not here })
        for _, z in ipairs(TrackerUI.zones or {}) do
            pick("zone", z, z)
        end
        if TrackerUI.hasNoZone then pick("zone", "@none", L.trackerZoneNone) end
    end
    return out
end

local function SyncControls(lt, mobs)
    local L = ns.L
    if scopeBtns then
        for _, b in ipairs(scopeBtns) do
            b.label:SetText(L[b.labelKey] or b.key)
            -- The feed always shows the live kills, so Live is the highlighted scope there.
            b:setActive(((lt.view == "recent") and "live" or lt.scope) == b.key)
        end
    end
    if filterBtn then
        filterBtn.label:SetText(lt.filter == "mob" and L.trackerFilterMobs or L.trackerFilterAll)
        filterBtn:setActive(lt.filter == "all")
    end
    if viewBtns then
        for _, b in ipairs(viewBtns) do
            b.label:SetText(L[b.labelKey] or b.key)
            b:setActive(lt.view == b.key)
        end
    end
    if sortBtn then
        local sLbl = lt.sort == "value" and L.trackerSortGold
            or lt.sort == "kills" and L.trackerSortKills
            or L.trackerSortRecent
        sortBtn.label:SetText(sLbl)
        sortBtn:SetShown(lt.view == "grouped")
    end
    if clearBtn then clearBtn:SetShown(lt.scope == "live") end
    if ctl.cogBtn then
        -- Lit while any option of the menu differs from its default (a "here" filter only counts once it resolves).
        ctl.cogBtn:setActive(TrackerUI.OptionsChanged(lt))
    end
    if ctl.searchPlaceholder then ctl.searchPlaceholder:SetText(L.trackerSearch) end
    if frame then
        frame:SetAlpha(lt.alpha)
        if frame.grip then frame.grip:SetShown(not lt.locked) end
    end
    if collapseBtn then
        local anyExpanded = false
        for _, m in ipairs(mobs or {}) do
            if not lt.collapsed[m.key] then
                anyExpanded = true
                break
            end
        end
        collapseBtn.anyExpanded = anyExpanded
        collapseBtn.label:SetText(anyExpanded and "-" or "+")
        collapseBtn:SetShown(lt.view == "grouped")
    end
end

-- The cards Refresh renders (also used by the collapse-all button, which needs the same keys).
local function GetCards(lt)
    local effectiveScope = (lt.view == "recent") and "live" or lt.scope
    local mobs, summary = ns.LootTracker.Aggregate(effectiveScope, lt.filter)
    if lt.smartGroup and lt.view ~= "recent" and ns.LootTracker.SmartGroupMobs then
        mobs = ns.LootTracker.SmartGroupMobs(mobs)
    end
    -- The options menu offers the zones of the unfiltered cards (and "no zone" when some card has none).
    TrackerUI.zones = {}
    for _, z in ipairs(ns.LootTracker.ZonesOf(mobs)) do
        if not TrackerUI.NoZone(z) then TrackerUI.zones[#TrackerUI.zones + 1] = z end
    end
    TrackerUI.hasNoZone = false
    for _, m in ipairs(mobs) do
        if TrackerUI.NoZone(m.zone) then
            TrackerUI.hasNoZone = true
            break
        end
    end
    -- The feed filters its own rows by the search text; zone and search never narrow its summary.
    if lt.view == "recent" then return mobs, summary end
    local zone = lt.zone
    if zone ~= "" and zone ~= "@here" and #mobs > 0 then
        local known = (zone == "@none") and TrackerUI.hasNoZone
        for _, z in ipairs(TrackerUI.zones) do
            if z == zone then known = true end
        end
        if not known then -- a zone without cards in this scope would show nothing
            lt.zone = ""
            zone = ""
        end
    end
    local noZone = zone == "@none"
    if noZone then
        local only = {}
        for _, m in ipairs(mobs) do
            if TrackerUI.NoZone(m.zone) then only[#only + 1] = m end
        end
        mobs, zone = only, ""
    end
    local shown, filteredSummary = ns.LootTracker.ApplyViewFilter(mobs, ns.LootTracker.search, zone, lt.itemSort)
    if filteredSummary then
        summary = filteredSummary
    elseif noZone then
        summary = { totalKills = 0, uniqueMobs = #shown, totalValue = 0, totalCoin = 0, totalVendor = 0 }
        for _, m in ipairs(shown) do
            summary.totalKills = summary.totalKills + (m.kills or 0)
            summary.totalValue = summary.totalValue + (m.val or 0)
            summary.totalCoin = summary.totalCoin + (m.coin or 0)
            summary.totalVendor = summary.totalVendor + (m.vval or 0)
        end
    end
    ns.LootTracker.SortMobs(shown, lt.sort)
    return shown, summary
end

local function RenderGrouped(lt, mobs, innerW)
    local UI = ns.StatsUI
    local THEME = UI.THEME
    local cols = math.max(1, math.floor((innerW - GRID_PAD_X * 2 + TILE_GAP) / (TILE_SIZE + TILE_GAP)))
    local y = 4
    local tileIdx = 0

    for i, mob in ipairs(mobs) do
        local isCollapsed = lt.collapsed[mob.key] and true or false
        local nTiles = ((mob.coin or 0) > 0 and 1 or 0) + #(mob.itemList or {})

        local gridRows = (not isCollapsed and nTiles > 0) and math.ceil(nTiles / cols) or 0
        local bodyH = gridRows > 0 and (GRID_PAD_Y * 2 + gridRows * TILE_SIZE + (gridRows - 1) * TILE_GAP) or 0
        local cardH = CARD_HEAD_H + bodyH

        local cardBg = AcquireCardBg(i)
        cardBg:ClearAllPoints()
        cardBg:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 2, -y)
        cardBg:SetSize(innerW - 4, cardH)

        local head = AcquireHeader(i)
        head.mobData = mob
        head:ClearAllPoints()
        head:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 3, -(y + 1))
        head:SetSize(innerW - 6, CARD_HEAD_H - 1)
        head.chev:SetText(isCollapsed and ">" or "v")
        head.sep:SetShown(bodyH > 0)

        local tag = KindTag(mob.kind)
        local displayName = UI.MobTitle(mob)
        if tag then displayName = displayName .. " " .. UI.ColorText("66b8ff", "[" .. tag .. "]") end
        local killBadge = " " .. UI.ColorText("d4a63b", "x" .. tostring(mob.kills or 0))
        head.nameFS:SetText(UI.ColorText("f1eadd", displayName) .. killBadge)
        head.valFS:SetText(ns.Money(mob.val or 0))

        if not isCollapsed and nTiles > 0 then
            local gridTop = y + CARD_HEAD_H + GRID_PAD_Y
            local hasCoin = (mob.coin or 0) > 0
            for tIdx = 1, nTiles do
                tileIdx = tileIdx + 1
                local tile = AcquireTile(tileIdx)
                -- The data table belongs to the pooled tile and is refilled, so a refresh allocates nothing.
                local td = rawget(tile, "td")
                if not td then
                    td = {}
                    rawset(tile, "td", td)
                end
                td.mob = mob
                if hasCoin and tIdx == 1 then
                    td.isCoin, td.coin, td.item = true, mob.coin, nil
                else
                    td.isCoin, td.coin = false, nil
                    td.item = mob.itemList[tIdx - (hasCoin and 1 or 0)]
                end
                tile.tileData = td
                local col = (tIdx - 1) % cols
                local row = math.floor((tIdx - 1) / cols)
                local tx = 3 + GRID_PAD_X + col * (TILE_SIZE + TILE_GAP)
                local ty = gridTop + row * (TILE_SIZE + TILE_GAP)
                tile:ClearAllPoints()
                tile:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", tx, -ty)

                if td.isCoin then
                    tile.icon:SetTexture(ICON_COIN)
                    tile.box:setBorder(THEME.goldSoft)
                    local lbl = UI.ShortMoney(td.coin)
                    tile.qtyFS:SetText(UI.ColorText("ffd100", lbl))
                    tile.qtyBg:SetWidth(math.min(TILE_SIZE - 2, math.max(14, #lbl * 6 + 4)))
                    tile.qtyBg:Show()
                else
                    local it = td.item
                    -- Aggregated items are rebuilt on every data change, so the resolved icon is cached on them.
                    local tex = it.icon
                    if not tex then
                        tex = (it.id and C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(it.id))
                            or ICON_UNKNOWN
                        it.icon = tex
                    end
                    tile.icon:SetTexture(tex)
                    tile.box:setBorder(QUALITY_RGB[it.q or 1] or THEME.borderSubtle)
                    if (it.n or 0) > 1 then
                        local lbl = FormatCount(it.n)
                        tile.qtyFS:SetText(UI.ColorText("ffffff", lbl))
                        tile.qtyBg:SetWidth(math.min(TILE_SIZE - 2, math.max(12, #lbl * 6 + 4)))
                        tile.qtyBg:Show()
                    else
                        tile.qtyFS:SetText("")
                        tile.qtyBg:Hide()
                    end
                end
            end
        end

        y = y + cardH + CARD_GAP
    end

    TrackerUI.lastTiles = tileIdx
    return y
end

local function RenderFeed(events, innerW)
    local UI = ns.StatsUI
    local y = 2
    for i, ev in ipairs(events) do
        local row = AcquireFeedRow(i)
        row.evData = ev
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 2, -y)
        row:SetSize(innerW - 4, FEED_ROW_H)
        row.stripe:SetShown((i % 2) == 0)
        row.timeFS:SetText(date("%H:%M", ev.t or 0))

        local icons = ""
        if (ev.coin or 0) > 0 then icons = icons .. ("|T%s:13:13:0:0:64:64:4:60:4:60|t"):format(ICON_COIN) end
        local shownIcons = 0
        for _, it in ipairs(ev.items or {}) do
            if shownIcons >= 4 then break end
            -- Cached outside the saved feed events, and the "?" fallback not at all, so a texture that was not
            -- loaded yet is asked for again on the next redraw.
            local tex = it.id and feedIconCache[it.id]
            if not tex then
                tex = it.id and C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(it.id)
                if tex then
                    feedIconCache[it.id] = tex
                else
                    tex = it.icon or ICON_UNKNOWN
                end
            end
            icons = icons .. ("|T%s:13:13:0:0:64:64:4:60:4:60|t"):format(tostring(tex))
            shownIcons = shownIcons + 1
        end
        local extra = (#(ev.items or {}) > 4) and UI.ColorText("a8998a", "+" .. tostring(#ev.items - 4)) or ""
        local nameTxt = UI.ColorText("f1eadd", ns.LootTracker.DisplayName(ev))
        row.textFS:SetText(nameTxt .. (icons ~= "" and ("  " .. icons .. extra) or ""))
        row.valFS:SetText(ns.Money(ev.val or 0))
        y = y + FEED_ROW_H
    end
    return y + 4
end

local function BuildGrip(parent)
    local UI = ns.StatsUI
    local THEME = UI.THEME
    local grip = CreateFrame("Button", nil, parent)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -2, 2)
    grip:SetFrameLevel((parent:GetFrameLevel() or 1) + 5)
    local lines = {}
    for i = 0, 2 do
        local ln = grip:CreateLine(nil, "OVERLAY")
        ln:SetThickness(1.2)
        ln:SetStartPoint("BOTTOMLEFT", grip, 3 + i * 4, 2)
        ln:SetEndPoint("TOPRIGHT", grip, -2, -(3 + i * 4))
        ln:SetColorTexture(THEME.border[1], THEME.border[2], THEME.border[3], 0.9)
        lines[#lines + 1] = ln
    end
    grip:SetScript("OnEnter", function(self)
        for _, ln in ipairs(lines) do
            ln:SetColorTexture(THEME.gold[1], THEME.gold[2], THEME.gold[3], 1)
        end
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText(ns.L.resizeTip, 0.85, 0.85, 0.85)
        GameTooltip:Show()
    end)
    grip:SetScript("OnLeave", function()
        for _, ln in ipairs(lines) do
            ln:SetColorTexture(THEME.border[1], THEME.border[2], THEME.border[3], 0.9)
        end
        GameTooltip:Hide()
    end)
    parent.grip = grip
    grip:SetScript("OnMouseDown", function(_, button)
        local state = ns.LootTracker.GetState()
        if state and state.locked then return end
        if button == "RightButton" then
            curW, curH = DEFAULT_W, DEFAULT_H
            frame:SetSize(curW, curH)
            SavePlace()
            TrackerUI.Refresh()
            return
        end
        if button == "LeftButton" and frame.StartSizing then
            frame.sizing = true
            frame:StartSizing("BOTTOMRIGHT")
        end
    end)
    grip:SetScript("OnMouseUp", function(_, button)
        if button == "LeftButton" and frame.StopMovingOrSizing then
            frame.sizing = false
            frame:StopMovingOrSizing()
            curW, curH = ClampSize(frame:GetWidth(), frame:GetHeight())
            frame:SetSize(curW, curH)
            SavePlace()
            TrackerUI.Refresh()
        end
    end)
    -- A lost mouse-up (alt-tab, window hidden mid-drag) must not leave the tracker stuck in sizing mode, where every
    -- refresh is skipped.
    local function endSizing()
        if frame.sizing then
            frame.sizing = false
            if frame.StopMovingOrSizing then frame:StopMovingOrSizing() end
        end
    end
    grip:SetScript("OnHide", endSizing)
    frame:SetScript("OnHide", function()
        endSizing()
        if ns.StatsUI and ns.StatsUI.PopupMenu then ns.StatsUI.PopupMenu.Close() end
    end)
end

local function BuildFrame()
    if frame then return end
    local L = ns.L
    local UI = ns.StatsUI
    local THEME, PAD = UI.THEME, UI.PAD
    local lt = ns.LootTracker and ns.LootTracker.GetState()
    if lt and type(lt.size) == "table" then
        curW, curH = ClampSize(lt.size[1], lt.size[2])
    end

    frame = CreateFrame("Frame", "GoldPerHourLootTrackerFrame", UIParent)
    -- Deliberately not in UISpecialFrames: Escape (closing a bag, the map ...) must not hide a floating tracker.
    frame.sizing = false
    frame:SetSize(curW, curH)
    frame:SetFrameStrata("MEDIUM")
    frame:SetToplevel(true)
    frame:SetMovable(true)
    frame:SetResizable(true)
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    if frame.SetResizeBounds then
        frame:SetResizeBounds(MIN_W, MIN_H, MAX_W, MAX_H)
    elseif frame.SetMinResize then
        frame:SetMinResize(MIN_W, MIN_H)
        frame:SetMaxResize(MAX_W, MAX_H)
    end
    if lt and type(lt.pos) == "table" then
        frame:SetPoint(lt.pos[1], UIParent, lt.pos[2], lt.pos[3], lt.pos[4])
    else
        frame:SetPoint("RIGHT", UIParent, "RIGHT", -24, 40)
    end
    frame:Hide()

    -- Outer shadow + main border & background
    local outer = UI.frameBox(frame, nil, THEME.outerShadow, -1)
    frame.outer = outer
    frame.box = UI.frameBox(frame, THEME.bg, THEME.border, 0)

    -- Title bar
    local titleBar = CreateFrame("Frame", nil, frame)
    titleBar:SetPoint("TOPLEFT", 1, -1)
    titleBar:SetPoint("TOPRIGHT", -1, -1)
    titleBar:SetHeight(TITLE_H)
    titleBar:EnableMouse(true)
    titleBar:RegisterForDrag("LeftButton")
    titleBar:SetScript("OnDragStart", function()
        local state = ns.LootTracker.GetState()
        if state and state.locked then return end
        frame:StartMoving()
    end)
    titleBar:SetScript("OnDragStop", function()
        frame:StopMovingOrSizing()
        SavePlace()
    end)
    UI.solid(titleBar, "BACKGROUND", THEME.bar, -4):SetAllPoints()
    UI.divider(titleBar, "BOTTOMLEFT", 0, 0, "BOTTOMRIGHT", 0, 0, THEME.border)

    local logo = titleBar:CreateTexture(nil, "ARTWORK")
    logo:SetSize(16, 16)
    logo:SetPoint("LEFT", 8, 0)
    logo:SetTexture(ICON_BAG)
    logo:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    local closeBtn = UI.flatButton(titleBar, "ghost")
    closeBtn:SetSize(20, 20)
    closeBtn:SetPoint("RIGHT", -6, 0)
    closeBtn.label:SetText("×")
    closeBtn:SetScript("OnClick", function() TrackerUI.Hide() end)
    closeBtn:SetScript("OnEnter", function(self)
        self.box:setBg(THEME.closeHover)
        self.box:setBorder(THEME.borderHi)
    end)
    closeBtn:SetScript("OnLeave", function(self) self:paint() end)

    clearBtn = UI.flatButton(titleBar, "ghost")
    clearBtn:SetSize(22, 20)
    clearBtn:SetPoint("RIGHT", closeBtn, "LEFT", -3, 0)
    clearBtn.label:SetText("")
    local clearIcon = clearBtn:CreateTexture(nil, "ARTWORK")
    clearIcon:SetSize(13, 13)
    clearIcon:SetPoint("CENTER")
    clearIcon:SetTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Up")
    clearBtn:SetScript("OnClick", function()
        if StaticPopup_Show then
            StaticPopup_Show("GOLDPERHOUR_CLEAR_TRACKER")
        elseif ns.LootTracker then
            ns.LootTracker.ClearLive()
        end
    end)
    clearBtn:SetScript("OnEnter", function(self)
        self.hovered = true
        self:paint()
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(L.trackerClear, 1, 0.82, 0)
        GameTooltip:AddLine(L.trackerClearTip, 0.85, 0.85, 0.85, true)
        GameTooltip:Show()
    end)
    clearBtn:SetScript("OnLeave", function(self)
        self.hovered = false
        self:paint()
        GameTooltip:Hide()
    end)

    historyBtn = UI.flatButton(titleBar, "ghost")
    historyBtn:SetSize(22, 20)
    historyBtn:SetPoint("RIGHT", clearBtn, "LEFT", -3, 0)
    historyBtn.label:SetText("")
    local histIcon = historyBtn:CreateTexture(nil, "ARTWORK")
    histIcon:SetSize(13, 13)
    histIcon:SetPoint("CENTER")
    histIcon:SetTexture("Interface\\Icons\\INV_Misc_Note_01")
    histIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    historyBtn:SetScript("OnClick", function()
        if ns.Stats then ns.Stats.Show("loot", "mobs") end
    end)
    historyBtn:SetScript("OnEnter", function(self)
        self.hovered = true
        self:paint()
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(L.trackerHistoryBtn, 1, 0.82, 0)
        GameTooltip:AddLine(L.trackerHistoryTip, 0.85, 0.85, 0.85, true)
        GameTooltip:Show()
    end)
    historyBtn:SetScript("OnLeave", function(self)
        self.hovered = false
        self:paint()
        GameTooltip:Hide()
    end)

    collapseBtn = UI.flatButton(titleBar, "ghost")
    collapseBtn:SetSize(20, 20)
    collapseBtn:SetPoint("RIGHT", historyBtn, "LEFT", -3, 0)
    collapseBtn.label:SetText("-")
    collapseBtn:SetScript("OnClick", function(self)
        local state = ns.LootTracker and ns.LootTracker.GetState()
        if not state then return end
        -- Collect the same card keys Refresh renders, including smart-group cards.
        local mobs = GetCards(state)
        if self.anyExpanded then
            for _, m in ipairs(mobs) do
                state.collapsed[m.key] = true
            end
        else
            wipe(state.collapsed)
        end
        TrackerUI.Refresh()
    end)
    collapseBtn:SetScript("OnEnter", function(self)
        self.hovered = true
        self:paint()
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(self.anyExpanded and L.trackerCollapseAll or L.trackerExpandAll, 1, 0.82, 0)
        GameTooltip:Show()
    end)
    collapseBtn:SetScript("OnLeave", function(self)
        self.hovered = false
        self:paint()
        GameTooltip:Hide()
    end)

    -- One options button: zone filter, item order, window opacity and position lock.
    ctl.cogBtn = UI.flatButton(titleBar, "ghost")
    ctl.cogBtn:SetSize(22, 20)
    ctl.cogBtn:SetPoint("RIGHT", collapseBtn, "LEFT", -3, 0)
    ctl.cogBtn.label:SetText("")
    ctl.cogBtn.icon = ctl.cogBtn:CreateTexture(nil, "ARTWORK")
    ctl.cogBtn.icon:SetSize(14, 14)
    ctl.cogBtn.icon:SetPoint("CENTER")
    ctl.cogBtn.icon:SetTexture("Interface\\Buttons\\UI-OptionsButton")
    ctl.cogBtn:SetScript("OnClick", function(self)
        local state = ns.LootTracker.GetState()
        if not state then return end
        UI.PopupMenu.Open(self, TrackerUI.OptionEntries(state), { alignRight = true, width = 150 })
    end)
    ctl.cogBtn:SetScript("OnEnter", function(self)
        self.hovered = true
        self:paint()
        local state = ns.LootTracker.GetState()
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(L.trackerOptions, 1, 0.82, 0)
        GameTooltip:AddLine(L.trackerOptionsTip, 0.85, 0.85, 0.85, true)
        if state then GameTooltip:AddLine(TrackerUI.OptionsSummary(state), 0.66, 0.60, 0.54, true) end
        GameTooltip:Show()
    end)
    ctl.cogBtn:SetScript("OnLeave", function(self)
        self.hovered = false
        self:paint()
        GameTooltip:Hide()
    end)

    titleFS = titleBar:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleFS:SetPoint("LEFT", logo, "RIGHT", 6, 0)
    titleFS:SetPoint("RIGHT", ctl.cogBtn, "LEFT", -6, 0)
    titleFS:SetJustifyH("LEFT")
    titleFS:SetWordWrap(false)
    titleFS:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
    titleFS:SetText(L.trackerTitle)

    -- Summary strip
    summaryFrame = CreateFrame("Frame", nil, frame)
    summaryFrame:SetPoint("TOPLEFT", 8, -(TITLE_H + 5))
    summaryFrame:SetPoint("TOPRIGHT", -8, -(TITLE_H + 5))
    summaryFrame:SetHeight(SUMMARY_H)
    summaryFrame:EnableMouse(true)
    summaryFrame.box = UI.frameBox(summaryFrame, THEME.card, THEME.borderSubtle)
    local sumAccent = UI.solid(summaryFrame, "ARTWORK", THEME.goldSoft, 1)
    sumAccent:SetPoint("TOPLEFT", 1, -1)
    sumAccent:SetPoint("BOTTOMLEFT", 1, 1)
    sumAccent:SetWidth(2)

    summaryRight = summaryFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    summaryRight:SetPoint("RIGHT", -8, 0)
    summaryRight:SetJustifyH("RIGHT")
    summaryRight:SetWordWrap(false)

    summaryLeft = summaryFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    local killsHelp = UI.HelpIcon(
        summaryFrame,
        function() return ns.L.trackerKills end,
        function() return ns.L.trackerKillsHelp end
    )
    killsHelp:SetPoint("LEFT", 8, 0)
    summaryLeft:SetPoint("LEFT", killsHelp, "RIGHT", 4, 0)
    summaryLeft:SetPoint("RIGHT", summaryRight, "LEFT", -6, 0)
    summaryLeft:SetJustifyH("LEFT")
    summaryLeft:SetWordWrap(false)
    summaryLeft:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])

    summaryFrame:SetScript("OnEnter", function(self)
        local s = summaryData
        if not s then return end
        local loc = ns.L
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(loc.trackerTitle, 1, 0.82, 0)
        GameTooltip:AddDoubleLine(loc.trackerKills, tostring(s.totalKills or 0), 0.75, 0.75, 0.75, 1, 1, 1)
        GameTooltip:AddDoubleLine(loc.trackerUniqueMobs, tostring(s.uniqueMobs or 0), 0.75, 0.75, 0.75, 1, 1, 1)
        GameTooltip:AddDoubleLine(loc.statsTotal, ns.Money(s.totalValue or 0), 0.75, 0.75, 0.75, 1, 0.82, 0)
        GameTooltip:AddDoubleLine(loc.coins, ns.Money(s.totalCoin or 0), 0.75, 0.75, 0.75, 1, 1, 1)
        GameTooltip:AddDoubleLine(
            loc.trackerItemsVal,
            ns.Money(math.max(0, (s.totalValue or 0) - (s.totalCoin or 0))),
            0.75,
            0.75,
            0.75,
            1,
            1,
            1
        )
        GameTooltip:AddDoubleLine(
            loc.vendorGuaranteed,
            ns.Money(s.totalVendor or 0),
            0.75,
            0.75,
            0.75,
            0.66,
            0.60,
            0.54
        )
        if (s.totalKills or 0) > 0 then
            GameTooltip:AddDoubleLine(
                loc.trackerAvgKill,
                ns.Money((s.totalValue or 0) / s.totalKills),
                0.75,
                0.75,
                0.75,
                1,
                1,
                1
            )
        end
        GameTooltip:Show()
    end)
    summaryFrame:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- Controls bar (2 sleek rows so buttons never crowd even at 276px width)
    local ctrlTop = TITLE_H + SUMMARY_H + 9
    local row1 = CreateFrame("Frame", nil, frame)
    row1:SetPoint("TOPLEFT", 8, -ctrlTop)
    row1:SetPoint("TOPRIGHT", -8, -ctrlTop)
    row1:SetHeight(CTRL_ROW_H)

    scopeBtns = {}
    local scopeDefs = {
        { key = "live", labelKey = "trackerScopeLive", tipKey = "trackerScopeLiveTip", w = 44 },
        { key = "today", labelKey = "periodToday", tipKey = "trackerScopeTodayTip", w = 52 },
        { key = "all", labelKey = "periodAll", tipKey = "trackerScopeAllTip", w = 54 },
    }
    local prevScope
    for _, def in ipairs(scopeDefs) do
        local b = UI.flatButton(row1, "ghost")
        b:SetSize(def.w, 20)
        if prevScope then
            b:SetPoint("LEFT", prevScope, "RIGHT", 3, 0)
        else
            b:SetPoint("LEFT", 0, 0)
        end
        b.key = def.key
        b.labelKey = def.labelKey
        b:SetScript("OnClick", function()
            local state = ns.LootTracker.GetState()
            if state then state.scope = def.key end
            scrollOffset = 0
            TrackerUI.Refresh()
        end)
        UI.ButtonTip(b, def.labelKey, def.tipKey)
        scopeBtns[#scopeBtns + 1] = b
        prevScope = b
    end

    filterBtn = UI.flatButton(row1, "ghost")
    filterBtn:SetSize(84, 20)
    filterBtn:SetPoint("RIGHT", 0, 0)
    filterBtn:SetScript("OnClick", function()
        local state = ns.LootTracker.GetState()
        if state then state.filter = (state.filter == "mob") and "all" or "mob" end
        scrollOffset = 0
        TrackerUI.Refresh()
    end)
    UI.ButtonTip(filterBtn, "trackerFilterTitle", "trackerFilterTip")

    local row2 = CreateFrame("Frame", nil, frame)
    row2:SetPoint("TOPLEFT", 8, -(ctrlTop + CTRL_ROW_H + 3))
    row2:SetPoint("TOPRIGHT", -8, -(ctrlTop + CTRL_ROW_H + 3))
    row2:SetHeight(CTRL_ROW_H)

    viewBtns = {}
    local viewDefs = {
        { key = "grouped", labelKey = "trackerViewGrouped", tipKey = "trackerViewGroupedTip", w = 72 },
        { key = "recent", labelKey = "trackerViewFeed", tipKey = "trackerViewFeedTip", w = 56 },
    }
    local prevView
    for _, def in ipairs(viewDefs) do
        local b = UI.flatButton(row2, "ghost")
        b:SetSize(def.w, 20)
        if prevView then
            b:SetPoint("LEFT", prevView, "RIGHT", 3, 0)
        else
            b:SetPoint("LEFT", 0, 0)
        end
        b.key = def.key
        b.labelKey = def.labelKey
        b:SetScript("OnClick", function()
            local state = ns.LootTracker.GetState()
            if state then state.view = def.key end
            scrollOffset = 0
            TrackerUI.Refresh()
        end)
        UI.ButtonTip(b, def.labelKey, def.tipKey)
        viewBtns[#viewBtns + 1] = b
        prevView = b
    end

    local smartBtn = UI.flatButton(row2, "ghost")
    smartBtn:SetSize(56, 20)
    smartBtn:SetPoint("LEFT", prevView, "RIGHT", 3, 0)
    smartBtn:SetScript("OnClick", function()
        local state = ns.LootTracker.GetState()
        if state then state.smartGroup = not state.smartGroup end
        scrollOffset = 0
        TrackerUI.Refresh()
    end)
    UI.ButtonTip(smartBtn, "trackerSmartTitle", "trackerSmartTip")
    frame.smartBtn = smartBtn

    sortBtn = UI.flatButton(row2, "ghost")
    sortBtn:SetSize(84, 20)
    sortBtn:SetPoint("RIGHT", 0, 0)
    sortBtn:SetScript("OnClick", function()
        local state = ns.LootTracker.GetState()
        if not state then return end
        local order = { "recent", "value", "kills" }
        local nextIdx = 1
        for i, v in ipairs(order) do
            if v == state.sort then
                nextIdx = (i % #order) + 1
                break
            end
        end
        state.sort = order[nextIdx]
        TrackerUI.Refresh()
    end)
    UI.ButtonTip(sortBtn, "trackerSortTitle", "trackerSortTip")

    -- Row 3: the search box (zone filter, item order, opacity and lock live in the options menu of the title bar).
    local row3 = CreateFrame("Frame", nil, frame)
    row3:SetPoint("TOPLEFT", 8, -(ctrlTop + (CTRL_ROW_H + 3) * 2))
    row3:SetPoint("TOPRIGHT", -8, -(ctrlTop + (CTRL_ROW_H + 3) * 2))
    row3:SetHeight(CTRL_ROW_H)

    local searchWrap = CreateFrame("Frame", nil, row3)
    searchWrap:SetPoint("LEFT", 0, 0)
    searchWrap:SetPoint("RIGHT", 0, 0)
    searchWrap:SetHeight(20)
    UI.frameBox(searchWrap, THEME.bg, THEME.borderSubtle, 0)
    local sb = CreateFrame("EditBox", nil, searchWrap)
    sb:SetPoint("TOPLEFT", 6, -2)
    sb:SetPoint("BOTTOMRIGHT", -6, 2)
    if sb.SetAutoFocus then sb:SetAutoFocus(false) end
    if sb.SetFontObject then sb:SetFontObject("GameFontHighlightSmall") end
    local ph = searchWrap:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ph:SetPoint("LEFT", 6, 0)
    ph:SetText(L.trackerSearch)
    sb:SetScript("OnTextChanged", function(self)
        local txt = self:GetText() or ""
        ph:SetShown(txt == "")
        if txt ~= ns.LootTracker.search then
            ns.LootTracker.search = txt
            scrollOffset = 0
            if frame and frame:IsShown() then TrackerUI.Refresh() end
        end
    end)
    sb:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    -- Esc only leaves the box; the filter text stays until it is deleted.
    sb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    ctl.searchBox, ctl.searchPlaceholder, ctl.searchWrap = sb, ph, searchWrap

    -- Scrollable content panel
    local listTop = TITLE_H + SUMMARY_H + CTRL_H + 14
    listPanel = CreateFrame("Frame", nil, frame)
    listPanel:SetPoint("TOPLEFT", 8, -listTop)
    listPanel:SetPoint("BOTTOMRIGHT", -8, FOOT_H + PAD - 4)
    listPanel.box = UI.frameBox(listPanel, THEME.panel, THEME.borderSubtle)
    listPanel:EnableMouseWheel(true)
    listPanel:SetScript("OnMouseWheel", function(_, delta)
        scrollOffset = scrollOffset - delta * 36
        UpdateScrollbar()
    end)

    scrollFrame = CreateFrame("ScrollFrame", nil, listPanel)
    scrollFrame:SetPoint("TOPLEFT", 2, -2)
    scrollFrame:SetPoint("BOTTOMRIGHT", -10, 2)
    scrollFrame:EnableMouseWheel(true)
    scrollFrame:SetScript("OnMouseWheel", function(_, delta)
        scrollOffset = scrollOffset - delta * 36
        UpdateScrollbar()
    end)

    scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollChild:SetSize(curW - 30, 100)
    if scrollFrame.SetScrollChild then scrollFrame:SetScrollChild(scrollChild) end

    scrollTrack = CreateFrame("Frame", nil, listPanel)
    scrollTrack:SetWidth(6)
    scrollTrack:SetPoint("TOPRIGHT", -2, -3)
    scrollTrack:SetPoint("BOTTOMRIGHT", -2, 3)
    UI.solid(scrollTrack, "BACKGROUND", THEME.track, 0):SetAllPoints()

    scrollThumb = CreateFrame("Button", nil, scrollTrack)
    scrollThumb:SetWidth(6)
    scrollThumb.tex = UI.solid(scrollThumb, "ARTWORK", THEME.thumb, 1)
    scrollThumb.tex:SetAllPoints()
    scrollThumb:Hide()
    scrollTrack:Hide()

    local draggingScroll = false
    local function ScrollFromCursor()
        if not scrollTrack or not scrollTrack.GetTop or not scrollTrack.GetHeight then return end
        local top = scrollTrack:GetTop()
        local trackH = scrollTrack:GetHeight()
        local scale = scrollTrack.GetEffectiveScale and scrollTrack:GetEffectiveScale() or 1
        if not top or not trackH or trackH <= 0 or not GetCursorPosition then return end
        local _, cy = GetCursorPosition()
        local frac = math.max(0, math.min(1, (top - (cy / scale)) / trackH))
        local maxScroll = math.max(0, contentHeight - ViewportHeight())
        scrollOffset = math.floor(frac * maxScroll + 0.5)
        UpdateScrollbar()
    end
    scrollThumb:SetScript("OnEnter", function(self) UI.colorTex(self.tex, THEME.thumbHover) end)
    scrollThumb:SetScript("OnLeave", function(self)
        if not draggingScroll then UI.colorTex(self.tex, THEME.thumb) end
    end)
    scrollThumb:SetScript("OnMouseDown", function(_, btn)
        if btn == "LeftButton" then
            draggingScroll = true
            scrollThumb:SetScript("OnUpdate", ScrollFromCursor)
        end
    end)
    scrollThumb:SetScript("OnMouseUp", function(_, btn)
        if btn == "LeftButton" then
            draggingScroll = false
            scrollThumb:SetScript("OnUpdate", nil)
            UI.colorTex(scrollThumb.tex, THEME.thumb)
        end
    end)
    scrollTrack:EnableMouse(true)
    scrollTrack:SetScript("OnMouseDown", function(_, btn)
        if btn == "LeftButton" then ScrollFromCursor() end
    end)

    emptyFS = listPanel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    emptyFS:SetPoint("CENTER", listPanel, "CENTER", 0, 8)
    emptyFS:SetWidth(curW - 44)
    emptyFS:SetJustifyH("CENTER")
    emptyFS:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])
    emptyFS:Hide()

    -- Footer
    footLeft = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    footLeft:SetPoint("BOTTOMLEFT", 26, 7)
    footLeft:SetJustifyH("LEFT")
    footLeft:SetWordWrap(false)
    footLeft:SetTextColor(THEME.dim[1], THEME.dim[2], THEME.dim[3])

    -- The how-to lines live behind a "?" instead of taking up the footer.
    ctl.helpIcon = UI.HelpIcon(frame, function() return ns.L.trackerTitle end, function()
        local lt = ns.LootTracker and ns.LootTracker.GetState()
        local L = ns.L
        local line = (lt and lt.scope ~= "live") and L.trackerHistoryHint or L.trackerLiveHint
        return line .. "\n" .. L.overrideHint .. "\n" .. L.shiftLinkHint
    end)
    ctl.helpIcon:SetPoint("BOTTOMLEFT", 10, 6)

    footRight = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    footRight:SetPoint("BOTTOMRIGHT", -22, 7)
    footRight:SetJustifyH("RIGHT")
    footLeft:SetPoint("RIGHT", footRight, "LEFT", -6, 0)
    footRight:SetTextColor(THEME.dim[1], THEME.dim[2], THEME.dim[3])

    frame:SetScript("OnSizeChanged", function(_, w, h)
        if not w or not h then return end
        local nw, nh = ClampSize(w, h)
        if nw ~= curW or nh ~= curH then
            curW, curH = nw, nh
            -- While the grip is dragged only the size is tracked; the mouse-up handler lays everything out once.
            if frame:IsShown() and not frame.sizing then TrackerUI.Refresh() end
        end
    end)

    -- Long (German) labels are cut inside their button instead of spilling over the neighbour.
    local fit = {}
    for _, b in ipairs(scopeBtns) do
        fit[#fit + 1] = b
    end
    for _, b in ipairs(viewBtns) do
        fit[#fit + 1] = b
    end
    fit[#fit + 1], fit[#fit + 2], fit[#fit + 3] = filterBtn, smartBtn, sortBtn
    for _, b in ipairs(fit) do
        local w = b.GetWidth and b:GetWidth()
        if type(w) == "number" and w > 8 then b.label:SetWidth(w - 8) end
    end

    BuildGrip(frame)
    ns.lootTrackerUi = {
        frame = frame,
        summaryLeft = summaryLeft,
        summaryRight = summaryRight,
        emptyFS = emptyFS,
        scopeBtns = scopeBtns,
        viewBtns = viewBtns,
        filterBtn = filterBtn,
        sortBtn = sortBtn,
        ctl = ctl,
        headers = headerPool,
        tiles = tilePool,
        feedRows = feedPool,
    }
end

function TrackerUI.Init(database)
    db = database
    local lt = ns.LootTracker and ns.LootTracker.GetState()
    if lt and lt.shown then TrackerUI.Show() end
end

function TrackerUI.ApplyLanguage()
    if not frame then return end
    if titleFS then titleFS:SetText(ns.L.trackerTitle) end
    TrackerUI.RefreshIfShown()
end

local RefreshTooltip

function TrackerUI.Refresh()
    if not frame or not db or not ns.LootTracker then return end
    local lt = ns.LootTracker.GetState()
    local L = ns.L
    HidePools()
    TrackerUI.lastTiles = 0

    local mobs, summary = GetCards(lt)
    SetSummary(summary)
    SyncControls(lt, mobs)
    -- Dim non-Live scope buttons when Feed view is active so summary and rows always match.
    for _, b in ipairs(scopeBtns or {}) do
        local isFeedDisabled = (lt.view == "recent" and b.key ~= "live")
        if b.SetAlpha then b:SetAlpha(isFeedDisabled and 0.4 or 1.0) end
        if b.SetEnabled then b:SetEnabled(not isFeedDisabled) end
    end
    if frame.smartBtn then
        frame.smartBtn.label:SetText(lt.smartGroup and L.trackerGroupSmart or L.trackerGroupExact)
        frame.smartBtn:setActive(lt.smartGroup and true or false)
        frame.smartBtn:SetShown(lt.view ~= "recent")
    end

    local innerW = math.max(180, curW - 30)
    scrollChild:SetWidth(innerW)

    if lt.view == "recent" then
        local events = ns.LootTracker.RecentEvents(lt.filter)
        local needle = ns.LootTracker.FoldText(ns.LootTracker.search):match("^%s*(.-)%s*$")
        if needle ~= "" then
            local kept = {}
            for _, ev in ipairs(events) do
                local hit = ns.LootTracker.FoldText(ns.LootTracker.DisplayName(ev)):find(needle, 1, true)
                for _, it in ipairs(not hit and ev.items or {}) do
                    if ns.LootTracker.FoldText(it.name):find(needle, 1, true) then hit = true end
                end
                if hit then kept[#kept + 1] = ev end
            end
            events = kept
        end
        if #events == 0 then
            emptyFS:SetText(needle ~= "" and L.noMatches or L.trackerEmpty)
            emptyFS:SetWidth(math.max(160, curW - 44))
            emptyFS:Show()
            contentHeight = 0
        else
            emptyFS:Hide()
            contentHeight = RenderFeed(events, innerW)
        end
        footLeft:SetText(L.trackerFeedFooter:format(#events) .. " · " .. L.trackerFeedLiveOnly)
    else
        if #mobs == 0 then
            local filtered = ns.LootTracker.FoldText(ns.LootTracker.search):find("%S") or TrackerUI.ZoneFilterActive(lt)
            emptyFS:SetText(filtered and L.noMatches or L.trackerEmpty)
            emptyFS:SetWidth(math.max(160, curW - 44))
            emptyFS:Show()
            contentHeight = 0
        else
            emptyFS:Hide()
            contentHeight = RenderGrouped(lt, mobs, innerW)
        end
        footLeft:SetText("")
    end
    footRight:SetText("/gph tracker")
    scrollChild:SetHeight(math.max(ViewportHeight(), contentHeight))
    if scrollFrame.UpdateScrollChildRect then scrollFrame:UpdateScrollChildRect() end
    UpdateScrollbar()
    RefreshTooltip()
end

-- Pooled widgets are refilled by a refresh, so a tooltip opened on one of them (or on a card that vanished) would
-- keep describing the old content: show it again for the new data or hide it.
RefreshTooltip = function()
    if not (GameTooltip and GameTooltip.GetOwner) then return end
    local owner = GameTooltip:GetOwner()
    if not owner then return end
    for _, pool in ipairs({ headerPool, tilePool, feedPool }) do
        for _, w in ipairs(pool) do
            if w == owner then
                local onEnter = w.GetScript and w:GetScript("OnEnter")
                if w:IsShown() and onEnter then
                    onEnter(w)
                else
                    GameTooltip:Hide()
                end
                return
            end
        end
    end
end

local throttledRefresh
function TrackerUI.RefreshIfShown(now)
    if not (frame and frame:IsShown()) then return end
    -- A resize drag refreshes once on mouse-up instead of on every frame.
    if frame.sizing then return end
    -- Kills arrive several times a second; a view over all days or with hundreds of tiles redraws about once a second.
    throttledRefresh = throttledRefresh
        or ns.StatsUI.Throttle(TrackerUI.Refresh, function()
            local lt = ns.LootTracker and ns.LootTracker.GetState()
            local scope = lt and lt.view ~= "recent" and lt.scope or nil
            return ns.StatsUI.EventRefreshDelay(nil, scope, TrackerUI.lastTiles)
        end)
    throttledRefresh(now)
end

function TrackerUI.Show()
    BuildFrame()
    local lt = ns.LootTracker and ns.LootTracker.GetState()
    if lt then lt.shown = true end
    frame.sizing = false
    frame:Show()
    TrackerUI.Refresh()
    if ns.RefreshHUD then ns.RefreshHUD() end
end

function TrackerUI.Hide()
    local lt = ns.LootTracker and ns.LootTracker.GetState()
    if lt then lt.shown = false end
    if frame then frame:Hide() end
    if ns.RefreshHUD then ns.RefreshHUD() end
end

function TrackerUI.Toggle()
    if TrackerUI.IsShown() then
        TrackerUI.Hide()
    else
        TrackerUI.Show()
    end
end

function TrackerUI.IsShown() return frame ~= nil and frame:IsShown() or false end

function TrackerUI.GetFrame() return frame end
