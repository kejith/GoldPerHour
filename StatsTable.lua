-- Helpers of the dashboard's table: sort keys and search text of its rows, and the window with the CSV export.
-- The table itself is drawn by StatsFrame.lua.
local _, ns = ...

local Table = {}
ns.StatsTable = Table

local UI = ns.StatsUI
local THEME, frameBox, flatButton = UI.THEME, UI.frameBox, UI.flatButton
local StripCodes = ns.Csv.StripCodes

-- "12g 34s 56c", "12.3g", "-5s" or a bare coin letter chain, as produced by ns.Money / ShortMoney after StripCodes.
-- Anything else (item names such as "12 grunts") is not money, so its digits are not read as coins.
local COIN_MULT = { g = 10000, s = 100, c = 1 }

local function ParseMoneyText(clean)
    if clean == "" then return nil end
    local rest = clean:gsub("%-?%d+%.?%d*%s*[gsc]", "")
    if not rest:match("^[%s]*$") then return nil end
    local total = 0
    for num, unit in clean:gmatch("%-?(%d+%.?%d*)%s*([gsc])") do
        total = total + (tonumber(num) or 0) * COIN_MULT[unit]
    end
    return clean:sub(1, 1) == "-" and -total or total
end

local function SortKeyOfCell(text)
    local clean = StripCodes(text):gsub(",", ""):match("^%s*(.-)%s*$")
    clean = clean:gsub("^%+", "")
    -- German money strings group thousands with ".": "1.234g". ShortMoney's "12.3g" and "2.50M" keep their dot.
    local n
    repeat
        clean, n = clean:gsub("(%d)%.(%d%d%d)%f[^%d]", "%1%2")
    until n == 0
    -- Day and date cells: "2026-12-14", "2026-12-14 09:30" and "12-14 09:30" order chronologically.
    local y, mo, d = clean:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)")
    if y then
        local hh, mm = clean:match("(%d%d):(%d%d)")
        return 1,
            ((tonumber(y) * 100 + tonumber(mo)) * 100 + tonumber(d)) * 10000
                + (tonumber(hh) or 0) * 100
                + (tonumber(mm) or 0)
    end
    local hh, mm
    mo, d, hh, mm = clean:match("^(%d%d)%-(%d%d)%s+(%d%d):(%d%d)$")
    if mo then return 1, (tonumber(mo) * 100 + tonumber(d)) * 10000 + tonumber(hh) * 100 + tonumber(mm) end
    -- Durations ("2h 05m", "12m") rank in seconds x100 so they also order correctly against "45s", which
    -- shares the silver parse below (45 x 100).
    local dh, dm = clean:match("^(%d+)h%s*(%d+)m$")
    if not dh then dm = clean:match("^(%d+)m$") end
    if dh or dm then return 1, ((tonumber(dh) or 0) * 3600 + (tonumber(dm) or 0) * 60) * 100 end
    local money = ParseMoneyText(clean)
    if money then return 1, money end
    -- FormatCompact: "950", "1.2k", "250k", "2.50M"
    local cnum, csuffix = clean:match("^(%-?%d+%.?%d*)([kM])$")
    if cnum then return 1, tonumber(cnum) * (csuffix == "k" and 1000 or 1000000) end
    local numVal = tonumber(clean:match("^(%-?%d+%.?%d*)"))
    if numVal then return 1, numVal end
    return 0, clean:lower()
end

-- Sort key and lower-case search text of a row, computed once per row (the rows are rebuilt on every refresh).
-- A renderer can supply exact numeric keys in `row.sort[col]`; otherwise the key is parsed from the cell text.
local function RowSortKey(row, col)
    local keys = row._keys
    if not keys then
        keys = {}
        row._keys = keys
    end
    local k = keys[col]
    if k == nil then
        local explicit = row.sort and row.sort[col]
        if type(explicit) == "number" then
            k = { 1, explicit }
        else
            local t, v = SortKeyOfCell(row.cells and row.cells[col] or "")
            k = { t, v }
        end
        keys[col] = k
    end
    return k[1], k[2]
end

-- Lua 5.1 lower() only folds ASCII. Fold the Latin-1 letters (A-umlaut, O-umlaut, accents, ...) of UTF-8 text too, so a
-- filter typed in upper case still matches German and French names.
local function FoldCase(s)
    s = s:lower()
    return (
        s:gsub("\195([\128-\158])", function(c)
            if c == "\151" then return nil end -- the multiplication sign has no lower-case form
            return "\195" .. string.char(c:byte() + 32)
        end)
    )
end

local function RowSearchText(row)
    local text = row._text
    if not text then
        local parts = {}
        for _, cell in ipairs(row.cells or {}) do
            parts[#parts + 1] = StripCodes(cell)
        end
        text = FoldCase(table.concat(parts, "\t"))
        row._text = text
    end
    return text
end

local exportModal
function Table.ShowExportModal(titleText, csvText)
    if not exportModal then
        local m = CreateFrame("Frame", "GoldPerHourExportFrame", UIParent)
        m:SetSize(520, 320)
        m:SetPoint("CENTER")
        m:SetFrameStrata("DIALOG")
        m:SetMovable(true)
        m:SetClampedToScreen(true)
        m:EnableMouse(true)
        m:RegisterForDrag("LeftButton")
        m:SetScript("OnDragStart", function(self) self:StartMoving() end)
        m:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
        frameBox(m, nil, THEME.outerShadow, -1)
        frameBox(m, THEME.bg, THEME.border, 0)

        local hdr = m:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        hdr:SetPoint("TOPLEFT", 12, -10)
        hdr:SetTextColor(THEME.gold[1], THEME.gold[2], THEME.gold[3])
        m.hdr = hdr

        local close = flatButton(m, "ghost")
        close:SetSize(22, 22)
        close:SetPoint("TOPRIGHT", -8, -6)
        close.label:SetText("×")
        close:SetScript("OnClick", function() m:Hide() end)

        local boxFrame = CreateFrame("Frame", nil, m)
        boxFrame:SetPoint("TOPLEFT", 12, -34)
        boxFrame:SetPoint("BOTTOMRIGHT", -12, 32)
        frameBox(boxFrame, THEME.panel, THEME.borderSubtle, 0)

        -- The text can be far longer than the box, so the edit box lives in a scroll frame.
        local scroll = CreateFrame("ScrollFrame", nil, boxFrame)
        scroll:SetPoint("TOPLEFT", 6, -6)
        scroll:SetPoint("BOTTOMRIGHT", -6, 6)
        scroll:EnableMouseWheel(true)
        local eb = CreateFrame("EditBox", nil, scroll)
        eb:SetWidth(470)
        if scroll.SetScrollChild then scroll:SetScrollChild(eb) end
        scroll:SetScript("OnMouseWheel", function(self, delta)
            local range = self.GetVerticalScrollRange and self:GetVerticalScrollRange()
            local cur = self.GetVerticalScroll and self:GetVerticalScroll()
            if type(range) == "number" and type(cur) == "number" and self.SetVerticalScroll then
                self:SetVerticalScroll(math.max(0, math.min(range, cur - delta * 40)))
            end
        end)
        m.scroll = scroll
        if eb.SetMultiLine then eb:SetMultiLine(true) end
        if eb.SetAutoFocus then eb:SetAutoFocus(true) end
        if eb.SetFontObject then eb:SetFontObject("GameFontHighlightSmall") end
        eb:SetScript("OnEscapePressed", function() m:Hide() end)
        -- No letter limit (a long CSV must not be cut), and the view follows the caret so keyboard navigation scrolls.
        if eb.SetMaxLetters then eb:SetMaxLetters(0) end
        if eb.SetHeight then eb:SetHeight(300) end
        eb:SetScript("OnCursorChanged", function(_, _, y, _, h)
            local sf = m.scroll
            if not (sf and sf.GetVerticalScroll and sf.SetVerticalScroll and sf.GetHeight) then return end
            local cur, viewH = sf:GetVerticalScroll(), sf:GetHeight()
            if type(y) ~= "number" or type(h) ~= "number" or type(cur) ~= "number" or type(viewH) ~= "number" then
                return
            end
            local top = -y
            if top < cur then
                sf:SetVerticalScroll(top)
            elseif top + h > cur + viewH then
                sf:SetVerticalScroll(top + h - viewH)
            end
        end)
        m.eb = eb
        -- Read-only in effect: typing or pasting restores the exported text and selects it again.
        eb:SetScript("OnTextChanged", function(self, userInput)
            if userInput and m.csv and self.GetText and self:GetText() ~= m.csv then
                self:SetText(m.csv)
                if self.HighlightText then self:HighlightText() end
            end
        end)

        local hint = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        hint:SetPoint("BOTTOMLEFT", 12, 10)
        m.hint = hint

        if UISpecialFrames then table.insert(UISpecialFrames, "GoldPerHourExportFrame") end
        m:Hide()
        exportModal = m
        ns.Stats.exportModal = m
    end
    exportModal.hdr:SetText(titleText or ns.L.exportTitle)
    exportModal.hint:SetText(ns.L.exportHint)
    exportModal.csv = csvText or ""
    exportModal.eb:SetText(exportModal.csv)
    exportModal:Show()
    if exportModal.scroll.SetVerticalScroll then exportModal.scroll:SetVerticalScroll(0) end
    if exportModal.eb.HighlightText then exportModal.eb:HighlightText() end
    if exportModal.eb.SetFocus then exportModal.eb:SetFocus() end
    return csvText
end

Table.SortKeyOfCell = SortKeyOfCell
Table.RowSortKey = RowSortKey
Table.FoldCase = FoldCase
Table.RowSearchText = RowSearchText
