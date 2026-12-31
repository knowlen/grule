-- Grule problem reports: a note saved with what the addon sees at that moment, and an optional
-- recording of what it saw while the problem was reproduced.
--
-- Reports go to a file of their own, so there is one obvious thing to send:
--   WTF/Account/<account>/SavedVariables/Grule_BugReports.lua
-- The game names a saved file after the addon folder that declares it, which is the only reason the
-- Grule_BugReports folder exists. One file for every character of the account. Without that folder
-- (not installed, or switched off) reports stay in the settings file (GruleCharDB.reports) and move
-- over the first time it is there. Written at /reload or logout.
-- Never holds the learning data (Learn.lua): only its failure list.
--
--   window: the title-bar button     /gr bug <what went wrong>
--   /gr bug record | stop | discard  the recording (stops by itself after 5 minutes)
--   /gr bug file                     where the file to send is

local ADDON, ns = ...
ns = ns or {}
local E = ns.E

local REPORT_MAX = 30   -- reports kept (all characters of the account together)
local REC_KEEP = 3      -- newest reports that keep their recording
local REC_LINES = 600
local REC_SECONDS = 300

local running = false
local token = 0

local function db() return E.settings() end

local FILE = "Grule_BugReports"
local README = "Grule problem reports. Send this whole file to the addon's author (see its CurseForge page). It is written at /reload or logout."

-- Who and what this is, as plain strings and numbers only: a report is read on another machine.
local function who()
	local w = {}
	-- one reading at a time: a refusal for one (hidden values, a missing API) costs only that one
	local function try(f) pcall(f) end
	try(function() w.char = UnitName("player") end)
	try(function() w.realm = GetRealmName() end)
	try(function() local _, class = UnitClass("player"); w.class = class end)
	try(function() w.level = UnitLevel("player") end)
	try(function() w.locale = GetLocale() end)
	try(function() local v, b = GetBuildInfo(); w.client = tostring(v) .. " (" .. tostring(b) .. ")" end)
	w.version = ns.version
	for k, v in pairs(w) do
		if (type(v) ~= "string" and type(v) ~= "number") or v == "" then w[k] = nil end
	end
	return w
end

-- The shared file's table, or nil when its folder is not loaded.
local function shared()
	local g = _G[FILE]
	return type(g) == "table" and g or nil
end

-- Where reports are kept, without making anything: the list (or nil) and the file's name.
local function peek()
	local g = shared()
	if g then
		local d = db()
		local own = type(d.reports) == "table" and d.reports or nil
		local list = type(g.reports) == "table" and g.reports or nil
		return list, FILE .. ".lua", own
	end
	local d = db()
	return type(d.reports) == "table" and d.reports or nil, "Grule.lua"
end

-- The list to add to. Reports saved before the file existed move into it, stamped with whose they
-- were (they were per character, so that is this character).
local function store()
	local g = shared()
	local d = db()
	if not g then
		if type(d.reports) ~= "table" then d.reports = {} end
		return d.reports
	end
	if type(g.reports) ~= "table" then g.reports = {} end
	g.readme = README
	if type(d.reports) == "table" then
		local w = who()
		for _, r in ipairs(d.reports) do
			if type(r) == "table" then
				for k, v in pairs(w) do if k ~= "version" and r[k] == nil then r[k] = v end end
				g.reports[#g.reports + 1] = r
			end
		end
		d.reports = nil
	end
	return g.reports
end

-- What the game refused and what learning gave up on, per character, refreshed at every report and
-- at logout: the file is worth sending even when nobody wrote a report (an error flood, say).
local LOG_TAIL = 100
local function health()
	local g = shared()
	if not g then return end
	local d = db()
	if type(d) ~= "table" then return end
	local w = who()
	local key = (w.char or "?") .. (w.realm and ("-" .. w.realm) or "")
	if type(g.health) ~= "table" then g.health = {} end
	w.at = date("%Y-%m-%d %H:%M:%S")
	w.profile, w.auto = d.active, d.auto
	w.blocked = type(d.blocked) == "table" and d.blocked or nil
	w.learnFails = type(d.learn) == "table" and type(d.learn.fails) == "table" and d.learn.fails or nil
	if type(d.log) == "table" then
		local tail = {}
		for i = math.max(1, #d.log - LOG_TAIL + 1), #d.log do tail[#tail + 1] = d.log[i] end
		w.log = tail
	end
	g.health[key] = w
	g.readme = README
end

-- The file to send, and the folder it is in.
function ns.reportFile()
	local _, file = peek()
	return file
end
function ns.reportWhere()
	if shared() then return "WTF/Account/<account>/SavedVariables/" .. FILE .. ".lua" end
	return "WTF/Account/<account>/<realm>/<character>/SavedVariables/Grule.lua (the Grule_BugReports folder is not loaded)"
end

local function push(rec, line)
	rec.lines[#rec.lines + 1] = line
end

local function stop(why)
	if not running then return end
	running = false
	ns.recNote = nil
	ns.setNote()
	local rec = db().recording
	if rec and why then push(rec, date("%H:%M:%S ") .. "stopped: " .. why) end
	if ns.windowShown then ns.queueRefresh() end
end

local function now()
	local ids = {}
	-- a creature's name is useful in a report; another player's is not ours to write down
	local ok, isPlayer = pcall(UnitIsPlayer, "target")
	local person = not (ok and isPlayer == false)
	for id in pairs(E.active) do
		if not (person and id:find("^name:")) then ids[#ids + 1] = id end
	end
	table.sort(ids)
	return table.concat(ids, ", ")
end

-- What is worn and set, one line per slot that has anything set.
local function slotLines()
	local d = db()
	local out = {}
	for _, slot in ipairs(E.ORDER) do
		local s = d.profiles[d.active].slots[slot]
		local excs = E.exceptionsOf(slot)
		if (s and #s.queue > 0) or #excs > 0 or E.offReason(slot, E.viewed()) then
			local parts = {}
			for _, e in ipairs(excs) do
				local lines = {}
				for _, when in ipairs(E.linesOf(e)) do
					local w = {}
					for i, c in ipairs(when) do w[i] = (c.neg and "!" or "") .. c.id end
					lines[#lines + 1] = table.concat(w, "+")
				end
				parts[#parts + 1] = ("%d:%s %s %d%s%s"):format(e.id, table.concat(lines, "|"), e.action, e.item,
					e.on == false and " off" or "", E.isHeld(e.id) and " HELD" or "")
			end
			out[#out + 1] = ("%s worn=%s queue=%s%s exc=[%s]"):format(E.SLOT_KEY[slot], tostring(E.wornId(slot)),
				s and table.concat(s.queue, ",") or "", E.offReason(slot, E.viewed()) and " MANUAL" or "", table.concat(parts, "; "))
		end
	end
	return out
end

function ns.recStart()
	local d = db()
	local rec = d.recording
	if rec and #rec.lines >= REC_LINES then
		ns.say("this recording is full: save it with your report, or drop it with /gr bug discard.")
		return
	end
	if not rec then
		rec = { at = date("%Y-%m-%d %H:%M:%S"), lines = {} }
		d.recording = rec
	end
	running = true
	token = token + 1
	local mine = token
	ns.recNote = function(line)
		if #rec.lines >= REC_LINES then stop("the recording is full (" .. REC_LINES .. " lines)"); return end
		push(rec, line)
	end
	ns.setNote()
	push(rec, date("%H:%M:%S ") .. "recording. profile " .. d.active .. ". now: " .. now())
	for _, l in ipairs(slotLines()) do push(rec, "  " .. l) end
	C_Timer.After(REC_SECONDS, function()
		if running and token == mine then
			stop("5 minutes are over")
			ns.say("recording stopped after 5 minutes. Save your report to keep it, or press Record to carry on.")
		end
	end)
	ns.say("recording. Make the problem happen again, then save your report. It stops by itself after 5 minutes.")
	if ns.windowShown then ns.queueRefresh() end
end

function ns.recStop()
	if running then stop("by hand") end
end

function ns.recDiscard()
	stop()
	db().recording = nil
	if ns.windowShown then ns.queueRefresh() end
end

-- nil: no recording. Otherwise its number of lines, whether it is still running, whether it is full.
function ns.recState()
	local rec = db().recording
	if not rec then return nil end
	return #rec.lines, running, #rec.lines >= REC_LINES
end

-- Set when a report is saved in this session, so the window can offer a reload: what is saved only
-- reaches the file at /reload or logout. Session state: a load clears it by existing.
function ns.reportsPending() return ns.reportSaved and true or false end

function ns.reportCount()
	local list, _, own = peek()
	return (list and #list or 0) + ((own and own ~= list) and #own or 0)
end

-- Returns ok, and a line to show either way.
function ns.report(text)
	text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if text == "" then return false, "Type what went wrong first." end
	local d = db()
	local reports = store()
	local wasRunning = running
	stop("report saved")
	local r = { at = date("%Y-%m-%d %H:%M:%S"), note = text:sub(1, 300), profile = d.active, auto = d.auto,
		now = now(), slots = slotLines(), spec = E.specGroup(), target = E.targetProbe() }
	r.id = date("%Y%m%d-%H%M%S")
	for k, v in pairs(who()) do r[k] = v end
	local rec = d.recording
	if rec then
		if not wasRunning and #rec.lines > 0 and not rec.lines[#rec.lines]:find("stopped:", 1, true) then
			push(rec, "(the UI was reloaded while this was recording)")
		end
		r.recording, r.recordingFrom = rec.lines, rec.at
		d.recording = nil
	end
	table.insert(reports, r)
	while #reports > REPORT_MAX do table.remove(reports, 1) end
	local kept = 0
	for i = #reports, 1, -1 do
		local old = reports[i]
		if old.recording then
			kept = kept + 1
			if kept > REC_KEEP then old.recordingDropped, old.recording = #old.recording, nil end
		end
	end
	-- the panel offers a Reload beside the count instead of saying where the file goes
	ns.reportSaved = true
	pcall(health)
	return true, ("Report %d saved%s."):format(#reports,
		r.recording and (" with " .. #r.recording .. " recorded lines") or "")
end

-- At logout or reload, so the file carries the latest even with no report written this session.
local out = CreateFrame("Frame")
out:RegisterEvent("PLAYER_LOGOUT")
out:SetScript("OnEvent", function() pcall(health) end)
