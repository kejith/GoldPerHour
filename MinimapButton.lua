-- The optional draggable minimap button and the LibDataBroker-1.1 (LDB) feed.
local _, ns = ...

local MinimapButton = {}
ns.MinimapButton = MinimapButton

local L = ns.L
local ADDON_ICON, WARMUP, Money = ns.Hud.ADDON_ICON, ns.Hud.WARMUP, ns.Money

-- GoldPerHour.lua loads after this file.
local function Setting(key) return ns.Setting(key) end
local function Elapsed() return ns.SessionElapsed() end
local function TotalGold() return ns.SessionGoldTotal() end
local function HasSession() return ns.HasActiveSession() end
local function PerHour(copper) return ns.PerHour(copper) end
local function Start() ns.StartSession() end
local function Stop() ns.StopSession() end
local function SetVisible(shown) ns.SetHudVisible(shown) end

local db
function MinimapButton.Init(database) db = database end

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
                if ns.IsSessionRunning() then
                    Stop()
                else
                    Start()
                end
            else
                ns.Stats.Toggle()
            end
        else
            SetVisible(not ns.hudFrame:IsShown())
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

function MinimapButton.Sync()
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
                SetVisible(not ns.hudFrame:IsShown())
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

function MinimapButton.UpdateLDB(metric, viewElapsed, metricVal, metricFmt, metricSuffix, todayLoot)
    InitLDB()
    if not ldbObj then return end
    if viewElapsed and viewElapsed >= WARMUP and metricVal and metricFmt then
        ldbObj.text = metricFmt(metricVal / viewElapsed * 3600) .. (metricSuffix or "/h")
    else
        if type(todayLoot) == "function" then todayLoot = todayLoot() end
        ldbObj.text = Money(todayLoot or 0)
    end
end
