-- Written by the desktop app (github.com/kejith/wow-tools-forever). The client re-reads this file on /reload; a request runs once.
-- Fields: id (number, must be higher than the last handled id), settings (optional table of setting keys, applied live),
--   action (optional): start | stop | reset | resetglobal | editsession | deletesession
--   editsession / deletesession: sessionId (0 or "current" = running session) and sessionStarted (start epoch of the archived session);
--   editsession also takes name and/or category.
-- Example: GoldPerHour_AppRequest = { id = 1, action = "reset", settings = { scale = 1.2, autoStart = true } }
GoldPerHour_AppRequest = nil
