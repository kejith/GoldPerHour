local ADDON, ns = ...

local CATEGORIES = ns.CATEGORIES

local MONEY_GRACE = 1.5       -- seconds after LOOT_CLOSED in which PLAYER_MONEY still counts as loot
local SAMPLE_EVERY = 300      -- seconds of session time between two points of the gold curve
local MAX_SAMPLES = 288       -- 24 h at 5 min; above that every second point is dropped
local MAX_HISTORY = 200       -- finished sessions kept in history for inspection & the desktop app

ns.SESSION_CATEGORIES = {
    "farming", "gathering", "questing", "grinding",
    "dungeon", "raid", "pvp", "reputation", "leveling", "other",
}

-- Settings the desktop app can change through AppRequest.lua (window visibility and custom spells live in
-- db.hidden, db.herbSpells and db.miningSpells).
local DEFAULTS = {
    scale = 1,                    -- window scale
    tooltipItems = 6,             -- items listed per category in the tooltip
    priceSource = "auto",         -- "auto" (freshest multi-source), specific addon id, or "vendor"
    resumeAfterReload = true,     -- a running session keeps running across /reload
    autoStart = false,            -- the first loot window starts a stopped session
    deductAhCut = true,           -- deduct 5% auction house cut from market prices
    vendorFloor = true,           -- always use vendor price if it beats effective AH price
    ahMinValue = 0,               -- optional copper floor for BoE weapons/armor (0 = disabled)
    wealthInterval = 300,         -- seconds between periodic wealth snapshots
    minDropQuality = 3,           -- minimum quality (3 = Rare) recorded in top drops
    minDropValue = 50000,         -- minimum copper value (5g) recorded in top drops
    dropAlertSound = true,        -- play sound on notable drops
    dropAlertToast = true,        -- show visual toast banner on notable drops
    afkAutoPause = true,          -- auto-pause active session on AFK (and optional idle timeout)
    idlePauseMinutes = 0,         -- optional idle minutes before auto-pause (0 = AFK flag only)
    announceReset = false,        -- announce ResetInstances() to party/raid
    trackAlways = true,           -- always record loot, cashflow, AH, XP, honor, rep & runs in the background
    showHudGold = true,           -- show Gold loot category bars on the compact HUD
    showHudXp = true,             -- show XP/h bar on the compact HUD while leveling or earning XP
    showHudHonor = true,          -- show Honor/h bar on the compact HUD when honor/HKs are earned
    showHudRep = true,            -- show Reputation/h bar on the compact HUD when rep is earned
    hudMetric = "gold",           -- primary headline metric in HUD: "gold", "xp", "honor", "rep"
    hudLocked = false,            -- lock compact HUD position
    hudAutoHideBar = false,       -- auto-hide HUD title bar buttons until hovered
    hudCompact = false,           -- compact 1-line HUD (hide metric & category bars)
    hudDarkTheme = false,         -- use Dark Stone & Bronze border matching Dashboard
    minimapButton = false,        -- show optional draggable minimap button
    language = "auto",            -- "auto" (game client), "en" or "de"; applied live
}

local ADDON_ICON = "Interface\\Icons\\INV_Misc_Coin_01"

local L = ns.L

local db
local running, startedAt = false, 0
local sessionGen = 0
local debug = false
local lastMoney
local loot = { open = false, anyCleared = false, isFromItem = false, category = nil, moneyUntil = 0, slots = {}, moneySlots = {}, windowSources = {} }
local lastToggleRunning = nil
local lastBarKey = nil

local SLOT_ITEM = Enum.LootSlotType and Enum.LootSlotType.Item or 1
local SLOT_MONEY = Enum.LootSlotType and Enum.LootSlotType.Money or 2

local function Print(...)
    print("|cffffd100GoldPerHour:|r", ...)
end
ns.Print = Print

-- Inserts an item's link into the open chat edit box (shift-click). ChatEdit_InsertLink is only a deprecated
-- alias of ChatFrameUtil.InsertLink, so prefer the current name and fall back for older clients.
function ns.InsertItemLink(itemID)
    if not itemID or not (C_Item and C_Item.GetItemInfo) then return false end
    local ok, _, link = pcall(C_Item.GetItemInfo, itemID)
    if not ok or not link then return false end
    local insert = (ChatFrameUtil and ChatFrameUtil.InsertLink) or ChatEdit_InsertLink
    if not insert then return false end
    pcall(insert, link)
    return true
end

local function IsSecret(value)
    return ns.IsSecret(value)
end

local function Elapsed()
    return db.elapsed + (running and (GetTime() - startedAt) or 0)
end
ns.IsSessionRunning = function() return running end
ns.SessionElapsed = Elapsed

local function Setting(key)
    local value = db and db.settings[key]
    if value == nil then return DEFAULTS[key] end
    return value
end
ns.Setting = Setting

local function CollectExtraCategories(tbl, seen, list)
    if type(tbl) ~= "table" then return end
    for k in pairs(tbl) do
        if type(k) == "string" and not seen[k] then
            seen[k] = true
            list[#list + 1] = k
        end
    end
end

local function AllKnownCategories(goldTbl, coinTbl, itemsTbl)
    local list, seen = {}, {}
    for _, category in ipairs(CATEGORIES) do
        seen[category] = true
        list[#list + 1] = category
    end
    if db then
        CollectExtraCategories(goldTbl or db.gold, seen, list)
        CollectExtraCategories(coinTbl or db.coin, seen, list)
        CollectExtraCategories(itemsTbl or db.items, seen, list)
    end
    return list
end

local function TotalGold(known, goldTbl)
    local src = goldTbl or (db and db.gold) or {}
    local sum = 0
    for _, category in ipairs(known or AllKnownCategories(src)) do
        sum = sum + (src[category] or 0)
    end
    return sum
end
ns.SessionGoldTotal = function() return TotalGold() end

-- Metadata of the running session for the app: wall-clock start, optional name/category, zones, chars, metrics & curves.
local function NewSession()
    return {
        name = nil,
        category = nil,
        zones = {},
        chars = {},
        samples = {},
        xp = 0,
        xpSources = {},
        levels = 0,
        honor = 0,
        honorSources = {},
        hk = 0,
        rep = 0,
        repFactions = {},
        expenses = 0,
        expenseByKind = {},
    }
end

local function NextSessionId()
    db.nextSessionId = (db.nextSessionId or 0) + 1
    return db.nextSessionId
end

local function EnsureHistoryIds()
    if not db or type(db.history) ~= "table" then return end
    local maxId = db.nextSessionId or 0
    for _, h in ipairs(db.history) do
        if type(h) == "table" and type(h.id) == "number" and h.id > maxId then
            maxId = h.id
        end
    end
    db.nextSessionId = maxId
    for _, h in ipairs(db.history) do
        if type(h) == "table" and not h.id then
            h.id = NextSessionId()
        end
    end
end

local function SanitizeText(s, maxLen)
    if type(s) ~= "string" then return nil end
    local clean = s:gsub("[%c]", " "):match("^%s*(.-)%s*$")
    if clean == "" then return nil end
    if maxLen and #clean > maxLen then
        clean = clean:sub(1, maxLen):match("^%s*(.-)%s*$")
    end
    return clean ~= "" and clean or nil
end

function ns.FindHistorySession(sessionId, fallbackTs)
    if not db or type(db.history) ~= "table" then return nil, nil end
    if type(sessionId) == "number" and sessionId > 0 then
        for i, h in ipairs(db.history) do
            if type(h) == "table" and h.id == sessionId then return h, i end
        end
    end
    if type(fallbackTs) == "number" and fallbackTs > 0 then
        for i = #db.history, 1, -1 do
            local h = db.history[i]
            if type(h) == "table" and (h.started == fallbackTs or h.archived == fallbackTs) then
                return h, i
            end
        end
    end
    return nil, nil
end

function ns.EditSession(target, name, category, updateName, updateCategory)
    if not db then return false end
    local entry
    if target == "current" or target == 0 then
        entry = db.session
    elseif type(target) == "table" then
        entry = target
    elseif type(target) == "number" then
        entry = ns.FindHistorySession(target)
    end
    if not entry then return false end
    if updateName ~= false then
        entry.name = SanitizeText(name, 80)
    end
    if updateCategory ~= false then
        entry.category = SanitizeText(category, 32)
    end
    if ns.RefreshHUD then ns.RefreshHUD() end
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
    return true
end

function ns.DeleteHistorySession(sessionId, fallbackTs)
    local _, idx = ns.FindHistorySession(sessionId, fallbackTs)
    if not idx then return false end
    table.remove(db.history, idx)
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
    return true
end

local function Sample()
    local s = db.session.samples
    local t = math.floor(Elapsed())
    local cats = {}
    for _, category in ipairs(AllKnownCategories()) do
        local v = math.floor((db.gold[category] or 0) + 0.5)
        if v > 0 then cats[category] = v end
    end
    local point = { t = t, ts = time(), c = cats }
    if (db.session.xp or 0) > 0 then point.xp = math.floor(db.session.xp + 0.5) end
    if (db.session.honor or 0) > 0 then point.h = math.floor(db.session.honor + 0.5) end
    if (db.session.rep or 0) > 0 then point.r = math.floor(db.session.rep + 0.5) end
    local last = s[#s]
    if last and (last.t or last[1]) == t then
        s[#s] = point
    else
        s[#s + 1] = point
    end
    if #s > MAX_SAMPLES then
        local thinned = {}
        for i = 1, #s, 2 do thinned[#thinned + 1] = s[i] end
        if thinned[#thinned] ~= s[#s] then thinned[#thinned + 1] = s[#s] end
        db.session.samples = thinned
    end
end

-- Where and by whom the gold was earned; zone and name are taken when the loot is picked up.
local function Where()
    local zone = GetRealZoneText()
    if not zone or zone == "" or IsSecret(zone) then zone = "?" end
    return zone, (UnitName("player"))
end
ns.Where = Where

local function Attribute(zone, char, copper)
    db.session.zones[zone] = (db.session.zones[zone] or 0) + copper
    if char then db.session.chars[char] = true end
    db.session.lastActive = time()
end

---------------------------------------------------------------------------
-- Formatting
---------------------------------------------------------------------------
local function Money(copper)
    copper = math.floor((copper or 0) + 0.5)
    if copper >= 10000 then
        copper = copper - copper % 100 -- copper is noise once gold is involved
    end
    return GetMoneyString(copper, true)
end
ns.Money = Money

local function PerHour(copper)
    local elapsed = Elapsed()
    if elapsed < 1 then return 0 end
    return copper / elapsed * 3600
end

local function Clock(seconds)
    seconds = math.floor(seconds)
    return ("%d:%02d:%02d"):format(math.floor(seconds / 3600), math.floor(seconds % 3600 / 60), seconds % 60)
end

local function IconText(texture)
    return ("|T%s:14|t"):format(tostring(texture))
end

---------------------------------------------------------------------------
-- Window: a compact meter in the style of Details!. A slim title bar with controls, gold per hour as
-- the big number, session total below it, and dynamic bars for active categories.
---------------------------------------------------------------------------
local WIDTH, PAD = 260, 8
local TITLE_HEIGHT, HEADER_ROW_H, BAR_HEIGHT, BAR_GAP, FOOTER_HEIGHT = 20, 26, 18, 2, 18
local BASE_HEIGHT = TITLE_HEIGHT + HEADER_ROW_H + FOOTER_HEIGHT + PAD + 4 -- header + footer + padding
local WARMUP = 60 -- seconds of session time before the gold per hour is shown; earlier it is mostly noise

local TEXTURE = {
    bar = "Interface\\TargetingFrame\\UI-StatusBar",
    play = "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up",
    pause = "Interface\\TimeManager\\PauseButton",
    reset = "Interface\\TimeManager\\ResetButton",
    stats = "Interface\\Buttons\\UI-GuildButton-PublicNote-Up",
    highlight = "Interface\\Buttons\\UI-Common-MouseHilight",
}
local GREY, GREEN, YELLOW, RED = "|cff9d9d9d%s|r", "|cff4ce64c%s|r", "|cffffd100%s|r", "|cfff05454%s|r"
local PURPLE, TEAL = "|cffb87aff%s|r", "|cff42d4ba%s|r"
local HUD_METRICS = { "gold", "xp", "honor", "rep" }
local METRIC_META = {
    xp = { icon = "Interface\\Icons\\XP_Icon", color = { 0.68, 0.40, 0.96 } },
    honor = { icon = "Interface\\Icons\\INV_BannerPVP_01", color = { 0.88, 0.34, 0.34 } },
    rep = { icon = "Interface\\Icons\\Achievement_Reputation_01", color = { 0.22, 0.78, 0.68 } },
}

local modernBorder = TooltipBackdropTemplateMixin ~= nil
local frame = CreateFrame("Frame", "GoldPerHourFrame", UIParent,
    modernBorder and "TooltipBackdropTemplate" or "BackdropTemplate")
ns.hudFrame = frame
frame:SetSize(WIDTH, BASE_HEIGHT)
frame:SetClampedToScreen(true)
frame:SetMovable(true)
frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")
if not modernBorder and frame.SetBackdrop then
    frame:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
end
if frame.SetBackdropColor then frame:SetBackdropColor(0.03, 0.03, 0.03, 0.88) end

local titleBar = frame:CreateTexture(nil, "ARTWORK", nil, -2)
titleBar:SetPoint("TOPLEFT", 3, -3)
titleBar:SetPoint("TOPRIGHT", -3, -3)
titleBar:SetHeight(TITLE_HEIGHT)
titleBar:SetColorTexture(0, 0, 0, 0.45)

local titleLine = frame:CreateTexture(nil, "ARTWORK", nil, -1)
titleLine:SetPoint("TOPLEFT", titleBar, "BOTTOMLEFT")
titleLine:SetPoint("TOPRIGHT", titleBar, "BOTTOMRIGHT")
titleLine:SetHeight(1)
titleLine:SetColorTexture(1, 0.82, 0, 0.25)

local titleIcon = frame:CreateTexture(nil, "OVERLAY")
titleIcon:SetSize(14, 14)
titleIcon:SetPoint("LEFT", titleBar, "LEFT", 4, 0)
titleIcon:SetTexture(ADDON_ICON)
titleIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

local closeButton = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
closeButton:SetSize(18, 18)
closeButton:SetPoint("RIGHT", titleBar, "RIGHT", -1, 0)
closeButton:SetFrameLevel(frame:GetFrameLevel() + 2)

local function IconButton(texture)
    local button = CreateFrame("Button", nil, frame)
    button:SetSize(18, 18)
    button:SetNormalTexture(texture)
    button:SetDisabledTexture(texture)
    button:SetHighlightTexture(TEXTURE.highlight, "ADD")
    button:SetMotionScriptsWhileDisabled(true)
    local disabled = button.GetDisabledTexture and button:GetDisabledTexture()
    if disabled then
        disabled:SetDesaturated(true)
        disabled:SetAlpha(0.35)
    end
    return button
end

local resetButton = IconButton(TEXTURE.reset)
resetButton:SetPoint("RIGHT", closeButton, "LEFT", -1, 0)
local toggleButton = IconButton(TEXTURE.play)
toggleButton:SetPoint("RIGHT", resetButton, "LEFT", 0, 0)
local statsButton = IconButton(TEXTURE.stats)
statsButton:SetSize(15, 15)
statsButton:SetPoint("RIGHT", toggleButton, "LEFT", -2, 0)

local trackerButton = CreateFrame("Button", nil, frame)
trackerButton:SetSize(16, 16)
trackerButton:SetPoint("RIGHT", statsButton, "LEFT", -3, 0)
trackerButton:SetHighlightTexture(TEXTURE.highlight, "ADD")
local trackerActive = trackerButton:CreateTexture(nil, "BACKGROUND")
trackerActive:SetAllPoints()
trackerActive:SetColorTexture(1, 0.82, 0, 0.25)
trackerActive:Hide()
trackerButton.activeBg = trackerActive
local trackerTex = trackerButton:CreateTexture(nil, "ARTWORK")
trackerTex:SetSize(14, 14)
trackerTex:SetPoint("CENTER")
trackerTex:SetTexture("Interface\\Icons\\INV_Misc_Bag_08")
trackerTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
trackerButton.icon = trackerTex

local eyeButton = CreateFrame("Button", nil, frame)
eyeButton:SetSize(16, 16)
eyeButton:SetPoint("RIGHT", trackerButton, "LEFT", -2, 0)
eyeButton:SetHighlightTexture(TEXTURE.highlight, "ADD")
local eyeActive = eyeButton:CreateTexture(nil, "BACKGROUND")
eyeActive:SetAllPoints()
eyeActive:SetColorTexture(1, 0.82, 0, 0.25)
eyeActive:Hide()
eyeButton.activeBg = eyeActive
local eyeTex = eyeButton:CreateTexture(nil, "ARTWORK")
eyeTex:SetSize(15, 15)
eyeTex:SetPoint("CENTER")
if eyeTex.SetAtlas then
    eyeTex:SetAtlas("socialqueuing-icon-eye")
else
    eyeTex:SetTexture("Interface\\Icons\\INV_Misc_Eye_01")
    eyeTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
end
eyeButton.icon = eyeTex

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
title:SetPoint("LEFT", titleIcon, "RIGHT", 4, 0)
title:SetPoint("RIGHT", eyeButton, "LEFT", -4, 0)
title:SetJustifyH("LEFT")
title:SetWordWrap(false)
title:SetText(L.title)

local perHourText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
perHourText:SetPoint("TOPLEFT", PAD, -(TITLE_HEIGHT + 8))
perHourText:SetJustifyH("LEFT")
local perHourLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
perHourLabel:SetPoint("BOTTOMLEFT", perHourText, "BOTTOMRIGHT", 3, 1)

local clockText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
clockText:SetPoint("TOPRIGHT", -PAD, -(TITLE_HEIGHT + 9))
clockText:SetJustifyH("RIGHT")

local sessionText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
sessionText:SetPoint("LEFT", perHourLabel, "RIGHT", 6, 0)
sessionText:SetPoint("RIGHT", clockText, "LEFT", -6, 0)
sessionText:SetJustifyH("RIGHT")
sessionText:SetWordWrap(false)

local headlineButton = CreateFrame("Button", nil, frame)
headlineButton:SetPoint("TOPLEFT", PAD, -(TITLE_HEIGHT + 4))
headlineButton:SetPoint("BOTTOMRIGHT", perHourLabel, "BOTTOMRIGHT", 4, -4)
headlineButton:SetHeight(18)
headlineButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")
headlineButton:RegisterForDrag("LeftButton")

-- Dynamic status bars created per category; only categories with actual loot are shown.
local bars = {}
local StartMoving, StopMoving, ShowTooltip, HideTooltip

local function GetBar(category)
    local bar = bars[category]
    if bar then return bar end

    local meta = ns.CategoryMeta(category)
    bar = CreateFrame("StatusBar", nil, frame)
    bar:SetHeight(BAR_HEIGHT)
    bar:SetStatusBarTexture(TEXTURE.bar)
    bar:SetStatusBarColor(meta.color[1], meta.color[2], meta.color[3], 0.9)
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(0)
    bar:EnableMouse(true)
    bar:RegisterForDrag("LeftButton")
    bar.category = category

    local background = bar:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints()
    background:SetColorTexture(1, 1, 1, 0.06)

    local icon = bar:CreateTexture(nil, "OVERLAY")
    icon:SetSize(BAR_HEIGHT, BAR_HEIGHT)
    icon:SetPoint("LEFT")
    icon:SetTexture(meta.icon)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    bar.amount = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bar.amount:SetPoint("RIGHT", -4, 0)
    bar.amount:SetJustifyH("RIGHT")

    local name = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    name:SetPoint("LEFT", icon, "RIGHT", 4, 0)
    name:SetPoint("RIGHT", bar.amount, "LEFT", -4, 0)
    name:SetJustifyH("LEFT")
    name:SetWordWrap(false)
    name:SetText(L[category] or category)
    bar.nameText = name

    bar:SetScript("OnDragStart", function() StartMoving() end)
    bar:SetScript("OnDragStop", function() StopMoving() end)
    bar:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" then ns.Stats.Toggle() end
    end)
    bar:SetScript("OnEnter", function(self)
        ShowTooltip(self, self.category)
    end)
    bar:SetScript("OnLeave", function() HideTooltip() end)
    bar:Hide()

    bars[category] = bar
    return bar
end

for _, category in ipairs(CATEGORIES) do
    GetBar(category)
end

-- Compact per-hour metric strips (XP, Honor, Reputation) shown dynamically above gold category bars.
local metricBars = {}
local repExpanded = false
local function GetMetricBar(metricKey)
    local bar = metricBars[metricKey]
    if bar then return bar end
    -- Numeric keys pool faction rows by position, even when the ranking changes.
    local isFaction = type(metricKey) == "number"
    local meta = METRIC_META[isFaction and "rep" or metricKey]
    bar = CreateFrame("StatusBar", nil, frame)
    bar:SetHeight(BAR_HEIGHT)
    bar:SetStatusBarTexture(TEXTURE.bar)
    bar:SetStatusBarColor(meta.color[1], meta.color[2], meta.color[3], 0.85)
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(0)
    bar:EnableMouse(true)
    bar:RegisterForDrag("LeftButton")
    bar.metricKey = isFaction and "rep" or metricKey
    bar.faction = false

    local background = bar:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints()
    background:SetColorTexture(1, 1, 1, 0.06)

    if not isFaction then
        local icon = bar:CreateTexture(nil, "OVERLAY")
        icon:SetSize(BAR_HEIGHT, BAR_HEIGHT)
        icon:SetPoint("LEFT")
        icon:SetTexture(meta.icon)
        icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    end

    bar.amount = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bar.amount:SetPoint("RIGHT", -4, 0)
    bar.amount:SetJustifyH("RIGHT")

    local name = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    name:SetPoint("LEFT", BAR_HEIGHT + (isFaction and 14 or 4), 0)
    name:SetPoint("RIGHT", bar.amount, "LEFT", -4, 0)
    name:SetJustifyH("LEFT")
    name:SetWordWrap(false)
    bar.nameText = name

    local dragged = false
    bar:SetScript("OnMouseDown", function() dragged = false end)
    bar:SetScript("OnDragStart", function()
        dragged = true
        StartMoving()
    end)
    bar:SetScript("OnDragStop", function() StopMoving() end)
    bar:SetScript("OnMouseUp", function(self, button)
        if dragged then return end
        if metricKey == "rep" and button == "LeftButton" then
            repExpanded = not repExpanded
            ns.RefreshHUD()
        elseif (button == "RightButton" or button == "LeftButton") and ns.Stats and ns.Stats.ShowSessionRates then
            ns.Stats.ShowSessionRates(self.metricKey)
        end
    end)
    bar:SetScript("OnEnter", function(self)
        ShowTooltip(self, nil, self.metricKey)
    end)
    bar:SetScript("OnLeave", function() HideTooltip() end)
    bar:Hide()

    metricBars[metricKey] = bar
    return bar
end

for _, mk in ipairs({ "xp", "honor", "rep" }) do
    GetMetricBar(mk)
end

-- Subtle footer strip (Today loot / Account wealth) at the bottom of the window.
local footerLine = frame:CreateTexture(nil, "ARTWORK")
footerLine:SetPoint("BOTTOMLEFT", PAD, FOOTER_HEIGHT + 4)
footerLine:SetPoint("BOTTOMRIGHT", -PAD, FOOTER_HEIGHT + 4)
footerLine:SetHeight(1)
footerLine:SetColorTexture(1, 0.82, 0, 0.18)

local footerRight = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
footerRight:SetPoint("BOTTOMRIGHT", -PAD, 5)
footerRight:SetJustifyH("RIGHT")

local footerLeft = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
footerLeft:SetPoint("BOTTOMLEFT", PAD, 5)
footerLeft:SetPoint("RIGHT", footerRight, "LEFT", -6, 0)
footerLeft:SetJustifyH("LEFT")
footerLeft:SetWordWrap(false)

local tooltip = { owner = nil, category = nil, metric = nil }
local Refresh -- forward declaration for menu item clicks
local UpdateLDB -- forward declaration: Refresh feeds the LibDataBroker object defined further down
local METRIC_TOGGLE_DEFS = {
    { key = "gold", setting = "showHudGold", icon = ADDON_ICON, labelKey = "metricGold", shortKey = "metricGold", color = { 1, 0.82, 0 } },
    { key = "xp", setting = "showHudXp", icon = METRIC_META.xp.icon, labelKey = "metricXp", shortKey = "metricXpShort", color = METRIC_META.xp.color },
    { key = "honor", setting = "showHudHonor", icon = METRIC_META.honor.icon, labelKey = "metricHonor", shortKey = "metricHonorShort", color = METRIC_META.honor.color },
    { key = "rep", setting = "showHudRep", icon = METRIC_META.rep.icon, labelKey = "metricRep", shortKey = "metricRepShort", color = METRIC_META.rep.color },
}

-- Multi-select display popover menu opened by the title bar eye icon (Details!/DPS-meter style).
local function BuildFilterMenu()
    local UI = ns.StatsUI
    local T = UI.THEME
    local MENU_W, MPAD = 220, 8
    local ROW_H = 20

    local menu = CreateFrame("Frame", "GoldPerHourFilterMenu", UIParent)
    menu:SetSize(MENU_W, 200)
    menu:SetFrameStrata("DIALOG")
    menu:SetClampedToScreen(true)
    menu:EnableMouse(true)
    UI.frameBox(menu, T.bg, T.borderHi)
    if UISpecialFrames then
        table.insert(UISpecialFrames, "GoldPerHourFilterMenu")
    end

    -- Header strip
    local hdr = UI.solid(menu, "BACKGROUND", T.bar, -4)
    hdr:SetPoint("TOPLEFT", 1, -1)
    hdr:SetPoint("TOPRIGHT", -1, -1)
    hdr:SetHeight(24)
    local hdrEye = menu:CreateTexture(nil, "OVERLAY")
    hdrEye:SetSize(13, 13)
    hdrEye:SetPoint("LEFT", hdr, "LEFT", MPAD, 0)
    if hdrEye.SetAtlas then
        hdrEye:SetAtlas("socialqueuing-icon-eye")
    else
        hdrEye:SetTexture("Interface\\Icons\\INV_Misc_Eye_01")
        hdrEye:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    end
    local hdrTitle = menu:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hdrTitle:SetPoint("LEFT", hdrEye, "RIGHT", 5, 0)
    hdrTitle:SetTextColor(T.gold[1], T.gold[2], T.gold[3])

    local closeBtn = CreateFrame("Button", nil, menu)
    closeBtn:SetSize(18, 18)
    closeBtn:SetPoint("RIGHT", hdr, "RIGHT", -3, 0)
    local closeBg = UI.solid(closeBtn, "BACKGROUND", { 0, 0, 0, 0 })
    closeBg:SetAllPoints()
    local closeLbl = closeBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    closeLbl:SetPoint("CENTER", 0, 1)
    closeLbl:SetText("x")
    closeBtn:SetScript("OnEnter", function() UI.colorTex(closeBg, T.closeHover) end)
    closeBtn:SetScript("OnLeave", function() closeBg:SetColorTexture(0, 0, 0, 0) end)
    closeBtn:SetScript("OnClick", function() menu:Close() end)
    UI.divider(menu, "TOPLEFT", 1, -25, "TOPRIGHT", -1, -25, T.border)

    local y = -32

    -- Section 1: Headline metric (single-select pills)
    local headlineLbl = menu:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    headlineLbl:SetPoint("TOPLEFT", MPAD, y)
    headlineLbl:SetTextColor(T.muted[1], T.muted[2], T.muted[3])
    y = y - 15

    local pillGap = 4
    local pillW = math.floor((MENU_W - MPAD * 2 - pillGap * (#METRIC_TOGGLE_DEFS - 1)) / #METRIC_TOGGLE_DEFS)
    menu.headlineBtns = {}
    for i, def in ipairs(METRIC_TOGGLE_DEFS) do
        local btn = UI.flatButton(menu, "ghost")
        btn:SetSize(pillW, 20)
        btn:SetPoint("TOPLEFT", MPAD + (i - 1) * (pillW + pillGap), y)
        btn.metricKey = def.key
        btn.shortKey = def.shortKey
        btn:SetScript("OnClick", function(self)
            if not db then return end
            db.settings.hudMetric = self.metricKey
            Refresh()
            if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
            menu:Sync()
        end)
        menu.headlineBtns[def.key] = btn
    end
    y = y - 28
    UI.divider(menu, "TOPLEFT", MPAD, y, "TOPRIGHT", -MPAD, y, T.line)
    y = y - 7

    -- Reusable multi-select checkbox row with icon
    local function MakeCheckRow(iconPath, accentColor)
        local row = CreateFrame("Button", nil, menu)
        row:SetHeight(ROW_H)
        local hl = UI.solid(row, "BACKGROUND", T.hover)
        hl:SetAllPoints()
        hl:Hide()

        local box = CreateFrame("Frame", nil, row)
        box:SetSize(13, 13)
        box:SetPoint("LEFT", 2, 0)
        box.frame = UI.frameBox(box, T.panel, T.ghostBorder)
        local fill = UI.solid(box, "ARTWORK", accentColor or T.goldSoft)
        fill:SetPoint("TOPLEFT", 2, -2)
        fill:SetPoint("BOTTOMRIGHT", -2, 2)
        fill:SetAlpha(0.28)
        local check = box:CreateTexture(nil, "OVERLAY")
        check:SetSize(16, 16)
        check:SetPoint("CENTER", 0, 1)
        check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")

        local ico = row:CreateTexture(nil, "ARTWORK")
        ico:SetSize(14, 14)
        ico:SetPoint("LEFT", box, "RIGHT", 6, 0)
        ico:SetTexture(iconPath)
        ico:SetTexCoord(0.08, 0.92, 0.08, 0.92)

        local txt = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        txt:SetPoint("LEFT", ico, "RIGHT", 6, 0)
        txt:SetPoint("RIGHT", -4, 0)
        txt:SetJustifyH("LEFT")
        txt:SetWordWrap(false)

        row.label = txt
        row.icon = ico
        row.check = check
        row.fill = fill
        row.boxFrame = box.frame
        row:SetScript("OnEnter", function() hl:Show() end)
        row:SetScript("OnLeave", function() hl:Hide() end)

        function row:setChecked(checked, dimmed)
            self.checked = checked and true or false
            check:SetShown(self.checked)
            fill:SetShown(self.checked)
            box.frame:setBorder(self.checked and T.borderHi or T.ghostBorder)
            ico:SetDesaturated(not self.checked)
            local alpha = dimmed and 0.45 or (self.checked and 1 or 0.45)
            ico:SetAlpha(alpha)
            if self.checked and not dimmed then
                txt:SetTextColor(T.text[1], T.text[2], T.text[3])
            else
                txt:SetTextColor(T.dim[1], T.dim[2], T.dim[3])
            end
        end
        return row
    end

    -- Section 2: Main metrics multi-select
    local metricsLbl = menu:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    metricsLbl:SetPoint("TOPLEFT", MPAD, y)
    metricsLbl:SetTextColor(T.muted[1], T.muted[2], T.muted[3])
    y = y - 15

    menu.metricRows = {}
    for _, def in ipairs(METRIC_TOGGLE_DEFS) do
        local row = MakeCheckRow(def.icon, def.color)
        row:SetPoint("TOPLEFT", MPAD, y)
        row:SetPoint("TOPRIGHT", -MPAD, y)
        row.metricKey = def.key
        row.settingKey = def.setting
        row.labelKey = def.labelKey
        row:SetScript("OnClick", function(self)
            if not db then return end
            db.settings[self.settingKey] = not Setting(self.settingKey)
            Refresh()
            if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
            menu:Sync()
        end)
        menu.metricRows[def.key] = row
        y = y - (ROW_H + 1)
    end
    y = y - 5
    UI.divider(menu, "TOPLEFT", MPAD, y, "TOPRIGHT", -MPAD, y, T.line)
    y = y - 7

    -- Section 3: Loot categories multi-select + All / None quick buttons
    local catHdrY = y
    local catsLbl = menu:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    catsLbl:SetPoint("TOPLEFT", MPAD, catHdrY - 2)
    catsLbl:SetTextColor(T.muted[1], T.muted[2], T.muted[3])

    local noneBtn = UI.flatButton(menu, "ghost")
    noneBtn:SetSize(42, 16)
    noneBtn:SetPoint("TOPRIGHT", -MPAD, catHdrY)
    noneBtn:SetScript("OnClick", function()
        if not db then return end
        db.settings.hiddenHudCats = db.settings.hiddenHudCats or {}
        for _, cat in ipairs(AllKnownCategories()) do
            db.settings.hiddenHudCats[cat] = true
        end
        Refresh()
        menu:Sync()
    end)

    local allBtn = UI.flatButton(menu, "ghost")
    allBtn:SetSize(36, 16)
    allBtn:SetPoint("RIGHT", noneBtn, "LEFT", -4, 0)
    allBtn:SetScript("OnClick", function()
        if not db then return end
        db.settings.showHudGold = true
        db.settings.hiddenHudCats = {}
        Refresh()
        if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
        menu:Sync()
    end)

    menu.allBtn = allBtn
    menu.noneBtn = noneBtn
    menu.catRows = {}
    local catListStartY = catHdrY - 20

    local allSettingsBtn = UI.flatButton(menu, "ghost")
    allSettingsBtn:SetHeight(20)
    allSettingsBtn.label:SetText(L.allSettingsBtn)
    allSettingsBtn:SetScript("OnClick", function()
        menu:Close()
        if ns.Stats then ns.Stats.Show("settings") end
    end)

    local function GetCatRow(category)
        local row = menu.catRows[category]
        if row then return row end
        local meta = ns.CategoryMeta(category)
        row = MakeCheckRow(meta.icon, meta.color)
        row.category = category
        row:SetScript("OnClick", function(self)
            if not db then return end
            db.settings.hiddenHudCats = db.settings.hiddenHudCats or {}
            local nowHidden = not db.settings.hiddenHudCats[self.category]
            db.settings.hiddenHudCats[self.category] = nowHidden or nil
            Refresh()
            menu:Sync()
        end)
        row:Hide()
        menu.catRows[category] = row
        return row
    end

    function menu:ApplyLanguage()
        hdrTitle:SetText(L.hudDisplay)
        headlineLbl:SetText(L.hudMenuHeadline)
        metricsLbl:SetText(L.hudMenuMetrics)
        catsLbl:SetText(L.hudMenuCategories)
        allBtn.label:SetText(L.hudMenuAll)
        noneBtn.label:SetText(L.hudMenuNone)
        if allSettingsBtn.label then allSettingsBtn.label:SetText(L.allSettingsBtn) end
        for _, def in ipairs(METRIC_TOGGLE_DEFS) do
            menu.headlineBtns[def.key].label:SetText(L[def.shortKey] or def.key)
            menu.metricRows[def.key].label:SetText(L[def.labelKey] or def.key)
        end
        for cat, row in pairs(menu.catRows) do
            row.label:SetText(L[cat] or cat)
        end
    end

    function menu:Sync()
        if not db then return end
        local curMetric = Setting("hudMetric")
        for _, def in ipairs(METRIC_TOGGLE_DEFS) do
            menu.headlineBtns[def.key]:setActive(curMetric == def.key)
            menu.metricRows[def.key]:setChecked(Setting(def.setting), false)
        end
        local showGold = Setting("showHudGold")
        local hiddenMap = db.settings.hiddenHudCats or {}
        local known = AllKnownCategories()
        local shownSet = {}
        local cy = catListStartY
        for _, cat in ipairs(known) do
            shownSet[cat] = true
            local row = GetCatRow(cat)
            row.label:SetText(L[cat] or cat)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", MPAD, cy)
            row:SetPoint("TOPRIGHT", -MPAD, cy)
            row:setChecked(not hiddenMap[cat], not showGold)
            row:Show()
            cy = cy - ROW_H
        end
        for cat, row in pairs(menu.catRows) do
            if not shownSet[cat] then row:Hide() end
        end
        allSettingsBtn:ClearAllPoints()
        allSettingsBtn:SetPoint("TOPLEFT", MPAD, cy - 4)
        allSettingsBtn:SetPoint("TOPRIGHT", -MPAD, cy - 4)
        allSettingsBtn:Show()
        menu:SetHeight(-cy + 32)
    end

    function menu:Position()
        menu:ClearAllPoints()
        local fRight = frame.GetRight and frame:GetRight()
        local uiW = UIParent and UIParent.GetWidth and UIParent:GetWidth()
        if fRight and uiW and (fRight + MENU_W + 12) > uiW then
            menu:SetPoint("TOPRIGHT", frame, "TOPLEFT", -4, 0)
        else
            menu:SetPoint("TOPLEFT", frame, "TOPRIGHT", 4, 0)
        end
    end

    function menu:Open()
        menu:ApplyLanguage()
        menu:Sync()
        menu:Position()
        menu:Show()
        eyeActive:Show()
        pcall(frame.RegisterEvent, frame, "GLOBAL_MOUSE_DOWN")
    end

    function menu:Close()
        menu:Hide()
        eyeActive:Hide()
        pcall(frame.UnregisterEvent, frame, "GLOBAL_MOUSE_DOWN")
    end

    function menu:Toggle()
        if menu:IsShown() then menu:Close() else menu:Open() end
    end

    menu:SetScript("OnShow", function()
        eyeActive:Show()
        pcall(frame.RegisterEvent, frame, "GLOBAL_MOUSE_DOWN")
    end)
    menu:SetScript("OnHide", function()
        eyeActive:Hide()
        pcall(frame.UnregisterEvent, frame, "GLOBAL_MOUSE_DOWN")
    end)

    menu:ApplyLanguage()
    menu:Hide()
    return menu
end

local filterMenu = BuildFilterMenu()

ns.ui = {
    frame = frame, perHour = perHourText, perHourLabel = perHourLabel, headline = headlineButton,
    session = sessionText, clock = clockText, bars = bars, metricBars = metricBars,
    toggle = toggleButton, reset = resetButton, close = closeButton, stats = statsButton,
    eye = eyeButton, filterMenu = filterMenu,
    footerLeft = footerLeft, footerRight = footerRight,
}

---------------------------------------------------------------------------
-- Tooltip
---------------------------------------------------------------------------

local function SortedItems(category, itemsTbl)
    local src = itemsTbl or db.items
    local list = {}
    for _, entry in pairs((src and src[category]) or {}) do
        list[#list + 1] = entry
    end
    table.sort(list, function(a, b)
        if a.value ~= b.value then return a.value > b.value end
        return (a.id or 0) < (b.id or 0)
    end)
    return list
end

local function HasActivity(category, goldTbl, coinTbl, itemsTbl)
    local g = goldTbl or db.gold
    local c = coinTbl or db.coin
    local it = itemsTbl or db.items
    if ((g and g[category]) or 0) > 0 then return true end
    if ((c and c[category]) or 0) > 0 then return true end
    return next((it and it[category]) or {}) ~= nil
end

local function VisibleCategories(known, goldTbl, coinTbl, itemsTbl)
    local g = goldTbl or db.gold
    local active = {}
    for _, category in ipairs(known or AllKnownCategories(goldTbl, coinTbl, itemsTbl)) do
        if HasActivity(category, goldTbl, coinTbl, itemsTbl) then
            active[#active + 1] = category
        end
    end
    table.sort(active, function(a, b)
        local ga, gb = (g and g[a]) or 0, (g and g[b]) or 0
        if ga ~= gb then return ga > gb end
        local oa, ob = ns.CategoryMeta(a).order, ns.CategoryMeta(b).order
        if oa ~= ob then return oa < ob end
        return a < b
    end)
    return active
end

local function HasSession(total, visible)
    local s = db and db.session
    if running or (db and db.elapsed > 0) or (total or TotalGold()) > 0 or #(visible or VisibleCategories()) > 0 then
        return true
    end
    if s and ((s.xp or 0) > 0 or (s.honor or 0) > 0 or (s.hk or 0) > 0 or (s.rep or 0) > 0) then
        return true
    end
    return false
end
ns.HasActiveSession = function() return HasSession() end

local function RateFor(amount, elapsedSec)
    if not elapsedSec or elapsedSec < WARMUP then return nil end
    return (amount or 0) / elapsedSec * 3600
end

local function AddCategory(category, goldTbl, coinTbl, itemsTbl)
    local g = goldTbl or db.gold
    local c = coinTbl or db.coin
    local meta = ns.CategoryMeta(category)
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine(IconText(meta.icon) .. " " .. (L[category] or category), Money((g and g[category]) or 0),
        1, 0.82, 0, 1, 1, 1)

    local items = SortedItems(category, itemsTbl)
    local shown = Setting("tooltipItems")
    for i = 1, math.min(#items, shown) do
        local entry = items[i]
        local icon = entry.id and C_Item.GetItemIconByID(entry.id)
        local tag = entry.source == "vendor" and (" " .. GREY:format(L.vendorTag or "[V]")) or ""
        local label = entry.link or entry.name or ("#" .. tostring(entry.id or "?"))
        GameTooltip:AddDoubleLine(("%s %s x%d%s"):format(icon and IconText(icon) or "", label, entry.count or 1, tag),
            Money(entry.value), 1, 1, 1, 1, 1, 1)
    end
    if #items > shown then
        GameTooltip:AddLine(L.more:format(#items - shown), 0.6, 0.6, 0.6)
    end
    if ((c and c[category]) or 0) > 0 then
        GameTooltip:AddDoubleLine(L.coins, Money(c[category]), 1, 1, 1, 1, 1, 1)
    end
    if #items == 0 and ((c and c[category]) or 0) == 0 then
        GameTooltip:AddLine(L.nothing, 0.6, 0.6, 0.6)
    end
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
        GameTooltip:AddDoubleLine(scopeLbl .. " (" .. Clock(snap.elapsed) .. ")",
            fmt(snap.xp) .. (r and (" · " .. PURPLE:format(fmt(r) .. "/h")) or ""), 1, 1, 1, 1, 1, 1)
        if snap.xpMax and snap.xpMax > 0 and (snap.level or 0) < (snap.maxLevel or 60) then
            local pct = math.floor(snap.xpCurrent / snap.xpMax * 100 + 0.5)
            GameTooltip:AddDoubleLine(L.levelLabel:format(snap.level or 0),
                ("%s / %s (%d%%)"):format(fmt(snap.xpCurrent), fmt(snap.xpMax), pct), 0.85, 0.85, 0.85, 1, 1, 1)
            if r and r > 0 then
                local rem = math.max(0, snap.xpMax - snap.xpCurrent)
                GameTooltip:AddDoubleLine(L.timeToLevel, eta(rem / r * 3600), 0.85, 0.85, 0.85, 0.45, 0.95, 0.55)
            end
            if (snap.xpRested or 0) > 0 then
                GameTooltip:AddDoubleLine(L.restedXp, fmt(snap.xpRested), 0.5, 0.75, 1, 1, 1, 1)
            end
        end
        local src = snap.xpSources or {}
        if (src.mob or 0) > 0 or (src.quest or 0) > 0 or (src.other or 0) > 0 then
            GameTooltip:AddLine(" ")
            if (src.mob or 0) > 0 then GameTooltip:AddDoubleLine(L.srcMobs, fmt(src.mob), 0.85, 0.85, 0.85, 1, 1, 1) end
            if (src.quest or 0) > 0 then GameTooltip:AddDoubleLine(L.srcQuests, fmt(src.quest), 0.85, 0.85, 0.85, 1, 1, 1) end
            if (src.other or 0) > 0 then GameTooltip:AddDoubleLine(L.srcOther, fmt(src.other), 0.85, 0.85, 0.85, 1, 1, 1) end
        end
        if otherSnap and (otherSnap.xp or 0) > 0 then
            GameTooltip:AddLine(" ")
            local orate = RateFor(otherSnap.xp, otherSnap.elapsed)
            GameTooltip:AddDoubleLine(otherLbl, fmt(otherSnap.xp) .. (orate and (" (" .. fmt(orate) .. "/h)") or ""),
                0.65, 0.78, 0.92, 0.9, 0.9, 0.9)
        end
    elseif metricKey == "honor" then
        GameTooltip:AddLine(IconText(METRIC_META.honor.icon) .. " " .. L.metricHonor, 0.96, 0.45, 0.45)
        local r = RateFor(snap.honor, snap.elapsed)
        GameTooltip:AddDoubleLine(scopeLbl .. " (" .. Clock(snap.elapsed) .. ")",
            fmt(snap.honor) .. (r and (" · " .. RED:format(fmt(r) .. "/h")) or ""), 1, 1, 1, 1, 1, 1)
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
            if (src.hk or 0) > 0 then GameTooltip:AddDoubleLine(L.honorableKills, fmt(src.hk), 0.85, 0.85, 0.85, 1, 1, 1) end
            if (src.bonus or 0) > 0 then GameTooltip:AddDoubleLine(L.srcHonorBonus, fmt(src.bonus), 0.85, 0.85, 0.85, 1, 1, 1) end
            if (src.other or 0) > 0 then GameTooltip:AddDoubleLine(L.srcOther, fmt(src.other), 0.85, 0.85, 0.85, 1, 1, 1) end
        end
        if otherSnap and ((otherSnap.honor or 0) > 0 or (otherSnap.hk or 0) > 0) then
            GameTooltip:AddLine(" ")
            local orate = RateFor(otherSnap.honor, otherSnap.elapsed)
            GameTooltip:AddDoubleLine(otherLbl, fmt(otherSnap.honor) .. (orate and (" (" .. fmt(orate) .. "/h)") or ""),
                0.65, 0.78, 0.92, 0.9, 0.9, 0.9)
        end
    elseif metricKey == "rep" then
        GameTooltip:AddLine(IconText(METRIC_META.rep.icon) .. " " .. L.metricRep, 0.28, 0.88, 0.78)
        local r = RateFor(snap.rep, snap.elapsed)
        GameTooltip:AddDoubleLine(scopeLbl .. " (" .. Clock(snap.elapsed) .. ")",
            fmt(snap.rep) .. (r and (" · " .. TEAL:format(fmt(r) .. "/h")) or ""), 1, 1, 1, 1, 1, 1)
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
                    right = right .. " " .. GREY:format("(" .. fmt(fr) .. "/h" .. (rem > 0 and (", " .. eta(rem / fr * 3600)) or "") .. ")")
                end
                local left = (f.name or "?") .. (f.standing and f.standing ~= "" and (" " .. GREY:format("[" .. f.standing .. "]")) or "")
                GameTooltip:AddDoubleLine(left, right, 0.9, 0.95, 0.92, 1, 1, 1)
            end
        end
        if otherSnap and (otherSnap.rep or 0) > 0 then
            GameTooltip:AddLine(" ")
            local orate = RateFor(otherSnap.rep, otherSnap.elapsed)
            GameTooltip:AddDoubleLine(otherLbl, fmt(otherSnap.rep) .. (orate and (" (" .. fmt(orate) .. "/h)") or ""),
                0.65, 0.78, 0.92, 0.9, 0.9, 0.9)
        end
    end
    GameTooltip:AddLine(" ")
    local hint = tooltip.owner == headlineButton and L.headlineClickHint
        or tooltip.owner == metricBars.rep and L.repClickHint or L.metricClickHint
    GameTooltip:AddLine(hint, 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function FillTooltip()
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
    GameTooltip:AddLine("GoldPerHour")
    GameTooltip:AddDoubleLine(L.session, ("%s (%s)"):format(Clock(viewElapsed), running and L.running or L.paused),
        1, 1, 1, 1, 1, 1)
    if Setting("trackAlways") and ns.Metrics then
        local gSnap = ns.Metrics.Snapshot("global")
        local gRate = RateFor(gSnap.goldTotal, gSnap.elapsed)
        GameTooltip:AddDoubleLine(L.global,
            Money(gSnap.goldTotal) .. (gRate and (" · " .. Money(gRate) .. "/h") or "") .. " " .. GREY:format("(" .. Clock(gSnap.elapsed) .. ")"),
            0.45, 0.78, 1, 0.85, 0.92, 1)
    end

    if tooltip.category then
        AddCategory(tooltip.category, viewGold, viewCoin, viewItems)
    else
        local visible = VisibleCategories(nil, viewGold, viewCoin, viewItems)
        if #visible == 0 then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine(L.nothing, 0.6, 0.6, 0.6)
        else
            for _, category in ipairs(visible) do
                AddCategory(category, viewGold, viewCoin, viewItems)
            end
        end
    end

    -- XP, Honor, Rep quick lines in main tooltip when active.
    if snap and ((snap.xp or 0) > 0 or (snap.honor or 0) > 0 or (snap.hk or 0) > 0 or (snap.rep or 0) > 0) then
        local fmt = ns.Metrics.FormatCompact
        GameTooltip:AddLine(" ")
        if (snap.xp or 0) > 0 then
            local r = RateFor(snap.xp, snap.elapsed)
            GameTooltip:AddDoubleLine(L.metricXp, fmt(snap.xp) .. (r and (" · " .. PURPLE:format(fmt(r) .. "/h")) or ""),
                0.78, 0.56, 1, 1, 1, 1)
        end
        if (snap.honor or 0) > 0 or (snap.hk or 0) > 0 then
            local r = RateFor(snap.honor, snap.elapsed)
            GameTooltip:AddDoubleLine(L.metricHonor,
                fmt(snap.honor) .. (r and (" · " .. RED:format(fmt(r) .. "/h")) or "") .. ((snap.hk or 0) > 0 and (" " .. GREY:format("(" .. snap.hk .. " HK)")) or ""),
                0.96, 0.45, 0.45, 1, 1, 1)
        end
        if (snap.rep or 0) > 0 then
            local r = RateFor(snap.rep, snap.elapsed)
            GameTooltip:AddDoubleLine(L.metricRep, fmt(snap.rep) .. (r and (" · " .. TEAL:format(fmt(r) .. "/h")) or ""),
                0.28, 0.88, 0.78, 1, 1, 1)
        end
    end

    local vendorTotal = VendorTotalFor(viewCoin, viewItems)
    if vendorTotal > 0 and viewTotal > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddDoubleLine(L.vendorShare, Money(vendorTotal), 0.75, 0.75, 0.75, 0.85, 0.85, 0.85)
    end

    -- Top zones of the displayed scope
    local zList = {}
    for zName, zVal in pairs(viewZones) do
        if zVal > 0 then zList[#zList + 1] = { name = zName, val = zVal } end
    end
    if #zList > 0 then
        table.sort(zList, function(a, b) return a.val > b.val end)
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(L.zones, 1, 0.82, 0)
        for i = 1, math.min(#zList, 3) do
            GameTooltip:AddDoubleLine(zList[i].name, Money(zList[i].val), 0.9, 0.9, 0.9, 1, 1, 1)
        end
    end

    -- Compact today, AH 7d & wealth summary.
    GameTooltip:AddLine(" ")
    local todayLoot, todayInc, todayExp, todayNet = ns.Ledger.TodayTotals()
    local netStr = todayNet == 0 and Money(0)
        or (todayNet > 0 and GREEN:format("+" .. Money(todayNet)) or RED:format("-" .. Money(-todayNet)))
    GameTooltip:AddDoubleLine(L.today, Money(todayLoot) .. " " .. GREY:format("(") .. netStr .. GREY:format(")"),
        1, 0.82, 0, 1, 1, 1)
    if todayInc > 0 or todayExp > 0 then
        GameTooltip:AddDoubleLine("  " .. L.income .. " / " .. L.expense,
            GREEN:format("+" .. Money(todayInc)) .. " " .. GREY:format("/") .. " " .. RED:format("-" .. Money(todayExp)),
            0.7, 0.7, 0.7, 1, 1, 1)
    end

    -- AH 7-day summary
    local cutoff7 = time() - 7 * 86400
    local ahNet7, ahCount7 = 0, 0
    for _, e in ipairs(db.ledger or {}) do
        if e and e.kind == "ah" and e.dir == "in" and (e.t or 0) >= cutoff7 then
            ahNet7 = ahNet7 + (e.amount or 0)
            ahCount7 = ahCount7 + 1
        end
    end
    if ahCount7 > 0 then
        GameTooltip:AddDoubleLine(L.ahSales .. " (" .. (L.period7d or "7d") .. ")", GREEN:format(Money(ahNet7)) .. " " .. GREY:format("(" .. ahCount7 .. ")"),
            0.75, 0.85, 1, 1, 1, 1)
    end

    local accTotal = ns.Wealth.Total()
    local charGold = ns.Wealth.CharMoney()
    local delta24 = ns.Wealth.Delta(db.wealth and db.wealth.accountHistory, 86400, accTotal)
    local deltaStr = ""
    if delta24 and delta24 ~= 0 then
        deltaStr = " " .. GREY:format("(") .. (delta24 > 0 and GREEN:format("+" .. Money(delta24)) or RED:format("-" .. Money(-delta24))) .. GREY:format(")")
    end
    GameTooltip:AddDoubleLine(L.wealthChar .. " / " .. L.wealthAccount,
        Money(charGold) .. " " .. GREY:format("/") .. " " .. Money(accTotal) .. deltaStr,
        0.75, 0.85, 1, 1, 1, 1)

    GameTooltip:AddLine(" ")
    local psMode = Setting("priceSource")
    if psMode == "vendor" then
        GameTooltip:AddDoubleLine(L.prices, L.vendorSetting, 0.6, 0.6, 0.6, 0.6, 0.6, 0.6)
    else
        local detected = ns.DetectedPriceSources and ns.DetectedPriceSources() or {}
        if #detected > 0 then
            local names = {}
            for i = 1, math.min(#detected, 3) do names[#names + 1] = detected[i].name end
            if #detected > 3 then names[#names + 1] = "+" .. tostring(#detected - 3) end
            local label
            if psMode == "auto" then
                label = L.pricesAuto:format(table.concat(names, ", "))
            else
                label = (ns.PRICE_SOURCE_LABELS and ns.PRICE_SOURCE_LABELS[psMode]) or psMode
            end
            if Setting("deductAhCut") then label = label .. " (-5% AH)" end
            GameTooltip:AddDoubleLine(L.prices, label, 0.6, 0.6, 0.6, 0.72, 0.88, 0.72)
        else
            GameTooltip:AddDoubleLine(L.prices, L.pricesNone, 0.6, 0.6, 0.6, 1, 0.3, 0.3)
        end
    end
    local sExp = db.session and db.session.expenses or 0
    if HasSession() and sExp > 0 then
        local net = TotalGold() - sExp
        local netStr = net >= 0 and GREEN:format(Money(net)) or RED:format("-" .. Money(-net))
        GameTooltip:AddDoubleLine(L.netProfit .. " / " .. L.sessionExpenses,
            netStr .. " " .. GREY:format("(" .. "-" .. Money(sExp) .. ")"), 0.75, 0.85, 1, 1, 1, 1)
    end
    if ns.Ledger and ns.Ledger.GetLockoutStatus then
        local lo = ns.Ledger.GetLockoutStatus()
        if lo and (lo.hourly > 0 or lo.daily > 0) then
            local loText = L.lockoutsHourly:format(lo.hourly, lo.hourlyLimit) .. " · " .. L.lockoutsDaily:format(lo.daily, lo.dailyLimit)
            GameTooltip:AddDoubleLine(L.lockoutsLabel, loText, 0.75, 0.85, 1,
                lo.hourly >= lo.hourlyLimit and 1 or 0.9, lo.hourly >= lo.hourlyLimit and 0.35 or 0.9, 0.35)
        end
    end
    GameTooltip:AddLine(L.headlineClickHint, 0.6, 0.6, 0.6)
    GameTooltip:AddLine(L.hint, 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

ShowTooltip = function(owner, category, metric)
    tooltip.owner, tooltip.category, tooltip.metric = owner, category, metric
    GameTooltip:SetOwner(owner, "ANCHOR_NONE")
    if (frame:GetBottom() or 0) > 260 then
        GameTooltip:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", 0, -2)
    else
        GameTooltip:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", 0, 2)
    end
    FillTooltip()
end

local function ButtonTooltip(button, heading, text, command)
    tooltip.owner, tooltip.category, tooltip.metric = nil, nil, nil
    GameTooltip:SetOwner(button, "ANCHOR_TOP")
    GameTooltip:SetText(heading, 1, 1, 1)
    GameTooltip:AddLine(text, 1, 0.82, 0, true)
    if command then GameTooltip:AddLine(command, 0.6, 0.6, 0.6) end
    GameTooltip:Show()
end

local function ToggleTooltip(button)
    if running then
        ButtonTooltip(button, L.pause, L.pauseTip, "/gph stop")
    else
        ButtonTooltip(button, db.elapsed > 0 and L.resume or L.start, L.startTip, "/gph start")
    end
end

---------------------------------------------------------------------------
-- Display (Session HUD: XP/Honor/Rep + Gold category bars)
---------------------------------------------------------------------------
local function ActiveMetricBars(snap)
    local out = {}
    if not snap or Setting("hudCompact") then return out end
    local headlineMetric = Setting("hudMetric")
    local isLeveling = (snap.level or 0) > 0 and (snap.level or 0) < (snap.maxLevel or 60) and (snap.xpMax or 0) > 0
    if headlineMetric ~= "xp" and Setting("showHudXp") and ((snap.xp or 0) > 0 or isLeveling) then
        out[#out + 1] = "xp"
    end
    if headlineMetric ~= "honor" and Setting("showHudHonor") and ((snap.honor or 0) > 0 or (snap.hk or 0) > 0) then
        out[#out + 1] = "honor"
    end
    if Setting("showHudRep") and (snap.rep or 0) > 0 then
        out[#out + 1] = "rep"
    end
    return out
end

Refresh = function()
    if not db then return end
    local sessionKnown = AllKnownCategories()
    local sessionTotal = TotalGold(sessionKnown)
    local sessionVisible = VisibleCategories(sessionKnown)
    local hasSession = HasSession(sessionTotal, sessionVisible)
    local state = running and "running" or (hasSession and "paused" or "idle")
    local snap = ns.Metrics and ns.Metrics.Snapshot("session")
    ns.ui.state = state
    ns.ui.viewScope = "session"

    local viewElapsed = snap and snap.elapsed or Elapsed()
    local viewGold = snap and snap.goldTotal or sessionTotal
    local viewGoldByCat = snap and snap.goldByCat or db.gold
    local viewCoinByCat = snap and snap.coinByCat or db.coin
    local viewItemsByCat = snap and snap.itemsByCat or db.items
    local allActiveCats = VisibleCategories(AllKnownCategories(viewGoldByCat, viewCoinByCat, viewItemsByCat),
        viewGoldByCat, viewCoinByCat, viewItemsByCat)
    local hiddenMap = db.settings.hiddenHudCats or {}
    local showGoldBars = Setting("showHudGold") and not Setting("hudCompact")
    local visible = {}
    if showGoldBars then
        for _, cat in ipairs(allActiveCats) do
            if not hiddenMap[cat] then
                visible[#visible + 1] = cat
            end
        end
    end

    local metric = Setting("hudMetric")
    local fmt = ns.Metrics and ns.Metrics.FormatCompact or tostring
    local eta = ns.Metrics and ns.Metrics.FormatETA or function() return "--" end

    local metricVal, metricFmt, metricSuffix
    if metric == "xp" and snap then
        metricVal = snap.xp or 0
        metricFmt = function(v) return PURPLE:format(fmt(v)) end
        metricSuffix = L.metricXpShort .. "/h"
    elseif metric == "honor" and snap then
        metricVal = snap.honor or 0
        metricFmt = function(v) return RED:format(fmt(v)) end
        metricSuffix = L.metricHonorShort .. "/h"
    elseif metric == "rep" and snap then
        metricVal = snap.rep or 0
        metricFmt = function(v) return TEAL:format(fmt(v)) end
        metricSuffix = L.metricRepShort .. "/h"
    else
        metric = "gold"
        metricVal = viewGold
        metricFmt = Money
        metricSuffix = "/h"
    end

    local isIdle = (state == "idle")
    if not isIdle and viewElapsed >= WARMUP then
        perHourText:SetText(metricFmt(metricVal / viewElapsed * 3600))
        perHourLabel:SetText(metricSuffix)
    else
        perHourText:SetText(GREY:format("--"))
        perHourLabel:SetText(metricSuffix)
    end

    if isIdle then
        sessionText:SetText(GREY:format(Setting("autoStart") and L.idleAuto or L.idle))
        clockText:SetText("")
    else
        local totalDisplay = metric == "gold" and Money(viewGold) or fmt(metricVal)
        sessionText:SetText(GREY:format(L.session) .. " " .. totalDisplay)
        if state == "running" then
            clockText:SetText(GREEN:format(Clock(viewElapsed)))
        else
            clockText:SetText(YELLOW:format(L.statusPaused) .. "  " .. GREY:format(Clock(viewElapsed)))
        end
        -- Keep the amount readable when the paused clock crowds the header.
        if sessionText.IsTruncated and sessionText:IsTruncated() then
            sessionText:SetText(totalDisplay)
        end
    end

    local activeMetrics = isIdle and {} or ActiveMetricBars(snap)
    if isIdle then repExpanded = false end
    local factions
    if repExpanded and activeMetrics[#activeMetrics] == "rep" then
        factions = ns.Metrics.SortedFactions(snap.repFactions, true)
    end
    local barKey = (factions and #factions or 0) .. ":" .. table.concat(activeMetrics, ",") .. "|" .. table.concat(visible, "\0")
    local layoutChanged = (barKey ~= lastBarKey)
    local rowIndex = 0

    local activeMetricSet = {}
    local function PositionMetric(mk)
        activeMetricSet[mk] = true
        rowIndex = rowIndex + 1
        local bar = GetMetricBar(mk)
        if layoutChanged then
            local y = -(TITLE_HEIGHT + HEADER_ROW_H) - (rowIndex - 1) * (BAR_HEIGHT + BAR_GAP)
            bar:ClearAllPoints()
            bar:SetPoint("TOPLEFT", PAD, y)
            bar:SetPoint("TOPRIGHT", -PAD, y)
        end
        return bar
    end
    for _, mk in ipairs(activeMetrics) do
        local bar = PositionMetric(mk)
        if mk == "xp" then
            local pct = (snap.xpMax and snap.xpMax > 0) and math.min(1, (snap.xpCurrent or 0) / snap.xpMax) or 0
            local r = RateFor(snap.xp, viewElapsed)
            bar:SetValue(pct)
            local lbl = L.metricXpShort
            if r and r > 0 and snap.xpMax and snap.xpMax > 0 and (snap.level or 0) < (snap.maxLevel or 60) then
                local ttl = eta(math.max(0, snap.xpMax - (snap.xpCurrent or 0)) / r * 3600)
                lbl = L.metricXpShort .. " " .. GREY:format(ttl)
            end
            bar.nameText:SetText(lbl)
            bar.amount:SetText(r and (fmt(r) .. "/h") or ((snap.xp or 0) > 0 and ("+" .. fmt(snap.xp)) or GREY:format("--")))
        elseif mk == "honor" then
            local pct = (snap.pvpRankThreshold and snap.pvpRankThreshold > 0)
                and math.min(1, (snap.pvpRankPoints or 0) / snap.pvpRankThreshold) or 1
            local r = RateFor(snap.honor, viewElapsed)
            bar:SetValue(pct)
            local lbl = L.metricHonorShort .. ((snap.hk or 0) > 0 and (" " .. GREY:format(tostring(snap.hk) .. " HK")) or "")
            bar.nameText:SetText(lbl)
            bar.amount:SetText(r and (fmt(r) .. "/h") or ((snap.honor or 0) > 0 and ("+" .. fmt(snap.honor)) or GREY:format("--")))
        elseif mk == "rep" then
            local r = RateFor(snap.rep, viewElapsed)
            -- There is no common standing threshold across factions.
            bar:SetValue(1)
            bar.nameText:SetText((repExpanded and "[-] " or "[+] ") .. L.repTotal)
            local rate = r and metric ~= "rep" and (" · " .. fmt(r) .. "/h") or ""
            bar.amount:SetText("+" .. tostring(snap.rep) .. rate)
        end
        bar:Show()
    end
    if factions then
        for i, f in ipairs(factions) do
            local bar = PositionMetric(i)
            local r = RateFor(f.gained, viewElapsed)
            local progress = ns.Metrics.FactionProgress(f)
            bar.faction = f
            bar:SetValue(f.current and f.nextThreshold and progress or 0)
            bar.nameText:SetText(f.name or "?")
            bar.amount:SetText("+" .. tostring(f.gained) .. (r and (" · " .. fmt(r) .. "/h") or ""))
            bar:Show()
        end
    end
    for mk, bar in pairs(metricBars) do
        if not activeMetricSet[mk] then
            bar.faction = false
            bar:SetValue(0)
            bar:Hide()
        end
    end

    local visibleSet = {}
    for _, category in ipairs(visible) do
        visibleSet[category] = true
        rowIndex = rowIndex + 1
        local bar, gold = GetBar(category), (viewGoldByCat and viewGoldByCat[category]) or 0
        if layoutChanged then
            local y = -(TITLE_HEIGHT + HEADER_ROW_H) - (rowIndex - 1) * (BAR_HEIGHT + BAR_GAP)
            bar:ClearAllPoints()
            bar:SetPoint("TOPLEFT", PAD, y)
            bar:SetPoint("TOPRIGHT", -PAD, y)
        end
        local share = viewGold > 0 and gold / viewGold or 0
        bar:SetValue(share)
        if gold > 0 then
            bar.amount:SetText(Money(gold) .. " " .. GREY:format(("%d%%"):format(math.floor(share * 100 + 0.5))))
        else
            bar.amount:SetText(GREY:format("-"))
        end
        bar:Show()
    end
    for category, bar in pairs(bars) do
        if not visibleSet[category] then
            bar:SetValue(0)
            bar:Hide()
        end
    end
    if layoutChanged then
        lastBarKey = barKey
        frame:SetHeight(BASE_HEIGHT + rowIndex * (BAR_HEIGHT + BAR_GAP))
    end
    ns.ui.visibleBars = visible
    ns.ui.visibleMetricBars = activeMetrics

    local todayLoot = ns.Ledger.TodayTotals()
    local accTotal = ns.Wealth.Total()
    footerLeft:SetText(GREY:format(L.today .. ":") .. " " .. Money(todayLoot))
    footerRight:SetText(GREY:format(L.wealthAccount .. ":") .. " " .. Money(accTotal))

    if filterMenu and filterMenu:IsShown() then
        filterMenu:Sync()
    end

    if lastToggleRunning ~= running then
        lastToggleRunning = running
        toggleButton:SetNormalTexture(running and TEXTURE.pause or TEXTURE.play)
    end
    titleIcon:SetDesaturated(not running)
    resetButton:SetEnabled(hasSession)
    if trackerButton and trackerButton.activeBg then
        trackerButton.activeBg:SetShown(ns.LootTrackerUI and ns.LootTrackerUI.IsShown() or false)
    end
    if UpdateLDB then UpdateLDB(metric, viewElapsed, metricVal, metricFmt, metricSuffix, todayLoot) end

    if tooltip.owner and GameTooltip:IsOwned(tooltip.owner) then FillTooltip() end
end
ns.RefreshHUD = Refresh

local function ApplyHudScale(newScale)
    local oldScale = (frame.GetScale and frame:GetScale()) or 1
    if newScale == oldScale then return end
    frame:SetScale(newScale)
    if db and db.pos and oldScale > 0 and newScale > 0 then
        local ratio = oldScale / newScale
        db.pos[3] = db.pos[3] * ratio
        db.pos[4] = db.pos[4] * ratio
        frame:ClearAllPoints()
        frame:SetPoint(db.pos[1], UIParent, db.pos[2], db.pos[3], db.pos[4])
    end
end

function ns.ApplyLanguage()
    if not db then return end
    ns.SetLanguage(Setting("language"))
    title:SetText(L.title)
    for _, bar in pairs(bars) do
        bar.nameText:SetText(L[bar.category] or bar.category)
    end
    if StaticPopupDialogs and StaticPopupDialogs["GOLDPERHOUR_RESET"] then
        StaticPopupDialogs["GOLDPERHOUR_RESET"].text = L.resetConfirm
    end
    if StaticPopupDialogs and StaticPopupDialogs["GOLDPERHOUR_RESET_GLOBAL"] then
        StaticPopupDialogs["GOLDPERHOUR_RESET_GLOBAL"].text = L.resetGlobalConfirm
    end
    if StaticPopupDialogs and StaticPopupDialogs["GOLDPERHOUR_RENAME_SESSION"] then
        StaticPopupDialogs["GOLDPERHOUR_RENAME_SESSION"].text = L.renameSessionPrompt
    end
    if StaticPopupDialogs and StaticPopupDialogs["GOLDPERHOUR_DELETE_SESSION"] then
        StaticPopupDialogs["GOLDPERHOUR_DELETE_SESSION"].text = L.deleteSessionConfirm
    end
    if StaticPopupDialogs and StaticPopupDialogs["GOLDPERHOUR_CLEAR_TRACKER"] then
        StaticPopupDialogs["GOLDPERHOUR_CLEAR_TRACKER"].text = L.trackerClearConfirm
    end
    if filterMenu then
        filterMenu:ApplyLanguage()
    end
    if ns.Stats and ns.Stats.ApplyLanguage then
        ns.Stats.ApplyLanguage()
    end
    if ns.LootTrackerUI and ns.LootTrackerUI.ApplyLanguage then
        ns.LootTrackerUI.ApplyLanguage()
    end
    Refresh()
end

local SyncHudUpdater -- forward declaration
local SyncMinimapButton -- forward declaration
local SyncTitleBarVisibility -- forward declaration
local Start, Stop -- forward declarations
local lastActivityAt = 0
local afkPaused = false

local function MarkActivity()
    lastActivityAt = GetTime()
    if afkPaused and not running and db and Setting("afkAutoPause") then
        local isAfk = UnitIsAFK and UnitIsAFK("player")
        if ns.IsSecret(isAfk) or not isAfk then
            afkPaused = false
            Start()
            Print(L.afkResumed)
        end
    end
end
ns.MarkActivity = MarkActivity

function ns.RecordSessionExpense(kind, amount)
    if not db or not running or not amount or amount <= 0 then return end
    db.session = db.session or NewSession()
    db.session.expenses = (db.session.expenses or 0) + math.floor(amount + 0.5)
    db.session.expenseByKind = db.session.expenseByKind or {}
    db.session.expenseByKind[kind or "other"] = (db.session.expenseByKind[kind or "other"] or 0) + math.floor(amount + 0.5)
end

-- Movable High-Value Drop Toast Banner (sound + visual alert on notable drops).
local dropToast
local dropToastHideAt = 0

local function EnsureDropToast()
    if dropToast then return dropToast end
    local S = ns.StatsUI
    local T = S and S.THEME
    local f = CreateFrame("Frame", "GoldPerHourDropToast", UIParent, "BackdropTemplate")
    f:SetSize(270, 54)
    f:SetPoint("TOP", UIParent, "TOP", 0, -140)
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local p, _, rp, x, y = self:GetPoint()
        if db and p then db.toastPos = { p, rp, x, y } end
    end)
    f:SetScript("OnMouseUp", function(self, btn)
        if btn == "RightButton" then self:Hide() end
    end)

    if S and S.frameBox and T then
        S.frameBox(f, T.bg, T.gold, 2)
    elseif f.SetBackdrop then
        f:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        f:SetBackdropColor(0.06, 0.05, 0.04, 0.94)
        f:SetBackdropBorderColor(1, 0.82, 0, 0.9)
    end

    local icon = f:CreateTexture(nil, "ARTWORK")
    icon:SetSize(34, 34)
    icon:SetPoint("LEFT", 10, 0)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    f.icon = icon

    local hdr = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hdr:SetPoint("TOPLEFT", icon, "TOPRIGHT", 8, -1)
    hdr:SetPoint("TOPRIGHT", -10, -1)
    hdr:SetJustifyH("LEFT")
    hdr:SetTextColor(1, 0.82, 0)
    f.hdr = hdr

    local itemText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    itemText:SetPoint("BOTTOMLEFT", icon, "BOTTOMRIGHT", 8, 2)
    itemText:SetPoint("BOTTOMRIGHT", -10, 2)
    itemText:SetJustifyH("LEFT")
    itemText:SetWordWrap(false)
    f.itemText = itemText

    f:SetScript("OnUpdate", function(self)
        if dropToastHideAt > 0 and GetTime() >= dropToastHideAt then
            dropToastHideAt = 0
            self:Hide()
        end
    end)
    f:Hide()
    dropToast = f
    ns.ui.dropToast = f
    return f
end

function ns.OnNotableDrop(drop, link)
    if not db or not drop then return end
    if Setting("dropAlertSound") and type(PlaySound) == "function" then
        local kit = (SOUNDKIT and (SOUNDKIT.UI_EPICLOOT_TOAST or SOUNDKIT.IG_QUEST_LIST_COMPLETE)) or 8959
        pcall(PlaySound, kit, "Master")
    end
    if Setting("dropAlertToast") then
        local toast = EnsureDropToast()
        if db.toastPos then
            toast:ClearAllPoints()
            toast:SetPoint(db.toastPos[1], UIParent, db.toastPos[2], db.toastPos[3], db.toastPos[4])
        end
        local tex = ADDON_ICON
        if drop.id and C_Item and C_Item.GetItemIconByID then
            local ok, t = pcall(C_Item.GetItemIconByID, drop.id)
            if ok and t then tex = t end
        end
        toast.icon:SetTexture(tex)
        toast.hdr:SetText(L.dropToastHeader .. "  " .. Money(drop.value or 0))
        local qc = (ns.StatsUI and ns.StatsUI.QUALITY_COLORS and ns.StatsUI.QUALITY_COLORS[drop.quality or 1]) or nil
        local label = drop.name or (type(link) == "string" and link:match("%[(.-)%]")) or "?"
        if (drop.count or 1) > 1 then label = label .. " x" .. tostring(drop.count) end
        if qc and ns.StatsUI and ns.StatsUI.ColorText then
            toast.itemText:SetText(ns.StatsUI.ColorText(qc, label))
        else
            toast.itemText:SetText(label)
        end
        dropToastHideAt = GetTime() + 4.5
        toast:Show()
    end
end

function ns.TestDropAlert()
    ns.OnNotableDrop({
        id = 19019,
        name = "Test Notable Drop",
        quality = 4,
        count = 1,
        value = math.max(Setting("minDropValue") or 50000, 125000),
    })
end

local hudDarkBorder
local function ApplyHudTheme()
    if not frame then return end
    local dark = db and Setting("hudDarkTheme")
    if dark then
        if type(frame.NineSlice) == "table" and frame.NineSlice.SetAlpha then frame.NineSlice:SetAlpha(0) end
        if frame.SetBackdropColor then frame:SetBackdropColor(0.055, 0.043, 0.031, 0.96) end
        if frame.SetBackdropBorderColor then frame:SetBackdropBorderColor(0.361, 0.275, 0.157, 0.95) end
        if not hudDarkBorder and ns.StatsUI and ns.StatsUI.frameBox then
            hudDarkBorder = ns.StatsUI.frameBox(frame, ns.StatsUI.THEME.bg, ns.StatsUI.THEME.border, 0)
        end
        if hudDarkBorder then
            if hudDarkBorder.bg then hudDarkBorder.bg:Show() end
            for _, e in ipairs(hudDarkBorder.edges or {}) do e:Show() end
        end
    else
        if type(frame.NineSlice) == "table" and frame.NineSlice.SetAlpha then frame.NineSlice:SetAlpha(1) end
        if frame.SetBackdropColor then frame:SetBackdropColor(0.03, 0.03, 0.03, 0.88) end
        if frame.SetBackdropBorderColor then frame:SetBackdropBorderColor(1, 1, 1, 1) end
        if hudDarkBorder then
            if hudDarkBorder.bg then hudDarkBorder.bg:Hide() end
            for _, e in ipairs(hudDarkBorder.edges or {}) do e:Hide() end
        end
    end
end

function ns.ApplyLiveSettings()
    if not db then return end
    ApplyHudScale(Setting("scale"))
    ApplyHudTheme()
    frame:SetShown(not db.hidden)
    if db.hidden and filterMenu then filterMenu:Close() end
    if ns.Metrics then ns.Metrics.SyncGlobalTracking() end
    if SyncTitleBarVisibility then SyncTitleBarVisibility() end
    if SyncMinimapButton then SyncMinimapButton() end
    SyncHudUpdater()
    Refresh()
end

local function SetVisible(shown)
    db.hidden = not shown or nil
    frame:SetShown(shown)
    if not shown and filterMenu then filterMenu:Close() end
    SyncHudUpdater()
    if not shown then Print(L.hidden) end
end

---------------------------------------------------------------------------
-- Session
---------------------------------------------------------------------------
local nextSample = 0
local sinceRefresh = 0

local function OnHudUpdate(_, dt)
    sinceRefresh = sinceRefresh + dt
    if sinceRefresh >= 0.5 then
        sinceRefresh = 0
        Refresh()
    end
end

SyncHudUpdater = function()
    sinceRefresh = 0
    local needTick = running and (frame.IsShown and frame:IsShown() ~= false)
    frame:SetScript("OnUpdate", needTick and OnHudUpdate or nil)
end

Start = function()
    if running then return end
    running, startedAt = true, GetTime()
    lastActivityAt = startedAt
    afkPaused = false
    db.session.started = db.session.started or time()
    local _, char = Where()
    if char then db.session.chars[char] = true end
    nextSample = (math.floor(Elapsed() / SAMPLE_EVERY) + 1) * SAMPLE_EVERY
    SyncHudUpdater()
    Sample()
    Refresh()
end

Stop = function(isAfkAuto)
    if not running then return end
    db.elapsed = Elapsed()
    running = false
    afkPaused = isAfkAuto and true or false
    SyncHudUpdater()
    Sample()
    Refresh()
end

local function ShallowCopyMap(src)
    if type(src) ~= "table" then return nil end
    local out = {}
    local any = false
    for k, v in pairs(src) do
        if type(v) == "table" then
            local sub = {}
            for sk, sv in pairs(v) do sub[sk] = sv end
            out[k] = sub
            any = true
        elseif v ~= nil and v ~= 0 then
            out[k] = v
            any = true
        end
    end
    return any and out or nil
end

-- A finished session goes into db.history for inspection & the desktop app; item links are reduced to name/quality.
local function Archive()
    local s = db.session or {}
    local hasMetric = (s.xp or 0) > 0 or (s.honor or 0) > 0 or (s.hk or 0) > 0 or (s.rep or 0) > 0
    if db.elapsed < 1 and TotalGold() == 0 and #VisibleCategories() == 0 and not hasMetric then return end
    Sample()
    local entry = {
        id = NextSessionId(),
        name = SanitizeText(s.name, 80),
        category = SanitizeText(s.category, 32),
        started = s.started, ended = s.lastActive or time(), archived = time(),
        elapsed = math.floor(db.elapsed), gold = {}, coin = {}, items = {},
        zones = s.zones, chars = s.chars, samples = s.samples,
        xp = (s.xp or 0) > 0 and math.floor(s.xp + 0.5) or nil,
        xpSources = ShallowCopyMap(s.xpSources),
        levels = (s.levels or 0) > 0 and s.levels or nil,
        honor = (s.honor or 0) > 0 and math.floor(s.honor + 0.5) or nil,
        honorSources = ShallowCopyMap(s.honorSources),
        hk = (s.hk or 0) > 0 and s.hk or nil,
        rep = (s.rep or 0) > 0 and math.floor(s.rep + 0.5) or nil,
        repFactions = ShallowCopyMap(s.repFactions),
        expenses = (s.expenses or 0) > 0 and math.floor(s.expenses + 0.5) or nil,
        expenseByKind = ShallowCopyMap(s.expenseByKind),
    }
    for _, category in ipairs(AllKnownCategories()) do
        if HasActivity(category) then
            entry.gold[category] = math.floor((db.gold[category] or 0) + 0.5)
            entry.coin[category] = db.coin[category] or 0
            local list = {}
            for _, item in ipairs(SortedItems(category)) do
                local itemName = (type(item.link) == "string" and item.link:match("%[(.-)%]")) or item.name or "?"
                list[#list + 1] = {
                    id = item.id, name = itemName, quality = item.quality,
                    count = item.count, value = math.floor(item.value + 0.5),
                    vendorValue = math.floor((item.vendorValue or 0) + 0.5),
                    source = item.source,
                }
            end
            entry.items[category] = list
        end
    end
    table.insert(db.history, entry)
    while #db.history > MAX_HISTORY do table.remove(db.history, 1) end
end

local function Reset()
    if running then
        db.elapsed = Elapsed()
        running = false
    end
    afkPaused = false
    sessionGen = sessionGen + 1
    Archive()
    db.elapsed = 0
    db.session = NewSession()
    for _, category in ipairs(AllKnownCategories()) do
        db.gold[category], db.coin[category] = 0, 0
        if db.items[category] then wipe(db.items[category]) else db.items[category] = {} end
    end
    SyncHudUpdater()
    Refresh()
end

-- Reload an archived session back into the live session so farmers can continue a named farm.
function ns.ResumeArchivedSession(sessionId)
    if not db or type(db.history) ~= "table" then return false end
    local entry, idx = ns.FindHistorySession(sessionId)
    if not entry or not idx then return false end
    -- Archive any active session first without losing it.
    if HasSession() then
        if running then
            db.elapsed = Elapsed()
            running = false
        end
        Archive()
        -- Re-locate after Archive() in case history was trimmed.
        entry, idx = ns.FindHistorySession(sessionId)
        if not entry or not idx then return false end
    end
    table.remove(db.history, idx)
    sessionGen = sessionGen + 1
    db.elapsed = tonumber(entry.elapsed) or 0
    db.session = NewSession()
    db.session.name = entry.name
    db.session.category = entry.category
    db.session.started = entry.started or time()
    db.session.lastActive = time()
    db.session.zones = ShallowCopyMap(entry.zones) or {}
    db.session.chars = ShallowCopyMap(entry.chars) or {}
    db.session.samples = type(entry.samples) == "table" and entry.samples or {}
    db.session.xp = tonumber(entry.xp) or 0
    db.session.xpSources = ShallowCopyMap(entry.xpSources) or {}
    db.session.levels = tonumber(entry.levels) or 0
    db.session.honor = tonumber(entry.honor) or 0
    db.session.honorSources = ShallowCopyMap(entry.honorSources) or {}
    db.session.hk = tonumber(entry.hk) or 0
    db.session.rep = tonumber(entry.rep) or 0
    db.session.repFactions = ShallowCopyMap(entry.repFactions) or {}
    db.session.expenses = tonumber(entry.expenses) or 0
    db.session.expenseByKind = ShallowCopyMap(entry.expenseByKind) or {}

    for _, category in ipairs(AllKnownCategories()) do
        db.gold[category] = (entry.gold and entry.gold[category]) or 0
        db.coin[category] = (entry.coin and entry.coin[category]) or 0
        db.items[category] = {}
        for _, it in ipairs((entry.items and entry.items[category]) or {}) do
            local key = it.id or it.name
            if key then
                db.items[category][key] = {
                    id = it.id, name = it.name, quality = it.quality,
                    count = it.count or 1, value = it.value or 0,
                    vendorValue = it.vendorValue or 0, source = it.source,
                }
            end
        end
    end
    Start()
    local label = entry.name or ("#" .. tostring(entry.id or sessionId))
    Print(L.sessionResumed:format(label))
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
    return true
end

StaticPopupDialogs["GOLDPERHOUR_RESET"] = {
    text = L.resetConfirm,
    button1 = YES,
    button2 = NO,
    OnAccept = Reset,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["GOLDPERHOUR_RESET_GLOBAL"] = {
    text = L.resetGlobalConfirm,
    button1 = YES,
    button2 = NO,
    OnAccept = function()
        if ns.Metrics then ns.Metrics.ResetGlobal() end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["GOLDPERHOUR_RENAME_SESSION"] = {
    text = L.renameSessionPrompt,
    button1 = ACCEPT or OKAY or "Save",
    button2 = CANCEL or NO,
    hasEditBox = true,
    maxLetters = 80,
    OnShow = function(self, data)
        local eb = self.editBox or self.EditBox
        if eb then
            eb:SetText((data and data.name) or "")
            eb:SetFocus()
            if eb.HighlightText then eb:HighlightText() end
        end
    end,
    OnAccept = function(self, data)
        local eb = self.editBox or self.EditBox
        local text = eb and eb:GetText() or ""
        if data then
            ns.EditSession(data, text, nil, true, false)
        end
    end,
    EditBoxOnEnterPressed = function(self)
        local parent = self:GetParent()
        if parent and parent.button1 and parent.button1.Click then
            parent.button1:Click()
        elseif parent and parent.Hide then
            parent:Hide()
        end
    end,
    EditBoxOnEscapePressed = function(self)
        local parent = self:GetParent()
        if parent and parent.Hide then parent:Hide() end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["GOLDPERHOUR_DELETE_SESSION"] = {
    text = L.deleteSessionConfirm,
    button1 = YES,
    button2 = NO,
    OnAccept = function(_, data)
        if data and data.id then
            ns.DeleteHistorySession(data.id, data.started or data.archived)
        end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["GOLDPERHOUR_CLEAR_TRACKER"] = {
    text = L.trackerClearConfirm,
    button1 = YES,
    button2 = NO,
    OnAccept = function()
        if ns.LootTracker then ns.LootTracker.ClearLive() end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

---------------------------------------------------------------------------
-- Crediting (always-on ledger + optional live session)
---------------------------------------------------------------------------
local function CreditSessionMoney(category, copper)
    if not running then return end
    ns.EnsureCategory(db, category)
    db.coin[category] = (db.coin[category] or 0) + copper
    db.gold[category] = (db.gold[category] or 0) + copper
    local zone, char = Where()
    Attribute(zone, char, copper)
    Refresh()
end

local function CreditSessionItem(category, id, link, quality, quantity, value, vendorValue, source, zone, forceCredit)
    if not running and not forceCredit then return end
    ns.EnsureCategory(db, category)
    local _, char = Where()
    local entry = db.items[category][id]
    if not entry then
        entry = { id = id, link = link, count = 0, value = 0, vendorValue = 0, source = source }
        db.items[category][id] = entry
    end
    entry.quality = quality
    entry.count = entry.count + quantity
    entry.value = entry.value + value
    entry.vendorValue = (entry.vendorValue or 0) + vendorValue
    entry.source = source
    db.gold[category] = (db.gold[category] or 0) + value
    Attribute(zone, char, value)
    Refresh()
end

local function HandleLootItem(category, link, quantity, creditSession, sources, isFromItem)
    local item = Item:CreateFromItemLink(link)
    if item:IsItemEmpty() then return end
    local zone = Where()
    local charKey = ns.CharKey()
    local capturedGen = sessionGen
    item:ContinueOnItemLoad(function()
        local id = item:GetItemID()
        local name = link:match("%[(.-)%]")
        local unit, vendorUnit, quality, source = ns.ItemValue(link)
        local value = unit * quantity
        local vendorValue = vendorUnit * quantity
        ns.Ledger.RecordLootItem(category, id, link, name, quality, quantity, value, vendorValue, source, zone, charKey)
        if ns.LootTracker and sources and #sources > 0 then
            ns.LootTracker.RecordItemSources(sources, category, isFromItem, id, name, quality, quantity, unit, vendorUnit, zone)
        end
        if creditSession and capturedGen == sessionGen then
            CreditSessionItem(category, id, link, quality, quantity, value, vendorValue, source, zone, true)
        else
            Refresh()
        end
    end)
end

local function AddWindowSources(target, seen, sources)
    for _, s in ipairs(sources or {}) do
        if s.guid and not seen[s.guid] then
            seen[s.guid] = true
            target[#target + 1] = { guid = s.guid, qty = 1 }
        end
    end
end

-- LOOT_READY and LOOT_OPENED both land here and may repeat, so this must be idempotent.
local function SnapshotLoot(isFromItem)
    local slotCount = GetNumLootItems()
    if not loot.open then
        loot.open = true
        loot.anyCleared = false
        loot.isFromItem = isFromItem and true or false
        wipe(loot.slots)
        wipe(loot.moneySlots)
        wipe(loot.windowSources)
        if not running and Setting("autoStart") then Start() end
        loot.category = ns.ClassifyLoot(slotCount, isFromItem)
        if debug then
            Print("loot:", loot.category, "slots:", slotCount, "fromItem:", tostring(isFromItem), "source:", (GetLootSourceInfo(1)))
        end
    elseif isFromItem and not loot.anyCleared then
        -- LOOT_OPENED carries isFromItem=true after LOOT_READY; refine before any slot is cleared.
        loot.isFromItem = true
        loot.category = ns.ClassifyLoot(slotCount, true)
    end
    local seenWindow = {}
    for _, ws in ipairs(loot.windowSources) do
        if ws.guid then seenWindow[ws.guid] = true end
    end
    for slot = 1, slotCount do
        local slotType = GetLootSlotType(slot)
        local sources = ns.LootTracker and ns.LootTracker.ReadSlotSources(slot) or {}
        AddWindowSources(loot.windowSources, seenWindow, sources)
        if not loot.slots[slot] and slotType == SLOT_ITEM then
            local link = GetLootSlotLink(slot)
            local _, _, quantity = GetLootSlotInfo(slot)
            if link and not IsSecret(link) then
                local qty = (not IsSecret(quantity) and type(quantity) == "number" and quantity > 0) and quantity or 1
                loot.slots[slot] = { link = link, quantity = qty, sources = sources }
            end
        elseif not loot.moneySlots[slot] and slotType == SLOT_MONEY then
            local _, coinText = GetLootSlotInfo(slot)
            local copper = ns.Ledger and ns.Ledger.ParseMoneyText and ns.Ledger.ParseMoneyText(coinText) or 0
            if copper > 0 then
                loot.moneySlots[slot] = { copper = copper, sources = sources }
            end
        end
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local handlers = {}

function handlers.ADDON_LOADED(name)
    if name ~= ADDON then return end
    frame:UnregisterEvent("ADDON_LOADED")

    GoldPerHourDB = GoldPerHourDB or {}
    db = GoldPerHourDB
    ns.db = db
    db.elapsed = db.elapsed or 0
    db.herbSpells = db.herbSpells or {}
    db.miningSpells = db.miningSpells or {}
    db.itemOverrides = db.itemOverrides or {}
    db.gold, db.coin, db.items = db.gold or {}, db.coin or {}, db.items or {}
    for _, category in ipairs(CATEGORIES) do
        db.gold[category] = db.gold[category] or 0
        db.coin[category] = db.coin[category] or 0
        db.items[category] = db.items[category] or {}
    end
    db.settings = db.settings or {}
    db.history = db.history or {}
    EnsureHistoryIds()
    db.session = db.session or NewSession()
    db.session.zones = db.session.zones or {}
    db.session.chars = db.session.chars or {}
    db.session.samples = db.session.samples or {}
    db.session.xp = db.session.xp or 0
    db.session.xpSources = db.session.xpSources or {}
    db.session.levels = db.session.levels or 0
    db.session.honor = db.session.honor or 0
    db.session.honorSources = db.session.honorSources or {}
    db.session.hk = db.session.hk or 0
    db.session.rep = db.session.rep or 0
    db.session.repFactions = db.session.repFactions or {}
    db.session.expenses = db.session.expenses or 0
    db.session.expenseByKind = db.session.expenseByKind or {}
    db.version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version") or nil

    ns.Wealth.Init(db)
    ns.Ledger.Init(db)
    if ns.LootTracker then ns.LootTracker.Init(db) end
    if ns.Metrics then ns.Metrics.Init(db) end
    ns.Stats.Init(db)
    if ns.LootTrackerUI then ns.LootTrackerUI.Init(db) end

    -- Apply saved language override (updates title, bars, reset popup, and dashboard).
    ns.ApplyLanguage()

    frame:SetScale(Setting("scale"))
    frame:ClearAllPoints()
    if db.pos then
        frame:SetPoint(db.pos[1], UIParent, db.pos[2], db.pos[3], db.pos[4])
    else
        frame:SetPoint("CENTER", UIParent, "CENTER", 0, 200)
    end
    frame:SetShown(not db.hidden)
    ApplyHudTheme()
    if SyncTitleBarVisibility then SyncTitleBarVisibility() end
    if SyncMinimapButton then SyncMinimapButton() end
    Refresh()
end

function handlers.PLAYER_LOGIN()
    lastMoney = GetMoney()
end

-- Requests from the desktop app (AppRequest.lua in this folder, read by the client on /reload).
local function ApplySettings(s)
    for key, default in pairs(DEFAULTS) do
        local value = s[key]
        if value ~= nil and type(value) == type(default) then db.settings[key] = value end
    end
    db.settings.scale = math.min(2, math.max(0.5, Setting("scale")))
    db.settings.tooltipItems = math.min(30, math.max(1, math.floor(Setting("tooltipItems"))))
    if not (ns.VALID_PRICE_SOURCES and ns.VALID_PRICE_SOURCES[db.settings.priceSource]) then
        db.settings.priceSource = "auto"
    end
    if db.settings.idlePauseMinutes ~= nil then
        db.settings.idlePauseMinutes = math.min(60, math.max(0, math.floor(db.settings.idlePauseMinutes)))
    end
    if db.settings.language ~= "en" and db.settings.language ~= "de" then db.settings.language = "auto" end
    if db.settings.hudMetric ~= "xp" and db.settings.hudMetric ~= "honor" and db.settings.hudMetric ~= "rep" then
        db.settings.hudMetric = "gold"
    end
    if db.settings.ahMinValue ~= nil then
        db.settings.ahMinValue = math.max(0, math.floor(db.settings.ahMinValue))
    end
    if db.settings.wealthInterval ~= nil then
        db.settings.wealthInterval = math.min(3600, math.max(60, math.floor(db.settings.wealthInterval)))
    end
    if db.settings.minDropQuality ~= nil then
        db.settings.minDropQuality = math.min(5, math.max(0, math.floor(db.settings.minDropQuality)))
    end
    if db.settings.minDropValue ~= nil then
        db.settings.minDropValue = math.max(0, math.floor(db.settings.minDropValue))
    end
    if type(s.herbSpells) == "table" then
        wipe(db.herbSpells)
        for _, id in ipairs(s.herbSpells) do
            if tonumber(id) then db.herbSpells[tonumber(id)] = true end
        end
    end
    if type(s.miningSpells) == "table" then
        wipe(db.miningSpells)
        for _, id in ipairs(s.miningSpells) do
            if tonumber(id) then db.miningSpells[tonumber(id)] = true end
        end
    end
    ApplyHudScale(Setting("scale"))
    if s.language ~= nil then
        ns.ApplyLanguage()
    end
    if s.shown ~= nil then
        db.hidden = not s.shown or nil
        frame:SetShown(s.shown and true or false)
        if not s.shown and filterMenu then filterMenu:Close() end
    end
    if ns.Metrics then ns.Metrics.SyncGlobalTracking() end
    SyncHudUpdater()
end

local ACTIONS = {
    start = function() Start() end,
    stop = function() Stop() end,
    reset = function() Reset() end,
    resetglobal = function() if ns.Metrics then ns.Metrics.ResetGlobal() end end,
    editsession = function(r)
        local target
        if r.sessionId == 0 or r.sessionId == "current" then
            target = "current"
        else
            target = ns.FindHistorySession(r.sessionId, r.sessionStarted)
        end
        if not target then error("session not found") end
        ns.EditSession(target, r.name, r.category, r.name ~= nil, r.category ~= nil)
    end,
    deletesession = function(r)
        if not ns.DeleteHistorySession(r.sessionId, r.sessionStarted) then
            error("session not found")
        end
    end,
}

local function RunAppRequest()
    local r = GoldPerHour_AppRequest
    if type(r) ~= "table" or type(r.id) ~= "number" or r.id <= (db.lastRequestId or 0) then return false end
    db.lastRequestId = r.id
    local result = { id = r.id, action = r.action, done = time() }
    local handledAction = false
    local ok, err = pcall(function()
        if type(r.settings) == "table" then
            ApplySettings(r.settings)
            result.settings = true
            Print(L.applied)
        end
        if r.action ~= nil then
            local fn = ACTIONS[r.action]
            if not fn then error("unknown action " .. tostring(r.action)) end
            fn(r)
            handledAction = true
        end
    end)
    if not ok then result.error = tostring(err) end
    db.lastRequest = result
    Refresh()
    return handledAction
end

local entered = false
function handlers.PLAYER_ENTERING_WORLD(_, isReloadingUi)
    ns.Ledger.CheckInstance()
    if entered then
        if ns.Metrics then ns.Metrics.OnEnteringWorld() end
        return
    end -- fires again on every loading screen
    entered = true
    lastMoney = GetMoney()
    ns.Wealth.Record("login")
    if ns.Metrics then ns.Metrics.OnEnteringWorld() end
    local shouldResume = isReloadingUi and db.resume
    db.resume = nil
    local requestActed = RunAppRequest()
    if shouldResume and not requestActed and not running and Setting("resumeAfterReload") then
        Start()
        Print(L.resumed)
    end
    SyncHudUpdater()
    Refresh()
end

function handlers.ZONE_CHANGED_NEW_AREA()
    ns.Ledger.CheckInstance()
end

function handlers.PLAYER_LOGOUT()
    -- GetTime() does not survive a logout, so the session pauses. On /reload it continues (resumeAfterReload).
    -- Do NOT call GetMoney() here: WoW Forever tears down character money before PLAYER_LOGOUT.
    if ns.Capture then ns.Capture.Stop() end
    ns.Wealth.FlushPending()
    if ns.Metrics then ns.Metrics.StopGlobal() end
    db.resume = running or nil
    Stop()
    db.updated = time()
end

local function HandleSpellCast(unit, spellID)
    if unit ~= "player" then return end
    local kind = ns.OnSpellCast(spellID, db)
    if debug and not IsSecret(spellID) then
        Print("cast:", spellID, C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID), kind and ("(" .. kind .. ")") or "")
    end
end

function handlers.UNIT_SPELLCAST_SENT(unit, _, _, spellID)
    if unit == "player" then MarkActivity() end
    HandleSpellCast(unit, spellID)
end

function handlers.UNIT_SPELLCAST_SUCCEEDED(unit, _, spellID)
    HandleSpellCast(unit, spellID)
end

function handlers.UNIT_SPELLCAST_FAILED(unit, _, spellID)
    if unit == "player" then ns.OnSpellCastFailed(spellID, db) end
end

function handlers.UNIT_SPELLCAST_INTERRUPTED(unit, _, spellID)
    if unit == "player" then ns.OnSpellCastFailed(spellID, db) end
end

function handlers.PLAYER_FLAGS_CHANGED(unit)
    if unit ~= "player" or not db or not Setting("afkAutoPause") then return end
    local isAfk = UnitIsAFK and UnitIsAFK("player")
    if ns.IsSecret(isAfk) then return end
    if isAfk and running then
        Stop(true)
        Print(L.afkPaused)
    elseif not isAfk and afkPaused and not running then
        afkPaused = false
        Start()
        Print(L.afkResumed)
    end
end

function handlers.LOOT_READY()
    MarkActivity()
    SnapshotLoot(false)
end

function handlers.LOOT_OPENED(_, isFromItem)
    MarkActivity()
    SnapshotLoot(isFromItem)
end

function handlers.LOOT_SLOT_CLEARED(slot)
    MarkActivity()
    local entry = loot.slots[slot]
    if entry then
        loot.slots[slot] = nil
        loot.anyCleared = true
        HandleLootItem(loot.category or ns.WorldCategory(), entry.link, entry.quantity, running, entry.sources, loot.isFromItem)
        return
    end
    local moneyEntry = loot.moneySlots[slot]
    if moneyEntry then
        loot.moneySlots[slot] = nil
        loot.anyCleared = true
        if ns.LootTracker then
            ns.LootTracker.RecordSlotMoney(moneyEntry.sources, moneyEntry.copper, loot.category or ns.WorldCategory(), loot.isFromItem, Where())
        end
    end
end

function handlers.PLAYER_TARGET_CHANGED()
    if ns.LootTracker then ns.LootTracker.ObserveUnit("target") end
end

function handlers.UPDATE_MOUSEOVER_UNIT()
    if ns.LootTracker then ns.LootTracker.ObserveMouseover() end
end

function handlers.NAME_PLATE_UNIT_ADDED(unit)
    if ns.LootTracker then ns.LootTracker.ObserveUnit(unit) end
end

function handlers.PLAYER_SOFT_INTERACT_CHANGED()
    if ns.LootTracker then ns.LootTracker.ObserveUnit("softinteract") end
end

function handlers.PARTY_KILL(_, targetGUID)
    if ns.LootTracker then ns.LootTracker.OnUnitEventGuid(targetGUID) end
end

function handlers.UNIT_DIED(unitGUID)
    if ns.LootTracker then ns.LootTracker.OnUnitEventGuid(unitGUID) end
end

function handlers.LOOT_CLOSED()
    -- Slots are wiped on the next open, so a late LOOT_SLOT_CLEARED still counts.
    loot.open = false
    loot.moneyUntil = GetTime() + MONEY_GRACE
    ns.ClearGatherCast()
end

function handlers.LOOT_ITEM_ROLL_WON(itemLink, rollQuantity)
    ns.Ledger.OnLootRollWon(itemLink, rollQuantity, CreditSessionItem)
end

function handlers.CHAT_MSG_MONEY(text)
    ns.Ledger.OnChatMsgMoney(text, loot, CreditSessionMoney)
end

function handlers.PLAYER_MONEY()
    local money = GetMoney()
    if type(money) ~= "number" or IsSecret(money) then return end
    local delta = lastMoney and (money - lastMoney) or 0
    lastMoney = money
    if delta ~= 0 then
        ns.Ledger.OnPlayerMoney(delta, loot, CreditSessionMoney)
        ns.Wealth.OnMoneyChanged()
        Refresh()
    end
end

function handlers.ACCOUNT_MONEY()
    ns.Wealth.OnAccountMoney()
    Refresh()
end

function handlers.QUEST_TURNED_IN(questID, xpReward, moneyReward)
    ns.Ledger.OnQuestTurnedIn(questID, xpReward, moneyReward)
    if ns.Metrics then ns.Metrics.OnQuestTurnedIn(questID, xpReward) end
end

function handlers.PLAYER_XP_UPDATE() if ns.Metrics then ns.Metrics.OnXPUpdate() end end
function handlers.PLAYER_LEVEL_UP() if ns.Metrics then ns.Metrics.OnXPUpdate() end end
function handlers.UPDATE_EXHAUSTION() if ns.Metrics then ns.Metrics.OnExhaustionUpdate() end end
function handlers.CHAT_MSG_COMBAT_XP_GAIN(text) if ns.Metrics then ns.Metrics.OnChatMsgXP(text) end end
function handlers.CURRENCY_DISPLAY_UPDATE(currencyType, quantity, quantityChange)
    if ns.Metrics then ns.Metrics.OnCurrencyUpdate(currencyType, quantity, quantityChange) end
end
function handlers.CHAT_MSG_COMBAT_HONOR_GAIN(text) if ns.Metrics then ns.Metrics.OnChatMsgHonor(text) end end
function handlers.HONOR_XP_UPDATE() if ns.Metrics then ns.Metrics.OnHonorXPUpdate() end end
function handlers.UPDATE_FACTION() if ns.Metrics then ns.Metrics.OnFactionUpdate() end end
function handlers.FACTION_STANDING_CHANGED(factionID) if ns.Metrics then ns.Metrics.OnFactionUpdate(factionID) end end
function handlers.MAJOR_FACTION_RENOWN_LEVEL_CHANGED() if ns.Metrics then ns.Metrics.OnFactionUpdate() end end
function handlers.CHAT_MSG_COMBAT_FACTION_CHANGE(text) if ns.Metrics then ns.Metrics.OnChatMsgFaction(text) end end

function handlers.MERCHANT_SHOW() ns.Ledger.SetContext("merchant", true) end
function handlers.MERCHANT_CLOSED() ns.Ledger.SetContext("merchant", false) end
function handlers.MAIL_SHOW() ns.Ledger.SetContext("mail", true) end
function handlers.MAIL_CLOSED() ns.Ledger.SetContext("mail", false) end
function handlers.MAIL_INBOX_UPDATE() ns.Ledger.ScanPendingInbox() end
function handlers.AUCTION_HOUSE_SHOW() ns.Ledger.SetContext("ah", true) end
function handlers.AUCTION_HOUSE_CLOSED() ns.Ledger.SetContext("ah", false) end
function handlers.AUCTION_HOUSE_AUCTION_CREATED() ns.Ledger.OnAuctionCreated() end
function handlers.OWNED_AUCTIONS_UPDATED() ns.Ledger.ScanOwnedAuctions() end
function handlers.TAXIMAP_OPENED() ns.Ledger.SetContext("taxi", true) end
function handlers.TAXIMAP_CLOSED() ns.Ledger.SetContext("taxi", false) end
function handlers.TRAINER_SHOW() ns.Ledger.SetContext("trainer", true) end
function handlers.TRAINER_CLOSED() ns.Ledger.SetContext("trainer", false) end
function handlers.TRADE_SHOW() ns.Ledger.SetContext("trade", true) end
function handlers.TRADE_CLOSED() ns.Ledger.SetContext("trade", false) end
function handlers.PLAYER_INTERACTION_MANAGER_FRAME_SHOW(itype) ns.Ledger.OnPlayerInteraction(itype, true) end
function handlers.PLAYER_INTERACTION_MANAGER_FRAME_HIDE(itype) ns.Ledger.OnPlayerInteraction(itype, false) end
function handlers.SCREENSHOT_SUCCEEDED() if ns.Capture then ns.Capture.OnScreenshot(true) end end
function handlers.SCREENSHOT_FAILED() if ns.Capture then ns.Capture.OnScreenshot(false) end end
function handlers.GLOBAL_MOUSE_DOWN()
    if filterMenu and filterMenu:IsShown() and filterMenu.IsMouseOver and eyeButton.IsMouseOver then
        if not filterMenu:IsMouseOver() and not eyeButton:IsMouseOver() then
            filterMenu:Close()
        end
    end
end

frame:SetScript("OnEvent", function(_, event, ...)
    local fn = handlers[event]
    if fn then fn(...) end
end)
for event in pairs(handlers) do
    if event ~= "GLOBAL_MOUSE_DOWN" then
        pcall(frame.RegisterEvent, frame, event)
    end
end

---------------------------------------------------------------------------
-- Interaction
---------------------------------------------------------------------------
StartMoving = function()
    if Setting("hudLocked") then return end
    frame:StartMoving()
end

local titleButtons = { eyeButton, trackerButton, statsButton, toggleButton, resetButton, closeButton }
local hudHovered = false
SyncTitleBarVisibility = function()
    local hide = Setting("hudAutoHideBar") and not hudHovered and not (filterMenu and filterMenu:IsShown())
    local alpha = hide and 0 or 1
    for _, b in ipairs(titleButtons) do
        if b.SetAlpha then b:SetAlpha(alpha) end
        if b.EnableMouse then b:EnableMouse(not hide) end
    end
end

local function SetHudHovered(on)
    hudHovered = on and true or false
    SyncTitleBarVisibility()
end

StopMoving = function()
    frame:StopMovingOrSizing()
    local point, _, relativePoint, x, y = frame:GetPoint()
    if point then
        db.pos = { point, relativePoint, x, y }
    end
    if filterMenu and filterMenu:IsShown() then filterMenu:Position() end
end

HideTooltip = function()
    tooltip.owner, tooltip.category, tooltip.metric = nil, nil, nil
    GameTooltip:Hide()
end

headlineButton:SetScript("OnDragStart", StartMoving)
headlineButton:SetScript("OnDragStop", StopMoving)
headlineButton:SetScript("OnClick", function(_, button)
    if button == "RightButton" then
        ns.Stats.ShowSessionRates(Setting("hudMetric"))
        return
    end
    local cur = Setting("hudMetric")
    local idx = 1
    for i, m in ipairs(HUD_METRICS) do
        if m == cur then idx = i break end
    end
    db.settings.hudMetric = HUD_METRICS[(idx % #HUD_METRICS) + 1]
    Refresh()
end)
headlineButton:SetScript("OnEnter", function(self)
    local m = Setting("hudMetric")
    ShowTooltip(self, nil, m ~= "gold" and m or nil)
end)
headlineButton:SetScript("OnLeave", HideTooltip)

frame:SetScript("OnDragStart", StartMoving)
frame:SetScript("OnDragStop", StopMoving)
frame:SetScript("OnMouseUp", function(_, button)
    if button == "RightButton" then ns.Stats.Toggle() end
end)
frame:SetScript("OnEnter", function(self)
    SetHudHovered(true)
    ShowTooltip(self)
end)
frame:SetScript("OnLeave", function()
    SetHudHovered(false)
    HideTooltip()
end)
for _, b in ipairs(titleButtons) do
    b:HookScript("OnEnter", function() SetHudHovered(true) end)
    b:HookScript("OnLeave", function() SetHudHovered(false) end)
end

-- Periodic ticker (runs even while the window is hidden): session curve, AFK/idle auto-pause, global tracking, wealth & zone time.
local zoneTickAccum = 0
C_Timer.NewTicker(5, function()
    if running then
        if Setting("afkAutoPause") then
            local isAfk = UnitIsAFK and UnitIsAFK("player")
            local idleMins = tonumber(Setting("idlePauseMinutes")) or 0
            local idleExceeded = idleMins > 0 and lastActivityAt > 0 and ((GetTime() - lastActivityAt) >= (idleMins * 60))
            if (not ns.IsSecret(isAfk) and isAfk) or idleExceeded then
                Stop(true)
                Print(L.afkPaused)
            end
        end
    end
    if running then
        local elapsed = Elapsed()
        if elapsed >= nextSample then
            Sample()
            nextSample = (math.floor(elapsed / SAMPLE_EVERY) + 1) * SAMPLE_EVERY
        end
    end
    if ns.Metrics then ns.Metrics.OnTicker(5) end
    ns.Wealth.OnTicker()
    zoneTickAccum = zoneTickAccum + 5
    if zoneTickAccum >= 60 then
        ns.Ledger.TickZone(zoneTickAccum)
        zoneTickAccum = 0
    end
end)

closeButton:SetScript("OnClick", function()
    GameTooltip:Hide()
    SetVisible(false)
end)
closeButton:SetScript("OnEnter", function(self)
    ButtonTooltip(self, L.close, L.closeTip, "/gph hide")
end)
closeButton:SetScript("OnLeave", HideTooltip)

toggleButton:SetScript("OnClick", function(self)
    if running then Stop() else Start() end
    if GameTooltip:IsOwned(self) then ToggleTooltip(self) end
end)
toggleButton:SetScript("OnEnter", ToggleTooltip)
toggleButton:SetScript("OnLeave", HideTooltip)

resetButton:SetScript("OnClick", function()
    if HasSession() then
        StaticPopup_Show("GOLDPERHOUR_RESET")
    end
end)
resetButton:SetScript("OnEnter", function(self)
    ButtonTooltip(self, L.reset, L.resetTip, "/gph reset")
end)
resetButton:SetScript("OnLeave", HideTooltip)

statsButton:SetScript("OnClick", function()
    ns.Stats.Toggle()
end)
statsButton:SetScript("OnEnter", function(self)
    ButtonTooltip(self, L.stats, L.statsTip, "/gph stats")
end)
statsButton:SetScript("OnLeave", HideTooltip)

trackerButton:SetScript("OnClick", function()
    if ns.LootTrackerUI then ns.LootTrackerUI.Toggle() end
end)
trackerButton:SetScript("OnEnter", function(self)
    ButtonTooltip(self, L.trackerTitle, L.trackerTip, "/gph tracker")
end)
trackerButton:SetScript("OnLeave", HideTooltip)

eyeButton:SetScript("OnClick", function()
    GameTooltip:Hide()
    filterMenu:Toggle()
end)
eyeButton:SetScript("OnEnter", function(self)
    ButtonTooltip(self, L.hudDisplay, L.hudDisplayTip)
end)
eyeButton:SetScript("OnLeave", HideTooltip)

function GoldPerHour_OnAddonCompartmentClick(_, button)
    if button == "RightButton" then
        ns.Stats.Toggle()
    else
        SetVisible(not frame:IsShown())
    end
end

function GoldPerHour_OnAddonCompartmentEnter(_, menuButton)
    if not db then return end
    GameTooltip:SetOwner(menuButton or UIParent, "ANCHOR_LEFT")
    GameTooltip:SetText("GoldPerHour", 1, 0.82, 0)
    local total = TotalGold()
    local elapsed = Elapsed()
    if elapsed >= WARMUP then
        GameTooltip:AddDoubleLine(L.title, Money(PerHour(total)), 0.85, 0.85, 0.85, 1, 1, 1)
    elseif HasSession(total) then
        GameTooltip:AddDoubleLine(L.session, Money(total), 0.85, 0.85, 0.85, 1, 1, 1)
    end
    local todayLoot = ns.Ledger.TodayTotals()
    GameTooltip:AddDoubleLine(L.today, Money(todayLoot), 0.85, 0.85, 0.85, 1, 1, 1)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L.compartmentHint, 0.65, 0.65, 0.65)
    GameTooltip:Show()
end

function GoldPerHour_OnAddonCompartmentLeave()
    GameTooltip:Hide()
end

---------------------------------------------------------------------------
-- Optional Draggable Minimap Button & LibDataBroker-1.1 (LDB) Feed
---------------------------------------------------------------------------
local minimapBtn
local ldbObj

local function PlaceMinimapButton(btn, angle)
    if not btn or not Minimap then return end
    local rad = math.rad(angle or 210)
    local r = ((Minimap.GetWidth and Minimap:GetWidth()) or 140) / 2 + 6
    btn:ClearAllPoints()
    btn:SetPoint("CENTER", Minimap, "CENTER", math.cos(rad) * r, math.sin(rad) * r)
end

local function EnsureMinimapButton()
    if minimapBtn or not Minimap then return minimapBtn end
    local b = CreateFrame("Button", "GoldPerHourMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")

    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(20, 20)
    bg:SetPoint("CENTER")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER")
    icon:SetTexture(ADDON_ICON)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    local dragging = false
    b:SetScript("OnDragStart", function(self)
        dragging = true
        self:SetScript("OnUpdate", function()
            if not dragging or not Minimap or not Minimap.GetCenter or not GetCursorPosition then return end
            local mx, my = Minimap:GetCenter()
            local scale = (Minimap.GetEffectiveScale and Minimap:GetEffectiveScale()) or 1
            local cx, cy = GetCursorPosition()
            if mx and my and cx and cy then
                local angle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
                if db then db.minimapAngle = angle end
                PlaceMinimapButton(self, angle)
            end
        end)
    end)
    b:SetScript("OnDragStop", function(self)
        dragging = false
        self:SetScript("OnUpdate", nil)
    end)
    b:SetScript("OnHide", function(self)
        dragging = false
        self:SetScript("OnUpdate", nil)
    end)
    b:SetScript("OnClick", function(_, button)
        if button == "RightButton" then
            if IsShiftKeyDown and IsShiftKeyDown() then
                if running then Stop() else Start() end
            else
                ns.Stats.Toggle()
            end
        else
            SetVisible(not frame:IsShown())
        end
    end)
    b:SetScript("OnEnter", function(self)
        GoldPerHour_OnAddonCompartmentEnter(nil, self)
        GameTooltip:AddLine(L.minimapShiftRight, 0.65, 0.65, 0.65)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function()
        if GameTooltip:IsOwned(b) then GameTooltip:Hide() end
    end)
    minimapBtn = b
    ns.ui.minimapButton = b
    return b
end

SyncMinimapButton = function()
    if not db then return end
    if Setting("minimapButton") then
        local b = EnsureMinimapButton()
        if b then
            PlaceMinimapButton(b, db.minimapAngle or 210)
            b:Show()
        end
    elseif minimapBtn then
        minimapBtn:Hide()
    end
end

local function InitLDB()
    if ldbObj or type(LibStub) ~= "function" then return end
    local ok, ldb = pcall(LibStub, "LibDataBroker-1.1", true)
    if not ok or type(ldb) ~= "table" or type(ldb.NewDataObject) ~= "function" then return end
    ldbObj = ldb:NewDataObject("GoldPerHour", {
        type = "data source",
        text = "GoldPerHour",
        label = "GoldPerHour",
        icon = ADDON_ICON,
        OnClick = function(_, button)
            if button == "RightButton" then
                ns.Stats.Toggle()
            else
                SetVisible(not frame:IsShown())
            end
        end,
        OnTooltipShow = function(tt)
            if not tt or not db then return end
            tt:AddLine("GoldPerHour", 1, 0.82, 0)
            local total = TotalGold()
            local elapsed = Elapsed()
            if elapsed >= WARMUP then
                tt:AddDoubleLine(L.title, Money(PerHour(total)), 0.85, 0.85, 0.85, 1, 1, 1)
            elseif HasSession(total) then
                tt:AddDoubleLine(L.session, Money(total), 0.85, 0.85, 0.85, 1, 1, 1)
            end
            local todayLoot = ns.Ledger.TodayTotals()
            tt:AddDoubleLine(L.today, Money(todayLoot), 0.85, 0.85, 0.85, 1, 1, 1)
            tt:AddLine(" ")
            tt:AddLine(L.compartmentHint, 0.65, 0.65, 0.65)
        end,
    })
end

UpdateLDB = function(metric, viewElapsed, metricVal, metricFmt, metricSuffix, todayLoot)
    InitLDB()
    if not ldbObj then return end
    if viewElapsed and viewElapsed >= WARMUP and metricVal and metricFmt then
        ldbObj.text = metricFmt(metricVal / viewElapsed * 3600) .. (metricSuffix or "/h")
    else
        ldbObj.text = Money(todayLoot or 0)
    end
end

local function FormatAgeShort(sec)
    if type(sec) ~= "number" then return "?" end
    if sec < 3600 then return ("%dm"):format(math.floor(sec / 60)) end
    if sec < 86400 then return ("%dh"):format(math.floor(sec / 3600)) end
    return ("%dd"):format(math.floor(sec / 86400))
end

local function PositiveInt(str)
    local n = tonumber(str)
    if n and n > 0 and n == math.floor(n) then return n end
    return nil
end

-- Parses a price for /gph price: a bare number is gold ("5", "1.5"), or g/s/c parts ("5g 20s", "75s", "30c").
local function ParseGoldAmount(str)
    str = (str or ""):lower():gsub("%s+", "")
    if str == "" then return nil end
    local copper = tonumber(str)
    if copper then
        copper = copper * 10000
    else
        -- Only digits with a g/s/c suffix may remain once the parts are taken out.
        if str:gsub("[%d%.]+[gsc]", "") ~= "" then return nil end
        local g = tonumber(str:match("([%d%.]+)g")) or 0
        local s = tonumber(str:match("(%d+)s")) or 0
        local c = tonumber(str:match("(%d+)c")) or 0
        copper = g * 10000 + s * 100 + c
    end
    copper = math.floor(copper + 0.5)
    return copper > 0 and copper or nil
end

SLASH_GOLDPERHOUR1 = "/gph"
SLASH_GOLDPERHOUR2 = "/goldperhour"
SlashCmdList.GOLDPERHOUR = function(msg)
    local cmd, arg = msg:match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "" then
        SetVisible(not frame:IsShown())
    elseif cmd == "start" then
        Start()
    elseif cmd == "stop" then
        Stop()
    elseif cmd == "reset" or cmd == "finish" then
        Reset()
    elseif cmd == "name" then
        local target = HasSession() and "current" or (db.history and db.history[#db.history])
        if not target then
            Print(L.noSessionToEdit)
        else
            local newName = (arg == "" or arg:lower() == "clear") and "" or arg
            ns.EditSession(target, newName, nil, true, false)
            Print(newName == "" and L.sessionNameCleared or L.sessionNamed:format(newName))
        end
    elseif cmd == "cat" or cmd == "category" then
        local target = HasSession() and "current" or (db.history and db.history[#db.history])
        if not target then
            Print(L.noSessionToEdit)
        else
            local newCat = (arg == "" or arg:lower() == "clear" or arg:lower() == "none") and "" or arg:lower()
            ns.EditSession(target, nil, newCat, false, true)
            local lbl = (newCat ~= "" and (L["scat_" .. newCat] or newCat)) or L.scatNone
            Print(L.sessionCategorized:format(lbl))
        end
    elseif cmd == "resetglobal" then
        if ns.Metrics then
            ns.Metrics.ResetGlobal()
            Print(L.globalResetDone)
        end
    elseif cmd == "show" then
        SetVisible(true)
    elseif cmd == "hide" then
        SetVisible(false)
    elseif cmd == "lock" then
        db.settings.hudLocked = not Setting("hudLocked")
        Print(Setting("hudLocked") and L.hudLocked or L.hudUnlocked)
    elseif cmd == "stats" then
        ns.Stats.Toggle()
    elseif cmd == "rates" or cmd == "perhour" then
        ns.Stats.Show("rates")
    elseif cmd == "xp" or cmd == "honor" or cmd == "rep" then
        ns.Stats.Show("rates", cmd)
    elseif cmd == "metric" then
        local m = (arg or ""):lower()
        if m == "gold" or m == "xp" or m == "honor" or m == "rep" then
            db.settings.hudMetric = m
            Refresh()
        else
            Print(L.usage)
        end
    elseif cmd == "prices" or cmd == "sources" then
        local detected = ns.DetectedPriceSources and ns.DetectedPriceSources() or {}
        if #detected == 0 then
            Print(L.priceSourcesNone)
        else
            local names = {}
            for _, s in ipairs(detected) do names[#names + 1] = s.name end
            Print(L.priceSourcesActive:format(table.concat(names, ", ")))
        end
    elseif cmd == "overrides" then
        if (arg or ""):lower() == "clear" then
            db.itemOverrides = {}
            Print(L.overridesCleared)
            if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
        else
            local list = ns.ListItemOverrides and ns.ListItemOverrides() or {}
            Print(L.overridesCount:format(#list))
            for _, ov in ipairs(list) do
                local lbl = ov.mode == "ignore" and L.overrideIgnored
                    or ov.mode == "vendor" and L.overrideVendor
                    or L.overrideFixed:format(Money(ov.price or 0))
                Print("  #" .. tostring(ov.itemID) .. (ov.name and (" " .. ov.name) or "") .. ": " .. lbl)
            end
        end
    elseif cmd == "ignore" then
        local id = ns.ItemIDFromLink(arg) or PositiveInt(arg)
        if not id then
            Print(L.usage)
        else
            local cur = ns.GetItemOverride(id)
            if cur and cur.mode == "ignore" then
                ns.SetItemOverride(id, "clear")
                Print(L.overrideCleared:format(id))
            else
                ns.SetItemOverride(id, "ignore")
                Print(L.overrideSet:format(id, L.overrideIgnored))
            end
        end
    elseif cmd == "price" then
        local itemToken, rest = (arg or ""):match("^(|%x+|Hitem:[^|]+|h%[[^%]]+%]|h|r)%s*(.-)%s*$")
        if not itemToken then
            itemToken, rest = (arg or ""):match("^(%S+)%s*(.-)%s*$")
        end
        local id = ns.ItemIDFromLink(itemToken) or PositiveInt(itemToken)
        if not id then
            Print(L.usage)
        elseif rest == "" then
            local link = itemToken:find("item:") and itemToken or ("item:" .. tostring(id))
            local quotes = ns.GetAllPriceQuotes(link)
            local winner = ns.ResolvePriceQuotes(quotes)
            Print(L.priceCheckTitle:format(itemToken))
            for _, q in ipairs(quotes) do
                local lbl = (ns.PRICE_SOURCE_LABELS and ns.PRICE_SOURCE_LABELS[q.source]) or q.source
                Print("  " .. lbl .. ": " .. Money(q.price) .. " (" .. q.kind .. ", age=" .. FormatAgeShort(q.age) .. ")")
            end
            if winner then
                local wlbl = (ns.PRICE_SOURCE_LABELS and ns.PRICE_SOURCE_LABELS[winner.source]) or winner.source
                Print(L.priceCheckWinner:format(wlbl, Money(winner.price)))
            end
        elseif rest:lower() == "clear" or rest:lower() == "none" or rest:lower() == "reset" then
            ns.SetItemOverride(id, "clear")
            Print(L.overrideCleared:format(id))
        elseif rest:lower() == "vendor" then
            ns.SetItemOverride(id, "vendor")
            Print(L.overrideSet:format(id, L.overrideVendor))
        elseif rest:lower() == "ignore" then
            ns.SetItemOverride(id, "ignore")
            Print(L.overrideSet:format(id, L.overrideIgnored))
        elseif ParseGoldAmount(rest) then
            local copper = ParseGoldAmount(rest)
            ns.SetItemOverride(id, "fixed", copper)
            Print(L.overrideSet:format(id, L.overrideFixed:format(Money(copper))))
        else
            Print(L.usage)
        end
    elseif cmd == "lockouts" then
        local lo = ns.Ledger.GetLockoutStatus()
        local msgTxt = L.lockoutsHourly:format(lo.hourly, lo.hourlyLimit) .. " · " .. L.lockoutsDaily:format(lo.daily, lo.dailyLimit)
        if lo.nextHourIn > 0 then
            msgTxt = msgTxt .. " (" .. L.lockoutsNextFree:format(Clock(lo.nextHourIn)) .. ")"
        end
        Print(msgTxt)
    elseif cmd == "resume" and PositiveInt(arg) then
        if not ns.ResumeArchivedSession(PositiveInt(arg)) then
            Print(L.noSessionToEdit)
        end
    elseif cmd == "testalert" then
        ns.TestDropAlert()
    elseif cmd == "export" then
        if ns.Stats and ns.Stats.ExportCurrentCSV then
            ns.Stats.ExportCurrentCSV()
        end
    elseif cmd == "wealth" then
        ns.Stats.Show("wealth")
    elseif cmd == "ah" then
        ns.Stats.Show("ah")
    elseif cmd == "loot" then
        ns.Stats.Show("loot")
    elseif cmd == "mobs" then
        ns.Stats.Show("loot", "mobs")
    elseif cmd == "tracker" then
        local sub = (arg or ""):lower()
        if sub == "show" or sub == "open" then
            if ns.LootTrackerUI then ns.LootTrackerUI.Show() end
        elseif sub == "hide" or sub == "close" then
            if ns.LootTrackerUI then ns.LootTrackerUI.Hide() end
        elseif sub == "reset" or sub == "clear" then
            if ns.LootTracker then
                ns.LootTracker.ClearLive()
                Print(L.trackerCleared)
            end
        else
            if ns.LootTrackerUI then ns.LootTrackerUI.Toggle() end
        end
    elseif cmd == "history" or cmd == "sessions" then
        ns.Stats.Show("loot", "sessions")
    elseif cmd == "cashflow" then
        ns.Stats.Show("cashflow")
    elseif cmd == "settings" then
        ns.Stats.Show("settings")
    elseif cmd == "capture" then
        if ns.Capture then ns.Capture.Start(arg) end
    elseif cmd == "debug" then
        debug = not debug
        Print(debug and L.debugOn or L.debugOff)
    elseif cmd == "herbid" and PositiveInt(arg) then
        local id = PositiveInt(arg)
        db.herbSpells[id] = true
        Print(L.herbAdded:format(id))
    elseif cmd == "miningid" and PositiveInt(arg) then
        local id = PositiveInt(arg)
        db.miningSpells[id] = true
        Print(L.miningAdded:format(id))
    else
        Print(L.usage)
    end
end
