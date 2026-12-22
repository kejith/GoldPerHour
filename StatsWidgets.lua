-- GoldPerHour stats UI palette, widget primitives, formatters, and wealth chart.
-- Loaded before StatsFrame.lua (exposes ns.StatsUI).
local _, ns = ...

local PAD = 12
local CHART_H = 148
local CHART_AXIS_W = 68

-- Exact palette of WoWToolsForever (Lists.lua) so both addons share one coherent visual identity.
local THEME = {
    bg = { 0.055, 0.043, 0.031, 0.97 }, -- #0e0b08
    bar = { 0.086, 0.071, 0.051, 1.00 }, -- #16120d
    tabs = { 0.067, 0.055, 0.039, 1.00 }, -- #110e0a
    noteBar = { 0.078, 0.063, 0.047, 1.00 }, -- #14100c
    panel = { 0.043, 0.035, 0.027, 0.98 }, -- #0b0907
    card = { 0.098, 0.078, 0.057, 1.00 }, -- #19140f
    border = { 0.360, 0.275, 0.157, 1.00 }, -- #5c4628
    borderHi = { 0.604, 0.471, 0.251, 1.00 }, -- #9a7840
    borderSubtle = { 0.175, 0.141, 0.106, 1.00 }, -- #2d241b
    outerShadow = { 0.000, 0.000, 0.000, 0.95 },
    line = { 0.184, 0.153, 0.118, 0.95 }, -- #2f271e
    lineHi = { 0.280, 0.225, 0.165, 0.95 }, -- #47392a
    gold = { 1.000, 0.820, 0.000, 1.00 }, -- #ffd100
    goldSoft = { 0.830, 0.650, 0.230, 0.95 }, -- #d4a63b
    text = { 0.945, 0.918, 0.867, 1.00 }, -- #f1eadd
    muted = { 0.659, 0.600, 0.541, 1.00 }, -- #a8998a
    dim = { 0.561, 0.510, 0.447, 1.00 }, -- #8f8272 (>= 4.5:1 on the dashboard background; the original #75695c was 3.7:1)
    stripe = { 1.000, 0.960, 0.880, 0.030 },
    hover = { 1.000, 0.850, 0.450, 0.090 },
    select = { 1.000, 0.820, 0.000, 0.140 },
    tabActive = { 0.118, 0.094, 0.067, 1.00 }, -- #1e1811
    tabHover = { 0.098, 0.078, 0.055, 1.00 },
    primary = { 0.431, 0.098, 0.082, 1.00 }, -- #6e1915
    primaryHover = { 0.549, 0.133, 0.106, 1.00 }, -- #8c221b
    primaryBorder = { 0.604, 0.471, 0.251, 1.00 },
    ghost = { 0.125, 0.102, 0.075, 1.00 }, -- #201a13
    ghostHover = { 0.180, 0.145, 0.102, 1.00 }, -- #2e251a
    ghostBorder = { 0.290, 0.224, 0.133, 1.00 }, -- #4a3922
    closeHover = { 0.560, 0.140, 0.120, 1.00 },
    track = { 0.027, 0.022, 0.016, 0.95 },
    thumb = { 0.360, 0.275, 0.157, 0.85 },
    thumbHover = { 0.604, 0.471, 0.251, 0.95 },
}

local CLASS_COLORS = {
    WARRIOR = "c79c6e",
    PALADIN = "f58cba",
    HUNTER = "abd473",
    ROGUE = "fff569",
    PRIEST = "ffffff",
    DEATHKNIGHT = "c41f3b",
    SHAMAN = "0070de",
    MAGE = "69ccf0",
    WARLOCK = "9482c9",
    MONK = "00ff96",
    DRUID = "ff7d0a",
    DEMONHUNTER = "a330c9",
    EVOKER = "33937f",
}
local QUALITY_COLORS = {
    [0] = "9d9d9d",
    [1] = "ffffff",
    [2] = "1eff00",
    [3] = "0070dd",
    [4] = "a335ee",
    [5] = "ff8000",
    [6] = "e6cc80",
    [7] = "00ccff",
}

---------------------------------------------------------------------------
-- Styling Primitives (matching WoWToolsForever/Lists.lua)
---------------------------------------------------------------------------
local function colorTex(tex, c)
    tex:SetColorTexture(c[1], c[2], c[3], c[4] or 1)
    return tex
end

local function solid(parent, layer, c, sublevel)
    local tex = parent:CreateTexture(nil, layer or "BACKGROUND", nil, sublevel)
    if tex.SetSnapToPixelGrid then tex:SetSnapToPixelGrid(false) end
    if tex.SetTexelSnappingBias then tex:SetTexelSnappingBias(0) end
    return colorTex(tex, c)
end

local function frameBox(parent, bg, border, inset)
    local box = {}
    inset = inset or 0
    if bg then
        box.bg = solid(parent, "BACKGROUND", bg, -6)
        box.bg:SetPoint("TOPLEFT", parent, "TOPLEFT", inset, -inset)
        box.bg:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -inset, inset)
    end
    local edges = {}
    if border then
        local top = solid(parent, "BORDER", border, 2)
        top:SetPoint("TOPLEFT", parent, "TOPLEFT", inset, -inset)
        top:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -inset, -inset)
        top:SetHeight(1)
        local bottom = solid(parent, "BORDER", border, 2)
        bottom:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", inset, inset)
        bottom:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -inset, inset)
        bottom:SetHeight(1)
        local left = solid(parent, "BORDER", border, 2)
        left:SetPoint("TOPLEFT", parent, "TOPLEFT", inset, -inset - 1)
        left:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", inset, inset + 1)
        left:SetWidth(1)
        local right = solid(parent, "BORDER", border, 2)
        right:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -inset, -inset - 1)
        right:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -inset, inset + 1)
        right:SetWidth(1)
        edges = { top, bottom, left, right }
    end
    box.edges = edges
    function box:setBorder(c)
        for _, edge in ipairs(self.edges) do
            colorTex(edge, c)
        end
    end
    function box:setBg(c)
        if self.bg then colorTex(self.bg, c) end
    end
    return box
end

local function divider(parent, pointA, xA, yA, pointB, xB, yB, c)
    local line = solid(parent, "BORDER", c or THEME.line, 1)
    line:SetPoint(pointA, parent, pointA, xA, yA)
    line:SetPoint(pointB, parent, pointB, xB, yB)
    line:SetHeight(1)
    return line
end

local function flatButton(parent, kind)
    local btn = CreateFrame("Button", nil, parent)
    btn.kind = kind or "ghost"
    btn.box = frameBox(btn, THEME.ghost, THEME.ghostBorder)
    local label = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    -- Anchored to both edges (with word wrap off) so a long translated label is clipped to the button instead of
    -- spilling over its neighbours.
    label:SetPoint("LEFT", btn, "LEFT", 4, 0)
    label:SetPoint("RIGHT", btn, "RIGHT", -4, 0)
    label:SetJustifyH("CENTER")
    label:SetWordWrap(false)
    btn.label = label

    function btn:paint()
        local isPrimary = (self.kind == "primary") or self.active
        local bg = isPrimary and THEME.primary or THEME.ghost
        local bgH = isPrimary and THEME.primaryHover or THEME.ghostHover
        local edge = isPrimary and THEME.primaryBorder or THEME.ghostBorder
        local tc = isPrimary and THEME.gold or THEME.text
        if self.hovered then
            self.box:setBg(bgH)
            self.box:setBorder(THEME.borderHi)
            self.label:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
        else
            self.box:setBg(bg)
            self.box:setBorder(edge)
            self.label:SetTextColor(tc[1], tc[2], tc[3])
        end
    end
    function btn:setActive(on)
        self.active = on and true or false
        self:paint()
    end
    btn:SetScript("OnEnter", function(self)
        self.hovered = true
        self:paint()
    end)
    btn:SetScript("OnLeave", function(self)
        self.hovered = false
        self:paint()
    end)
    btn:paint()
    return btn
end

local function ColorText(hex, text) return ("|cff%s%s|r"):format(hex or "f1eadd", tostring(text or "")) end

local function SignedMoney(copper)
    if copper == nil then return ColorText("a8998a", "--") end
    if copper == 0 then return ns.Money(0) end
    local prefix = copper > 0 and "+" or "-"
    local hex = copper > 0 and "4ce64c" or "f05454"
    return ColorText(hex, prefix .. ns.Money(math.abs(copper)))
end

-- Coloured percentage change of `cur` against `prev` ("+12%"); nil when there is nothing to compare with.
-- A negative `prev` is measured against its absolute value so a loss turning into a profit reads as an increase.
local function DeltaText(cur, prev)
    if type(cur) ~= "number" or type(prev) ~= "number" or prev == 0 then return nil end
    local pct = (cur - prev) / math.abs(prev) * 100
    if pct ~= pct then return nil end
    local shown = math.floor(math.abs(pct) + 0.5)
    if shown < 1 then return ColorText("a8998a", "±0%") end
    local capped = shown > 999
    local txt = (capped and "999" or tostring(shown)) .. "%"
    local sign = pct > 0 and "+" or "-"
    -- Beyond 999 % the figure is only a lower bound: ">+999%".
    local shownTxt = capped and (">" .. sign .. txt) or (sign .. txt)
    return ColorText(pct > 0 and "4ce64c" or "f05454", shownTxt)
end

local function ShortMoney(copper)
    copper = math.floor((copper or 0) + 0.5)
    local neg = copper < 0
    local a = math.abs(copper)
    local out
    if a >= 1000000 then
        out = ("%.0fg"):format(a / 10000)
    elseif a >= 10000 then
        out = ("%.1fg"):format(a / 10000)
    elseif a >= 100 then
        out = ("%ds"):format(math.floor(a / 100))
    else
        out = ("%dc"):format(a)
    end
    return neg and ("-" .. out) or out
end

local function Duration(sec)
    sec = math.max(0, math.floor(sec or 0))
    if sec > 0 and sec < 60 then return ("%ds"):format(sec) end
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    if h > 0 then return ("%dh %02dm"):format(h, m) end
    return ("%dm"):format(m)
end

local function ItemText(id, name, q)
    local hex = QUALITY_COLORS[q or 1] or "f1eadd"
    local icon = id and C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)
    local prefix = icon and ("|T%s:15:15:0:0:64:64:4:60:4:60|t "):format(tostring(icon)) or ""
    return prefix .. ColorText(hex, name or "?")
end

-- Border colours of the loot tracker's item tiles (quality 0-5).
local QUALITY_RGB = {
    [0] = { 0.62, 0.62, 0.62, 0.85 },
    [1] = { 0.50, 0.42, 0.32, 0.90 },
    [2] = { 0.12, 0.85, 0.12, 0.95 },
    [3] = { 0.00, 0.48, 0.92, 0.98 },
    [4] = { 0.68, 0.24, 0.95, 1.00 },
    [5] = { 1.00, 0.50, 0.00, 1.00 },
}

local function FormatRate(val)
    if not val or val <= 0 then return "0" end
    if val >= 10 then return ("%.1f"):format(val) end
    return ("%.2f"):format(val)
end

-- A drop rate seen over fewer kills than this is only a rough estimate: it is shown dimmed with a "~" prefix.
local LOW_SAMPLE_KILLS = 10

-- Rate text for `n` drops over `kills` kills; a low sample is dimmed and prefixed with "~". The number itself is
-- the same as FormatRate gives. Second result: whether the sample is low.
local function FormatRateN(val, kills)
    local text = FormatRate(val)
    if (tonumber(kills) or 0) < LOW_SAMPLE_KILLS then return "|cff8f8272~" .. text .. "|r", true end
    return text, false
end

-- Label of the special source kinds of a loot tracker card (nil for plain mobs).
local function KindTag(kind)
    local L = ns.L
    if kind == "skinning" then return L.skinning end
    if kind == "pickpocket" then return L.pickpocket end
    if kind == "engineering" then return L.engineering end
    if kind == "object" then return L.trackerObject end
    if kind == "container" then return L.trackerContainer end
    return nil
end

-- Name of a card with the number of grouped variants when it is a smart group.
local function MobTitle(m)
    local name = m.name or "?"
    if m.badge and m.badge > 1 then name = name .. " (" .. tostring(m.badge) .. ")" end
    return name
end

-- Clamps a window size into [minW..maxW] x [minH..maxH]; nil falls back to the defaults.
local function ClampWindow(w, h, minW, minH, maxW, maxH, defW, defH)
    w = math.max(minW, math.min(maxW, math.floor((w or defW) + 0.5)))
    h = math.max(minH, math.min(maxH, math.floor((h or defH) + 0.5)))
    return w, h
end

-- Tooltip body shared by the dashboard's mob table and the floating tracker. opts.items lists the best drops,
-- opts.hint is the last (grey) line, opts.extended adds value split and last-seen lines.
local function FillMobTooltip(m, opts)
    opts = opts or {}
    local L = ns.L
    GameTooltip:SetText(MobTitle(m), 1, 0.82, 0)
    local tag = KindTag(m.kind)
    if tag then GameTooltip:AddLine(tag, 0.55, 0.78, 1) end
    if m.zone and m.zone ~= "" then
        GameTooltip:AddDoubleLine(L.statsZone, m.zone, 0.75, 0.75, 0.75, 0.95, 0.92, 0.87)
    end
    GameTooltip:AddDoubleLine(L.trackerKills, tostring(m.kills or 0), 0.75, 0.75, 0.75, 1, 1, 1)
    GameTooltip:AddDoubleLine(L.statsTotal, ns.Money(m.val or 0), 0.75, 0.75, 0.75, 1, 0.82, 0)
    if (m.kills or 0) > 0 then
        GameTooltip:AddDoubleLine(L.trackerAvgKill, ns.Money(m.avgPerKill or 0), 0.75, 0.75, 0.75, 1, 1, 1)
    end
    if (m.coin or 0) > 0 then GameTooltip:AddDoubleLine(L.coins, ns.Money(m.coin), 0.75, 0.75, 0.75, 1, 1, 1) end
    if opts.extended then
        if (m.itemVal or 0) > 0 then
            GameTooltip:AddDoubleLine(L.trackerItemsVal, ns.Money(m.itemVal), 0.75, 0.75, 0.75, 1, 1, 1)
        end
        if (m.vval or 0) > 0 then
            GameTooltip:AddDoubleLine(L.vendorGuaranteed, ns.Money(m.vval), 0.75, 0.75, 0.75, 0.66, 0.60, 0.54)
        end
        if m.last and m.last > 0 then
            GameTooltip:AddDoubleLine(
                L.trackerLastSeen,
                date("%m-%d %H:%M", m.last),
                0.75,
                0.75,
                0.75,
                0.66,
                0.60,
                0.54
            )
        end
    end
    local items = m.itemList or {}
    if opts.items and #items > 0 then
        local kills = (m.kills and m.kills > 0) and m.kills or 1
        GameTooltip:AddLine(" ")
        for idx = 1, math.min(#items, opts.items) do
            local it = items[idx]
            local qty = (" x%d (%s/%s)"):format(
                it.n or 0,
                (FormatRateN((it.n or 0) / kills, m.kills)),
                L.trackerKillUnit
            )
            GameTooltip:AddDoubleLine(
                ItemText(it.id, it.name, it.q) .. ColorText("a8998a", qty),
                ns.Money(it.v or 0),
                1,
                1,
                1,
                1,
                1,
                1
            )
        end
    end
    if opts.items and #items > 0 and (m.kills or 0) < LOW_SAMPLE_KILLS then
        GameTooltip:AddLine(L.trackerLowSample:format(m.kills or 0, LOW_SAMPLE_KILLS), 0.60, 0.60, 0.60, true)
    end
    if opts.items and m.itemsTrimmed then GameTooltip:AddLine(L.trackerItemsTrimmed, 0.60, 0.60, 0.60, true) end
    if opts.hint then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(opts.hint, 0.60, 0.60, 0.60)
    end
end

-- A small "?" that explains a term in a tooltip, so explanations never take up space on the page.
-- `text` may be a function (evaluated on hover, so it follows language switches).
local function HelpIcon(parent, title, text)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(12, 12)
    local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("CENTER", 0, 0)
    fs:SetText("?")
    fs:SetTextColor(THEME.goldSoft[1], THEME.goldSoft[2], THEME.goldSoft[3])
    btn.label = fs
    btn.helpTitle, btn.helpText = title, text
    btn:SetScript("OnEnter", function(self)
        fs:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
        local t = type(self.helpTitle) == "function" and self.helpTitle() or self.helpTitle
        local body = type(self.helpText) == "function" and self.helpText() or self.helpText
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if t and t ~= "" then GameTooltip:SetText(t, 1, 0.82, 0) end
        if body and body ~= "" then GameTooltip:AddLine(body, 0.85, 0.85, 0.85, true) end
        GameTooltip:Show()
    end)
    -- Hide the tooltip only while it still belongs to this icon: another widget may have taken it over.
    local function release(self)
        fs:SetTextColor(THEME.goldSoft[1], THEME.goldSoft[2], THEME.goldSoft[3])
        if not (GameTooltip.IsOwned and GameTooltip.GetOwner) or GameTooltip:IsOwned(self) then GameTooltip:Hide() end
    end
    btn:SetScript("OnLeave", release)
    -- An icon hidden while hovered never gets OnLeave, which would leave its tooltip stuck.
    btn:SetScript("OnHide", release)
    -- A 12 px glyph is hard to hit: make the clickable area a little larger than what is drawn.
    if btn.SetHitRectInsets then btn:SetHitRectInsets(-4, -4, -4, -4) end
    return btn
end

-- Hover tooltip for a button (title in gold, body in grey). title/text may be keys of ns.L or functions, so the
-- text follows language switches; a nil body shows the title only. The hook keeps the button's own hover styling.
local function ButtonTip(btn, title, text, anchor)
    local function resolve(v)
        if type(v) == "function" then return v() end
        return ns.L[v] or v
    end
    btn:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, anchor or "ANCHOR_BOTTOM")
        GameTooltip:SetText(resolve(title) or "", 1, 0.82, 0)
        local body = text and resolve(text)
        if body and body ~= "" then GameTooltip:AddLine(body, 0.85, 0.85, 0.85, true) end
        GameTooltip:Show()
    end)
    btn:HookScript("OnLeave", function(self)
        if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
    end)
end

-- Asks before a destructive action; without the popup API (or in tests) the action simply runs.
local function Confirm(message, onAccept)
    if StaticPopupDialogs and StaticPopup_Show then
        StaticPopupDialogs["GOLDPERHOUR_CONFIRM_ACTION"] = StaticPopupDialogs["GOLDPERHOUR_CONFIRM_ACTION"]
            or {
                text = "%s",
                button1 = _G.YES or "Yes",
                button2 = _G.NO or "No",
                OnAccept = function(_, data)
                    if type(data) == "function" then data() end
                end,
                timeout = 0,
                whileDead = true,
                hideOnEscape = true,
                preferredIndex = 3,
            }
        StaticPopup_Show("GOLDPERHOUR_CONFIRM_ACTION", message, nil, onAccept)
    else
        onAccept()
    end
end

-- Coalesces a burst of refresh requests: the first one runs at once, the others within `delay` collapse into a single
-- trailing call. `now` bypasses the wait (a click must feel instant). `delay` may be a function returning the wait,
-- asked at every request (a heavy view waits longer than a light one).
local function Throttle(fn, delay)
    local last, pending, gen = nil, false, 0
    return function(now)
        local t = GetTime and GetTime() or 0
        local wait = tonumber(type(delay) == "function" and delay() or delay) or 0.2
        if now or not last or (t - last) >= wait then
            last = t
            pending = false
            gen = gen + 1
            fn()
            return
        end
        if pending then return end
        pending = true
        -- A call that ran in the meantime outdates this trailing call (it must not pose as the answer to a newer request).
        local mine = gen
        local run = function()
            if not pending or gen ~= mine then return end
            pending = false
            gen = gen + 1
            last = GetTime and GetTime() or 0
            fn()
        end
        if C_Timer and C_Timer.After then
            C_Timer.After(wait, run)
        else
            run()
        end
    end
end

-- Wait between event-driven redraws (a kill, a loot window; clicks bypass it). A view over every day ("all" period or
-- scope) or with hundreds of tiles costs tens of milliseconds per redraw, so it redraws at most about once a second.
local HEAVY_TILES = 500
local function EventRefreshDelay(period, scope, tiles)
    if period == "all" or scope == "all" or (tiles or 0) > HEAVY_TILES then return 1 end
    return 0.2
end

---------------------------------------------------------------------------
-- Interactive Line Chart (matching WoWToolsForever/History.lua)
---------------------------------------------------------------------------
local function NewPool(createFn)
    local p = { items = {}, used = 0 }
    function p:get()
        self.used = self.used + 1
        local w = self.items[self.used]
        if not w then
            w = createFn()
            self.items[self.used] = w
        end
        if w and w.Show then w:Show() end
        return w
    end
    function p:reset()
        for i = 1, #self.items do
            if self.items[i] and self.items[i].Hide then self.items[i]:Hide() end
        end
        self.used = 0
    end
    return p
end

local function BuildChart(parent)
    local box = CreateFrame("Frame", nil, parent)
    box.box = frameBox(box, THEME.panel, THEME.borderSubtle)

    local headStrip = solid(box, "BACKGROUND", THEME.card, -4)
    headStrip:SetPoint("TOPLEFT", 1, -1)
    headStrip:SetPoint("TOPRIGHT", -1, -1)
    headStrip:SetHeight(24)
    local headAccent = solid(box, "ARTWORK", THEME.goldSoft, 1)
    headAccent:SetPoint("TOPLEFT", 1, -1)
    headAccent:SetSize(2, 24)
    divider(box, "TOPLEFT", 1, -25, "TOPRIGHT", -1, -25, THEME.line)

    box.hint = box:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    box.hint:SetPoint("TOPRIGHT", -10, -7)
    box.hint:SetJustifyH("RIGHT")
    box.hint:SetWordWrap(false)
    box.hint:SetTextColor(THEME.dim[1], THEME.dim[2], THEME.dim[3])

    box.heading = box:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    box.heading:SetPoint("TOPLEFT", 10, -7)
    box.heading:SetPoint("RIGHT", box.hint, "LEFT", -8, 0)
    box.heading:SetJustifyH("LEFT")
    box.heading:SetWordWrap(false)
    box.heading:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])

    local plot = CreateFrame("Frame", nil, box)
    plot:SetPoint("TOPLEFT", CHART_AXIS_W, -32)
    plot:SetPoint("BOTTOMRIGHT", -16, 20)
    plot:EnableMouse(true)
    box.plot = plot

    plot.textures = NewPool(function() return plot:CreateTexture(nil, "ARTWORK") end)
    plot.lines = NewPool(function()
        if not plot.CreateLine then return nil end
        local ln = plot:CreateLine(nil, "OVERLAY")
        if ln and ln.SetThickness then ln:SetThickness(2) end
        if ln and ln.SetColorTexture then ln:SetColorTexture(THEME.gold[1], THEME.gold[2], THEME.gold[3], 0.95) end
        return ln
    end)
    plot.labels = NewPool(function()
        local f = plot:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f:SetTextColor(THEME.muted[1], THEME.muted[2], THEME.muted[3])
        return f
    end)

    plot.empty = plot:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    plot.empty:SetPoint("CENTER")
    plot.empty:SetTextColor(THEME.dim[1], THEME.dim[2], THEME.dim[3])

    plot.marker = solid(plot, "OVERLAY", { THEME.gold[1], THEME.gold[2], THEME.gold[3], 0.45 }, 1)
    plot.marker:Hide()

    plot.hoverDot = solid(plot, "OVERLAY", { 1, 0.90, 0.30, 1 }, 2)
    plot.hoverDot:SetSize(7, 7)
    plot.hoverDot:Hide()

    local function UpdateHover()
        if not plot.pts or #plot.pts < 2 or not plot.plotW or plot.plotW <= 0 then return end
        local left = plot.GetLeft and plot:GetLeft()
        local scale = (plot.GetEffectiveScale and plot:GetEffectiveScale()) or 1
        local cx = GetCursorPosition and select(1, GetCursorPosition())
        if not (left and cx) then return end
        local relX = math.max(0, math.min(plot.plotW, cx / scale - left))
        local best, bestDist
        for _, pt in ipairs(plot.pts) do
            local dist = math.abs(pt.px - relX)
            if not bestDist or dist < bestDist then
                best, bestDist = pt, dist
            end
        end
        if not best or best == plot.hovered then return end
        plot.hovered = best
        plot.marker:ClearAllPoints()
        plot.marker:SetPoint("BOTTOMLEFT", plot, "BOTTOMLEFT", best.px, 0)
        plot.marker:SetSize(1, plot.plotH)
        plot.marker:Show()
        plot.hoverDot:ClearAllPoints()
        plot.hoverDot:SetPoint("BOTTOMLEFT", plot, "BOTTOMLEFT", best.px - 3.5, best.py - 3.5)
        plot.hoverDot:Show()
        GameTooltip:SetOwner(plot, "ANCHOR_RIGHT")
        local xText = box.hoverFormatX and box.hoverFormatX(best) or date("%Y-%m-%d %H:%M", best.t)
        local vText = box.hoverFormatVal and box.hoverFormatVal(best) or ns.Money(best.v)
        GameTooltip:SetText(xText)
        local lc = box.seriesColor or { 1, 0.82, 0 }
        GameTooltip:AddDoubleLine(box.seriesLabel or ns.L.accountTotal, vText, lc[1], lc[2], lc[3], 1, 1, 1)
        if box.hoverFormatSub then
            local subL, subR = box.hoverFormatSub(best)
            if subL and subR then GameTooltip:AddDoubleLine(subL, subR, 0.72, 0.72, 0.72, 0.92, 0.92, 0.92) end
        end
        GameTooltip:Show()
    end

    local function ClearHover()
        plot:SetScript("OnUpdate", nil)
        plot.hovered = nil
        plot.marker:Hide()
        plot.hoverDot:Hide()
        if GameTooltip and GameTooltip.IsOwned and GameTooltip:IsOwned(plot) then GameTooltip:Hide() end
    end

    local function OnPlotUpdate()
        if plot.IsMouseOver and plot:IsMouseOver() then
            UpdateHover()
        else
            ClearHover()
        end
    end

    plot:SetScript("OnEnter", function()
        UpdateHover()
        plot:SetScript("OnUpdate", OnPlotUpdate)
    end)
    plot:SetScript("OnLeave", ClearHover)
    plot:SetScript("OnHide", ClearHover)
    box:Hide()
    return box
end

local function DrawWealthChart(chartBox, curW, wealthPeriod, wealthPeriods, rawPts, labelText, boxH)
    local plot = chartBox.plot
    plot.textures:reset()
    plot.lines:reset()
    plot.labels:reset()
    plot.marker:Hide()
    plot.hoverDot:Hide()
    plot.hovered = nil
    plot.pts = nil
    if GameTooltip and GameTooltip.IsOwned and GameTooltip:IsOwned(plot) then GameTooltip:Hide() end
    chartBox.seriesLabel = labelText
    chartBox.seriesColor = nil
    chartBox.hoverFormatX = nil
    chartBox.hoverFormatVal = nil
    chartBox.hoverFormatSub = nil
    chartBox.heading:SetText(labelText)
    chartBox.hint:SetText(ns.L.chartHint)

    local secs = 0
    for _, p in ipairs(wealthPeriods) do
        if p.key == wealthPeriod then
            secs = p.secs
            break
        end
    end

    local pts = {}
    if type(rawPts) == "table" and #rawPts > 0 then
        local cutoff = secs > 0 and (time() - secs) or 0
        for _, pt in ipairs(rawPts) do
            if pt[1] >= cutoff then pts[#pts + 1] = pt end
        end
    end

    if #pts < 2 then
        local hasAny = type(rawPts) == "table" and #rawPts >= 2
        plot.empty:SetText((secs > 0 and hasAny and ns.L.chartNoPeriodData) or ns.L.chartEmpty)
        plot.empty:Show()
        return
    end
    plot.empty:Hide()

    local effectiveBoxH = boxH or (CHART_H + 34)
    local pw = math.max(120, (curW - 2 * PAD) - CHART_AXIS_W - 16)
    local ph = math.max(56, effectiveBoxH - 52)
    plot.plotW, plot.plotH = pw, ph

    local tMin, tMax = pts[1][1], pts[#pts][1]
    if tMax <= tMin then tMax = tMin + 1 end
    local lo, hi = pts[1][2], pts[1][2]
    for _, pt in ipairs(pts) do
        if pt[2] < lo then lo = pt[2] end
        if pt[2] > hi then hi = pt[2] end
    end
    local pad = (hi - lo) * 0.12
    if pad == 0 then pad = math.max(10000, hi * 0.05) end
    lo = math.max(0, lo - pad)
    hi = hi + pad

    for i = 0, 3 do
        local val = lo + (hi - lo) * i / 3
        local py = (val - lo) / (hi - lo) * ph
        local t = plot.textures:get()
        t:SetColorTexture(0.95, 0.90, 0.80, i == 0 and 0.22 or 0.06)
        t:ClearAllPoints()
        t:SetPoint("BOTTOMLEFT", plot, "BOTTOMLEFT", 0, py)
        t:SetSize(pw, 1)
        local lbl = plot.labels:get()
        lbl:ClearAllPoints()
        lbl:SetPoint("RIGHT", plot, "BOTTOMLEFT", -8, py)
        lbl:SetJustifyH("RIGHT")
        lbl:SetText(ShortMoney(val))
    end

    local screenPts = {}
    local step = math.max(1, math.ceil(#pts / 80))
    for i = 1, #pts, step do
        local pt = pts[i]
        local px = (pt[1] - tMin) / (tMax - tMin) * pw
        local py = (pt[2] - lo) / (hi - lo) * ph
        screenPts[#screenPts + 1] = { t = pt[1], v = pt[2], px = px, py = py }
    end
    if screenPts[#screenPts].t ~= pts[#pts][1] then
        local pt = pts[#pts]
        screenPts[#screenPts + 1] = {
            t = pt[1],
            v = pt[2],
            px = pw,
            py = (pt[2] - lo) / (hi - lo) * ph,
        }
    end

    plot.marker:SetColorTexture(THEME.gold[1], THEME.gold[2], THEME.gold[3], 0.45)
    plot.hoverDot:SetColorTexture(1, 0.90, 0.30, 1)

    local prev
    for _, sp in ipairs(screenPts) do
        local dot = plot.textures:get()
        dot:SetColorTexture(1, 0.84, 0.14, 1)
        dot:ClearAllPoints()
        dot:SetPoint("BOTTOMLEFT", plot, "BOTTOMLEFT", sp.px - 2.5, sp.py - 2.5)
        dot:SetSize(5, 5)
        if prev then
            local ln = plot.lines:get()
            if ln and ln.SetStartPoint then
                if ln.SetColorTexture then ln:SetColorTexture(THEME.gold[1], THEME.gold[2], THEME.gold[3], 0.95) end
                ln:SetStartPoint("BOTTOMLEFT", plot, prev.px, prev.py)
                ln:SetEndPoint("BOTTOMLEFT", plot, sp.px, sp.py)
            end
        end
        prev = sp
    end

    local fmt = (tMax - tMin) <= 2 * 86400 and "%H:%M" or "%m-%d"
    local lx1 = plot.labels:get()
    lx1:ClearAllPoints()
    lx1:SetPoint("TOPLEFT", plot, "BOTTOMLEFT", 0, -5)
    lx1:SetText(date(fmt, tMin))
    local lx2 = plot.labels:get()
    lx2:ClearAllPoints()
    lx2:SetPoint("TOPRIGHT", plot, "BOTTOMRIGHT", 0, -5)
    lx2:SetText(date(fmt, tMax))

    plot.pts = screenPts
end

-- Generic interactive line chart for per-hour metric curves (Gold, XP, Honor, Reputation).
-- rawPts: array of { x = number, v = number, label = optional string, rate = optional number }
local function DrawSeriesChart(chartBox, curW, rawPts, opts, boxH)
    opts = opts or {}
    local plot = chartBox.plot
    plot.textures:reset()
    plot.lines:reset()
    plot.labels:reset()
    plot.marker:Hide()
    plot.hoverDot:Hide()
    plot.hovered = nil
    plot.pts = nil
    if GameTooltip and GameTooltip.IsOwned and GameTooltip:IsOwned(plot) then GameTooltip:Hide() end

    local col = opts.color or { THEME.gold[1], THEME.gold[2], THEME.gold[3] }
    chartBox.seriesLabel = opts.seriesLabel or opts.title or ""
    chartBox.seriesColor = col
    chartBox.hoverFormatX = opts.hoverFormatX
    chartBox.hoverFormatVal = opts.hoverFormatVal
    chartBox.hoverFormatSub = opts.hoverFormatSub
    chartBox.heading:SetText(opts.title or "")
    chartBox.hint:SetText(opts.hint or "")

    local pts = rawPts or {}
    if #pts < 2 then
        plot.empty:SetText(opts.emptyText or ns.L.metricChartEmpty or ns.L.chartEmpty)
        plot.empty:Show()
        return
    end
    plot.empty:Hide()

    local effectiveBoxH = boxH or (CHART_H + 34)
    local pw = math.max(120, (curW - 2 * PAD) - CHART_AXIS_W - 16)
    local ph = math.max(56, effectiveBoxH - 52)
    plot.plotW, plot.plotH = pw, ph

    local xMin, xMax = pts[1].x, pts[#pts].x
    if xMax <= xMin then xMax = xMin + 1 end
    local lo, hi = pts[1].v, pts[1].v
    for _, pt in ipairs(pts) do
        if pt.v < lo then lo = pt.v end
        if pt.v > hi then hi = pt.v end
    end
    local dataLo = lo
    if opts.zeroBase then lo = math.min(0, lo) end
    local pad = (hi - lo) * 0.12
    if pad == 0 then pad = math.max(opts.minPad or 10, math.abs(hi) * 0.1) end
    -- Series that never go below zero keep their floor at zero; real negatives (net profit) extend the axis.
    if not opts.zeroBase then
        lo = (dataLo >= 0) and math.max(0, lo - pad) or (lo - pad)
    elseif lo < 0 then
        lo = lo - pad
    end
    hi = hi + pad

    local fmtAxis = opts.formatAxis
        or function(v) return ns.Metrics and ns.Metrics.FormatCompact(v) or tostring(math.floor(v + 0.5)) end

    for i = 0, 3 do
        local val = lo + (hi - lo) * i / 3
        local py = (val - lo) / (hi - lo) * ph
        local t = plot.textures:get()
        t:SetColorTexture(0.95, 0.90, 0.80, i == 0 and 0.22 or 0.06)
        t:ClearAllPoints()
        t:SetPoint("BOTTOMLEFT", plot, "BOTTOMLEFT", 0, py)
        t:SetSize(pw, 1)
        local lbl = plot.labels:get()
        lbl:ClearAllPoints()
        lbl:SetPoint("RIGHT", plot, "BOTTOMLEFT", -8, py)
        lbl:SetJustifyH("RIGHT")
        lbl:SetText(fmtAxis(val))
    end

    plot.marker:SetColorTexture(col[1], col[2], col[3], 0.45)
    plot.hoverDot:SetColorTexture(math.min(1, col[1] + 0.15), math.min(1, col[2] + 0.15), math.min(1, col[3] + 0.15), 1)

    -- Dashed zero line when the axis spans negative values.
    if lo < 0 and hi > 0 then
        local zy = (0 - lo) / (hi - lo) * ph
        local zt = plot.textures:get()
        zt:SetColorTexture(0.95, 0.60, 0.30, 0.35)
        zt:ClearAllPoints()
        zt:SetPoint("BOTTOMLEFT", plot, "BOTTOMLEFT", 0, zy)
        zt:SetSize(pw, 1)
    end

    local screenPts = {}
    local step = math.max(1, math.ceil(#pts / 80))
    -- Thinned curves keep the first point plus the lowest and highest point of every bucket, so peaks survive.
    local keep = {}
    for b = 1, #pts, step do
        keep[b] = true
        local e = math.min(#pts, b + step - 1)
        local mi, ma = b, b
        for i = b, e do
            if pts[i].v < pts[mi].v then mi = i end
            if pts[i].v > pts[ma].v then ma = i end
        end
        keep[mi] = true
        keep[ma] = true
    end
    for i = 1, #pts do
        if keep[i] then
            local pt = pts[i]
            local px = (pt.x - xMin) / (xMax - xMin) * pw
            local py = (pt.v - lo) / (hi - lo) * ph
            screenPts[#screenPts + 1] = { t = pt.x, v = pt.v, label = pt.label, rate = pt.rate, px = px, py = py }
        end
    end
    local lastRaw = pts[#pts]
    if screenPts[#screenPts].t ~= lastRaw.x then
        screenPts[#screenPts + 1] = {
            t = lastRaw.x,
            v = lastRaw.v,
            label = lastRaw.label,
            rate = lastRaw.rate,
            px = pw,
            py = (lastRaw.v - lo) / (hi - lo) * ph,
        }
    end

    local prev
    for _, sp in ipairs(screenPts) do
        local dot = plot.textures:get()
        dot:SetColorTexture(col[1], col[2], col[3], 1)
        dot:ClearAllPoints()
        dot:SetPoint("BOTTOMLEFT", plot, "BOTTOMLEFT", sp.px - 2.5, sp.py - 2.5)
        dot:SetSize(5, 5)
        if prev then
            local ln = plot.lines:get()
            if ln and ln.SetStartPoint then
                if ln.SetColorTexture then ln:SetColorTexture(col[1], col[2], col[3], 0.95) end
                ln:SetStartPoint("BOTTOMLEFT", plot, prev.px, prev.py)
                ln:SetEndPoint("BOTTOMLEFT", plot, sp.px, sp.py)
            end
        end
        prev = sp
    end

    local lx1 = plot.labels:get()
    lx1:ClearAllPoints()
    lx1:SetPoint("TOPLEFT", plot, "BOTTOMLEFT", 0, -5)
    lx1:SetText(opts.xStartLabel or (opts.formatX and opts.formatX(pts[1]) or tostring(xMin)))
    local lx2 = plot.labels:get()
    lx2:ClearAllPoints()
    lx2:SetPoint("TOPRIGHT", plot, "BOTTOMRIGHT", 0, -5)
    lx2:SetText(opts.xEndLabel or (opts.formatX and opts.formatX(lastRaw) or tostring(xMax)))

    plot.pts = screenPts
end

-- Alt+right-click on an item row: cycles its price override none -> ignore -> vendor -> none and says what changed.
-- Shared by the dashboard table and the loot tracker; a plain right-click must never alter prices.
local function CycleItemOverride(id, name)
    if not (id and ns.SetItemOverride and ns.GetItemOverride) then return false end
    local L = ns.L
    local function label(ov)
        if not ov then return L.overrideNone end
        if ov.mode == "ignore" then return L.overrideIgnored end
        if ov.mode == "vendor" then return L.overrideVendor end
        if ov.mode == "fixed" then return L.overrideFixed:format(ns.Money(ov.price or 0)) end
        return L.overrideNone
    end
    local cur = ns.GetItemOverride(id)
    local before = label(cur)
    if not cur then
        ns.SetItemOverride(id, "ignore", nil, name)
    elseif cur.mode == "ignore" then
        ns.SetItemOverride(id, "vendor", nil, name)
    else
        ns.SetItemOverride(id, "clear")
    end
    ns.Print(L.overrideCycle:format(name or ("#" .. id), before, label(ns.GetItemOverride(id))))
    return true
end

-- One shared dropdown/context menu (settings dropdowns, the tracker's options menu, the HUD menu). `entries` is a list
-- of { text, checked, radio, header, disabled, tip, onClick }; header rows are plain captions, `radio` rows show a radio
-- button, `tip` is a tooltip. The menu opens under `anchor`, closes on a click outside, Escape or a pick, and scrolls
-- with the mouse wheel when it is longer than MAX_ROWS. `opts.onClose` runs once when it closes.
local PopupMenu = { rows = {}, entries = {}, offset = 0 }
do
    local ROW_H, MAX_ROWS, PADX = 20, 18, 6
    local RADIO, RADIO_W = "Interface\\Buttons\\UI-RadioButton", 18 -- ring in the first quarter, dot in the second
    local OPAQUE = { THEME.bg[1], THEME.bg[2], THEME.bg[3], 1 } -- the menu lies on top of other text
    local frame, catcher

    local function Closed()
        local onClose = PopupMenu.onClose
        PopupMenu.onClose = nil
        if onClose then onClose() end
    end

    local function LetKeysThrough()
        if InCombatLockdown and InCombatLockdown() then return end
        if frame.SetPropagateKeyboardInput then frame:SetPropagateKeyboardInput(true) end
    end

    local function Layout()
        local n = #PopupMenu.entries
        local shown = math.min(n, MAX_ROWS)
        PopupMenu.offset = math.max(0, math.min(PopupMenu.offset, n - shown))
        for i = 1, shown do
            local row, e = PopupMenu.rows[i], PopupMenu.entries[i + PopupMenu.offset]
            row.entry = e
            row.ring:SetShown(e.radio and true or false)
            row.dot:SetShown(e.radio and e.checked and true or false)
            row.rule:SetShown(e.separator and i > 1 or false)
            local mark = e.radio and "" or (e.checked and "|cffe8c46a> |r" or "  ")
            row.label:SetPoint("LEFT", e.radio and 4 + RADIO_W or 4, 0)
            row.label:SetText(mark .. tostring(e.text))
            local c = e.header and THEME.gold or (e.disabled and THEME.dim) or (e.checked and THEME.text) or THEME.muted
            row.label:SetTextColor(c[1], c[2], c[3])
            row:SetShown(true)
        end
        for i = shown + 1, #PopupMenu.rows do
            PopupMenu.rows[i].entry = nil
            PopupMenu.rows[i]:SetShown(false)
        end
        frame:SetHeight(shown * ROW_H + 8)
    end

    function PopupMenu.Close()
        if frame then frame:Hide() end
        if catcher then catcher:Hide() end
        Closed()
    end

    function PopupMenu.Open(anchor, entries, opts)
        opts = opts or {}
        Closed()
        if not frame then
            catcher = CreateFrame("Button", nil, UIParent)
            catcher:SetAllPoints(UIParent)
            catcher:SetFrameStrata("DIALOG")
            catcher:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            catcher:SetScript("OnClick", PopupMenu.Close)
            frame = CreateFrame("Frame", "GoldPerHourPopupMenu", UIParent)
            frame:SetFrameStrata("FULLSCREEN_DIALOG")
            frame:SetClampedToScreen(true)
            frame:EnableMouse(true)
            frame:EnableMouseWheel(true)
            frameBox(frame, OPAQUE, THEME.borderHi)
            -- Deliberately not in UISpecialFrames: Escape would close the dashboard together with the menu.
            -- The menu takes the keyboard while shown, closes on Escape and lets every other key through.
            frame:EnableKeyboard(true)
            frame:SetScript("OnKeyDown", function(self, key)
                -- SetPropagateKeyboardInput is restricted in combat: close the menu instead of swallowing keys.
                if InCombatLockdown and InCombatLockdown() then
                    PopupMenu.Close()
                    return
                end
                if key == "ESCAPE" then
                    if self.SetPropagateKeyboardInput then self:SetPropagateKeyboardInput(false) end
                    PopupMenu.Close()
                    -- Not in this frame (Escape would reach the game): a menu opened in combat must let keys through.
                    C_Timer.After(0, LetKeysThrough)
                elseif self.SetPropagateKeyboardInput then
                    self:SetPropagateKeyboardInput(true)
                end
            end)
            frame:SetScript("OnHide", function()
                if catcher then catcher:Hide() end
                Closed()
            end)
            frame:SetScript("OnMouseWheel", function(_, delta)
                PopupMenu.offset = PopupMenu.offset - delta * 3
                Layout()
            end)
            PopupMenu.frame, PopupMenu.catcher = frame, catcher
            LetKeysThrough()
        end
        PopupMenu.entries, PopupMenu.offset = entries, opts.offset or 0
        local width = opts.width or 0
        for _, e in ipairs(entries) do
            width = math.max(width, #tostring(e.text) * 6 + (e.radio and 40 or 28))
        end
        width = math.min(math.max(width, 120), 280)
        frame:SetWidth(width)
        for i = #PopupMenu.rows + 1, math.min(#entries, MAX_ROWS) do
            local row = CreateFrame("Button", nil, frame)
            row:SetHeight(ROW_H)
            row:SetPoint("TOPLEFT", PADX, -4 - (i - 1) * ROW_H)
            row:SetPoint("TOPRIGHT", -PADX, -4 - (i - 1) * ROW_H)
            local hl = solid(row, "BACKGROUND", THEME.hover)
            hl:SetAllPoints()
            hl:Hide()
            -- The dot is only the filling: the client's radio button draws it on top of the empty ring.
            row.ring = row:CreateTexture(nil, "ARTWORK", nil, 0)
            row.dot = row:CreateTexture(nil, "ARTWORK", nil, 1)
            for n, tex in ipairs({ row.ring, row.dot }) do
                tex:SetTexture(RADIO)
                tex:SetTexCoord((n - 1) * 0.25, n * 0.25, 0, 1)
                tex:SetSize(14, 14)
                tex:SetPoint("LEFT", 4, 0)
            end
            row.rule = solid(row, "BORDER", THEME.border)
            row.rule:SetPoint("TOPLEFT")
            row.rule:SetPoint("TOPRIGHT")
            row.rule:SetHeight(1)
            row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.label:SetPoint("LEFT", 4, 0)
            row.label:SetPoint("RIGHT", -4, 0)
            row.label:SetJustifyH("LEFT")
            row.label:SetWordWrap(false)
            row:SetScript("OnEnter", function(self)
                local e = self.entry
                if not e then return end
                if not e.header and not e.disabled then hl:Show() end
                if e.tip then
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetText(tostring(e.text), 1, 0.82, 0)
                    GameTooltip:AddLine(e.tip, 0.85, 0.85, 0.85, true)
                    GameTooltip:Show()
                end
            end)
            local function release(self)
                hl:Hide()
                if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
            end
            row:SetScript("OnLeave", release)
            row:SetScript("OnHide", release) -- a pick hides the row under the mouse
            row:SetScript("OnClick", function(self)
                local e = self.entry
                if not e or e.header or e.disabled then return end
                PopupMenu.Close()
                if e.onClick then e.onClick() end
            end)
            PopupMenu.rows[i] = row
        end
        -- The menu follows the scale of the window it hangs from (the dashboard has its own scale).
        local as = anchor and anchor.GetEffectiveScale and anchor:GetEffectiveScale()
        local us = UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()
        if type(as) == "number" and type(us) == "number" and us > 0 and as > 0 and frame.SetScale then
            frame:SetScale(as / us)
        end
        frame:ClearAllPoints()
        if opts.alignRight then
            frame:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -2)
        else
            frame:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -2)
        end
        Layout()
        -- A menu never outlives the window it hangs from (key binding, slash command, Escape).
        PopupMenu.hooked = PopupMenu.hooked or setmetatable({}, { __mode = "k" })
        if anchor and anchor.HookScript and not PopupMenu.hooked[anchor] then
            PopupMenu.hooked[anchor] = true
            anchor:HookScript("OnHide", PopupMenu.Close)
        end
        catcher:Show()
        frame:Show()
        PopupMenu.onClose = opts.onClose
        return frame
    end
end

---------------------------------------------------------------------------
-- Text helpers shared by the dashboard tables and the CSV export. Pure functions (no frames, no game API): the
-- tests call them directly.
---------------------------------------------------------------------------
local Csv = {}
ns.Csv = Csv

-- Coin icons from GetMoneyString become g/s/c so plain text (chat, CSV, sort keys) keeps its denominations.
local COIN_LETTERS = { Gold = "g", Silver = "s", Copper = "c" }

-- Removes colour codes, textures and item links from a display string.
function Csv.StripCodes(s)
    if type(s) ~= "string" then return tostring(s or "") end
    s = s:gsub("|T[^|]-(%a+)Icon[^|]-|t", function(coin) return COIN_LETTERS[coin] end)
    return (s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", ""):gsub("|H.-|h(.-)|h", "%1"))
end

-- One CSV field (RFC 4180): quoted when it holds a comma, a quote or a line break, quotes doubled.
function Csv.Field(text)
    text = tostring(text == nil and "" or text)
    if text:find('[,"\r\n]') then return '"' .. text:gsub('"', '""') .. '"' end
    return text
end

-- A number as plain text without a thousands separator or ".0"; nil for NaN and infinity.
function Csv.Number(n)
    if type(n) ~= "number" or n ~= n or n == math.huge or n == -math.huge then return nil end
    if n == math.floor(n) and math.abs(n) < 1e15 then return ("%d"):format(n) end
    return (("%.10g"):format(n))
end

-- Display text that is a date or time ("2026-12-14 09:30", "12-14 09:30"): such a cell stays as shown.
local function IsDateText(text) return text:match("^%d%d%d%d%-%d%d%-%d%d") ~= nil or text:match("^%d%d%-%d%d%s") ~= nil end

-- Value of one cell: row.raw[col] (number, or false to keep the text) wins, then the numeric sort key of the row
-- when the shown text starts like a number (so "--" placeholders and dates stay text), then a plain integer.
-- Money is copper and durations are seconds wherever a raw value exists; everything else is the displayed text.
function Csv.CellValue(row, col)
    local text = Csv.StripCodes(row.cells and row.cells[col] or ""):match("^%s*(.-)%s*$")
    local raw = row.raw and row.raw[col]
    if raw == false then return text end
    if type(raw) == "number" then return Csv.Number(raw) or text end
    local key = row.sort and row.sort[col]
    if type(key) == "number" and text:match("^[%+%-~]?%d") and not IsDateText(text) then
        return Csv.Number(key) or text
    end
    local plain = text:gsub(",", "")
    if plain:match("^%-?%d+$") then return plain end
    return text
end

-- CSV text of a table: a header row from the column labels, then one line per data row (section rows are skipped) in
-- the order given. `opts.eol` is the line separator ("\n" by default; RFC 4180 itself says "\r\n").
function Csv.Build(cols, rows, opts)
    local eol = opts and opts.eol or "\n"
    local lines = {}
    cols = cols or {}
    if #cols > 0 then
        local hdr = {}
        for i, col in ipairs(cols) do
            hdr[i] = Csv.Field(Csv.StripCodes(col.label or ""))
        end
        lines[1] = table.concat(hdr, ",")
    end
    for _, row in ipairs(rows or {}) do
        if not row.isSection and row.cells then
            local out = {}
            for c = 1, #cols do
                out[c] = Csv.Field(Csv.CellValue(row, c))
            end
            lines[#lines + 1] = table.concat(out, ",")
        end
    end
    return table.concat(lines, eol)
end

ns.StatsUI = {
    PopupMenu = PopupMenu,
    PAD = PAD,
    CHART_H = CHART_H,
    CHART_AXIS_W = CHART_AXIS_W,
    THEME = THEME,
    CLASS_COLORS = CLASS_COLORS,
    QUALITY_COLORS = QUALITY_COLORS,
    colorTex = colorTex,
    solid = solid,
    frameBox = frameBox,
    divider = divider,
    flatButton = flatButton,
    ColorText = ColorText,
    SignedMoney = SignedMoney,
    DeltaText = DeltaText,
    ShortMoney = ShortMoney,
    Duration = Duration,
    ItemText = ItemText,
    QUALITY_RGB = QUALITY_RGB,
    FormatRate = FormatRate,
    FormatRateN = FormatRateN,
    LOW_SAMPLE_KILLS = LOW_SAMPLE_KILLS,
    KindTag = KindTag,
    MobTitle = MobTitle,
    ClampWindow = ClampWindow,
    FillMobTooltip = FillMobTooltip,
    HelpIcon = HelpIcon,
    Throttle = Throttle,
    EventRefreshDelay = EventRefreshDelay,
    Confirm = Confirm,
    ButtonTip = ButtonTip,
    CycleItemOverride = CycleItemOverride,
    NewPool = NewPool,
    BuildChart = BuildChart,
    DrawWealthChart = DrawWealthChart,
    DrawSeriesChart = DrawSeriesChart,
}
