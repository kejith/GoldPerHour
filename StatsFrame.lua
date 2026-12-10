-- In-game dashboard (/gph stats) styled to match WoWToolsForever's dark stone & bronze UI:
-- 6 tabs (Overview, Wealth with interactive chart, Loot & Spots, Auction House, Cashflow, Settings),
-- crisp 1px borders, gold-underlined tabs, KPI cards, thin scrollbar, flat buttons & checkboxes, and resize grip.
local _, ns = ...

local Stats = {}
ns.Stats = Stats

local DEFAULT_W, DEFAULT_H = 820, 560
local MIN_W, MIN_H = 740, 500
local MAX_W, MAX_H = 1280, 920

local TITLE_H = 36
local TABS_H = 30
local BAR_H = 30
local FOOT_H = 34
local ROW_HEIGHT = 22
local MAX_ROWS = 36

local LOGO = "Interface\\Icons\\INV_Misc_Coin_01"
local CHECK_TEX = "Interface\\Buttons\\UI-CheckBox-Check"

local UI = ns.StatsUI
local PAD, CHART_H = UI.PAD, UI.CHART_H
local THEME, CLASS_COLORS, QUALITY_COLORS = UI.THEME, UI.CLASS_COLORS, UI.QUALITY_COLORS
local colorTex, solid, frameBox, divider, flatButton = UI.colorTex, UI.solid, UI.frameBox, UI.divider, UI.flatButton
local ColorText, SignedMoney, ShortMoney, Duration, ItemText = UI.ColorText, UI.SignedMoney, UI.ShortMoney, UI.Duration, UI.ItemText
local BuildChart = UI.BuildChart

local TABS = { "overview", "wealth", "loot", "ah", "cashflow", "settings" }
local TAB_LABEL_KEYS = {
    overview = "tabOverview", wealth = "tabWealth", loot = "tabLoot",
    ah = "tabAh", cashflow = "tabCashflow", settings = "tabSettings",
}
local TAB_ALIAS = { today = "overview", history = "loot" }
local PERIODS = {
    { key = "today", labelKey = "periodToday" },
    { key = "7d", labelKey = "period7d" },
    { key = "30d", labelKey = "period30d" },
    { key = "all", labelKey = "periodAll" },
}
local WEALTH_PERIODS = {
    { key = "24h", secs = 86400, labelKey = "period24h" },
    { key = "7d", secs = 7 * 86400, labelKey = "period7d" },
    { key = "30d", secs = 30 * 86400, labelKey = "period30d" },
    { key = "all", secs = 0, labelKey = "periodAll" },
}

local db
local frame
local curW, curH = DEFAULT_W, DEFAULT_H
local activeTab = "overview"
local activePeriod = "7d"
local wealthPeriod = "30d"
local wealthChar = nil
local subView = { loot = "items", ah = "sales", cashflow = "cats" }
local scrollOffset = 0
local currentRows = {}
local currentTableTop = nil
local currentTableCols = nil
local currentVisibleCount = 1
local currentKpiCount = 4
local currentSubCount = 0
local currentPeriodMode = nil
local lastChartData = nil

local tabButtons, periodButtons, subButtons, kpiCards, tablePanel, headerBar, headerCols, rowFrames
local scrollTrack, scrollThumb, footLeft, footRight, titleFS, titleSub, chartBox, settingsBox


local function ClampSize(w, h)
    w = math.max(MIN_W, math.min(MAX_W, math.floor((w or DEFAULT_W) + 0.5)))
    h = math.max(MIN_H, math.min(MAX_H, math.floor((h or DEFAULT_H) + 0.5)))
    return w, h
end

local function SavePlace()
    if not db or not frame then return end
    local point, _, rel, x, y = frame:GetPoint()
    if point then db.statsPos = { point, rel or point, x or 0, y or 0 } end
    local w = frame.GetWidth and frame:GetWidth()
    local h = frame.GetHeight and frame:GetHeight()
    if type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then
        curW, curH = ClampSize(w, h)
        db.statsSize = { curW, curH }
    end
end

---------------------------------------------------------------------------
-- Data Aggregation
---------------------------------------------------------------------------
local function PeriodCutoffs(periodKey)
    if periodKey == "all" then return nil, 0 end
    local nowTs = time()
    local h, m, s = (date("%H:%M:%S", nowTs) or "00:00:00"):match("(%d+):(%d+):(%d+)")
    local dayStart = nowTs - ((tonumber(h) or 0) * 3600 + (tonumber(m) or 0) * 60 + (tonumber(s) or 0))
    if periodKey == "today" then return ns.Ledger.DayKey(nowTs), dayStart end
    if periodKey == "7d" then return ns.Ledger.DayKey(nowTs - 6 * 86400), dayStart - 6 * 86400 end
    if periodKey == "30d" then return ns.Ledger.DayKey(nowTs - 29 * 86400), dayStart - 29 * 86400 end
    return nil, 0
end

local function SaleNet(e)
    local amt = e.amount or 0
    if e.gross and e.gross > 0 then
        return math.max(0, e.gross - (e.cut or 0))
    end
    return math.max(0, amt - (e.deposit or 0))
end

local function ItemQualityByID(id)
    if id and C_Item and C_Item.GetItemQualityByID then
        local ok, q = pcall(C_Item.GetItemQualityByID, id)
        if ok and type(q) == "number" then return q end
    end
    return 1
end

local function AggregatePeriod(periodKey)
    local out = {
        days = 0, lootTotal = 0, vendorTotal = 0, lootByCat = {},
        income = 0, expense = 0, incomeByKind = {}, expenseByKind = {},
        ah = { sales = 0, gross = 0, cut = 0, deposit = 0, net = 0, buys = 0, buyTotal = 0 },
        items = {}, zones = {},
    }
    if not db or not db.daily then return out end
    local cutoffKey = PeriodCutoffs(periodKey)

    -- Iterate days in chronological order so item category/quality stay deterministic (newest wins).
    local dayKeys = {}
    for dayKey, d in pairs(db.daily) do
        if type(d) == "table" and (not cutoffKey or dayKey >= cutoffKey) then
            dayKeys[#dayKeys + 1] = dayKey
        end
    end
    table.sort(dayKeys)

    for _, dayKey in ipairs(dayKeys) do
        local d = db.daily[dayKey]
        out.days = out.days + 1
        for cat, lb in pairs(d.loot or {}) do
            local v, vv = lb.v or 0, lb.vv or 0
            out.lootTotal = out.lootTotal + v
            out.vendorTotal = out.vendorTotal + vv
            out.lootByCat[cat] = (out.lootByCat[cat] or 0) + v
        end
        local cf = d.cashflow or {}
        for k, v in pairs(cf.income or {}) do
            out.income = out.income + v
            out.incomeByKind[k] = (out.incomeByKind[k] or 0) + v
        end
        for k, v in pairs(cf.expense or {}) do
            out.expense = out.expense + v
            out.expenseByKind[k] = (out.expenseByKind[k] or 0) + v
        end
        local ah = d.ah or {}
        out.ah.sales = out.ah.sales + (ah.sales or 0)
        out.ah.gross = out.ah.gross + (ah.gross or 0)
        out.ah.cut = out.ah.cut + (ah.cut or 0)
        out.ah.deposit = out.ah.deposit + (ah.deposit or 0)
        out.ah.net = out.ah.net + (ah.net or 0)
        out.ah.buys = out.ah.buys + (ah.buys or 0)
        out.ah.buyTotal = out.ah.buyTotal + (ah.buyTotal or 0)

        for _, it in pairs(d.items or {}) do
            local key = tostring(it.id or it.name or "?")
            local agg = out.items[key]
            if not agg then
                agg = { id = it.id, name = it.name or "?", q = it.q, n = 0, v = 0, vv = 0, cat = it.cat }
                out.items[key] = agg
            else
                if it.q ~= nil then agg.q = it.q end
                if it.cat then agg.cat = it.cat end
            end
            agg.n = agg.n + (it.n or 0)
            agg.v = agg.v + (it.v or 0)
            agg.vv = agg.vv + (it.vv or 0)
        end
        for zName, zb in pairs(d.zones or {}) do
            local agg = out.zones[zName]
            if not agg then
                agg = { zone = zName, v = 0, c = 0, t = 0 }
                out.zones[zName] = agg
            end
            agg.v = agg.v + (zb.v or 0)
            agg.c = agg.c + (zb.c or 0)
            agg.t = agg.t + (zb.t or 0)
        end
    end
    return out
end

local function SetKpi(idx, title, value, sub)
    local card = kpiCards[idx]
    if not card then return end
    if not title then
        card:Hide()
        return
    end
    card.title:SetText(title)
    card.value:SetText(value or "")
    card.sub:SetText(sub or "")
    card:Show()
end


---------------------------------------------------------------------------
-- Inset Scrollable Table (matching WoWToolsForever's panel, stripes & thin scrollbar)
---------------------------------------------------------------------------
local function UpdateScrollbar(visibleCount, totalRows)
    if totalRows <= visibleCount then
        scrollTrack:Hide()
        return
    end
    scrollTrack:Show()
    local trackH = math.max(20, (visibleCount * ROW_HEIGHT) - 4)
    local thumbH = math.max(22, math.floor(trackH * (visibleCount / totalRows)))
    local maxOff = math.max(1, totalRows - visibleCount)
    local ratio = scrollOffset / maxOff
    local travel = math.max(0, trackH - thumbH)
    scrollTrack.trackH = trackH
    scrollTrack.thumbH = thumbH
    scrollTrack.maxOff = maxOff
    scrollThumb:SetHeight(thumbH)
    scrollThumb:ClearAllPoints()
    scrollThumb:SetPoint("TOPLEFT", scrollTrack, "TOPLEFT", 1, -1 - math.floor(ratio * travel))
    scrollThumb:SetPoint("TOPRIGHT", scrollTrack, "TOPRIGHT", -1, -1 - math.floor(ratio * travel))
end

local function RenderTableView()
    if not currentTableTop or not currentTableCols then return end
    local topY, cols = currentTableTop, currentTableCols
    local bottomY = FOOT_H + PAD
    local panelH = math.max(48, curH - (-topY) - bottomY)
    local visibleCount = math.max(1, math.min(MAX_ROWS, math.floor((panelH - 28) / ROW_HEIGHT)))
    currentVisibleCount = visibleCount

    tablePanel:ClearAllPoints()
    tablePanel:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, topY)
    tablePanel:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -PAD, bottomY)
    tablePanel:Show()

    local maxOff = math.max(0, #currentRows - visibleCount)
    if scrollOffset > maxOff then scrollOffset = maxOff end
    if scrollOffset < 0 then scrollOffset = 0 end

    local hasScroll = #currentRows > visibleCount
    local innerW = (curW - 2 * PAD) - (hasScroll and 18 or 8)
    local x = 8
    for c = 1, 5 do
        local h = headerCols[c]
        local def = cols[c]
        if def then
            local w = math.floor(innerW * def.w)
            h:ClearAllPoints()
            h:SetPoint("LEFT", headerBar, "LEFT", x, 0)
            h:SetWidth(math.max(16, w - 8))
            h:SetJustifyH(def.align or "LEFT")
            h:SetText(def.label or "")
            h:Show()
            x = x + w
        else
            h:Hide()
        end
    end

    for i = 1, MAX_ROWS do
        local rf = rowFrames[i]
        local entry = (i <= visibleCount) and currentRows[scrollOffset + i] or nil
        if i <= visibleCount and (entry or (i == 1 and #currentRows == 0)) then
            rf:ClearAllPoints()
            rf:SetPoint("TOPLEFT", tablePanel, "TOPLEFT", 1, -26 - (i - 1) * ROW_HEIGHT)
            rf:SetPoint("TOPRIGHT", tablePanel, "TOPRIGHT", hasScroll and -11 or -1, -26 - (i - 1) * ROW_HEIGHT)
            rf.entry = entry
            if entry then
                rf.stripe:SetShown((scrollOffset + i) % 2 == 0)
                rf.sel:SetShown(entry.selected == true)
                rf.selBar:SetShown(entry.selected == true)
                local cx = 8
                for c = 1, 5 do
                    local fs = rf.cols[c]
                    local def = cols[c]
                    if def then
                        local w = math.floor(innerW * def.w)
                        fs:ClearAllPoints()
                        fs:SetPoint("LEFT", rf, "LEFT", cx, 0)
                        fs:SetWidth(math.max(16, w - 8))
                        fs:SetJustifyH(def.align or "LEFT")
                        fs:SetText(entry.cells[c] or "")
                        fs:Show()
                        cx = cx + w
                    else
                        fs:Hide()
                    end
                end
                if entry.barShare and entry.barShare > 0 then
                    rf.bar:SetWidth(math.max(2, math.floor(innerW * math.min(1, entry.barShare) * 0.24)))
                    local col = entry.barColor or THEME.goldSoft
                    rf.bar:SetColorTexture(col[1], col[2], col[3], 0.16)
                    rf.bar:Show()
                else
                    rf.bar:Hide()
                end
            else
                rf.stripe:Hide()
                rf.sel:Hide()
                rf.selBar:Hide()
                rf.bar:Hide()
                rf.cols[1]:ClearAllPoints()
                rf.cols[1]:SetPoint("LEFT", rf, "LEFT", 10, 0)
                rf.cols[1]:SetWidth(innerW)
                rf.cols[1]:SetJustifyH("LEFT")
                rf.cols[1]:SetText(ColorText("75695c", ns.L.nothing))
                rf.cols[1]:Show()
                for c = 2, 5 do rf.cols[c]:Hide() end
            end
            rf:Show()
        else
            rf.entry = nil
            rf:Hide()
        end
    end

    UpdateScrollbar(visibleCount, #currentRows)
    if hasScroll then
        footLeft:SetText(ns.L.scrollHint:format(scrollOffset + 1, math.min(#currentRows, scrollOffset + visibleCount), #currentRows))
    else
        footLeft:SetText("")
    end
end

local function ConfigureTable(topY, cols, dataRows)
    currentRows = dataRows or {}
    currentTableTop = topY
    currentTableCols = cols
    RenderTableView()
end

local function LayoutContextBar()
    local barY = -(TITLE_H + TABS_H + 5)
    local periodW, periodGap = 58, 4
    local rightReserved = currentPeriodMode and (4 * periodW + 3 * periodGap + 12) or 0
    for i = 1, 4 do
        local btn = periodButtons[i]
        btn:ClearAllPoints()
        btn:SetSize(periodW, 20)
        btn:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD - (4 - i) * (periodW + periodGap), barY)
    end
    local count = math.max(1, currentSubCount)
    local availLeft = math.max(160, (curW - 2 * PAD) - rightReserved)
    local subGap = 4
    local subW = math.min(96, math.max(64, math.floor((availLeft - (count - 1) * subGap) / count)))
    for i = 1, 5 do
        local btn = subButtons[i]
        btn:ClearAllPoints()
        btn:SetSize(subW, 20)
        btn:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + (i - 1) * (subW + subGap), barY)
    end
end

local function SetSubButtons(items, activeKey, onPick)
    currentSubCount = items and #items or 0
    for i = 1, 5 do
        local btn = subButtons[i]
        local def = items and items[i]
        if def then
            btn.label:SetText(def.label)
            btn.subKey = def.key
            btn.onPick = onPick
            btn:setActive(def.key == activeKey)
            btn:Show()
        else
            btn.subKey = nil
            btn.onPick = nil
            btn:Hide()
        end
    end
    LayoutContextBar()
end

local function SetPeriodBar(mode)
    currentPeriodMode = mode
    local list = (mode == "wealth") and WEALTH_PERIODS or (mode == "daily" and PERIODS or nil)
    local cur = (mode == "wealth") and wealthPeriod or activePeriod
    for i = 1, 4 do
        local btn = periodButtons[i]
        local def = list and list[i]
        if def then
            btn.label:SetText(ns.L[def.labelKey] or def.key)
            btn.periodMode = mode
            btn.periodKey = def.key
            btn:setActive(def.key == cur)
            btn:Show()
        else
            btn.periodMode = nil
            btn.periodKey = nil
            btn:Hide()
        end
    end
    LayoutContextBar()
end

---------------------------------------------------------------------------
-- Tab Renderers
---------------------------------------------------------------------------
local CONTENT_TOP = -(TITLE_H + TABS_H + BAR_H + 10)
local KPI_H = 64

local function LayoutKpis(count)
    local n = count or currentKpiCount or 4
    currentKpiCount = n
    local gap = 8
    local w = math.floor((curW - 2 * PAD - (n - 1) * gap) / n)
    for i = 1, 4 do
        local card = kpiCards[i]
        if i <= n then
            card:ClearAllPoints()
            card:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + (i - 1) * (w + gap), CONTENT_TOP)
            card:SetSize(w, KPI_H)
        end
    end
end

local function WealthChartBoxHeight(chartTop)
    local availH = curH - (-chartTop) - (FOOT_H + PAD)
    return math.max(112, math.min(CHART_H + 34, availH - 130))
end

local function LayoutWealthChart()
    if not lastChartData or not chartBox:IsShown() then return end
    local chartTop = CONTENT_TOP - KPI_H - 10
    local boxH = WealthChartBoxHeight(chartTop)
    chartBox:ClearAllPoints()
    chartBox:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, chartTop)
    chartBox:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, chartTop)
    chartBox:SetHeight(boxH)
    UI.DrawWealthChart(chartBox, curW, wealthPeriod, WEALTH_PERIODS, lastChartData.hist, lastChartData.label, boxH)
    currentTableTop = chartTop - boxH - 10
end

local function RenderOverview()
    local L = ns.L
    chartBox:Hide()
    lastChartData = nil
    settingsBox:Hide()
    SetPeriodBar("daily")
    SetSubButtons(nil)
    LayoutKpis(4)

    local p = AggregatePeriod(activePeriod)
    local accTotal = ns.Wealth.Total()
    local dDay = ns.Wealth.Delta(db.wealth.accountHistory, 86400, accTotal)

    SetKpi(1, L.accountTotal, ns.Money(accTotal), L.period24h .. ": " .. SignedMoney(dDay))
    SetKpi(2, L.lootTotal, ns.Money(p.lootTotal), L.vendorGuaranteed .. ": " .. ns.Money(p.vendorTotal))
    SetKpi(3, L.net, SignedMoney(p.income - p.expense), ColorText("4ce64c", "+" .. ShortMoney(p.income)) .. " / " .. ColorText("f05454", "-" .. ShortMoney(p.expense)))
    SetKpi(4, L.ahSales, ns.Money(p.ah.net), L.salesCount:format(p.ah.sales))

    local list = {}
    local catEntries = {}
    for cat, v in pairs(p.lootByCat or {}) do
        if v > 0 then
            catEntries[#catEntries + 1] = { cat = cat, v = v }
        end
    end
    table.sort(catEntries, function(a, b)
        if a.v ~= b.v then return a.v > b.v end
        local oa = ns.CategoryMeta and ns.CategoryMeta(a.cat).order or 999
        local ob = ns.CategoryMeta and ns.CategoryMeta(b.cat).order or 999
        if oa ~= ob then return oa < ob end
        return a.cat < b.cat
    end)
    for _, entry in ipairs(catEntries) do
        local cat, v = entry.cat, entry.v
        local share = p.lootTotal > 0 and (v / p.lootTotal) or 0
        local meta = ns.CategoryMeta and ns.CategoryMeta(cat)
        list[#list + 1] = {
            cells = { (L[cat] or cat), ColorText("a8998a", L.lootLabel or L.loot), ns.Money(v), ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))) },
            barShare = share,
            barColor = meta and meta.color or nil,
        }
    end
    for _, pair in ipairs({
        { "ah", L.cfAh }, { "dungeon", L.cfDungeon }, { "loot", L.cfLoot }, { "quest", L.cfQuest },
        { "vendor", L.cfVendor }, { "trade", L.cfTrade }, { "mail", L.cfMail }, { "other", L.cfOther },
    }) do
        local v = p.incomeByKind[pair[1]] or 0
        if v > 0 then
            local share = p.income > 0 and (v / p.income) or 0
            list[#list + 1] = {
                cells = { pair[2], ColorText("4ce64c", L.income), ColorText("4ce64c", "+" .. ns.Money(v)), ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))) },
                barShare = share, barColor = { 0.25, 0.75, 0.30 },
            }
        end
    end
    for _, pair in ipairs({
        { "repair", L.cfRepair }, { "ahBuy", L.cfAhBuy }, { "ahDeposit", L.cfAhDeposit },
        { "vendor", L.cfVendorBuy }, { "taxi", L.cfTaxi }, { "trainer", L.cfTrainer },
        { "mail", L.cfMailOut }, { "trade", L.cfTradeOut }, { "other", L.cfOtherOut },
    }) do
        local v = p.expenseByKind[pair[1]] or 0
        if v > 0 then
            local share = p.expense > 0 and (v / p.expense) or 0
            list[#list + 1] = {
                cells = { pair[2], ColorText("f05454", L.expense), ColorText("f05454", "-" .. ns.Money(v)), ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))) },
                barShare = share, barColor = { 0.85, 0.28, 0.28 },
            }
        end
    end
    local items = {}
    for _, it in pairs(p.items) do items[#items + 1] = it end
    table.sort(items, function(a, b) return a.v > b.v end)
    for i = 1, math.min(#items, 12) do
        local it = items[i]
        local share = p.lootTotal > 0 and (it.v / p.lootTotal) or 0
        list[#list + 1] = {
            itemID = it.id,
            cells = { ItemText(it.id, it.name, it.q) .. ColorText("a8998a", " x" .. tostring(it.n)), L[it.cat] or "", ns.Money(it.v), ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))) },
        }
    end

    ConfigureTable(CONTENT_TOP - KPI_H - 10, {
        { label = L.statsSource, w = 0.44, align = "LEFT" },
        { label = L.statsCategory, w = 0.18, align = "LEFT" },
        { label = L.statsAmount, w = 0.24, align = "RIGHT" },
        { label = L.statsShare, w = 0.14, align = "RIGHT" },
    }, list)
end

local function RenderWealth()
    local L = ns.L
    settingsBox:Hide()
    SetPeriodBar("wealth")
    SetSubButtons(nil)
    LayoutKpis(4)

    local total, _, bankMoney, transitTotal = ns.Wealth.Total()
    local selectedEntry = wealthChar and db.wealth.chars[wealthChar] or nil
    if wealthChar and not selectedEntry then wealthChar = nil end

    local hist = selectedEntry and selectedEntry.history or db.wealth.accountHistory
    local curVal = selectedEntry and (selectedEntry.money or 0) or total
    local label = selectedEntry and (selectedEntry.name or wealthChar) or L.wholeAccount

    local d24 = ns.Wealth.Delta(hist, 86400, curVal)
    local d7 = ns.Wealth.Delta(hist, 7 * 86400, curVal)
    local d30 = ns.Wealth.Delta(hist, 30 * 86400, curVal)

    local sub1
    if selectedEntry then
        local pct = total > 0 and math.floor((curVal / total) * 100 + 0.5) or 0
        sub1 = (selectedEntry.realm and selectedEntry.realm ~= "")
            and (("%d%% · %s"):format(pct, selectedEntry.realm))
            or ("%d%%"):format(pct)
    else
        local charCount = 0
        for _ in pairs(db.wealth.chars or {}) do charCount = charCount + 1 end
        sub1 = bankMoney > 0 and (L.accountBank .. ": " .. ShortMoney(bankMoney)) or L.charsCount:format(charCount)
        if transitTotal > 0 then sub1 = sub1 .. " · +" .. ShortMoney(transitTotal) end
    end

    SetKpi(1, label, ns.Money(curVal), sub1)
    SetKpi(2, L.delta24h, SignedMoney(d24), "")
    SetKpi(3, L.delta7d, SignedMoney(d7), "")
    SetKpi(4, L.delta30d, SignedMoney(d30), "")

    local chartTop = CONTENT_TOP - KPI_H - 10
    local boxH = WealthChartBoxHeight(chartTop)
    lastChartData = { hist = hist, label = label }
    chartBox:ClearAllPoints()
    chartBox:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, chartTop)
    chartBox:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, chartTop)
    chartBox:SetHeight(boxH)
    chartBox:Show()
    UI.DrawWealthChart(chartBox, curW, wealthPeriod, WEALTH_PERIODS, hist, label, boxH)

    local chars = {}
    for key, c in pairs(db.wealth.chars or {}) do
        if type(c) == "table" then
            chars[#chars + 1] = { key = key, name = c.name or key, realm = c.realm or "", class = c.class, money = c.money or 0, history = c.history }
        end
    end
    table.sort(chars, function(a, b)
        if a.money ~= b.money then return a.money > b.money end
        return a.key < b.key
    end)

    local list = {}
    for _, c in ipairs(chars) do
        local hex = CLASS_COLORS[c.class] or "f1eadd"
        local nameTxt = ColorText(hex, c.name) .. (c.realm ~= "" and ColorText("a8998a", " - " .. c.realm) or "")
        local share = total > 0 and (c.money / total) or 0
        local cd24 = ns.Wealth.Delta(c.history, 86400, c.money)
        local cd7 = ns.Wealth.Delta(c.history, 7 * 86400, c.money)
        list[#list + 1] = {
            selected = (wealthChar == c.key),
            onClick = function()
                wealthChar = (wealthChar == c.key) and nil or c.key
                Stats.Refresh()
            end,
            barShare = share,
            cells = { nameTxt, ns.Money(c.money), ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))), SignedMoney(cd24), SignedMoney(cd7) },
        }
    end
    if bankMoney > 0 then
        list[#list + 1] = {
            cells = { ColorText("ffd100", L.accountBank), ns.Money(bankMoney), ColorText("a8998a", total > 0 and ("%d%%"):format(math.floor(bankMoney / total * 100 + 0.5)) or ""), "", "" },
        }
    end
    for _, tr in ipairs(db.wealth.transit or {}) do
        list[#list + 1] = {
            cells = { ColorText("7fa7e0", L.inTransit .. ": " .. (tr.from or "?") .. " -> " .. (tr.to or "?")), ns.Money(tr.amount or 0), "", "", "" },
        }
    end

    ConfigureTable(chartTop - boxH - 10, {
        { label = L.statsCharacter, w = 0.34, align = "LEFT" },
        { label = L.statsGold, w = 0.22, align = "RIGHT" },
        { label = L.statsShare, w = 0.10, align = "RIGHT" },
        { label = L.period24h, w = 0.17, align = "RIGHT" },
        { label = L.period7d, w = 0.17, align = "RIGHT" },
    }, list)
end

local function BuildRunTooltip(r)
    return function()
        local L = ns.L
        GameTooltip:SetText(r.instance or "?", 1, 0.82, 0)
        if r.difficulty and r.difficulty ~= "" then
            GameTooltip:AddLine(r.difficulty, 0.75, 0.75, 0.75)
        end
        GameTooltip:AddDoubleLine(L.coins, ns.Money(r.coin or 0), 0.85, 0.85, 0.85, 1, 1, 1)
        GameTooltip:AddDoubleLine(L.lootTotal, ns.Money(r.lootValue or 0), 0.85, 0.85, 0.85, 1, 1, 1)
        local items = {}
        if type(r.items) == "table" then
            if #r.items > 0 then
                items = r.items
            else
                for _, it in pairs(r.items) do items[#items + 1] = it end
                table.sort(items, function(a, b) return (a.value or 0) > (b.value or 0) end)
            end
        end
        if #items > 0 then
            GameTooltip:AddLine(" ")
            for idx = 1, math.min(#items, 8) do
                local it = items[idx]
                local qty = (it.count and it.count > 1) and (" x" .. tostring(it.count)) or ""
                GameTooltip:AddDoubleLine(ItemText(it.id, it.name, it.quality) .. ColorText("a8998a", qty),
                    ns.Money(it.value or 0), 1, 1, 1, 1, 1, 1)
            end
        end
    end
end

local function RenderLoot()
    local L = ns.L
    chartBox:Hide()
    lastChartData = nil
    settingsBox:Hide()
    SetPeriodBar("daily")
    LayoutKpis(4)
    local view = subView.loot or "items"
    SetSubButtons({
        { key = "items", label = L.subTopItems },
        { key = "zones", label = L.subZones },
        { key = "runs", label = L.subRuns },
        { key = "drops", label = L.subDrops },
        { key = "sessions", label = L.subSessions },
    }, view, function(k) subView.loot = k end)

    local p = AggregatePeriod(activePeriod)
    local _, cutoffTs = PeriodCutoffs(activePeriod)

    local filteredRuns = {}
    if db.activeRun and (db.activeRun.started or 0) >= cutoffTs then
        local ar = db.activeRun
        local arTotal = (ar.coin or 0) + (ar.lootValue or 0)
        local arElapsed = math.max(0, time() - (ar.started or time()))
        filteredRuns[#filteredRuns + 1] = {
            started = ar.started, elapsed = arElapsed, instance = ar.instance, difficulty = ar.difficulty,
            coin = ar.coin, lootValue = ar.lootValue, total = arTotal, items = ar.items, isActive = true,
        }
    end
    for i = #(db.runs or {}), 1, -1 do
        local r = db.runs[i]
        if r and (r.started or 0) >= cutoffTs then
            filteredRuns[#filteredRuns + 1] = r
        end
    end

    local filteredDrops = {}
    for i = #(db.drops or {}), 1, -1 do
        local dr = db.drops[i]
        if dr and (dr.t or 0) >= cutoffTs then
            filteredDrops[#filteredDrops + 1] = dr
        end
    end

    SetKpi(1, L.lootTotal, ns.Money(p.lootTotal), L.statsDays .. ": " .. tostring(p.days))
    SetKpi(2, L.vendorGuaranteed, ns.Money(p.vendorTotal), "")
    SetKpi(3, L.subRuns, tostring(#filteredRuns), "")
    SetKpi(4, L.statsDrops, tostring(#filteredDrops), "")

    local list = {}
    local tableTop = CONTENT_TOP - KPI_H - 10
    if view == "items" then
        local items = {}
        for _, it in pairs(p.items) do items[#items + 1] = it end
        table.sort(items, function(a, b) return a.v > b.v end)
        for _, it in ipairs(items) do
            list[#list + 1] = {
                itemID = it.id,
                cells = { ItemText(it.id, it.name, it.q), L[it.cat] or "", tostring(it.n), ns.Money(it.v), ColorText("a8998a", ns.Money(it.vv)) },
            }
        end
        ConfigureTable(tableTop, {
            { label = L.statsItem, w = 0.38, align = "LEFT" },
            { label = L.statsCategory, w = 0.14, align = "LEFT" },
            { label = L.statsCount, w = 0.10, align = "RIGHT" },
            { label = L.statsValue, w = 0.20, align = "RIGHT" },
            { label = L.statsVendor, w = 0.18, align = "RIGHT" },
        }, list)
    elseif view == "zones" then
        local zones = {}
        for _, z in pairs(p.zones) do zones[#zones + 1] = z end
        table.sort(zones, function(a, b) return a.v > b.v end)
        for _, z in ipairs(zones) do
            local gph = (z.t >= 60) and ns.Money(z.v / z.t * 3600) or ColorText("75695c", "--")
            local share = p.lootTotal > 0 and (z.v / p.lootTotal) or 0
            list[#list + 1] = {
                barShare = share,
                cells = { z.zone, ns.Money(z.v), z.c > 0 and ns.Money(z.c) or ColorText("75695c", "-"), z.t > 0 and Duration(z.t) or ColorText("75695c", "-"), gph },
            }
        end
        ConfigureTable(tableTop, {
            { label = L.statsZone, w = 0.34, align = "LEFT" },
            { label = L.statsGold, w = 0.20, align = "RIGHT" },
            { label = L.coins, w = 0.16, align = "RIGHT" },
            { label = L.statsTime, w = 0.12, align = "RIGHT" },
            { label = L.statsPerHour, w = 0.18, align = "RIGHT" },
        }, list)
    elseif view == "runs" then
        for _, r in ipairs(filteredRuns) do
            local gph = (r.elapsed and r.elapsed >= 60) and ns.Money((r.total or 0) / r.elapsed * 3600) or ColorText("75695c", "--")
            local instName = r.instance or "?"
            if r.difficulty and r.difficulty ~= "" then
                instName = instName .. ColorText("a8998a", " (" .. r.difficulty .. ")")
            end
            if r.isActive then
                instName = instName .. " " .. ColorText("4ce64c", "[" .. (L.activeRunTag or "active") .. "]")
            end
            list[#list + 1] = {
                onTooltip = BuildRunTooltip(r),
                cells = { ColorText("a8998a", date("%m-%d %H:%M", r.started or 0)), instName, Duration(r.elapsed), ns.Money(r.total or 0), gph },
            }
        end
        ConfigureTable(tableTop, {
            { label = L.statsWhen, w = 0.18, align = "LEFT" },
            { label = L.statsInstance, w = 0.34, align = "LEFT" },
            { label = L.statsDuration, w = 0.12, align = "RIGHT" },
            { label = L.statsGold, w = 0.18, align = "RIGHT" },
            { label = L.statsPerHour, w = 0.18, align = "RIGHT" },
        }, list)
    elseif view == "drops" then
        for _, dr in ipairs(filteredDrops) do
            local qty = (dr.count and dr.count > 1) and ColorText("a8998a", " x" .. tostring(dr.count)) or ""
            list[#list + 1] = {
                itemID = dr.id,
                cells = { ColorText("a8998a", date("%m-%d %H:%M", dr.t or 0)), ItemText(dr.id, dr.name, dr.quality) .. qty, dr.zone or "?", ColorText("a8998a", dr.char or ""), ns.Money(dr.value or 0) },
            }
        end
        ConfigureTable(tableTop, {
            { label = L.statsWhen, w = 0.16, align = "LEFT" },
            { label = L.statsItem, w = 0.34, align = "LEFT" },
            { label = L.statsZone, w = 0.18, align = "LEFT" },
            { label = L.statsCharacter, w = 0.15, align = "LEFT" },
            { label = L.statsValue, w = 0.17, align = "RIGHT" },
        }, list)
    else
        for i = #(db.history or {}), 1, -1 do
            local h = db.history[i]
            local ts = h and (h.started or h.archived or 0) or 0
            if h and ts >= cutoffTs then
                local tot = 0
                for _, v in pairs(h.gold or {}) do tot = tot + v end
                local gph = (h.elapsed and h.elapsed >= 60) and ns.Money(tot / h.elapsed * 3600) or ColorText("75695c", "--")
                local zNames = {}
                for zn in pairs(h.zones or {}) do zNames[#zNames + 1] = zn end
                table.sort(zNames)
                local zoneStr = #zNames > 0 and table.concat(zNames, ", ") or ColorText("75695c", "-")
                list[#list + 1] = {
                    cells = { ColorText("a8998a", date("%m-%d %H:%M", ts)), zoneStr, Duration(h.elapsed), ns.Money(tot), gph },
                }
            end
        end
        ConfigureTable(tableTop, {
            { label = L.statsWhen, w = 0.18, align = "LEFT" },
            { label = L.zones, w = 0.34, align = "LEFT" },
            { label = L.statsDuration, w = 0.12, align = "RIGHT" },
            { label = L.statsGold, w = 0.18, align = "RIGHT" },
            { label = L.statsPerHour, w = 0.18, align = "RIGHT" },
        }, list)
    end
end

local function RenderAH()
    local L = ns.L
    chartBox:Hide()
    lastChartData = nil
    settingsBox:Hide()
    SetPeriodBar("daily")
    LayoutKpis(4)
    local view = subView.ah or "sales"
    SetSubButtons({
        { key = "sales", label = L.subAhSales },
        { key = "top", label = L.subAhTop },
    }, view, function(k) subView.ah = k end)

    local p = AggregatePeriod(activePeriod)
    local _, cutoffTs = PeriodCutoffs(activePeriod)
    local pendingMail, listedCopper, listedCount = 0, 0, 0
    for _, ap in pairs(db.ahPending or {}) do
        pendingMail = pendingMail + (ap.pendingMailCopper or 0)
        listedCopper = listedCopper + (ap.listedCopper or 0)
        listedCount = listedCount + (ap.listedCount or 0)
    end

    SetKpi(1, L.ahSales, ColorText("4ce64c", ns.Money(p.ah.net)), L.salesCount:format(p.ah.sales) .. " · " .. L.gross .. ": " .. ShortMoney(p.ah.gross))
    SetKpi(2, L.ahCut, ColorText("f05454", ns.Money(p.ah.cut)), "")
    SetKpi(3, L.ahBuys, ns.Money(p.ah.buyTotal), L.buysCount:format(p.ah.buys))
    SetKpi(4, L.ahPending, ns.Money(pendingMail), L.ahListed:format(listedCount) .. " (" .. ShortMoney(listedCopper) .. ")")

    local list = {}
    local tableTop = CONTENT_TOP - KPI_H - 10
    if view == "sales" then
        for i = #(db.ledger or {}), 1, -1 do
            local e = db.ledger[i]
            if e and e.kind == "ah" and e.dir == "in" and (e.t or 0) >= cutoffTs then
                local qty = (e.count and e.count > 1) and (" x" .. tostring(e.count)) or ""
                local q = ItemQualityByID(e.itemID)
                list[#list + 1] = {
                    itemID = e.itemID,
                    cells = {
                        ColorText("a8998a", date("%m-%d %H:%M", e.t or 0)),
                        ItemText(e.itemID, e.item or L.cfAh, q) .. ColorText("a8998a", qty),
                        ColorText("a8998a", e.counterparty or "-"),
                        ColorText("f05454", e.cut and e.cut > 0 and ("-" .. ShortMoney(e.cut)) or "-"),
                        ColorText("4ce64c", ns.Money(SaleNet(e))),
                    },
                }
            end
        end
        ConfigureTable(tableTop, {
            { label = L.statsWhen, w = 0.16, align = "LEFT" },
            { label = L.statsItem, w = 0.34, align = "LEFT" },
            { label = L.statsBuyer, w = 0.18, align = "LEFT" },
            { label = L.ahCut, w = 0.14, align = "RIGHT" },
            { label = L.net, w = 0.18, align = "RIGHT" },
        }, list)
    else
        local byItem = {}
        for _, e in ipairs(db.ledger or {}) do
            if e and e.kind == "ah" and e.dir == "in" and (e.t or 0) >= cutoffTs then
                local key = e.itemID and ("id:" .. tostring(e.itemID)) or ("n:" .. (e.item or "?"))
                local agg = byItem[key]
                if not agg then
                    agg = { name = e.item or "?", itemID = e.itemID, sales = 0, count = 0, cut = 0, net = 0 }
                    byItem[key] = agg
                else
                    if e.item and e.item ~= "" then agg.name = e.item end
                    if not agg.itemID and e.itemID then agg.itemID = e.itemID end
                end
                agg.sales = agg.sales + 1
                agg.count = agg.count + (e.count or 1)
                agg.cut = agg.cut + (e.cut or 0)
                agg.net = agg.net + SaleNet(e)
            end
        end
        local top = {}
        for _, agg in pairs(byItem) do top[#top + 1] = agg end
        table.sort(top, function(a, b) return a.net > b.net end)
        for _, it in ipairs(top) do
            local avg = it.count > 0 and math.floor(it.net / it.count + 0.5) or 0
            local q = ItemQualityByID(it.itemID)
            list[#list + 1] = {
                itemID = it.itemID,
                cells = { ItemText(it.itemID, it.name, q), tostring(it.count), ns.Money(avg), ColorText("f05454", ShortMoney(it.cut)), ColorText("4ce64c", ns.Money(it.net)) },
            }
        end
        ConfigureTable(tableTop, {
            { label = L.statsItem, w = 0.40, align = "LEFT" },
            { label = L.statsCount, w = 0.10, align = "RIGHT" },
            { label = L.statsAvgPrice or L.statsValue, w = 0.18, align = "RIGHT" },
            { label = L.ahCut, w = 0.14, align = "RIGHT" },
            { label = L.net, w = 0.18, align = "RIGHT" },
        }, list)
    end
end

local function RenderCashflow()
    local L = ns.L
    chartBox:Hide()
    lastChartData = nil
    settingsBox:Hide()
    SetPeriodBar("daily")
    LayoutKpis(3)
    local view = subView.cashflow or "cats"
    SetSubButtons({
        { key = "cats", label = L.subCfCats },
        { key = "ledger", label = L.subCfLedger },
        { key = "daily", label = L.subCfDaily },
    }, view, function(k) subView.cashflow = k end)

    local p = AggregatePeriod(activePeriod)
    local cutoffKey, cutoffTs = PeriodCutoffs(activePeriod)
    SetKpi(1, L.income, ColorText("4ce64c", ns.Money(p.income)), "")
    SetKpi(2, L.expense, ColorText("f05454", ns.Money(p.expense)), "")
    SetKpi(3, L.net, SignedMoney(p.income - p.expense), "")
    SetKpi(4, nil)

    local inLabels = { ah = L.cfAh, dungeon = L.cfDungeon, loot = L.cfLoot, quest = L.cfQuest, vendor = L.cfVendor, trade = L.cfTrade, mail = L.cfMail, other = L.cfOther }
    local outLabels = { repair = L.cfRepair, ahBuy = L.cfAhBuy, ahDeposit = L.cfAhDeposit, vendor = L.cfVendorBuy, taxi = L.cfTaxi, trainer = L.cfTrainer, mail = L.cfMailOut, trade = L.cfTradeOut, other = L.cfOtherOut }

    local list = {}
    local tableTop = CONTENT_TOP - KPI_H - 10
    if view == "cats" then
        for k, v in pairs(p.incomeByKind) do
            if v > 0 then
                local share = p.income > 0 and (v / p.income) or 0
                list[#list + 1] = {
                    sortV = v, barShare = share, barColor = { 0.25, 0.75, 0.30 },
                    cells = { inLabels[k] or k, ColorText("4ce64c", L.income), ColorText("4ce64c", "+" .. ns.Money(v)), ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))) },
                }
            end
        end
        for k, v in pairs(p.expenseByKind) do
            if v > 0 then
                local share = p.expense > 0 and (v / p.expense) or 0
                list[#list + 1] = {
                    sortV = -v, barShare = share, barColor = { 0.85, 0.28, 0.28 },
                    cells = { outLabels[k] or k, ColorText("f05454", L.expense), ColorText("f05454", "-" .. ns.Money(v)), ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))) },
                }
            end
        end
        table.sort(list, function(a, b) return a.sortV > b.sortV end)
        ConfigureTable(tableTop, {
            { label = L.statsSource, w = 0.42, align = "LEFT" },
            { label = L.statsCategory, w = 0.18, align = "LEFT" },
            { label = L.statsAmount, w = 0.26, align = "RIGHT" },
            { label = L.statsShare, w = 0.14, align = "RIGHT" },
        }, list)
    elseif view == "ledger" then
        for i = #(db.ledger or {}), 1, -1 do
            local e = db.ledger[i]
            if e and (e.t or 0) >= cutoffTs then
                local lbl = (e.dir == "in" and inLabels[e.kind] or outLabels[e.kind]) or e.kind or "?"
                local det = e.item and ((e.count and e.count > 1) and (e.item .. " x" .. e.count) or e.item) or e.counterparty or e.note or "-"
                local amt = e.dir == "in" and SignedMoney(e.amount or 0) or SignedMoney(-(e.amount or 0))
                list[#list + 1] = {
                    itemID = e.itemID,
                    cells = { ColorText("a8998a", date("%m-%d %H:%M", e.t or 0)), lbl, ColorText("a8998a", det), ColorText("a8998a", e.char or ""), amt },
                }
            end
        end
        ConfigureTable(tableTop, {
            { label = L.statsWhen, w = 0.16, align = "LEFT" },
            { label = L.statsCategory, w = 0.22, align = "LEFT" },
            { label = L.statsDetails, w = 0.28, align = "LEFT" },
            { label = L.statsCharacter, w = 0.16, align = "LEFT" },
            { label = L.statsAmount, w = 0.18, align = "RIGHT" },
        }, list)
    else
        local days = {}
        for dayKey, d in pairs(db.daily or {}) do
            if type(d) == "table" and (not cutoffKey or dayKey >= cutoffKey) then
                days[#days + 1] = { key = dayKey, d = d }
            end
        end
        table.sort(days, function(a, b) return a.key > b.key end)
        for _, item in ipairs(days) do
            local d = item.d
            local lootV, inc, exp = 0, 0, 0
            for _, lb in pairs(d.loot or {}) do lootV = lootV + (lb.v or 0) end
            for _, v in pairs((d.cashflow and d.cashflow.income) or {}) do inc = inc + v end
            for _, v in pairs((d.cashflow and d.cashflow.expense) or {}) do exp = exp + v end
            local ahNet = (d.ah and d.ah.net) or 0
            list[#list + 1] = {
                cells = { item.key, ns.Money(lootV), ahNet > 0 and ns.Money(ahNet) or ColorText("75695c", "-"), ColorText("4ce64c", ShortMoney(inc)) .. " / " .. ColorText("f05454", ShortMoney(exp)), SignedMoney(inc - exp) },
            }
        end
        ConfigureTable(tableTop, {
            { label = L.statsDay, w = 0.18, align = "LEFT" },
            { label = L.lootLabel or L.loot, w = 0.20, align = "RIGHT" },
            { label = L.ahSales, w = 0.18, align = "RIGHT" },
            { label = L.income .. " / " .. L.expense, w = 0.24, align = "RIGHT" },
            { label = L.net, w = 0.20, align = "RIGHT" },
        }, list)
    end
end

local function RenderSettings()
    chartBox:Hide()
    lastChartData = nil
    tablePanel:Hide()
    currentTableTop = nil
    SetPeriodBar(nil)
    SetSubButtons(nil)
    for i = 1, 4 do SetKpi(i, nil) end
    footLeft:SetText("")
    settingsBox:Show()
    settingsBox.layout()
    settingsBox.refresh()
end

local RENDERERS = {
    overview = RenderOverview,
    wealth = RenderWealth,
    loot = RenderLoot,
    ah = RenderAH,
    cashflow = RenderCashflow,
    settings = RenderSettings,
}

---------------------------------------------------------------------------
-- In-Game Settings Panel (flat WoWToolsForever checkboxes & buttons)
---------------------------------------------------------------------------
local function BuildSettingsBox(parent)
    local box = CreateFrame("Frame", nil, parent)
    box:SetPoint("TOPLEFT", PAD, CONTENT_TOP)
    box:SetPoint("BOTTOMRIGHT", -PAD, FOOT_H + PAD)
    box.box = frameBox(box, THEME.panel, THEME.borderSubtle)
    box:Hide()

    local updaters = {}
    local checkItems = {}
    local cyclerItems = {}
    local y = -18

    local function AddCheck(labelKey, getFn, setFn)
        local cb = CreateFrame("CheckButton", nil, box)
        cb:SetSize(16, 16)
        cb:SetPoint("TOPLEFT", 16, y)
        cb.box = frameBox(cb, THEME.card, THEME.border)
        local check = cb:CreateTexture(nil, "OVERLAY")
        check:SetTexture(CHECK_TEX)
        check:SetSize(18, 18)
        check:SetPoint("CENTER", cb, "CENTER", 0, 0)
        check:SetVertexColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
        if cb.SetCheckedTexture then cb:SetCheckedTexture(check) end
        cb.checkTex = check

        local text = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        text:SetPoint("LEFT", cb, "RIGHT", 9, 0)
        text:SetJustifyH("LEFT")
        text:SetWordWrap(false)
        text:SetText(ns.L[labelKey] or labelKey)
        text:SetTextColor(THEME.text[1], THEME.text[2], THEME.text[3])

        local function sync()
            local on = getFn() and true or false
            if cb.SetChecked then cb:SetChecked(on) end
            check:SetShown(on)
        end
        cb:SetScript("OnClick", function()
            setFn(not getFn())
            sync()
            if ns.ApplyLiveSettings then ns.ApplyLiveSettings() end
        end)
        cb:SetScript("OnEnter", function(self) self.box:setBorder(THEME.borderHi) end)
        cb:SetScript("OnLeave", function(self) self.box:setBorder(THEME.border) end)
        updaters[#updaters + 1] = sync
        checkItems[#checkItems + 1] = { cb = cb, text = text, labelKey = labelKey }
        y = y - 28
    end

    AddCheck("setShown", function() return not db.hidden end, function(v) db.hidden = not v or nil end)
    AddCheck("setResume", function() return ns.Setting("resumeAfterReload") end, function(v) db.settings.resumeAfterReload = v end)
    AddCheck("setAutoStart", function() return ns.Setting("autoStart") end, function(v) db.settings.autoStart = v end)
    AddCheck("setTrackAlways", function() return ns.Setting("trackAlways") end, function(v) db.settings.trackAlways = v end)
    AddCheck("setAhCut", function() return ns.Setting("deductAhCut") end, function(v) db.settings.deductAhCut = v end)
    AddCheck("setVendorFloor", function() return ns.Setting("vendorFloor") end, function(v) db.settings.vendorFloor = v end)

    local ry = -16
    local function AddCycler(labelKey, valuesList, getFn, setFn, fmtFn)
        local row = CreateFrame("Frame", nil, box)
        row:SetPoint("TOPRIGHT", -16, ry)
        row:SetSize(330, 24)
        local btn = flatButton(row, "ghost")
        btn:SetPoint("RIGHT", 0, 0)
        btn:SetSize(156, 22)

        local lbl = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        lbl:SetPoint("LEFT", 0, 0)
        lbl:SetPoint("RIGHT", btn, "LEFT", -8, 0)
        lbl:SetJustifyH("LEFT")
        lbl:SetWordWrap(false)
        lbl:SetText(ns.L[labelKey] or labelKey)
        lbl:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])

        local function sync()
            btn.label:SetText(fmtFn(getFn()))
        end
        btn:SetScript("OnClick", function()
            local cur = getFn()
            local idx = 1
            for i, v in ipairs(valuesList) do
                if v == cur then idx = i break end
            end
            setFn(valuesList[(idx % #valuesList) + 1])
            sync()
            if ns.ApplyLiveSettings then ns.ApplyLiveSettings() end
        end)
        updaters[#updaters + 1] = sync
        cyclerItems[#cyclerItems + 1] = { row = row, lbl = lbl, btn = btn, labelKey = labelKey }
        ry = ry - 30
    end

    AddCycler("setPriceSource", { "auctionator", "vendor" },
        function() return ns.Setting("priceSource") end,
        function(v) db.settings.priceSource = v end,
        function(v) return v == "vendor" and ns.L.setPriceVendor or ns.L.setPriceAh end)

    AddCycler("setLanguage", { "auto", "en", "de" },
        function() return ns.Setting("language") end,
        function(v)
            db.settings.language = v
            if ns.ApplyLanguage then ns.ApplyLanguage() end
        end,
        function(v) return v == "en" and ns.L.langEn or v == "de" and ns.L.langDe or ns.L.langAuto end)

    AddCycler("setScale", { 0.8, 0.9, 1, 1.1, 1.25, 1.5 },
        function() return ns.Setting("scale") end,
        function(v) db.settings.scale = v end,
        function(v) return ("%d%%"):format(math.floor(v * 100 + 0.5)) end)

    AddCycler("setTooltipItems", { 4, 6, 10, 15, 20 },
        function() return ns.Setting("tooltipItems") end,
        function(v) db.settings.tooltipItems = v end,
        function(v) return tostring(v) end)

    AddCycler("setWealthInterval", { 60, 300, 900, 1800 },
        function() return ns.Setting("wealthInterval") end,
        function(v) db.settings.wealthInterval = v end,
        function(v) return ns.L.optMinutes:format(math.floor(v / 60)) end)

    AddCycler("setDropQuality", { 2, 3, 4, 5 },
        function() return ns.Setting("minDropQuality") end,
        function(v) db.settings.minDropQuality = v end,
        function(v) return ColorText(QUALITY_COLORS[v], ns.L["q" .. tostring(v)] or tostring(v)) end)

    AddCycler("setDropValue", { 0, 10000, 50000, 100000, 500000 },
        function() return ns.Setting("minDropValue") end,
        function(v) db.settings.minDropValue = v end,
        function(v) return v == 0 and ns.L.optOff or ShortMoney(v) end)

    AddCycler("setAhMinValue", { 0, 5000, 10000, 50000, 100000 },
        function() return ns.Setting("ahMinValue") end,
        function(v) db.settings.ahMinValue = v end,
        function(v) return v == 0 and ns.L.optOff or ShortMoney(v) end)

    box.layout = function()
        local innerW = math.max(400, (curW - 2 * PAD) - 32)
        local gap = 20
        local leftW = math.floor((innerW - gap) * 0.50)
        local rightW = math.max(240, innerW - gap - leftW)
        local btnW = math.min(156, math.max(120, math.floor(rightW * 0.48)))
        for _, item in ipairs(checkItems) do
            item.text:SetWidth(math.max(100, leftW - 28))
            if item.cb.SetHitRectInsets then
                item.cb:SetHitRectInsets(0, -math.max(80, leftW - 20), -4, -4)
            end
        end
        for _, item in ipairs(cyclerItems) do
            item.row:SetWidth(rightW)
            item.btn:SetWidth(btnW)
        end
    end

    box.applyLanguage = function()
        for _, item in ipairs(checkItems) do
            item.text:SetText(ns.L[item.labelKey] or item.labelKey)
        end
        for _, item in ipairs(cyclerItems) do
            item.lbl:SetText(ns.L[item.labelKey] or item.labelKey)
        end
    end

    box.refresh = function()
        for _, fn in ipairs(updaters) do fn() end
    end
    return box
end

---------------------------------------------------------------------------
-- Tab Painting & Frame Construction
---------------------------------------------------------------------------
local function PaintTab(tab)
    if tab.active then
        colorTex(tab.bg, THEME.tabActive)
        tab.bg:Show()
        tab.bar:Show()
        tab.label:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
    elseif tab.hovered then
        colorTex(tab.bg, THEME.tabHover)
        tab.bg:Show()
        tab.bar:Hide()
        tab.label:SetTextColor(THEME.text[1], THEME.text[2], THEME.text[3])
    else
        tab.bg:Hide()
        tab.bar:Hide()
        tab.label:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])
    end
end

local function UpdateTabVisuals()
    local tabW = math.floor((curW - 2) / #TABS)
    for i, key in ipairs(TABS) do
        local tab = tabButtons[key]
        tab.active = (key == activeTab)
        tab:ClearAllPoints()
        tab:SetPoint("TOPLEFT", frame, "TOPLEFT", 1 + (i - 1) * tabW, -(TITLE_H + 1))
        tab:SetSize(i == #TABS and (curW - 2 - (i - 1) * tabW) or tabW, TABS_H - 1)
        PaintTab(tab)
    end
end

local function RelayoutOnResize()
    if not frame or not db then return end
    UpdateTabVisuals()
    LayoutContextBar()
    if activeTab == "settings" then
        settingsBox.layout()
        return
    end
    LayoutKpis(currentKpiCount)
    if activeTab == "wealth" then
        LayoutWealthChart()
    end
    RenderTableView()
end

local function BuildGrip()
    local grip = CreateFrame("Button", nil, frame)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -3, 3)
    local dots = {}
    for _, pos in ipairs({ { 11, 3 }, { 7, 3 }, { 3, 3 }, { 11, 7 }, { 7, 7 }, { 11, 11 } }) do
        local dot = solid(grip, "ARTWORK", THEME.border, 1)
        dot:SetSize(2, 2)
        dot:SetPoint("BOTTOMLEFT", grip, "BOTTOMLEFT", pos[1], pos[2])
        dots[#dots + 1] = dot
    end
    if grip.RegisterForClicks then grip:RegisterForClicks("RightButtonUp") end
    grip:SetScript("OnMouseDown", function(_, button)
        if button ~= "LeftButton" then return end
        local left = frame.GetLeft and frame:GetLeft()
        local top = frame.GetTop and frame:GetTop()
        if type(left) == "number" and type(top) == "number" then
            frame:ClearAllPoints()
            frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
        end
        frame.sizing = true
        if frame.StartSizing then frame:StartSizing("BOTTOMRIGHT") end
    end)
    grip:SetScript("OnMouseUp", function()
        if not frame.sizing then return end
        frame.sizing = false
        if frame.StopMovingOrSizing then frame:StopMovingOrSizing() end
        SavePlace()
        Stats.Refresh()
    end)
    grip:SetScript("OnClick", function()
        curW, curH = DEFAULT_W, DEFAULT_H
        frame:SetSize(curW, curH)
        if db then db.statsSize = nil end
        RelayoutOnResize()
    end)
    grip:SetScript("OnEnter", function(self)
        for _, dot in ipairs(dots) do colorTex(dot, THEME.gold) end
        if type(SetCursor) == "function" then pcall(SetCursor, "UI_RESIZE_CURSOR") end
        if GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
            GameTooltip:SetText(ns.L.resizeTip, 0.85, 0.85, 0.85)
            GameTooltip:Show()
        end
    end)
    grip:SetScript("OnLeave", function()
        for _, dot in ipairs(dots) do colorTex(dot, THEME.border) end
        if type(SetCursor) == "function" then pcall(SetCursor, nil) end
        if GameTooltip then GameTooltip:Hide() end
    end)
    grip:SetScript("OnHide", function()
        if frame and frame.sizing then
            frame.sizing = false
            if frame.StopMovingOrSizing then frame:StopMovingOrSizing() end
        end
    end)
    return grip
end

local function BuildFrame()
    if frame then return end
    local L = ns.L
    if db and type(db.statsSize) == "table" then
        curW, curH = ClampSize(db.statsSize[1], db.statsSize[2])
    end

    frame = CreateFrame("Frame", "GoldPerHourStatsFrame", UIParent)
    frame:SetSize(curW, curH)
    if db and type(db.statsPos) == "table" then
        frame:SetPoint(db.statsPos[1], UIParent, db.statsPos[2], db.statsPos[3], db.statsPos[4])
    else
        frame:SetPoint("CENTER")
    end
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    if frame.SetToplevel then frame:SetToplevel(true) end
    if frame.SetResizable then frame:SetResizable(true) end
    if frame.SetResizeBounds then frame:SetResizeBounds(MIN_W, MIN_H, MAX_W, MAX_H) end
    frame:EnableMouse(true)
    frame:EnableMouseWheel(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePlace()
    end)
    frame:SetScript("OnSizeChanged", function(_, w, h)
        if type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then
            local nw, nh = ClampSize(w, h)
            if nw ~= curW or nh ~= curH then
                curW, curH = nw, nh
                RelayoutOnResize()
            end
        end
    end)
    frame:SetScript("OnMouseWheel", function(_, delta)
        if activeTab == "settings" then return end
        local maxOff = math.max(0, #currentRows - currentVisibleCount)
        local nextOff = math.max(0, math.min(maxOff, scrollOffset + (delta > 0 and -3 or 3)))
        if nextOff ~= scrollOffset then
            scrollOffset = nextOff
            RenderTableView()
        end
    end)

    -- Outer 1px black edge + crisp 1px bronze frame + warm dark stone canvas.
    frameBox(frame, nil, THEME.outerShadow, -1)
    frameBox(frame, THEME.bg, THEME.border, 0)
    frame:Hide()

    if type(UISpecialFrames) == "table" then
        table.insert(UISpecialFrames, "GoldPerHourStatsFrame")
    end

    -- Title bar (36px)
    local titleBg = solid(frame, "BACKGROUND", THEME.bar, -4)
    titleBg:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
    titleBg:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -1)
    titleBg:SetHeight(TITLE_H - 1)
    divider(frame, "TOPLEFT", 1, -TITLE_H, "TOPRIGHT", -1, -TITLE_H)

    local logoFrame = CreateFrame("Frame", nil, frame)
    logoFrame:SetSize(22, 22)
    logoFrame:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -7)
    frameBox(logoFrame, nil, THEME.borderHi, 0)
    local logo = logoFrame:CreateTexture(nil, "ARTWORK")
    logo:SetPoint("TOPLEFT", 1, -1)
    logo:SetPoint("BOTTOMRIGHT", -1, 1)
    logo:SetTexture(LOGO)
    logo:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    titleFS = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    titleFS:SetPoint("LEFT", logoFrame, "RIGHT", 9, 0)
    titleFS:SetText(L.statsTitle)
    titleFS:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])

    local close = CreateFrame("Button", nil, frame)
    close:SetSize(24, 24)
    close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -6)
    close.box = frameBox(close, THEME.ghost, THEME.borderSubtle)
    local xText = close:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    xText:SetPoint("CENTER", close, "CENTER", 0, 1)
    xText:SetText("\195\151")
    xText:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])
    close:SetScript("OnEnter", function()
        close.box:setBg(THEME.closeHover)
        close.box:setBorder(THEME.primaryBorder)
        xText:SetTextColor(1, 1, 1)
    end)
    close:SetScript("OnLeave", function()
        close.box:setBg(THEME.ghost)
        close.box:setBorder(THEME.borderSubtle)
        xText:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])
    end)
    close:SetScript("OnClick", function() frame:Hide() end)

    titleSub = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    titleSub:SetPoint("LEFT", titleFS, "RIGHT", 12, 0)
    titleSub:SetPoint("RIGHT", close, "LEFT", -10, 0)
    titleSub:SetJustifyH("RIGHT")
    titleSub:SetWordWrap(false)
    titleSub:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])

    -- Tab strip (30px) + context/filter bar (30px)
    local tabStripBg = solid(frame, "BACKGROUND", THEME.tabs, -4)
    tabStripBg:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -(TITLE_H + 1))
    tabStripBg:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -(TITLE_H + 1))
    tabStripBg:SetHeight(TABS_H - 1)
    divider(frame, "TOPLEFT", 1, -(TITLE_H + TABS_H), "TOPRIGHT", -1, -(TITLE_H + TABS_H))

    local barBg = solid(frame, "BACKGROUND", THEME.noteBar, -4)
    barBg:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -(TITLE_H + TABS_H + 1))
    barBg:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -(TITLE_H + TABS_H + 1))
    barBg:SetHeight(BAR_H - 1)
    divider(frame, "TOPLEFT", 1, -(TITLE_H + TABS_H + BAR_H), "TOPRIGHT", -1, -(TITLE_H + TABS_H + BAR_H))

    tabButtons = {}
    for _, key in ipairs(TABS) do
        local tab = CreateFrame("Button", nil, frame)
        tab.bg = solid(tab, "BACKGROUND", THEME.tabActive, -2)
        tab.bg:SetAllPoints()
        tab.bg:Hide()
        tab.bar = solid(tab, "OVERLAY", THEME.gold, 2)
        tab.bar:SetHeight(2)
        tab.bar:SetPoint("BOTTOMLEFT", tab, "BOTTOMLEFT", 0, 0)
        tab.bar:SetPoint("BOTTOMRIGHT", tab, "BOTTOMRIGHT", 0, 0)
        tab.bar:Hide()
        tab.label = tab:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        tab.label:SetPoint("LEFT", tab, "LEFT", 6, 0)
        tab.label:SetPoint("RIGHT", tab, "RIGHT", -6, 0)
        tab.label:SetJustifyH("CENTER")
        tab.label:SetWordWrap(false)
        tab.label:SetText(L[TAB_LABEL_KEYS[key]] or key)
        tab:SetScript("OnEnter", function(self) self.hovered = true; PaintTab(self) end)
        tab:SetScript("OnLeave", function(self) self.hovered = false; PaintTab(self) end)
        tab:SetScript("OnClick", function()
            activeTab = key
            scrollOffset = 0
            Stats.Refresh()
        end)
        tabButtons[key] = tab
    end

    -- Sub-view buttons (left of context bar; single static OnClick bound once)
    subButtons = {}
    for i = 1, 5 do
        local btn = flatButton(frame, "ghost")
        btn:SetScript("OnClick", function(self)
            if not self.subKey or not self.onPick then return end
            scrollOffset = 0
            self.onPick(self.subKey)
            Stats.Refresh()
        end)
        btn:Hide()
        subButtons[i] = btn
    end

    -- Period filter buttons (right of context bar; single static OnClick bound once)
    periodButtons = {}
    for i = 1, 4 do
        local btn = flatButton(frame, "ghost")
        btn:SetScript("OnClick", function(self)
            if not self.periodKey then return end
            scrollOffset = 0
            if self.periodMode == "wealth" then
                wealthPeriod = self.periodKey
            else
                activePeriod = self.periodKey
            end
            Stats.Refresh()
        end)
        btn:Hide()
        periodButtons[i] = btn
    end
    LayoutContextBar()

    -- 4 KPI Cards (THEME.card + THEME.borderSubtle + goldSoft top edge)
    kpiCards = {}
    for i = 1, 4 do
        local card = CreateFrame("Frame", nil, frame)
        card.box = frameBox(card, THEME.card, THEME.borderSubtle)
        local topAccent = solid(card, "ARTWORK", THEME.goldSoft, 1)
        topAccent:SetPoint("TOPLEFT", 1, -1)
        topAccent:SetPoint("TOPRIGHT", -1, -1)
        topAccent:SetHeight(1)

        card.title = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        card.title:SetPoint("TOPLEFT", 10, -8)
        card.title:SetPoint("TOPRIGHT", -10, -8)
        card.title:SetJustifyH("LEFT")
        card.title:SetWordWrap(false)
        card.title:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])

        card.value = card:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        card.value:SetPoint("TOPLEFT", 10, -24)
        card.value:SetPoint("TOPRIGHT", -10, -24)
        card.value:SetJustifyH("LEFT")
        card.value:SetWordWrap(false)
        card.value:SetTextColor(THEME.text[1], THEME.text[2], THEME.text[3])

        card.sub = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        card.sub:SetPoint("TOPLEFT", 10, -45)
        card.sub:SetPoint("TOPRIGHT", -10, -45)
        card.sub:SetJustifyH("LEFT")
        card.sub:SetWordWrap(false)
        card.sub:SetTextColor(THEME.dim[1], THEME.dim[2], THEME.dim[3])
        kpiCards[i] = card
    end

    -- Interactive Wealth Chart container
    chartBox = BuildChart(frame)

    -- Inset table panel (THEME.panel + THEME.borderSubtle) with header strip & thin scrollbar
    tablePanel = CreateFrame("Frame", nil, frame)
    tablePanel.box = frameBox(tablePanel, THEME.panel, THEME.borderSubtle)

    headerBar = CreateFrame("Frame", nil, tablePanel)
    headerBar:SetPoint("TOPLEFT", 1, -1)
    headerBar:SetPoint("TOPRIGHT", -1, -1)
    headerBar:SetHeight(24)
    local hBg = solid(headerBar, "BACKGROUND", THEME.card, -4)
    hBg:SetAllPoints()
    local hAccent = solid(headerBar, "ARTWORK", THEME.goldSoft, 1)
    hAccent:SetPoint("TOPLEFT", 0, 0)
    hAccent:SetSize(2, 24)
    divider(tablePanel, "TOPLEFT", 1, -25, "TOPRIGHT", -1, -25, THEME.line)

    headerCols = {}
    for c = 1, 5 do
        local fs = headerBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
        fs:SetWordWrap(false)
        headerCols[c] = fs
    end

    scrollTrack = CreateFrame("Frame", nil, tablePanel)
    scrollTrack:SetPoint("TOPRIGHT", tablePanel, "TOPRIGHT", -2, -27)
    scrollTrack:SetPoint("BOTTOMRIGHT", tablePanel, "BOTTOMRIGHT", -2, 2)
    scrollTrack:SetWidth(8)
    scrollTrack:EnableMouse(true)
    local trkBg = solid(scrollTrack, "BACKGROUND", THEME.track, -2)
    trkBg:SetAllPoints()
    scrollThumb = solid(scrollTrack, "ARTWORK", THEME.thumb, 1)

    local function SetScrollFromCursor()
        local top = scrollTrack.GetTop and scrollTrack:GetTop()
        local scale = (scrollTrack.GetEffectiveScale and scrollTrack:GetEffectiveScale()) or 1
        local cy = GetCursorPosition and select(2, GetCursorPosition())
        local trackH = scrollTrack.trackH or 0
        local thumbH = scrollTrack.thumbH or 22
        local maxOff = scrollTrack.maxOff or 0
        if not (top and cy) or trackH <= thumbH or maxOff <= 0 then return end
        local relY = (top - cy / scale) - (thumbH / 2)
        local ratio = math.max(0, math.min(1, relY / (trackH - thumbH)))
        local nextOff = math.floor(ratio * maxOff + 0.5)
        if nextOff ~= scrollOffset then
            scrollOffset = nextOff
            RenderTableView()
        end
    end

    scrollTrack:SetScript("OnEnter", function()
        colorTex(scrollThumb, THEME.thumbHover)
    end)
    scrollTrack:SetScript("OnLeave", function()
        if not scrollTrack.dragging then colorTex(scrollThumb, THEME.thumb) end
    end)
    scrollTrack:SetScript("OnMouseDown", function(_, button)
        if button ~= "LeftButton" then return end
        scrollTrack.dragging = true
        colorTex(scrollThumb, THEME.thumbHover)
        SetScrollFromCursor()
        scrollTrack:SetScript("OnUpdate", SetScrollFromCursor)
    end)
    scrollTrack:SetScript("OnMouseUp", function()
        scrollTrack.dragging = false
        scrollTrack:SetScript("OnUpdate", nil)
        if not (scrollTrack.IsMouseOver and scrollTrack:IsMouseOver()) then
            colorTex(scrollThumb, THEME.thumb)
        end
    end)
    scrollTrack:SetScript("OnHide", function()
        scrollTrack.dragging = false
        scrollTrack:SetScript("OnUpdate", nil)
        colorTex(scrollThumb, THEME.thumb)
    end)
    scrollTrack:Hide()

    rowFrames = {}
    for i = 1, MAX_ROWS do
        local rf = CreateFrame("Button", nil, tablePanel)
        rf:SetHeight(ROW_HEIGHT)
        rf.stripe = solid(rf, "BACKGROUND", THEME.stripe, -4)
        rf.stripe:SetAllPoints()
        rf.stripe:Hide()
        rf.sel = solid(rf, "BORDER", THEME.select, -2)
        rf.sel:SetAllPoints()
        rf.sel:Hide()
        rf.selBar = solid(rf, "OVERLAY", THEME.gold, 2)
        rf.selBar:SetPoint("TOPLEFT", rf, "TOPLEFT", 0, -1)
        rf.selBar:SetPoint("BOTTOMLEFT", rf, "BOTTOMLEFT", 0, 1)
        rf.selBar:SetWidth(2)
        rf.selBar:Hide()
        rf.hl = solid(rf, "HIGHLIGHT", THEME.hover, 0)
        rf.hl:SetAllPoints()
        rf.bar = rf:CreateTexture(nil, "BORDER", nil, -1)
        rf.bar:SetPoint("TOPLEFT", rf, "TOPLEFT", 0, -1)
        rf.bar:SetPoint("BOTTOMLEFT", rf, "BOTTOMLEFT", 0, 1)
        rf.bar:Hide()
        rf.cols = {}
        for c = 1, 5 do
            local fs = rf:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            fs:SetWordWrap(false)
            fs:SetTextColor(THEME.text[1], THEME.text[2], THEME.text[3])
            rf.cols[c] = fs
        end
        rf:SetScript("OnClick", function(self)
            if not self.entry then return end
            if self.entry.itemID and IsShiftKeyDown and IsShiftKeyDown() and ChatEdit_InsertLink and C_Item and C_Item.GetItemInfo then
                local ok, _, link = pcall(C_Item.GetItemInfo, self.entry.itemID)
                if ok and link then
                    pcall(ChatEdit_InsertLink, link)
                    return
                end
            end
            if self.entry.onClick then self.entry.onClick() end
        end)
        rf:SetScript("OnEnter", function(self)
            if not self.entry then return end
            if self.entry.onTooltip and GameTooltip then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                self.entry.onTooltip()
                GameTooltip:Show()
            elseif self.entry.itemID and GameTooltip and GameTooltip.SetItemByID then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                pcall(GameTooltip.SetItemByID, GameTooltip, self.entry.itemID)
                GameTooltip:Show()
            end
        end)
        rf:SetScript("OnLeave", function()
            GameTooltip:Hide()
        end)
        rowFrames[i] = rf
    end

    -- Settings panel
    settingsBox = BuildSettingsBox(frame)

    -- Footer bar (34px) + 6-dot resize grip
    local footBg = solid(frame, "BACKGROUND", THEME.bar, -4)
    footBg:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 1, 1)
    footBg:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -1, 1)
    footBg:SetHeight(FOOT_H - 1)
    divider(frame, "BOTTOMLEFT", 1, FOOT_H, "BOTTOMRIGHT", -1, FOOT_H)

    footLeft = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    footLeft:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", PAD, 11)
    footLeft:SetTextColor(THEME.dim[1], THEME.dim[2], THEME.dim[3])

    footRight = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    footRight:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -26, 11)
    footRight:SetJustifyH("RIGHT")
    footRight:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])

    BuildGrip()

    ns.statsUi = {
        frame = frame, tabs = tabButtons, kpis = kpiCards, rows = rowFrames,
        chart = chartBox, settings = settingsBox,
    }
end

function Stats.Init(database)
    db = database
end

function Stats.ApplyLanguage()
    if not frame then return end
    local L = ns.L
    if titleFS then titleFS:SetText(L.statsTitle) end
    if tabButtons then
        for _, key in ipairs(TABS) do
            local tab = tabButtons[key]
            if tab and tab.label then
                tab.label:SetText(L[TAB_LABEL_KEYS[key]] or key)
            end
        end
    end
    if settingsBox and settingsBox.applyLanguage then
        settingsBox.applyLanguage()
    end
    Stats.RefreshIfShown()
end

function Stats.Refresh()
    if not frame or not db then return end
    activeTab = TAB_ALIAS[activeTab] or activeTab or "overview"
    if not RENDERERS[activeTab] then activeTab = "overview" end
    UpdateTabVisuals()

    local accTotal = ns.Wealth.Total()
    local charMoney = ns.Wealth.CharMoney()
    titleSub:SetText(ns.L.wealthChar .. ": " .. ns.Money(charMoney) .. "   |   " .. ns.L.wealthAccount .. ": " .. ns.Money(accTotal))
    footRight:SetText("GoldPerHour " .. tostring(db.version or ""))

    RENDERERS[activeTab]()
end

function Stats.RefreshIfShown()
    if frame and frame:IsShown() then
        Stats.Refresh()
    end
end

function Stats.Show(tab)
    BuildFrame()
    if tab then
        tab = TAB_ALIAS[tab] or tab
        if RENDERERS[tab] then
            activeTab = tab
            scrollOffset = 0
        end
    end
    frame:Show()
    Stats.Refresh()
end

function Stats.Toggle(tab)
    BuildFrame()
    local target = tab and (TAB_ALIAS[tab] or tab) or nil
    if frame:IsShown() and (not target or target == activeTab) then
        frame:Hide()
    else
        Stats.Show(target)
    end
end

function Stats.Hide()
    if frame then frame:Hide() end
end

function Stats.IsShown()
    return frame ~= nil and frame:IsShown() or false
end

function Stats.ActiveTab()
    return activeTab
end

function Stats.GetFrame()
    return frame
end
