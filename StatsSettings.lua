-- The settings page of the dashboard, and the entry in the game's own options that opens it.
-- StatsFrame.lua loads first and calls Build when it creates the window.
local _, ns = ...

local StatsSettings = {}
ns.StatsSettings = StatsSettings

local Stats = ns.Stats
local CONTENT_TOP, FOOT_H = Stats.CONTENT_TOP, Stats.FOOT_H

local CHECK_TEX = "Interface\\Buttons\\UI-CheckBox-Check"

local UI = ns.StatsUI
local PAD, THEME, QUALITY_COLORS = UI.PAD, UI.THEME, UI.QUALITY_COLORS
local colorTex, solid, frameBox, flatButton = UI.colorTex, UI.solid, UI.frameBox, UI.flatButton
local ColorText, ShortMoney = UI.ColorText, UI.ShortMoney

local db

---------------------------------------------------------------------------
-- In-Game Settings Panel (flat WoWToolsForever checkboxes & buttons)
---------------------------------------------------------------------------
function StatsSettings.Build(parent)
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

    box.layout = function(curW)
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

function StatsSettings.Init(database)
    db = database
    RegisterBlizzardSettings()
end
