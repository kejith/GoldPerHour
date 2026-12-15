-- Price override browser: a small popup that lists every item price override (ignore / vendor / fixed price)
-- next to the current auction quote and removes single ones. The data logic (sorted rows, paging, comparison with
-- the quote, removal) is pure and lives in ns.OverrideBrowser; the popup below only draws it.
local _, ns = ...

local OB = {}
ns.OverrideBrowser = OB

OB.PER_PAGE = 12

local ROW_H = 20
local FRAME_W = 520

---------------------------------------------------------------------------------------------------
-- Pure data logic
---------------------------------------------------------------------------------------------------

-- Display rows of the override list (as ns.ListItemOverrides returns it), sorted by name. `lookup(itemID)` may return
-- { name, quality, vendor } for an item the client has cached, or nil. A stored name stands in for an item that
-- is not cached; with neither, the row reads "item:<id>".
function OB.BuildRows(list, lookup)
    local rows = {}
    for _, ov in ipairs(list or {}) do
        local info = lookup and lookup(ov.itemID) or nil
        -- A fixed price is only valid as a positive number (ns.ItemValue ignores anything else).
        local price = type(ov.price) == "number" and ov.price == ov.price and ov.price > 0 and ov.price or nil
        local vendor = info and type(info.vendor) == "number" and info.vendor >= 0 and info.vendor or nil
        local cachedName = info and type(info.name) == "string" and info.name ~= "" and info.name or nil
        local stored = type(ov.name) == "string" and ov.name ~= "" and ov.name or nil
        local name = cachedName or stored or ("item:" .. tostring(ov.itemID))
        rows[#rows + 1] = {
            itemID = ov.itemID,
            mode = ov.mode,
            price = price,
            name = name,
            cached = cachedName ~= nil,
            quality = cachedName and info.quality or nil,
            vendor = vendor,
            sortKey = name:lower(),
        }
    end
    table.sort(rows, function(a, b)
        if a.sortKey ~= b.sortKey then return a.sortKey < b.sortKey end
        return a.itemID < b.itemID
    end)
    return rows
end

-- Number of pages for `n` rows (at least 1, so an empty list still has a first page).
function OB.PageCount(n, perPage)
    perPage = perPage or OB.PER_PAGE
    return math.max(1, math.ceil((tonumber(n) or 0) / perPage))
end

-- Rows of one page. The page is clamped into range; returns the slice, the clamped page and the page count.
function OB.Slice(rows, page, perPage)
    perPage = perPage or OB.PER_PAGE
    local pages = OB.PageCount(#rows, perPage)
    page = math.max(1, math.min(pages, math.floor(tonumber(page) or 1)))
    local out = {}
    for i = (page - 1) * perPage + 1, math.min(#rows, page * perPage) do
        out[#out + 1] = rows[i]
    end
    return out, page, pages
end

-- Value an override gives the item, in copper: nil when it is not known (vendor price of an uncached item).
function OB.EffectiveValue(row)
    if row.mode == "ignore" then return 0 end
    if row.mode == "vendor" then return row.vendor end
    if row.mode == "fixed" then return row.price end -- nil for a fixed entry without a valid price
    return nil
end

-- Percentage the override value lies above (+) or below (-) the auction quote; nil without a quote or a value.
function OB.VsQuote(row, quote)
    local value = OB.EffectiveValue(row)
    if type(value) ~= "number" or type(quote) ~= "number" or quote <= 0 then return nil end
    return (value - quote) / quote * 100
end

-- Removes the override of one item; false when it had none.
function OB.Remove(itemID)
    local id = ns.ItemIDFromLink and ns.ItemIDFromLink(itemID)
    if not id or not (ns.GetItemOverride and ns.GetItemOverride(id)) then return false end
    return ns.SetItemOverride(id, "clear") and true or false
end

---------------------------------------------------------------------------------------------------
-- Game data
---------------------------------------------------------------------------------------------------

-- What the client knows of an item; nil while its data is not cached (the request is started as a side effect).
function OB.Lookup(id)
    if not (C_Item and C_Item.GetItemInfo) then return nil end
    local ok, name, _, quality, _, _, _, _, _, _, _, sell = pcall(C_Item.GetItemInfo, id)
    if not ok or type(name) ~= "string" then return nil end
    return { name = name, quality = quality, vendor = sell }
end

-- Current quote of the chosen price source (an override never feeds into it): price, source id or nil.
function OB.Quote(id)
    if not ns.AuctionPrice then return nil end
    local link = "item:" .. tostring(id)
    if C_Item and C_Item.GetItemInfo then
        local ok, _, l = pcall(C_Item.GetItemInfo, id)
        if ok and type(l) == "string" then link = l end
    end
    local ok, price, src = pcall(ns.AuctionPrice, link)
    if ok and type(price) == "number" and price > 0 then return price, src end
    return nil
end

local function ModeText(row)
    local L = ns.L
    if row.mode == "ignore" then return L.overrideIgnored end
    if row.mode == "vendor" then
        return row.vendor and L.ovVendorValue:format(ns.StatsUI.ShortMoney(row.vendor)) or L.overrideVendor
    end
    -- A fixed entry without a valid price does nothing (the item keeps its default value).
    if row.mode == "fixed" and row.price then return L.overrideFixed:format(ns.StatsUI.ShortMoney(row.price)) end
    return L.overrideNone
end

local MODE_COLOR = { ignore = "f05454", vendor = "d8cdb8", fixed = "ffd100" }

---------------------------------------------------------------------------------------------------
-- Popup
---------------------------------------------------------------------------------------------------

-- A hidden frame never gets OnLeave and the tooltip does not follow its owner: release it by hand.
local function ReleaseTip(rf)
    if not (GameTooltip and GameTooltip.IsOwned) then return end
    if GameTooltip:IsOwned(rf) or (rf.x and GameTooltip:IsOwned(rf.x)) then GameTooltip:Hide() end
end

local function RemoveRow(row)
    if not row or not row.itemID then return end
    local L = ns.L
    if OB.Remove(row.itemID) then ns.Print(L.overrideCleared:format(row.itemID)) end
    OB.Refresh()
    -- The settings page shows the count and the dashboard tables mark overridden items.
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown(true) end
end

local function ShowRowTooltip(self)
    local row = self.row
    if not row or not GameTooltip then return end
    local L = ns.L
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    local shown = row.cached and GameTooltip.SetItemByID and pcall(GameTooltip.SetItemByID, GameTooltip, row.itemID)
    if not shown then GameTooltip:SetText(row.name, 1, 1, 1) end
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine(L.ovColOverride, ModeText(row), 0.75, 0.75, 0.75, 1, 0.82, 0)
    local quote, src = OB.Quote(row.itemID)
    GameTooltip:AddDoubleLine(
        L.ovColQuote,
        quote and (ns.Money(quote) .. (src and (" (" .. tostring(src) .. ")") or "")) or "--",
        0.75,
        0.75,
        0.75,
        1,
        1,
        1
    )
    local pct = OB.VsQuote(row, quote)
    if pct then
        local sign = pct > 0 and "+" or ""
        GameTooltip:AddDoubleLine(
            L.ovVsQuote,
            ("%s%d%%"):format(sign, math.floor(pct + (pct >= 0 and 0.5 or -0.5))),
            0.75,
            0.75,
            0.75,
            1,
            1,
            1
        )
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L.shiftLinkHint, 0.60, 0.60, 0.60)
    GameTooltip:AddLine(L.ovRowHint, 0.60, 0.60, 0.60)
    GameTooltip:Show()
end

local function BuildRow(m, i)
    local UI = ns.StatsUI
    local THEME = UI.THEME
    local rf = CreateFrame("Button", nil, m)
    rf:SetSize(FRAME_W - 24, ROW_H)
    rf:SetPoint("TOPLEFT", m, "TOPLEFT", 12, -(54 + (i - 1) * ROW_H))
    rf.stripe = UI.solid(rf, "BACKGROUND", THEME.stripe, -4)
    rf.stripe:SetAllPoints()
    rf.hl = UI.solid(rf, "HIGHLIGHT", THEME.hover, 0)
    rf.hl:SetAllPoints()
    rf.name = rf:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    rf.name:SetPoint("LEFT", rf, "LEFT", 4, 0)
    rf.name:SetWidth(200)
    rf.name:SetJustifyH("LEFT")
    rf.name:SetWordWrap(false)
    rf.mode = rf:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    rf.mode:SetPoint("LEFT", rf, "LEFT", 210, 0)
    rf.mode:SetWidth(150)
    rf.mode:SetJustifyH("LEFT")
    rf.mode:SetWordWrap(false)
    rf.quote = rf:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    rf.quote:SetPoint("RIGHT", rf, "RIGHT", -30, 0)
    rf.quote:SetWidth(110)
    rf.quote:SetJustifyH("RIGHT")
    rf.quote:SetWordWrap(false)
    rf.x = UI.flatButton(rf, "ghost")
    rf.x:SetSize(18, 18)
    rf.x:SetPoint("RIGHT", rf, "RIGHT", -4, 0)
    rf.x.label:SetText("×")
    rf.x:SetScript("OnClick", function() RemoveRow(rf.row) end)
    UI.ButtonTip(rf.x, "ovRemoveTip")
    rf:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    rf:SetScript("OnClick", function(self, btn)
        if btn == "RightButton" then
            -- Like everywhere else in the addon a plain right-click changes nothing; the x button is the normal path.
            if IsAltKeyDown and IsAltKeyDown() then RemoveRow(self.row) end
        elseif self.row and IsShiftKeyDown and IsShiftKeyDown() then
            ns.InsertItemLink(self.row.itemID)
        end
    end)
    rf:SetScript("OnEnter", ShowRowTooltip)
    rf:SetScript("OnLeave", function(self)
        if GameTooltip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
    end)
    return rf
end

function OB.Build()
    if OB.frame then return OB.frame end
    local UI = ns.StatsUI
    local THEME = UI.THEME
    local m = CreateFrame("Frame", "GoldPerHourOverridesFrame", UIParent)
    m:SetSize(FRAME_W, 54 + OB.PER_PAGE * ROW_H + 40)
    m:SetPoint("CENTER")
    m:SetFrameStrata("DIALOG")
    m:SetMovable(true)
    m:SetClampedToScreen(true)
    m:EnableMouse(true)
    m:EnableMouseWheel(true)
    m:RegisterForDrag("LeftButton")
    m:SetScript("OnDragStart", function(self) self:StartMoving() end)
    m:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    UI.frameBox(m, nil, THEME.outerShadow, -1)
    UI.frameBox(m, THEME.bg, THEME.border, 0)

    m.hdr = m:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    m.hdr:SetPoint("TOPLEFT", 12, -10)
    m.hdr:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
    m.help = UI.HelpIcon(m, function() return ns.L.ovBrowserTitle end, function() return ns.L.ovBrowserHelp end)
    m.help:SetPoint("LEFT", m.hdr, "RIGHT", 6, 0)

    local close = UI.flatButton(m, "ghost")
    close:SetSize(22, 22)
    close:SetPoint("TOPRIGHT", -8, -6)
    close.label:SetText("×")
    close:SetScript("OnClick", function() m:Hide() end)

    m.colItem = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    m.colItem:SetPoint("TOPLEFT", 16, -36)
    m.colOverride = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    m.colOverride:SetPoint("TOPLEFT", 222, -36)
    m.colQuote = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    m.colQuote:SetPoint("TOPRIGHT", -42, -36)
    m.colQuote:SetJustifyH("RIGHT")
    UI.divider(m, "TOPLEFT", 12, -50, "TOPRIGHT", -12, -50)

    m.rows = {}
    for i = 1, OB.PER_PAGE do
        m.rows[i] = BuildRow(m, i)
    end

    m.empty = m:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    m.empty:SetPoint("TOP", m, "TOP", 0, -90)

    m.prev = UI.flatButton(m, "ghost")
    m.prev:SetSize(26, 20)
    m.prev:SetPoint("BOTTOMLEFT", 12, 10)
    m.prev.label:SetText("<")
    m.prev:SetScript("OnClick", function()
        m.page = (m.page or 1) - 1
        OB.Refresh()
    end)
    m.next = UI.flatButton(m, "ghost")
    m.next:SetSize(26, 20)
    m.next:SetPoint("LEFT", m.prev, "RIGHT", 4, 0)
    m.next.label:SetText(">")
    m.next:SetScript("OnClick", function()
        m.page = (m.page or 1) + 1
        OB.Refresh()
    end)
    m.pageText = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    m.pageText:SetPoint("LEFT", m.next, "RIGHT", 8, 0)
    m:SetScript("OnMouseWheel", function(_, delta)
        m.page = (m.page or 1) + (delta > 0 and -1 or 1)
        OB.Refresh()
    end)

    -- Item data arrives later than the first request: while the popup is shown, redraw (throttled) when it does.
    -- The event frame only listens while the popup is visible.
    m.events = CreateFrame("Frame")
    local redraw = UI.Throttle(function() OB.Refresh() end, 0.3)
    m.events:SetScript("OnEvent", function(_, event)
        if event == "GET_ITEM_INFO_RECEIVED" and m:IsShown() then redraw() end
    end)
    m:SetScript("OnShow", function() m.events:RegisterEvent("GET_ITEM_INFO_RECEIVED") end)
    m:SetScript("OnHide", function()
        m.events:UnregisterEvent("GET_ITEM_INFO_RECEIVED")
        for _, rf in ipairs(m.rows) do
            ReleaseTip(rf)
        end
    end)

    -- Like the other popups, Escape closes it; it also closes with the dashboard (see Stats frame OnHide).
    if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, "GoldPerHourOverridesFrame") end
    m:Hide()
    m.page = 1
    OB.frame = m
    return m
end

-- Redraws the popup from the saved overrides (cheap: at most one page of quote lookups).
function OB.Refresh()
    local m = OB.frame
    if not m or not m:IsShown() then return end
    local UI, L = ns.StatsUI, ns.L
    local list = ns.ListItemOverrides and ns.ListItemOverrides() or {}
    local all = OB.BuildRows(list, OB.Lookup)
    local slice, page, pages = OB.Slice(all, m.page)
    m.page = page
    OB.shownRows = all

    m.hdr:SetText(L.ovBrowserTitle .. UI.ColorText("a8998a", " (" .. #all .. ")"))
    m.colItem:SetText(L.ovColItem)
    m.colOverride:SetText(L.ovColOverride)
    m.colQuote:SetText(L.ovColQuote)
    m.empty:SetText(L.ovBrowserEmpty)
    m.empty:SetShown(#all == 0)
    m.pageText:SetText(L.ovPage:format(page, pages))
    for _, b in ipairs({ m.prev, m.next }) do
        if b.SetAlpha then b:SetAlpha(pages > 1 and 1 or 0.4) end
    end

    for i, rf in ipairs(m.rows) do
        local row = slice[i]
        -- The slot may now show another item (or none): a tooltip of the old content must not stay.
        local oldID = type(rf.row) == "table" and rf.row.itemID or nil
        if oldID ~= (row and row.itemID) then ReleaseTip(rf) end
        rf.row = row
        if row then
            rf.stripe:SetShown(i % 2 == 0)
            local q = row.cached and (row.quality or 1) or 0
            local text = UI.ItemText(row.itemID, row.name, q)
            rf.name:SetText(text)
            rf.mode:SetText(UI.ColorText(MODE_COLOR[row.mode] or "d8cdb8", ModeText(row)))
            local quote = OB.Quote(row.itemID)
            rf.quote:SetText(quote and UI.ColorText("f1eadd", UI.ShortMoney(quote)) or UI.ColorText("a8998a", "--"))
            rf:Show()
        else
            ReleaseTip(rf)
            rf:Hide()
        end
    end
end

function OB.Show()
    local m = OB.Build()
    m.page = 1
    m:Show()
    OB.Refresh()
    return m
end

function OB.Hide()
    if OB.frame then OB.frame:Hide() end
end
