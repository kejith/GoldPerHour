-- The figures behind the dashboard: period limits, totals of the saved days, and the reports that combine them with
-- the Ledger. Nothing here draws; StatsFrame.lua shows the results.
local _, ns = ...

local Data = {}
ns.StatsData = Data

local UI = ns.StatsUI
local ColorText, ShortMoney, ItemText = UI.ColorText, UI.ShortMoney, UI.ItemText

local db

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

function Data.Init(database) db = database end

Data.LocalMidnight = LocalMidnight
Data.PERIOD_DAYS_BACK = PERIOD_DAYS_BACK
Data.PeriodCutoffs = PeriodCutoffs
Data.PreviousCutoffs = PreviousCutoffs
Data.CMP_LABEL = CMP_LABEL
Data.SaleNet = SaleNet
Data.ItemQualityByID = ItemQualityByID
Data.ItemNameByID = ItemNameByID
Data.AggregatePeriod = AggregatePeriod
Data.Cmp = Cmp
