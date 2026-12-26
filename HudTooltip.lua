-- The tooltip of the HUD: the session, one category or one metric. GoldPerHour.lua shows it and fills it again on
-- every refresh while it is open.
local _, ns = ...

local HudTooltip = {}
ns.HudTooltip = HudTooltip

local L = ns.L
local WARMUP, METRIC_META, Money = ns.Hud.WARMUP, ns.Hud.METRIC_META, ns.Money
local GREY, GREEN, RED = ns.Hud.GREY, ns.Hud.GREEN, ns.Hud.RED
local PURPLE, TEAL = ns.Hud.PURPLE, ns.Hud.TEAL
local Clock, IconText, RateFor = ns.Hud.Clock, ns.Hud.IconText, ns.Hud.RateFor

-- GoldPerHour.lua loads after this file.
local function Setting(key) return ns.Setting(key) end
local function Elapsed() return ns.SessionElapsed() end
local function TotalGold() return ns.SessionGoldTotal() end
local function HasSession() return ns.HasActiveSession() end
local function AllKnownCategories(...) return ns.AllKnownCategories(...) end
local function SortedItems(...) return ns.SortedItems(...) end
local function VisibleCategories(...) return ns.VisibleCategories(...) end

local db
function HudTooltip.Init(database) db = database end

-- What the tooltip shows and the widget it belongs to.
local tooltip = { owner = nil, category = nil, metric = nil }
HudTooltip.state = tooltip

-- The client's tooltip is translucent and the HUD tooltip is long, so whatever lies behind it (the quest tracker)
-- shone through the text. An opaque sheet goes behind it while the HUD owns it, and off as soon as it is cleared.
local tooltipSheet
local function ShowOpaqueTooltip()
    if not tooltipSheet then
        if not (GameTooltip.CreateTexture and GameTooltip.HookScript) then return GameTooltip:Show() end
        tooltipSheet = GameTooltip:CreateTexture(nil, "BACKGROUND", nil, -8)
        tooltipSheet:SetColorTexture(0.03, 0.03, 0.05, 1)
        tooltipSheet:SetPoint("TOPLEFT", 3, -3)
        tooltipSheet:SetPoint("BOTTOMRIGHT", -3, 3)
        local function off() tooltipSheet:Hide() end
        GameTooltip:HookScript("OnHide", off)
        pcall(GameTooltip.HookScript, GameTooltip, "OnTooltipCleared", off)
    end
    tooltipSheet:Show()
    GameTooltip:Show()
end

local function AddCategory(category, goldTbl, coinTbl, itemsTbl, limit)
    local g = goldTbl or db.gold
    local c = coinTbl or db.coin
    local meta = ns.CategoryMeta(category)
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine(
        IconText(meta.icon) .. " " .. (L[category] or category),
        Money((g and g[category]) or 0),
        1,
        0.82,
        0,
        1,
        1,
        1
    )

    local items = SortedItems(category, itemsTbl)
    local shown = Setting("tooltipItems")
    -- With many active categories the list is capped so the whole tooltip stays on the screen.
    if limit and limit < shown then shown = limit end
    for i = 1, math.min(#items, shown) do
        local entry = items[i]
        local icon = entry.id and C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(entry.id)
        local tag = entry.source == "vendor" and (" " .. GREY:format(L.vendorTag)) or ""
        local label = entry.link or entry.name or ("#" .. tostring(entry.id or "?"))
        GameTooltip:AddDoubleLine(
            ("%s %s x%d%s"):format(icon and IconText(icon) or "", label, entry.count or 1, tag),
            Money(entry.value),
            1,
            1,
            1,
            1,
            1,
            1
        )
    end
    if #items > shown then GameTooltip:AddLine(L.more:format(#items - shown), 0.6, 0.6, 0.6) end
    if ((c and c[category]) or 0) > 0 then GameTooltip:AddDoubleLine(L.coins, Money(c[category]), 1, 1, 1, 1, 1, 1) end
    if #items == 0 and ((c and c[category]) or 0) == 0 then GameTooltip:AddLine(L.nothing, 0.6, 0.6, 0.6) end
end

local function VendorTotalFor(coinTbl, itemsTbl)
    local vendor = 0
    for _, category in ipairs(AllKnownCategories(nil, coinTbl, itemsTbl)) do
        vendor = vendor + ((coinTbl and coinTbl[category]) or 0)
        for _, entry in pairs((itemsTbl and itemsTbl[category]) or {}) do
            vendor = vendor + (entry.vendorValue or 0)
        end
    end
    return vendor
end

local function FillMetricTooltip(metricKey, snap)
    local metricBars, headlineButton = ns.ui.metricBars, ns.ui.headline
    local M = ns.Metrics
    local fmt = M and M.FormatCompact or tostring
    local eta = M and M.FormatETA or function() return "--" end
    local scopeLbl = snap.scope == "global" and L.global or L.session
    local otherSnap = M and M.Snapshot(snap.scope == "global" and "session" or "global")
    local otherLbl = snap.scope == "global" and L.session or L.global

    GameTooltip:ClearLines()
    if metricKey == "xp" then
        GameTooltip:AddLine(IconText(METRIC_META.xp.icon) .. " " .. L.metricXp, 0.78, 0.56, 1)
        local r = RateFor(snap.xp, snap.elapsed)
        GameTooltip:AddDoubleLine(
            scopeLbl .. " (" .. Clock(snap.elapsed) .. ")",
            fmt(snap.xp) .. (r and (" · " .. PURPLE:format(fmt(r) .. "/h")) or ""),
            1,
            1,
            1,
            1,
            1,
            1
        )
        if snap.xpMax and snap.xpMax > 0 and (snap.level or 0) < (snap.maxLevel or 60) then
            local pct = math.floor(snap.xpCurrent / snap.xpMax * 100 + 0.5)
            GameTooltip:AddDoubleLine(
                L.levelLabel:format(snap.level or 0),
                ("%s / %s (%d%%)"):format(fmt(snap.xpCurrent), fmt(snap.xpMax), pct),
                0.85,
                0.85,
                0.85,
                1,
                1,
                1
            )
            if r and r > 0 then
                local rem = math.max(0, snap.xpMax - snap.xpCurrent)
                GameTooltip:AddDoubleLine(L.timeToLevel, eta(rem / r * 3600), 0.85, 0.85, 0.85, 0.45, 0.95, 0.55)
            end
            if (snap.xpRested or 0) > 0 then
                GameTooltip:AddDoubleLine(L.restedXp, fmt(snap.xpRested), 0.5, 0.75, 1, 1, 1, 1)
            end
        end
        local src = snap.xpSources or {}
        if (src.mob or 0) > 0 or (src.quest or 0) > 0 or (src.explore or 0) > 0 or (src.other or 0) > 0 then
            GameTooltip:AddLine(" ")
            if (src.mob or 0) > 0 then GameTooltip:AddDoubleLine(L.srcMobs, fmt(src.mob), 0.85, 0.85, 0.85, 1, 1, 1) end
            if (src.quest or 0) > 0 then
                GameTooltip:AddDoubleLine(L.srcQuests, fmt(src.quest), 0.85, 0.85, 0.85, 1, 1, 1)
            end
            if (src.explore or 0) > 0 then
                GameTooltip:AddDoubleLine(L.srcExplore, fmt(src.explore), 0.85, 0.85, 0.85, 1, 1, 1)
            end
            if (src.other or 0) > 0 then
                GameTooltip:AddDoubleLine(L.srcOther, fmt(src.other), 0.85, 0.85, 0.85, 1, 1, 1)
            end
        end
        if otherSnap and (otherSnap.xp or 0) > 0 then
            GameTooltip:AddLine(" ")
            local orate = RateFor(otherSnap.xp, otherSnap.elapsed)
            GameTooltip:AddDoubleLine(
                otherLbl,
                fmt(otherSnap.xp) .. (orate and (" (" .. fmt(orate) .. "/h)") or ""),
                0.65,
                0.78,
                0.92,
                0.9,
                0.9,
                0.9
            )
        end
    elseif metricKey == "honor" then
        GameTooltip:AddLine(IconText(METRIC_META.honor.icon) .. " " .. L.metricHonor, 0.96, 0.45, 0.45)
        local r = RateFor(snap.honor, snap.elapsed)
        GameTooltip:AddDoubleLine(
            scopeLbl .. " (" .. Clock(snap.elapsed) .. ")",
            fmt(snap.honor) .. (r and (" · " .. RED:format(fmt(r) .. "/h")) or ""),
            1,
            1,
            1,
            1,
            1,
            1
        )
        if (snap.hk or 0) > 0 then
            GameTooltip:AddDoubleLine(L.honorableKills, tostring(snap.hk), 0.85, 0.85, 0.85, 1, 1, 1)
        end
        if (snap.pvpRank or 0) > 0 or (snap.pvpRankThreshold or 0) > 0 then
            local rkText = L.pvpRankLabel:format(snap.pvpRank or 0)
            local prog = (snap.pvpRankThreshold or 0) > 0
                    and ("%s / %s"):format(fmt(snap.pvpRankPoints or 0), fmt(snap.pvpRankThreshold))
                or fmt(snap.pvpRankPoints or 0)
            GameTooltip:AddDoubleLine(rkText, prog, 0.85, 0.85, 0.85, 1, 0.85, 0.4)
        end
        local src = snap.honorSources or {}
        if (src.hk or 0) > 0 or (src.bonus or 0) > 0 or (src.other or 0) > 0 then
            GameTooltip:AddLine(" ")
            if (src.hk or 0) > 0 then
                GameTooltip:AddDoubleLine(L.honorableKills, fmt(src.hk), 0.85, 0.85, 0.85, 1, 1, 1)
            end
            if (src.bonus or 0) > 0 then
                GameTooltip:AddDoubleLine(L.srcHonorBonus, fmt(src.bonus), 0.85, 0.85, 0.85, 1, 1, 1)
            end
            if (src.other or 0) > 0 then
                GameTooltip:AddDoubleLine(L.srcOther, fmt(src.other), 0.85, 0.85, 0.85, 1, 1, 1)
            end
        end
        if otherSnap and ((otherSnap.honor or 0) > 0 or (otherSnap.hk or 0) > 0) then
            GameTooltip:AddLine(" ")
            local orate = RateFor(otherSnap.honor, otherSnap.elapsed)
            GameTooltip:AddDoubleLine(
                otherLbl,
                fmt(otherSnap.honor) .. (orate and (" (" .. fmt(orate) .. "/h)") or ""),
                0.65,
                0.78,
                0.92,
                0.9,
                0.9,
                0.9
            )
        end
    elseif metricKey == "rep" then
        GameTooltip:AddLine(IconText(METRIC_META.rep.icon) .. " " .. L.metricRep, 0.28, 0.88, 0.78)
        local r = RateFor(snap.rep, snap.elapsed)
        GameTooltip:AddDoubleLine(
            scopeLbl .. " (" .. Clock(snap.elapsed) .. ")",
            fmt(snap.rep) .. (r and (" · " .. TEAL:format(fmt(r) .. "/h")) or ""),
            1,
            1,
            1,
            1,
            1,
            1
        )
        local selected = tooltip.owner ~= headlineButton and tooltip.owner.faction
        local facs = selected and { selected } or M.SortedFactions(snap.repFactions, true)
        if #facs > 0 then
            GameTooltip:AddLine(" ")
            for i = 1, math.min(#facs, 6) do
                local f = facs[i]
                local fr = RateFor(f.gained or 0, snap.elapsed)
                local _, rem = M.FactionProgress(f)
                local right = "+" .. fmt(f.gained or 0)
                if fr and fr > 0 then
                    right = right
                        .. " "
                        .. GREY:format(
                            "(" .. fmt(fr) .. "/h" .. (rem > 0 and (", " .. eta(rem / fr * 3600)) or "") .. ")"
                        )
                end
                local left = (f.name or "?")
                    .. (f.standing and f.standing ~= "" and (" " .. GREY:format("[" .. f.standing .. "]")) or "")
                GameTooltip:AddDoubleLine(left, right, 0.9, 0.95, 0.92, 1, 1, 1)
            end
        end
        if otherSnap and (otherSnap.rep or 0) > 0 then
            GameTooltip:AddLine(" ")
            local orate = RateFor(otherSnap.rep, otherSnap.elapsed)
            GameTooltip:AddDoubleLine(
                otherLbl,
                fmt(otherSnap.rep) .. (orate and (" (" .. fmt(orate) .. "/h)") or ""),
                0.65,
                0.78,
                0.92,
                0.9,
                0.9,
                0.9
            )
        end
    elseif metricKey == "cash" then
        -- Session only: the always-on tracker records loot, not the wallet.
        local net, coin, income, expenses = ns.SessionCash()
        local r = RateFor(net, snap.elapsed)
        GameTooltip:AddLine(IconText(METRIC_META.cash.icon) .. " " .. L.metricCash, 0.45, 0.9, 0.5)
        GameTooltip:AddDoubleLine(
            L.session .. " (" .. Clock(snap.elapsed) .. ")",
            ns.Cash.Signed(net, true) .. (r and (" · " .. ns.Cash.Signed(r) .. "/h") or ""),
            1,
            1,
            1,
            1,
            1,
            1
        )
        GameTooltip:AddLine(" ")
        if coin > 0 then
            GameTooltip:AddDoubleLine(L.cashCoin, GREEN:format("+" .. Money(coin)), 0.85, 0.85, 0.85, 1, 1, 1)
        end
        for _, e in ipairs(ns.Cash.IncomeLines(db.session and db.session.incomeByKind)) do
            GameTooltip:AddDoubleLine(e[1], GREEN:format("+" .. Money(e[2])), 0.85, 0.85, 0.85, 1, 1, 1)
        end
        if income == 0 and coin == 0 then GameTooltip:AddLine(L.cashNone, 0.6, 0.6, 0.6) end
        if expenses > 0 then
            GameTooltip:AddDoubleLine(L.sessionExpenses, RED:format("-" .. Money(expenses)), 0.85, 0.85, 0.85, 1, 1, 1)
        end
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(L.cashHint, 0.6, 0.6, 0.6, true)
    end
    if M and metricKey ~= "cash" then M.AddRateToTooltip(GameTooltip, metricKey, snap.scope, true) end
    GameTooltip:AddLine(" ")
    local hint = tooltip.owner == headlineButton and L.headlineClickHint
        or tooltip.owner == metricBars.rep and L.repClickHint
        or tooltip.owner == metricBars.cash and L.cashClickHint
        or L.metricClickHint
    GameTooltip:AddLine(hint, 0.6, 0.6, 0.6, true)
    ShowOpaqueTooltip()
end

-- 7-day auction sales for the tooltip. The tooltip refreshes twice a second while it is open, so the ledger walk
-- is cached for a minute and dropped as soon as the ledger changes.
local ahSalesCache = { at = -math.huge, size = -1, last = false, net = 0, count = 0 }
local function AhSales7d()
    local ledger = db.ledger or {}
    local now = GetTime()
    if
        ahSalesCache.size == #ledger
        and ahSalesCache.last == ledger[#ledger]
        and now - ahSalesCache.at < 60
        and now >= ahSalesCache.at
    then
        return ahSalesCache.net, ahSalesCache.count
    end
    local cutoff7 = time() - 7 * 86400
    local net, count = 0, 0
    for _, e in ipairs(ledger) do
        if e and e.kind == "ah" and e.dir == "in" and (e.t or 0) >= cutoff7 then
            net = net + (e.amount or 0)
            count = count + 1
        end
    end
    ahSalesCache.at, ahSalesCache.size, ahSalesCache.last = now, #ledger, ledger[#ledger] or false
    ahSalesCache.net, ahSalesCache.count = net, count
    return net, count
end

local function FillTooltip()
    local metricBars = ns.ui.metricBars
    local snap = ns.Metrics and ns.Metrics.Snapshot("session")

    if tooltip.metric and snap then
        FillMetricTooltip(tooltip.metric, snap)
        return
    end

    local viewGold = snap and snap.goldByCat or db.gold
    local viewCoin = snap and snap.coinByCat or db.coin
    local viewItems = snap and snap.itemsByCat or db.items
    local viewZones = snap and snap.zones or (db.session and db.session.zones) or {}
    local viewElapsed = snap and snap.elapsed or Elapsed()
    local viewTotal = snap and snap.goldTotal or TotalGold()

    GameTooltip:ClearLines()
    -- The clock, the state and today's loot are on the HUD itself: the tooltip only adds what it does not show.
    GameTooltip:AddLine("GoldPerHour")
    -- The one-line HUD only has room for the short idle text.
    if Setting("hudCompact") and Setting("trackAlways") and not HasSession() then
        GameTooltip:AddLine(L.idleTracked, 0.6, 0.6, 0.6, true)
    end
    if viewElapsed < WARMUP and (ns.IsSessionRunning() or HasSession()) then
        GameTooltip:AddLine(L.warmup, 0.6, 0.6, 0.6)
    end
    if Setting("trackAlways") and ns.Metrics then
        local gSnap = ns.Metrics.Snapshot("global")
        local gRate = RateFor(gSnap.goldTotal, gSnap.elapsed)
        GameTooltip:AddDoubleLine(
            L.ttGlobal,
            Money(gSnap.goldTotal)
                .. (gRate and (" · " .. Money(gRate) .. "/h") or "")
                .. " "
                .. GREY:format("(" .. Clock(gSnap.elapsed) .. ")"),
            0.45,
            0.78,
            1,
            0.85,
            0.92,
            1
        )
    end

    if ns.Metrics then
        ns.Metrics.AddRateToTooltip(GameTooltip, "gold", "session")
        ns.Metrics.AddGoalsToTooltip(GameTooltip)
        ns.Summary.AddZoneToTooltip(GameTooltip)
        ns.Summary.AddDropToTooltip(GameTooltip, viewItems, viewTotal, viewElapsed)
    end

    if tooltip.category then
        AddCategory(tooltip.category, viewGold, viewCoin, viewItems)
    else
        local visible = VisibleCategories(nil, viewGold, viewCoin, viewItems)
        if #visible == 0 then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine(L.nothing, 0.6, 0.6, 0.6)
        else
            -- About 34 lines for all categories: each costs 4 (gap, header, "more", coins), the rest is items.
            -- Up to 3 categories keep the default 6 items each.
            local limit = math.max(1, math.floor(34 / #visible) - 4)
            for _, category in ipairs(visible) do
                AddCategory(category, viewGold, viewCoin, viewItems, limit)
            end
        end
    end

    -- XP, Honor, Rep quick lines in main tooltip when active.
    if snap and ((snap.xp or 0) > 0 or (snap.honor or 0) > 0 or (snap.hk or 0) > 0 or (snap.rep or 0) > 0) then
        local fmt = ns.Metrics.FormatCompact
        GameTooltip:AddLine(" ")
        if (snap.xp or 0) > 0 then
            local r = RateFor(snap.xp, snap.elapsed)
            GameTooltip:AddDoubleLine(
                L.metricXp,
                fmt(snap.xp) .. (r and (" · " .. PURPLE:format(fmt(r) .. "/h")) or ""),
                0.78,
                0.56,
                1,
                1,
                1,
                1
            )
        end
        if (snap.honor or 0) > 0 or (snap.hk or 0) > 0 then
            local r = RateFor(snap.honor, snap.elapsed)
            GameTooltip:AddDoubleLine(
                L.metricHonor,
                fmt(snap.honor)
                    .. (r and (" · " .. RED:format(fmt(r) .. "/h")) or "")
                    .. ((snap.hk or 0) > 0 and (" " .. GREY:format("(" .. snap.hk .. " " .. L.hkShort .. ")")) or ""),
                0.96,
                0.45,
                0.45,
                1,
                1,
                1
            )
        end
        if (snap.rep or 0) > 0 then
            local r = RateFor(snap.rep, snap.elapsed)
            GameTooltip:AddDoubleLine(
                L.metricRep,
                fmt(snap.rep) .. (r and (" · " .. TEAL:format(fmt(r) .. "/h")) or ""),
                0.28,
                0.88,
                0.78,
                1,
                1,
                1
            )
        end
    end

    local vendorTotal = VendorTotalFor(viewCoin, viewItems)
    if vendorTotal > 0 and viewTotal > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddDoubleLine(L.ttVendorShare, Money(vendorTotal), 0.75, 0.75, 0.75, 0.85, 0.85, 0.85)
    end

    -- Top zones of the displayed scope; a single one would only repeat the session total of the HUD.
    local zList = {}
    for zName, zVal in pairs(viewZones) do
        if zVal > 0 then zList[#zList + 1] = { name = zName, val = zVal } end
    end
    if #zList > 1 then
        table.sort(zList, function(a, b) return a.val > b.val end)
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(L.zones, 1, 0.82, 0)
        for i = 1, math.min(#zList, 3) do
            GameTooltip:AddDoubleLine(zList[i].name, Money(zList[i].val), 0.9, 0.9, 0.9, 1, 1, 1)
        end
    end

    -- Today's loot is in the HUD footer; here only the cash flow behind it.
    local _, todayInc, todayExp, todayNet = ns.Ledger.TodayTotals()
    GameTooltip:AddLine(" ")
    if todayInc > 0 or todayExp > 0 then
        local netStr = todayNet == 0 and Money(0)
            or (todayNet > 0 and GREEN:format("+" .. Money(todayNet)) or RED:format("-" .. Money(-todayNet)))
        GameTooltip:AddDoubleLine(L.ttToday, netStr, 1, 0.82, 0, 1, 1, 1)
        GameTooltip:AddDoubleLine(
            "  " .. L.income .. " / " .. L.expense,
            GREEN:format("+" .. Money(todayInc)) .. " " .. GREY:format("/") .. " " .. RED:format("-" .. Money(todayExp)),
            0.7,
            0.7,
            0.7,
            1,
            1,
            1
        )
    end

    -- AH 7-day summary
    local ahNet7, ahCount7 = AhSales7d()
    if ahCount7 > 0 then
        GameTooltip:AddDoubleLine(
            L.ahSales .. " (" .. L.period7d .. ")",
            GREEN:format(Money(ahNet7)) .. " " .. GREY:format("(" .. ahCount7 .. ")"),
            0.75,
            0.85,
            1,
            1,
            1,
            1
        )
    end

    local bagLabel, bagText, bagLow = ns.Bags.TooltipLine()
    if bagLabel then
        GameTooltip:AddDoubleLine(bagLabel, bagText, 0.75, 0.85, 1, 1, bagLow and 0.35 or 1, bagLow and 0.35 or 1)
    end

    local accTotal = ns.Wealth.Total()
    local charGold = ns.Wealth.CharMoney()
    local delta24 = ns.Wealth.Delta(db.wealth and db.wealth.accountHistory, 86400, accTotal)
    local deltaStr = ""
    if delta24 and delta24 ~= 0 then
        deltaStr = " "
            .. GREY:format("(")
            .. (delta24 > 0 and GREEN:format("+" .. Money(delta24)) or RED:format("-" .. Money(-delta24)))
            .. GREY:format(")")
    end
    GameTooltip:AddDoubleLine(
        L.wealthChar .. " / " .. L.wealthAccount,
        Money(charGold) .. " " .. GREY:format("/") .. " " .. Money(accTotal) .. deltaStr,
        0.75,
        0.85,
        1,
        1,
        1,
        1
    )

    GameTooltip:AddLine(" ")
    -- The price source is on the settings page; here only its age, or that every item counts at vendor price.
    if Setting("priceSource") ~= "vendor" then
        local detected = ns.DetectedPriceSources and ns.DetectedPriceSources() or {}
        if #detected == 0 then GameTooltip:AddDoubleLine(L.prices, L.pricesNone, 0.6, 0.6, 0.6, 1, 0.3, 0.3) end
        ns.PriceAge.AddToTooltip(GameTooltip)
    end
    local sExp = db.session and db.session.expenses or 0
    if HasSession() and sExp > 0 then
        local net = TotalGold() - sExp
        local netStr = net >= 0 and GREEN:format(Money(net)) or RED:format("-" .. Money(-net))
        GameTooltip:AddDoubleLine(
            L.netProfit .. " / " .. L.sessionExpenses,
            netStr .. " " .. GREY:format("(" .. "-" .. Money(sExp) .. ")"),
            0.75,
            0.85,
            1,
            1,
            1,
            1
        )
    end
    -- The wallet view of the session (sales, quest gold, mail...) when it has income beyond loot coin and the HUD
    -- does not show it as a bar.
    local cashNet, _, cashIncome = ns.SessionCash()
    if cashIncome > 0 and not (metricBars.cash and metricBars.cash:IsShown()) then
        local cr = RateFor(cashNet, viewElapsed)
        GameTooltip:AddDoubleLine(
            L.metricCash,
            ns.Cash.Signed(cashNet, true) .. (cr and (" · " .. ns.Cash.Signed(cr) .. "/h") or ""),
            0.45,
            0.9,
            0.5,
            1,
            1,
            1
        )
    end
    if ns.Ledger and ns.Ledger.GetLockoutStatus then
        local lo = ns.Ledger.GetLockoutStatus()
        if lo and (lo.hourly > 0 or lo.daily > 0) then
            local loText = L.lockoutsHourly:format(lo.hourly, lo.hourlyLimit)
                .. " · "
                .. L.lockoutsDaily:format(lo.daily, lo.dailyLimit)
            GameTooltip:AddDoubleLine(
                L.lockoutsLabel,
                loText,
                0.75,
                0.85,
                1,
                lo.hourly >= lo.hourlyLimit and 1 or 0.9,
                lo.hourly >= lo.hourlyLimit and 0.35 or 0.9,
                0.35
            )
        end
    end
    GameTooltip:AddLine(L.headlineClickHint, 0.6, 0.6, 0.6, true)
    GameTooltip:AddLine(Setting("hudLocked") and L.hintLocked or L.hint, 0.6, 0.6, 0.6, true)
    ShowOpaqueTooltip()
end
HudTooltip.Fill = FillTooltip

function HudTooltip.Show(owner, category, metric)
    local frame = ns.hudFrame
    tooltip.owner, tooltip.category, tooltip.metric = owner, category, metric
    GameTooltip:SetOwner(owner, "ANCHOR_NONE")
    -- Compare in screen pixels: the HUD scale and the screen size both move the old fixed 260 threshold.
    local effScale = (frame.GetEffectiveScale and frame:GetEffectiveScale()) or 1
    local screenH = ((UIParent.GetHeight and UIParent:GetHeight()) or 768)
        * ((UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()) or 1)
    if (frame:GetBottom() or 0) * effScale > screenH * 0.34 then
        GameTooltip:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", 0, -2)
    else
        GameTooltip:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", 0, 2)
    end
    FillTooltip()
end
