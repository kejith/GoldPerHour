-- The feedback window (/gph feedback): addons cannot open a browser, so it shows links to copy.
-- The links carry the addon version and the client, never anything about the player or the character.
local ADDON, ns = ...

local Feedback = {}
ns.Feedback = Feedback

local ISSUES_URL = "https://github.com/kejith/GoldPerHour/issues/new?template=feedback.yml"
local COMMENTS_URL = "https://www.curseforge.com/wow/addons/goldperhour-forever/comments"

local WIDTH = 440

local function Encode(value)
    return (tostring(value):gsub("[^%w%.%-_]", function(c) return string.format("%%%02X", c:byte()) end))
end

function Feedback.GitHubUrl()
    local version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version") or "?"
    local client = { GetLocale and GetLocale() or "?" }
    if GetBuildInfo then
        local game, build = GetBuildInfo()
        client[#client + 1] = game
        client[#client + 1] = build
    end
    return ISSUES_URL .. "&version=" .. Encode(version) .. "&client=" .. Encode(table.concat(client, " "))
end

local window

local function SelectAll(box)
    if box.HighlightText then box:HighlightText() end
end

local function LinkRow(parent, label, top)
    local UI = ns.StatsUI
    local name = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    name:SetPoint("TOPLEFT", 12, top - 5)
    name:SetText(label)

    local field = CreateFrame("Frame", nil, parent)
    field:SetPoint("TOPLEFT", 92, top)
    field:SetPoint("TOPRIGHT", -12, top)
    field:SetHeight(22)
    UI.frameBox(field, UI.THEME.panel, UI.THEME.borderSubtle, 0)

    local box = CreateFrame("EditBox", nil, field)
    box:SetPoint("TOPLEFT", 6, -2)
    box:SetPoint("BOTTOMRIGHT", -6, 2)
    if box.SetAutoFocus then box:SetAutoFocus(false) end
    if box.SetFontObject then box:SetFontObject("GameFontHighlightSmall") end
    box:SetScript("OnEscapePressed", function() parent:Hide() end)
    box:SetScript("OnEditFocusGained", SelectAll)
    box:SetScript("OnMouseUp", SelectAll)
    -- Read-only in effect: typing or pasting restores the link and selects it again.
    box:SetScript("OnTextChanged", function(self, userInput)
        if userInput and self.url and self:GetText() ~= self.url then
            self:SetText(self.url)
            SelectAll(self)
        end
    end)
    return box
end

local function SetLink(box, url)
    box.url = url
    box:SetText(url)
    if box.SetCursorPosition then box:SetCursorPosition(0) end
end

local function Build()
    local UI = ns.StatsUI
    local f = CreateFrame("Frame", "GoldPerHourFeedbackFrame", UIParent)
    f:SetSize(WIDTH, 112)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    UI.frameBox(f, nil, UI.THEME.outerShadow, -1)
    UI.frameBox(f, UI.THEME.bg, UI.THEME.border, 0)

    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.title:SetPoint("TOPLEFT", 12, -10)
    f.title:SetTextColor(UI.THEME.gold[1], UI.THEME.gold[2], UI.THEME.gold[3])

    local close = UI.flatButton(f, "ghost")
    close:SetSize(22, 22)
    close:SetPoint("TOPRIGHT", -8, -6)
    close.label:SetText("×")
    close:SetScript("OnClick", function() f:Hide() end)

    f.github = LinkRow(f, "GitHub", -34)
    f.curseforge = LinkRow(f, "CurseForge", -60)

    f.hint = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.hint:SetPoint("BOTTOMLEFT", 12, 10)

    if type(UISpecialFrames) == "table" then table.insert(UISpecialFrames, "GoldPerHourFeedbackFrame") end
    f:Hide()
    return f
end

function Feedback.Show()
    if not window then
        window = Build()
        Feedback.window = window
    end
    window.title:SetText(ns.L.feedbackTitle)
    window.hint:SetText(ns.L.feedbackHint)
    SetLink(window.github, Feedback.GitHubUrl())
    SetLink(window.curseforge, COMMENTS_URL)
    window:Show()
    if window.Raise then window:Raise() end
    window.github:SetFocus()
    SelectAll(window.github)
end
