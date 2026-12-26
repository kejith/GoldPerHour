-- The banner and the sound for notable drops.
local _, ns = ...

local L = ns.L
local ADDON_ICON, Money = ns.Hud.ADDON_ICON, ns.Money

-- GoldPerHour.lua loads after this file.
local function Setting(key) return ns.Setting(key) end

local db

ns.DropToast = {}
function ns.DropToast.Init(database) db = database end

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
