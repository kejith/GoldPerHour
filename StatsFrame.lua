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
local ColorText, SignedMoney, ShortMoney, Duration, ItemText =
    UI.ColorText, UI.SignedMoney, UI.ShortMoney, UI.Duration, UI.ItemText
local BuildChart = UI.BuildChart

local TABS = { "overview", "rates", "wealth", "loot", "ah", "cashflow", "settings" }
local TAB_LABEL_KEYS = {
    overview = "tabOverview",
    rates = "tabRates",
    wealth = "tabWealth",
    loot = "tabLoot",
    ah = "tabAh",
    cashflow = "tabCashflow",
    settings = "tabSettings",
}
local TAB_ALIAS = { today = "overview", history = "loot", perhour = "rates", mobs = "loot", tracker = "loot" }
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
local RATES_PERIODS = {
    { key = "global", labelKey = "periodGlobal" },
    { key = "session", labelKey = "periodSession" },
    { key = "7d", labelKey = "period7d" },
    { key = "30d", labelKey = "period30d" },
}

local db
local frame
local curW, curH = DEFAULT_W, DEFAULT_H
local activeTab = "overview"
local activePeriod = "7d"
local wealthPeriod = "30d"
local ratesPeriod = "global"
local wealthChar = nil
local selectedHistoryId = nil
local ratesHistoryId = nil
local selectedMobKey = nil
local mobFilterKind = "mob"
local subView = { rates = "gold", loot = "items", ah = "sales", cashflow = "cats" }
local scrollOffset = 0
local currentRows = {}
local currentTableTop = nil
local currentTableCols = nil
local currentVisibleCount = 1
local currentKpiCount = 4
local currentSubCount = 0
local currentPeriodMode = nil
local lastChartData = nil
local lastSeriesChart = nil

local tabButtons, periodButtons, subButtons, kpiCards, tablePanel, headerBar, headerCols, rowFrames
local scrollTrack, scrollThumb, footExport, footLeft, footRight, titleFS, titleSub, chartBox, settingsBox
local sessionBar, sessionBarBtns
local mobBar, mobBarBtns

-- The dashboard scale setting (0.8 - 1.4); anything else falls back to 1.
function Stats.GetScale()
    local v = ns.Setting and ns.Setting("statsScale")
    if type(v) ~= "number" or v ~= v then return 1 end
    local cap = 1.4
    -- The 740x500 minimum must still fit 95% of a small screen: the effective scale is capped for it.
    local uw = UIParent and UIParent.GetWidth and UIParent:GetWidth()
    local uh = UIParent and UIParent.GetHeight and UIParent:GetHeight()
    if type(uw) == "number" and uw > 0 then cap = math.min(cap, uw * 0.95 / MIN_W) end
    if type(uh) == "number" and uh > 0 then cap = math.min(cap, uh * 0.95 / MIN_H) end
    return math.max(0.8, math.min(cap, math.max(0.8, v)))
end

local function ClampSize(w, h)
    -- A saved size from a larger screen must still fit this one: at most 95% of the UI, never below the minimum.
    -- The window is scaled, so its size in its own units shrinks by the scale.
    local maxW, maxH = MAX_W, MAX_H
    local sc = Stats.GetScale()
    local uw = UIParent and UIParent.GetWidth and UIParent:GetWidth()
    local uh = UIParent and UIParent.GetHeight and UIParent:GetHeight()
    if type(uw) == "number" and uw > 0 then maxW = math.max(MIN_W, math.min(maxW, math.floor(uw * 0.95 / sc))) end
    if type(uh) == "number" and uh > 0 then maxH = math.max(MIN_H, math.min(maxH, math.floor(uh * 0.95 / sc))) end
    w = math.max(MIN_W, math.min(maxW, math.floor((w or DEFAULT_W) + 0.5)))
    h = math.max(MIN_H, math.min(maxH, math.floor((h or DEFAULT_H) + 0.5)))
    return w, h
end

local function SavePlace()
    if not db or not frame then return end
    local point, _, rel, x, y = frame:GetPoint()
    -- The 5th field is the scale the offsets are in, so a scale change while the window is not built keeps its place.
    if point then db.statsPos = { point, rel or point, x or 0, y or 0, frame.GetScale and frame:GetScale() or 1 } end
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
-- Local midnight of the day containing `ts`, and a check that a timestamp really is a local midnight.
local function IsLocalMidnight(ts) return type(ts) == "number" and date("%H:%M:%S", ts) == "00:00:00" end

-- Preferred way: let the C library normalise the calendar date, which also copes with a daylight-saving change.
-- If that does not produce a midnight (a day without 00:00, or a client that lacks date("*t")), fall back to
-- subtracting the clock time from `ts`, which is only exact on days without a clock change.
local function LocalMidnight(ts, daysBack)
    daysBack = daysBack or 0
    local t = date("*t", ts)
    if type(t) == "table" and t.year and t.month and t.day then
        local mid = time({ year = t.year, month = t.month, day = t.day - daysBack, hour = 0, min = 0, sec = 0 })
        if IsLocalMidnight(mid) then return mid end
    end
    local h, m, sec = (date("%H:%M:%S", ts) or "00:00:00"):match("(%d+):(%d+):(%d+)")
    local mid = ts - ((tonumber(h) or 0) * 3600 + (tonumber(m) or 0) * 60 + (tonumber(sec) or 0))
    if daysBack > 0 then
        -- Step back from the middle of the previous days so a 23 or 25 hour day cannot land on the wrong date.
        local noon = mid - daysBack * 86400 + 43200
        local h2, m2, s2 = (date("%H:%M:%S", noon) or "12:00:00"):match("(%d+):(%d+):(%d+)")
        mid = noon - ((tonumber(h2) or 0) * 3600 + (tonumber(m2) or 0) * 60 + (tonumber(s2) or 0))
    end
    return mid
end

local PERIOD_DAYS_BACK = { today = 0, ["7d"] = 6, ["30d"] = 29 }

local function PeriodCutoffs(periodKey)
    local back = PERIOD_DAYS_BACK[periodKey]
    if not back then return nil, 0 end
    local startTs = LocalMidnight(time(), back)
    return ns.Ledger.DayKey(startTs), startTs
end

-- The equivalent period right before the active one (yesterday, the 7 days before the last 7, ...) as [startKey, endKey).
-- nil for "all", which has nothing to compare with.
local function PreviousCutoffs(periodKey)
    local back = PERIOD_DAYS_BACK[periodKey]
    if not back then return nil end
    local now = time()
    return ns.Ledger.DayKey(LocalMidnight(now, 2 * back + 1)), ns.Ledger.DayKey(LocalMidnight(now, back))
end

-- Label key of the "compared with ..." text for a period.
local CMP_LABEL = { today = "cmpYesterday", ["7d"] = "cmpPrev7d", ["30d"] = "cmpPrev30d" }

local function SaleNet(e)
    local amt = e.amount or 0
    if e.gross and e.gross > 0 then return math.max(0, e.gross - (e.cut or 0)) end
    return math.max(0, amt - (e.deposit or 0))
end

local function ItemQualityByID(id)
    if id and C_Item and C_Item.GetItemQualityByID then
        local ok, q = pcall(C_Item.GetItemQualityByID, id)
        if ok and type(q) == "number" then return q end
    end
    return 1
end

-- Name of an item for the override record; nil when the client has not cached it yet.
local function ItemNameByID(id)
    if not id then return nil end
    if C_Item and C_Item.GetItemNameByID then
        local ok, name = pcall(C_Item.GetItemNameByID, id)
        if ok and type(name) == "string" then return name end
    end
    if GetItemInfo then
        local ok, name = pcall(GetItemInfo, id)
        if ok and type(name) == "string" then return name end
    end
    return nil
end

local function AggregatePeriod(periodKey, previous)
    local out = {
        days = 0,
        lootTotal = 0,
        vendorTotal = 0,
        lootByCat = {},
        income = 0,
        expense = 0,
        incomeByKind = {},
        expenseByKind = {},
        ah = { sales = 0, gross = 0, cut = 0, deposit = 0, net = 0, buys = 0, buyTotal = 0 },
        items = {},
        zones = {},
    }
    if not db or not db.daily then return out end
    local cutoffKey, endKey
    if previous then
        cutoffKey, endKey = PreviousCutoffs(periodKey)
        if not cutoffKey then return out end
    else
        cutoffKey = PeriodCutoffs(periodKey)
    end

    -- Iterate days in chronological order so item category/quality stay deterministic (newest wins).
    local dayKeys = {}
    for dayKey, d in pairs(db.daily) do
        if type(d) == "table" and (not cutoffKey or dayKey >= cutoffKey) and (not endKey or dayKey < endKey) then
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

-- Dashboard helpers that pull data from the Ledger when it offers it (a table keeps the file's upvalue count down).
local Cmp = {}

-- Start of the period for the Ledger reports. "All" has no cutoff (0): the Ledger walks calendar days, so it
-- starts at the first day that has saved data instead of 1970.
function Cmp.FromTs(cutoffTs)
    if type(cutoffTs) == "number" and cutoffTs > 0 then return cutoffTs end
    local first
    for dayKey, d in pairs(db.daily or {}) do
        if type(d) == "table" and type(dayKey) == "string" and (not first or dayKey < first) then first = dayKey end
    end
    local y, m, d = (first or ""):match("^(%d+)-(%d+)-(%d+)$")
    if y then
        local ts = time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 0, min = 0, sec = 0 })
        if type(ts) == "number" then return ts end
    end
    return time()
end

-- Net AH profit rows for a period: a section per day (sales, costs, profit) and one with the revenue per item.
-- Both come from ns.Ledger.AhNetProfit(fromTs, toTs) -> { days = { {day, sales, salesNet, purchases, depositsLost,
-- net} }, items = { {itemID, name, sales, qty, gross, cut, net} }, itemsPartial }. Without it the days are read from
-- the saved day buckets and the items from the ledger. Costs (purchases, lost deposits) are only known per day.
function Cmp.AhProfitRows(periodKey, cutoffTs)
    local L = ns.L
    local data = { spent = 0, byDay = {}, byItem = {}, partial = false }
    local fromLedger = false
    if ns.Ledger and ns.Ledger.AhNetProfit then
        local ok, res = pcall(ns.Ledger.AhNetProfit, Cmp.FromTs(cutoffTs), time())
        if ok and type(res) == "table" and type(res.days) == "table" then
            fromLedger = true
            for _, r in ipairs(res.days) do
                local costs = (r.purchases or 0) + (r.depositsLost or 0)
                data.byDay[#data.byDay + 1] =
                    { day = r.day, count = r.sales or 0, revenue = r.salesNet or 0, costs = costs }
                data.spent = data.spent + costs
            end
            for _, r in ipairs(type(res.items) == "table" and res.items or {}) do
                data.byItem[#data.byItem + 1] =
                    { itemID = r.itemID, name = r.name or "?", count = r.sales or 0, revenue = r.net or 0 }
            end
            data.partial = res.itemsPartial and true or false
        end
    end
    if not fromLedger then
        local cutoffKey = PeriodCutoffs(periodKey)
        for dayKey, d in pairs(db.daily or {}) do
            local ah = type(d) == "table" and d.ah
            if ah and (not cutoffKey or dayKey >= cutoffKey) and ((ah.sales or 0) > 0 or (ah.buys or 0) > 0) then
                data.byDay[#data.byDay + 1] =
                    { day = dayKey, count = ah.sales or 0, revenue = ah.net or 0, costs = ah.buyTotal or 0 }
                data.spent = data.spent + (ah.buyTotal or 0)
            end
        end
        local byItem = {}
        for _, e in ipairs(db.ledger or {}) do
            if e and (e.t or 0) >= (cutoffTs or 0) and e.kind == "ah" and e.dir == "in" then
                local key = e.itemID and ("id:" .. e.itemID) or ("n:" .. (e.item or "?"))
                local agg = byItem[key]
                if not agg then
                    agg = { itemID = e.itemID, name = e.item or "?", count = 0, revenue = 0 }
                    byItem[key] = agg
                    data.byItem[#data.byItem + 1] = agg
                end
                agg.count = agg.count + 1
                agg.revenue = agg.revenue + SaleNet(e)
            end
        end
    end

    local rows = {}
    local function profitCell(profit)
        return profit >= 0 and ColorText("4ce64c", ns.Money(profit)) or ColorText("f05454", "-" .. ns.Money(-profit))
    end
    table.sort(data.byDay, function(a, b) return tostring(a.day) > tostring(b.day) end)
    if #data.byDay > 0 then
        rows[#rows + 1] = { isSection = true, cells = { ColorText("ffd100", L.secAhPerDay), "", "", "", "" } }
    end
    for _, r in ipairs(data.byDay) do
        local profit = (r.revenue or 0) - (r.costs or 0)
        rows[#rows + 1] = {
            cells = {
                ColorText("a8998a", tostring(r.day)),
                tostring(r.count or 0),
                ns.Money(r.revenue or 0),
                ColorText("f05454", ShortMoney(r.costs or 0)),
                profitCell(profit),
            },
        }
    end
    table.sort(data.byItem, function(a, b)
        if (a.revenue or 0) ~= (b.revenue or 0) then return (a.revenue or 0) > (b.revenue or 0) end
        return tostring(a.name) < tostring(b.name)
    end)
    if #data.byItem > 0 then
        local title = L.secAhPerItem .. (data.partial and (" (" .. L.ahItemsPartial .. ")") or "")
        rows[#rows + 1] = { isSection = true, cells = { ColorText("ffd100", title), "", "", "", "" } }
    end
    for i = 1, math.min(#data.byItem, 25) do
        local r = data.byItem[i]
        rows[#rows + 1] = {
            itemID = r.itemID,
            cells = {
                ItemText(r.itemID, r.name, ItemQualityByID(r.itemID)),
                tostring(r.count or 0),
                ns.Money(r.revenue or 0),
                "",
                "",
            },
        }
    end
    return rows, data.spent or 0
end

-- Cashflow reconciliation for a period (booked income and expense against the real wallet change); nil when the
-- Ledger does not offer ns.Ledger.Reconcile(fromTs, toTs) -> { income, expense, walletDelta, unexplained } or has
-- no wallet history for the period (partial result without a number in `unexplained`).
function Cmp.Reconcile(periodKey)
    if not (ns.Ledger and ns.Ledger.Reconcile) then return nil end
    local _, fromTs = PeriodCutoffs(periodKey)
    local ok, res = pcall(ns.Ledger.Reconcile, Cmp.FromTs(fromTs), time())
    if ok and type(res) == "table" and not res.partial and type(res.unexplained) == "number" then return res end
    return nil
end

-- A stat in the one-line strip. `sub` is an explanation: it is not shown on the card, only behind its "?" tooltip.
-- `delta` (optional) is a coloured change text shown next to the value; `deltaHelp` explains it behind the "?".
local function SetKpi(idx, title, value, sub, delta, deltaHelp)
    local card = kpiCards[idx]
    if not card then return end
    if not title then
        card:Hide()
        return
    end
    if delta then sub = ((sub and sub ~= "") and (sub .. "\n") or "") .. (deltaHelp or "") end
    card.titleText = title
    card.subText = sub or ""
    card.valueText = (value or "") .. (delta and ("  " .. delta) or "")
    card.title:SetText(title)
    card.value:SetText(value or "")
    -- The change sits in its own right-aligned string: a long value is cut short, the change stays readable.
    card.delta:SetText(delta or "")
    card.value:ClearAllPoints()
    card.value:SetPoint("TOPLEFT", card, "TOPLEFT", 8, -18)
    local dw = delta and card.delta.GetStringWidth and card.delta:GetStringWidth()
    card.value:SetPoint("TOPRIGHT", card, "TOPRIGHT", -6 - ((type(dw) == "number" and dw > 0) and (dw + 6) or 0), -18)
    card.sub:SetText(sub or "")
    if card.help then card.help:SetShown(card.subText ~= "") end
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

local MAX_COLS = 6
local MAX_SUBS = 7
local runsBar, runsBarBtn, exportModal
local tableSearchBox, tableFilterText = nil, ""
local sortCol, sortDesc = nil, true
local tableHasSections = false -- grouped tables (Overview) keep their order: header clicks do nothing
local rawTableRows = {}
local currentTableSig, currentEmptyText = nil, nil
local suppressSearchEvent = false

local StripCodes = ns.Csv.StripCodes

-- "12g 34s 56c", "12.3g", "-5s" or a bare coin letter chain, as produced by ns.Money / ShortMoney after StripCodes.
-- Anything else (item names such as "12 grunts") is not money, so its digits are not read as coins.
local COIN_MULT = { g = 10000, s = 100, c = 1 }

local function ParseMoneyText(clean)
    if clean == "" then return nil end
    local rest = clean:gsub("%-?%d+%.?%d*%s*[gsc]", "")
    if not rest:match("^[%s]*$") then return nil end
    local total = 0
    for num, unit in clean:gmatch("%-?(%d+%.?%d*)%s*([gsc])") do
        total = total + (tonumber(num) or 0) * COIN_MULT[unit]
    end
    return clean:sub(1, 1) == "-" and -total or total
end

local function SortKeyOfCell(text)
    local clean = StripCodes(text):gsub(",", ""):match("^%s*(.-)%s*$")
    clean = clean:gsub("^%+", "")
    -- German money strings group thousands with ".": "1.234g". ShortMoney's "12.3g" and "2.50M" keep their dot.
    local n
    repeat
        clean, n = clean:gsub("(%d)%.(%d%d%d)%f[^%d]", "%1%2")
    until n == 0
    -- Day and date cells: "2026-12-14", "2026-12-14 09:30" and "12-14 09:30" order chronologically.
    local y, mo, d = clean:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)")
    if y then
        local hh, mm = clean:match("(%d%d):(%d%d)")
        return 1,
            ((tonumber(y) * 100 + tonumber(mo)) * 100 + tonumber(d)) * 10000
                + (tonumber(hh) or 0) * 100
                + (tonumber(mm) or 0)
    end
    local hh, mm
    mo, d, hh, mm = clean:match("^(%d%d)%-(%d%d)%s+(%d%d):(%d%d)$")
    if mo then return 1, (tonumber(mo) * 100 + tonumber(d)) * 10000 + tonumber(hh) * 100 + tonumber(mm) end
    -- Durations ("2h 05m", "12m") rank in seconds x100 so they also order correctly against "45s", which
    -- shares the silver parse below (45 x 100).
    local dh, dm = clean:match("^(%d+)h%s*(%d+)m$")
    if not dh then dm = clean:match("^(%d+)m$") end
    if dh or dm then return 1, ((tonumber(dh) or 0) * 3600 + (tonumber(dm) or 0) * 60) * 100 end
    local money = ParseMoneyText(clean)
    if money then return 1, money end
    -- FormatCompact: "950", "1.2k", "250k", "2.50M"
    local cnum, csuffix = clean:match("^(%-?%d+%.?%d*)([kM])$")
    if cnum then return 1, tonumber(cnum) * (csuffix == "k" and 1000 or 1000000) end
    local numVal = tonumber(clean:match("^(%-?%d+%.?%d*)"))
    if numVal then return 1, numVal end
    return 0, clean:lower()
end

-- Sort key and lower-case search text of a row, computed once per row (the rows are rebuilt on every refresh).
-- A renderer can supply exact numeric keys in `row.sort[col]`; otherwise the key is parsed from the cell text.
local function RowSortKey(row, col)
    local keys = row._keys
    if not keys then
        keys = {}
        row._keys = keys
    end
    local k = keys[col]
    if k == nil then
        local explicit = row.sort and row.sort[col]
        if type(explicit) == "number" then
            k = { 1, explicit }
        else
            local t, v = SortKeyOfCell(row.cells and row.cells[col] or "")
            k = { t, v }
        end
        keys[col] = k
    end
    return k[1], k[2]
end

-- Lua 5.1 lower() only folds ASCII. Fold the Latin-1 letters (A-umlaut, O-umlaut, accents, ...) of UTF-8 text too, so a
-- filter typed in upper case still matches German and French names.
local function FoldCase(s)
    s = s:lower()
    return (
        s:gsub("\195([\128-\158])", function(c)
            if c == "\151" then return nil end -- the multiplication sign has no lower-case form
            return "\195" .. string.char(c:byte() + 32)
        end)
    )
end

local function RowSearchText(row)
    local text = row._text
    if not text then
        local parts = {}
        for _, cell in ipairs(row.cells or {}) do
            parts[#parts + 1] = StripCodes(cell)
        end
        text = FoldCase(table.concat(parts, "\t"))
        row._text = text
    end
    return text
end

local function ApplyTableFilterAndSort()
    local needle = FoldCase(tableFilterText or ""):match("^%s*(.-)%s*$")
    local filtered = {}
    local hasSections = false
    for _, row in ipairs(rawTableRows or {}) do
        if row.isSection then hasSections = true end
        if needle == "" then
            filtered[#filtered + 1] = row
        elseif not row.isSection and row.cells and RowSearchText(row):find(needle, 1, true) then
            filtered[#filtered + 1] = row
        end
    end
    -- Only sort when there are no section rows (Overview keeps grouped sections intact).
    if sortCol and sortCol >= 1 and sortCol <= MAX_COLS and #filtered > 1 and not hasSections then
        local col, desc = sortCol, sortDesc
        table.sort(filtered, function(a, b)
            local ta, va = RowSortKey(a, col)
            local tb, vb = RowSortKey(b, col)
            if ta ~= tb then return ta > tb end
            if va == vb then return false end
            if desc then
                return va > vb
            else
                return va < vb
            end
        end)
    end
    tableHasSections = hasSections
    currentRows = filtered
end

function Stats.ShowExportModal(titleText, csvText)
    if not exportModal then
        local m = CreateFrame("Frame", "GoldPerHourExportFrame", UIParent)
        m:SetSize(520, 320)
        m:SetPoint("CENTER")
        m:SetFrameStrata("DIALOG")
        m:SetMovable(true)
        m:SetClampedToScreen(true)
        m:EnableMouse(true)
        m:RegisterForDrag("LeftButton")
        m:SetScript("OnDragStart", function(self) self:StartMoving() end)
        m:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
        frameBox(m, nil, THEME.outerShadow, -1)
        frameBox(m, THEME.bg, THEME.border, 0)

        local hdr = m:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        hdr:SetPoint("TOPLEFT", 12, -10)
        hdr:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
        m.hdr = hdr

        local close = flatButton(m, "ghost")
        close:SetSize(22, 22)
        close:SetPoint("TOPRIGHT", -8, -6)
        close.label:SetText("×")
        close:SetScript("OnClick", function() m:Hide() end)

        local boxFrame = CreateFrame("Frame", nil, m)
        boxFrame:SetPoint("TOPLEFT", 12, -34)
        boxFrame:SetPoint("BOTTOMRIGHT", -12, 32)
        frameBox(boxFrame, THEME.panel, THEME.borderSubtle, 0)

        -- The text can be far longer than the box, so the edit box lives in a scroll frame.
        local scroll = CreateFrame("ScrollFrame", nil, boxFrame)
        scroll:SetPoint("TOPLEFT", 6, -6)
        scroll:SetPoint("BOTTOMRIGHT", -6, 6)
        scroll:EnableMouseWheel(true)
        local eb = CreateFrame("EditBox", nil, scroll)
        eb:SetWidth(470)
        if scroll.SetScrollChild then scroll:SetScrollChild(eb) end
        scroll:SetScript("OnMouseWheel", function(self, delta)
            local range = self.GetVerticalScrollRange and self:GetVerticalScrollRange()
            local cur = self.GetVerticalScroll and self:GetVerticalScroll()
            if type(range) == "number" and type(cur) == "number" and self.SetVerticalScroll then
                self:SetVerticalScroll(math.max(0, math.min(range, cur - delta * 40)))
            end
        end)
        m.scroll = scroll
        if eb.SetMultiLine then eb:SetMultiLine(true) end
        if eb.SetAutoFocus then eb:SetAutoFocus(true) end
        if eb.SetFontObject then eb:SetFontObject("GameFontHighlightSmall") end
        eb:SetScript("OnEscapePressed", function() m:Hide() end)
        -- No letter limit (a long CSV must not be cut), and the view follows the caret so keyboard navigation scrolls.
        if eb.SetMaxLetters then eb:SetMaxLetters(0) end
        if eb.SetHeight then eb:SetHeight(300) end
        eb:SetScript("OnCursorChanged", function(_, _, y, _, h)
            local sf = m.scroll
            if not (sf and sf.GetVerticalScroll and sf.SetVerticalScroll and sf.GetHeight) then return end
            local cur, viewH = sf:GetVerticalScroll(), sf:GetHeight()
            if type(y) ~= "number" or type(h) ~= "number" or type(cur) ~= "number" or type(viewH) ~= "number" then
                return
            end
            local top = -y
            if top < cur then
                sf:SetVerticalScroll(top)
            elseif top + h > cur + viewH then
                sf:SetVerticalScroll(top + h - viewH)
            end
        end)
        m.eb = eb
        -- Read-only in effect: typing or pasting restores the exported text and selects it again.
        eb:SetScript("OnTextChanged", function(self, userInput)
            if userInput and m.csv and self.GetText and self:GetText() ~= m.csv then
                self:SetText(m.csv)
                if self.HighlightText then self:HighlightText() end
            end
        end)

        local hint = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        hint:SetPoint("BOTTOMLEFT", 12, 10)
        m.hint = hint

        if UISpecialFrames then table.insert(UISpecialFrames, "GoldPerHourExportFrame") end
        m:Hide()
        exportModal = m
        Stats.exportModal = m
    end
    exportModal.hdr:SetText(titleText or ns.L.exportTitle)
    exportModal.hint:SetText(ns.L.exportHint)
    exportModal.csv = csvText or ""
    exportModal.eb:SetText(exportModal.csv)
    exportModal:Show()
    if exportModal.scroll.SetVerticalScroll then exportModal.scroll:SetVerticalScroll(0) end
    if exportModal.eb.HighlightText then exportModal.eb:HighlightText() end
    if exportModal.eb.SetFocus then exportModal.eb:SetFocus() end
    return csvText
end

function Stats.ExportCurrentCSV()
    local csv = ns.Csv.Build(currentTableCols, currentRows)
    Stats.ShowExportModal(ns.L.exportTitle, csv)
    return csv
end

-- The version text in the bottom-right corner is hidden while the session bar would run into it (an archived session
-- shows seven buttons, which at the minimum window width reach under the text).
local FOOT_RIGHT_W = 130
local function SyncFooterRight()
    if not footRight then return end
    local clash = false
    if sessionBar and sessionBar:IsShown() then
        local barW = sessionBar.GetWidth and sessionBar:GetWidth() or 0
        clash = type(barW) == "number" and (PAD + barW + FOOT_RIGHT_W + 26 > curW)
    end
    footRight:SetShown(not clash)
end

local function RenderTableView()
    if not currentTableTop or not currentTableCols then return end
    local topY, cols = currentTableTop, currentTableCols
    local bottomY = FOOT_H + PAD
    local panelH = math.max(48, curH - -topY - bottomY)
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
    for c = 1, MAX_COLS do
        local h = headerCols[c]
        local def = cols[c]
        if h and def then
            local w = math.floor(innerW * def.w)
            h:ClearAllPoints()
            h:SetPoint("LEFT", headerBar, "LEFT", x, 0)
            h:SetWidth(math.max(16, w - 8))
            local lbl = def.label or ""
            if sortCol == c and not tableHasSections then lbl = lbl .. (sortDesc and " v" or " ^") end
            if h.fs then
                h.fs:SetJustifyH(def.align or "LEFT")
                h.fs:SetText(lbl)
            else
                h:SetJustifyH(def.align or "LEFT")
                h:SetText(lbl)
            end
            h:Show()
            x = x + w
        elseif h then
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
                rf.stripe:SetShown((not entry.isSection) and ((scrollOffset + i) % 2 == 0))
                rf.sel:SetShown(entry.selected == true or entry.isSection == true)
                rf.selBar:SetShown(entry.selected == true or entry.isSection == true)
                local cx = 8
                for c = 1, MAX_COLS do
                    local fs = rf.cols[c]
                    local def = cols[c]
                    if fs and def then
                        local w = math.floor(innerW * def.w)
                        fs:ClearAllPoints()
                        fs:SetPoint("LEFT", rf, "LEFT", cx, 0)
                        fs:SetWidth(math.max(16, w - 8))
                        fs:SetJustifyH(def.align or "LEFT")
                        fs:SetText(entry.cells[c] or "")
                        fs:Show()
                        cx = cx + w
                    elseif fs then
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
                local msg
                if tableFilterText ~= "" and #rawTableRows > 0 then
                    msg = ns.L.noMatches
                else
                    msg = currentEmptyText or ns.L.emptyLootHint
                end
                rf.cols[1]:SetText(ColorText("8f8272", msg))
                rf.cols[1]:Show()
                for c = 2, MAX_COLS do
                    if rf.cols[c] then rf.cols[c]:Hide() end
                end
            end
            rf:Show()
        else
            rf.entry = nil
            rf:Hide()
        end
    end

    -- A tooltip open on a row must follow the row's new content (or go away with the row).
    local owner = GameTooltip and GameTooltip.GetOwner and GameTooltip:GetOwner()
    if owner then
        for i = 1, MAX_ROWS do
            local rf = rowFrames[i]
            if rf == owner then
                if rf.entry and rf:IsShown() then
                    local onEnter = rf:GetScript("OnEnter")
                    if onEnter then onEnter(rf) end
                else
                    GameTooltip:Hide()
                end
                break
            end
        end
    end

    UpdateScrollbar(visibleCount, #currentRows)
    local ownExport = (sessionBar and sessionBar:IsShown()) or (runsBar and runsBar:IsShown())
    if footExport then footExport:SetShown(not ownExport and #currentRows > 0) end
    local footerBarActive = (sessionBar and sessionBar:IsShown())
        or (mobBar and mobBar:IsShown())
        or (runsBar and runsBar:IsShown())
    if hasScroll and not footerBarActive then
        footLeft:SetText(
            ns.L.scrollHint:format(scrollOffset + 1, math.min(#currentRows, scrollOffset + visibleCount), #currentRows)
        )
    else
        footLeft:SetText("")
    end
    SyncFooterRight()
end

-- A table is identified by the tab, its sub-view and the number of columns, not by the translated column labels, so a
-- language switch keeps the sort and filter while two tabs with similar columns never share them. Switching to
-- another table starts with a clean sort and filter; a refresh of the same table keeps them.
local function TableSignature(cols)
    local detail = (activeTab == "loot" and selectedMobKey) and "detail" or ""
    return table.concat({ activeTab or "", subView[activeTab] or "", detail, tostring(#(cols or {})) }, "|")
end

local function ResetTableState()
    sortCol, sortDesc = nil, true
    scrollOffset = 0
    if tableFilterText ~= "" then
        tableFilterText = ""
        if tableSearchBox then
            suppressSearchEvent = true
            tableSearchBox:SetText("")
            suppressSearchEvent = false
        end
    end
end

-- Header click: the first click sorts descending, a second one reverses. Grouped tables (Overview) ignore it.
local function SortByColumn(c)
    if tableHasSections then return end
    if sortCol == c then
        sortDesc = not sortDesc
    else
        sortCol = c
        sortDesc = true
    end
    scrollOffset = 0
    ApplyTableFilterAndSort()
    RenderTableView()
end

local function ConfigureTable(topY, cols, dataRows, emptyText)
    local sig = TableSignature(cols)
    if sig ~= currentTableSig then
        currentTableSig = sig
        ResetTableState()
    end
    rawTableRows = dataRows or {}
    currentTableTop = topY
    currentTableCols = cols
    currentEmptyText = emptyText
    ApplyTableFilterAndSort()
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
    local subW = math.min(96, math.max(58, math.floor((availLeft - (count - 1) * subGap) / count)))
    -- Equal widths while every label fits; otherwise each button gets the width of its label, if that is enough.
    local texts, sum, widest = {}, 0, 0
    for i = 1, count do
        local label = subButtons[i] and subButtons[i].label
        local width = label and label.GetUnboundedStringWidth and label:GetUnboundedStringWidth()
        texts[i] = math.ceil(tonumber(width) or 0)
        sum, widest = sum + texts[i], math.max(widest, texts[i])
    end
    local padding = math.min(16, math.floor((availLeft - (count - 1) * subGap - sum) / count))
    local byLabel = widest + 8 > subW and padding >= 4
    local x = PAD
    for i = 1, MAX_SUBS do
        local btn = subButtons[i]
        if btn then
            local w = byLabel and texts[i] and texts[i] + padding or subW
            btn:ClearAllPoints()
            btn:SetSize(w, 20)
            btn:SetPoint("TOPLEFT", frame, "TOPLEFT", x, barY)
            x = x + w + subGap
        end
    end
end

local function SetSubButtons(items, activeKey, onPick)
    currentSubCount = items and #items or 0
    for i = 1, MAX_SUBS do
        local btn = subButtons[i]
        local def = items and items[i]
        if btn and def then
            btn.label:SetText(def.label)
            btn.subKey = def.key
            btn.onPick = onPick
            btn:setActive(def.key == activeKey)
            btn:Show()
        elseif btn then
            btn.subKey = nil
            btn.onPick = nil
            btn:Hide()
        end
    end
    LayoutContextBar()
end

local function SetPeriodBar(mode)
    currentPeriodMode = mode
    local list = (mode == "wealth") and WEALTH_PERIODS
        or (mode == "rates" and RATES_PERIODS)
        or (mode == "daily" and PERIODS)
        or nil
    local cur = (mode == "wealth") and wealthPeriod or (mode == "rates" and ratesPeriod) or activePeriod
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
local KPI_H = 36
local SEARCH_W = 148
local tableSearchWrap

local function LayoutKpis(count)
    local n = count or currentKpiCount or 4
    currentKpiCount = n
    local gap = 6
    -- The filter box sits at the right end of the strip, so it never covers a column header.
    local stripW = curW - 2 * PAD - SEARCH_W - gap
    local w = math.floor((stripW - (n - 1) * gap) / n)
    for i = 1, 4 do
        local card = kpiCards[i]
        if i <= n then
            card:ClearAllPoints()
            card:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + (i - 1) * (w + gap), CONTENT_TOP)
            card:SetSize(w, KPI_H)
        end
    end
    if tableSearchWrap then
        tableSearchWrap:ClearAllPoints()
        tableSearchWrap:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, CONTENT_TOP - math.floor((KPI_H - 22) / 2))
    end
end

local function WealthChartBoxHeight(chartTop)
    local availH = curH - -chartTop - (FOOT_H + PAD)
    return math.max(112, math.min(CHART_H + 34, availH - 130))
end

local function LayoutWealthChart()
    if not chartBox:IsShown() then return end
    local chartTop = CONTENT_TOP - KPI_H - 10
    local boxH = WealthChartBoxHeight(chartTop)
    chartBox:ClearAllPoints()
    chartBox:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, chartTop)
    chartBox:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, chartTop)
    chartBox:SetHeight(boxH)
    if lastSeriesChart then
        UI.DrawSeriesChart(chartBox, curW, lastSeriesChart.pts, lastSeriesChart.opts, boxH)
    elseif lastChartData then
        UI.DrawWealthChart(chartBox, curW, wealthPeriod, WEALTH_PERIODS, lastChartData.hist, lastChartData.label, boxH)
    end
    currentTableTop = chartTop - boxH - 10
end

local METRIC_STYLE = {
    gold = { color = { 1, 0.82, 0 }, hex = "ffd100", labelKey = "metricGold" },
    xp = { color = { 0.70, 0.42, 0.98 }, hex = "b87aff", labelKey = "metricXp" },
    honor = { color = { 0.90, 0.36, 0.36 }, hex = "f05454", labelKey = "metricHonor" },
    rep = { color = { 0.24, 0.80, 0.70 }, hex = "42d4ba", labelKey = "metricRep" },
}

local function SampleGoldValue(s)
    if type(s) ~= "table" then return 0 end
    if type(s.g) == "number" then return s.g end
    local sum = 0
    if type(s.c) == "table" then
        for _, v in pairs(s.c) do
            sum = sum + (tonumber(v) or 0)
        end
        return sum
    end
    for i = 2, #s do
        sum = sum + (tonumber(s[i]) or 0)
    end
    return sum
end

local function SessionCatLabel(cat)
    local L = ns.L
    if not cat or cat == "" then return L.scatNone end
    return L["scat_" .. cat] or cat
end

local function NextSessionCategory(cur)
    local list = ns.SESSION_CATEGORIES or {}
    if not cur or cur == "" then return list[1] or "farming" end
    for i, c in ipairs(list) do
        if c == cur then return list[i + 1] or "" end
    end
    return ""
end

local function HistorySessionSnapshot(h)
    local goldTotal = 0
    for _, v in pairs(h.gold or {}) do
        goldTotal = goldTotal + (tonumber(v) or 0)
    end
    return {
        scope = "history",
        id = h.id,
        name = h.name,
        category = h.category,
        started = h.started or h.archived,
        elapsed = h.elapsed or 0,
        goldTotal = goldTotal,
        goldByCat = h.gold or {},
        xp = h.xp or 0,
        xpSources = h.xpSources or {},
        levels = h.levels or 0,
        level = 0,
        xpCurrent = 0,
        xpMax = 0,
        xpRested = 0,
        maxLevel = 60,
        honor = h.honor or 0,
        honorSources = h.honorSources or {},
        hk = h.hk or 0,
        pvpRank = 0,
        pvpRankPoints = 0,
        pvpRankThreshold = 0,
        rep = h.rep or 0,
        repFactions = h.repFactions or {},
        samples = h.samples or {},
    }
end

local function UpdateSessionBar(target, showGraphsBtn, showDeleteBtn)
    if not sessionBar then return end
    if not target then
        sessionBar:Hide()
        return
    end
    local L = ns.L
    local b = sessionBarBtns
    sessionBar.target = target
    local isArchived = (target and target.id ~= nil)
    b.graphs.label:SetText(L.viewSessionGraphs)
    if b.resume then b.resume.label:SetText(L.resumeSessionBtn) end
    b.rename.label:SetText(L.renameSession)
    b.cat.label:SetText(L.sessionCategoryBtn:format(SessionCatLabel(target.category)))
    if b.export then b.export.label:SetText(L.exportBtn) end
    if b.report then b.report.label:SetText(L.chatReportBtn) end
    b.del.label:SetText(L.deleteSession)
    b.graphs:SetShown(showGraphsBtn and true or false)
    if b.resume then b.resume:SetShown(isArchived and showGraphsBtn and true or false) end
    b.del:SetShown(showDeleteBtn and true or false)

    local x = 0
    for _, spec in ipairs({
        { btn = b.graphs, w = 96, shown = showGraphsBtn },
        { btn = b.resume, w = 78, shown = isArchived and showGraphsBtn },
        { btn = b.rename, w = 78, shown = true },
        { btn = b.cat, w = 132, shown = true },
        { btn = b.export, w = 78, shown = true },
        { btn = b.report, w = 84, shown = true },
        { btn = b.del, w = 68, shown = showDeleteBtn },
    }) do
        if spec.btn and spec.shown then
            spec.btn:ClearAllPoints()
            spec.btn:SetSize(spec.w, 20)
            spec.btn:SetPoint("LEFT", sessionBar, "LEFT", x, 0)
            spec.btn:Show()
            x = x + spec.w + 5
        elseif spec.btn then
            spec.btn:Hide()
        end
    end
    sessionBar:SetWidth(math.max(460, x))
    sessionBar:Show()
end

local function RenderRates()
    local L = ns.L
    local M = ns.Metrics
    local fmt = M and M.FormatCompact or function(v) return tostring(math.floor((v or 0) + 0.5)) end
    local eta = M and M.FormatETA or function() return "--" end

    settingsBox:Hide()
    lastChartData = nil
    SetPeriodBar("rates")

    local histEntry = ratesHistoryId and ns.FindHistorySession and ns.FindHistorySession(ratesHistoryId) or nil
    if ratesHistoryId and not histEntry then ratesHistoryId = nil end

    local metric = subView.rates or "gold"
    SetSubButtons({
        { key = "gold", label = L.metricGold },
        { key = "xp", label = L.metricXpShort },
        { key = "honor", label = L.metricHonor },
        { key = "rep", label = L.metricRep },
    }, metric, function(k) subView.rates = k end)
    LayoutKpis(4)

    local style = METRIC_STYLE[metric] or METRIC_STYLE.gold
    local isGold = (metric == "gold")
    local fmtVal = isGold and ns.Money or fmt
    local fmtAxis = isGold and ShortMoney or fmt
    local fmtRate = function(r)
        if not r then return ColorText("8f8272", "--") end
        return ColorText(style.hex, (isGold and ns.Money(r) or fmt(r)) .. "/h")
    end

    local chartPts = {}
    local rows = {}
    local cols
    local scopeLabel
    if histEntry then
        local nm = (histEntry.name and histEntry.name ~= "") and histEntry.name
            or date("%m-%d %H:%M", histEntry.started or histEntry.archived or 0)
        scopeLabel = nm
            .. (
                histEntry.category
                    and histEntry.category ~= ""
                    and (" [" .. SessionCatLabel(histEntry.category) .. "]")
                or ""
            )
        UpdateSessionBar(histEntry, false, true)
    else
        local scopeKey = ({
            ["7d"] = "period7d",
            ["30d"] = "period30d",
            global = "periodGlobal",
            session = "periodSession",
            today = "periodToday",
            all = "periodAll",
        })[ratesPeriod]
        scopeLabel = scopeKey and L[scopeKey] or ratesPeriod
        UpdateSessionBar(
            ratesPeriod == "session" and ns.HasActiveSession and ns.HasActiveSession() and db.session or nil,
            false,
            false
        )
    end

    if histEntry or ratesPeriod == "global" or ratesPeriod == "session" then
        local snap = histEntry and HistorySessionSnapshot(histEntry)
            or (M and M.Snapshot(ratesPeriod))
            or {
                scope = ratesPeriod,
                elapsed = 0,
                goldTotal = 0,
                goldByCat = {},
                xp = 0,
                xpSources = {},
                levels = 0,
                level = 0,
                xpCurrent = 0,
                xpMax = 0,
                xpRested = 0,
                maxLevel = 60,
                honor = 0,
                honorSources = {},
                hk = 0,
                pvpRank = 0,
                pvpRankPoints = 0,
                pvpRankThreshold = 0,
                rep = 0,
                repFactions = {},
                samples = {},
            }
        local elapsed = snap.elapsed or 0
        local rateOf = function(val) return elapsed >= 60 and ((val or 0) / elapsed * 3600) or nil end

        -- Build cumulative curve from samples + live endpoint
        for _, s in ipairs(snap.samples or {}) do
            local t = (type(s) == "table" and (s.t or s[1])) or 0
            local v
            if metric == "gold" then
                v = SampleGoldValue(s)
            elseif metric == "xp" then
                v = s.xp or 0
            elseif metric == "honor" then
                v = s.h or 0
            else
                v = s.r or 0
            end
            chartPts[#chartPts + 1] = { x = t, v = v, rate = t >= 60 and (v / t * 3600) or nil }
        end
        local curTotal = metric == "gold" and (snap.goldTotal or 0)
            or metric == "xp" and (snap.xp or 0)
            or metric == "honor" and (snap.honor or 0)
            or (snap.rep or 0)
        local liveT = math.floor(elapsed)
        if liveT > 0 then
            local last = chartPts[#chartPts]
            if not last or last.x < liveT then
                chartPts[#chartPts + 1] = { x = liveT, v = curTotal, rate = rateOf(curTotal) }
            elseif last.x == liveT then
                last.v = curTotal
                last.rate = rateOf(curTotal)
            end
        end

        local curRate = rateOf(curTotal)
        -- An archived session without expenses stores none: it must not fall back to the live session's.
        local expCopper
        if histEntry then
            expCopper = tonumber(histEntry.expenses) or 0
        else
            expCopper = (ratesPeriod == "session" and db.session and tonumber(db.session.expenses)) or 0
        end
        local kpi2Sub = Duration(elapsed)
        if metric == "gold" and expCopper > 0 then
            local netVal = curTotal - expCopper
            kpi2Sub = L.netProfit
                .. ": "
                .. SignedMoney(netVal)
                .. " · "
                .. L.sessionExpenses
                .. ": -"
                .. ShortMoney(expCopper)
        end
        SetKpi(1, (L[style.labelKey] or metric) .. " / h", fmtRate(curRate), scopeLabel .. " · " .. Duration(elapsed))
        SetKpi(2, L.statsTotal, fmtVal(curTotal), kpi2Sub)

        if metric == "gold" then
            local catList = {}
            for cat, v in pairs(snap.goldByCat or {}) do
                if v > 0 then catList[#catList + 1] = { cat = cat, v = v } end
            end
            table.sort(catList, function(a, b) return a.v > b.v end)
            local topCat = catList[1]
            SetKpi(
                3,
                L.statsCategory,
                topCat and (L[topCat.cat] or topCat.cat) or "--",
                topCat and ns.Money(topCat.v) or ""
            )
            local otherSnap = M and M.Snapshot(ratesPeriod == "global" and "session" or "global")
            local otherLbl = ratesPeriod == "global" and L.periodSession or L.periodGlobal
            SetKpi(
                4,
                otherLbl,
                otherSnap and ns.Money(otherSnap.goldTotal or 0) or ns.Money(0),
                otherSnap and Duration(otherSnap.elapsed or 0) or ""
            )

            for _, entry in ipairs(catList) do
                local share = curTotal > 0 and (entry.v / curTotal) or 0
                local meta = ns.CategoryMeta and ns.CategoryMeta(entry.cat)
                rows[#rows + 1] = {
                    barShare = share,
                    barColor = meta and meta.color or style.color,
                    cells = {
                        L[entry.cat] or entry.cat,
                        ns.Money(entry.v),
                        fmtRate(rateOf(entry.v)),
                        ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))),
                    },
                }
            end
            cols = {
                { label = L.statsCategory, w = 0.36, align = "LEFT" },
                { label = L.statsTotal, w = 0.24, align = "RIGHT" },
                { label = L.statsRate, w = 0.24, align = "RIGHT" },
                { label = L.statsShare, w = 0.16, align = "RIGHT" },
            }
        elseif metric == "xp" then
            local isMax = (snap.level or 0) >= (snap.maxLevel or 60) and (snap.xpMax or 0) <= 0
            local ttlStr = isMax and L.maxLevelReached or "--"
            if not isMax and curRate and curRate > 0 and (snap.xpMax or 0) > 0 then
                ttlStr = eta(math.max(0, snap.xpMax - (snap.xpCurrent or 0)) / curRate * 3600)
            end
            local pct = (snap.xpMax and snap.xpMax > 0) and math.floor((snap.xpCurrent or 0) / snap.xpMax * 100 + 0.5)
                or 0
            SetKpi(
                3,
                L.timeToLevel,
                ColorText(style.hex, ttlStr),
                (snap.level or 0) > 0
                        and (L.levelLabel:format(snap.level) .. (pct > 0 and (" · " .. pct .. "%") or ""))
                    or ""
            )
            SetKpi(
                4,
                L.restedXp,
                fmt(snap.xpRested or 0),
                (snap.levels or 0) > 0 and L.levelsGained:format(snap.levels) or ""
            )

            local src = snap.xpSources or {}
            for _, pair in ipairs({
                { "mob", L.srcMobs },
                { "quest", L.srcQuests },
                { "explore", L.srcExplore },
                { "other", L.srcOther },
            }) do
                local v = src[pair[1]] or 0
                if v > 0 then
                    local share = curTotal > 0 and (v / curTotal) or 0
                    rows[#rows + 1] = {
                        barShare = share,
                        barColor = style.color,
                        cells = {
                            pair[2],
                            fmt(v),
                            fmtRate(rateOf(v)),
                            ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))),
                        },
                    }
                end
            end
            cols = {
                { label = L.statsSource, w = 0.38, align = "LEFT" },
                { label = L.statsTotal, w = 0.22, align = "RIGHT" },
                { label = L.statsRate, w = 0.24, align = "RIGHT" },
                { label = L.statsShare, w = 0.16, align = "RIGHT" },
            }
        elseif metric == "honor" then
            local hkRate = rateOf(snap.hk or 0)
            SetKpi(3, L.honorableKills, tostring(snap.hk or 0), hkRate and (fmt(hkRate) .. "/h") or "")
            local rankSub = (snap.pvpRankThreshold or 0) > 0
                    and ("%s / %s"):format(fmt(snap.pvpRankPoints or 0), fmt(snap.pvpRankThreshold))
                or ""
            SetKpi(
                4,
                L.pvpRankLabel:format(snap.pvpRank or 0),
                (snap.pvpRank or 0) > 0 and tostring(snap.pvpRank) or "--",
                rankSub
            )

            local src = snap.honorSources or {}
            for _, pair in ipairs({ { "hk", L.honorableKills }, { "bonus", L.srcHonorBonus }, { "other", L.srcOther } }) do
                local v = src[pair[1]] or 0
                if v > 0 then
                    local share = curTotal > 0 and (v / curTotal) or 0
                    rows[#rows + 1] = {
                        barShare = share,
                        barColor = style.color,
                        cells = {
                            pair[2],
                            fmt(v),
                            fmtRate(rateOf(v)),
                            ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))),
                        },
                    }
                end
            end
            cols = {
                { label = L.statsSource, w = 0.38, align = "LEFT" },
                { label = L.statsTotal, w = 0.22, align = "RIGHT" },
                { label = L.statsRate, w = 0.24, align = "RIGHT" },
                { label = L.statsShare, w = 0.16, align = "RIGHT" },
            }
        else -- rep
            local facs = M and M.SortedFactions(snap.repFactions) or {}
            local topF = facs[1]
            SetKpi(
                3,
                L.statsFaction,
                topF and (topF.name or "--") or "--",
                topF and ((topF.standing or "") .. (topF.gained and (" · +" .. fmt(topF.gained)) or "")) or ""
            )
            local topEta = "--"
            if topF and M then
                local _, rem = M.FactionProgress(topF)
                local fr = rateOf(topF.gained or 0)
                if rem > 0 and fr and fr > 0 then topEta = eta(rem / fr * 3600) end
            end
            SetKpi(4, L.statsEta, ColorText(style.hex, topEta), L.statsFactionsCount:format(#facs))

            for _, f in ipairs(facs) do
                local share = curTotal > 0 and ((f.gained or 0) / curTotal) or 0
                local fr = rateOf(f.gained or 0)
                local _, rem = M.FactionProgress(f)
                local fEta = (rem > 0 and fr and fr > 0) and eta(rem / fr * 3600) or "--"
                rows[#rows + 1] = {
                    barShare = share,
                    barColor = style.color,
                    cells = {
                        f.name or "?",
                        ColorText("a8998a", f.standing or ""),
                        "+" .. fmt(f.gained or 0),
                        fmtRate(fr),
                        ColorText("a8998a", fEta),
                    },
                }
            end
            cols = {
                { label = L.statsFaction, w = 0.34, align = "LEFT" },
                { label = L.statsStanding, w = 0.18, align = "LEFT" },
                { label = L.statsTotal, w = 0.16, align = "RIGHT" },
                { label = L.statsRate, w = 0.18, align = "RIGHT" },
                { label = L.statsEta, w = 0.14, align = "RIGHT" },
            }
        end

        local chartOpts = {
            title = (L[style.labelKey] or metric) .. " — " .. scopeLabel,
            seriesLabel = L[style.labelKey] or metric,
            hint = L.metricChartHint,
            color = style.color,
            zeroBase = true,
            minPad = isGold and 10000 or 50,
            formatAxis = fmtAxis,
            formatX = function(pt) return Duration(pt.x) end,
            hoverFormatX = function(pt) return Duration(pt.t) end,
            hoverFormatVal = function(pt) return fmtVal(pt.v) end,
            hoverFormatSub = function(pt)
                if pt.rate and pt.rate > 0 then
                    return L.statsRate, (isGold and ns.Money(pt.rate) or fmt(pt.rate)) .. "/h"
                end
                return nil, nil
            end,
        }
        lastSeriesChart = { pts = chartPts, opts = chartOpts }
    else
        -- 7d / 30d daily progression graph from db.daily
        local cutoffKey = PeriodCutoffs(ratesPeriod)
        local dayKeys = {}
        for dayKey, d in pairs(db.daily or {}) do
            if type(d) == "table" and (not cutoffKey or dayKey >= cutoffKey) then dayKeys[#dayKeys + 1] = dayKey end
        end
        table.sort(dayKeys)

        local sumVal, sumTime, sumHK = 0, 0, 0
        for idx, dayKey in ipairs(dayKeys) do
            local d = db.daily[dayKey]
            local dt = d.activeTime or 0
            local dv = 0
            if metric == "gold" then
                for _, lb in pairs(d.loot or {}) do
                    dv = dv + (lb.v or 0)
                end
            elseif metric == "xp" then
                dv = d.xp or 0
            elseif metric == "honor" then
                dv = d.honor or 0
                sumHK = sumHK + (d.hk or 0)
            else
                dv = d.rep or 0
            end
            sumVal = sumVal + dv
            sumTime = sumTime + dt
            local dr = dt >= 60 and (dv / dt * 3600) or nil
            chartPts[#chartPts + 1] = { x = idx, v = dv, label = dayKey, rate = dr }
        end

        local avgRate = sumTime >= 60 and (sumVal / sumTime * 3600) or nil
        SetKpi(1, (L[style.labelKey] or metric) .. " / h", fmtRate(avgRate), scopeLabel)
        SetKpi(2, L.statsTotal, fmtVal(sumVal), L.statsDays .. ": " .. tostring(#dayKeys))
        SetKpi(3, L.statsTime, Duration(sumTime), "")
        if metric == "honor" then
            SetKpi(4, L.honorableKills, tostring(sumHK), "")
        else
            local avgDay = #dayKeys > 0 and (sumVal / #dayKeys) or 0
            SetKpi(4, L.avgPrefix .. " " .. L.statsDay, fmtVal(avgDay), "")
        end

        -- Newest day first in the table
        for i = #chartPts, 1, -1 do
            local pt = chartPts[i]
            local d = db.daily[pt.label] or {}
            local dt = d.activeTime or 0
            rows[#rows + 1] = {
                barShare = sumVal > 0 and (pt.v / sumVal) or 0,
                barColor = style.color,
                cells = {
                    pt.label,
                    fmtVal(pt.v),
                    dt > 0 and Duration(dt) or ColorText("8f8272", "--"),
                    fmtRate(pt.rate),
                },
            }
        end
        cols = {
            { label = L.statsDay, w = 0.26, align = "LEFT" },
            { label = L.statsTotal, w = 0.26, align = "RIGHT" },
            { label = L.statsTime, w = 0.22, align = "RIGHT" },
            { label = L.statsRate, w = 0.26, align = "RIGHT" },
        }

        local chartOpts = {
            title = (L[style.labelKey] or metric) .. " — " .. scopeLabel,
            seriesLabel = L[style.labelKey] or metric,
            hint = L.metricChartHint,
            color = style.color,
            zeroBase = true,
            minPad = isGold and 10000 or 50,
            formatAxis = fmtAxis,
            formatX = function(pt) return pt.label or "" end,
            hoverFormatX = function(pt) return pt.label or "" end,
            hoverFormatVal = function(pt) return fmtVal(pt.v) end,
            hoverFormatSub = function(pt)
                if pt.rate and pt.rate > 0 then
                    return L.statsRate, (isGold and ns.Money(pt.rate) or fmt(pt.rate)) .. "/h"
                end
                return nil, nil
            end,
        }
        lastSeriesChart = { pts = chartPts, opts = chartOpts }
    end

    local chartTop = CONTENT_TOP - KPI_H - 10
    local boxH = WealthChartBoxHeight(chartTop)
    chartBox:ClearAllPoints()
    chartBox:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, chartTop)
    chartBox:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, chartTop)
    chartBox:SetHeight(boxH)
    chartBox:Show()
    UI.DrawSeriesChart(chartBox, curW, lastSeriesChart.pts, lastSeriesChart.opts, boxH)
    ConfigureTable(chartTop - boxH - 10, cols, rows)
end

local function RenderOverview()
    local L = ns.L
    chartBox:Hide()
    lastChartData = nil
    lastSeriesChart = nil
    settingsBox:Hide()
    UpdateSessionBar(nil)
    SetPeriodBar("daily")
    SetSubButtons(nil)
    LayoutKpis(4)
    Cmp.ShowOverviewToggle()
    if Cmp.overviewMode == "chars" then return Cmp.RenderCharacters(CONTENT_TOP - KPI_H - 10) end

    local p = AggregatePeriod(activePeriod)
    local accTotal = ns.Wealth.Total()
    local dDay = ns.Wealth.Delta(db.wealth.accountHistory, 86400, accTotal)

    -- Change against the equivalent previous period (not for "all"). The current period is not over yet, so the
    -- earlier one is scaled to the part of it that has passed; nothing is shown while that part is tiny or when the
    -- earlier period starts before the first saved day (it would be incomplete, not zero).
    local prev, cmpLabel, scale = nil, CMP_LABEL[activePeriod], 1
    if cmpLabel then
        local back = PERIOD_DAYS_BACK[activePeriod]
        local startTs = LocalMidnight(time(), 0)
        local frac = math.max(0, math.min(1, (time() - startTs) / 86400))
        scale = (back + frac) / (back + 1)
        local prevStartKey = PreviousCutoffs(activePeriod)
        local firstKey
        for dayKey, d in pairs(db.daily or {}) do
            if type(d) == "table" and type(dayKey) == "string" and (not firstKey or dayKey < firstKey) then
                firstKey = dayKey
            end
        end
        if scale >= 0.05 and firstKey and prevStartKey >= firstKey then prev = AggregatePeriod(activePeriod, true) end
    end
    local function change(cur, old)
        if not prev then return nil, nil end
        local scaled = old * scale
        local txt = UI.DeltaText(cur, scaled)
        if not txt then return nil, nil end
        local help = L.cmpHelp:format(L[cmpLabel], ShortMoney(scaled))
        if scale < 0.999 then help = help .. " " .. L.cmpProrated end
        return txt, help
    end
    local d2, h2 = change(p.lootTotal, prev and prev.lootTotal)
    local d3, h3 = change(p.income - p.expense, prev and (prev.income - prev.expense))
    local d4, h4 = change(p.ah.net, prev and prev.ah.net)

    SetKpi(1, L.accountTotal, ns.Money(accTotal), L.period24h .. ": " .. SignedMoney(dDay))
    SetKpi(2, L.lootTotal, ns.Money(p.lootTotal), L.vendorGuaranteed .. ": " .. ns.Money(p.vendorTotal), d2, h2)
    SetKpi(
        3,
        L.net,
        SignedMoney(p.income - p.expense),
        ColorText("4ce64c", "+" .. ShortMoney(p.income)) .. " / " .. ColorText("f05454", "-" .. ShortMoney(p.expense)),
        d3,
        h3
    )
    SetKpi(4, L.ahSales, ns.Money(p.ah.net), L.salesCount:format(p.ah.sales), d4, h4)

    local list = {}
    local catEntries = {}
    for cat, v in pairs(p.lootByCat or {}) do
        if v > 0 then catEntries[#catEntries + 1] = { cat = cat, v = v } end
    end
    table.sort(catEntries, function(a, b)
        if a.v ~= b.v then return a.v > b.v end
        local oa = ns.CategoryMeta and ns.CategoryMeta(a.cat).order or 999
        local ob = ns.CategoryMeta and ns.CategoryMeta(b.cat).order or 999
        if oa ~= ob then return oa < ob end
        return a.cat < b.cat
    end)
    if #catEntries > 0 then
        list[#list + 1] = { isSection = true, cells = { ColorText("ffd100", L.secOverviewLoot), "", "", "" } }
    end
    for _, entry in ipairs(catEntries) do
        local cat, v = entry.cat, entry.v
        local share = p.lootTotal > 0 and (v / p.lootTotal) or 0
        local meta = ns.CategoryMeta and ns.CategoryMeta(cat)
        list[#list + 1] = {
            cells = {
                (L[cat] or cat),
                ColorText("a8998a", L.lootLabel or L.loot),
                ns.Money(v),
                ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))),
            },
            barShare = share,
            barColor = meta and meta.color or nil,
        }
    end
    if p.income > 0 or p.expense > 0 then
        list[#list + 1] = { isSection = true, cells = { ColorText("ffd100", L.secOverviewCashflow), "", "", "" } }
    end
    -- The kinds with an amount, the largest first: { kind, label, amount }.
    local function byAmount(kinds, amounts)
        local out = {}
        for i, pair in ipairs(kinds) do
            local v = amounts[pair[1]] or 0
            if v > 0 then out[#out + 1] = { pair[1], pair[2], v, i } end
        end
        table.sort(out, function(a, b)
            if a[3] ~= b[3] then return a[3] > b[3] end
            return a[4] < b[4]
        end)
        return out
    end
    for _, pair in
        ipairs(byAmount({
            { "ah", L.cfAh },
            { "dungeon", L.cfDungeon },
            { "loot", L.cfLoot },
            { "quest", L.cfQuest },
            { "vendor", L.cfVendor },
            { "trade", L.cfTrade },
            { "mail", L.cfMail },
            { "other", L.cfOther },
        }, p.incomeByKind))
    do
        local v = pair[3]
        local share = p.income > 0 and (v / p.income) or 0
        list[#list + 1] = {
            cells = {
                pair[2],
                ColorText("4ce64c", L.income),
                ColorText("4ce64c", "+" .. ns.Money(v)),
                ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))),
            },
            barShare = share,
            barColor = { 0.25, 0.75, 0.30 },
        }
    end
    for _, pair in
        ipairs(byAmount({
            { "repair", L.cfRepair },
            { "ahBuy", L.cfAhBuy },
            { "ahDeposit", L.cfAhDeposit },
            { "vendor", L.cfVendorBuy },
            { "taxi", L.cfTaxi },
            { "trainer", L.cfTrainer },
            { "mail", L.cfMailOut },
            { "trade", L.cfTradeOut },
            { "other", L.cfOtherOut },
        }, p.expenseByKind))
    do
        local v = pair[3]
        local share = p.expense > 0 and (v / p.expense) or 0
        list[#list + 1] = {
            cells = {
                pair[2],
                ColorText("f05454", L.expense),
                ColorText("f05454", "-" .. ns.Money(v)),
                ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))),
            },
            barShare = share,
            barColor = { 0.85, 0.28, 0.28 },
        }
    end
    local items = {}
    for _, it in pairs(p.items) do
        items[#items + 1] = it
    end
    table.sort(items, function(a, b) return a.v > b.v end)
    if #items > 0 then
        list[#list + 1] = { isSection = true, cells = { ColorText("ffd100", L.secOverviewTopItems), "", "", "" } }
    end
    for i = 1, math.min(#items, 12) do
        local it = items[i]
        local share = p.lootTotal > 0 and (it.v / p.lootTotal) or 0
        list[#list + 1] = {
            itemID = it.id,
            cells = {
                ItemText(it.id, it.name, it.q) .. ColorText("a8998a", " x" .. tostring(it.n)),
                L[it.cat] or "",
                ns.Money(it.v),
                ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))),
            },
        }
    end

    -- A fresh install has nothing to total: show the empty state instead of four zero cards.
    if #list == 0 and p.lootTotal == 0 and p.income == 0 and p.expense == 0 and (p.ah.sales or 0) == 0 then
        for i = 1, 4 do
            SetKpi(i, nil)
        end
    end

    -- Current bag state (not part of the period): free slots and the vendor value of the gray items.
    local bagSummary = #list > 0 and ns.Bags.Get() or nil
    if bagSummary and bagSummary.total > 0 then
        list[#list + 1] = { isSection = true, cells = { ColorText("ffd100", L.secOverviewBags), "", "", "" } }
        list[#list + 1] = {
            cells = {
                L.bagsFree,
                "",
                ("%d / %d"):format(bagSummary.free, bagSummary.total),
                "",
            },
        }
        if bagSummary.junkValue > 0 then
            list[#list + 1] = {
                raw = { [3] = bagSummary.junkValue },
                cells = {
                    L.bagsJunk,
                    ColorText("a8998a", tostring(bagSummary.junkItems)),
                    ns.Money(bagSummary.junkValue),
                    "",
                },
            }
        end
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
    lastSeriesChart = nil
    settingsBox:Hide()
    UpdateSessionBar(nil)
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
        sub1 = (selectedEntry.realm and selectedEntry.realm ~= "") and (("%d%% · %s"):format(pct, selectedEntry.realm))
            or ("%d%%"):format(pct)
    else
        local charCount = 0
        for _ in pairs(db.wealth.chars or {}) do
            charCount = charCount + 1
        end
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
            chars[#chars + 1] = {
                key = key,
                name = c.name or key,
                realm = c.realm or "",
                class = c.class,
                money = c.money or 0,
                history = c.history,
            }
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
            cells = {
                nameTxt,
                ns.Money(c.money),
                ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))),
                SignedMoney(cd24),
                SignedMoney(cd7),
            },
        }
    end
    if bankMoney > 0 then
        list[#list + 1] = {
            cells = {
                ColorText("ffd100", L.accountBank),
                ns.Money(bankMoney),
                ColorText("a8998a", total > 0 and ("%d%%"):format(math.floor(bankMoney / total * 100 + 0.5)) or ""),
                "",
                "",
            },
        }
    end
    for _, tr in ipairs(db.wealth.transit or {}) do
        list[#list + 1] = {
            cells = {
                ColorText("7fa7e0", L.inTransit .. ": " .. (tr.from or "?") .. " -> " .. (tr.to or "?")),
                ns.Money(tr.amount or 0),
                "",
                "",
                "",
            },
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
        if r.difficulty and r.difficulty ~= "" then GameTooltip:AddLine(r.difficulty, 0.75, 0.75, 0.75) end
        GameTooltip:AddDoubleLine(L.coins, ns.Money(r.coin or 0), 0.85, 0.85, 0.85, 1, 1, 1)
        GameTooltip:AddDoubleLine(L.lootTotal, ns.Money(r.lootValue or 0), 0.85, 0.85, 0.85, 1, 1, 1)
        local items = {}
        if type(r.items) == "table" then
            if #r.items > 0 then
                items = r.items
            else
                for _, it in pairs(r.items) do
                    items[#items + 1] = it
                end
                table.sort(items, function(a, b) return (a.value or 0) > (b.value or 0) end)
            end
        end
        if #items > 0 then
            GameTooltip:AddLine(" ")
            for idx = 1, math.min(#items, 8) do
                local it = items[idx]
                local qty = (it.count and it.count > 1) and (" x" .. tostring(it.count)) or ""
                GameTooltip:AddDoubleLine(
                    ItemText(it.id, it.name, it.quality) .. ColorText("a8998a", qty),
                    ns.Money(it.value or 0),
                    1,
                    1,
                    1,
                    1,
                    1,
                    1
                )
            end
        end
    end
end

local function UpdateMobBar(shown, isDetail)
    if not mobBar then return end
    if not shown then
        mobBar:Hide()
        return
    end
    local L = ns.L
    local b = mobBarBtns
    b.back.label:SetText(L.trackerBackMobs)
    b.filter.label:SetText(mobFilterKind == "mob" and L.trackerFilterMobs or L.trackerFilterAll)
    b.filter:setActive(mobFilterKind == "all")
    b.open.label:SetText(L.trackerOpenWindow)

    local x = 0
    for _, spec in ipairs({
        { btn = b.back, w = 104, shown = isDetail },
        { btn = b.filter, w = 104, shown = not isDetail },
        { btn = b.open, w = 136, shown = true },
    }) do
        if spec.shown then
            spec.btn:ClearAllPoints()
            spec.btn:SetSize(spec.w, 20)
            spec.btn:SetPoint("LEFT", mobBar, "LEFT", x, 0)
            spec.btn:Show()
            x = x + spec.w + 6
        else
            spec.btn:Hide()
        end
    end
    mobBar:Show()
end

-- The loot tracker's formatting and tooltip are shared with the floating window (StatsWidgets).
local FormatMobRate, MobKindTag = UI.FormatRateN, UI.KindTag

local function BuildMobTooltip(m)
    return function() UI.FillMobTooltip(m, { extended = true, items = 10, hint = ns.L.trackerMobHint }) end
end

---------------------------------------------------------------------------
-- Session comparison, best-session marker, per-instance run totals (kept in the Cmp table: upvalue limit)
---------------------------------------------------------------------------
Cmp.BEST_MIN = 300 -- seconds of session time before a session can be the best one
Cmp.STAR = "|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_1:12:12|t "
Cmp.EXPENSE_KINDS = {
    { "repair", "cfRepair" },
    { "ahBuy", "cfAhBuy" },
    { "ahDeposit", "cfAhDeposit" },
    { "vendor", "cfVendorBuy" },
    { "taxi", "cfTaxi" },
    { "trainer", "cfTrainer" },
    { "mail", "cfMailOut" },
    { "trade", "cfTradeOut" },
    { "other", "cfOtherOut" },
}

-- Money, rates and counts of one archived session (rates are nil under one minute: too noisy to compare).
function Cmp.SessionFigures(h)
    local gold = 0
    for _, v in pairs(h.gold or {}) do
        gold = gold + (tonumber(v) or 0)
    end
    local items = 0
    for _, list in pairs(h.items or {}) do
        if type(list) == "table" then
            for _, it in pairs(list) do
                if type(it) == "table" then items = items + (tonumber(it.count) or 1) end
            end
        end
    end
    local el = tonumber(h.elapsed) or 0
    local function per(v)
        if el < 60 then return nil end
        return (tonumber(v) or 0) / el * 3600
    end
    local exp = tonumber(h.expenses) or 0
    local cash = ns.SessionCash and ns.SessionCash(h) or nil
    return {
        gold = gold,
        elapsed = el,
        items = items,
        gph = per(gold),
        xph = per(h.xp),
        hph = per(h.honor),
        rph = per(h.rep),
        expenses = exp,
        net = gold - exp,
        income = tonumber(h.income) or 0,
        cash = cash,
    }
end

-- Expense kinds of a session as ordered {label, copper} pairs; unknown kinds fold into "other".
function Cmp.ExpenseLines(kinds)
    local out, seen, rest = {}, {}, 0
    if type(kinds) ~= "table" then return out end
    for _, spec in ipairs(Cmp.EXPENSE_KINDS) do
        seen[spec[1]] = true
        local v = tonumber(kinds[spec[1]]) or 0
        if spec[1] ~= "other" and v > 0 then out[#out + 1] = { ns.L[spec[2]], v, spec[1] } end
    end
    for k, v in pairs(kinds) do
        if not seen[k] then rest = rest + (tonumber(v) or 0) end
    end
    local other = (tonumber(kinds.other) or 0) + rest
    if other > 0 then out[#out + 1] = { ns.L.cfOtherOut, other, "other" } end
    return out
end

-- Count, weighted average gold/h and best gold/h over the given archived sessions.
function Cmp.SessionSummary(list)
    local sum = { count = #list, gold = 0, elapsed = 0 }
    for _, h in ipairs(list) do
        local f = Cmp.SessionFigures(h)
        if f.gph then
            sum.gold, sum.elapsed = sum.gold + f.gold, sum.elapsed + f.elapsed
            -- "Best" needs five minutes of play: a lucky short session would win on noise alone.
            if f.elapsed >= Cmp.BEST_MIN and (not sum.best or f.gph > sum.bestGph) then
                sum.best, sum.bestGph = h, f.gph
            end
        end
    end
    sum.avgGph = sum.elapsed >= 60 and (sum.gold / sum.elapsed * 3600) or nil
    return sum
end

-- Average gold/h of all rated archived sessions of one category (and how many there are).
function Cmp.CategoryAverage(history, category)
    local list = {}
    for _, h in ipairs(history or {}) do
        if h.category == category then list[#list + 1] = h end
    end
    local sum = Cmp.SessionSummary(list)
    local n = 0
    for _, h in ipairs(list) do
        if Cmp.SessionFigures(h).gph then n = n + 1 end
    end
    return sum.avgGph, n
end

-- Per-instance totals of finished runs: runs, average duration / gold / gold per hour, best gold per hour.
function Cmp.AggregateRuns(runs)
    local byKey, out = {}, {}
    for _, r in ipairs(runs) do
        if not r.isActive then
            local name = r.instance or "?"
            local diff = (r.difficulty and r.difficulty ~= "") and r.difficulty or nil
            local key = name .. "\031" .. (diff or "")
            local a = byKey[key]
            if not a then
                a = {
                    instance = name,
                    difficulty = diff,
                    runs = 0,
                    elapsed = 0,
                    gold = 0,
                    rated = 0,
                    ratedGold = 0,
                    best = 0,
                }
                byKey[key] = a
                out[#out + 1] = a
            end
            local el, gold = tonumber(r.elapsed) or 0, tonumber(r.total) or 0
            a.runs, a.elapsed, a.gold = a.runs + 1, a.elapsed + el, a.gold + gold
            if el >= 60 then
                a.rated, a.ratedGold = a.rated + el, a.ratedGold + gold
                a.best = math.max(a.best, gold / el * 3600)
            end
        end
    end
    for _, a in ipairs(out) do
        a.avgElapsed = a.elapsed / a.runs
        a.avgGold = a.gold / a.runs
        a.avgGph = a.rated >= 60 and (a.ratedGold / a.rated * 3600) or nil
    end
    table.sort(out, function(x, y)
        if (x.avgGph or -1) ~= (y.avgGph or -1) then return (x.avgGph or -1) > (y.avgGph or -1) end
        if x.instance ~= y.instance then return x.instance < y.instance end
        return (x.difficulty or "") < (y.difficulty or "")
    end)
    return out
end

-- Side-by-side popup of two archived sessions; the better value of each row is green.
function Cmp.ShowSessionCompare(a, b)
    local L = ns.L
    local m = Cmp.compare
    if not m then
        m = CreateFrame("Frame", "GoldPerHourCompareFrame", UIParent)
        m:SetWidth(460)
        m:SetPoint("CENTER")
        m:SetFrameStrata("DIALOG")
        m:SetMovable(true)
        m:SetClampedToScreen(true)
        m:EnableMouse(true)
        m:RegisterForDrag("LeftButton")
        m:SetScript("OnDragStart", function(self) self:StartMoving() end)
        m:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
        frameBox(m, nil, THEME.outerShadow, -1)
        frameBox(m, THEME.bg, THEME.border, 0)
        m.hdr = m:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        m.hdr:SetPoint("TOPLEFT", 12, -10)
        m.hdr:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
        local close = flatButton(m, "ghost")
        close:SetSize(22, 22)
        close:SetPoint("TOPRIGHT", -8, -6)
        close.label:SetText("×")
        close:SetScript("OnClick", function() m:Hide() end)
        m.cols = {}
        for i = 1, 2 do
            local fs = m:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            fs:SetPoint("TOPRIGHT", -12 - (2 - i) * 130, -34)
            fs:SetWidth(126)
            fs:SetJustifyH("RIGHT")
            fs:SetWordWrap(false)
            m.cols[i] = fs
        end
        m.rows = {}
        if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, "GoldPerHourCompareFrame") end
        m:Hide()
        Cmp.compare = m
    end
    local fa, fb = Cmp.SessionFigures(a), Cmp.SessionFigures(b)
    local function title(h)
        local t = (h.name and h.name ~= "") and h.name or date("%Y-%m-%d %H:%M", h.started or h.archived or 0)
        return t
    end
    m.hdr:SetText(L.cmpTitle)
    m.cols[1]:SetText(ColorText("ffd100", title(a)))
    m.cols[2]:SetText(ColorText("ffd100", title(b)))
    local fmt = ns.Metrics and ns.Metrics.FormatCompact or function(v) return tostring(math.floor((v or 0) + 0.5)) end
    local function money(v) return v and ns.Money(v) or "--" end
    local function rate(v) return v and (fmt(v) .. "/h") or "--" end
    local function gph(v) return v and (ns.Money(v) .. "/h") or "--" end
    -- { label, value A, value B, formatter, better (1 = higher, -1 = lower, 0 = neither), isDetail }
    local lines = {
        { L.grossLoot, fa.gold, fb.gold, money, 1 },
        { L.statsPerHour, fa.gph, fb.gph, gph, 1 },
        { L.statsDuration, fa.elapsed, fb.elapsed, Duration, 0 },
        { L.cmpItems, fa.items, fb.items, tostring, 1 },
        { L.metricXpShort .. "/h", fa.xph, fb.xph, rate, 1 },
        { L.metricHonorShort .. "/h", fa.hph, fb.hph, rate, 1 },
        { L.metricRepShort .. "/h", fa.rph, fb.rph, rate, 1 },
        { L.sessionExpenses, fa.expenses, fb.expenses, money, -1 },
    }
    -- Expense kinds that either session has, then the net result.
    local la, lb = Cmp.ExpenseLines(a.expenseByKind), Cmp.ExpenseLines(b.expenseByKind)
    local kinds, order = {}, {}
    for _, e in ipairs(la) do
        kinds[e[3]] = { e[1], e[2], 0 }
        order[#order + 1] = e[3]
    end
    for _, e in ipairs(lb) do
        if not kinds[e[3]] then
            kinds[e[3]] = { e[1], 0, e[2] }
            order[#order + 1] = e[3]
        else
            kinds[e[3]][3] = e[2]
        end
    end
    for _, k in ipairs(order) do
        local e = kinds[k]
        lines[#lines + 1] = { "  " .. e[1], e[2], e[3], money, 0, true }
    end
    lines[#lines + 1] = { L.netProfit, fa.net, fb.net, SignedMoney, 1 }
    -- The wallet view (loot coin + sales, quest gold, mail - expenses), only when either session sold something.
    if fa.income > 0 or fb.income > 0 then lines[#lines + 1] = { L.metricCash, fa.cash, fb.cash, SignedMoney, 1 } end

    local y = -54
    for i, ln in ipairs(lines) do
        local row = m.rows[i]
        if not row then
            row = {}
            row.label = m:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.label:SetJustifyH("LEFT")
            row.label:SetWidth(180)
            row.label:SetWordWrap(false)
            row.v = {}
            for c = 1, 2 do
                local fs = m:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                fs:SetWidth(126)
                fs:SetJustifyH("RIGHT")
                fs:SetWordWrap(false)
                row.v[c] = fs
            end
            m.rows[i] = row
        end
        row.label:ClearAllPoints()
        row.label:SetPoint("TOPLEFT", 12, y)
        row.label:SetText(ColorText(ln[6] and "a8998a" or "d8cdb8", ln[1]))
        local va, vb = ln[2], ln[3]
        local winA, winB = false, false
        if ln[5] ~= 0 and va and vb and va ~= vb then
            winA = (va > vb) == (ln[5] == 1)
            winB = not winA
        end
        for c = 1, 2 do
            local win = winB
            if c == 1 then win = winA end
            row.v[c]:ClearAllPoints()
            row.v[c]:SetPoint("TOPRIGHT", m, "TOPRIGHT", -12 - (2 - c) * 130, y)
            local val = vb
            if c == 1 then val = va end
            row.v[c]:SetText(ColorText(win and "4ce64c" or "f1eadd", ln[4](val)))
            row.v[c]:Show()
        end
        row.label:Show()
        y = y - 16
    end
    for i = #lines + 1, #m.rows do
        m.rows[i].label:Hide()
        m.rows[i].v[1]:Hide()
        m.rows[i].v[2]:Hide()
    end
    m:SetHeight(-y + 14)
    m:Show()
end

function Cmp.FindSession(id)
    for _, h in ipairs((db and db.history) or {}) do
        if h.id == id then return h end
    end
end

Stats.Cmp = Cmp

-- Loot > Daytime: weighted gold/h per 3-hour block of the day or per weekday (ns.TimeOfDay), as a table with the
-- usual export, sort and star convention of the Sessions view. The Weekday / Daytime toggle sits in the runs bar.
function Cmp.RenderTimeOfDay(list, tableTop, cutoffTs)
    local L, TOD = ns.L, ns.TimeOfDay
    local weekday = Cmp.todMode == "weekday"
    local visible = {}
    for _, h in ipairs(db.history or {}) do
        if type(h) == "table" and (tonumber(h.started) or tonumber(h.archived) or 0) >= cutoffTs then
            visible[#visible + 1] = h
        end
    end
    local res = TOD.Build(visible)
    local dash = ColorText("8f8272", "--")
    local function perHour(v) return v and ns.Money(v) or dash end

    local bestB, bestD = res.bestBlock and res.blocks[res.bestBlock], res.bestWeekday and res.weekdays[res.bestWeekday]
    SetKpi(
        1,
        L.sessionsKpi,
        tostring(res.qualifying),
        L.todCounted:format(res.qualifying, res.qualifying + res.skipped) .. "\n" .. L.todHelp
    )
    SetKpi(
        2,
        L.todBestBlock,
        (res.ok and bestB) and TOD.BlockLabel(bestB.index, res.blockHours) or dash,
        (res.ok and bestB) and (StripCodes(ns.Money(bestB.gph)) .. "/h") or ""
    )
    SetKpi(
        3,
        L.todBestDay,
        (res.ok and bestD) and L["todDay" .. bestD.index] or dash,
        (res.ok and bestD) and (StripCodes(ns.Money(bestD.gph)) .. "/h") or ""
    )
    SetKpi(4, L.todAverage, res.ok and perHour(res.gph) or dash, "")

    if res.ok then
        local rows, order = res.blocks, nil
        if weekday then
            rows, order = res.weekdays, TOD.WEEKDAY_ORDER
        end
        local bestIndex = weekday and res.bestWeekday or res.bestBlock
        for pos = 1, #rows do
            local r = rows[order and order[pos] or pos]
            local label = weekday and L["todDay" .. r.index] or TOD.BlockLabel(r.index, res.blockHours)
            local has = r.sessions > 0
            local gph = has and perHour(r.gph) or dash
            if has and r.index == bestIndex then gph = Cmp.STAR .. gph end
            list[#list + 1] = {
                sort = {
                    [1] = pos,
                    [2] = r.sessions,
                    [3] = r.elapsed,
                    [4] = r.gold,
                    [5] = r.gph or -1,
                    [6] = r.bestGph or -1,
                },
                raw = {
                    [1] = false,
                    [2] = r.sessions,
                    [3] = r.elapsed,
                    [4] = r.gold,
                    [5] = has and math.floor(r.gph + 0.5) or false,
                    [6] = has and math.floor(r.bestGph + 0.5) or false,
                },
                cells = {
                    label,
                    has and tostring(r.sessions) or dash,
                    has and Duration(r.elapsed) or dash,
                    has and ns.Money(r.gold) or dash,
                    gph,
                    has and ns.Money(r.bestGph) or dash,
                },
            }
        end
    end
    if runsBar then
        runsBarBtn:Hide()
        runsBar.exportBtn:ClearAllPoints()
        runsBar.exportBtn:SetPoint("LEFT", runsBar, "LEFT", 0, 0)
        runsBar.aggBtn.label:SetText(weekday and L.todBlock or L.todWeekday)
        runsBar.aggBtn:setActive(false)
        runsBar:Show()
    end
    ConfigureTable(tableTop, {
        { label = weekday and L.todWeekday or L.todBlock, w = 0.22, align = "LEFT" },
        { label = L.sessionsKpi, w = 0.12, align = "RIGHT" },
        { label = L.statsTime, w = 0.15, align = "RIGHT" },
        { label = L.statsGold, w = 0.17, align = "RIGHT" },
        { label = L.statsPerHour, w = 0.17, align = "RIGHT" },
        { label = L.todBestSession, w = 0.17, align = "RIGHT" },
    }, list, L.todEmpty)
end

-- Overview > Characters: the characters side by side (ns.CharCompare): wallet gold, the loot of the selected period, and
-- the time and gold/h of the always-on tracker. The played time is not saved per day, so time and gold/h are totals.
function Cmp.RenderCharacters(tableTop)
    local L, CC = ns.L, ns.CharCompare
    local fromDay = PeriodCutoffs(activePeriod)
    local res = CC.Build({
        wealth = db.wealth and db.wealth.chars,
        global = db.global and db.global.chars,
        daily = db.daily,
    }, {
        fromDay = fromDay,
        current = ns.CharKey and ns.CharKey(),
        elapsed = ns.Metrics and ns.Metrics.GlobalElapsed,
    })
    local dash = ColorText("8f8272", "--")
    local best = res.bestRow

    if not res.ok then
        for i = 1, 4 do
            SetKpi(i, nil)
        end
        ConfigureTable(tableTop, {
            { label = L.statsCharacter, w = 0.28, align = "LEFT" },
            { label = L.statsGold, w = 0.18, align = "RIGHT" },
            { label = L.cmpCharLoot, w = 0.18, align = "RIGHT" },
            { label = L.cmpCharTime, w = 0.16, align = "RIGHT" },
            { label = L.cmpCharRate, w = 0.20, align = "RIGHT" },
        }, {}, L.cmpCharsEmpty)
        return
    end

    SetKpi(1, L.cmpCharsKpi, tostring(res.count), L.cmpCharsHelp)
    SetKpi(
        2,
        L.cmpCharBestRate,
        best and ColorText(CLASS_COLORS[best.class] or "f1eadd", best.name) or dash,
        best and (StripCodes(ns.Money(best.gph)) .. "/h") or ""
    )
    SetKpi(3, L.cmpCharLoot, ns.Money(res.loot), "")
    SetKpi(4, L.statsGold, ns.Money(res.money), "")

    local list = {}
    for _, r in ipairs(res.rows) do
        local hex = CLASS_COLORS[r.class] or "f1eadd"
        local nameTxt = ColorText(hex, r.name) .. (r.realm ~= "" and ColorText("a8998a", " - " .. r.realm) or "")
        local gph = r.gph and ns.Money(r.gph) or dash
        if r.gph and r.key == res.best then gph = Cmp.STAR .. gph end
        list[#list + 1] = {
            barShare = res.loot > 0 and (r.loot / res.loot) or 0,
            sort = {
                [2] = r.money,
                [3] = r.loot,
                [4] = r.elapsed,
                [5] = r.gph or -1,
            },
            raw = {
                [1] = false,
                [2] = r.money,
                [3] = r.loot,
                [4] = r.elapsed,
                [5] = r.gph and math.floor(r.gph + 0.5) or false,
            },
            cells = {
                nameTxt,
                ns.Money(r.money),
                r.loot > 0 and ns.Money(r.loot) or dash,
                r.elapsed > 0 and Duration(r.elapsed) or dash,
                gph,
            },
        }
    end
    ConfigureTable(tableTop, {
        { label = L.statsCharacter, w = 0.28, align = "LEFT" },
        { label = L.statsGold, w = 0.18, align = "RIGHT" },
        { label = L.cmpCharLoot, w = 0.18, align = "RIGHT" },
        { label = L.cmpCharTime, w = 0.16, align = "RIGHT" },
        { label = L.cmpCharRate, w = 0.20, align = "RIGHT" },
    }, list, L.cmpCharsEmpty)
end

-- Bottom bar of the Overview: export plus the Sources / Characters switch.
function Cmp.ShowOverviewToggle()
    if not runsBar then return end
    local L = ns.L
    local chars = Cmp.overviewMode == "chars"
    runsBarBtn:Hide()
    runsBar.exportBtn:ClearAllPoints()
    runsBar.exportBtn:SetPoint("LEFT", runsBar, "LEFT", 0, 0)
    runsBar.aggBtn.label:SetText(chars and L.cmpViewSources or L.cmpViewChars)
    runsBar.aggBtn:setActive(false)
    runsBar.toggleFn = function() Cmp.overviewMode = chars and "sources" or "chars" end
    runsBar:Show()
end

local function RenderLoot()
    local L = ns.L
    chartBox:Hide()
    lastChartData = nil
    lastSeriesChart = nil
    settingsBox:Hide()
    UpdateSessionBar(nil)
    SetPeriodBar("daily")
    LayoutKpis(4)
    local view = subView.loot or "items"
    SetSubButtons(
        {
            { key = "items", label = L.subTopItems },
            { key = "mobs", label = L.subMobs },
            { key = "zones", label = L.subZones },
            { key = "runs", label = L.subRuns },
            { key = "drops", label = L.subDrops },
            { key = "sessions", label = L.subSessions },
            { key = "tod", label = L.subTod },
        },
        view,
        function(k)
            subView.loot = k
            if k ~= "mobs" then selectedMobKey = nil end
        end
    )

    local cutoffDay, cutoffTs = PeriodCutoffs(activePeriod)

    local list = {}
    local tableTop = CONTENT_TOP - KPI_H - 10

    if view == "mobs" then
        local scope = (activePeriod == "all") and "all" or "daily"
        local mobs, summary = {}, { totalKills = 0, uniqueMobs = 0, totalValue = 0, totalCoin = 0, totalVendor = 0 }
        if ns.LootTracker and ns.LootTracker.Aggregate then
            mobs, summary = ns.LootTracker.Aggregate(scope, mobFilterKind, cutoffDay)
            ns.LootTracker.SortMobs(mobs, "value")
        end

        local detailMob = nil
        if selectedMobKey then
            for _, m in ipairs(mobs) do
                if m.key == selectedMobKey then
                    detailMob = m
                    break
                end
            end
            if not detailMob then selectedMobKey = nil end
        end

        if detailMob then
            local kills = (detailMob.kills and detailMob.kills > 0) and detailMob.kills or 1
            SetKpi(
                1,
                UI.MobTitle(detailMob),
                tostring(detailMob.kills or 0) .. " " .. L.trackerKills,
                detailMob.zone or ""
            )
            SetKpi(
                2,
                L.statsTotal,
                ns.Money(detailMob.val or 0),
                L.trackerAvgKill .. ": " .. ns.Money(detailMob.avgPerKill or 0)
            )
            SetKpi(
                3,
                L.coins,
                ns.Money(detailMob.coin or 0),
                L.vendorGuaranteed .. ": " .. ns.Money(detailMob.vval or 0)
            )
            SetKpi(
                4,
                L.trackerItemsVal,
                ns.Money(detailMob.itemVal or 0),
                tostring(#(detailMob.itemList or {})) .. " " .. L.statsItem
            )

            if (detailMob.coin or 0) > 0 then
                local coinPerKill = (detailMob.coin or 0) / kills
                list[#list + 1] = {
                    onTooltip = function()
                        GameTooltip:SetText(L.coins, 1, 0.82, 0)
                        GameTooltip:AddDoubleLine(L.coinPerKill, ns.Money(coinPerKill), 0.75, 0.75, 0.75, 1, 1, 1)
                    end,
                    cells = {
                        "|TInterface\\Icons\\INV_Misc_Coin_01:15:15:0:0:64:64:4:60:4:60|t "
                            .. ColorText("ffd100", L.coins),
                        "-",
                        "-",
                        ns.Money(detailMob.coin or 0),
                        ColorText("a8998a", ns.Money(detailMob.coin or 0)),
                    },
                }
            end
            for _, it in ipairs(detailMob.itemList or {}) do
                list[#list + 1] = {
                    itemID = it.id,
                    -- The cell reads "~0.50" under low confidence: sort on the number, not on the text.
                    sort = { [3] = (it.n or 0) / kills },
                    raw = { [4] = it.v or 0, [5] = it.vv or 0 },
                    cells = {
                        ItemText(it.id, it.name, it.q),
                        tostring(it.n or 0),
                        (FormatMobRate((it.n or 0) / kills, detailMob.kills)),
                        ns.Money(it.v or 0),
                        ColorText("a8998a", ns.Money(it.vv or 0)),
                    },
                }
            end
            UpdateMobBar(true, true)
            ConfigureTable(tableTop, {
                { label = L.statsItem, w = 0.40, align = "LEFT" },
                { label = L.statsCount, w = 0.10, align = "RIGHT" },
                { label = L.trackerPerKill, w = 0.14, align = "RIGHT" },
                { label = L.statsValue, w = 0.18, align = "RIGHT" },
                { label = L.statsVendor, w = 0.18, align = "RIGHT" },
            }, list)
            footLeft:SetText("")
            return
        end

        local topMob = mobs[1]
        SetKpi(1, L.lootTotal, ns.Money(summary.totalValue), L.coins .. ": " .. ns.Money(summary.totalCoin))
        SetKpi(
            2,
            L.trackerKills,
            tostring(summary.totalKills),
            L.kpiKillsHelp .. "\n" .. L.trackerUniqueMobs .. ": " .. tostring(summary.uniqueMobs)
        )
        SetKpi(
            3,
            L.trackerAvgKill,
            summary.totalKills > 0 and ns.Money(summary.totalValue / summary.totalKills) or ColorText("8f8272", "--"),
            L.vendorGuaranteed .. ": " .. ns.Money(summary.totalVendor)
        )
        SetKpi(
            4,
            L.trackerTopMob,
            topMob and UI.MobTitle(topMob) or ColorText("8f8272", "--"),
            topMob and ns.Money(topMob.val) or ""
        )

        for _, m in ipairs(mobs) do
            local tag = MobKindTag(m.kind)
            local nameCell = UI.MobTitle(m)
            if tag then nameCell = nameCell .. " " .. ColorText("66b8ff", "[" .. tag .. "]") end
            local share = summary.totalValue > 0 and ((m.val or 0) / summary.totalValue) or 0
            list[#list + 1] = {
                barShare = share,
                onClick = function()
                    selectedMobKey = m.key
                    scrollOffset = 0
                    Stats.Refresh()
                end,
                onTooltip = BuildMobTooltip(m),
                raw = {
                    [3] = m.coin or 0,
                    [4] = m.itemVal or 0,
                    [5] = m.val or 0,
                    [6] = math.floor((m.avgPerKill or 0) + 0.5),
                },
                cells = {
                    nameCell,
                    tostring(m.kills or 0),
                    (m.coin or 0) > 0 and ns.Money(m.coin) or ColorText("8f8272", "-"),
                    (m.itemVal or 0) > 0 and ns.Money(m.itemVal) or ColorText("8f8272", "-"),
                    ns.Money(m.val or 0),
                    ns.Money(m.avgPerKill or 0),
                },
            }
        end
        UpdateMobBar(true, false)
        ConfigureTable(tableTop, {
            { label = L.trackerMob, w = 0.34, align = "LEFT" },
            { label = L.trackerKills, w = 0.08, align = "RIGHT" },
            { label = L.coins, w = 0.14, align = "RIGHT" },
            { label = L.trackerItemsVal, w = 0.14, align = "RIGHT" },
            { label = L.statsTotal, w = 0.15, align = "RIGHT" },
            { label = L.trackerAvgKill, w = 0.15, align = "RIGHT" },
        }, list, L.emptyMobs)
        footLeft:SetText("")
        return
    end

    local p = AggregatePeriod(activePeriod)
    local filteredRuns = {}
    if db.activeRun and (db.activeRun.started or 0) >= cutoffTs then
        local ar = db.activeRun
        local arTotal = (ar.coin or 0) + (ar.lootValue or 0)
        local arElapsed = math.max(0, time() - (ar.started or time()))
        filteredRuns[#filteredRuns + 1] = {
            started = ar.started,
            elapsed = arElapsed,
            instance = ar.instance,
            difficulty = ar.difficulty,
            coin = ar.coin,
            lootValue = ar.lootValue,
            total = arTotal,
            items = ar.items,
            isActive = true,
        }
    end
    for i = #(db.runs or {}), 1, -1 do
        local r = db.runs[i]
        if r and (r.started or 0) >= cutoffTs then filteredRuns[#filteredRuns + 1] = r end
    end

    local filteredDrops = {}
    for i = #(db.drops or {}), 1, -1 do
        local dr = db.drops[i]
        if dr and (dr.t or 0) >= cutoffTs then filteredDrops[#filteredDrops + 1] = dr end
    end

    SetKpi(1, L.lootTotal, ns.Money(p.lootTotal), L.statsDays .. ": " .. tostring(p.days))
    SetKpi(2, L.vendorGuaranteed, ns.Money(p.vendorTotal), "")
    SetKpi(3, L.subRuns, tostring(#filteredRuns), "")
    SetKpi(4, L.statsDrops, tostring(#filteredDrops), "")

    if view == "items" then
        local items = {}
        for _, it in pairs(p.items) do
            items[#items + 1] = it
        end
        table.sort(items, function(a, b) return a.v > b.v end)
        for _, it in ipairs(items) do
            list[#list + 1] = {
                itemID = it.id,
                raw = { [4] = it.v, [5] = it.vv },
                cells = {
                    ItemText(it.id, it.name, it.q),
                    L[it.cat] or "",
                    tostring(it.n),
                    ns.Money(it.v),
                    ColorText("a8998a", ns.Money(it.vv)),
                },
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
        for _, z in pairs(p.zones) do
            zones[#zones + 1] = z
        end
        -- Best gold per hour first (zones with less than five minutes of time have no rate and follow by gold); the bar
        -- behind a row is its rate relative to the best zone.
        local function zoneRate(z) return (z.t >= 300) and (z.v / z.t * 3600) or nil end
        local bestRate = 0
        for _, z in ipairs(zones) do
            bestRate = math.max(bestRate, zoneRate(z) or 0)
        end
        table.sort(zones, function(a, b)
            local ra, rb = zoneRate(a), zoneRate(b)
            if ra and rb and ra ~= rb then return ra > rb end
            if (ra ~= nil) ~= (rb ~= nil) then return ra ~= nil end
            if a.v ~= b.v then return a.v > b.v end
            return a.zone < b.zone
        end)
        for _, z in ipairs(zones) do
            local rate = zoneRate(z)
            list[#list + 1] = {
                barShare = (rate and bestRate > 0) and (rate / bestRate) or 0,
                barColor = { 0.83, 0.65, 0.23 },
                sort = { [2] = z.v, [3] = z.c, [4] = z.t, [5] = rate or -1 },
                cells = {
                    z.zone,
                    ns.Money(z.v),
                    z.c > 0 and ns.Money(z.c) or ColorText("8f8272", "-"),
                    z.t > 0 and Duration(z.t) or ColorText("8f8272", "-"),
                    rate and ns.Money(rate) or ColorText("8f8272", "--"),
                },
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
        local lo = ns.Ledger and ns.Ledger.GetLockoutStatus and ns.Ledger.GetLockoutStatus()
        if lo then
            local subTxt = L.lockoutsDaily:format(lo.daily, lo.dailyLimit)
            if lo.nextHourIn > 0 then
                subTxt = subTxt .. " · " .. L.lockoutsNextFree:format(Duration(lo.nextHourIn))
            end
            SetKpi(
                3,
                L.lockoutsLabel,
                ColorText(
                    lo.hourly >= lo.hourlyLimit and "f05454" or "ffd100",
                    L.lockoutsHourly:format(lo.hourly, lo.hourlyLimit)
                ),
                subTxt
            )
        end
        local aggMode = Cmp.runsByInstance
        if aggMode then
            for _, a in ipairs(Cmp.AggregateRuns(filteredRuns)) do
                list[#list + 1] = {
                    sort = {
                        [2] = a.runs,
                        [3] = a.avgElapsed,
                        [4] = a.avgGold,
                        [5] = a.avgGph or -1,
                        [6] = a.best,
                    },
                    cells = {
                        a.difficulty and (a.instance .. ColorText("a8998a", " (" .. a.difficulty .. ")")) or a.instance,
                        tostring(a.runs),
                        Duration(a.avgElapsed),
                        ns.Money(a.avgGold),
                        a.avgGph and ns.Money(a.avgGph) or ColorText("8f8272", "--"),
                        a.best > 0 and ns.Money(a.best) or ColorText("8f8272", "--"),
                    },
                }
            end
        end
        for _, r in ipairs(aggMode and {} or filteredRuns) do
            local gph = (r.elapsed and r.elapsed >= 60) and ns.Money((r.total or 0) / r.elapsed * 3600)
                or ColorText("8f8272", "--")
            local instName = r.instance or "?"
            if r.difficulty and r.difficulty ~= "" then
                instName = instName .. ColorText("a8998a", " (" .. r.difficulty .. ")")
            end
            if r.isActive then
                instName = instName .. " " .. ColorText("4ce64c", "[" .. (L.activeRunTag or "active") .. "]")
            end
            list[#list + 1] = {
                onTooltip = BuildRunTooltip(r),
                sort = { [1] = r.started or 0, [3] = r.elapsed or 0 },
                raw = {
                    [4] = r.total or 0,
                    [5] = (r.elapsed and r.elapsed >= 60) and math.floor((r.total or 0) / r.elapsed * 3600 + 0.5)
                        or false,
                },
                cells = {
                    ColorText("a8998a", date("%m-%d %H:%M", r.started or 0)),
                    instName,
                    Duration(r.elapsed),
                    ns.Money(r.total or 0),
                    gph,
                },
            }
        end
        if runsBar then
            runsBarBtn:Show()
            runsBar.exportBtn:ClearAllPoints()
            runsBar.exportBtn:SetPoint("LEFT", runsBarBtn, "RIGHT", 6, 0)
            runsBarBtn.label:SetText(L.lockoutsResetBtn)
            local labelW = runsBarBtn.label.GetUnboundedStringWidth and runsBarBtn.label:GetUnboundedStringWidth()
            runsBarBtn:SetSize(math.max(130, math.ceil(tonumber(labelW) or 0) + 20), 20)
            runsBar.aggBtn.label:SetText(aggMode and L.runsAllRuns or L.runsPerInstance)
            runsBar.aggBtn:setActive(aggMode and true or false)
            runsBar:Show()
        end
        if aggMode then
            ConfigureTable(tableTop, {
                { label = L.statsInstance, w = 0.28, align = "LEFT" },
                { label = L.runsCount, w = 0.08, align = "RIGHT" },
                { label = L.runsAvgDuration, w = 0.14, align = "RIGHT" },
                { label = L.runsAvgGold, w = 0.17, align = "RIGHT" },
                { label = L.runsAvgPerHour, w = 0.17, align = "RIGHT" },
                { label = L.runsBestPerHour, w = 0.16, align = "RIGHT" },
            }, list)
        else
            ConfigureTable(tableTop, {
                { label = L.statsWhen, w = 0.18, align = "LEFT" },
                { label = L.statsInstance, w = 0.34, align = "LEFT" },
                { label = L.statsDuration, w = 0.12, align = "RIGHT" },
                { label = L.statsGold, w = 0.18, align = "RIGHT" },
                { label = L.statsPerHour, w = 0.18, align = "RIGHT" },
            }, list)
        end
    elseif view == "drops" then
        for _, dr in ipairs(filteredDrops) do
            local qty = (dr.count and dr.count > 1) and ColorText("a8998a", " x" .. tostring(dr.count)) or ""
            list[#list + 1] = {
                itemID = dr.id,
                sort = { [1] = dr.t or 0, [5] = dr.value or 0 },
                cells = {
                    ColorText("a8998a", date("%m-%d %H:%M", dr.t or 0)),
                    ItemText(dr.id, dr.name, dr.quality) .. qty,
                    dr.zone or "?",
                    ColorText("a8998a", dr.char or ""),
                    ns.Money(dr.value or 0),
                },
            }
        end
        ConfigureTable(tableTop, {
            { label = L.statsWhen, w = 0.16, align = "LEFT" },
            { label = L.statsItem, w = 0.34, align = "LEFT" },
            { label = L.statsZone, w = 0.18, align = "LEFT" },
            { label = L.statsCharacter, w = 0.15, align = "LEFT" },
            { label = L.statsValue, w = 0.17, align = "RIGHT" },
        }, list)
    elseif view == "tod" then
        Cmp.RenderTimeOfDay(list, tableTop, cutoffTs)
    else
        local fmt = ns.Metrics and ns.Metrics.FormatCompact
            or function(v) return tostring(math.floor((v or 0) + 0.5)) end
        local selectedEntry = nil
        local visible = {}
        for _, h in ipairs(db.history or {}) do
            if h and (h.started or h.archived or 0) >= cutoffTs then visible[#visible + 1] = h end
        end
        local sum = Cmp.SessionSummary(visible)
        SetKpi(
            3,
            L.sessionsKpi,
            tostring(sum.count),
            sum.avgGph and (L.sessionsAvg:format(StripCodes(ns.Money(sum.avgGph)))) or ""
        )
        if sum.best then
            SetKpi(
                4,
                L.sessionsBest,
                ns.Money(sum.bestGph),
                (
                    (sum.best.name and sum.best.name ~= "") and sum.best.name
                    or date("%Y-%m-%d", sum.best.started or sum.best.archived or 0)
                )
                    .. "\n"
                    .. L.sessionsBestHelp
            )
        else
            SetKpi(4, L.sessionsBest, ColorText("8f8272", "--"), L.sessionsBestHelp)
        end
        for i = #(db.history or {}), 1, -1 do
            local h = db.history[i]
            local ts = h and (h.started or h.archived or 0) or 0
            if h and ts >= cutoffTs then
                local tot = 0
                for _, v in pairs(h.gold or {}) do
                    tot = tot + v
                end
                local gph = (h.elapsed and h.elapsed >= 60) and ns.Money(tot / h.elapsed * 3600)
                    or ColorText("8f8272", "--")
                if sum.best == h then gph = Cmp.STAR .. gph end
                local zNames = {}
                for zn in pairs(h.zones or {}) do
                    zNames[#zNames + 1] = zn
                end
                table.sort(zNames)
                local zoneStr = #zNames > 0 and table.concat(zNames, ", ") or ""
                local namePart
                if h.name and h.name ~= "" then
                    namePart = ColorText("ffd100", h.name)
                    if zoneStr ~= "" then namePart = namePart .. ColorText("a8998a", " · " .. zoneStr) end
                else
                    namePart = zoneStr ~= "" and zoneStr or ColorText("8f8272", "-")
                end
                if h.category and h.category ~= "" then
                    namePart = ColorText("66b8ff", "[" .. SessionCatLabel(h.category) .. "] ") .. namePart
                end
                local mParts = {}
                if (h.xp or 0) > 0 then
                    mParts[#mParts + 1] = ColorText("b87aff", fmt(h.xp) .. " " .. L.metricXpShort)
                end
                if (h.honor or 0) > 0 then
                    mParts[#mParts + 1] = ColorText("f05454", fmt(h.honor) .. " " .. L.metricHonorShort)
                end
                if (h.rep or 0) > 0 then
                    mParts[#mParts + 1] = ColorText("42d4ba", fmt(h.rep) .. " " .. L.metricRepShort)
                end
                local metricsStr = #mParts > 0 and table.concat(mParts, " ") or ColorText("8f8272", "-")
                local isSel = (selectedHistoryId ~= nil and h.id == selectedHistoryId)
                if isSel then selectedEntry = h end
                list[#list + 1] = {
                    selected = isSel,
                    onClick = function()
                        -- Ctrl-click a second session while one is selected: compare the two.
                        local other = selectedHistoryId
                            and selectedHistoryId ~= h.id
                            and Cmp.FindSession(selectedHistoryId)
                        if other and IsControlKeyDown and IsControlKeyDown() then
                            Cmp.ShowSessionCompare(other, h)
                            return
                        end
                        selectedHistoryId = (selectedHistoryId == h.id) and nil or h.id
                        Stats.Refresh()
                    end,
                    onTooltip = function()
                        GameTooltip:SetText(
                            (h.name and h.name ~= "") and h.name or date("%Y-%m-%d %H:%M", ts),
                            1,
                            0.82,
                            0
                        )
                        if h.category and h.category ~= "" then
                            GameTooltip:AddDoubleLine(
                                L.statsCategory,
                                SessionCatLabel(h.category),
                                0.75,
                                0.75,
                                0.75,
                                0.45,
                                0.78,
                                1
                            )
                        end
                        GameTooltip:AddDoubleLine(L.statsDuration, Duration(h.elapsed), 0.75, 0.75, 0.75, 1, 1, 1)
                        GameTooltip:AddDoubleLine(L.grossLoot, ns.Money(tot), 0.75, 0.75, 0.75, 1, 1, 1)
                        if (h.expenses or 0) > 0 then
                            GameTooltip:AddDoubleLine(
                                L.sessionExpenses,
                                ColorText("f05454", "-" .. ns.Money(h.expenses)),
                                0.75,
                                0.75,
                                0.75,
                                1,
                                1,
                                1
                            )
                            GameTooltip:AddDoubleLine(
                                L.netProfit,
                                SignedMoney(tot - h.expenses),
                                0.75,
                                0.75,
                                0.75,
                                1,
                                1,
                                1
                            )
                        end
                        for _, e in ipairs(Cmp.ExpenseLines(h.expenseByKind)) do
                            GameTooltip:AddDoubleLine(
                                "   " .. e[1],
                                ColorText("f05454", "-" .. ns.Money(e[2])),
                                0.6,
                                0.6,
                                0.6,
                                1,
                                1,
                                1
                            )
                        end
                        if (tonumber(h.income) or 0) > 0 and ns.SessionCash then
                            GameTooltip:AddDoubleLine(
                                L.metricCash,
                                SignedMoney((ns.SessionCash(h))),
                                0.75,
                                0.75,
                                0.75,
                                1,
                                1,
                                1
                            )
                            for _, e in ipairs(ns.CashIncomeLines(h.incomeByKind)) do
                                GameTooltip:AddDoubleLine(
                                    "   " .. e[1],
                                    ColorText("4ce64c", "+" .. ns.Money(e[2])),
                                    0.6,
                                    0.6,
                                    0.6,
                                    1,
                                    1,
                                    1
                                )
                            end
                        end
                        if h.category and h.category ~= "" then
                            local avg, n = Cmp.CategoryAverage(db.history, h.category)
                            if avg and n >= 2 then
                                GameTooltip:AddDoubleLine(
                                    L.sessionsCatAvg:format(SessionCatLabel(h.category), n),
                                    ns.Money(avg) .. "/h",
                                    0.45,
                                    0.78,
                                    1,
                                    1,
                                    1,
                                    1
                                )
                            end
                        end
                        if (h.xp or 0) > 0 then
                            GameTooltip:AddDoubleLine(L.metricXp, fmt(h.xp), 0.78, 0.56, 1, 1, 1, 1)
                        end
                        if (h.honor or 0) > 0 then
                            GameTooltip:AddDoubleLine(L.metricHonor, fmt(h.honor), 0.96, 0.45, 0.45, 1, 1, 1)
                        end
                        if (h.rep or 0) > 0 then
                            GameTooltip:AddDoubleLine(L.metricRep, fmt(h.rep), 0.28, 0.88, 0.78, 1, 1, 1)
                        end
                        GameTooltip:AddLine(" ")
                        GameTooltip:AddLine(L.sessionHint, 0.6, 0.6, 0.6, true)
                        GameTooltip:AddLine(L.sessionCompareHint, 0.6, 0.6, 0.6, true)
                    end,
                    sort = { [1] = ts, [3] = h.elapsed or 0 },
                    raw = {
                        [4] = (h.elapsed and h.elapsed >= 60) and math.floor(tot / h.elapsed * 3600 + 0.5) or false,
                    },
                    cells = {
                        ColorText("a8998a", date("%m-%d %H:%M", ts)),
                        namePart,
                        Duration(h.elapsed),
                        gph,
                        metricsStr,
                    },
                }
            end
        end
        if not selectedEntry and selectedHistoryId then selectedHistoryId = nil end
        UpdateSessionBar(selectedEntry, true, true)
        ConfigureTable(tableTop, {
            { label = L.statsWhen, w = 0.14, align = "LEFT" },
            { label = L.statsName, w = 0.34, align = "LEFT" },
            { label = L.statsDuration, w = 0.10, align = "RIGHT" },
            { label = L.statsPerHour, w = 0.17, align = "RIGHT" },
            { label = L.statsMetrics, w = 0.25, align = "RIGHT" },
        }, list, L.emptyHistory)
        if not selectedEntry and #list > 0 and #list <= currentVisibleCount then footLeft:SetText(L.sessionHint) end
    end
end

local function RenderAH()
    local L = ns.L
    chartBox:Hide()
    lastChartData = nil
    lastSeriesChart = nil
    settingsBox:Hide()
    UpdateSessionBar(nil)
    SetPeriodBar("daily")
    LayoutKpis(4)
    local view = subView.ah or "sales"
    SetSubButtons({
        { key = "sales", label = L.subAhSales },
        { key = "top", label = L.subAhTop },
        { key = "profit", label = L.subAhProfit },
    }, view, function(k) subView.ah = k end)

    local p = AggregatePeriod(activePeriod)
    local _, cutoffTs = PeriodCutoffs(activePeriod)
    local pendingMail, listedCopper, listedCount = 0, 0, 0
    for _, ap in pairs(db.ahPending or {}) do
        pendingMail = pendingMail + (ap.pendingMailCopper or 0)
        listedCopper = listedCopper + (ap.listedCopper or 0)
        listedCount = listedCount + (ap.listedCount or 0)
    end

    SetKpi(
        1,
        L.ahSales,
        ColorText("4ce64c", ns.Money(p.ah.net)),
        L.salesCount:format(p.ah.sales) .. " · " .. L.gross .. ": " .. ShortMoney(p.ah.gross)
    )
    SetKpi(2, L.ahCut, ColorText("f05454", ns.Money(p.ah.cut)), "")
    SetKpi(3, L.ahBuys, ns.Money(p.ah.buyTotal), L.buysCount:format(p.ah.buys))
    SetKpi(
        4,
        L.ahPending,
        ns.Money(pendingMail),
        L.ahListed:format(listedCount) .. " (" .. ShortMoney(listedCopper) .. ")"
    )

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
                    sort = { [1] = e.t or 0, [4] = e.cut or 0, [5] = SaleNet(e) },
                    raw = { [4] = (e.cut and e.cut > 0) and -e.cut or false },
                    cells = {
                        ColorText("a8998a", date("%m-%d %H:%M", e.t or 0)),
                        ItemText(e.itemID, e.item or L.cfAh, q) .. ColorText("a8998a", qty),
                        ColorText("a8998a", e.counterparty or "-"),
                        ColorText("f05454", e.cut and e.cut > 0 and ("-" .. ns.Money(e.cut)) or "-"),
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
    elseif view == "profit" then
        local rows, spent = Cmp.AhProfitRows(activePeriod, cutoffTs)
        SetKpi(3, L.statsCosts, ns.Money(spent), L.buysCount:format(p.ah.buys) .. " · " .. L.ahCostsSub)
        for _, r in ipairs(rows) do
            list[#list + 1] = r
        end
        ConfigureTable(tableTop, {
            { label = L.statsSource, w = 0.34, align = "LEFT" },
            { label = L.statsCount, w = 0.10, align = "RIGHT" },
            { label = L.statsRevenue, w = 0.20, align = "RIGHT" },
            { label = L.statsCosts, w = 0.18, align = "RIGHT" },
            { label = L.statsProfit, w = 0.18, align = "RIGHT" },
        }, list, L.emptyAhProfit)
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
        for _, agg in pairs(byItem) do
            top[#top + 1] = agg
        end
        table.sort(top, function(a, b) return a.net > b.net end)
        for _, it in ipairs(top) do
            local avg = it.count > 0 and math.floor(it.net / it.count + 0.5) or 0
            local q = ItemQualityByID(it.itemID)
            list[#list + 1] = {
                itemID = it.itemID,
                sort = { [3] = avg, [4] = it.cut or 0, [5] = it.net or 0 },
                cells = {
                    ItemText(it.itemID, it.name, q),
                    tostring(it.count),
                    ns.Money(avg),
                    ColorText("f05454", ns.Money(it.cut)),
                    ColorText("4ce64c", ns.Money(it.net)),
                },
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
    lastSeriesChart = nil
    settingsBox:Hide()
    UpdateSessionBar(nil)
    SetPeriodBar("daily")
    local recon = Cmp.Reconcile(activePeriod)
    LayoutKpis(recon and 4 or 3)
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
    if recon then
        local un = recon.unexplained or 0
        local tol = math.max(100, math.floor(math.abs(recon.walletDelta or 0) * 0.02))
        local ok = math.abs(un) <= tol
        SetKpi(
            4,
            L.cfUnexplained,
            (ok and "|TInterface\\COMMON\\Indicator-Green:10:10|t " or "|TInterface\\COMMON\\Indicator-Yellow:10:10|t ")
                .. SignedMoney(un),
            L.cfReconcileHelp:format(
                SignedMoney(recon.walletDelta or 0),
                SignedMoney((recon.income or 0) - (recon.expense or 0))
            )
        )
    else
        SetKpi(4, nil)
    end

    local inLabels = {
        ah = L.cfAh,
        dungeon = L.cfDungeon,
        loot = L.cfLoot,
        quest = L.cfQuest,
        vendor = L.cfVendor,
        trade = L.cfTrade,
        mail = L.cfMail,
        other = L.cfOther,
    }
    local outLabels = {
        repair = L.cfRepair,
        ahBuy = L.cfAhBuy,
        ahDeposit = L.cfAhDeposit,
        vendor = L.cfVendorBuy,
        taxi = L.cfTaxi,
        trainer = L.cfTrainer,
        mail = L.cfMailOut,
        trade = L.cfTradeOut,
        other = L.cfOtherOut,
    }

    local list = {}
    local tableTop = CONTENT_TOP - KPI_H - 10
    if view == "cats" then
        for k, v in pairs(p.incomeByKind) do
            if v > 0 then
                local share = p.income > 0 and (v / p.income) or 0
                list[#list + 1] = {
                    sortV = v,
                    raw = { [3] = v },
                    barShare = share,
                    barColor = { 0.25, 0.75, 0.30 },
                    cells = {
                        inLabels[k] or k,
                        ColorText("4ce64c", L.income),
                        ColorText("4ce64c", "+" .. ns.Money(v)),
                        ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))),
                    },
                }
            end
        end
        for k, v in pairs(p.expenseByKind) do
            if v > 0 then
                local share = p.expense > 0 and (v / p.expense) or 0
                list[#list + 1] = {
                    sortV = -v,
                    raw = { [3] = -v },
                    barShare = share,
                    barColor = { 0.85, 0.28, 0.28 },
                    cells = {
                        outLabels[k] or k,
                        ColorText("f05454", L.expense),
                        ColorText("f05454", "-" .. ns.Money(v)),
                        ColorText("a8998a", ("%d%%"):format(math.floor(share * 100 + 0.5))),
                    },
                }
            end
        end
        table.sort(list, function(a, b) -- income first, then expenses, each with the largest amount on top
            if (a.sortV > 0) ~= (b.sortV > 0) then return a.sortV > 0 end
            return math.abs(a.sortV) > math.abs(b.sortV)
        end)
        ConfigureTable(tableTop, {
            { label = L.statsSource, w = 0.42, align = "LEFT" },
            { label = L.statsCategory, w = 0.18, align = "LEFT" },
            { label = L.statsAmount, w = 0.26, align = "RIGHT" },
            { label = L.statsShare, w = 0.14, align = "RIGHT" },
        }, list, L.emptyCashflow)
    elseif view == "ledger" then
        for i = #(db.ledger or {}), 1, -1 do
            local e = db.ledger[i]
            if e and (e.t or 0) >= cutoffTs then
                local labels = (e.dir == "in") and inLabels or outLabels
                local lbl = labels[e.kind] or e.kind or "?"
                local det = e.item and ((e.count and e.count > 1) and (e.item .. " x" .. e.count) or e.item)
                    or e.counterparty
                    or e.note
                    or "-"
                local amt = e.dir == "in" and SignedMoney(e.amount or 0) or SignedMoney(-(e.amount or 0))
                list[#list + 1] = {
                    itemID = e.itemID,
                    sort = { [1] = e.t or 0, [5] = (e.dir == "in" and 1 or -1) * (e.amount or 0) },
                    cells = {
                        ColorText("a8998a", date("%m-%d %H:%M", e.t or 0)),
                        lbl,
                        ColorText("a8998a", det),
                        ColorText("a8998a", e.char or ""),
                        amt,
                    },
                }
            end
        end
        ConfigureTable(tableTop, {
            { label = L.statsWhen, w = 0.16, align = "LEFT" },
            { label = L.statsCategory, w = 0.22, align = "LEFT" },
            { label = L.statsDetails, w = 0.28, align = "LEFT" },
            { label = L.statsCharacter, w = 0.16, align = "LEFT" },
            { label = L.statsAmount, w = 0.18, align = "RIGHT" },
        }, list, L.emptyLedger)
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
            for _, lb in pairs(d.loot or {}) do
                lootV = lootV + (lb.v or 0)
            end
            for _, v in pairs((d.cashflow and d.cashflow.income) or {}) do
                inc = inc + v
            end
            for _, v in pairs((d.cashflow and d.cashflow.expense) or {}) do
                exp = exp + v
            end
            local ahNet = (d.ah and d.ah.net) or 0
            list[#list + 1] = {
                sort = { [4] = inc, [5] = inc - exp },
                raw = { [4] = false }, -- the cell reads "income / expense"
                cells = {
                    item.key,
                    ns.Money(lootV),
                    ahNet > 0 and ns.Money(ahNet) or ColorText("8f8272", "-"),
                    ColorText("4ce64c", ShortMoney(inc)) .. " / " .. ColorText("f05454", ShortMoney(exp)),
                    SignedMoney(inc - exp),
                },
            }
        end
        ConfigureTable(tableTop, {
            { label = L.statsDay, w = 0.18, align = "LEFT" },
            { label = L.lootLabel or L.loot, w = 0.20, align = "RIGHT" },
            { label = L.ahSales, w = 0.18, align = "RIGHT" },
            { label = L.income .. " / " .. L.expense, w = 0.24, align = "RIGHT" },
            { label = L.net, w = 0.20, align = "RIGHT" },
        }, list, L.emptyDays)
    end
end

local function RenderSettings()
    chartBox:Hide()
    lastChartData = nil
    lastSeriesChart = nil
    tablePanel:Hide()
    if footExport then footExport:Hide() end
    UpdateSessionBar(nil)
    currentTableTop = nil
    SetPeriodBar(nil)
    SetSubButtons(nil)
    for i = 1, 4 do
        SetKpi(i, nil)
    end
    footLeft:SetText("")
    settingsBox:Show()
    settingsBox.layout()
    settingsBox.refresh()
end

local RENDERERS = {
    overview = RenderOverview,
    rates = RenderRates,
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

    -- Scrollable interior above the 40px status footer so 740x500 minimum window never clips controls
    local scroll = CreateFrame("ScrollFrame", nil, box)
    scroll:SetPoint("TOPLEFT", 2, -2)
    scroll:SetPoint("BOTTOMRIGHT", -12, 42)
    scroll:EnableMouseWheel(true)
    local sc = CreateFrame("Frame", nil, scroll)
    sc:SetSize(700, 460)
    if scroll.SetScrollChild then scroll:SetScrollChild(sc) end

    -- Thin scrollbar (same look as the table's): shows that more settings sit below the fold and drags like one.
    local bar = { pos = 0, scroll = scroll, child = sc }
    bar.track = CreateFrame("Frame", nil, box)
    bar.track:SetWidth(8)
    bar.track:SetPoint("TOPRIGHT", box, "TOPRIGHT", -2, -2)
    bar.track:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -2, 42)
    bar.track:EnableMouse(true)
    solid(bar.track, "BACKGROUND", THEME.track, -2):SetAllPoints()
    bar.thumb = solid(bar.track, "ARTWORK", THEME.thumb, 1)
    function bar.max()
        local view = scroll.GetHeight and scroll:GetHeight() or 0
        return math.max(0, (sc:GetHeight() or 0) - (type(view) == "number" and view or 0))
    end
    function bar.sync()
        local maxScroll = bar.max()
        local view = scroll.GetHeight and scroll:GetHeight()
        if maxScroll <= 0 or type(view) ~= "number" or view <= 0 then
            bar.track:Hide()
            return
        end
        bar.pos = math.max(0, math.min(maxScroll, bar.pos))
        local trackH = math.max(20, view - 2)
        local thumbH = math.max(22, math.floor(trackH * view / (view + maxScroll)))
        local off = math.floor(bar.pos / maxScroll * math.max(0, trackH - thumbH))
        bar.trackH, bar.thumbH = trackH, thumbH
        bar.thumb:SetHeight(thumbH)
        bar.thumb:ClearAllPoints()
        bar.thumb:SetPoint("TOPLEFT", bar.track, "TOPLEFT", 1, -1 - off)
        bar.thumb:SetPoint("TOPRIGHT", bar.track, "TOPRIGHT", -1, -1 - off)
        bar.track:Show()
    end
    function bar.scrollTo(value)
        bar.pos = math.max(0, math.min(bar.max(), value))
        if scroll.SetVerticalScroll then scroll:SetVerticalScroll(bar.pos) end
        bar.sync()
    end
    function bar.fromCursor()
        local top = bar.track.GetTop and bar.track:GetTop()
        local scale = (bar.track.GetEffectiveScale and bar.track:GetEffectiveScale()) or 1
        local cy = GetCursorPosition and select(2, GetCursorPosition())
        local trackH, thumbH, maxScroll = bar.trackH or 0, bar.thumbH or 22, bar.max()
        if not (top and cy) or trackH <= thumbH or maxScroll <= 0 then return end
        local ratio = math.max(0, math.min(1, ((top - cy / scale) - thumbH / 2) / (trackH - thumbH)))
        bar.scrollTo(ratio * maxScroll)
    end
    bar.track:SetScript("OnEnter", function() colorTex(bar.thumb, THEME.thumbHover) end)
    bar.track:SetScript("OnLeave", function()
        if not bar.dragging then colorTex(bar.thumb, THEME.thumb) end
    end)
    bar.track:SetScript("OnMouseDown", function(_, button)
        if button ~= "LeftButton" then return end
        bar.dragging = true
        colorTex(bar.thumb, THEME.thumbHover)
        bar.fromCursor()
        bar.track:SetScript("OnUpdate", bar.fromCursor)
    end)
    local function release()
        bar.dragging = false
        bar.track:SetScript("OnUpdate", nil)
        colorTex(bar.thumb, THEME.thumb)
    end
    bar.track:SetScript("OnMouseUp", release)
    bar.track:SetScript("OnHide", release)
    bar.track:Hide()
    scroll:SetScript("OnMouseWheel", function(_, delta) bar.scrollTo(bar.pos - delta * 28) end)
    scroll:SetScript("OnSizeChanged", function() bar.scrollTo(bar.pos) end)
    box.scrollBar = bar

    local updaters = {}
    local checkItems = {}
    local cyclerItems = {}
    local sectionHeaders = {}
    local y = -10

    local function AddSection(titleKey, colRight, startY)
        local hdr = sc:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        if colRight then
            hdr:SetPoint("TOPRIGHT", -14, startY)
            hdr:SetWidth(330)
        else
            hdr:SetPoint("TOPLEFT", 14, startY)
        end
        hdr:SetJustifyH("LEFT")
        hdr:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
        hdr:SetText(ns.L[titleKey] or titleKey)
        sectionHeaders[#sectionHeaders + 1] = { fs = hdr, key = titleKey, right = colRight }
        return startY - 18
    end

    local function AttachTip(widget, tipKey, extraKey)
        if not tipKey and not extraKey then return end
        widget:HookScript("OnEnter", function(self)
            local txt = tipKey and ns.L[tipKey]
            local extra = extraKey and ns.L[extraKey]
            if (txt or extra) and GameTooltip then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText(txt or extra, 0.9, 0.9, 0.9, 1, true)
                if txt and extra then GameTooltip:AddLine(extra, 0.60, 0.60, 0.60) end
                GameTooltip:Show()
            end
        end)
        widget:HookScript("OnLeave", function(self)
            if GameTooltip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
        end)
    end

    -- Every setting explains itself behind a "?" (tip key = "tip" .. the label key without its "set" prefix).
    local function SettingTipKey(labelKey)
        local key = "tip" .. labelKey:sub(4)
        return ns.L[key] and key or nil
    end

    local function AddHelp(labelKey, tipKey)
        if not tipKey or not ns.L[tipKey] then return nil end
        return UI.HelpIcon(sc, function() return ns.L[labelKey] end, function() return ns.L[tipKey] end)
    end

    local function AddCheck(labelKey, getFn, setFn, tipKey)
        local cb = CreateFrame("CheckButton", nil, sc)
        cb:SetSize(15, 15)
        cb:SetPoint("TOPLEFT", 14, y)
        cb.box = frameBox(cb, THEME.card, THEME.border)
        local check = cb:CreateTexture(nil, "OVERLAY")
        check:SetTexture(CHECK_TEX)
        check:SetSize(17, 17)
        check:SetPoint("CENTER", cb, "CENTER", 0, 0)
        check:SetVertexColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
        if cb.SetCheckedTexture then cb:SetCheckedTexture(check) end
        cb.checkTex = check

        local text = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        text:SetPoint("LEFT", cb, "RIGHT", 8, 0)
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
        tipKey = tipKey or SettingTipKey(labelKey)
        AttachTip(cb, tipKey)
        local help = AddHelp(labelKey, tipKey)
        if help then help:SetPoint("TOPLEFT", sc, "TOPLEFT", 300, y - 1) end
        updaters[#updaters + 1] = sync
        checkItems[#checkItems + 1] = { cb = cb, text = text, labelKey = labelKey, help = help, y = y }
        y = y - 22
    end

    y = AddSection("secHud", false, y)
    AddCheck("setShown", function() return not db.hidden end, function(v) db.hidden = not v or nil end)
    AddCheck("setTrackerShown", function() return ns.LootTrackerUI and ns.LootTrackerUI.IsShown() end, function(v)
        if ns.LootTrackerUI then
            if v then
                ns.LootTrackerUI.Show()
            else
                ns.LootTrackerUI.Hide()
            end
        end
    end)
    AddCheck(
        "setHudLock",
        function() return ns.Setting("hudLocked") end,
        function(v) db.settings.hudLocked = v end,
        "tipHudLock"
    )
    AddCheck(
        "setHudAutoHide",
        function() return ns.Setting("hudAutoHideBar") end,
        function(v) db.settings.hudAutoHideBar = v end,
        "tipHudAutoHide"
    )
    AddCheck(
        "setHudCompact",
        function() return ns.Setting("hudCompact") end,
        function(v) db.settings.hudCompact = v end
    )
    AddCheck(
        "setHudDarkTheme",
        function() return ns.Setting("hudDarkTheme") end,
        function(v) db.settings.hudDarkTheme = v end
    )
    AddCheck(
        "setMinimapButton",
        function() return ns.Setting("minimapButton") end,
        function(v) db.settings.minimapButton = v end
    )
    AddCheck("setHudGold", function() return ns.Setting("showHudGold") end, function(v) db.settings.showHudGold = v end)
    AddCheck("setHudXp", function() return ns.Setting("showHudXp") end, function(v) db.settings.showHudXp = v end)
    AddCheck(
        "setHudHonor",
        function() return ns.Setting("showHudHonor") end,
        function(v) db.settings.showHudHonor = v end
    )
    AddCheck("setHudRep", function() return ns.Setting("showHudRep") end, function(v) db.settings.showHudRep = v end)
    AddCheck("setHudCash", function() return ns.Setting("showHudCash") end, function(v) db.settings.showHudCash = v end)

    y = AddSection("secTracking", false, y - 4)
    AddCheck(
        "setSessionPerChar",
        function() return ns.Setting("sessionPerChar") end,
        function(v) db.settings.sessionPerChar = v end
    )
    AddCheck(
        "setResume",
        function() return ns.Setting("resumeAfterReload") end,
        function(v) db.settings.resumeAfterReload = v end
    )
    AddCheck("setAutoStart", function() return ns.Setting("autoStart") end, function(v) db.settings.autoStart = v end)
    AddCheck(
        "setTrackAlways",
        function() return ns.Setting("trackAlways") end,
        function(v) db.settings.trackAlways = v end
    )
    AddCheck(
        "setAfkAutoPause",
        function() return ns.Setting("afkAutoPause") end,
        function(v) db.settings.afkAutoPause = v end,
        "tipAfkAutoPause"
    )
    AddCheck(
        "setDropAlertSound",
        function() return ns.Setting("dropAlertSound") end,
        function(v) db.settings.dropAlertSound = v end,
        "tipDropAlert"
    )
    AddCheck(
        "setDropAlertToast",
        function() return ns.Setting("dropAlertToast") end,
        function(v) db.settings.dropAlertToast = v end,
        "tipDropAlert"
    )
    AddCheck(
        "setAnnounceReset",
        function() return ns.Setting("announceReset") end,
        function(v) db.settings.announceReset = v end
    )
    AddCheck(
        "setLockoutWarn",
        function() return ns.Setting("lockoutWarn") end,
        function(v) db.settings.lockoutWarn = v end
    )
    AddCheck(
        "setRunSummary",
        function() return ns.Setting("runSummary") end,
        function(v) db.settings.runSummary = v end
    )
    AddCheck(
        "setPriceAgeWarn",
        function() return ns.Setting("priceAgeWarn") end,
        function(v) db.settings.priceAgeWarn = v end
    )
    AddCheck(
        "setAutoSellJunk",
        function() return ns.Setting("autoSellJunk") end,
        function(v) db.settings.autoSellJunk = v end
    )
    AddCheck("setDebugLog", function() return ns.Setting("debugLog") end, function(v) db.settings.debugLog = v end)
    local debugFlushBtn = flatButton(sc, "ghost")
    debugFlushBtn:SetPoint("TOPLEFT", 14, y)
    debugFlushBtn:SetSize(190, 22)
    debugFlushBtn.label:SetText(ns.L.debugFlushBtn)
    debugFlushBtn:SetScript("OnClick", function()
        if not ns.DebugEnabled() then
            ns.Print(ns.L.debugLogNeedsOn)
            return
        end
        UI.Confirm(ns.L.debugFlushConfirm, function() ns.DebugFlush() end)
    end)
    AttachTip(debugFlushBtn, "tipDebugFlush")
    updaters[#updaters + 1] = function()
        local on = ns.DebugEnabled()
        if debugFlushBtn.SetAlpha then debugFlushBtn:SetAlpha(on and 1 or 0.45) end
    end
    y = y - 28

    local resetGlobalBtn = flatButton(sc, "ghost")
    resetGlobalBtn:SetPoint("TOPLEFT", 14, y - 4)
    resetGlobalBtn:SetSize(124, 22)
    resetGlobalBtn.label:SetText(ns.L.resetGlobal)
    resetGlobalBtn:SetScript("OnClick", function()
        if StaticPopup_Show then
            StaticPopup_Show("GOLDPERHOUR_RESET_GLOBAL")
        elseif ns.Metrics then
            ns.Metrics.ResetGlobal()
        end
    end)

    local testAlertBtn = flatButton(sc, "ghost")
    testAlertBtn:SetPoint("LEFT", resetGlobalBtn, "RIGHT", 6, 0)
    testAlertBtn:SetSize(118, 22)
    testAlertBtn.label:SetText(ns.L.dropToastTest)
    testAlertBtn:SetScript("OnClick", function()
        if ns.TestDropAlert then ns.TestDropAlert() end
    end)

    local clearOvBtn = flatButton(sc, "ghost")
    clearOvBtn:SetPoint("LEFT", testAlertBtn, "RIGHT", 6, 0)
    clearOvBtn:SetSize(112, 22)
    clearOvBtn.label:SetText(ns.L.clearOverridesBtn)
    clearOvBtn:SetScript("OnClick", function()
        local count = ns.ListItemOverrides and #ns.ListItemOverrides() or 0
        UI.Confirm(ns.L.clearOverridesConfirm:format(count), function()
            if db then db.itemOverrides = {} end
            ns.Print(ns.L.overridesCleared)
            Stats.RefreshIfShown(true)
            if ns.OverrideBrowser then ns.OverrideBrowser.Refresh() end
        end)
    end)
    AttachTip(clearOvBtn, "tipClearOverrides")

    -- Forget a character that no longer exists. Left-click forgets the shown one, right-click picks the next.
    local forgetBtn = flatButton(sc, "ghost")
    forgetBtn:SetPoint("TOPLEFT", 14, y - 32)
    forgetBtn:SetSize(190, 22)
    forgetBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    local forgetKey
    local function ForgetCandidates()
        local list = {}
        local me = ns.CharKey and ns.CharKey()
        for key in pairs((db and db.wealth and db.wealth.chars) or {}) do
            if key ~= me then list[#list + 1] = key end
        end
        table.sort(list)
        return list
    end
    local function SyncForget()
        local list = ForgetCandidates()
        local found = false
        for _, k in ipairs(list) do
            if k == forgetKey then
                found = true
                break
            end
        end
        if not found then forgetKey = list[1] end
        forgetBtn.label:SetText(forgetKey and ns.L.forgetCharBtn:format(forgetKey) or ns.L.forgetCharNone)
        if forgetBtn.SetEnabled then forgetBtn:SetEnabled(forgetKey ~= nil) end
        if forgetBtn.SetAlpha then forgetBtn:SetAlpha(forgetKey and 1 or 0.45) end
    end
    forgetBtn:SetScript("OnClick", function(_, mouseBtn)
        if not forgetKey then return end
        if mouseBtn == "RightButton" then
            local list = ForgetCandidates()
            for i, k in ipairs(list) do
                if k == forgetKey then
                    forgetKey = list[(i % #list) + 1]
                    break
                end
            end
            SyncForget()
            return
        end
        local key = forgetKey
        UI.Confirm(ns.L.forgetCharConfirm:format(key), function()
            if ns.Wealth and ns.Wealth.ForgetCharacter and ns.Wealth.ForgetCharacter(key) then
                ns.Print(ns.L.forgetCharDone:format(key))
            end
            SyncForget()
            Stats.RefreshIfShown(true)
        end)
    end)
    AttachTip(forgetBtn, "forgetCharTip")
    updaters[#updaters + 1] = SyncForget

    -- Opens the price override browser (the label carries the number of overrides).
    local manageOvBtn = flatButton(sc, "ghost")
    manageOvBtn:SetPoint("TOPLEFT", 14, y - 60)
    manageOvBtn:SetSize(190, 22)
    manageOvBtn:SetScript("OnClick", function()
        if ns.OverrideBrowser then ns.OverrideBrowser.Show() end
    end)
    AttachTip(manageOvBtn, "tipManageOverrides")
    y = y - 60

    local ry = -10
    local function AddCycler(labelKey, valuesList, getFn, setFn, fmtFn, tipKey, asMenu, ordered)
        local row = CreateFrame("Frame", nil, sc)
        row:SetPoint("TOPRIGHT", -14, ry)
        row:SetSize(330, 22)
        local btn = flatButton(row, "ghost")
        btn:SetPoint("RIGHT", 0, 0)
        btn:SetSize(156, 20)
        btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")

        local lbl = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        lbl:SetPoint("LEFT", 0, 0)
        lbl:SetPoint("RIGHT", btn, "LEFT", -8, 0)
        lbl:SetJustifyH("LEFT")
        lbl:SetWordWrap(false)
        lbl:SetText(ns.L[labelKey] or labelKey)
        lbl:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])

        local function sync() btn.label:SetText(fmtFn(getFn())) end
        btn:SetScript("OnClick", function(_, mouseBtn)
            local cur = getFn()
            if asMenu then
                -- Long value lists (price source, language) open a dropdown instead of cycling blindly.
                local entries = {}
                for _, v in ipairs(valuesList) do
                    entries[#entries + 1] = {
                        text = (tostring(fmtFn(v)):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")),
                        checked = (v == cur),
                        onClick = function()
                            setFn(v)
                            sync()
                            if ns.ApplyLiveSettings then ns.ApplyLiveSettings() end
                        end,
                    }
                end
                UI.PopupMenu.Open(btn, entries, { width = btn:GetWidth() or 156, alignRight = true })
                return
            end
            local idx, exact = 1, false
            for i, v in ipairs(valuesList) do
                if v == cur then
                    idx, exact = i, true
                    break
                end
            end
            local nextIdx
            if ordered and not exact and type(cur) == "number" then
                -- A saved value between the choices (the desktop app writes any number) steps to its neighbours.
                local below = 0
                for i, v in ipairs(valuesList) do
                    if v < cur then below = i end
                end
                if mouseBtn == "RightButton" then
                    nextIdx = below > 0 and below or #valuesList
                else
                    nextIdx = below < #valuesList and below + 1 or 1
                end
            elseif mouseBtn == "RightButton" then
                nextIdx = ((idx - 2) % #valuesList) + 1
            else
                nextIdx = (idx % #valuesList) + 1
            end
            setFn(valuesList[nextIdx])
            sync()
            if ns.ApplyLiveSettings then ns.ApplyLiveSettings() end
        end)
        tipKey = tipKey or SettingTipKey(labelKey)
        AttachTip(btn, tipKey, (not asMenu) and "cyclerBackHint" or nil)
        local help = AddHelp(labelKey, tipKey)
        if help then
            help:SetParent(row)
            help:SetPoint("RIGHT", btn, "LEFT", -6, 0)
            lbl:ClearAllPoints()
            lbl:SetPoint("LEFT", 0, 0)
            lbl:SetPoint("RIGHT", help, "LEFT", -2, 0)
        end
        updaters[#updaters + 1] = sync
        cyclerItems[#cyclerItems + 1] = { row = row, lbl = lbl, btn = btn, labelKey = labelKey, menu = asMenu }
        ry = ry - 26
    end

    ry = AddSection("secPricing", true, ry)
    AddCycler(
        "setPriceSource",
        ns.PRICE_SOURCE_ORDER or { "auto", "auctionator", "vendor" },
        function() return ns.Setting("priceSource") end,
        function(v) db.settings.priceSource = v end,
        function(v)
            if v == "auto" then return ns.L.setPriceAuto end
            if v == "vendor" then return ns.L.setPriceVendor end
            return (ns.PRICE_SOURCE_LABELS and ns.PRICE_SOURCE_LABELS[v]) or v
        end,
        "tipPriceSource",
        true
    )

    -- Pricing checkboxes on right column beneath price source
    AddCycler(
        "setAhCut",
        { true, false },
        function() return ns.Setting("deductAhCut") end,
        function(v) db.settings.deductAhCut = v end,
        function(v) return v and ns.L.ahCutLabel or ns.L.optOff end,
        "tipAhCut"
    )

    AddCycler(
        "setVendorFloor",
        { true, false },
        function() return ns.Setting("vendorFloor") end,
        function(v) db.settings.vendorFloor = v end,
        function(v) return v and ns.L.optOn or ns.L.optOff end,
        "tipVendorFloor"
    )

    AddCycler(
        "setAhMinValue",
        { 0, 5000, 10000, 50000, 100000 },
        function() return ns.Setting("ahMinValue") end,
        function(v) db.settings.ahMinValue = v end,
        function(v) return v == 0 and ns.L.optOff or ShortMoney(v) end
    )

    AddCycler(
        "setDropQuality",
        { 2, 3, 4, 5 },
        function() return ns.Setting("minDropQuality") end,
        function(v) db.settings.minDropQuality = v end,
        function(v) return ColorText(QUALITY_COLORS[v], ns.L["q" .. tostring(v)] or tostring(v)) end,
        "tipDropAlert"
    )

    AddCycler(
        "setDropValue",
        { 0, 10000, 50000, 100000, 500000 },
        function() return ns.Setting("minDropValue") end,
        function(v) db.settings.minDropValue = v end,
        function(v) return v == 0 and ns.L.optOff or ShortMoney(v) end,
        "tipDropAlert"
    )

    AddCycler("setBagWarn", ns.Bags.WARN_CHOICES, function() return ns.Setting("bagWarnSlots") or 0 end, function(v)
        db.settings.bagWarnSlots = v
        if ns.Bags and ns.Bags.ResetWarn then ns.Bags.ResetWarn() end
    end, function(v) return v == 0 and ns.L.optOff or ns.L.optBagSlots:format(v) end, "tipBagWarn", nil, true)

    ry = AddSection("secSystem", true, ry - 4)
    AddCycler("setLanguage", ns.LANGUAGES, function() return ns.Setting("language") end, function(v)
        db.settings.language = v
        if ns.ApplyLanguage then ns.ApplyLanguage() end
    end, function(v) return ns.L["lang" .. v:sub(1, 1):upper() .. v:sub(2)] or ns.L.langAuto end, nil, true)

    AddCycler(
        "setHudMetric",
        { "gold", "xp", "honor", "rep", "cash" },
        function() return ns.Setting("hudMetric") end,
        function(v) db.settings.hudMetric = v end,
        function(v)
            local map = {
                gold = ns.L.metricGold,
                xp = ns.L.metricXpShort,
                honor = ns.L.metricHonor,
                rep = ns.L.metricRep,
                cash = ns.L.metricCash,
            }
            return map[v] or v
        end
    )

    AddCycler(
        "setGoalGph",
        (ns.GOAL_CHOICES and ns.GOAL_CHOICES.gph) or { 0 },
        function() return ns.Setting("goalGoldPerHour") or 0 end,
        function(v) db.settings.goalGoldPerHour = v end,
        function(v) return v == 0 and ns.L.optOff or (("%dg/h"):format(v)) end,
        "tipGoalGph",
        nil,
        true
    )

    AddCycler(
        "setGoalDaily",
        (ns.GOAL_CHOICES and ns.GOAL_CHOICES.daily) or { 0 },
        function() return ns.Setting("goalDailyGold") or 0 end,
        function(v) db.settings.goalDailyGold = v end,
        function(v) return v == 0 and ns.L.optOff or ("%dg"):format(v) end,
        "tipGoalDaily",
        nil,
        true
    )

    AddCycler(
        "setScale",
        { 0.8, 0.9, 1, 1.1, 1.25, 1.5 },
        function() return ns.Setting("scale") end,
        function(v) db.settings.scale = v end,
        function(v) return ("%d%%"):format(math.floor(v * 100 + 0.5)) end
    )

    AddCycler(
        "setHudAlpha",
        { 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1 },
        function() return ns.Setting("hudAlpha") end,
        function(v) db.settings.hudAlpha = v end,
        function(v) return ("%d%%"):format(math.floor(v * 100 + 0.5)) end,
        "tipHudAlpha",
        nil,
        true
    )

    AddCycler(
        "setStatsScale",
        { 0.8, 0.9, 1, 1.1, 1.2, 1.3, 1.4 },
        function() return Stats.GetScale() end,
        function(v) db.settings.statsScale = v end,
        function(v) return ("%d%%"):format(math.floor(v * 100 + 0.5)) end,
        "tipStatsScale",
        nil,
        true
    )

    AddCycler(
        "setTooltipItems",
        { 4, 6, 10, 15, 20 },
        function() return ns.Setting("tooltipItems") end,
        function(v) db.settings.tooltipItems = v end,
        function(v) return tostring(v) end
    )

    AddCycler(
        "setWealthInterval",
        { 60, 300, 900, 1800 },
        function() return ns.Setting("wealthInterval") end,
        function(v) db.settings.wealthInterval = v end,
        function(v) return ns.L.optMinutes:format(math.floor(v / 60)) end
    )

    AddCycler(
        "setIdleMinutes",
        { 0, 3, 5, 10, 15 },
        function() return ns.Setting("idlePauseMinutes") end,
        function(v) db.settings.idlePauseMinutes = v end,
        function(v) return v == 0 and ns.L.optOff or ns.L.optMinutes:format(v) end,
        "tipAfkAutoPause"
    )

    local statusPrices = box:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    statusPrices:SetPoint("BOTTOMLEFT", 16, 22)
    statusPrices:SetPoint("BOTTOMRIGHT", -16, 22)
    statusPrices:SetJustifyH("LEFT")
    statusPrices:SetWordWrap(false)

    local statusSync = box:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    statusSync:SetPoint("BOTTOMLEFT", 16, 7)
    statusSync:SetPoint("BOTTOMRIGHT", -16, 7)
    statusSync:SetJustifyH("LEFT")
    statusSync:SetWordWrap(false)

    updaters[#updaters + 1] = function()
        local detected = ns.DetectedPriceSources and ns.DetectedPriceSources() or {}
        if #detected > 0 then
            local names = {}
            for _, s in ipairs(detected) do
                names[#names + 1] = s.name
            end
            local text = ColorText("8ec07c", ns.L.priceSourcesActive:format(table.concat(names, ", ")))
            local status = ns.PriceAge.Get()
            if status then
                local color = ns.PriceAge.IsOld(status) and "f05454" or "8ec07c"
                text = text .. ColorText(color, "  ·  " .. ns.PriceAge.Text(status))
            end
            statusPrices:SetText(text)
        else
            statusPrices:SetText(ColorText("f05454", ns.L.priceSourcesNone))
        end
        local lr = db and db.lastRequest
        local ovCount = ns.ListItemOverrides and #ns.ListItemOverrides() or 0
        local syncTxt
        if type(lr) == "table" and lr.id then
            local names = {
                start = ns.L.syncActStart,
                stop = ns.L.syncActStop,
                reset = ns.L.syncActReset,
                resetglobal = ns.L.syncActResetGlobal,
                editsession = ns.L.syncActEdit,
                deletesession = ns.L.syncActDelete,
            }
            local desc = lr.error and ns.L.syncStatusError:format(tostring(lr.error))
                or names[lr.action]
                or tostring(lr.action or ns.L.syncActSettings)
            local at = tonumber(lr.done)
            syncTxt = ns.L.syncStatusLast:format(desc, at and date("%Y-%m-%d %H:%M", at) or "?")
        else
            syncTxt = ns.L.syncStatusNone
        end
        statusSync:SetText(ColorText("a8998a", syncTxt .. "  ·  " .. ns.L.overridesCount:format(ovCount)))
        manageOvBtn.label:SetText(ns.L.ovManageBtn:format(ovCount))
        if clearOvBtn.SetEnabled then clearOvBtn:SetEnabled(ovCount > 0) end
        if clearOvBtn.SetAlpha then clearOvBtn:SetAlpha(ovCount > 0 and 1 or 0.45) end
    end

    box.layout = function()
        local innerW = math.max(400, (curW - 2 * PAD) - 32)
        sc:SetSize(innerW + 14, math.max(460, math.max(math.abs(y), math.abs(ry)) + 44))
        bar.scrollTo(bar.pos)
        local gap = 20
        local leftW = math.floor((innerW - gap) * 0.50)
        local rightW = math.max(240, innerW - gap - leftW)
        local btnW = math.min(156, math.max(120, math.floor(rightW * 0.48)))
        for _, item in ipairs(checkItems) do
            item.text:SetWidth(math.max(100, leftW - 46))
            if item.help then
                item.help:ClearAllPoints()
                item.help:SetPoint("TOPLEFT", sc, "TOPLEFT", 14 + leftW - 20, item.y - 1)
            end
            if item.cb.SetHitRectInsets then item.cb:SetHitRectInsets(0, -math.max(80, leftW - 20), -3, -3) end
        end
        for _, item in ipairs(cyclerItems) do
            item.row:SetWidth(rightW)
            item.btn:SetWidth(btnW)
        end
        for _, sh in ipairs(sectionHeaders) do
            if sh.right then sh.fs:SetWidth(rightW) end
        end
    end

    box.cyclerItems = cyclerItems
    box.debugFlushBtn = debugFlushBtn
    box.manageOvBtn = manageOvBtn

    box.applyLanguage = function()
        for _, item in ipairs(checkItems) do
            item.text:SetText(ns.L[item.labelKey] or item.labelKey)
        end
        for _, item in ipairs(cyclerItems) do
            item.lbl:SetText(ns.L[item.labelKey] or item.labelKey)
        end
        for _, sh in ipairs(sectionHeaders) do
            sh.fs:SetText(ns.L[sh.key] or sh.key)
        end
        resetGlobalBtn.label:SetText(ns.L.resetGlobal)
        testAlertBtn.label:SetText(ns.L.dropToastTest)
        clearOvBtn.label:SetText(ns.L.clearOverridesBtn)
        manageOvBtn.label:SetText(ns.L.ovManageBtn:format(ns.ListItemOverrides and #ns.ListItemOverrides() or 0))
        debugFlushBtn.label:SetText(ns.L.debugFlushBtn)
    end

    box.refresh = function()
        for _, fn in ipairs(updaters) do
            fn()
        end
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
    if activeTab == "wealth" or activeTab == "rates" then LayoutWealthChart() end
    RenderTableView()
end

local function BuildGrip()
    local grip = CreateFrame("Button", nil, frame)
    grip:SetSize(16, 16)
    frame.grip = grip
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
        frame:SetSize(curW, curH)
        Stats.Refresh()
    end)
    grip:SetScript("OnClick", function()
        curW, curH = ClampSize(DEFAULT_W, DEFAULT_H)
        frame:SetSize(curW, curH)
        if db then db.statsSize = nil end
        RelayoutOnResize()
    end)
    grip:SetScript("OnEnter", function(self)
        for _, dot in ipairs(dots) do
            colorTex(dot, THEME.gold)
        end
        if type(SetCursor) == "function" then pcall(SetCursor, "UI_RESIZE_CURSOR") end
        if GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
            GameTooltip:SetText(ns.L.resizeTip, 0.85, 0.85, 0.85)
            GameTooltip:Show()
        end
    end)
    grip:SetScript("OnLeave", function()
        for _, dot in ipairs(dots) do
            colorTex(dot, THEME.border)
        end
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

local function BuildSessionBar()
    sessionBar = CreateFrame("Frame", nil, frame)
    sessionBar:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", PAD, 7)
    sessionBar:SetSize(460, 20)
    sessionBar:Hide()
    local btnGraphs = flatButton(sessionBar, "primary")
    local btnResume = flatButton(sessionBar, "ghost")
    local btnRename = flatButton(sessionBar, "ghost")
    local btnCat = flatButton(sessionBar, "ghost")
    local btnExport = flatButton(sessionBar, "ghost")
    local btnReport = flatButton(sessionBar, "ghost")
    local btnDel = flatButton(sessionBar, "ghost")
    btnGraphs:SetScript("OnClick", function()
        local t = sessionBar.target
        if t and t.id then
            ratesHistoryId = t.id
            activeTab = "rates"
            scrollOffset = 0
            Stats.Refresh()
        end
    end)
    btnResume:SetScript("OnClick", function()
        local t = sessionBar.target
        if t and t.id and ns.ResumeArchivedSession then ns.ResumeArchivedSession(t.id) end
    end)
    btnRename:SetScript("OnClick", function()
        local t = sessionBar.target
        if t and StaticPopup_Show then StaticPopup_Show("GOLDPERHOUR_RENAME_SESSION", nil, nil, t) end
    end)
    btnCat:SetScript("OnClick", function()
        local t = sessionBar.target
        if t and ns.EditSession then ns.EditSession(t, nil, NextSessionCategory(t.category), false, true) end
    end)
    btnExport:SetScript("OnClick", function() Stats.ExportCurrentCSV() end)
    btnReport:SetScript("OnClick", function()
        local t = sessionBar.target
        if not t then return end
        local tot = 0
        for _, v in pairs(t.gold or (db and db.gold) or {}) do
            tot = tot + v
        end
        -- The live session has no elapsed field; db.elapsed only holds the time banked at the last pause.
        local elapsed = t.elapsed or (ns.SessionElapsed and ns.SessionElapsed()) or (db and db.elapsed) or 0
        local gph = elapsed >= 60 and (tot / elapsed * 3600) or 0
        local label = (t.name and t.name ~= "") and t.name or ns.L.session
        local line = ns.L.chatReportSummary:format(
            label,
            StripCodes(ns.Money(tot)),
            StripCodes(ns.Money(gph)),
            Duration(elapsed)
        )
        -- The core builds the richer line (with XP, honor and reputation) when it has the function.
        if type(ns.BuildReportLine) == "function" then
            local ok, rich = pcall(ns.BuildReportLine, t)
            if ok and type(rich) == "string" and rich ~= "" then line = rich end
        end
        if type(SendChatMessage) == "function" then
            if IsInRaid and IsInRaid() then
                pcall(SendChatMessage, line, "RAID")
            elseif IsInGroup and IsInGroup() then
                pcall(SendChatMessage, line, "PARTY")
            else
                ns.Print(line)
            end
        else
            ns.Print(line)
        end
    end)
    btnDel:SetScript("OnClick", function()
        local t = sessionBar.target
        if t and t.id then
            if StaticPopup_Show then
                StaticPopup_Show("GOLDPERHOUR_DELETE_SESSION", nil, nil, t)
            elseif ns.DeleteHistorySession then
                ns.DeleteHistorySession(t.id, t.started or t.archived)
            end
        end
    end)
    btnReport:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(ns.L.chatReportBtn, 1, 0.82, 0)
        GameTooltip:AddLine(ns.L.chatReportTip, 0.85, 0.85, 0.85, true)
        GameTooltip:Show()
    end)
    btnReport:HookScript("OnLeave", function(self)
        if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
    end)
    sessionBarBtns = {
        graphs = btnGraphs,
        resume = btnResume,
        rename = btnRename,
        cat = btnCat,
        export = btnExport,
        report = btnReport,
        del = btnDel,
    }

    runsBar = CreateFrame("Frame", nil, frame)
    runsBar:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", PAD, 7)
    runsBar:SetSize(440, 20)
    runsBar:Hide()
    runsBarBtn = flatButton(runsBar, "primary")
    runsBarBtn:SetSize(130, 20)
    runsBarBtn:SetPoint("LEFT", 0, 0)
    runsBarBtn:SetScript("OnClick", function()
        if ns.Ledger and ns.Ledger.ResetInstances then ns.Ledger.ResetInstances() end
    end)
    local runsExportBtn = flatButton(runsBar, "ghost")
    runsExportBtn:SetSize(84, 20)
    runsExportBtn:SetPoint("LEFT", runsBarBtn, "RIGHT", 6, 0)
    runsExportBtn.label:SetText(ns.L.exportBtn)
    runsExportBtn:SetScript("OnClick", function() Stats.ExportCurrentCSV() end)
    runsBar.exportBtn = runsExportBtn
    local aggBtn = flatButton(runsBar, "ghost")
    aggBtn:SetSize(110, 20)
    aggBtn:SetPoint("LEFT", runsExportBtn, "RIGHT", 6, 0)
    aggBtn:SetScript("OnClick", function()
        local toggle = rawget(runsBar, "toggleFn")
        if toggle then
            toggle()
        elseif subView.loot == "tod" then
            Cmp.todMode = (Cmp.todMode == "weekday") and "block" or "weekday"
        else
            Cmp.runsByInstance = not Cmp.runsByInstance
        end
        scrollOffset = 0
        Stats.Refresh()
    end)
    runsBar.aggBtn = aggBtn
end

local function BuildMobBar()
    mobBar = CreateFrame("Frame", nil, frame)
    mobBar:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", PAD, 7)
    mobBar:SetSize(460, 20)
    mobBar:Hide()
    local btnBack = flatButton(mobBar, "ghost")
    local btnFilter = flatButton(mobBar, "ghost")
    local btnOpen = flatButton(mobBar, "primary")
    btnBack:SetScript("OnClick", function()
        selectedMobKey = nil
        scrollOffset = 0
        Stats.Refresh()
    end)
    btnFilter:SetScript("OnClick", function()
        mobFilterKind = (mobFilterKind == "mob") and "all" or "mob"
        scrollOffset = 0
        Stats.Refresh()
    end)
    btnOpen:SetScript("OnClick", function()
        if ns.LootTrackerUI then ns.LootTrackerUI.Show() end
    end)
    mobBarBtns = { back = btnBack, filter = btnFilter, open = btnOpen }
end

local function BuildFrame()
    if frame then return end
    -- Bind UI helpers & constants locally to stay well below WoW's Lua 5.1 limit of 60 upvalues per function.
    local L = ns.L
    local UI = ns.StatsUI
    local PAD, THEME = UI.PAD, UI.THEME
    local colorTex, solid, frameBox, divider, flatButton, BuildChart =
        UI.colorTex, UI.solid, UI.frameBox, UI.divider, UI.flatButton, UI.BuildChart
    -- Bound locally (not module upvalues): BuildFrame is close to the 60-upvalue limit of the game's Lua 5.1.
    local MIN_W, MIN_H, MAX_W, MAX_H = 740, 500, 1280, 920
    local TITLE_H, TABS_H, BAR_H, FOOT_H, ROW_HEIGHT, MAX_ROWS = 36, 30, 30, 34, 22, 36
    local LOGO = "Interface\\Icons\\INV_Misc_Coin_01"
    -- Saved or default: the window never starts larger than the screen.
    local savedSize = db and type(db.statsSize) == "table" and db.statsSize or { curW, curH }
    curW, curH = ClampSize(savedSize[1], savedSize[2])

    frame = CreateFrame("Frame", "GoldPerHourStatsFrame", UIParent)
    if frame.SetScale then frame:SetScale(Stats.GetScale()) end
    frame:SetSize(curW, curH)
    if db and type(db.statsPos) == "table" then
        local k = (tonumber(db.statsPos[5]) or 1) / Stats.GetScale()
        frame:SetPoint(db.statsPos[1], UIParent, db.statsPos[2], (db.statsPos[3] or 0) * k, (db.statsPos[4] or 0) * k)
    else
        frame:SetPoint("CENTER")
    end
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    if frame.SetToplevel then frame:SetToplevel(true) end
    if frame.SetResizable then frame:SetResizable(true) end
    if frame.SetResizeBounds then frame:SetResizeBounds(MIN_W, MIN_H, ClampSize(MAX_W, MAX_H)) end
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
    frame:SetScript("OnHide", function()
        if ns.StatsUI and ns.StatsUI.PopupMenu then ns.StatsUI.PopupMenu.Close() end
        if ns.OverrideBrowser then ns.OverrideBrowser.Hide() end
    end)

    if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, "GoldPerHourStatsFrame") end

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

    Stats.feedbackButton = flatButton(frame, "ghost")
    Stats.feedbackButton:SetSize(96, 22)
    Stats.feedbackButton:SetPoint("RIGHT", close, "LEFT", -6, 0)
    Stats.feedbackButton.label:SetText(L.feedback)
    Stats.feedbackButton:SetScript("OnClick", function() ns.Feedback.Show() end)

    titleSub = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    titleSub:SetPoint("LEFT", titleFS, "RIGHT", 12, 0)
    titleSub:SetPoint("RIGHT", Stats.feedbackButton, "LEFT", -10, 0)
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
        tab:SetScript("OnEnter", function(self)
            self.hovered = true
            PaintTab(self)
        end)
        tab:SetScript("OnLeave", function(self)
            self.hovered = false
            PaintTab(self)
        end)
        tab:SetScript("OnClick", function()
            activeTab = key
            scrollOffset = 0
            Stats.Refresh()
        end)
        tabButtons[key] = tab
    end

    -- Sub-view buttons (left of context bar; single static OnClick bound once)
    subButtons = {}
    for i = 1, MAX_SUBS do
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
            elseif self.periodMode == "rates" then
                ratesHistoryId = nil
                ratesPeriod = self.periodKey
            else
                activePeriod = self.periodKey
            end
            Stats.Refresh()
        end)
        btn:Hide()
        periodButtons[i] = btn
    end
    LayoutContextBar()

    -- Compact stat strip: up to 4 cells, title above value; explanations live behind the "?" glyph.
    kpiCards = {}
    for i = 1, 4 do
        local card = CreateFrame("Frame", nil, frame)
        card.box = frameBox(card, THEME.card, THEME.borderSubtle)
        local topAccent = solid(card, "ARTWORK", THEME.goldSoft, 1)
        topAccent:SetPoint("TOPLEFT", 1, -1)
        topAccent:SetPoint("TOPRIGHT", -1, -1)
        topAccent:SetHeight(1)

        card.title = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        card.title:SetPoint("TOPLEFT", 8, -5)
        card.title:SetPoint("TOPRIGHT", -20, -5)
        card.title:SetJustifyH("LEFT")
        card.title:SetWordWrap(false)
        card.title:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])

        card.value = card:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        card.value:SetPoint("TOPLEFT", 8, -18)
        card.value:SetPoint("TOPRIGHT", -6, -18)
        card.value:SetJustifyH("LEFT")
        card.value:SetWordWrap(false)
        card.value:SetTextColor(THEME.text[1], THEME.text[2], THEME.text[3])

        card.delta = card:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        card.delta:SetPoint("TOPRIGHT", -6, -19)
        card.delta:SetJustifyH("RIGHT")
        card.delta:SetWordWrap(false)

        -- Kept for the text of the explanation; never displayed.
        card.sub = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        card.sub:Hide()

        -- At the minimum window width a long value (account gold with coin icons) is cut short; hovering the cell then
        -- shows it in full.
        card:EnableMouse(true)
        card:SetScript("OnEnter", function(self)
            local fs = self.value
            local need = fs.GetStringWidth and fs:GetStringWidth()
            local have = fs.GetWidth and fs:GetWidth()
            if type(need) ~= "number" or type(have) ~= "number" or need <= have + 1 then return end
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
            GameTooltip:SetText(self.titleText or "", 1, 0.82, 0)
            GameTooltip:AddLine(self.valueText or "", 1, 1, 1)
            GameTooltip:Show()
        end)
        card:SetScript("OnLeave", function(self)
            if GameTooltip.IsOwned and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
        end)

        card.help = UI.HelpIcon(card, function() return card.titleText end, function() return card.subText end)
        card.help:SetPoint("TOPRIGHT", -5, -4)
        card.help:Hide()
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
    for c = 1, MAX_COLS do
        local hb = CreateFrame("Button", nil, headerBar)
        hb:SetHeight(24)
        local fs = hb:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetAllPoints()
        fs:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
        fs:SetWordWrap(false)
        hb.fs = fs
        hb:SetScript("OnClick", function() SortByColumn(c) end)
        headerCols[c] = hb
    end

    -- Filter box at the right end of the stat strip (child of the table panel, so it follows the panel's visibility).
    local searchWrap = CreateFrame("Frame", nil, tablePanel)
    searchWrap:SetSize(SEARCH_W, 22)
    searchWrap:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, CONTENT_TOP - math.floor((KPI_H - 22) / 2))
    frameBox(searchWrap, THEME.bg, THEME.borderSubtle, 0)
    local sb = CreateFrame("EditBox", nil, searchWrap)
    sb:SetPoint("TOPLEFT", 6, -2)
    sb:SetPoint("BOTTOMRIGHT", -6, 2)
    if sb.SetAutoFocus then sb:SetAutoFocus(false) end
    if sb.SetFontObject then sb:SetFontObject("GameFontHighlightSmall") end
    local ph = searchWrap:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ph:SetPoint("LEFT", 6, 0)
    ph:SetText(L.searchPlaceholder)
    sb:SetScript("OnTextChanged", function(self)
        local txt = self:GetText() or ""
        ph:SetShown(txt == "")
        if suppressSearchEvent then return end
        if txt ~= tableFilterText then
            tableFilterText = txt
            scrollOffset = 0
            ApplyTableFilterAndSort()
            RenderTableView()
        end
    end)
    sb:SetScript("OnEscapePressed", function(self)
        self:SetText("")
        self:ClearFocus()
    end)
    tableSearchBox = sb
    tableSearchWrap = searchWrap
    Stats.tableSearchBox = sb
    Stats.searchPlaceholder = ph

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

    scrollTrack:SetScript("OnEnter", function() colorTex(scrollThumb, THEME.thumbHover) end)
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
        if not (scrollTrack.IsMouseOver and scrollTrack:IsMouseOver()) then colorTex(scrollThumb, THEME.thumb) end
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
        for c = 1, MAX_COLS do
            local fs = rf:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            fs:SetWordWrap(false)
            fs:SetTextColor(THEME.text[1], THEME.text[2], THEME.text[3])
            rf.cols[c] = fs
        end
        rf:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        rf:SetScript("OnClick", function(self, btn)
            if not self.entry then return end
            if btn == "RightButton" then
                if self.entry.itemID and IsAltKeyDown and IsAltKeyDown() then
                    UI.CycleItemOverride(self.entry.itemID, ItemNameByID(self.entry.itemID))
                    Stats.Refresh()
                end
                return
            end
            if self.entry.itemID and IsShiftKeyDown and IsShiftKeyDown() and ns.InsertItemLink(self.entry.itemID) then
                return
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
                local ov = ns.GetItemOverride and ns.GetItemOverride(self.entry.itemID)
                if ov then
                    local ovTxt = ov.mode == "ignore" and ns.L.overrideIgnored
                        or ov.mode == "vendor" and ns.L.overrideVendor
                        or (ov.mode == "fixed" and ns.L.overrideFixed:format(ns.Money(ov.price or 0)))
                        or ""
                    if ovTxt ~= "" then
                        GameTooltip:AddLine(" ")
                        GameTooltip:AddDoubleLine(ns.L.prices, ovTxt, 0.75, 0.75, 0.75, 1, 0.75, 0.3)
                    end
                end
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine(ns.L.shiftLinkHint, 0.60, 0.60, 0.60)
                GameTooltip:AddLine(ns.L.overrideHint, 0.60, 0.60, 0.60)
                GameTooltip:Show()
            end
        end)
        rf:SetScript("OnLeave", function(self)
            if GameTooltip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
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

    -- One export button for every table tab (the session and runs bars bring their own).
    footExport = flatButton(frame, "ghost")
    footExport:SetSize(84, 20)
    footExport:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -150, 7)
    footExport.label:SetText(L.exportBtn)
    footExport:SetScript("OnClick", function() Stats.ExportCurrentCSV() end)
    footExport:Hide()

    footRight = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    footRight:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -26, 11)
    footRight:SetJustifyH("RIGHT")
    footRight:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])

    -- Contextual session & mob tracker action bars (docked in footer)
    BuildSessionBar()
    BuildMobBar()

    BuildGrip()

    ns.statsUi = {
        frame = frame,
        tabs = tabButtons,
        subButtons = subButtons,
        kpis = kpiCards,
        rows = rowFrames,
        headers = headerCols,
        chart = chartBox,
        settings = settingsBox,
        sessionBar = sessionBar,
        sessionBtns = sessionBarBtns,
        mobBar = mobBar,
        mobBtns = mobBarBtns,
        runsBar = runsBar,
    }
end

local blizzSettingsRegistered = false
local function RegisterBlizzardSettings()
    if blizzSettingsRegistered then return end
    blizzSettingsRegistered = true
    local panel = CreateFrame("Frame")
    panel.name = "GoldPerHour"
    local hdr = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    hdr:SetPoint("TOPLEFT", 16, -16)
    hdr:SetText("GoldPerHour")
    local desc = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    desc:SetPoint("TOPLEFT", hdr, "BOTTOMLEFT", 0, -8)
    desc:SetText(ns.L.blizzOptionsDesc)
    local openBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    openBtn:SetSize(200, 24)
    openBtn:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -14)
    openBtn:SetText(ns.L.blizzOptionsBtn)
    openBtn:SetScript("OnClick", function() Stats.Show("settings") end)
    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local ok, cat = pcall(Settings.RegisterCanvasLayoutCategory, panel, "GoldPerHour")
        if ok and cat then pcall(Settings.RegisterAddOnCategory, cat) end
    elseif InterfaceOptions_AddCategory then
        pcall(InterfaceOptions_AddCategory, panel)
    end
end

function Stats.Init(database)
    db = database
    RegisterBlizzardSettings()
end

-- Applies a changed dashboard scale live: the window keeps its place on screen (its anchor offsets are in its own
-- units) and its size is clamped again for the new scale.
function Stats.ApplyScale()
    if not frame or not frame.SetScale then return end
    local old = (frame.GetScale and frame:GetScale()) or 1
    local new = Stats.GetScale()
    if math.abs(old - new) < 0.001 then return end
    local point, _, rel, x, y = frame:GetPoint()
    frame:SetScale(new)
    if point and type(x) == "number" and type(y) == "number" and new > 0 then
        frame:ClearAllPoints()
        frame:SetPoint(point, UIParent, rel or point, x * old / new, y * old / new)
    end
    local w, h = frame:GetWidth(), frame:GetHeight()
    if type(w) == "number" and type(h) == "number" then
        local nw, nh = ClampSize(w, h)
        if nw ~= w or nh ~= h then frame:SetSize(nw, nh) end
    end
    if frame.SetResizeBounds then frame:SetResizeBounds(MIN_W, MIN_H, ClampSize(MAX_W, MAX_H)) end
    SavePlace()
end

function Stats.ApplyLanguage()
    if not frame then return end
    local L = ns.L
    if titleFS then titleFS:SetText(L.statsTitle) end
    if tabButtons then
        for _, key in ipairs(TABS) do
            local tab = tabButtons[key]
            if tab and tab.label then tab.label:SetText(L[TAB_LABEL_KEYS[key]] or key) end
        end
    end
    if settingsBox and settingsBox.applyLanguage then settingsBox.applyLanguage() end
    if Stats.searchPlaceholder then Stats.searchPlaceholder:SetText(L.searchPlaceholder) end
    if runsBar and runsBar.exportBtn then runsBar.exportBtn.label:SetText(L.exportBtn) end
    if footExport then footExport.label:SetText(L.exportBtn) end
    if Stats.feedbackButton then Stats.feedbackButton.label:SetText(L.feedback) end
    Stats.RefreshIfShown(true)
end

function Stats.Refresh()
    if not frame or not db then return end
    activeTab = TAB_ALIAS[activeTab] or activeTab or "overview"
    if not RENDERERS[activeTab] then activeTab = "overview" end
    UpdateTabVisuals()

    local accTotal = ns.Wealth.Total()
    local charMoney = ns.Wealth.CharMoney()
    titleSub:SetText(
        ns.L.wealthChar .. ": " .. ns.Money(charMoney) .. "   |   " .. ns.L.wealthAccount .. ": " .. ns.Money(accTotal)
    )
    footRight:SetText(ns.L.statsFooterFmt:format(tostring(db.version or "")))
    UpdateMobBar(false)
    if runsBar then
        runsBar:Hide()
        runsBar.toggleFn = nil
    end

    RENDERERS[activeTab]()
end

-- Data changes arrive in bursts (a loot window, a kill, a ledger entry): coalesce them into one redraw. Clicks pass
-- `now` so the window answers immediately. A redraw during a resize drag would be thrown away by the next frame.
local throttledRefresh = UI.Throttle(function()
    if frame and frame:IsShown() and not rawget(frame, "sizing") then Stats.Refresh() end
end, function()
    -- The period of the shown tab: "all" aggregates every stored day (and the mob table the whole mob history).
    if activeTab == "settings" then return UI.EventRefreshDelay(nil) end
    local period = (activeTab == "wealth" and wealthPeriod) or (activeTab == "rates" and ratesPeriod) or activePeriod
    return UI.EventRefreshDelay(period)
end)

function Stats.RefreshIfShown(now)
    if not frame or not frame:IsShown() then return end
    throttledRefresh(now)
end

function Stats.Show(tab, sub)
    BuildFrame()
    if tab then
        tab = TAB_ALIAS[tab] or tab
        if RENDERERS[tab] then
            activeTab = tab
            scrollOffset = 0
        end
    end
    if sub then
        if activeTab == "rates" and METRIC_STYLE[sub] then
            subView.rates = sub
            scrollOffset = 0
        elseif activeTab == "loot" then
            subView.loot = sub
            scrollOffset = 0
        elseif
            (activeTab == "ah" and (sub == "sales" or sub == "top" or sub == "profit"))
            or (activeTab == "cashflow" and (sub == "cats" or sub == "ledger" or sub == "daily"))
        then
            subView[activeTab] = sub
            scrollOffset = 0
        end
    end
    frame:Show()
    Stats.Refresh()
end

function Stats.ShowSessionRates(metric)
    -- Cash has no curve of its own: its breakdown lives on the Cashflow tab, shown for today so the figures
    -- are close to the running session instead of a 7-day total.
    if metric == "cash" then
        activePeriod = "today"
        Stats.Show("cashflow", "cats")
        return
    end
    ratesHistoryId = nil
    ratesPeriod = "session"
    Stats.Show("rates", metric)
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

function Stats.IsShown() return frame ~= nil and frame:IsShown() or false end

function Stats.ActiveTab() return activeTab end
function Stats.ActivePeriod() return activePeriod end
Stats.PeriodCutoffs = PeriodCutoffs
Stats.SortKeyOfCell = SortKeyOfCell -- exposed for the tests

function Stats.GetFrame() return frame end
