-- "Separate session per character": the running session is account-wide (db.session, db.elapsed, db.gold, db.coin,
-- db.items, the set every reader uses). With the setting on, that set belongs to db.sessionChar and the sessions of
-- the other characters wait in db.charSessions until their character logs in again. The owner's key is never in
-- db.charSessions.
local _, ns = ...

local KEYS = { "session", "elapsed", "gold", "coin", "items" }

local function Take(db)
    local set = {}
    for _, key in ipairs(KEYS) do
        set[key] = db[key]
    end
    return set
end

local function Put(db, set)
    for _, key in ipairs(KEYS) do
        db[key] = set[key]
    end
    ns.FillLiveSession()
end

local function Worth(db)
    local s = db.session or {}
    return s.name ~= nil or s.category ~= nil or ns.HasActiveSession()
end

-- The setting was turned off: waiting sessions are finished into the history, so none goes missing or comes back
-- weeks later on top of the shared one.
local function ArchiveWaiting(db)
    local waiting = db.charSessions
    if not waiting then return end
    local live = Take(db)
    local names = {}
    for name in pairs(waiting) do
        names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
        Put(db, waiting[name])
        ns.ArchiveSession()
    end
    db.charSessions = nil
    Put(db, live)
end

-- Once per login, when the character's name is known and before anything acts on the running session.
function ns.SwitchCharSession(db)
    local separate = ns.Setting("sessionPerChar")
    if not separate then ArchiveWaiting(db) end
    local me = ns.CharKey()
    if me:sub(1, 1) == "?" then return end
    local owner = db.sessionChar
    db.sessionChar = me
    if not separate or not owner or owner == me then return end
    db.charSessions = db.charSessions or {}
    db.charSessions[owner] = Worth(db) and Take(db) or nil
    local mine = db.charSessions[me] or { elapsed = 0 }
    db.charSessions[me] = nil
    Put(db, mine)
end
