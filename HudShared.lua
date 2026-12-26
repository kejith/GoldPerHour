-- Colors, icons and number formats that the HUD, its tooltip, the drop banner and the minimap button share.
local _, ns = ...

local ADDON_ICON = "Interface\\Icons\\INV_Misc_Coin_01"
local WARMUP = 60 -- seconds of session time before the gold per hour is shown; earlier it is mostly noise

local GREY, GREEN, YELLOW, RED = "|cff9d9d9d%s|r", "|cff4ce64c%s|r", "|cffffd100%s|r", "|cfff05454%s|r"
local PURPLE, TEAL = "|cffb87aff%s|r", "|cff42d4ba%s|r"
local METRIC_META = {
    xp = { icon = "Interface\\Icons\\XP_Icon", color = { 0.68, 0.40, 0.96 } },
    honor = { icon = "Interface\\Icons\\INV_BannerPVP_01", color = { 0.88, 0.34, 0.34 } },
    rep = { icon = "Interface\\Icons\\Achievement_Reputation_01", color = { 0.22, 0.78, 0.68 } },
    cash = { icon = "Interface\\Icons\\INV_Misc_Coin_02", color = { 0.30, 0.80, 0.36 } },
}

local function Money(copper)
    copper = math.floor((copper or 0) + 0.5)
    if copper >= 10000 then
        copper = copper - copper % 100 -- copper is noise once gold is involved
    end
    return GetMoneyString(copper, true)
end
ns.Money = Money

local function Clock(seconds)
    seconds = math.floor(seconds)
    return ("%d:%02d:%02d"):format(math.floor(seconds / 3600), math.floor(seconds % 3600 / 60), seconds % 60)
end

local function IconText(texture) return ("|T%s:14|t"):format(tostring(texture)) end

local function RateFor(amount, elapsedSec)
    if not elapsedSec or elapsedSec < WARMUP then return nil end
    return (amount or 0) / elapsedSec * 3600
end

ns.Hud = {
    ADDON_ICON = ADDON_ICON,
    WARMUP = WARMUP,
    GREY = GREY,
    GREEN = GREEN,
    YELLOW = YELLOW,
    RED = RED,
    PURPLE = PURPLE,
    TEAL = TEAL,
    METRIC_META = METRIC_META,
    Clock = Clock,
    IconText = IconText,
    RateFor = RateFor,
}
