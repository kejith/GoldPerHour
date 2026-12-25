local ADDON, ns = ...

local CATEGORIES = ns.CATEGORIES

local MONEY_GRACE = 1.5 -- seconds after LOOT_CLOSED in which PLAYER_MONEY still counts as loot
local SAMPLE_EVERY = 300 -- seconds of session time between two points of the gold curve
local MAX_SAMPLES = 288 -- 24 h at 5 min; above that every second point is dropped
local MAX_HISTORY = 200 -- finished sessions kept in history for inspection & the desktop app
local ARCHIVE_SAMPLES = 96 -- points of the gold curve kept per archived session
local ARCHIVE_ITEMS = 50 -- items kept per category of an archived session (highest value first)
local SCHEMA_VERSION = 2 -- bumped when the saved layout changes; see the pruning pass in ADDON_LOADED
local REFRESH_MIN_GAP = 0.15 -- seconds between two event-driven HUD refreshes (the ticker refreshes at 2 Hz)
local PENDING_LOOT_RECHECK = { 0.4, 1, 2, 3.5, 5.2 } -- group loot: seconds after a cleared slot until the bags are checked again
local PENDING_LOOT_TIMEOUT = 5 -- group loot: a cleared slot that never reaches the bags within this time was taken by someone else
local CHAT_SETTLE = 1 -- seconds an own loot chat line waits for the loot window to book the item first
local ROLL_DEDUPE_WINDOW = 6 -- a slot and a won roll of the same item and quantity within this time are one item

ns.SESSION_CATEGORIES = {
    "farming",
    "gathering",
    "questing",
    "grinding",
    "dungeon",
    "raid",
    "pvp",
    "reputation",
    "leveling",
    "other",
}

-- Settings the desktop app can change through AppRequest.lua (window visibility and custom spells live in
-- db.hidden, db.herbSpells and db.miningSpells).
ns.NEW_INSTALL_MIN_DROP_VALUE = 250000 -- 25g: a new install is not flooded by cheap stacks (existing saves keep 5g)
ns.NEW_INSTALL_BAG_WARN_SLOTS = 3 -- a new install gets the "bags almost full" warning at 3 free slots (existing saves: off)

local DEFAULTS = {
    scale = 1, -- window scale
    statsScale = 1, -- dashboard scale (0.8 - 1.4)
    tooltipItems = 6, -- items listed per category in the tooltip
    priceSource = "auto", -- "auto" (freshest multi-source), specific addon id, or "vendor"
    sessionPerChar = false, -- every character keeps its own running session
    resumeAfterReload = true, -- a running session keeps running across /reload
    autoStart = false, -- the first loot window starts a stopped session
    deductAhCut = true, -- deduct 5% auction house cut from market prices
    vendorFloor = true, -- always use vendor price if it beats effective AH price
    ahMinValue = 0, -- optional copper floor for BoE weapons/armor (0 = disabled)
    wealthInterval = 300, -- seconds between periodic wealth snapshots
    minDropQuality = 3, -- minimum quality (3 = Rare) recorded in top drops
    minDropValue = 50000, -- minimum copper value (5g) recorded in top drops
    dropAlertSound = true, -- play sound on notable drops
    dropAlertToast = true, -- show visual toast banner on notable drops
    afkAutoPause = true, -- auto-pause active session on AFK (and optional idle timeout)
    idlePauseMinutes = 0, -- optional idle minutes before auto-pause (0 = AFK flag only)
    announceReset = false, -- announce ResetInstances() to party/raid
    runSummary = true, -- print a chat summary when a dungeon or raid run ends
    lockoutWarn = true, -- chat line on entering an instance when at most one entry is left (5 per hour, 30 per 24 h)
    trackAlways = true, -- always record loot, cashflow, AH, XP, honor, rep & runs in the background
    showHudGold = true, -- show Gold loot category bars on the compact HUD
    showHudXp = true, -- show XP/h bar on the compact HUD while leveling or earning XP
    showHudHonor = true, -- show Honor/h bar on the compact HUD when honor/HKs are earned
    showHudRep = true, -- show Reputation/h bar on the compact HUD when rep is earned
    showHudCash = true, -- show the Cash bar (wallet result of the session) once the session has income beyond loot coin
    hudMetric = "gold", -- primary headline metric in HUD: "gold", "xp", "honor", "rep", "cash"
    hudLocked = false, -- lock compact HUD position
    hudAutoHideBar = false, -- auto-hide HUD title bar buttons until hovered
    hudCompact = false, -- compact 1-line HUD (hide metric & category bars)
    hudAlpha = 1, -- opacity of the compact HUD while the mouse is elsewhere (0.4 - 1)
    hudDarkTheme = false, -- use Dark Stone & Bronze border matching Dashboard
    minimapButton = false, -- show optional draggable minimap button
    language = "auto", -- "auto" (game client) or one of ns.LANGUAGES; applied live
    goalGoldPerHour = 0, -- gold per hour target of the session in gold (0 = off); the HUD tooltip shows the progress
    goalDailyGold = 0, -- gold per day goal in gold (0 = off); announced once when today's loot reaches it
    bagWarnSlots = 0, -- chat line (and drop alert sound) when the free bag slots fall to this number (0 = off)
    priceAgeWarn = true, -- chat line at login and session start when the auction data is older than 24 hours
    autoSellJunk = false, -- sell all gray items when a merchant window opens (Shift skips it once)
    debugLog = false, -- record a debug log in a separate SavedVariables file (written on /reload and logout)
}

-- Allowed ranges of the numeric settings, applied when the saved settings are loaded (ApplySettings has its own matching clamps).
ns.SETTING_RANGES = {
    scale = { 0.5, 2 },
    statsScale = { 0.8, 1.4 },
    hudAlpha = { 0.4, 1 },
    tooltipItems = { 1, 30 },
    idlePauseMinutes = { 0, 60 },
    wealthInterval = { 60, 3600 },
    minDropQuality = { 0, 5 },
    minDropValue = { 0, 1e12 },
    ahMinValue = { 0, 1e12 },
    goalGoldPerHour = { 0, 100000 },
    goalDailyGold = { 0, 10000000 },
    bagWarnSlots = { 0, 30 },
}

local ADDON_ICON = "Interface\\Icons\\INV_Misc_Coin_01"

local L = ns.L

local db
local running, startedAt = false, 0
local sessionGen = 0
local debug = false
local lastMoney
local loot = {
    open = false,
    anyCleared = false,
    isFromItem = false,
    category = nil,
    moneyUntil = 0,
    slots = {},
    moneySlots = {},
    windowSources = {},
}
local lastBarKey = nil

local SLOT_ITEM = Enum.LootSlotType and Enum.LootSlotType.Item or 1
local SLOT_MONEY = Enum.LootSlotType and Enum.LootSlotType.Money or 2

local function Print(...) print("|cffffd100GoldPerHour:|r", ...) end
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

local function IsSecret(value) return ns.IsSecret(value) end

local function Elapsed() return db.elapsed + (running and (GetTime() - startedAt) or 0) end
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
        income = 0,
        incomeByKind = {},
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
        if type(h) == "table" and type(h.id) == "number" and h.id > maxId then maxId = h.id end
    end
    db.nextSessionId = maxId
    for _, h in ipairs(db.history) do
        if type(h) == "table" and not h.id then h.id = NextSessionId() end
    end
end

local function SanitizeText(s, maxLen)
    if type(s) ~= "string" then return nil end
    -- Control characters and "|" (colour, texture and link escapes) never belong into a session name.
    local clean = s:gsub("[%c|]", " "):match("^%s*(.-)%s*$")
    if clean == "" then return nil end
    if maxLen and #clean > maxLen then clean = clean:sub(1, maxLen):match("^%s*(.-)%s*$") end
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
            if type(h) == "table" and (h.started == fallbackTs or h.archived == fallbackTs) then return h, i end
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
    if updateName ~= false then entry.name = SanitizeText(name, 80) end
    if updateCategory ~= false then entry.category = SanitizeText(category, 32) end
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
        for i = 1, #s, 2 do
            thinned[#thinned + 1] = s[i]
        end
        if thinned[#thinned] ~= s[#s] then thinned[#thinned + 1] = s[#s] end
        db.session.samples = thinned
    end
end

-- Where and by whom the gold was earned; zone and name are taken when the loot is picked up.
local function Where()
    local zone = GetRealZoneText()
    if not zone or IsSecret(zone) or zone == "" then zone = "?" end
    local name = UnitName("player")
    if IsSecret(name) then name = nil end
    return zone, name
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

local function IconText(texture) return ("|T%s:14|t"):format(tostring(texture)) end

---------------------------------------------------------------------------
-- Window: a compact meter in the style of Details!. A slim title bar with Start/Pause, the menu and close, the
-- rate as the big number, session total and time below it, dynamic bars for active categories, today's totals and
-- a button that opens the dashboard.
---------------------------------------------------------------------------
local WIDTH, PAD = 260, 8
local TITLE_HEIGHT, BAR_HEIGHT, BAR_GAP, FOOTER_HEIGHT = 20, 18, 2, 18
-- Header below the title bar: one line in the compact HUD, else the large rate with session total and time under it.
local HEADER = { compact = 26, full = 42, wrapLine = 12, dashButton = 20 }
local WARMUP = 60 -- seconds of session time before the gold per hour is shown; earlier it is mostly noise

local BAR_TEXTURE = "Interface\\TargetingFrame\\UI-StatusBar"
local GREY, GREEN, YELLOW, RED = "|cff9d9d9d%s|r", "|cff4ce64c%s|r", "|cffffd100%s|r", "|cfff05454%s|r"
local PURPLE, TEAL = "|cffb87aff%s|r", "|cff42d4ba%s|r"
local METRIC_META = {
    xp = { icon = "Interface\\Icons\\XP_Icon", color = { 0.68, 0.40, 0.96 } },
    honor = { icon = "Interface\\Icons\\INV_BannerPVP_01", color = { 0.88, 0.34, 0.34 } },
    rep = { icon = "Interface\\Icons\\Achievement_Reputation_01", color = { 0.22, 0.78, 0.68 } },
    cash = { icon = "Interface\\Icons\\INV_Misc_Coin_02", color = { 0.30, 0.80, 0.36 } },
}

-- Cash can be negative (repairs and purchases above the income): red with a minus, optionally "+" when positive.
-- Session cash helpers live in ns.Cash: the main chunk is at Lua 5.1's limit of 200 locals.
ns.Cash = {}
function ns.Cash.Signed(copper, plus)
    copper = math.floor((copper or 0) + 0.5)
    if copper < 0 then return RED:format("-" .. Money(-copper)) end
    return (plus and copper > 0 and "+" or "") .. Money(copper)
end

-- Session income by kind, in display order; unknown kinds fold into "other".
ns.Cash.INCOME_KINDS = {
    { "ah", "cfAh" },
    { "vendor", "cfVendor" },
    { "quest", "cfQuest" },
    { "mail", "cfMail" },
    { "trade", "cfTrade" },
    { "other", "cfOther" },
}
function ns.Cash.IncomeLines(kinds)
    local out, seen, rest = {}, {}, 0
    if type(kinds) ~= "table" then return out end
    for _, spec in ipairs(ns.Cash.INCOME_KINDS) do
        seen[spec[1]] = true
        local v = tonumber(kinds[spec[1]]) or 0
        if spec[1] ~= "other" and v > 0 then out[#out + 1] = { L[spec[2]], v, spec[1] } end
    end
    for k, v in pairs(kinds) do
        if not seen[k] then rest = rest + (tonumber(v) or 0) end
    end
    local other = (tonumber(kinds.other) or 0) + rest
    if other > 0 then out[#out + 1] = { L.cfOther, other, "other" } end
    return out
end
ns.CashIncomeLines = ns.Cash.IncomeLines

local modernBorder = TooltipBackdropTemplateMixin ~= nil
local frame =
    CreateFrame("Frame", "GoldPerHourFrame", UIParent, modernBorder and "TooltipBackdropTemplate" or "BackdropTemplate")
ns.hudFrame = frame
frame:SetSize(WIDTH, TITLE_HEIGHT + HEADER.full + FOOTER_HEIGHT + PAD + 4)
frame:SetClampedToScreen(true)
frame:SetMovable(true)
frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")
if not modernBorder and frame.SetBackdrop then
    frame:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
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

local closeButton = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
closeButton:SetSize(18, 18)
closeButton:SetPoint("RIGHT", titleBar, "RIGHT", -1, 0)
closeButton:SetFrameLevel(frame:GetFrameLevel() + 2)

-- Three dots drawn as textures: the game font has no vertical ellipsis glyph.
local menuButton = ns.StatsUI.flatButton(frame, "ghost")
menuButton:SetSize(18, 16)
menuButton:SetPoint("RIGHT", closeButton, "LEFT", -1, 0)
for i = -1, 1 do
    local dot = ns.StatsUI.solid(menuButton, "OVERLAY", ns.StatsUI.THEME.text)
    dot:SetSize(2, 2)
    dot:SetPoint("CENTER", 0, i * 4)
end

-- One fixed width for "Start", "Pause" and "Resume", so the button does not jump when the state changes.
local toggleButton = ns.StatsUI.flatButton(frame, "ghost")
toggleButton:SetSize(58, 16)
toggleButton:SetPoint("RIGHT", menuButton, "LEFT", -3, 0)
toggleButton.label:SetText(L.start)

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
title:SetPoint("LEFT", titleBar, "LEFT", 5, 0)
title:SetPoint("RIGHT", toggleButton, "LEFT", -4, 0)
title:SetJustifyH("LEFT")
title:SetWordWrap(false)
title:SetText(L.title)

local perHourText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
perHourText:SetPoint("TOPLEFT", PAD, -(TITLE_HEIGHT + 8))
perHourText:SetJustifyH("LEFT")
local perHourLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
perHourLabel:SetPoint("BOTTOMLEFT", perHourText, "BOTTOMRIGHT", 3, 1)

local clockText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
clockText:SetJustifyH("RIGHT")

local sessionText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")

local headlineButton = CreateFrame("Button", nil, frame)
headlineButton:SetPoint("TOPLEFT", PAD, -(TITLE_HEIGHT + 4))
headlineButton:SetPoint("BOTTOMRIGHT", perHourLabel, "BOTTOMRIGHT", 4, -4)
headlineButton:RegisterForDrag("LeftButton")

-- Dynamic status bars created per category; only categories with actual loot are shown.
local bars = {}
local StartMoving, StopMoving, ShowTooltip, HideTooltip
local OpenHudMenu -- forward declaration: a right-click anywhere on the HUD opens the menu
local HudLeave -- forward declaration: every mouse-enabled child of the HUD reports leaving through it

local function GetBar(category)
    local bar = bars[category]
    if bar then return bar end

    local meta = ns.CategoryMeta(category)
    bar = CreateFrame("StatusBar", nil, frame)
    bar:SetHeight(BAR_HEIGHT)
    bar:SetStatusBarTexture(BAR_TEXTURE)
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

    bar.amount = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmallOutline")
    bar.amount:SetPoint("RIGHT", -4, 0)
    bar.amount:SetJustifyH("RIGHT")

    local name = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmallOutline")
    name:SetPoint("LEFT", icon, "RIGHT", 4, 0)
    name:SetPoint("RIGHT", bar.amount, "LEFT", -4, 0)
    name:SetJustifyH("LEFT")
    name:SetWordWrap(false)
    name:SetText(L[category] or category)
    bar.nameText = name

    bar:SetScript("OnDragStart", function() StartMoving() end)
    bar:SetScript("OnDragStop", function() StopMoving() end)
    bar:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" then OpenHudMenu() end
    end)
    bar:SetScript("OnEnter", function(self) ShowTooltip(self, self.category) end)
    bar:SetScript("OnLeave", function()
        HideTooltip()
        HudLeave()
    end)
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
    bar:SetStatusBarTexture(BAR_TEXTURE)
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

    bar.amount = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmallOutline")
    bar.amount:SetPoint("RIGHT", -4, 0)
    bar.amount:SetJustifyH("RIGHT")

    local name = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmallOutline")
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
        if button == "RightButton" then
            OpenHudMenu()
        elseif metricKey == "rep" and button == "LeftButton" then
            repExpanded = not repExpanded
            ns.RefreshHUD()
        elseif button == "LeftButton" and ns.Stats and ns.Stats.ShowSessionRates then
            ns.Stats.ShowSessionRates(self.metricKey)
        end
    end)
    bar:SetScript("OnEnter", function(self) ShowTooltip(self, nil, self.metricKey) end)
    bar:SetScript("OnLeave", function()
        HideTooltip()
        HudLeave()
    end)
    bar:Hide()

    metricBars[metricKey] = bar
    return bar
end

for _, mk in ipairs({ "xp", "honor", "rep", "cash" }) do
    GetMetricBar(mk)
end

-- Full-width button at the very bottom; left out in the compact HUD, where the menu has the same entry.
local dashboardButton = ns.StatsUI.flatButton(frame, "ghost")
dashboardButton:SetHeight(HEADER.dashButton)
dashboardButton:SetPoint("BOTTOMLEFT", PAD, 6)
dashboardButton:SetPoint("BOTTOMRIGHT", -PAD, 6)
dashboardButton.label:SetText(L.openDashboard)

-- Subtle footer strip (Today loot / Account wealth) below the bars.
local footerLine = frame:CreateTexture(nil, "ARTWORK")
footerLine:SetHeight(1)
footerLine:SetColorTexture(1, 0.82, 0, 0.18)

local footerRight = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
footerRight:SetJustifyH("RIGHT")

local footerLeft = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
footerLeft:SetJustifyH("LEFT")
footerLeft:SetWordWrap(false)

-- Places header and footer. `wrap`: the idle text needs a second line. Returns the height of the header (the bars
-- start below it) and the height of the window without bars.
local function LayoutHud(compact, wrap)
    clockText:ClearAllPoints()
    sessionText:ClearAllPoints()
    sessionText:SetWordWrap(wrap and true or false)
    if compact then
        perHourText:SetFontObject("GameFontHighlight")
        clockText:SetPoint("TOPRIGHT", -PAD, -(TITLE_HEIGHT + 9))
        sessionText:SetPoint("LEFT", perHourLabel, "RIGHT", 6, 0)
        sessionText:SetPoint("RIGHT", clockText, "LEFT", -6, 0)
        sessionText:SetJustifyH("RIGHT")
    else
        perHourText:SetFontObject("GameFontHighlightLarge")
        clockText:SetPoint("TOPRIGHT", -PAD, -(TITLE_HEIGHT + 28))
        sessionText:SetPoint("TOPLEFT", PAD, -(TITLE_HEIGHT + 28))
        sessionText:SetPoint("TOPRIGHT", clockText, "TOPLEFT", -6, 0)
        sessionText:SetJustifyH("LEFT")
    end
    dashboardButton:SetShown(not compact)

    local lift = compact and 0 or HEADER.dashButton + 5
    footerLine:ClearAllPoints()
    footerLine:SetPoint("BOTTOMLEFT", PAD, FOOTER_HEIGHT + 4 + lift)
    footerLine:SetPoint("BOTTOMRIGHT", -PAD, FOOTER_HEIGHT + 4 + lift)
    footerRight:ClearAllPoints()
    footerRight:SetPoint("BOTTOMRIGHT", -PAD, 5 + lift)
    footerLeft:ClearAllPoints()
    footerLeft:SetPoint("BOTTOMLEFT", PAD, 5 + lift)
    footerLeft:SetPoint("RIGHT", footerRight, "LEFT", -6, 0)

    local header = compact and HEADER.compact or HEADER.full + (wrap and HEADER.wrapLine or 0)
    return header, TITLE_HEIGHT + header + FOOTER_HEIGHT + PAD + 4 + lift
end
LayoutHud(false, false)

local tooltip = { owner = nil, category = nil, metric = nil }
local Refresh -- forward declaration for menu item clicks
local UpdateLDB -- forward declaration: Refresh feeds the LibDataBroker object defined further down
local METRIC_TOGGLE_DEFS = {
    {
        key = "gold",
        setting = "showHudGold",
        icon = ADDON_ICON,
        labelKey = "metricGold",
        shortKey = "metricGold",
        color = { 1, 0.82, 0 },
    },
    {
        key = "xp",
        setting = "showHudXp",
        icon = METRIC_META.xp.icon,
        labelKey = "metricXp",
        shortKey = "metricXpShort",
        color = METRIC_META.xp.color,
    },
    {
        key = "honor",
        setting = "showHudHonor",
        icon = METRIC_META.honor.icon,
        labelKey = "metricHonor",
        shortKey = "metricHonorShort",
        color = METRIC_META.honor.color,
    },
    {
        key = "rep",
        setting = "showHudRep",
        icon = METRIC_META.rep.icon,
        labelKey = "metricRep",
        shortKey = "metricRepShort",
        color = METRIC_META.rep.color,
    },
    {
        key = "cash",
        setting = "showHudCash",
        icon = METRIC_META.cash.icon,
        labelKey = "metricCash",
        shortKey = "metricCashShort",
        color = METRIC_META.cash.color,
    },
}

local SyncMenuButton -- forward declaration: the menu button is lit while the menu or the popover is open

-- Multi-select display popover opened by the "Display & Filter" entry of the HUD menu (Details!/DPS-meter style).
local function BuildFilterMenu()
    local UI = ns.StatsUI
    local T = UI.THEME
    local MENU_W, MPAD = 240, 8
    local ROW_H = 20

    local menu = CreateFrame("Frame", "GoldPerHourFilterMenu", UIParent)
    menu:SetSize(MENU_W, 200)
    menu:SetFrameStrata("DIALOG")
    menu:SetClampedToScreen(true)
    menu:EnableMouse(true)
    UI.frameBox(menu, T.bg, T.borderHi)
    if UISpecialFrames then table.insert(UISpecialFrames, "GoldPerHourFilterMenu") end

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
        if SyncMenuButton then SyncMenuButton() end
    end

    function menu:Close()
        menu:Hide()
        if SyncMenuButton then SyncMenuButton() end
    end

    function menu:Toggle()
        if menu:IsShown() then
            menu:Close()
        else
            menu:Open()
        end
    end

    menu:SetScript("OnShow", function()
        if SyncMenuButton then SyncMenuButton() end
        pcall(frame.RegisterEvent, frame, "GLOBAL_MOUSE_DOWN")
    end)
    menu:SetScript("OnHide", function()
        if SyncMenuButton then SyncMenuButton() end
        pcall(frame.UnregisterEvent, frame, "GLOBAL_MOUSE_DOWN")
    end)

    menu:ApplyLanguage()
    menu:Hide()
    return menu
end

local filterMenu = BuildFilterMenu()

ns.ui = {
    frame = frame,
    perHour = perHourText,
    perHourLabel = perHourLabel,
    headline = headlineButton,
    session = sessionText,
    clock = clockText,
    bars = bars,
    metricBars = metricBars,
    toggle = toggleButton,
    menu = menuButton,
    close = closeButton,
    dashboard = dashboardButton,
    filterMenu = filterMenu,
    footerLeft = footerLeft,
    footerRight = footerRight,
}

---------------------------------------------------------------------------
-- Tooltip
---------------------------------------------------------------------------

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
        if HasActivity(category, goldTbl, coinTbl, itemsTbl) then active[#active + 1] = category end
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
    if s and ((s.xp or 0) > 0 or (s.honor or 0) > 0 or (s.hk or 0) > 0 or (s.rep or 0) > 0 or (s.income or 0) > 0) then
        return true
    end
    return false
end
ns.HasActiveSession = function() return HasSession() end

local function RateFor(amount, elapsedSec)
    if not elapsedSec or elapsedSec < WARMUP then return nil end
    return (amount or 0) / elapsedSec * 3600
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
    if viewElapsed < WARMUP and (running or HasSession()) then GameTooltip:AddLine(L.warmup, 0.6, 0.6, 0.6) end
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

ShowTooltip = function(owner, category, metric)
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

local function ButtonTooltip(button, heading, text, command, anchor)
    tooltip.owner, tooltip.category, tooltip.metric = nil, nil, nil
    GameTooltip:SetOwner(button, anchor or "ANCHOR_TOP")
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
    -- Loot coin alone is already in the gold bars: the cash bar appears once the session has other income.
    if headlineMetric ~= "cash" and Setting("showHudCash") and ((db.session and db.session.income) or 0) > 0 then
        out[#out + 1] = "cash"
    end
    -- Rep stays the last bar: its expanded faction rows are drawn below it.
    if Setting("showHudRep") and (snap.rep or 0) > 0 then out[#out + 1] = "rep" end
    return out
end

-- With background recording on, an idle HUD does not mean that nothing is recorded.
local function IdleText(short)
    if Setting("trackAlways") then return short and L.idleShort or L.idleTracked end
    return Setting("autoStart") and L.idleAuto or L.idle
end

local lastRefreshAt, refreshQueued = -math.huge, false
local headerHeight, baseHeight = 0, 0

Refresh = function()
    if not db then return end
    lastRefreshAt = GetTime()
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
    -- Without a metrics snapshot the view is the live session, whose categories were just computed.
    local allActiveCats = snap
            and VisibleCategories(
                AllKnownCategories(viewGoldByCat, viewCoinByCat, viewItemsByCat),
                viewGoldByCat,
                viewCoinByCat,
                viewItemsByCat
            )
        or sessionVisible
    local hiddenMap = db.settings.hiddenHudCats or {}
    local showGoldBars = Setting("showHudGold") and not Setting("hudCompact")
    local visible = {}
    if showGoldBars then
        for _, cat in ipairs(allActiveCats) do
            if not hiddenMap[cat] then visible[#visible + 1] = cat end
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
    elseif metric == "cash" then
        metricVal = ns.SessionCash()
        metricFmt = ns.Cash.Signed
        metricSuffix = L.metricCashShort .. "/h"
    else
        metric = "gold"
        metricVal = viewGold
        metricFmt = Money
        metricSuffix = "/h"
    end

    local isIdle = (state == "idle")
    local compact = Setting("hudCompact") and true or false
    local wrapIdle = false
    if not isIdle and viewElapsed >= WARMUP then
        perHourText:SetText(metricFmt(metricVal / viewElapsed * 3600))
        perHourLabel:SetText(metricSuffix)
    else
        perHourText:SetText(GREY:format("--"))
        perHourLabel:SetText(metricSuffix)
    end

    if isIdle then
        sessionText:SetText(GREY:format(IdleText(compact)))
        clockText:SetText("")
        local textW = sessionText.GetUnboundedStringWidth and sessionText:GetUnboundedStringWidth()
        wrapIdle = not compact and (textW or 0) > WIDTH - 2 * PAD - 6
    else
        local totalDisplay = (metric == "gold" and Money(viewGold))
            or (metric == "cash" and ns.Cash.Signed(metricVal, true))
            or fmt(metricVal)
        sessionText:SetText(GREY:format(L.session) .. " " .. totalDisplay)
        if state == "running" then
            clockText:SetText(GREEN:format(Clock(viewElapsed)))
        else
            clockText:SetText(YELLOW:format(L.statusPaused) .. "  " .. GREY:format(Clock(viewElapsed)))
        end
        -- Keep the amount readable when the paused clock crowds the header.
        if sessionText.IsTruncated and sessionText:IsTruncated() then sessionText:SetText(totalDisplay) end
    end

    -- A hidden HUD only feeds the LibDataBroker text. The layout is rebuilt by the OnShow script.
    if frame.IsShown and frame:IsShown() == false then
        lastBarKey = nil
        if UpdateLDB then UpdateLDB(metric, viewElapsed, metricVal, metricFmt, metricSuffix, ns.Ledger.TodayTotals) end
        return
    end

    local activeMetrics = isIdle and {} or ActiveMetricBars(snap)
    if isIdle then repExpanded = false end
    local factions
    if repExpanded and activeMetrics[#activeMetrics] == "rep" then
        factions = ns.Metrics.SortedFactions(snap.repFactions, true)
    end
    local barKey = (compact and "c" or wrapIdle and "w" or "f")
        .. (factions and #factions or 0)
        .. ":"
        .. table.concat(activeMetrics, ",")
        .. "|"
        .. table.concat(visible, "\0")
    local layoutChanged = (barKey ~= lastBarKey)
    if layoutChanged then
        headerHeight, baseHeight = LayoutHud(compact, wrapIdle)
    end
    local rowIndex = 0

    local activeMetricSet = {}
    local function PositionMetric(mk)
        activeMetricSet[mk] = true
        rowIndex = rowIndex + 1
        local bar = GetMetricBar(mk)
        if layoutChanged then
            local y = -(TITLE_HEIGHT + headerHeight) - (rowIndex - 1) * (BAR_HEIGHT + BAR_GAP)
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
            bar.amount:SetText(
                r and (fmt(r) .. "/h") or ((snap.xp or 0) > 0 and ("+" .. fmt(snap.xp)) or GREY:format("--"))
            )
        elseif mk == "honor" then
            local pct = (snap.pvpRankThreshold and snap.pvpRankThreshold > 0)
                    and math.min(1, (snap.pvpRankPoints or 0) / snap.pvpRankThreshold)
                or 1
            local r = RateFor(snap.honor, viewElapsed)
            bar:SetValue(pct)
            local lbl = L.metricHonorShort
                .. ((snap.hk or 0) > 0 and (" " .. GREY:format(tostring(snap.hk) .. " " .. L.hkShort)) or "")
            bar.nameText:SetText(lbl)
            bar.amount:SetText(
                r and (fmt(r) .. "/h") or ((snap.honor or 0) > 0 and ("+" .. fmt(snap.honor)) or GREY:format("--"))
            )
        elseif mk == "rep" then
            local r = RateFor(snap.rep, viewElapsed)
            -- There is no common standing threshold across factions.
            bar:SetValue(1)
            bar.nameText:SetText((repExpanded and "[-] " or "[+] ") .. L.repTotal)
            local rate = r and metric ~= "rep" and (" · " .. fmt(r) .. "/h") or ""
            bar.amount:SetText("+" .. tostring(snap.rep) .. rate)
        elseif mk == "cash" then
            local net = ns.SessionCash()
            local r = RateFor(net, viewElapsed)
            bar:SetValue(1)
            bar.nameText:SetText(L.metricCash)
            bar.amount:SetText(ns.Cash.Signed(net, true) .. (r and (" · " .. ns.Cash.Signed(r) .. "/h") or ""))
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
            local y = -(TITLE_HEIGHT + headerHeight) - (rowIndex - 1) * (BAR_HEIGHT + BAR_GAP)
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
        frame:SetHeight(baseHeight + rowIndex * (BAR_HEIGHT + BAR_GAP))
    end
    ns.ui.visibleBars = visible
    ns.ui.visibleMetricBars = activeMetrics

    local todayLoot = ns.Ledger.TodayTotals()
    local accTotal = ns.Wealth.Total()
    footerLeft:SetText(
        GREY:format(L.today .. ":")
            .. " "
            .. Money(todayLoot)
            .. (ns.Metrics and ns.Metrics.DailyGoalSuffix(todayLoot) or "")
    )
    footerRight:SetText(GREY:format(L.wealthAccount .. ":") .. " " .. Money(accTotal))

    if filterMenu and filterMenu:IsShown() then filterMenu:Sync() end

    toggleButton.label:SetText(running and L.pause or (db.elapsed > 0 and L.resume or L.start))
    if UpdateLDB then UpdateLDB(metric, viewElapsed, metricVal, metricFmt, metricSuffix, todayLoot) end

    if tooltip.owner and GameTooltip:IsOwned(tooltip.owner) then FillTooltip() end
end
ns.RefreshHUD = Refresh

-- Event-driven refreshes (loot, money) are coalesced: an AoE loot or a burst of money events would otherwise
-- rebuild the whole HUD dozens of times in one frame. The first call draws at once, later ones within the gap
-- share one trailing refresh.
local function QueueRefresh()
    local now = GetTime()
    if now - lastRefreshAt >= REFRESH_MIN_GAP or now < lastRefreshAt then
        Refresh()
        return
    end
    if refreshQueued then return end
    refreshQueued = true
    C_Timer.After(REFRESH_MIN_GAP, function()
        refreshQueued = false
        Refresh()
    end)
end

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
    dashboardButton.label:SetText(L.openDashboard)
    ns.StatsUI.PopupMenu.Close() -- its entries are in the old language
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
    if filterMenu then filterMenu:ApplyLanguage() end
    if ns.Stats and ns.Stats.ApplyLanguage then ns.Stats.ApplyLanguage() end
    if ns.OverrideBrowser then ns.OverrideBrowser.Refresh() end
    if ns.LootTrackerUI and ns.LootTrackerUI.ApplyLanguage then ns.LootTrackerUI.ApplyLanguage() end
    Refresh()
end

local SyncHudUpdater -- forward declaration
local SyncMinimapButton -- forward declaration
local SyncTitleBarVisibility -- forward declaration
local Start, Stop -- forward declarations
local lastActivityAt = 0
local afkPaused = false

-- One place for "the player is not AFK any more": MarkActivity and PLAYER_FLAGS_CHANGED both resume through it.
local function TryAfkResume()
    if not (afkPaused and not running and db and Setting("afkAutoPause")) then return false end
    local isAfk = UnitIsAFK and UnitIsAFK("player")
    if not ns.IsSecret(isAfk) and isAfk then return false end
    afkPaused = false
    Start("afk-resume")
    ns.AutoPauseNotice(L.afkResumed)
    return true
end

-- The HUD shows the paused state; the chat line is only for the first pause and resume of a session.
function ns.AutoPauseNotice(text)
    ns.autoPauseSaid = ns.autoPauseSaid or {}
    if ns.autoPauseSaid[text] then return end
    ns.autoPauseSaid[text] = true
    Print(text)
end

local function MarkActivity()
    lastActivityAt = GetTime()
    TryAfkResume()
end
ns.MarkActivity = MarkActivity

-- Loot coin reaches the cashflow as "loot" / "dungeon" too, but the session counts it in db.coin already.
ns.Cash.LOOT_KINDS = { loot = true, dungeon = true }

-- Books a classified money change into the running session: income (vendor and AH sales, quest gold, mail, trade,
-- other) or expenses. Guild bank deposits and withdrawals only move gold, so they stay out of the session (alt mail
-- and the account bank never reach the cashflow). Returns whether the session took it.
function ns.RecordSessionCash(dir, kind, amount, extra)
    if not db or not running or not amount or amount <= 0 then return false end
    kind = kind or "other"
    if dir == "in" and ns.Cash.LOOT_KINDS[kind] then return false end
    if kind == "other" and type(extra) == "table" and extra.note == "guildBank" then return false end
    amount = math.floor(amount + 0.5)
    db.session = db.session or NewSession()
    local s = db.session
    if dir == "in" then
        s.income = (s.income or 0) + amount
        s.incomeByKind = s.incomeByKind or {}
        s.incomeByKind[kind] = (s.incomeByKind[kind] or 0) + amount
    else
        s.expenses = (s.expenses or 0) + amount
        s.expenseByKind = s.expenseByKind or {}
        s.expenseByKind[kind] = (s.expenseByKind[kind] or 0) + amount
    end
    ns.Debug("session", "cash %s %s %d", dir, kind, amount)
    QueueRefresh()
    return true
end

function ns.RecordSessionExpense(kind, amount) return ns.RecordSessionCash("out", kind, amount) end

-- Takes back a session booking that a late chat line revealed as loot coin.
function ns.UnbookSessionCash(dir, kind, amount)
    local s = db and db.session
    if not s or not amount or amount <= 0 then return end
    local total, byKind = "income", "incomeByKind"
    if dir ~= "in" then
        total, byKind = "expenses", "expenseByKind"
    end
    s[total] = math.max(0, (s[total] or 0) - amount)
    local map = s[byKind]
    if type(map) == "table" and map[kind] then
        map[kind] = math.max(0, map[kind] - amount)
        if map[kind] == 0 then map[kind] = nil end
    end
    ns.Debug("session", "cash %s %s %d taken back", dir, kind, amount)
end

-- Cash result of a session: looted coin + income - expenses, the change of the wallet that the session's play caused
-- (transfers between own characters, banks and the guild bank left out). s: the live db.session (default) or an
-- archived entry, whose own coin table is used. Returns net, coin, income, expenses.
function ns.SessionCash(s)
    local coinTbl
    if s == nil or (db and s == db.session) then
        s = (db and db.session) or {}
        coinTbl = db and db.coin
    else
        coinTbl = s.coin
    end
    local coin = 0
    for _, v in pairs(type(coinTbl) == "table" and coinTbl or {}) do
        coin = coin + (tonumber(v) or 0)
    end
    local income, expenses = tonumber(s.income) or 0, tonumber(s.expenses) or 0
    return coin + income - expenses, coin, income, expenses
end

-- Movable High-Value Drop Toast Banner (sound + visual alert on notable drops).
local TOAST_SECONDS, TOAST_FADE, TOAST_QUEUE_MAX = 4.5, 0.6, 5
local dropToast
local dropToastHideAt = 0
local toastQueue = {}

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
        if btn == "RightButton" then
            self:Hide()
            dropToastHideAt = 0
            wipe(toastQueue)
        elseif btn == "LeftButton" and self.dropId and IsShiftKeyDown and IsShiftKeyDown() then
            ns.InsertItemLink(self.dropId)
        end
    end)
    f:SetScript("OnEnter", function(self)
        self.hovered = true
        if self.tipLink then
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
            GameTooltip:SetHyperlink(self.tipLink)
            GameTooltip:AddLine(L.toastHint, 0.6, 0.6, 0.6, true)
            GameTooltip:Show()
        end
    end)
    f:SetScript("OnLeave", function(self)
        self.hovered = false
        if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
    end)
    -- A toast hidden under the cursor (right-click, timeout) never gets its OnLeave.
    f:SetScript("OnHide", function(self)
        self.hovered = false
        if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
    end)

    if S and S.frameBox and T then
        S.frameBox(f, T.bg, T.gold, 2)
    elseif f.SetBackdrop then
        f:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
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
        if dropToastHideAt <= 0 then return end
        local now = GetTime()
        if self.hovered then
            -- Hovering keeps the toast fully visible instead of letting it fade out under the cursor.
            dropToastHideAt = math.max(dropToastHideAt, now + TOAST_FADE * 2)
            self:SetAlpha(1)
            return
        end
        local left = dropToastHideAt - now
        if left <= 0 then
            dropToastHideAt = 0
            self:Hide()
            self:SetAlpha(1)
            local nextEntry = table.remove(toastQueue, 1)
            if nextEntry then self.showEntry(nextEntry) end
        elseif left < TOAST_FADE then
            self:SetAlpha(left / TOAST_FADE)
        end
    end)
    f:Hide()
    dropToast = f
    ns.ui.dropToast = f
    return f
end

function ns.ResetToastPosition()
    if db then db.toastPos = nil end
    if dropToast then
        dropToast:ClearAllPoints()
        dropToast:SetPoint("TOP", UIParent, "TOP", 0, -140)
    end
end

local function ShowToastEntry(entry)
    local toast = EnsureDropToast()
    toast.showEntry = ShowToastEntry
    local drop, link = entry.drop, entry.link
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
    toast.dropId = drop.id
    toast.tipLink = (type(link) == "string" and link:find("item:", 1, true) and link)
        or (drop.id and ("item:" .. drop.id))
        or nil
    toast:SetAlpha(1)
    toast.hovered = toast.IsMouseOver and toast:IsMouseOver() or false
    dropToastHideAt = GetTime() + TOAST_SECONDS
    toast:Show()
    ns.PlayDropSound()
end

-- One sound per banner (or per 2 s without banners): a boss with five drops must not play five overlapping sounds.
function ns.PlayDropSound()
    if not db or not Setting("dropAlertSound") or type(PlaySound) ~= "function" then return end
    local now = GetTime()
    if ns.lastDropSoundAt and now - ns.lastDropSoundAt < 2 then return end
    ns.lastDropSoundAt = now
    local kit = (SOUNDKIT and (SOUNDKIT.UI_EPICLOOT_TOAST or SOUNDKIT.IG_QUEST_LIST_COMPLETE)) or 8959
    pcall(PlaySound, kit, "Master")
end

function ns.OnNotableDrop(drop, link)
    if not db or not drop then return end
    if not Setting("dropAlertToast") then ns.PlayDropSound() end
    if Setting("dropAlertToast") then
        local toast = EnsureDropToast()
        local entry = { drop = drop, link = link }
        if dropToastHideAt > 0 and toast:IsShown() then
            -- A banner is on screen: line the next drops up instead of overwriting it (a boss can drop several).
            if #toastQueue >= TOAST_QUEUE_MAX then table.remove(toastQueue, 1) end
            toastQueue[#toastQueue + 1] = entry
        else
            ShowToastEntry(entry)
        end
    end
end

function ns.TestDropAlert()
    ns.OnNotableDrop({
        id = 19019,
        name = L.testDropName,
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
            for _, e in ipairs(hudDarkBorder.edges or {}) do
                e:Show()
            end
        end
    else
        if type(frame.NineSlice) == "table" and frame.NineSlice.SetAlpha then frame.NineSlice:SetAlpha(1) end
        if frame.SetBackdropColor then frame:SetBackdropColor(0.03, 0.03, 0.03, 0.88) end
        if frame.SetBackdropBorderColor then frame:SetBackdropBorderColor(1, 1, 1, 1) end
        if hudDarkBorder then
            if hudDarkBorder.bg then hudDarkBorder.bg:Hide() end
            for _, e in ipairs(hudDarkBorder.edges or {}) do
                e:Hide()
            end
        end
    end
end

function ns.ApplyLiveSettings()
    if not db then return end
    ns.DebugApply("ui")
    ApplyHudScale(Setting("scale"))
    if ns.Stats and ns.Stats.ApplyScale then ns.Stats.ApplyScale() end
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
    if shown then
        Refresh()
    else
        -- Nobody reads chat while playing: say once how to bring the window back (one line, not two).
        if not db.closeHintShown then
            db.closeHintShown = true
            Print(L.hiddenFirst)
        else
            Print(L.hidden)
        end
    end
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

-- Re-reads the visibility and the update hook of the HUD after something else showed or hid the frame.
SyncHudUpdater = function()
    sinceRefresh = 0
    local needTick = running and (frame.IsShown and frame:IsShown() ~= false)
    frame:SetScript("OnUpdate", needTick and OnHudUpdate or nil)
end

function ns.SyncHud()
    if not db then return end
    SyncHudUpdater()
    Refresh()
end

Start = function(reason)
    if running then return end
    running, startedAt = true, GetTime()
    ns.Debug("pause", "resume/start: %s (elapsed %ds)", type(reason) == "string" and reason or "manual", db.elapsed)
    lastActivityAt = startedAt
    afkPaused = false
    db.session.started = db.session.started or time()
    local _, char = Where()
    if char then db.session.chars[char] = true end
    nextSample = (math.floor(Elapsed() / SAMPLE_EVERY) + 1) * SAMPLE_EVERY
    SyncHudUpdater()
    Sample()
    Refresh()
    ns.PriceAge.CheckWarn()
end

Stop = function(isAfkAuto, reason)
    if not running then return end
    db.elapsed = Elapsed()
    ns.Debug(
        "pause",
        "pause/stop: %s (elapsed %ds)",
        type(reason) == "string" and reason or (isAfkAuto and "afk-or-idle" or "manual"),
        db.elapsed
    )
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
            for sk, sv in pairs(v) do
                sub[sk] = sv
            end
            out[k] = sub
            any = true
        elseif v ~= nil and v ~= 0 then
            out[k] = v
            any = true
        end
    end
    return any and out or nil
end

-- Keeps maxN evenly spaced entries of a list, always the first and the last one.
local function ThinList(list, maxN)
    local n = type(list) == "table" and #list or 0
    if n <= maxN or maxN < 2 then return list end
    local out = {}
    for i = 1, maxN do
        out[i] = list[1 + math.floor((i - 1) * (n - 1) / (maxN - 1) + 0.5)]
    end
    return out
end

-- A finished session goes into db.history for inspection & the desktop app; item links are reduced to name/quality.
-- The gold curve and the item lists are thinned (history keeps up to MAX_HISTORY sessions, and the whole file is
-- loaded on every login). Returns the id of the new entry, or nil when the session was empty.
local function Archive()
    local s = db.session or {}
    local hasMetric = (s.xp or 0) > 0
        or (s.honor or 0) > 0
        or (s.hk or 0) > 0
        or (s.rep or 0) > 0
        or (s.income or 0) > 0
    -- Accidental start/stop clicks (a few seconds, nothing earned) are not worth a history entry.
    if db.elapsed < 10 and TotalGold() == 0 and not hasMetric then return nil end
    Sample()
    local entry = {
        id = NextSessionId(),
        name = SanitizeText(s.name, 80),
        category = SanitizeText(s.category, 32),
        started = s.started,
        ended = s.lastActive or time(),
        archived = time(),
        elapsed = math.floor(db.elapsed),
        gold = {},
        coin = {},
        items = {},
        zones = s.zones,
        chars = s.chars,
        samples = ThinList(s.samples, ARCHIVE_SAMPLES),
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
        income = (s.income or 0) > 0 and math.floor(s.income + 0.5) or nil,
        incomeByKind = ShallowCopyMap(s.incomeByKind),
    }
    for _, category in ipairs(AllKnownCategories()) do
        if HasActivity(category) then
            entry.gold[category] = math.floor((db.gold[category] or 0) + 0.5)
            entry.coin[category] = db.coin[category] or 0
            local list = {}
            local sorted = SortedItems(category)
            if #sorted > ARCHIVE_ITEMS then
                -- Totals above stay complete; this tells readers that the item list is only the top of it.
                entry.itemsTrimmed = entry.itemsTrimmed or {}
                entry.itemsTrimmed[category] = #sorted - ARCHIVE_ITEMS
            end
            for index, item in ipairs(sorted) do
                if index > ARCHIVE_ITEMS then break end
                local itemName = (type(item.link) == "string" and item.link:match("%[(.-)%]")) or item.name or "?"
                list[#list + 1] = {
                    id = item.id,
                    name = itemName,
                    quality = item.quality,
                    count = item.count,
                    value = math.floor(item.value + 0.5),
                    vendorValue = math.floor((item.vendorValue or 0) + 0.5),
                    source = item.source,
                }
            end
            entry.items[category] = list
        end
    end
    table.insert(db.history, entry)
    while #db.history > MAX_HISTORY do
        table.remove(db.history, 1)
    end
    return entry.id
end

local function Reset()
    ns.Debug("session", "reset: running=%s elapsed=%ds", running, db.elapsed)
    if running then
        db.elapsed = Elapsed()
        running = false
    end
    afkPaused = false
    ns.autoPauseSaid = nil
    sessionGen = sessionGen + 1
    local archivedId = Archive()
    if archivedId then ns.Summary.PrintSession(db.history[#db.history], db.history) end
    db.elapsed = 0
    db.session = NewSession()
    for _, category in ipairs(AllKnownCategories()) do
        db.gold[category], db.coin[category] = 0, 0
        if db.items[category] then
            wipe(db.items[category])
        else
            db.items[category] = {}
        end
    end
    SyncHudUpdater()
    Refresh()
    return archivedId
end

ns.ArchiveSession = Archive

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
    db.session.income = tonumber(entry.income) or 0
    db.session.incomeByKind = ShallowCopyMap(entry.incomeByKind) or {}

    -- Archive() keeps the live tables, so wipe every live category first: one that only the current session had
    -- would otherwise merge into the resumed session.
    for _, category in ipairs(AllKnownCategories()) do
        db.gold[category], db.coin[category] = 0, 0
        if db.items[category] then
            wipe(db.items[category])
        else
            db.items[category] = {}
        end
    end
    -- Categories that exist only in the archived entry (added by the app or by an older version) must come back too.
    for _, category in ipairs(AllKnownCategories(entry.gold, entry.coin, entry.items)) do
        db.gold[category] = (entry.gold and entry.gold[category]) or 0
        db.coin[category] = (entry.coin and entry.coin[category]) or 0
        db.items[category] = {}
        for _, it in ipairs((entry.items and entry.items[category]) or {}) do
            local key = it.id or it.name
            if key then
                db.items[category][key] = {
                    id = it.id,
                    name = it.name,
                    quality = it.quality,
                    count = it.count or 1,
                    value = it.value or 0,
                    vendorValue = it.vendorValue or 0,
                    source = it.source,
                }
            end
        end
    end
    Start("resume-session")
    local label = entry.name or ("#" .. tostring(entry.id or sessionId))
    Print(L.sessionResumed:format(label))
    if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
    return true
end

StaticPopupDialogs["GOLDPERHOUR_RESET"] = {
    text = L.resetConfirm,
    button1 = YES,
    button2 = NO,
    OnAccept = function() Reset() end,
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
        if data then ns.EditSession(data, text, nil, true, false) end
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
        if data and data.id then ns.DeleteHistorySession(data.id, data.started or data.archived) end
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
    entry.quality = quality or entry.quality
    entry.count = entry.count + quantity
    entry.value = entry.value + value
    entry.vendorValue = (entry.vendorValue or 0) + vendorValue
    entry.source = source
    db.gold[category] = (db.gold[category] or 0) + value
    Attribute(zone, char, value)
    Refresh()
end

-- The disenchanted item stops counting: its materials are booked as new loot, both together would count it twice.
-- Only what the running session booked leaves it; the gear of earlier days never was part of it.
function ns.OnDisenchanted(id)
    local zone, char = Where()
    if running then
        for category, rows in pairs(db.items) do
            local taken = ns.TakeOneFromRow(rows, id, "count", { "value", "vendorValue" })
            if taken then
                db.gold[category] = math.max(0, (db.gold[category] or 0) - taken.value)
                -- The zone of the loot is not known; this one first, then any other that holds the rest.
                local rest, zones = taken.value, db.session.zones
                for name, value in pairs(zones) do
                    local part = name == zone and math.min(value, rest) or 0
                    zones[name], rest = value - part, rest - part
                end
                for name, value in pairs(zones) do
                    local part = math.min(value, rest)
                    zones[name], rest = value - part, rest - part
                end
                ns.Debug("credit", "disenchanted item %s: %d off the session [%s]", id, taken.value, category)
                break
            end
        end
    end
    ns.Ledger.RemoveLootItem(id, zone, ns.CharKey())
    if ns.Metrics then ns.Metrics.RemoveGlobalItem(id, zone) end
    Refresh()
end

-- An item reaches the books through three doors: the loot window (LOOT_SLOT_CLEARED), a won roll
-- (LOOT_ITEM_ROLL_WON) and the player's own "You receive loot" chat line (CHAT_MSG_LOOT). One real item can arrive
-- through any subset of them, in any order. Per item id and quantity the first door books the item (ledger and
-- session); every further door of a different kind joins that entry and only adds what the first does not know: the
-- tracker attribution (slot door) or the won-roll counter (roll door).
local recentCredits = {}
local claimCalls = 0
local function ClaimItemCredit(kind, id, qty, lone)
    if not id then return false end
    local now = GetTime()
    claimCalls = claimCalls + 1
    if claimCalls % 64 == 0 then
        for k, list in pairs(recentCredits) do
            local alive = false
            for _, c in ipairs(list) do
                if now >= c.at and now - c.at <= ROLL_DEDUPE_WINDOW then alive = true end
            end
            if not alive then recentCredits[k] = nil end
        end
    end
    local list = recentCredits[id]
    if not list then
        list = {}
        recentCredits[id] = list
    end
    for _, c in ipairs(list) do
        -- A chat line no window slot stood behind (master loot, personal loot, bonus roll) is a lone entry: a slot that
        -- clears later is another item, not the one the line announced.
        if
            c.qty == qty
            and not c.kinds[kind]
            and not (c.lone and kind == "slot")
            and now >= c.at
            and now - c.at <= ROLL_DEDUPE_WINDOW
        then
            c.kinds[kind] = true
            ns.Debug("credit", "door %s item %s x%s: joined an existing entry", kind, id, qty)
            return true
        end
    end
    -- Drop the expired entries of this id before adding the new one.
    for i = #list, 1, -1 do
        local c = list[i]
        if not (now >= c.at and now - c.at <= ROLL_DEDUPE_WINDOW) then table.remove(list, i) end
    end
    list[#list + 1] = { qty = qty, at = now, kinds = { [kind] = true }, lone = lone or nil }
    ns.Debug("credit", "door %s item %s x%s: new entry", kind, id, qty)
    return false
end

-- Joins the chat door to an entry another door (slot, roll) already booked, without creating a new entry. A line
-- whose item the slot door has already confirmed must not confirm a second waiting slot of the same size.
local function JoinChatCredit(id, qty)
    local list = id and recentCredits[id]
    if not list then return false end
    local now = GetTime()
    for _, c in ipairs(list) do
        if
            c.qty == qty
            and not c.kinds.chat
            and (c.kinds.slot or c.kinds.roll)
            and now >= c.at
            and now - c.at <= ROLL_DEDUPE_WINDOW
        then
            c.kinds.chat = true
            ns.Debug("credit", "door chat item %s x%s: joined an entry of another door", id, qty)
            return true
        end
    end
    return false
end

local function BagCount(id)
    if not (id and C_Item and C_Item.GetItemCount) then return nil end
    local ok, count = pcall(C_Item.GetItemCount, id)
    if ok and type(count) == "number" and not IsSecret(count) then return count end
    return nil
end

-- Quest items and keys are not always part of the bag count, so they cannot be verified that way.
local function IsUncountable(id)
    if not GetItemInfoInstant then return false end
    local ok, _, _, _, _, _, classID = pcall(GetItemInfoInstant, id)
    return ok and (classID == 12 or classID == 13)
end

-- In a group a loot slot also clears when another player takes the item from the shared window. A cleared slot only
-- counts once the item shows up in the bags. Per item id the watch keeps the bag count when the loot opened (base),
-- what was already confirmed since, and the slots still waiting; a slot another player took expires by itself
-- without holding back the slots after it (a later stack of the same item is matched by size).
local bagWatch = {}

function ns.ResetBagWatch()
    for id, w in pairs(bagWatch) do
        if #w.pending == 0 and not (w.chat and #w.chat > 0) then bagWatch[id] = nil end
    end
end

-- A watch still holds something when a slot waits for the bags or an own chat line has not been settled yet: a new
-- loot window of the same item must not replace it (the bag count it keeps is what those entries are measured by).
local function WatchIsBusy(w)
    if #w.pending > 0 then return true end
    local now = GetTime()
    for _, c in ipairs(w.chat or {}) do
        if now < c.deadline then return true end
    end
    return false
end

function ns.WatchBagItem(id)
    if not id or not IsInGroup() then return end
    local w = bagWatch[id]
    if w and WatchIsBusy(w) then return end
    local have = BagCount(id)
    if have and not IsUncountable(id) then
        bagWatch[id] = { base = have, confirmed = 0, pending = {} }
        ns.Debug("bag", "watch item %s: bags hold %d", id, have)
    else
        ns.Debug("bag", "item %s not watched (bag count %s)", id, have)
    end
end

-- Which of the waiting slots (list of {qty}) a bag growth of `avail` confirms: a subset adding up to exactly the
-- growth (the one with the fewest slots: fuzzing showed fewer over-credits than the most-slots choice), else none (growth nothing explains is not loot). Dynamic programming over
-- the quantities, bounded so a raid-sized pile of slots stays cheap. Returns indices in descending order so the
-- caller can remove them one by one.
local PICK_MAX_SLOTS, PICK_MAX_GROWTH = 40, 400
function ns.PickSlotsForGrowth(pending, avail)
    local n = #pending
    if n == 0 or avail <= 0 or n > PICK_MAX_SLOTS or avail > PICK_MAX_GROWTH then return {} end
    local count = { [0] = 0 }
    local took = {}
    for i = 1, n do
        local q = pending[i].qty
        local row = {}
        took[i] = row
        if q > 0 and q <= avail then
            for sum = avail, q, -1 do
                local base = count[sum - q]
                if base and (not count[sum] or base + 1 < count[sum]) then
                    count[sum] = base + 1
                    row[sum] = true
                end
            end
        end
    end
    local out = {}
    if not count[avail] then return out end
    local sum = avail
    for i = n, 1, -1 do
        if took[i][sum] then
            out[#out + 1] = i
            sum = sum - pending[i].qty
        end
    end
    return out
end

local function ProcessBagWatch(id, final)
    local w = bagWatch[id]
    -- A slot the chat line confirmed has no pending entry left but still waits for its share of the bag growth.
    if not w or (#w.pending == 0 and not (w.chat and #w.chat > 0)) then return end
    local have = BagCount(id)
    local pending = w.pending
    if not have then
        -- Cannot verify: better booked than lost.
        ns.Debug("bag", "item %s: bag count unavailable, booking %d waiting slots unverified", id, #pending)
        w.pending = {}
        for _, p in ipairs(pending) do
            p.fn()
        end
        return
    end
    -- Something left the bags (a potion drunk, a sale): the baseline follows, it can never be loot.
    if have < w.base + w.confirmed then w.base = have - w.confirmed end
    local avail = have - (w.base + w.confirmed)
    local now = GetTime()
    ns.Debug(
        "bag",
        "item %s: have %d base %d confirmed %d -> growth %d, slots waiting %s, chat lines waiting %d%s",
        id,
        have,
        w.base,
        w.confirmed,
        avail,
        pending,
        w.chat and #w.chat or 0,
        final and " (final)" or ""
    )
    -- Slots the chat line already confirmed take their share of the growth first (the line can precede the bags).
    -- Growth the slots cannot explain (a purchase, mail, a stack no window gave) must not confirm other players'
    -- slots: a set of entries is confirmed only when it adds up to the growth exactly. Own chat entries go first,
    -- then chat entries and waiting slots together; anything else waits for the next bag update or expires.
    local chat = w.chat
    if chat then
        for i = #chat, 1, -1 do
            if now >= chat[i].deadline then table.remove(chat, i) end
        end
        for _, i in ipairs(ns.PickSlotsForGrowth(chat, avail)) do
            local c = table.remove(chat, i)
            avail = avail - c.qty
            w.confirmed = w.confirmed + c.qty
            ns.Debug("bag", "item %s: growth confirms an own chat line x%d", id, c.qty)
        end
    end
    if avail > 0 and (#pending > 0 or (chat and #chat > 0)) then
        local pool = {}
        for _, c in ipairs(chat or {}) do
            pool[#pool + 1] = { qty = c.qty, chat = c }
        end
        for _, p in ipairs(pending) do
            pool[#pool + 1] = { qty = p.qty, slot = p }
        end
        for _, i in ipairs(ns.PickSlotsForGrowth(pool, avail)) do
            local e = pool[i]
            avail = avail - e.qty
            w.confirmed = w.confirmed + e.qty
            ns.Debug("bag", "item %s: growth confirms a %s x%d", id, e.chat and "chat line" or "slot", e.qty)
            if e.chat then
                for j, c in ipairs(chat) do
                    if c == e.chat then
                        table.remove(chat, j)
                        break
                    end
                end
            else
                for j, p in ipairs(pending) do
                    if p == e.slot then
                        table.remove(pending, j)
                        break
                    end
                end
                e.slot.fn()
            end
        end
    end
    -- What no slot and no line explains is not loot: the baseline absorbs it once nothing waits for the bags.
    if avail > 0 and #pending == 0 and not (w.chat and #w.chat > 0) then
        ns.Debug("bag", "item %s: growth %d explained by no slot, baseline absorbs it", id, avail)
        w.base = w.base + avail
    end
    for i = #pending, 1, -1 do
        if final or now >= pending[i].deadline then
            ns.Debug("bag", "item %s: slot x%d expired, not in the bags (taken by someone else)", id, pending[i].qty)
            if debug then Print("loot: slot not in the bags, taken by someone else:", pending[i].link) end
            table.remove(pending, i)
        end
    end
end

-- The player's own loot line names an item and quantity that really arrived: it confirms a waiting slot of the same
-- item and size without waiting for the bag count (which the line may precede). Returns true if a slot was confirmed.
function ns.ConfirmBagWatchSlot(id, qty)
    local w = bagWatch[id]
    if not w then return false end
    for i, p in ipairs(w.pending) do
        if p.qty == qty then
            table.remove(w.pending, i)
            w.chat = w.chat or {}
            w.chat[#w.chat + 1] = { qty = qty, deadline = GetTime() + PENDING_LOOT_TIMEOUT + 2 }
            ns.Debug("bag", "item %s: own chat line x%s confirms a waiting slot", id, qty)
            p.fn()
            return true
        end
    end
    ns.Debug("bag", "item %s: own chat line x%s matches no waiting slot (%s)", id, qty, w.pending)
    return false
end

-- An own loot line no slot explains (master loot, personal loot, a stack the window did not show) still grows the
-- bags: its quantity is reserved so the growth cannot confirm other players' waiting slots of the same item.
function ns.ReserveBagGrowth(id, qty)
    local w = id and bagWatch[id]
    if not w then return end
    w.chat = w.chat or {}
    w.chat[#w.chat + 1] = { qty = qty, deadline = GetTime() + PENDING_LOOT_TIMEOUT + 2, ghost = true }
    ns.Debug("bag", "item %s: reserved bag growth x%s for an own chat line", id, qty)
end

function ns.ProcessBagWatches()
    for id in pairs(bagWatch) do
        ProcessBagWatch(id)
    end
end

local function ConfirmInBags(id, qty, link, onConfirmed)
    local w = bagWatch[id]
    if not w then
        ns.Debug("bag", "item %s x%s: not watched (solo or uncountable), booked at once", id, qty)
        onConfirmed()
        return
    end
    local pendingEntry = { qty = qty, link = link, fn = onConfirmed, deadline = GetTime() + PENDING_LOOT_TIMEOUT }
    -- A reserved own line of the same size already vouches for this slot (the line preceded the window's clear).
    if w.chat then
        for i, c in ipairs(w.chat) do
            if c.ghost and c.qty == qty and GetTime() < c.deadline then
                c.ghost = nil
                ns.Debug("bag", "item %s x%s: vouched for by an earlier own chat line", id, qty)
                onConfirmed()
                return
            end
        end
    end
    w.pending[#w.pending + 1] = pendingEntry
    ns.Debug("bag", "item %s x%s: waiting for the bags (%d slots waiting)", id, qty, #w.pending)
    ProcessBagWatch(id)
    for _, delay in ipairs(PENDING_LOOT_RECHECK) do
        C_Timer.After(delay, function() ProcessBagWatch(id) end)
    end
end

local function HandleLootItem(category, link, quantity, creditSession, sources, isFromItem, watchId)
    local capturedGen = sessionGen
    local function record()
        local id0 = ns.ItemIDFromLink(link)
        -- A won roll already booked this item: only the tracker attribution is still missing.
        local alreadyBooked = ClaimItemCredit("slot", id0, quantity)
        local item = Item:CreateFromItemLink(link)
        if item:IsItemEmpty() then return end
        local zone = Where()
        local charKey = ns.CharKey()
        local done = false
        local function credit()
            if done then return end
            done = true
            local id = item:GetItemID() or id0
            local name = link:match("%[(.-)%]")
            local unit, vendorUnit, quality, source = ns.ItemValue(link)
            unit, vendorUnit = unit or 0, vendorUnit or 0
            if quality == nil and id and C_Item and C_Item.GetItemQualityByID then
                -- The 5 s fallback may run before the item is cached: the quality is known from its id alone.
                local okQ, q = pcall(C_Item.GetItemQualityByID, id)
                if okQ and type(q) == "number" then quality = q end
            end
            local value = unit * quantity
            local vendorValue = vendorUnit * quantity
            ns.Debug(
                "loot",
                "credit item %s x%d [%s] value %d (vendor %d, source %s, quality %s)%s",
                id,
                quantity,
                category,
                value,
                vendorValue,
                source,
                quality,
                alreadyBooked and ", already booked by another door" or ""
            )
            if not alreadyBooked then
                ns.Ledger.RecordLootItem(
                    category,
                    id,
                    link,
                    name,
                    quality,
                    quantity,
                    value,
                    vendorValue,
                    source,
                    zone,
                    charKey
                )
            end
            if ns.LootTracker and sources and #sources > 0 then
                ns.LootTracker.RecordItemSources(
                    sources,
                    category,
                    isFromItem,
                    id,
                    name,
                    quality,
                    quantity,
                    unit,
                    vendorUnit,
                    zone
                )
            end
            if alreadyBooked then
                QueueRefresh()
            elseif creditSession and capturedGen == sessionGen then
                CreditSessionItem(category, id, link, quality, quantity, value, vendorValue, source, zone, true)
            else
                QueueRefresh()
            end
        end
        item:ContinueOnItemLoad(credit)
        -- An item the client never loads must not vanish from the books: after 5 s it is booked from its link alone.
        C_Timer.After(5, credit)
    end
    if watchId then
        ConfirmInBags(watchId, quantity, link, record)
    else
        record()
    end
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
        ns.ResetBagWatch()
        if not running and Setting("autoStart") then Start("autostart-loot") end
        loot.category = ns.ClassifyLoot(slotCount, isFromItem)
        if ns.DebugEnabled() then
            ns.Debug(
                "loot",
                "window open: %s, %d slots, fromItem=%s, group=%s",
                loot.category,
                slotCount,
                isFromItem,
                IsInGroup()
            )
        end
        if debug then
            Print(
                "loot:",
                loot.category,
                "slots:",
                slotCount,
                "fromItem:",
                tostring(isFromItem),
                "source:",
                (GetLootSourceInfo(1))
            )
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
        if ns.LootTracker and ns.LootTracker.NoteWindowSources then ns.LootTracker.NoteWindowSources(sources) end
        if not loot.slots[slot] and slotType == SLOT_ITEM then
            local link = GetLootSlotLink(slot)
            local _, _, quantity = GetLootSlotInfo(slot)
            if link and not IsSecret(link) then
                local qty = (not IsSecret(quantity) and type(quantity) == "number" and quantity > 0) and quantity or 1
                loot.slots[slot] = { link = link, quantity = qty, sources = sources }
                local linkId = ns.ItemIDFromLink(link)
                ns.Debug("slot", "slot %d: item %s x%d", slot, linkId, qty)
                ns.WatchBagItem(linkId)
            end
        elseif not loot.moneySlots[slot] and slotType == SLOT_MONEY then
            local _, coinText = GetLootSlotInfo(slot)
            local copper = ns.Ledger and ns.Ledger.ParseMoneyText and ns.Ledger.ParseMoneyText(coinText) or 0
            if copper > 0 then
                loot.moneySlots[slot] = { copper = copper, sources = sources }
                ns.Debug("slot", "slot %d: money %d copper", slot, copper)
            end
        end
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
-- Completes the live session set (a new save, an older one, or the one of another character).
function ns.FillLiveSession()
    db.elapsed = db.elapsed or 0
    db.gold, db.coin, db.items = db.gold or {}, db.coin or {}, db.items or {}
    for _, category in ipairs(CATEGORIES) do
        db.gold[category] = db.gold[category] or 0
        db.coin[category] = db.coin[category] or 0
        db.items[category] = db.items[category] or {}
    end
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
    db.session.income = db.session.income or 0
    db.session.incomeByKind = db.session.incomeByKind or {}
end

local handlers = {}

function handlers.ADDON_LOADED(name)
    if name ~= ADDON then return end
    frame:UnregisterEvent("ADDON_LOADED")

    -- An empty save is a new install: only then the first-run defaults below apply (existing saves keep theirs).
    local freshInstall = type(GoldPerHourDB) ~= "table" or next(GoldPerHourDB) == nil
    GoldPerHourDB = type(GoldPerHourDB) == "table" and GoldPerHourDB or {}
    db = GoldPerHourDB
    ns.db = db
    ns.RepairSaved(db)
    db.herbSpells = db.herbSpells or {}
    db.miningSpells = db.miningSpells or {}
    db.itemOverrides = db.itemOverrides or {}
    db.settings = db.settings or {}
    -- A setting of the wrong type (or a number outside its range) would break the window setup on every login.
    for key, default in pairs(DEFAULTS) do
        local value = db.settings[key]
        if value ~= nil and (type(value) ~= type(default) or value ~= value) then db.settings[key] = nil end
    end
    for key, range in pairs(ns.SETTING_RANGES) do
        local value = db.settings[key]
        if type(value) == "number" then db.settings[key] = math.min(range[2], math.max(range[1], value)) end
    end
    if freshInstall then
        db.settings.autoStart = true
        db.settings.minDropValue = ns.NEW_INSTALL_MIN_DROP_VALUE
        db.settings.bagWarnSlots = ns.NEW_INSTALL_BAG_WARN_SLOTS
        db.welcomed = false
    elseif db.welcomed == nil then
        db.welcomed = true
    end
    -- Settings that no version knows (renamed or dropped keys) would otherwise stay in the file for good.
    -- Only a save of an older layout is cleaned: a newer file (downgrade, or a newer desktop app) keeps its keys.
    if (tonumber(db.schemaVersion) or 0) < SCHEMA_VERSION then
        for key in pairs(db.settings) do
            if DEFAULTS[key] == nil and key ~= "hiddenHudCats" then db.settings[key] = nil end
        end
    end
    -- The screenshot manifest is only for the desktop app right after a capture run.
    local manifest = db.captureManifest
    if type(manifest) == "table" and (tonumber(manifest.finishedEpoch) or 0) < time() - 7 * 86400 then
        db.captureManifest = nil
    end
    db.history = db.history or {}
    while #db.history > MAX_HISTORY do
        table.remove(db.history, 1)
    end
    EnsureHistoryIds()
    ns.FillLiveSession()
    db.version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version") or nil
    db.schemaVersion = math.max(tonumber(db.schemaVersion) or 0, SCHEMA_VERSION)

    ns.DebugInit(db.settings, DEFAULTS)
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
    ns.SwitchCharSession(db)
    Refresh()
end

-- Requests from the desktop app (AppRequest.lua in this folder, read by the client on /reload).
local function ApplySettings(s)
    for key, default in pairs(DEFAULTS) do
        local value = s[key]
        if value ~= nil and type(value) == type(default) then db.settings[key] = value end
    end
    db.settings.scale = math.min(2, math.max(0.5, Setting("scale")))
    db.settings.statsScale = math.min(1.4, math.max(0.8, Setting("statsScale")))
    db.settings.hudAlpha = math.min(1, math.max(0.4, Setting("hudAlpha")))
    db.settings.tooltipItems = math.min(30, math.max(1, math.floor(Setting("tooltipItems"))))
    if not (ns.VALID_PRICE_SOURCES and ns.VALID_PRICE_SOURCES[db.settings.priceSource]) then
        db.settings.priceSource = "auto"
    end
    if db.settings.idlePauseMinutes ~= nil then
        db.settings.idlePauseMinutes = math.min(60, math.max(0, math.floor(db.settings.idlePauseMinutes)))
    end
    if not ns.IsLanguage(db.settings.language) then db.settings.language = "auto" end
    local hm = db.settings.hudMetric
    if hm ~= "xp" and hm ~= "honor" and hm ~= "rep" and hm ~= "cash" then db.settings.hudMetric = "gold" end
    if db.settings.ahMinValue ~= nil then db.settings.ahMinValue = math.max(0, math.floor(db.settings.ahMinValue)) end
    for key, range in pairs({
        goalGoldPerHour = ns.SETTING_RANGES.goalGoldPerHour,
        goalDailyGold = ns.SETTING_RANGES.goalDailyGold,
        bagWarnSlots = ns.SETTING_RANGES.bagWarnSlots,
    }) do
        if db.settings[key] ~= nil then
            db.settings[key] = math.min(range[2], math.max(range[1], math.floor(db.settings[key])))
        end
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
    if s.language ~= nil then ns.ApplyLanguage() end
    if s.shown ~= nil then db.hidden = not s.shown or nil end
    ns.DebugApply("app")
    -- Scale, theme, title bar, minimap button, visibility and tracking: the same path as the settings page.
    ns.ApplyLiveSettings()
end

local ACTIONS = {
    start = function() Start("app-request") end,
    stop = function() Stop(nil, "app-request") end,
    reset = function() Reset() end,
    resetglobal = function()
        if ns.Metrics then ns.Metrics.ResetGlobal() end
    end,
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
        if not ns.DeleteHistorySession(r.sessionId, r.sessionStarted) then error("session not found") end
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
    ns.Debug("session", "app request %s: action=%s settings=%s ok=%s", r.id, r.action, r.settings ~= nil, ok)
    if not ok then
        result.error = tostring(err)
        ns.Debug("err", "app request failed: %s", result.error)
        Print(L.requestFailed:format(result.error))
    end
    db.lastRequest = result
    Refresh()
    return handledAction
end

local entered = false
function handlers.PLAYER_ENTERING_WORLD(_, isReloadingUi)
    if ns.DebugEnabled() then
        ns.Debug("session", "entering world: reload=%s zone=%s", isReloadingUi, GetRealZoneText and GetRealZoneText())
    end
    ns.Ledger.CheckInstance()
    ns.Ledger.ClearContexts() -- a loading screen closes every vendor/bank/mail window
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
    if db.welcomed == false then
        db.welcomed = true
        Print(L.welcome)
    end
    if shouldResume and not requestActed and not running and Setting("resumeAfterReload") then
        Start("reload-resume")
        Print(L.resumed)
    end
    ns.PriceAge.OnLogin()
    SyncHudUpdater()
    Refresh()
end

function handlers.ZONE_CHANGED_NEW_AREA() ns.Ledger.CheckInstance() end

function handlers.PLAYER_LOGOUT()
    -- GetTime() does not survive a logout, so the session pauses. On /reload it continues (resumeAfterReload).
    -- Do NOT call GetMoney() here: WoW Forever tears down character money before PLAYER_LOGOUT.
    if ns.Capture then ns.Capture.Stop() end
    ns.Wealth.FlushPending()
    if ns.Metrics then ns.Metrics.StopGlobal() end
    -- An auto-pause (AFK/idle) is not a decision of the player: a /reload keeps that session running too.
    db.resume = (running or afkPaused) or nil
    ns.Debug("session", "logout: running=%s afkPaused=%s", running, afkPaused)
    Stop(nil, "logout")
    db.updated = time()
    ns.DebugFooter(db)
end

local function HandleSpellCast(unit, spellID)
    if unit ~= "player" then return end
    local kind = ns.OnSpellCast(spellID, db)
    if debug and not IsSecret(spellID) then
        Print(
            "cast:",
            spellID,
            C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID),
            kind and ("(" .. kind .. ")") or ""
        )
    end
end

function handlers.UNIT_SPELLCAST_SENT(unit, target, castGUID, spellID)
    if unit == "player" then MarkActivity() end
    HandleSpellCast(unit, spellID)
    if unit == "player" and ns.SpellKind(spellID, db) == "enchanting" then
        ns.Debug("bag", "disenchant cast on %s", target)
        ns.Bags.DisenchantStarted(castGUID)
    end
end

function handlers.UNIT_SPELLCAST_SUCCEEDED(unit, castGUID, spellID)
    HandleSpellCast(unit, spellID)
    if unit == "player" and ns.SpellKind(spellID, db) == "enchanting" then ns.Bags.DisenchantSucceeded(castGUID) end
end

function handlers.UNIT_SPELLCAST_FAILED(unit, castGUID, spellID)
    if unit == "player" then ns.OnSpellCastFailed(spellID, db) end
    if unit == "player" and ns.SpellKind(spellID, db) == "enchanting" then ns.Bags.DisenchantFailed(castGUID) end
end

function handlers.UNIT_SPELLCAST_INTERRUPTED(unit, castGUID, spellID)
    if unit == "player" then ns.OnSpellCastFailed(spellID, db) end
    if unit == "player" and ns.SpellKind(spellID, db) == "enchanting" then ns.Bags.DisenchantFailed(castGUID) end
end

function handlers.PLAYER_FLAGS_CHANGED(unit)
    if unit ~= "player" or not db or not Setting("afkAutoPause") then return end
    local isAfk = UnitIsAFK and UnitIsAFK("player")
    if ns.IsSecret(isAfk) then return end
    if isAfk and running then
        Stop(true, "afk")
        ns.AutoPauseNotice(L.afkPaused)
    elseif not isAfk then
        TryAfkResume()
    end
end

-- Moving, fighting, quests and vendors count as activity for the idle auto-pause, not just loot and casts.
function handlers.PLAYER_STARTED_MOVING() MarkActivity() end
function handlers.PLAYER_REGEN_DISABLED() MarkActivity() end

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
        local id = ns.ItemIDFromLink(entry.link)
        ns.Debug(
            "slot",
            "slot %d cleared: item %s x%d (window %s)",
            slot,
            id,
            entry.quantity,
            loot.open and "open" or "closed"
        )
        HandleLootItem(
            loot.category or ns.WorldCategory(),
            entry.link,
            entry.quantity,
            running,
            entry.sources,
            loot.isFromItem,
            id
        )
        return
    end
    local moneyEntry = loot.moneySlots[slot]
    if moneyEntry then
        loot.moneySlots[slot] = nil
        loot.anyCleared = true
        ns.Debug("slot", "slot %d cleared: money %d copper", slot, moneyEntry.copper)
        if ns.LootTracker then
            ns.LootTracker.RecordSlotMoney(
                moneyEntry.sources,
                moneyEntry.copper,
                loot.category or ns.WorldCategory(),
                loot.isFromItem,
                Where()
            )
        end
    end
end

-- The mob tracker records nothing while trackAlways is off, so watching units is wasted work then (nameplates
-- fire constantly in a dungeon pull).
local function Observing() return ns.LootTracker and db and Setting("trackAlways") end

function handlers.PLAYER_TARGET_CHANGED()
    if Observing() then ns.LootTracker.ObserveUnit("target") end
end

function handlers.UPDATE_MOUSEOVER_UNIT()
    if Observing() then ns.LootTracker.ObserveMouseover() end
end

function handlers.NAME_PLATE_UNIT_ADDED(unit)
    if Observing() then ns.LootTracker.ObserveUnit(unit) end
end

function handlers.PLAYER_SOFT_INTERACT_CHANGED()
    if Observing() then ns.LootTracker.ObserveUnit("softinteract") end
end

function handlers.PARTY_KILL(attackerGUID, targetGUID)
    if Observing() then ns.LootTracker.OnUnitEventGuid(targetGUID, attackerGUID) end
end

function handlers.UNIT_DIED(unitGUID)
    if Observing() then ns.LootTracker.OnUnitEventGuid(unitGUID) end
end

function handlers.LOOT_CLOSED()
    -- Slots are wiped on the next open, so a late LOOT_SLOT_CLEARED still counts.
    if loot.open and ns.DebugEnabled() then
        local waiting = 0
        for _ in pairs(loot.slots) do
            waiting = waiting + 1
        end
        ns.Debug(
            "loot",
            "window closed: %s, %d item slots never cleared, anyCleared=%s",
            loot.category,
            waiting,
            loot.anyCleared
        )
    end
    loot.open = false
    loot.closedAt = GetTime()
    loot.moneyUntil = GetTime() + MONEY_GRACE
    ns.ClearGatherCast()
end

function handlers.LOOT_ITEM_ROLL_WON(itemLink, rollQuantity)
    local qty = (not IsSecret(rollQuantity) and type(rollQuantity) == "number" and rollQuantity > 0) and rollQuantity
        or 1
    if ns.DebugEnabled() then
        ns.Debug("roll", "roll won: item %s x%d", not IsSecret(itemLink) and ns.ItemIDFromLink(itemLink) or nil, qty)
    end
    if not IsSecret(itemLink) and ClaimItemCredit("roll", ns.ItemIDFromLink(itemLink), qty) then
        -- The loot window already booked this item; the run still needs to know it was a won roll.
        if db and db.activeRun then db.activeRun.rollsWon = (db.activeRun.rollsWon or 0) + 1 end
        return
    end
    ns.Ledger.OnLootRollWon(itemLink, rollQuantity, CreditSessionItem)
end

-- A loot window slot of this item and size that has not been cleared yet: the slot door will book it.
-- With `orClosed` a window closed within the last 10 s counts too: closing keeps the uncleared slots, and a late
-- LOOT_SLOT_CLEARED still books them.
local function SlotStillWaiting(id, qty, orClosed)
    if not (loot.open or (orClosed and loot.closedAt and GetTime() - loot.closedAt <= 10)) then return false end
    for _, entry in pairs(loot.slots) do
        if entry.quantity == qty and ns.ItemIDFromLink(entry.link) == id then return true end
    end
    return false
end

-- The doors that already know this item: an entry another door booked, or a cleared slot waiting for its proof.
-- Loot of the window that just closed keeps its category (gathering or skinning in a dungeon is not "dungeon").
local function OwnLootCategory()
    if loot.category and (loot.open or (loot.closedAt and GetTime() - loot.closedAt <= 10)) then
        return loot.category
    end
    return nil
end

local function ResolveOwnLoot(id, qty, link)
    if JoinChatCredit(id, qty) then
        ns.Debug("chat", "own line item %s x%s: joined an entry another door booked", id, qty)
        return true
    end
    if ns.ConfirmBagWatchSlot(id, qty) then
        ns.Debug("chat", "own line item %s x%s: confirmed a waiting slot", id, qty)
        -- The slot may have joined an entry that already carries the chat kind (an earlier item of the same id and
        -- size): then this chat line has nothing left to join and the item must be booked here.
        if not ClaimItemCredit("chat", id, qty) then
            ns.Ledger.OnLootRollWon(link, qty, CreditSessionItem, true, OwnLootCategory())
        end
        return true
    end
    return false
end

-- After a moment of settling the line is booked here, unless a door took it. A window slot of the same item and size
-- still open may be this item (it clears soon) or another player's: it gets one more settle period, then the line
-- counts (a slot that clears later joins this entry instead of booking twice).
local function SettleOwnLoot(link, id, qty, attempt)
    C_Timer.After(CHAT_SETTLE, function()
        if ResolveOwnLoot(id, qty, link) then return end
        if attempt < 1 and SlotStillWaiting(id, qty) then
            ns.Debug("chat", "settle item %s x%s: a window slot of this size is still open, waiting once more", id, qty)
            SettleOwnLoot(link, id, qty, attempt + 1)
            return
        end
        if ClaimItemCredit("chat", id, qty, not SlotStillWaiting(id, qty, true)) then
            ns.Debug("chat", "settle item %s x%s: joined an entry of another door", id, qty)
            return
        end
        ns.Debug("chat", "settle item %s x%s: booked from the chat line (attempt %d)", id, qty, attempt)
        ns.Ledger.OnLootRollWon(link, qty, CreditSessionItem, true, OwnLootCategory())
    end)
end

-- The player's own "You receive loot: [item]x3." line. Only the player's own lines match (see Ledger.ParseOwnLoot).
-- It confirms a waiting group slot; a line no door booked within a moment (master loot handed to the player,
-- personal loot, bonus roll, a slot the snapshot missed) is booked here through the roll path.
function handlers.CHAT_MSG_LOOT(text)
    if not db then return end
    local link, qty = ns.Ledger.ParseOwnLoot(text)
    if not link then return end
    local id = ns.ItemIDFromLink(link)
    ns.Debug("chat", "own loot line: item %s x%s", id, qty)
    if ResolveOwnLoot(id, qty, link) then return end
    ns.ReserveBagGrowth(id, qty)
    SettleOwnLoot(link, id, qty, 0)
end

function handlers.BAG_UPDATE_DELAYED()
    ns.Bags.Invalidate() -- the bag summary of the HUD tooltip and dashboard is rescanned on its next use
    ns.Bags.CheckWarn()
    ns.ProcessBagWatches()
    ns.Bags.CheckDisenchant()
end

function handlers.CHAT_MSG_MONEY(text) ns.Ledger.OnChatMsgMoney(text, loot, CreditSessionMoney) end

function handlers.PLAYER_MONEY()
    local money = GetMoney()
    if type(money) ~= "number" or IsSecret(money) then return end
    local delta = lastMoney and (money - lastMoney) or 0
    lastMoney = money
    if delta ~= 0 then
        ns.Ledger.OnPlayerMoney(delta, loot, CreditSessionMoney)
        ns.Wealth.OnMoneyChanged()
        -- Passive gold (mail, a split from a group member) is no sign of the player being back: vendor, mail and
        -- auction house use are marked by their own events.
        QueueRefresh()
    end
end

function handlers.ACCOUNT_MONEY()
    ns.Wealth.OnAccountMoney()
    QueueRefresh()
end

function handlers.QUEST_TURNED_IN(questID, xpReward, moneyReward)
    MarkActivity()
    ns.Ledger.OnQuestTurnedIn(questID, xpReward, moneyReward)
    if ns.Metrics then ns.Metrics.OnQuestTurnedIn(questID, xpReward) end
end

function handlers.PLAYER_XP_UPDATE()
    if ns.Metrics then ns.Metrics.OnXPUpdate() end
end
function handlers.PLAYER_LEVEL_UP()
    if ns.Metrics then ns.Metrics.OnXPUpdate() end
end
function handlers.UPDATE_EXHAUSTION()
    if ns.Metrics then ns.Metrics.OnExhaustionUpdate() end
end
function handlers.CHAT_MSG_COMBAT_XP_GAIN(text)
    if ns.Metrics then ns.Metrics.OnChatMsgXP(text) end
end
function handlers.CURRENCY_DISPLAY_UPDATE(currencyType, quantity, quantityChange)
    if ns.Metrics then ns.Metrics.OnCurrencyUpdate(currencyType, quantity, quantityChange) end
end
function handlers.CHAT_MSG_COMBAT_HONOR_GAIN(text)
    if ns.Metrics then ns.Metrics.OnChatMsgHonor(text) end
end
function handlers.HONOR_XP_UPDATE()
    if ns.Metrics then ns.Metrics.OnHonorXPUpdate() end
end
function handlers.UPDATE_FACTION()
    if ns.Metrics then ns.Metrics.OnFactionUpdate() end
end
function handlers.FACTION_STANDING_CHANGED(factionID)
    if ns.Metrics then ns.Metrics.OnFactionUpdate(factionID) end
end
function handlers.MAJOR_FACTION_RENOWN_LEVEL_CHANGED()
    if ns.Metrics then ns.Metrics.OnFactionUpdate() end
end
function handlers.CHAT_MSG_COMBAT_FACTION_CHANGE(text)
    if ns.Metrics then ns.Metrics.OnChatMsgFaction(text) end
end

function handlers.CHAT_MSG_SYSTEM(text)
    if ns.Ledger and ns.Ledger.OnSystemMessage then ns.Ledger.OnSystemMessage(text) end
    if ns.Metrics and ns.Metrics.OnExploreMessage then ns.Metrics.OnExploreMessage(text) end
end

-- "Discovered <zone>: <n> experience gained" is shown as an info message on some clients instead of in chat.
function handlers.UI_INFO_MESSAGE(_, message)
    if ns.Metrics and ns.Metrics.OnExploreMessage then ns.Metrics.OnExploreMessage(message) end
end

function handlers.MERCHANT_SHOW()
    MarkActivity()
    ns.Ledger.SetContext("merchant", true) -- first: the sale below must be booked as vendor income
    ns.Bags.SellJunk()
end
function handlers.MERCHANT_CLOSED()
    ns.Ledger.SetContext("merchant", false)
    ns.Bags.Invalidate()
    ns.Bags.CheckWarn(true) -- re-arms the "bags almost full" warning after selling
end
function handlers.MAIL_SHOW()
    MarkActivity()
    ns.Ledger.SetContext("mail", true)
end
function handlers.MAIL_CLOSED() ns.Ledger.SetContext("mail", false) end
function handlers.MAIL_INBOX_UPDATE() ns.Ledger.ScanPendingInbox() end
function handlers.AUCTION_HOUSE_SHOW()
    MarkActivity()
    ns.Ledger.SetContext("ah", true)
end
-- Crafting and banking are real play too: they must not look idle to the idle auto-pause.
function handlers.TRADE_SKILL_SHOW() MarkActivity() end
function handlers.BANKFRAME_OPENED() MarkActivity() end
function handlers.AUCTION_HOUSE_CLOSED() ns.Ledger.SetContext("ah", false) end
function handlers.AUCTION_HOUSE_AUCTION_CREATED() ns.Ledger.OnAuctionCreated() end
function handlers.OWNED_AUCTIONS_UPDATED() ns.Ledger.ScanOwnedAuctions() end
function handlers.TAXIMAP_OPENED() ns.Ledger.SetContext("taxi", true) end
function handlers.TAXIMAP_CLOSED() ns.Ledger.SetContext("taxi", false) end
function handlers.TRAINER_SHOW() ns.Ledger.SetContext("trainer", true) end
function handlers.TRAINER_CLOSED() ns.Ledger.SetContext("trainer", false) end
function handlers.TRADE_SHOW()
    MarkActivity()
    ns.Ledger.SetContext("trade", true)
end
function handlers.TRADE_CLOSED() ns.Ledger.SetContext("trade", false) end
function handlers.BARBER_SHOP_OPEN() ns.Ledger.SetContext("barber", true) end
function handlers.BARBER_SHOP_CLOSE() ns.Ledger.SetContext("barber", false) end
function handlers.PET_STABLE_SHOW() ns.Ledger.SetContext("stable", true) end
function handlers.PET_STABLE_CLOSED() ns.Ledger.SetContext("stable", false) end
function handlers.CONFIRM_TALENT_WIPE(cost) ns.Ledger.OnRespecConfirm(cost) end
function handlers.PLAYER_INTERACTION_MANAGER_FRAME_SHOW(itype) ns.Ledger.OnPlayerInteraction(itype, true) end
function handlers.PLAYER_INTERACTION_MANAGER_FRAME_HIDE(itype) ns.Ledger.OnPlayerInteraction(itype, false) end
function handlers.SCREENSHOT_SUCCEEDED()
    if ns.Capture then ns.Capture.OnScreenshot(true) end
end
function handlers.SCREENSHOT_FAILED()
    if ns.Capture then ns.Capture.OnScreenshot(false) end
end
function handlers.GLOBAL_MOUSE_DOWN()
    if filterMenu and filterMenu:IsShown() and filterMenu.IsMouseOver and menuButton.IsMouseOver then
        if not filterMenu:IsMouseOver() and not menuButton:IsMouseOver() then filterMenu:Close() end
    end
end

frame:SetScript("OnEvent", function(_, event, ...)
    local fn = handlers[event]
    if not fn then return end
    -- With the debug log on, errors and slow handlers are recorded (the error still reaches the game's handler).
    if ns.DebugEnabled() then return ns.DebugDispatch(event, fn, ...) end
    fn(...)
end)
-- These fire for every unit in the group, raid and on every nameplate; only the player's own matter.
local PLAYER_ONLY_EVENTS = {
    UNIT_SPELLCAST_SENT = true,
    UNIT_SPELLCAST_SUCCEEDED = true,
    UNIT_SPELLCAST_FAILED = true,
    UNIT_SPELLCAST_INTERRUPTED = true,
    PLAYER_FLAGS_CHANGED = true,
}
for event in pairs(handlers) do
    if event ~= "GLOBAL_MOUSE_DOWN" then
        if PLAYER_ONLY_EVENTS[event] and frame.RegisterUnitEvent then
            if not pcall(frame.RegisterUnitEvent, frame, event, "player") then
                pcall(frame.RegisterEvent, frame, event)
            end
        else
            pcall(frame.RegisterEvent, frame, event)
        end
    end
end

---------------------------------------------------------------------------
-- Interaction
---------------------------------------------------------------------------
StartMoving = function()
    if Setting("hudLocked") then return end
    frame:StartMoving()
end

local titleButtons = { toggleButton, menuButton, closeButton }
local hudHovered, hudMenuOpen = false, false
SyncTitleBarVisibility = function()
    local menuOpen = hudMenuOpen or (filterMenu and filterMenu:IsShown())
    local hide = Setting("hudAutoHideBar") and not hudHovered and not menuOpen
    local alpha = hide and 0 or 1
    for _, b in ipairs(titleButtons) do
        if b.SetAlpha then b:SetAlpha(alpha) end
        if b.EnableMouse then b:EnableMouse(not hide) end
    end
    -- The whole HUD: solid under the mouse and while one of its menus is open, so it stays readable and usable.
    if frame.SetAlpha then frame:SetAlpha((hudHovered or menuOpen) and 1 or Setting("hudAlpha")) end
end

local function SetHudHovered(on)
    hudHovered = on and true or false
    SyncTitleBarVisibility()
end

-- Leaving the frame for one of its own children (bars, headline) must not count as leaving the HUD.
HudLeave = function()
    if frame.IsMouseOver and frame:IsMouseOver() then return end
    SetHudHovered(false)
end

StopMoving = function()
    frame:StopMovingOrSizing()
    local point, _, relativePoint, x, y = frame:GetPoint()
    if point then db.pos = { point, relativePoint, x, y } end
    if filterMenu and filterMenu:IsShown() then filterMenu:Position() end
end

HideTooltip = function()
    tooltip.owner, tooltip.category, tooltip.metric = nil, nil, nil
    GameTooltip:Hide()
end

-- Both menus lie outside the HUD: when one closes, the mouse may have left the window without an OnLeave.
SyncMenuButton = function()
    menuButton:setActive(hudMenuOpen or (filterMenu and filterMenu:IsShown()))
    if not (frame.IsMouseOver and frame:IsMouseOver()) then hudHovered = false end
    SyncTitleBarVisibility()
end

-- Entries of the HUD menu for UI.PopupMenu: everything that is not worth a button of its own.
function ns.HudMenuEntries()
    local entries = {
        { text = L.hudDisplay .. "...", tip = L.hudDisplayTip, onClick = function() filterMenu:Open() end },
        {
            text = L.trackerTitle,
            tip = L.trackerTip,
            checked = ns.LootTrackerUI and ns.LootTrackerUI.IsShown() or false,
            onClick = function()
                if ns.LootTrackerUI then ns.LootTrackerUI.Toggle() end
            end,
        },
        { text = L.stats, tip = L.statsTip, onClick = function() ns.Stats.Toggle() end },
        {
            text = L.endSession,
            tip = L.resetTip,
            disabled = not HasSession(),
            onClick = function()
                if HasSession() then StaticPopup_Show("GOLDPERHOUR_RESET") end
            end,
        },
        { text = L.hudMenuHeadline, header = true, separator = true },
    }
    local current = Setting("hudMetric")
    for _, def in ipairs(METRIC_TOGGLE_DEFS) do
        entries[#entries + 1] = {
            text = L[def.labelKey],
            radio = true,
            checked = current == def.key,
            onClick = function()
                db.settings.hudMetric = def.key
                Refresh()
                if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
            end,
        }
    end
    entries[#entries + 1] =
        { text = L.tabSettings, separator = true, onClick = function() ns.Stats.Show("settings") end }
    entries[#entries + 1] =
        { text = L.feedback .. "...", tip = L.feedbackTip, onClick = function() ns.Feedback.Show() end }
    return entries
end

OpenHudMenu = function()
    if not db then return end
    HideTooltip()
    filterMenu:Close()
    ns.StatsUI.PopupMenu.Open(menuButton, ns.HudMenuEntries(), {
        alignRight = true,
        onClose = function()
            hudMenuOpen = false
            SyncMenuButton()
        end,
    })
    hudMenuOpen = true
    SyncMenuButton()
end

-- Buttons swallow the right-click of the window below them, so each one passes it on to the menu.
local function OnButtonClick(button, onLeft)
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:SetScript("OnClick", function(self, mouseButton)
        if mouseButton == "RightButton" then
            OpenHudMenu()
        else
            onLeft(self)
        end
    end)
end

-- Hover paint of the flat buttons plus a tooltip (their own scripts are replaced here).
local function OnButtonHover(button, showTooltip)
    button:SetScript("OnEnter", function(self)
        self.hovered = true
        self:paint()
        showTooltip(self)
    end)
    button:SetScript("OnLeave", function(self)
        self.hovered = false
        self:paint()
        HideTooltip()
    end)
end

headlineButton:SetScript("OnDragStart", StartMoving)
headlineButton:SetScript("OnDragStop", StopMoving)
OnButtonClick(headlineButton, function() ns.Stats.ShowSessionRates(Setting("hudMetric")) end)
headlineButton:SetScript("OnEnter", function(self)
    local m = Setting("hudMetric")
    ShowTooltip(self, nil, m ~= "gold" and m or nil)
end)
headlineButton:SetScript("OnLeave", function()
    HideTooltip()
    HudLeave()
end)

frame:SetScript("OnDragStart", StartMoving)
frame:SetScript("OnDragStop", StopMoving)
frame:SetScript("OnShow", function()
    -- Whatever showed the frame (slash command, settings, screenshot capture): rebuild it at once.
    lastBarKey = nil
    if db then
        SyncHudUpdater()
        Refresh()
    end
end)
-- Whatever hid the window (close button, key binding, settings, capture): its menus go with it.
frame:SetScript("OnHide", function()
    if filterMenu:IsShown() then filterMenu:Close() end
    if hudMenuOpen then ns.StatsUI.PopupMenu.Close() end
end)
frame:SetScript("OnMouseUp", function(_, button)
    if button == "RightButton" then OpenHudMenu() end
end)
frame:SetScript("OnEnter", function(self)
    SetHudHovered(true)
    ShowTooltip(self)
end)
frame:SetScript("OnLeave", function()
    HudLeave()
    HideTooltip()
end)

-- Periodic ticker (runs even while the window is hidden): session curve, AFK/idle auto-pause, global tracking, wealth & zone time.
local zoneTickAccum = 0
C_Timer.NewTicker(5, function()
    if running then
        if Setting("afkAutoPause") then
            local isAfk = UnitIsAFK and UnitIsAFK("player")
            local idleMins = tonumber(Setting("idlePauseMinutes")) or 0
            -- Flying, riding and fighting without pressing a key or opening a window are activity too.
            if idleMins > 0 then
                local speed = GetUnitSpeed and GetUnitSpeed("player")
                local fighting = UnitAffectingCombat and UnitAffectingCombat("player")
                if
                    (type(speed) == "number" and not ns.IsSecret(speed) and speed > 0)
                    or (not ns.IsSecret(fighting) and fighting)
                then
                    MarkActivity()
                end
            end
            local idleExceeded = idleMins > 0
                and lastActivityAt > 0
                and ((GetTime() - lastActivityAt) >= (idleMins * 60))
            if (not ns.IsSecret(isAfk) and isAfk) or idleExceeded then
                Stop(true, idleExceeded and "idle" or "afk")
                ns.AutoPauseNotice(L.afkPaused)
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
    if ns.Metrics then
        ns.Metrics.OnTicker(5)
        ns.Metrics.CheckGoals()
    end
    ns.Wealth.OnTicker()
    zoneTickAccum = zoneTickAccum + 5
    if zoneTickAccum >= 60 then
        ns.Ledger.TickZone(zoneTickAccum)
        zoneTickAccum = 0
    end
end)

OnButtonClick(closeButton, function()
    GameTooltip:Hide()
    SetVisible(false)
end)
closeButton:SetScript("OnEnter", function(self) ButtonTooltip(self, L.close, L.closeTip, "/gph hide") end)
closeButton:SetScript("OnLeave", HideTooltip)

OnButtonClick(toggleButton, function(self)
    if running then
        Stop()
    else
        Start()
    end
    if GameTooltip:IsOwned(self) then ToggleTooltip(self) end
end)
OnButtonHover(toggleButton, ToggleTooltip)

OnButtonClick(menuButton, function() OpenHudMenu() end)
OnButtonHover(menuButton, function(self) ButtonTooltip(self, L.hudMenu, L.hudMenuTip) end)

OnButtonClick(dashboardButton, function() ns.Stats.Toggle() end)
OnButtonHover(
    dashboardButton,
    function(self) ButtonTooltip(self, L.stats, L.statsTip, "/gph stats", "ANCHOR_BOTTOM") end
)
dashboardButton:RegisterForDrag("LeftButton")
dashboardButton:SetScript("OnDragStart", StartMoving)
dashboardButton:SetScript("OnDragStop", StopMoving)

for _, b in ipairs({ toggleButton, menuButton, closeButton, dashboardButton }) do
    b:HookScript("OnEnter", function() SetHudHovered(true) end)
    b:HookScript("OnLeave", function() HudLeave() end)
end

function GoldPerHour_OnAddonCompartmentClick(_, button)
    if button == "RightButton" then
        ns.Stats.Toggle()
    else
        SetVisible(not frame:IsShown())
    end
end

-- Key bindings (Bindings.xml): the same actions as the slash commands.
function GoldPerHour_ToggleHud()
    if db then SetVisible(not frame:IsShown()) end
end
function GoldPerHour_ToggleSession()
    if not db then return end
    if running then
        Stop()
    else
        Start()
    end
end
function GoldPerHour_ToggleDashboard()
    if db and ns.Stats then ns.Stats.Toggle() end
end
function GoldPerHour_ToggleTracker()
    if db and ns.LootTrackerUI then ns.LootTrackerUI.Toggle() end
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

function GoldPerHour_OnAddonCompartmentLeave() GameTooltip:Hide() end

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
                if running then
                    Stop()
                else
                    Start()
                end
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

-- LibStub is a table with a __call metamethod in the real client (a plain function in some embeds), so it is
-- never tested with type(...) == "function".
local function GetLDB()
    if not LibStub then return nil end
    local ok, ldb
    if type(LibStub) == "table" and type(LibStub.GetLibrary) == "function" then
        ok, ldb = pcall(LibStub.GetLibrary, LibStub, "LibDataBroker-1.1", true)
    else
        ok, ldb = pcall(LibStub, "LibDataBroker-1.1", true)
    end
    return ok and ldb or nil
end

local function InitLDB()
    if ldbObj then return end
    local ldb = GetLDB()
    if type(ldb) ~= "table" or type(ldb.NewDataObject) ~= "function" then return end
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
        if type(todayLoot) == "function" then todayLoot = todayLoot() end
        ldbObj.text = Money(todayLoot or 0)
    end
end

local function FormatAgeShort(sec)
    if type(sec) ~= "number" then return "?" end
    if sec < 3600 then return L.ageMinutes:format(math.floor(sec / 60)) end
    if sec < 86400 then return L.ageHours:format(math.floor(sec / 3600)) end
    return L.ageDays:format(math.floor(sec / 86400))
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

-- The session a name/category command edits: the current one, else the newest archived one (and then say so).
local function SessionTarget()
    if HasSession() then return "current" end
    local last = db.history and db.history[#db.history]
    if last then return last, L.editingArchived:format(last.id or 0) end
    return nil
end

local function SessionCategoryKnown(cat)
    for _, c in ipairs(ns.SESSION_CATEGORIES) do
        if c == cat then return true end
    end
    return false
end

local function SessionCategoryLabels()
    local out = {}
    for _, c in ipairs(ns.SESSION_CATEGORIES) do
        out[#out + 1] = c
    end
    return out
end

local function PrintStatus()
    if not HasSession() then
        Print(IdleText())
        return
    end
    local total = TotalGold()
    local elapsed = Elapsed()
    local rate = elapsed >= WARMUP and (Money(PerHour(total)) .. "/h") or "--"
    Print(
        ("%s (%s): %s · %s · %s"):format(
            L.session,
            running and L.running or L.paused,
            Money(total),
            rate,
            Clock(elapsed)
        )
    )
    local cashNet, _, cashIncome = ns.SessionCash()
    if cashIncome > 0 then
        local cashRate = elapsed >= WARMUP and (" · " .. ns.Cash.Signed(cashNet / elapsed * 3600) .. "/h") or ""
        Print(L.metricCash .. ": " .. ns.Cash.Signed(cashNet, true) .. cashRate)
    end
    local M = ns.Metrics
    if M then
        local parts = {}
        for _, metric in ipairs({ "gold", "xp", "honor", "rep" }) do
            local snapValue = metric == "gold" and total or (db.session and db.session[metric]) or 0
            if snapValue > 0 then parts[#parts + 1] = M.RateStatusText(metric) end
        end
        if #parts > 0 then Print(L.statusRates:format(table.concat(parts, " | "))) end
        for _, row in ipairs(M.GoalLines()) do
            Print(row.label .. ": " .. row.text)
        end
    end
end

local function PrintSessionList()
    local history = db.history or {}
    if #history == 0 then
        Print(L.sessionsNone)
        return
    end
    Print(L.sessionsHeader)
    local shown = 0
    for i = #history, 1, -1 do
        local h = history[i]
        local gold = 0
        for _, v in pairs(h.gold or {}) do
            gold = gold + (tonumber(v) or 0)
        end
        Print(
            ("  #%d %s · %s · %s"):format(
                h.id or 0,
                h.name or date("%Y-%m-%d %H:%M", h.started or h.archived or 0),
                Money(gold),
                Clock(h.elapsed or 0)
            )
        )
        shown = shown + 1
        if shown >= 10 then break end
    end
end

-- /gph herbid|miningid <id> adds a spell, -<id> or "remove <id>" takes it out again, "list" prints them.
-- Returns false for an argument it does not understand, so the usage text appears.
local function CustomSpellCommand(tbl, label, addedFmt, arg)
    local lowered = (arg or ""):lower()
    if lowered == "list" then
        local ids = {}
        for id in pairs(tbl) do
            ids[#ids + 1] = id
        end
        table.sort(ids)
        if #ids == 0 then
            Print(L.customSpellsNone:format(label))
        else
            Print(L.customSpellsList:format(label, table.concat(ids, ", ")))
        end
        return true
    end
    local removeId = PositiveInt(lowered:match("^%-(%d+)$") or lowered:match("^remove%s+(%d+)$"))
    if removeId then
        tbl[removeId] = nil
        Print(L.spellRemoved:format(removeId, label))
        return true
    end
    local id = PositiveInt(arg)
    if not id then return false end
    tbl[id] = true
    Print(addedFmt:format(id))
    return true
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
        local archivedId = Reset()
        -- The HUD button asks first; the command does not, so say that nothing is lost.
        if archivedId then Print(L.sessionArchivedHint:format(archivedId, archivedId)) end
    elseif cmd == "name" or cmd == "cat" or cmd == "category" then
        local target, targetLabel = SessionTarget()
        if not target then
            Print(L.noSessionToEdit)
        elseif cmd == "name" then
            if targetLabel then Print(targetLabel) end
            local newName = (arg == "" or arg:lower() == "clear") and "" or arg
            ns.EditSession(target, newName, nil, true, false)
            Print(newName == "" and L.sessionNameCleared or L.sessionNamed:format(newName))
        else
            local lowered = arg:lower()
            if lowered == "list" or lowered == "?" then
                Print(L.categoryList:format(table.concat(SessionCategoryLabels(), ", ")))
            elseif lowered ~= "" and lowered ~= "clear" and lowered ~= "none" and not SessionCategoryKnown(lowered) then
                Print(L.categoryUnknown:format(arg, table.concat(SessionCategoryLabels(), ", ")))
            else
                if targetLabel then Print(targetLabel) end
                local newCat = (lowered == "" or lowered == "clear" or lowered == "none") and "" or lowered
                ns.EditSession(target, nil, newCat, false, true)
                local lbl = (newCat ~= "" and (L["scat_" .. newCat] or newCat)) or L.scatNone
                Print(L.sessionCategorized:format(lbl))
            end
        end
    elseif cmd == "status" then
        PrintStatus()
    elseif cmd == "help" or cmd == "?" then
        Print(L.helpSession)
        Print(L.helpWindows)
        Print(L.helpPrices)
        if arg:lower() == "all" then
            Print(L.helpMisc)
        else
            Print(L.helpMore)
        end
    elseif cmd == "list" then
        PrintSessionList()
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
    elseif cmd == "feedback" then
        ns.Feedback.Show()
    elseif cmd == "rates" or cmd == "perhour" then
        ns.Stats.Show("rates")
    elseif cmd == "xp" or cmd == "honor" or cmd == "rep" then
        ns.Stats.Show("rates", cmd)
    elseif cmd == "metric" then
        local m = (arg or ""):lower()
        if m == "gold" or m == "xp" or m == "honor" or m == "rep" or m == "cash" then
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
            for _, s in ipairs(detected) do
                names[#names + 1] = s.name
            end
            Print(L.priceSourcesActive:format(table.concat(names, ", ")))
            local status = ns.PriceAge.Get()
            if status then
                local hint = ns.PriceAge.IsOld(status) and (". " .. ns.PriceAge.Hint(status)) or ""
                Print(L.priceAgeLabel .. ": " .. ns.PriceAge.Text(status) .. hint)
            end
        end
    elseif cmd == "overrides" then
        local sub = (arg or ""):lower()
        if sub == "clear" then
            db.itemOverrides = {}
            Print(L.overridesCleared)
            if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown() end
            if ns.OverrideBrowser then ns.OverrideBrowser.Refresh() end
        elseif sub == "show" then
            if ns.OverrideBrowser then ns.OverrideBrowser.Show() end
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
        local itemToken, rest = (arg or ""):match("^(|c[^|]*|Hitem:[^|]+|h%[[^%]]+%]|h|r)%s*(.-)%s*$")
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
                Print(
                    "  "
                        .. lbl
                        .. ": "
                        .. Money(q.price)
                        .. " ("
                        .. (L["priceKind_" .. tostring(q.kind)] or tostring(q.kind))
                        .. ", "
                        .. L.priceAge:format(FormatAgeShort(q.age))
                        .. ")"
                )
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
        local msgTxt = L.lockoutsHourly:format(lo.hourly, lo.hourlyLimit)
            .. " · "
            .. L.lockoutsDaily:format(lo.daily, lo.dailyLimit)
        if lo.nextHourIn > 0 then msgTxt = msgTxt .. " (" .. L.lockoutsNextFree:format(Clock(lo.nextHourIn)) .. ")" end
        Print(msgTxt)
    elseif cmd == "resume" and (arg == "" or PositiveInt(arg)) then
        -- Without an id the newest archived session continues.
        local id = PositiveInt(arg)
        if not id then
            local last = db.history and db.history[#db.history]
            id = last and last.id
        end
        if not id or not ns.ResumeArchivedSession(id) then
            Print(id and L.sessionNotFound:format(id) or L.sessionsNone)
        end
    elseif cmd == "testalert" then
        ns.TestDropAlert()
    elseif cmd == "toast" and arg:lower() == "reset" then
        ns.ResetToastPosition()
        Print(L.toastPosReset)
    elseif cmd == "export" then
        if ns.Stats and ns.Stats.ExportCurrentCSV then ns.Stats.ExportCurrentCSV() end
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
    elseif cmd == "tod" or cmd == "timeofday" then
        ns.Stats.Show("loot", "tod")
    elseif cmd == "report" then
        ns.Report.Run(arg)
    elseif cmd == "cashflow" then
        ns.Stats.Show("cashflow")
    elseif cmd == "settings" then
        ns.Stats.Show("settings")
    elseif cmd == "capture" then
        if ns.Capture then ns.Capture.Start(arg) end
    elseif cmd == "debug" then
        local sub = arg:lower()
        if sub == "" then
            debug = not debug
            Print(debug and L.debugOn or L.debugOff)
        elseif sub == "on" or sub == "off" then
            ns.DebugSetEnabled(sub == "on")
            if ns.Stats and ns.Stats.RefreshIfShown then ns.Stats.RefreshIfShown(true) end
            Print(sub == "on" and L.debugLogOn or L.debugLogOff)
        elseif sub == "status" then
            local st = ns.DebugStatus()
            Print(
                L.debugLogState:format(
                    st.enabled and L.debugLogWordOn or L.debugLogOff,
                    st.entries,
                    math.floor(st.bytes / 1024),
                    st.dropped,
                    st.errors,
                    st.maxEntries,
                    math.floor(st.maxBytes / 1024)
                )
            )
        elseif sub == "clear" then
            Print(ns.DebugClear() and L.debugLogCleared or L.debugLogEmpty)
        elseif sub == "flush" then
            if ns.DebugEnabled() then
                Print(L.debugLogFlush)
                ns.DebugFlush()
            else
                Print(L.debugLogNeedsOn)
            end
        elseif sub == "report" then
            ns.DebugReport(Print)
        else
            Print(L.usage)
        end
    elseif cmd == "herbid" and CustomSpellCommand(db.herbSpells, L.herb, L.herbAdded, arg) then
        return
    elseif cmd == "miningid" and CustomSpellCommand(db.miningSpells, L.mining, L.miningAdded, arg) then
        return
    elseif cmd == "herbid" or cmd == "miningid" or cmd == "resume" then
        Print(L.usage)
    else
        Print(L.unknownCmd)
    end
end
