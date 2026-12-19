local ADDON, ns = ...

-- Optional debug log (setting "debugLog", off by default).
--
-- An addon cannot write files, so the log lives in its own SavedVariables global GoldPerHourDebugDB. The client writes
-- every SavedVariables global of an addon into ONE file named after the addon, so the log ends up in
-- WTF/Account/<Account>/SavedVariables/GoldPerHour.lua next to GoldPerHourDB, on /reload and logout only. The desktop
-- app reads only GoldPerHourDB and ignores the log, but the log makes the shared file bigger, so it is kept small
-- (MAX_ENTRIES entries and about 1.1 MB in all) and is cleared at login while the setting is off.
-- While the setting is off nothing is recorded: every ns.Debug call returns on its first line.
--
-- Entry format: "<seq> <time()> +<ms since login> <category> <message>". Entries never carry other players' names, chat
-- text or item names: items appear as ids, links are reduced to [item:<id>]. Every logged value goes through Safe(),
-- so a secret value (Midnight) or a table can never make the logger fail or leak.

local MAX_ENTRIES = 8000 -- ring size of the saved file (the list may exceed it by TRIM_SLACK between trims)
local TRIM_SLACK = 400 -- trimmed in batches so the list is not shifted on every write; exact again on logout and flush
local MAX_MSG = 400 -- characters per entry message
local MAX_ERRORS = 20 -- full error texts kept besides the ring
local MAX_ERROR_LEN = 1000
local MAX_MARKS = 200 -- marks (ns.DebugMark): suspicious findings kept besides the ring, so they outlive its rotation
local MAX_MARK_LEN = MAX_MSG + 80
local MAX_ENTRY_BYTES = 1000000 -- cap of the stored entry text
local MAX_BYTES = MAX_ENTRY_BYTES + MAX_ERRORS * MAX_ERROR_LEN + MAX_MARKS * MAX_MARK_LEN -- about 1.1 MB in all
local ERR_PER_MINUTE = 20 -- error and perf lines per minute; repeats of the same one are counted in place instead
local MAX_CATEGORIES = 40
local SLOW_MS = 5 -- a single event handler slower than this is logged under "perf"

local enabled = false
local store -- GoldPerHourDebugDB, only while it exists
local settings -- db.settings of the main save
local defaults
local snapshot -- shallow copy of the settings, to log changes
local bytes = 0
local loginAt = 0
local categories = 0
-- Repeat and rate limit of the "err" and "perf" lines: the last one written, so a repeat only raises its counter.
local limit = { key = nil, entry = nil, base = nil, count = 0, windowStart = 0, windowCount = 0, suppressed = 0 }

local function Num(v, default)
    if type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge then return v end
    return default or 0
end

local function IsSecret(v)
    local fn = ns.IsSecret
    if fn then return fn(v) and true or false end
    return issecretvalue ~= nil and issecretvalue(v) and true or false
end

-- Turns a text into one safe line: item links reduce to [item:<id>], colour codes and textures go, control characters
-- and the pipe (chat escape) become plain characters.
local function CleanText(s)
    s = s:gsub("|Hitem:(%d+)[^|]*|h%[[^%]]*%]|h", "[item:%1]")
    s = s:gsub("|H[^|]*|h%[[^%]]*%]|h", "[link]")
    s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", "")
    s = s:gsub("|", "/"):gsub("%c", " ")
    if #s > MAX_MSG then s = s:sub(1, MAX_MSG - 3) .. "..." end
    return s
end

-- A value that can be passed to string.format and joined into text without risk.
local function Safe(v)
    if IsSecret(v) then return "<secret>" end
    if v == nil then return "nil" end
    local t = type(v)
    if t == "number" then
        if v ~= v then return "nan" end
        if v == math.huge or v == -math.huge then return v > 0 and "inf" or "-inf" end
        return v
    end
    if t == "string" then return CleanText(v) end
    if t == "boolean" then return tostring(v) end
    if t == "table" then
        -- A list of waiting loot slots ({ qty = n, ... }) is written as its quantities: [1,2,2]. Nothing else of a table.
        if #v == 0 then return "<table>" end
        local parts = {}
        for i, e in ipairs(v) do
            if i > 12 then
                parts[#parts + 1] = "..."
                break
            end
            if type(e) ~= "table" or type(e.qty) ~= "number" or IsSecret(e.qty) then return "<table>" end
            parts[#parts + 1] = string.format("%d", e.qty)
        end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    return "<" .. t .. ">"
end

local function Text(v)
    v = Safe(v)
    if type(v) == "number" then
        if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
        return string.format("%.4g", v)
    end
    return v
end

---------------------------------------------------------------------------
-- Saved table
---------------------------------------------------------------------------

local function StringList(list, maxN, maxLen)
    local out = {}
    if type(list) ~= "table" then return out end
    local n = #list
    for i = math.max(1, n - maxN + 1), n do
        local v = list[i]
        if type(v) == "string" then out[#out + 1] = #v > maxLen and v:sub(1, maxLen) or v end
    end
    return out
end

local function NumberMap(map, keepNonZero)
    local out = {}
    if type(map) ~= "table" then return out end
    local n = 0
    for k, v in pairs(map) do
        if type(k) == "string" and #k <= 16 and n < MAX_CATEGORIES + 1 then
            v = Num(v, nil)
            if v and v >= 0 and (not keepNonZero or v > 0) then
                out[k] = v
                n = n + 1
            end
        end
    end
    return out
end

-- Returns a clean copy of a loaded GoldPerHourDebugDB (anything damaged is dropped), or nil when there is nothing usable.
local function Repair(raw)
    if type(raw) ~= "table" then return nil end
    local s = {
        version = 1,
        seq = math.max(0, math.floor(Num(raw.seq))),
        dropped = math.max(0, math.floor(Num(raw.dropped))),
        logins = math.max(0, math.floor(Num(raw.logins))),
        entries = StringList(raw.entries, MAX_ENTRIES, MAX_MSG + 80),
        errors = StringList(raw.errors, MAX_ERRORS, MAX_ERROR_LEN),
        marks = StringList(raw.marks, MAX_MARKS, MAX_MARK_LEN),
        counters = NumberMap(raw.counters),
        session = { counters = {}, tally = {} },
    }
    if type(raw.session) == "table" then
        s.session.started = Num(raw.session.started, nil)
        s.session.counters = NumberMap(raw.session.counters)
        s.session.tally = NumberMap(raw.session.tally)
    end
    return s
end

local function Recount()
    bytes, categories = 0, 0
    for _, e in ipairs(store.entries) do
        bytes = bytes + #e + 1
    end
    while bytes > MAX_ENTRY_BYTES and #store.entries > 0 do
        bytes = bytes - #table.remove(store.entries, 1) - 1
        store.dropped = store.dropped + 1
    end
    for _ in pairs(store.counters) do
        categories = categories + 1
    end
end

-- Drops the oldest entries: down to MAX_ENTRIES when the list is over MAX_ENTRIES + slack (all of it when exact is
-- set) or the entry text is over its cap.
local function Trim(exact)
    local list = store.entries
    local n = #list
    local limitN = MAX_ENTRIES + (exact and 0 or TRIM_SLACK)
    if n <= limitN and bytes <= MAX_ENTRY_BYTES then return end
    local drop = math.max(n - MAX_ENTRIES, 0)
    local freed = 0
    for i = 1, drop do
        freed = freed + #list[i] + 1
    end
    while bytes - freed > MAX_ENTRY_BYTES * 0.9 and drop < n do
        drop = drop + 1
        freed = freed + #list[drop] + 1
    end
    if drop <= 0 then return end
    local kept = {}
    for i = drop + 1, n do
        kept[#kept + 1] = list[i]
    end
    store.entries = kept
    store.dropped = store.dropped + drop
    bytes = bytes - freed
end

local function Bump(cat)
    local c = store.counters
    if c[cat] == nil then
        if categories >= MAX_CATEGORIES then return "other" end
        categories = categories + 1
        c[cat] = 0
    end
    c[cat] = c[cat] + 1
    local sc = store.session.counters
    sc[cat] = (sc[cat] or 0) + 1
    return cat
end

local function Add(cat, fmt, ...)
    cat = type(cat) == "string" and cat:gsub("[^%w_]", ""):sub(1, 12) or ""
    if cat == "" then cat = "other" end
    cat = Bump(cat)
    local n = select("#", ...)
    local args = { ... }
    for i = 1, n do
        args[i] = Safe(args[i])
    end
    local ok, msg = pcall(string.format, tostring(fmt), unpack(args, 1, n))
    if not ok then
        local parts = {}
        for i = 1, n do
            parts[i] = Text(args[i])
        end
        msg = tostring(fmt) .. " | " .. table.concat(parts, " ")
    end
    msg = CleanText(msg)
    store.seq = store.seq + 1
    local ms = math.max(0, math.floor((GetTime() - loginAt) * 1000))
    local entry = string.format("%d %d +%d %s %s", store.seq, time(), ms, cat, msg)
    local list = store.entries
    list[#list + 1] = entry
    bytes = bytes + #entry + 1
    Trim()
    return entry
end

-- The err/perf gate: "repeat" when this is the line written last (it is counted in place), "skip" when more than
-- ERR_PER_MINUTE distinct lines came this minute (counted, one summary line follows), else "new".
local function FlushSuppressed()
    if limit.suppressed > 0 and store then
        local n = limit.suppressed
        limit.suppressed = 0
        pcall(Add, "err", "%d more error/perf lines in the last minute were not written", n)
    end
end

local function Gate(key)
    local now = GetTime()
    if now - limit.windowStart >= 60 then
        FlushSuppressed()
        limit.windowStart, limit.windowCount = now, 0
    end
    if key == limit.key and limit.entry then return "repeat" end
    if limit.windowCount >= ERR_PER_MINUTE then
        limit.suppressed = limit.suppressed + 1
        return "skip"
    end
    limit.windowCount = limit.windowCount + 1
    return "new"
end

-- Writes an err/perf line through the gate. Returns false when nothing new was written (a repeat or a skipped line).
local function Limited(cat, key, fmt, ...)
    local verdict = Gate(key)
    if verdict == "skip" then return false end
    if verdict == "repeat" then
        local list = store.entries
        for i = #list, math.max(1, #list - 60), -1 do
            if list[i] == limit.entry then
                limit.count = limit.count + 1
                local text = limit.base .. " (x" .. limit.count .. ")"
                bytes = bytes + #text - #list[i]
                list[i] = text
                limit.entry = text
                return false
            end
        end
        -- The line was trimmed away: start over as a new one.
    end
    local ok, entry = pcall(Add, cat, fmt, ...)
    if ok and entry then
        limit.key, limit.entry, limit.base, limit.count = key, entry, entry, 1
    end
    return true
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

-- ns.Debug(category, format, ...) -- the whole cost while the log is off is this call and the check below.
function ns.Debug(cat, fmt, ...)
    if not enabled then return end
    pcall(Add, cat, fmt, ...)
end

function ns.DebugEnabled() return enabled end

-- ns.DebugMark(category, format, ...) -- like ns.Debug, and the line is also kept in a short list of its own (marks) that
-- the ring never rotates away: for findings that must still be there after hours of ordinary entries.
function ns.DebugMark(cat, fmt, ...)
    if not enabled then return end
    local ok, entry = pcall(Add, cat, fmt, ...)
    if not ok or not entry then return end
    local marks = store.marks
    marks[#marks + 1] = #entry > MAX_MARK_LEN and entry:sub(1, MAX_MARK_LEN) or entry
    while #marks > MAX_MARKS do
        table.remove(marks, 1)
    end
end

-- ns.DebugTally(key, amount) -- adds to a running total of this login (written to the footer and to the saved log), e.g.
-- copper really gained against copper booked, so the books can be checked against each other.
function ns.DebugTally(key, amount)
    if not enabled or type(key) ~= "string" then return end
    amount = Num(amount, 0)
    if IsSecret(amount) or amount <= 0 then return end
    local t = store.session.tally
    if t[key] == nil then
        local n = 0
        for _ in pairs(t) do
            n = n + 1
        end
        if n >= MAX_CATEGORIES then return end
        t[key] = 0
    end
    t[key] = t[key] + amount
end

-- The tally as "key=value,..." in key order.
local function TallyText()
    local t = store and store.session and store.session.tally or {}
    local keys = {}
    for k in pairs(t) do
        keys[#keys + 1] = k
    end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do
        parts[#parts + 1] = k .. "=" .. Text(t[k])
    end
    return table.concat(parts, ",")
end

local function NonDefaultSettings()
    local out = {}
    if type(settings) ~= "table" or type(defaults) ~= "table" then return out end
    local keys = {}
    for key in pairs(defaults) do
        keys[#keys + 1] = key
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local v = settings[key]
        if v ~= nil and v ~= defaults[key] then out[#out + 1] = key .. "=" .. Text(v) end
    end
    return out
end

local function CountKeys(t)
    local n = 0
    if type(t) == "table" then
        for _ in pairs(t) do
            n = n + 1
        end
    end
    return n
end

local function BuildInfo()
    if not GetBuildInfo then return "?" end
    local ok, version, build = pcall(GetBuildInfo)
    return ok and (Text(version) .. "." .. Text(build)) or "?"
end

local function Header(reason)
    local main = ns.db
    local version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version") or "?"
    local group = (IsInRaid and IsInRaid() and "raid") or (IsInGroup and IsInGroup() and "party") or "solo"
    local nd = NonDefaultSettings()
    Add(
        "session",
        "%s: addon %s, client %s, locale %s, language %s, group %s, chars known %d, settings changed: %d",
        reason,
        version,
        BuildInfo(),
        GetLocale and GetLocale() or "?",
        settings and (settings.language or (defaults and defaults.language)) or "?",
        group,
        CountKeys(main and main.wealth and main.wealth.chars),
        #nd
    )
    Add(
        "session",
        "log limits: %d entries, %d bytes, %d marks; marks and totals on",
        MAX_ENTRIES,
        MAX_ENTRY_BYTES,
        MAX_MARKS
    )
    -- The changed settings follow as their own entries (a message is cut at MAX_MSG characters).
    local chunk = ""
    for _, item in ipairs(nd) do
        if chunk ~= "" and #chunk + #item + 1 > MAX_MSG - 30 then
            Add("setting", "non-default: %s", chunk)
            chunk = ""
        end
        chunk = chunk == "" and item or (chunk .. "," .. item)
    end
    if chunk ~= "" then Add("setting", "non-default: %s", chunk) end
end

-- The effective value of every setting (a key never saved reads as its default).
local function CopySettings()
    local copy = {}
    if type(defaults) == "table" then
        for k, v in pairs(defaults) do
            copy[k] = v
        end
    end
    if type(settings) == "table" then
        for k, v in pairs(settings) do
            if type(v) ~= "table" then copy[k] = v end
        end
    end
    return copy
end

local function Enable(reason)
    if enabled then return end
    if not store then
        store = Repair(GoldPerHourDebugDB) or Repair({})
        GoldPerHourDebugDB = store
        Recount()
    end
    enabled = true
    store.logins = store.logins + 1
    store.session = { started = time(), counters = {}, tally = {} }
    snapshot = CopySettings()
    Header(reason)
end

local function Disable()
    if not enabled then return end
    Add("session", "debug log off")
    enabled = false
    snapshot = nil
end

-- Called once after the main save and its settings are loaded.
function ns.DebugInit(settingsTable, defaultTable)
    settings, defaults = settingsTable, defaultTable
    loginAt = GetTime()
    enabled = false
    store = nil
    if settings and settings.debugLog == true then
        -- A damaged save is replaced by an empty log.
        store = Repair(GoldPerHourDebugDB)
        GoldPerHourDebugDB = store
        if store then Recount() end
        Enable("login")
    else
        -- The log lives in the shared GoldPerHour.lua file: while it is off the old log goes, so the file shrinks.
        GoldPerHourDebugDB = nil
    end
end

-- Logs the settings that changed since the last call (source: "ui" or "app").
local function Diff(source)
    if not snapshot or type(settings) ~= "table" then return end
    local current = CopySettings()
    local names = {}
    for k in pairs(current) do
        names[#names + 1] = k
    end
    table.sort(names)
    for _, k in ipairs(names) do
        if snapshot[k] ~= current[k] then Add("setting", "%s: %s -> %s (%s)", k, snapshot[k], current[k], source) end
    end
    snapshot = current
end

-- Re-reads the debugLog setting (switch on/off) and logs other setting changes. Called wherever settings change.
function ns.DebugApply(source)
    if type(settings) ~= "table" then return end
    local want = settings.debugLog == true
    if want and not enabled then
        Enable(source or "enabled")
    elseif not want and enabled then
        Diff(source or "ui")
        Disable()
    elseif enabled then
        pcall(Diff, source or "ui")
    end
end

function ns.DebugSetEnabled(on)
    if type(settings) ~= "table" then return end
    settings.debugLog = on and true or false
    ns.DebugApply("slash")
end

function ns.DebugClear()
    if not store then return false end
    store.entries, store.errors, store.marks, store.counters = {}, {}, {}, {}
    store.session = { started = time(), counters = {}, tally = {} }
    store.dropped = 0
    bytes, categories = 0, 0
    limit.key, limit.entry, limit.base, limit.count, limit.suppressed = nil, nil, nil, 0, 0
    if enabled then Add("session", "log cleared") end
    return true
end

local function ErrorBytes()
    local n = 0
    for _, e in ipairs(store.errors) do
        n = n + #e + 1
    end
    for _, e in ipairs(store.marks) do
        n = n + #e + 1
    end
    return n
end

function ns.DebugStatus()
    return {
        enabled = enabled,
        exists = store ~= nil,
        entries = store and #store.entries or 0,
        bytes = bytes + (store and ErrorBytes() or 0),
        dropped = store and store.dropped or 0,
        errors = store and #store.errors or 0,
        marks = store and #store.marks or 0,
        seq = store and store.seq or 0,
        maxEntries = MAX_ENTRIES,
        maxBytes = MAX_BYTES,
    }
end

-- Prints the counters per category and the last errors through printFn (one line each).
function ns.DebugReport(printFn)
    if not store then
        printFn("no entries")
        return
    end
    local names = {}
    for k in pairs(store.counters) do
        names[#names + 1] = k
    end
    table.sort(names)
    local parts = {}
    for _, k in ipairs(names) do
        parts[#parts + 1] = string.format("%s %d (%d)", k, store.counters[k], store.session.counters[k] or 0)
    end
    printFn(
        string.format(
            "%d entries, %d errors, %d marks, %d dropped",
            #store.entries,
            #store.errors,
            #store.marks,
            store.dropped
        )
    )
    local tally = TallyText()
    if tally ~= "" then printFn("totals: " .. tally) end
    printFn(#parts > 0 and table.concat(parts, ", ") or "no counters")
    for i = math.max(1, #store.errors - 2), #store.errors do
        printFn((store.errors[i]:sub(1, 200)))
    end
end

-- Writes the log to disk now: the client saves SavedVariables on a UI reload.
function ns.DebugFlush()
    if enabled then
        FlushSuppressed()
        Add("session", "flush requested (reload)")
        local tally = TallyText()
        if tally ~= "" then Add("session", "totals so far: %s", tally) end
        Trim(true)
    end
    if ReloadUI then pcall(ReloadUI) end
end

-- Logout footer: how big the books are, and the memory of the client.
function ns.DebugFooter(main)
    if not enabled then return end
    main = main or ns.db or {}
    FlushSuppressed()
    pcall(
        Add,
        "session",
        "logout: ledger %d, runs %d, drops %d, daily %d, history %d, memory %d KB, %d entries",
        #(type(main.ledger) == "table" and main.ledger or {}),
        #(type(main.runs) == "table" and main.runs or {}),
        #(type(main.drops) == "table" and main.drops or {}),
        CountKeys(main.daily),
        #(type(main.history) == "table" and main.history or {}),
        collectgarbage("count"),
        store and #store.entries or 0
    )
    local tally = TallyText()
    if tally ~= "" then pcall(Add, "session", "totals: %s", tally) end
    if store then Trim(true) end
end

---------------------------------------------------------------------------
-- Event dispatch with error capture
---------------------------------------------------------------------------

local function Traceback(msg)
    local tb
    if debugstack then
        local ok, text = pcall(debugstack, 3, 6, 0)
        if ok and type(text) == "string" then tb = text end
    end
    if not tb and type(debug) == "table" and debug.traceback then
        local ok, text = pcall(debug.traceback, "", 3)
        if ok and type(text) == "string" then tb = text end
    end
    return { msg = IsSecret(msg) and "<secret>" or tostring(msg), tb = tb or "" }
end

local function LogError(event, info)
    local first = info.msg:gsub("%c", " "):sub(1, 200)
    -- A handler that fails on every call writes one line with a counter, not thousands.
    if not Limited("err", "err|" .. tostring(event) .. "|" .. first, "%s: %s", tostring(event), first) then return end
    local text = string.format("%d %s: %s\n%s", time(), tostring(event), info.msg, info.tb)
    text = text:gsub("|", "/")
    if #text > MAX_ERROR_LEN then text = text:sub(1, MAX_ERROR_LEN) end
    local errors = store.errors
    errors[#errors + 1] = text
    while #errors > MAX_ERRORS do
        table.remove(errors, 1)
    end
end

-- Runs one event handler. Errors are logged and handed to the game's error handler (so BugSack still shows them).
function ns.DebugDispatch(event, fn, ...)
    local n = select("#", ...)
    local args = { ... }
    local t0 = debugprofilestop and debugprofilestop()
    local ok, info = xpcall(function() fn(unpack(args, 1, n)) end, Traceback)
    if t0 then
        local ms = debugprofilestop() - t0
        if ms > SLOW_MS then pcall(Limited, "perf", "perf|" .. tostring(event), "%s took %.1f ms", event, ms) end
    end
    if ok then return end
    if type(info) ~= "table" then info = { msg = tostring(info), tb = "" } end
    pcall(LogError, event, info)
    local handler = geterrorhandler and geterrorhandler()
    if handler then handler(info.msg .. (info.tb ~= "" and ("\n" .. info.tb) or "")) end
end
