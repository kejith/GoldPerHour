-- Automated in-game screenshot capture for documentation and release previews (/gph capture).
-- Cycles through the compact HUD and dashboard tabs, triggers Screenshot() in PNG format, and records
-- exact normalized frame coordinates + local wall-clock timestamps into GoldPerHourDB.captureManifest
-- so scripts/screenshots.py can crop and collect them automatically.
local _, ns = ...

local Capture = {}
ns.Capture = Capture

local SETTLE_DELAY = 0.25 -- wait for layout & textures to render before firing Screenshot()
local MIN_SHOT_GAP = 1.25 -- WoWScrnShot_MMDDYY_HHMMSS.png has 1-second filename granularity
local EVENT_TIMEOUT = 4.0 -- fallback if SCREENSHOT_SUCCEEDED/FAILED never fires

local DEFAULT_VIEWS = { "hud", "tracker", "overview", "rates", "wealth", "loot", "ah", "cashflow", "settings" }
local VALID_VIEWS = {}
for _, v in ipairs(DEFAULT_VIEWS) do
    VALID_VIEWS[v] = true
end

local state = nil -- active capture run table, or nil when idle

local function getCVar(name)
    if C_CVar and C_CVar.GetCVar then
        local ok, val = pcall(C_CVar.GetCVar, name)
        if ok then return val end
    end
    if GetCVar then
        local ok, val = pcall(GetCVar, name)
        if ok then return val end
    end
    return nil
end

local function setCVar(name, value)
    if C_CVar and C_CVar.SetCVar then
        pcall(C_CVar.SetCVar, name, value)
    elseif SetCVar then
        pcall(SetCVar, name, value)
    end
end

local function nowClock() return (GetTime and GetTime()) or 0 end

local function nowWall() return (date and date("%Y-%m-%d %H:%M:%S")) or "" end

local function nowEpoch() return (time and time()) or 0 end

local function captureBox(target)
    if not target then return nil end
    local uiW = (UIParent and UIParent.GetWidth and UIParent:GetWidth()) or 0
    local uiH = (UIParent and UIParent.GetHeight and UIParent:GetHeight()) or 0
    local uiScale = (UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()) or 1
    local screenW = uiW * uiScale
    local screenH = uiH * uiScale
    if screenW <= 0 or screenH <= 0 then return nil end

    local fScale = (target.GetEffectiveScale and target:GetEffectiveScale()) or uiScale
    local left = target.GetLeft and target:GetLeft()
    local bottom = target.GetBottom and target:GetBottom()
    local width = target.GetWidth and target:GetWidth()
    local height = target.GetHeight and target:GetHeight()
    if not (left and bottom and width and height) or width <= 0 or height <= 0 then return nil end

    local x0 = (left * fScale) / screenW
    local x1 = ((left + width) * fScale) / screenW
    local y0 = (bottom * fScale) / screenH
    local y1 = ((bottom + height) * fScale) / screenH
    return {
        x0 = x0,
        x1 = x1,
        y0 = y0,
        y1 = y1,
        left = left,
        bottom = bottom,
        width = width,
        height = height,
        scale = fScale,
        uiScale = uiScale,
    }
end

local function screenSize()
    if GetPhysicalScreenSize then
        local ok, w, h = pcall(GetPhysicalScreenSize)
        if ok and w and h then return w, h end
    end
    return 0, 0
end

local function restore(s)
    if s.prevFormat ~= nil then setCVar("screenshotFormat", s.prevFormat) end
    if ns.Stats then
        if s.statsWasShown then
            ns.Stats.Show(s.prevStatsTab)
        else
            ns.Stats.Hide()
        end
    end
    if ns.hudFrame then
        ns.hudFrame:SetShown(s.hudWasShown)
        if ns.SyncHud then ns.SyncHud() end
    end
    if ns.LootTrackerUI then
        if s.trackerWasShown then
            ns.LootTrackerUI.Show()
        else
            ns.LootTrackerUI.Hide()
        end
    end
end

local function finish(cancelled)
    local s = state
    if not s then return end
    state = nil
    restore(s)
    if GoldPerHourDB then
        s.manifest.finished = nowWall()
        s.manifest.finishedEpoch = nowEpoch()
        s.manifest.cancelled = cancelled and true or nil
        GoldPerHourDB.captureManifest = s.manifest
    end
    if ns.Print then
        if cancelled then
            ns.Print(ns.L.captureCancelled)
        else
            ns.Print(ns.L.captureDone:format(s.succeeded, #s.views))
        end
    end
end

local step -- forward declaration

local function onShotFinished(ok)
    local s = state
    if not s or not s.awaiting then return end
    s.awaiting = false
    s.token = s.token + 1
    local entry = s.currentEntry
    if entry then
        entry.after = nowWall()
        entry.afterEpoch = nowEpoch()
        entry.ok = ok and true or false
        if ok then s.succeeded = s.succeeded + 1 end
        s.manifest.shots[#s.manifest.shots + 1] = entry
        s.currentEntry = nil
    end
    s.index = s.index + 1
    if s.index > #s.views then
        finish(false)
    else
        step()
    end
end

function Capture.OnScreenshot(ok) onShotFinished(ok) end

local function showView(view)
    if view == "hud" then
        if ns.Stats then ns.Stats.Hide() end
        if ns.LootTrackerUI then ns.LootTrackerUI.Hide() end
        if ns.hudFrame then
            ns.hudFrame:Show()
            if ns.SyncHud then ns.SyncHud() end
        end
        return ns.hudFrame
    end
    if view == "tracker" then
        if ns.Stats then ns.Stats.Hide() end
        if ns.hudFrame then
            ns.hudFrame:Hide()
            if ns.SyncHud then ns.SyncHud() end
        end
        if ns.LootTrackerUI then
            ns.LootTrackerUI.Show()
            return ns.LootTrackerUI.GetFrame()
        end
        return nil
    end
    if ns.hudFrame then
        ns.hudFrame:Hide()
        if ns.SyncHud then ns.SyncHud() end
    end
    if ns.LootTrackerUI then ns.LootTrackerUI.Hide() end
    if ns.Stats then
        ns.Stats.Show(view)
        return ns.Stats.GetFrame and ns.Stats.GetFrame() or (ns.statsUi and ns.statsUi.frame)
    end
    return nil
end

step = function()
    local s = state
    if not s then return end
    local view = s.views[s.index]
    if not view then
        finish(false)
        return
    end
    local target = showView(view)
    local elapsed = nowClock() - s.lastShotAt
    local delay = SETTLE_DELAY
    if s.lastShotAt > 0 and elapsed < MIN_SHOT_GAP then delay = math.max(delay, MIN_SHOT_GAP - elapsed) end
    local myToken = s.token + 1
    s.token = myToken

    C_Timer.After(delay, function()
        if not state or state ~= s or s.token ~= myToken then return end
        s.lastShotAt = nowClock()
        s.awaiting = true
        s.currentEntry = {
            name = view,
            before = nowWall(),
            beforeEpoch = nowEpoch(),
            box = captureBox(target),
        }
        local waitToken = myToken
        if type(Screenshot) == "function" then
            pcall(Screenshot)
        else
            onShotFinished(false)
            return
        end
        if state == s and s.awaiting and s.token == waitToken then
            C_Timer.After(EVENT_TIMEOUT, function()
                if state == s and s.awaiting and s.token == waitToken then onShotFinished(false) end
            end)
        end
    end)
end

local function parseViews(arg)
    if not arg or arg == "" then return DEFAULT_VIEWS, {} end
    local list, invalid = {}, {}
    for word in arg:gmatch("%S+") do
        local key = word:lower()
        if VALID_VIEWS[key] then
            list[#list + 1] = key
        else
            invalid[#invalid + 1] = word
        end
    end
    return list, invalid
end

function Capture.IsRunning() return state ~= nil end

function Capture.Stop()
    if state then finish(true) end
end

function Capture.Start(arg)
    local trimmed = (arg or ""):match("^%s*(.-)%s*$"):lower()
    if trimmed == "stop" or trimmed == "cancel" then
        if state then
            finish(true)
        elseif ns.Print then
            ns.Print(ns.L.captureIdle)
        end
        return
    end
    if state then
        if ns.Print then ns.Print(ns.L.captureRunning) end
        return
    end
    if type(Screenshot) ~= "function" then
        if ns.Print then ns.Print(ns.L.captureUnavailable) end
        return
    end

    local views, invalid = parseViews(trimmed)
    -- Warn about misspelled views even when some valid ones remain; those are still captured.
    if #invalid > 0 and ns.Print then
        ns.Print(ns.L.captureInvalidView:format(table.concat(invalid, ", "), table.concat(DEFAULT_VIEWS, ", ")))
    end
    if #views == 0 then return end
    local physW, physH = screenSize()
    local prevFormat = getCVar("screenshotFormat")
    if prevFormat == nil or prevFormat:lower() ~= "png" then setCVar("screenshotFormat", "png") end

    state = {
        views = views,
        index = 1,
        succeeded = 0,
        lastShotAt = 0,
        awaiting = false,
        token = 0,
        prevFormat = prevFormat,
        hudWasShown = ns.hudFrame and ns.hudFrame:IsShown() or false,
        trackerWasShown = ns.LootTrackerUI and ns.LootTrackerUI.IsShown and ns.LootTrackerUI.IsShown() or false,
        statsWasShown = ns.Stats and ns.Stats.IsShown and ns.Stats.IsShown() or false,
        prevStatsTab = ns.Stats and ns.Stats.ActiveTab and ns.Stats.ActiveTab() or "overview",
        manifest = {
            addon = "GoldPerHour",
            version = GoldPerHourDB and GoldPerHourDB.version or "",
            locale = GetLocale and GetLocale() or "enUS",
            started = nowWall(),
            startedEpoch = nowEpoch(),
            screenW = physW,
            screenH = physH,
            shots = {},
        },
    }

    if ns.Print then ns.Print(ns.L.captureStart:format(#views)) end
    step()
end
