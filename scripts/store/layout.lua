-- Frames with real anchor layout and a drawing list, for the pictures of the project page (scripts/store_images.py).
-- Adapted from the simulated client of Ravenpost. The game API comes from the STUBS of tests/test_addon.py; this file
-- only replaces their widgets, so it is loaded after them.
local host = ...
local Sim = { frames = {}, missing = {} }
local floor, max, min = math.floor, math.max, math.min

-- Regions ------------------------------------------------------------------------------------------------------------------

local Region, Frame, Texture, FontString, EditBox = {}, {}, {}, {}, {}
local order = 0

local function new(class, kind, parent, name)
    order = order + 1
    local o = setmetatable({
        kind = kind,
        parent = parent,
        name = name,
        shown = true,
        points = {},
        w = 0,
        h = 0,
        alpha = 1,
        scale = 1,
        order = order,
        scripts = {},
        children = {},
        regions = {},
        level = parent and (parent.level or 0) + 1 or 0,
    }, class)
    return o
end

local dirty = 0
local function touch() dirty = dirty + 1 end

local FRACTION = {
    TOPLEFT = { 0, 1 },
    TOP = { 0.5, 1 },
    TOPRIGHT = { 1, 1 },
    LEFT = { 0, 0.5 },
    CENTER = { 0.5, 0.5 },
    RIGHT = { 1, 0.5 },
    BOTTOMLEFT = { 0, 0 },
    BOTTOM = { 0.5, 0 },
    BOTTOMRIGHT = { 1, 0 },
}

-- Rectangle in the coordinates of UIParent: left, bottom, right, top; nil without anchors.
local function rect(o)
    if o.cacheAt == dirty then
        if o.cache == false then return nil end
        return unpack(o.cache)
    end
    if o.solving then error("anchor loop at " .. tostring(o.name or o.kind)) end
    o.solving = true
    local s = o:GetEffectiveScale()
    local l, b, r, t, cx, cy
    if o.isRoot then
        l, b, r, t = 0, 0, o.w, o.h
    else
        for _, p in ipairs(o.points) do
            local rl, rb, rr, rt = rect(p.rel)
            if not rl then
                o.solving = nil
                o.cache, o.cacheAt = false, dirty
                return nil
            end
            local fx, fy = unpack(FRACTION[p.relPoint])
            local x, y = rl + (rr - rl) * fx + p.x * s, rb + (rt - rb) * fy + p.y * s
            local mine = FRACTION[p.point]
            if mine[1] == 0 then
                l = x
            elseif mine[1] == 1 then
                r = x
            else
                cx = x
            end
            if mine[2] == 0 then
                b = y
            elseif mine[2] == 1 then
                t = y
            else
                cy = y
            end
        end
        if #o.points == 0 then
            o.solving = nil
            o.cache, o.cacheAt = false, dirty
            return nil
        end
        local function axis(lo, hi, mid, size)
            if lo and hi then return lo, hi end
            if lo and mid then return lo, 2 * mid - lo end
            if hi and mid then return 2 * mid - hi, hi end
            if lo then return lo, lo + size end
            if hi then return hi - size, hi end
            return mid - size / 2, mid + size / 2
        end
        local w, h = o.w * s, o.h * s
        if o.kind == "FontString" then
            if l and r then
                o.fixedW = (r - l) / s
            else
                o.fixedW = nil
            end
            if w == 0 then w = o:NaturalWidth() * s end
            if h == 0 then h = o:GetStringHeight() * s end
        elseif o.kind == "EditBox" and o.multi and h == 0 then
            h = o:GetHeight() * s
        end
        l, r = axis(l, r, cx or (not l and not r and 0) or nil, w)
        b, t = axis(b, t, cy or (not b and not t and 0) or nil, h)
    end
    o.solving = nil
    o.cache, o.cacheAt = { l, b, r, t }, dirty
    return l, b, r, t
end
Sim.rect = rect

function Region:GetEffectiveScale() return self.scale * (self.parent and self.parent:GetEffectiveScale() or 1) end
function Region:SetPoint(point, a, b, c, d)
    local rel, relPoint, x, y
    if type(a) == "table" then
        rel, relPoint, x, y = a, b, c, d
        if type(b) == "number" then
            relPoint, x, y = point, b, c
        end
    elseif type(a) == "number" then
        rel, relPoint, x, y = self.parent, point, a, b
    else
        assert(a == nil, "bad anchor " .. tostring(a))
        rel, relPoint, x, y = self.parent, b or point, c, d
    end
    assert(FRACTION[point], "bad point " .. tostring(point))
    assert(rel, "no anchor frame")
    local p = { point = point, rel = rel, relPoint = relPoint or point, x = x or 0, y = y or 0 }
    for i, old in ipairs(self.points) do
        if old.point == point then
            if old.rel == p.rel and old.relPoint == p.relPoint and old.x == p.x and old.y == p.y then return end
            self.points[i] = p
            touch()
            return Sim.Resized(self)
        end
    end
    self.points[#self.points + 1] = p
    touch()
    Sim.Resized(self)
end
function Region:ClearAllPoints()
    self.points = {}
    touch()
end
function Region:SetAllPoints(rel)
    self:ClearAllPoints()
    self:SetPoint("TOPLEFT", rel or self.parent, "TOPLEFT", 0, 0)
    self:SetPoint("BOTTOMRIGHT", rel or self.parent, "BOTTOMRIGHT", 0, 0)
end
function Region:GetPoint(i)
    local p = self.points[i or 1]
    if p then return p.point, p.rel, p.relPoint, p.x, p.y end
end
function Region:SetSize(w, h)
    if self.w == w and self.h == h then return end
    self.w, self.h = w, h
    touch()
    Sim.Resized(self)
end
function Region:SetWidth(w) self:SetSize(w, self.h) end
function Region:SetHeight(h) self:SetSize(self.w, h) end
function Region:GetWidth()
    local l, _, r = rect(self)
    return l and (r - l) / self:GetEffectiveScale() or self.w
end
function Region:GetHeight()
    local _, b, _, t = rect(self)
    return b and (t - b) / self:GetEffectiveScale() or self.h
end
function Region:GetSize() return self:GetWidth(), self:GetHeight() end
function Region:GetLeft() return (rect(self)) / self:GetEffectiveScale() end
function Region:GetTop() return select(4, rect(self)) / self:GetEffectiveScale() end
function Region:GetCenter()
    local l, b, r, t = rect(self)
    local s = self:GetEffectiveScale()
    return (l + r) / 2 / s, (b + t) / 2 / s
end
function Region:IsShown() return self.shown end
function Region:IsVisible() return self.shown and (self.parent == nil or self.parent:IsVisible()) end
function Region:Show() self:SetShown(true) end
function Region:Hide() self:SetShown(false) end
function Region:SetShown(on)
    assert(type(on) == "boolean", "SetShown needs a boolean, got " .. type(on))
    if self.shown == on then return end
    local was = self:IsVisible()
    self.shown = on
    if self:IsVisible() ~= was then Sim.Visibility(self, on) end
end
function Region:SetAlpha(a)
    assert(type(a) == "number")
    self.alpha = a
end
function Region:GetAlpha() return self.alpha end
function Region:GetObjectType() return self.kind end
function Region:GetName() return self.name end
function Region:GetParent() return self.parent end
function Region:SetParent(p)
    if self.parent then
        for i, c in ipairs(self.parent.children) do
            if c == self then
                table.remove(self.parent.children, i)
                break
            end
        end
    end
    self.parent = p
    if self.scripts then p.children[#p.children + 1] = self end
    touch()
end
function Region:IsMouseOver() return Sim.mouse == self end

function Sim.Visibility(o, on)
    local fn = o.scripts[on and "OnShow" or "OnHide"]
    if fn then fn(o) end
    for _, child in ipairs({ unpack(o.children) }) do
        if child.shown then Sim.Visibility(child, on) end
    end
end

-- OnSizeChanged is delivered when the layout settles, as in the client.
function Sim.Resized() Sim.sizeDirty = true end
function Sim.Settle()
    for _ = 1, 12 do
        if not Sim.sizeDirty then return end
        Sim.sizeDirty = nil
        for _, f in ipairs(Sim.frames) do
            if f.scripts.OnSizeChanged and f:IsVisible() then
                local w, h = f:GetSize()
                if w ~= f.lastW or h ~= f.lastH then
                    f.lastW, f.lastH = w, h
                    f.scripts.OnSizeChanged(f, w, h)
                end
            end
        end
    end
end

-- Frames ----------------------------------------------------------------------------------------------------------------------------

local NOOP = {
    "SetClampedToScreen",
    "SetToplevel",
    "RegisterForDrag",
    "RegisterForClicks",
    "SetMovable",
    "SetResizable",
    "StartMoving",
    "StartSizing",
    "StopMovingOrSizing",
    "EnableMouseWheel",
    "SetClipsChildren",
}
for _, name in ipairs(NOOP) do
    Frame[name] = function() end
end
function Frame:EnableMouse(on) self.mouse = on end
function Frame:SetHyperlinksEnabled(on) self.links = on end
-- A click on the first link of a text. Only the frame that owns the text hears of it.
function Sim.ClickLink(text, button)
    local owner = text.parent
    local link, shown = text:GetText():match("|H(.-)|h(.-)|h")
    assert(link and owner:IsVisible(), "no link to click on")
    if owner.links and owner.scripts.OnHyperlinkClick then
        owner.scripts.OnHyperlinkClick(owner, link, ("|H%s|h%s|h"):format(link, shown), button or "LeftButton")
    end
    Sim.Settle()
end
function Frame:SetResizeBounds(w, h)
    self.minW, self.minH = w, h
end
function Frame:SetFrameStrata(s) self.strata = s end
function Frame:SetFrameLevel(l)
    local shift = l - self.level
    self.level = l
    for _, c in ipairs(self.children) do
        c:SetFrameLevel(c.level + shift)
    end
end
local function highest(f)
    local top = f.level
    for _, c in ipairs(f.children) do
        top = max(top, highest(c))
    end
    return top
end
function Frame:Raise()
    local top = 0
    for _, other in ipairs(self.parent.children) do
        if other ~= self and other.strata == self.strata and other.shown then top = max(top, highest(other)) end
    end
    if self.level <= top then self:SetFrameLevel(top + 1) end
end
function Frame:GetFrameLevel() return self.level end
function Frame:SetScale(s)
    assert(s > 0)
    self.scale = s
    touch()
    Sim.sizeDirty = true
end
function Frame:GetScale() return self.scale end
local SCRIPTS = {}
for s in
    ("OnEvent OnUpdate OnShow OnHide OnClick OnEnter OnLeave OnMouseDown OnMouseUp OnMouseWheel OnDragStart OnDragStop OnSizeChanged OnTextChanged OnEnterPressed OnEscapePressed OnTabPressed OnArrowPressed OnEditFocusGained OnEditFocusLost OnCursorChanged OnValueChanged OnHyperlinkClick OnHyperlinkEnter OnHyperlinkLeave"):gmatch(
        "%S+"
    )
do
    SCRIPTS[s] = true
end
function Frame:SetScript(name, fn)
    assert(SCRIPTS[name], "unknown script " .. name)
    self.scripts[name] = fn
end
function Frame:GetScript(name) return self.scripts[name] end
function Frame:HookScript(name, fn)
    local old = self.scripts[name]
    self:SetScript(name, old and function(...)
        old(...)
        fn(...)
    end or fn)
end
function Frame:RegisterEvent(e)
    self.events = self.events or {}
    self.events[e] = true
end
function Frame:CreateTexture(name, layer, _, sub)
    local t = new(Texture, "Texture", self, name)
    t.layer, t.sub, t.color = layer or "ARTWORK", sub or 0, { 1, 1, 1, 1 }
    self.regions[#self.regions + 1] = t
    return t
end
function Frame:CreateFontString(name, layer)
    local t = new(FontString, "FontString", self, name)
    t.layer, t.sub, t.color, t.text, t.justify = layer or "ARTWORK", 0, { 1, 1, 1, 1 }, "", "CENTER"
    t.wrap, t.spacing = true, 0
    self.regions[#self.regions + 1] = t
    return t
end
function Frame:Click(button)
    assert(self:IsVisible(), "click on a hidden button")
    if self.scripts.OnClick then self.scripts.OnClick(self, button or "LeftButton") end
    Sim.Settle()
end
function Frame:SetAttribute(k, v)
    self.attributes = self.attributes or {}
    self.attributes[k] = v
end
function Frame:GetAttribute(k) return self.attributes and self.attributes[k] end
-- ScrollFrame
function Frame:SetScrollChild(c)
    self.scrollChild = c
    c.scrollParent = self
    c:SetPoint("TOPLEFT", self, "TOPLEFT", 0, 0)
end
-- The client only shifts the child. A child whose anchors were cleared is gone from the screen, as in the game.
function Frame:SetVerticalScroll(v)
    assert(v == v and v >= 0, "bad scroll")
    if #self.scrollChild.points == 0 then return end
    self.scrollChild:SetPoint("TOPLEFT", self, "TOPLEFT", 0, v)
end
-- Slider
function Frame:SetOrientation() end
function Frame:SetMinMaxValues(a, b)
    self.low, self.high = a, b
end
function Frame:SetValueStep() end
function Frame:SetObeyStepOnDrag() end
function Frame:SetThumbTexture(t) self.thumb = t end
function Frame:SetValue(v)
    v = max(self.low, min(self.high, v))
    self.value = v
    self.thumb:ClearAllPoints()
    self.thumb:SetPoint("CENTER", self, "LEFT", 7 + (v - self.low) / (self.high - self.low) * (self.w - 14), 0)
    if self.scripts.OnValueChanged then self.scripts.OnValueChanged(self, v, false) end
end

-- Textures
function Texture:SetTexture(f)
    self.file, self.atlas = f, nil
    self.solid = false
end
function Texture:SetColorTexture(r, g, b, a)
    self.file, self.atlas, self.color = nil, nil, { r, g, b, a or 1 }
    self.solid = true
end
function Texture:SetAtlas(name)
    self.atlas, self.file, self.solid = name, nil, false
end
function Texture:SetTexCoord(l, r, t, b) self.coords = { l, r, t, b } end
function Texture:SetBlendMode() end
function Texture:SetDesaturated(on)
    assert(type(on) == "boolean")
    self.gray = on
end
function Texture:SetVertexColor(r, g, b, a)
    self.color = { r, g, b, a or 1 }
    self.gradient = nil
end
function Texture:SetGradient(dir, a, b) self.gradient = { dir, a, b } end
function Texture:SetTextureSliceMargins(l, t, r, b) self.slice = { l, t, r, b } end
function Texture:SetSnapToPixelGrid() end
function Texture:SetTexelSnappingBias() end

-- Font strings
function FontString:SetFontObject(f)
    self.font = f
    touch()
end
function FontString:SetFont(file, size)
    self.font = { file = file, size = size }
    touch()
end
function FontString:GetFont() return self.font.file, self.font.size end
function FontString:SetText(t)
    assert(self.font, "Font not set")
    t = t == nil and "" or tostring(t)
    if t ~= self.text then
        self.text = t
        touch()
    end
end
function FontString:GetText() return self.text end
function FontString:SetTextColor(r, g, b, a) self.color = { r, g, b, a or 1 } end
function FontString:SetJustifyH(j) self.justify = j end
function FontString:SetWordWrap(on)
    self.wrap = on
    touch()
end
function FontString:SetNonSpaceWrap(on) self.nonSpace = on end
function FontString:SetSpacing(s)
    self.spacing = s
    touch()
end
function FontString:Lines(width)
    if width == 0 or not self.wrap then width = 100000 end
    return host.wrap(self.text, self.font.file, self.font.size, width),
        host.lines(self.text, self.font.file, self.font.size, width)
end
function FontString:NaturalWidth() return self:GetUnboundedStringWidth() end
function FontString:Limit() return self.w > 0 and self.w or self.fixedW or 0 end
function FontString:GetUnboundedStringWidth() return (host.measure(self.text, self.font.file, self.font.size)) end
function FontString:GetStringWidth()
    local limit = self:Limit()
    local w = self:GetUnboundedStringWidth()
    return limit > 0 and min(limit, w) or w
end
function FontString:IsTruncated()
    local limit = self:Limit()
    return limit > 0 and self:GetUnboundedStringWidth() > limit
end
function FontString:GetWrappedWidth() return (self:Lines(self:Limit())) end
function FontString:GetStringHeight()
    if #self.points > 0 and self.w == 0 and self.cacheAt ~= dirty and not self.solving then rect(self) end
    local _, n = self:Lines(self:Limit())
    return n * (floor(self.font.size * 1.21 + 0.5) + self.spacing) - self.spacing
end

-- Edit boxes
function EditBox:SetMultiLine(on) self.multi = on end
function EditBox:SetAutoFocus() end
function EditBox:SetFontObject(f) self.font = f end
function EditBox:SetSpacing(s) self.spacing = s end
function EditBox:SetTextColor(r, g, b, a) self.color = { r, g, b, a or 1 } end
function EditBox:HighlightText() end
function EditBox:SetCursorPosition() end
function EditBox:GetText() return self.text or "" end
function EditBox:SetText(t, user)
    self.text = t or ""
    touch()
    if self.scripts.OnTextChanged then self.scripts.OnTextChanged(self, user == true) end
end
function EditBox:Type(t)
    self:SetText(t, true)
    Sim.Settle()
end
function EditBox:Insert(t) self:SetText(self:GetText() .. t, true) end
function EditBox:GetCursorPosition() return #self:GetText() end
function EditBox:SetFocus()
    if Sim.focus == self then return end
    if Sim.focus then Sim.focus:ClearFocus() end
    Sim.focus = self
    if self.scripts.OnEditFocusGained then self.scripts.OnEditFocusGained(self) end
end
function EditBox:ClearFocus()
    if Sim.focus ~= self then return end
    Sim.focus = nil
    if self.scripts.OnEditFocusLost then self.scripts.OnEditFocusLost(self) end
end
function EditBox:HasFocus() return Sim.focus == self end
function EditBox:Press(key)
    self.scripts["On" .. key .. "Pressed"](self)
    Sim.Settle()
end
function EditBox:GetHeight()
    if not self.multi then return Region.GetHeight(self) end
    local n = host.lines(self:GetText(), self.font.file, self.font.size, self.w > 0 and self.w or 100000)
    return n * (floor(self.font.size * 1.21 + 0.5) + (self.spacing or 0))
end

-- Optional callbacks the addon puts on its own frames.
local OPTIONAL = {
    OnScroll = true,
    OnChange = true,
    OnPick = true,
    OnClose = true,
    OnSubmit = true,
    OnEscape = true,
    SetCompact = true,
}

local function strict(class, name, bases)
    class.__index = function(_, key)
        local v = rawget(class, key)
        for _, base in ipairs(bases) do
            if v == nil then v = rawget(base, key) end
        end
        if v == nil and type(key) == "string" and not OPTIONAL[key] and key:match("^%u%l+%u") then
            Sim.missing[name .. ":" .. key] = true
        end
        return v
    end
end
strict(Frame, "Frame", { Region })
strict(EditBox, "EditBox", { Frame, Region })
strict(Texture, "Texture", { Region })
strict(FontString, "FontString", { Region })

UIParent = new(Frame, "Frame", nil, "UIParent")
UIParent.isRoot, UIParent.w, UIParent.h = true, 1366, 768
Minimap = new(Frame, "Frame", UIParent, "Minimap")
Minimap:SetSize(140, 140)
Minimap:SetPoint("TOPRIGHT", -20, -20)
Minimap.strata = "LOW"
UIParent.children[1] = Minimap

-- Font objects of the game that the addon uses: size and default color.
local FONT = "Fonts\\FRIZQT__.TTF"
local GOLD, WHITE, GREY = { 1, 0.82, 0 }, { 1, 1, 1 }, { 0.5, 0.5, 0.5 }
local FONTS = {
    GameFontNormal = { 12, GOLD },
    GameFontNormalSmall = { 10, GOLD },
    GameFontNormalLarge = { 16, GOLD },
    GameFontHighlight = { 12, WHITE },
    GameFontHighlightSmall = { 10, WHITE },
    GameFontHighlightSmallOutline = { 10, WHITE },
    GameFontHighlightLarge = { 16, WHITE },
    GameFontDisableSmall = { 10, GREY },
    GameFontDisable = { 12, GREY },
    NumberFontNormalSmall = { 10, WHITE },
    GameTooltipHeaderText = { 14, GOLD },
    GameTooltipText = { 12, WHITE },
    GameTooltipTextSmall = { 10, WHITE },
}
for name, def in pairs(FONTS) do
    FONTS[name] = { file = FONT, size = def[1], color = def[2], shadow = true }
    _G[name] = FONTS[name]
end

function FontString:SetFontObject(f)
    f = type(f) == "string" and assert(FONTS[f], "unknown font " .. f) or f
    self.font = f
    self.color = { f.color[1], f.color[2], f.color[3], 1 }
    touch()
end
function FontString:SetFont(file, size)
    self.font = { file = FONT, size = size, color = self.color, shadow = self.font and self.font.shadow }
    touch()
    return true
end
function FontString:SetShadowOffset() end
function FontString:SetShadowColor() end
function FontString:SetMaxLines(n) self.maxLines = n end
function FontString:SetJustifyV() end
EditBox.SetFontObject = function(self, f) self.font = type(f) == "string" and FONTS[f] or f end

function Frame:CreateFontString(name, layer, template)
    local t = new(FontString, "FontString", self, name)
    t.layer, t.sub, t.color, t.text, t.justify = layer or "ARTWORK", 0, { 1, 1, 1, 1 }, "", "CENTER"
    t.wrap, t.spacing = true, 0
    t:SetFontObject(template or "GameFontHighlight")
    self.regions[#self.regions + 1] = t
    return t
end

-- Lines of the charts.
local Line = {}
strict(Line, "Line", { Region })
function Frame:CreateLine(name, layer)
    local t = new(Line, "Line", self, name)
    t.layer, t.sub, t.color, t.thickness = layer or "ARTWORK", 0, { 1, 1, 1, 1 }, 1
    self.regions[#self.regions + 1] = t
    return t
end
function Line:SetStartPoint(point, rel, x, y) self.from = { point, rel, x or 0, y or 0 } end
function Line:SetEndPoint(point, rel, x, y) self.to = { point, rel, x or 0, y or 0 } end
function Line:SetThickness(n) self.thickness = n end
function Line:SetColorTexture(r, g, b, a) self.color = { r, g, b, a or 1 } end

-- Status bars: the fill is a texture as wide as the value says.
local function fill(bar)
    if not bar.fill then
        bar.fill = bar:CreateTexture(nil, "BORDER")
        bar.fill.isFill = true
    end
    return bar.fill
end
function Frame:SetStatusBarTexture(file) fill(self).file = file end
function Frame:SetStatusBarColor(r, g, b, a) fill(self).color = { r, g, b, a or 1 } end
function Frame:SetMinMaxValues(a, b)
    self.low, self.high = a, b
end
function Frame:SetValue(v) self.value = v end
function Frame:GetValue() return self.value end

-- Backdrops: a plain panel with a rounded edge, as the tooltip art looks.
local function backdrop(f)
    f.backdrop = f.backdrop or { bg = { 0, 0, 0, 0.8 }, edge = { 0.6, 0.6, 0.6, 1 } }
    return f.backdrop
end
function Frame:SetBackdrop(info)
    if info then
        backdrop(self)
    else
        self.backdrop = nil
    end
end
function Frame:SetBackdropColor(r, g, b, a) backdrop(self).bg = { r, g, b, a or 1 } end
function Frame:SetBackdropBorderColor(r, g, b, a) backdrop(self).edge = { r, g, b, a or 1 } end

for _, name in ipairs({
    "EnableKeyboard",
    "SetPropagateKeyboardInput",
    "SetHitRectInsets",
    "SetResizeBounds",
    "SetMinResize",
    "SetMaxResize",
    "SetHighlightTexture",
    "SetCheckedTexture",
    "SetNormalTexture",
    "SetPushedTexture",
    "UnregisterEvent",
    "SetID",
    "UpdateScrollChildRect",
    "SetAttribute",
    "UnregisterAllEvents",
    "RegisterUnitEvent",
    "LockHighlight",
}) do
    Frame[name] = function() end
end
function Frame:SetEnabled(on) self.enabled = on end
function Frame:SetText(t) self.label_ = t end -- template buttons, not in any picture
function Frame:GetText() return self.label_ end
function Frame:Enable() self.enabled = true end
function Frame:Disable() self.enabled = false end
function Frame:IsEnabled() return self.enabled ~= false end
function Frame:SetChecked(on) self.checked = on and true or false end
function Frame:GetChecked() return self.checked end
function Frame:GetVerticalScroll() return self.scrolled or 0 end
function Frame:GetVerticalScrollRange() return 0 end
function Frame:GetRight() return select(3, rect(self)) / self:GetEffectiveScale() end
function Frame:GetBottom() return select(2, rect(self)) / self:GetEffectiveScale() end
local setScroll = Frame.SetVerticalScroll
function Frame:SetVerticalScroll(v)
    self.scrolled = v
    if self.scrollChild then setScroll(self, v) end
end
local setScript = Frame.SetScript
function Frame:SetScript(name, fn)
    if name == "OnEvent" then handler = fn end -- the fire() of the test stubs
    setScript(self, name, fn)
end

UIParent = new(Frame, "Frame", nil, "UIParent")
UIParent.isRoot, UIParent.w, UIParent.h = true, 1366, 768
UISpecialFrames = {}

function CreateFrame(kind, name, parent, template)
    local f = new(kind == "EditBox" and EditBox or Frame, kind, parent, name)
    if kind == "Button" or kind == "CheckButton" or kind == "EditBox" then f.mouse = true end
    if kind == "EditBox" then f.color = { 1, 1, 1, 1 } end
    Sim.frames[#Sim.frames + 1] = f
    if parent then parent.children[#parent.children + 1] = f end
    if name then _G[name] = f end
    return f
end

-- The tooltip of the game, as far as the addon fills it.
local tip = CreateFrame("Frame", "GameTooltip", UIParent)
tip.strata, tip.shown = "FULLSCREEN", false
tip:SetBackdropColor(0.03, 0.03, 0.03, 0.95)
tip.rows = {}
function tip:ClearLines()
    for _, row in ipairs(self.rows) do
        row.left:Hide()
        row.right:Hide()
    end
    self.used = 0
end
function tip:SetOwner(owner, anchor)
    self.owner, self.anchor = owner, anchor
    self:ClearAllPoints()
    self:ClearLines()
    self:Hide()
end
function tip:GetOwner() return self.owner end
function tip:IsOwned(f) return self.owner == f end
function tip:row(text, r, g, b)
    self.used = (self.used or 0) + 1
    local n = self.used
    local row = self.rows[n]
    if not row then
        local font = n == 1 and "GameTooltipHeaderText" or "GameTooltipText"
        row =
            { left = self:CreateFontString(nil, "ARTWORK", font), right = self:CreateFontString(nil, "ARTWORK", font) }
        row.left:SetJustifyH("LEFT")
        row.right:SetJustifyH("RIGHT")
        row.left:SetWordWrap(false)
        row.right:SetWordWrap(false)
        self.rows[n] = row
    end
    local c = r and { r, g, b } or (n == 1 and GOLD or WHITE)
    row.left:SetText(text or "")
    row.left:SetTextColor(c[1], c[2], c[3])
    row.right:SetText("")
    row.left:Show()
    row.right:Show()
    return row
end
function tip:AddLine(text, r, g, b) self:row(text, r, g, b) end
function tip:SetText(text, r, g, b)
    self:ClearLines()
    self:row(text, r, g, b)
end
function tip:AddDoubleLine(left, right, lr, lg, lb, rr, rg, rb)
    local row = self:row(left, lr, lg, lb)
    row.right:SetText(right or "")
    row.right:SetTextColor(rr or 1, rg or 1, rb or 1)
end
function tip:Show()
    local width = 0
    for n = 1, self.used or 0 do
        local row = self.rows[n]
        local w = row.left:GetUnboundedStringWidth()
        if row.right:GetText() ~= "" then w = w + row.right:GetUnboundedStringWidth() + 24 end
        width = max(width, w)
    end
    local y = -10
    for n = 1, self.used or 0 do
        local row = self.rows[n]
        row.left:ClearAllPoints()
        row.left:SetPoint("TOPLEFT", self, "TOPLEFT", 10, y)
        row.right:ClearAllPoints()
        row.right:SetPoint("TOPRIGHT", self, "TOPRIGHT", -10, y)
        y = y - (n == 1 and 19 or 15)
    end
    self:SetSize(width + 20, -y + 8)
    if #self.points == 0 then self:SetPoint("TOPRIGHT", self.owner, "TOPLEFT", -6, 0) end
    Region.Show(self)
end

-- Drawing list for the host --------------------------------------------------------------------------------------------------------------------------

local LAYER = { BACKGROUND = 1, BORDER = 2, ARTWORK = 3, OVERLAY = 4, HIGHLIGHT = 5 }
local STRATA = { LOW = 1, MEDIUM = 2, HIGH = 3, DIALOG = 4, FULLSCREEN = 5, FULLSCREEN_DIALOG = 6 }

function Sim.Draw()
    Sim.Settle()
    local out = {}
    local function visit(f, alpha, clip, strata)
        if not f.shown then return end
        alpha = alpha * f.alpha
        strata = f.strata and STRATA[f.strata] or strata
        if f.scrollParent then
            local l, b, r, t = rect(f.scrollParent)
            clip = l and { max(clip[1], l), max(clip[2], b), min(clip[3], r), min(clip[4], t) } or clip
        end
        local s = f:GetEffectiveScale()
        local function add(o, item)
            local l, b, r, t = rect(o)
            if not l or r <= l and o.kind ~= "FontString" then return end
            item.l, item.b, item.r, item.t, item.clip, item.scale = l, b, r, t, clip, s
            item.key =
                { strata, f.level, LAYER[o.layer or "ARTWORK"], o.kind == "FontString" and 1 or 0, o.sub or 0, o.order }
            out[#out + 1] = item
        end
        for _, o in ipairs(f.regions) do
            if o.shown and alpha * o.alpha > 0 and o.layer ~= "HIGHLIGHT" then
                local c = o.color
                if o.isFill then
                    local span = (f.high or 1) - (f.low or 0)
                    local part = span > 0 and max(0, min(1, ((f.value or 0) - (f.low or 0)) / span)) or 0
                    local l, b, r, t = rect(f)
                    if l and part > 0 then
                        out[#out + 1] = {
                            kind = "tex",
                            file = o.file,
                            l = l,
                            b = b,
                            r = l + (r - l) * part,
                            t = t,
                            clip = clip,
                            scale = s,
                            r1 = c[1],
                            g1 = c[2],
                            b1 = c[3],
                            a = c[4] * alpha,
                            key = { strata, f.level, LAYER.BORDER, 0, 0, o.order },
                        }
                    end
                elseif o.kind == "Line" then
                    local function at(p)
                        local l, b, r, t = rect(p[2])
                        if not l then return nil end
                        local fx, fy = unpack(FRACTION[p[1]])
                        return l + (r - l) * fx + p[3] * s, b + (t - b) * fy + p[4] * s
                    end
                    if o.from and o.to then
                        local x1, y1 = at(o.from)
                        local x2, y2 = at(o.to)
                        if x1 and x2 then
                            out[#out + 1] = {
                                kind = "line",
                                l = x1,
                                b = y1,
                                r = x2,
                                t = y2,
                                width = o.thickness * s,
                                clip = clip,
                                scale = s,
                                r1 = c[1],
                                g1 = c[2],
                                b1 = c[3],
                                a = c[4] * alpha,
                                key = { strata, f.level, LAYER[o.layer], 0, o.sub or 0, o.order },
                            }
                        end
                    end
                else
                    if o.kind == "Texture" then
                        if o.file or o.solid or o.atlas then
                            add(o, {
                                kind = "tex",
                                file = o.file,
                                atlas = o.atlas,
                                coords = o.coords,
                                r1 = c[1],
                                g1 = c[2],
                                b1 = c[3],
                                a = c[4] * alpha * o.alpha,
                                slice = o.slice,
                                gradient = o.gradient,
                            })
                        end
                    elseif o.text ~= "" then
                        add(o, {
                            kind = "text",
                            text = o.text,
                            font = o.font.file,
                            size = o.font.size,
                            shadow = o.font.shadow,
                            r1 = c[1],
                            g1 = c[2],
                            b1 = c[3],
                            a = c[4] * alpha * o.alpha,
                            justify = o.justify,
                            wrap = o.wrap,
                            spacing = o.spacing,
                        })
                    end
                end
            end
        end
        if f.backdrop then
            local l, b, r, t = rect(f)
            if l then
                local d = f.backdrop
                out[#out + 1] = {
                    kind = "panel",
                    l = l,
                    b = b,
                    r = r,
                    t = t,
                    clip = clip,
                    scale = s,
                    a = alpha,
                    bg = d.bg,
                    edge = d.edge,
                    key = { strata, f.level, 0, 0, 0, f.order },
                }
            end
        end
        if f.kind == "EditBox" and f:GetText() ~= "" then
            add(f, {
                kind = "text",
                text = f:GetText(),
                font = f.font.file,
                size = f.font.size,
                shadow = f.font.shadow,
                r1 = f.color[1],
                g1 = f.color[2],
                b1 = f.color[3],
                a = alpha,
                justify = "LEFT",
                wrap = f.multi or false,
                spacing = f.spacing or 0,
                top = f.multi,
            })
        end
        for _, c in ipairs(f.children) do
            visit(c, alpha, clip, strata)
        end
    end
    visit(UIParent, 1, { 0, 0, UIParent.w, UIParent.h }, 2)
    table.sort(out, function(x, y)
        for i = 1, 6 do
            if x.key[i] ~= y.key[i] then return x.key[i] < y.key[i] end
        end
        return false
    end)
    return out
end

return Sim
