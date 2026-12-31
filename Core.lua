-- Grule core: game events, the wake loop and the /gr commands. The rules are in Engine.lua.
--
--   /gr                              open or close the window (Window.lua)
--   /gr status                       what is set and what is on now
--   /gr queue <slot> [items]         set the slot's queue (item links in order); "clear" empties it
--   /gr first <slot> <when> [item]   exception: while <when> holds the item goes first
--   /gr never <slot> <when> [item]   exception: while <when> holds the item is never worn
--                                    (a trailing "all" is accepted and ignored)
--   /gr del <n> | on <n> | off <n>   delete or switch an exception
--   /gr auto on | off                master switch;  /gr auto <slot>  turn a slot back on
--   /gr profile [name]               list or pick;   /gr profile new <name>
--   /gr profile auto [on|off|toggle] whether profile triggers fire
--   /gr apply <name>                 apply this profile now, until a trigger fires
--   /gr link talents|ui <value>      tie the viewed profile to a talent group or a UI profile
--   /gr trigger enter <place> [when] switch to the active profile when you enter the place, if
--                                    <when> holds at that moment;  /gr trigger del <n>
--   /gr trigger spec main|off [when] the same when you switch to that spec
--   /gr swap [slot]                  swap now: one pass, also for slots whose auto-swap is off
--   /gr bug <what went wrong>        save a problem report (Report.lua)
--   /gr now                          the contexts that hold right now
--   /gr why [item]                   what the scorer makes of this moment, or of one item
--   /gr learn [on|off|reset]         what has been watched so far
--   /gr terrain [watch|stop|log|clear]  read-only terrain research (Terrain.lua)
--   /gr version                      the addon version the game loaded
--   /gr perf [on|off]                time spent per event
--   /gr log [on|off|clear]           keep a short record of places, spec changes and profile
--                                    switches in the settings file (for checking triggers)
-- <when>: context ids separated by spaces, all must hold; "!" in front means "is not"; "_" for a
-- space. mounted swimming onfoot  notarget target alive dead skinnable elite level:<n> type:<t>
-- name:<n> recent:<t>  world dungeon raid battleground arena indoors outdoors zone:<z> sub:<s>
-- inst:<i>  solo party raidgroup  bagsfull  day night

local ADDON, ns = ...
ns = ns or {}
local E = ns.E

local function say(text)
	print("|cffe0b34aGrule|r: " .. text)
	if E.note and text:find("^error") then E.note(text) end
end
ns.say = say

-- The version actually loaded, read from the TOC rather than written here as well, so that /gr
-- version says which build is running.
local function tocVersion()
	local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
	if type(get) ~= "function" then return nil end
	local ok, v = pcall(get, ADDON or "Grule", "Version")
	if ok and type(v) == "string" and v ~= "" then return v end
	return nil
end
ns.version = tocVersion()

E.say = say

-- /gr log: what the triggers saw, kept in the settings file (400 lines) so it can be read later.
-- A recording for a problem report (Report.lua) gets the same lines and more.
local function note(text)
	local db = GruleCharDB
	if not db then return end
	local line = date("%H:%M:%S ") .. text
	if db.log then
		db.log[#db.log + 1] = line
		if #db.log > 400 then table.remove(db.log, 1) end
	end
	if ns.recNote then ns.recNote(line) end
end
function ns.setNote()
	local db = GruleCharDB
	E.note = (db.log or ns.recNote) and note or nil
	E.noteAll = ns.recNote ~= nil
end
-- The game's own complaints about this addon. A fault that only happens in a battleground cannot be
-- reproduced on demand, so the point is to have the text the next time rather than to act on it.
-- Kept whether or not the record is switched on, and across reloads, because nothing will have been
-- switched on before an unpredictable fault happens.
local BLOCKED_MAX = 20

local function noteBlocked(event, addonName, what)
	if addonName ~= ADDON then return end
	local db = GruleCharDB
	if not db then return end
	if type(db.blocked) ~= "table" then db.blocked = {} end
	local fn = tostring(what or "?")
	-- Where and what the engine was doing, which is the context a function name alone never gives.
	local where, doing = "?", "?"
	pcall(function()
		local a = E.active
		where = (a.battleground and "battleground") or (a.arena and "arena") or (a.dungeon and "dungeon")
			or (a.raid and "raid") or (a.world and "world") or "?"
		-- The last protected call, not what the engine is doing now: the game reports a block as an
		-- event, which arrives a frame or more after the call, by which time `judge` has finished and
		-- `E.busyWith` is back to "idle". Only counted when it is recent enough to be the one.
		local lp = E.lastProtected
		if lp and lp.what and GetTime() - (lp.at or 0) < 3 then
			doing = lp.what .. (lp.combat and " (already in combat)" or "")
		else
			doing = E.busyWith or "idle"
		end
	end)
	local key = event .. "|" .. fn .. "|" .. where
	for _, b in ipairs(db.blocked) do
		if b.key == key then
			-- One entry with a count, rather than one line for every repeat.
			b.n = (b.n or 1) + 1
			b.last = date("%Y-%m-%d %H:%M:%S")
			return
		end
	end
	if #db.blocked >= BLOCKED_MAX then return end
	db.blocked[#db.blocked + 1] = {
		key = key, event = event, fn = fn, where = where, doing = doing, n = 1,
		combat = (InCombatLockdown and InCombatLockdown()) and true or nil,
		first = date("%Y-%m-%d %H:%M:%S"), last = date("%Y-%m-%d %H:%M:%S"),
	}
	note(("blocked: %s in %s (%s%s) while %s"):format(fn, where, event,
		(InCombatLockdown and InCombatLockdown()) and ", in combat" or "", doing))
end
ns.noteBlocked = noteBlocked

local function setLog(on)
	local db = GruleCharDB
	if on and not db.log then db.log = {} end
	if not on then db.log = nil end
	ns.setNote()
end

local frame = CreateFrame("Frame")
local ticker, tickerEvery
local perf, perfOn = {}, false

----------------------------------------------------------------------------------------------------
-- The wake loop: an OnUpdate that exists only while something is marked or a wake time is set.

local looping = false
local onUpdate

local function arm()
	if looping then return end
	if E.pending() or E.nextWake then
		looping = true
		frame:SetScript("OnUpdate", onUpdate)
	end
end
ns.arm = arm

onUpdate = function()
	local now = GetTime()
	local due = E.nextWake and now >= E.nextWake
	if E.pending() and not InCombatLockdown() or due then
		local ok, err = pcall(E.run, now)
		if not ok then
			say("error: " .. tostring(err))
			E.nextWake = nil
		end
	end
	if not E.nextWake and (not E.pending() or InCombatLockdown()) then
		looping = false
		frame:SetScript("OnUpdate", nil)
	end
end

local function setTicker()
	if ticker and tickerEvery ~= (E.tickEvery or 1) then
		ticker:Cancel()
		ticker = nil
	end
	-- The ticker also carries the backstop read of EllesmereUI's active profile: a rename, a delete
	-- falling back, or an import writes it without going through SwitchProfile, so the hook alone
	-- would miss those. It also pulses the terrain watch while that is on, and only then: the watch
	-- is read-only, runs out of combat, and writes a line only when something moved.
	local watching = GruleCharDB and GruleCharDB.terrain and GruleCharDB.terrain.watch
	if (E.needsTick or E.linksWaiting() or watching) and not ticker then
		tickerEvery = E.tickEvery or 1
		ticker = C_Timer.NewTicker(tickerEvery, function()
			if InCombatLockdown() then return end
			if E.needsTick then E.tick() end
			if E.linkTick then E.linkTick() end
			if ns.terrainTick then pcall(ns.terrainTick) end
			arm()
		end)
	elseif not (E.needsTick or E.linksWaiting() or watching) and ticker then
		ticker:Cancel()
		ticker = nil
	end
end
-- The target's health is only listened to while an exception uses the target.
local healthOn = false
local function setHealth()
	local want = E.usedVar.target and true or false
	if want == healthOn then return end
	healthOn = want
	if want then
		if frame.RegisterUnitEvent then pcall(frame.RegisterUnitEvent, frame, "UNIT_HEALTH", "target")
		else pcall(frame.RegisterEvent, frame, "UNIT_HEALTH") end
	else
		pcall(frame.UnregisterEvent, frame, "UNIT_HEALTH")
	end
end
-- Called wherever a link may have started or stopped waiting: the ticker is what comes back for it.
ns.linkArm = function()
	setTicker()
	arm()
end

E.onCompile = function()
	setTicker(); setHealth(); arm()
	if ns.windowShown then ns.queueRefresh() end
end

----------------------------------------------------------------------------------------------------
-- Events

----------------------------------------------------------------------------------------------------
-- Action-bar buttons. A slot's tile in the window is dragged onto a bar like a spell from the
-- spellbook: that is a general macro, made the first time it is picked up, which shows and uses
-- whatever the slot wears. "Swap now" is one more macro; its icon is the item a press would put on
-- (question mark: nothing to swap), rewritten out of combat.

local MADE_BY = "# made by Grule, open with /gr"
local SWAP_MACRO = "Grule"
-- Macros made under the addon's earlier name are still its own, and are still kept up to date:
-- they are recognised by the old line in their body and the old name.
local MADE_BY_OLD = "# made by Gear Rules"
local SWAP_MACRO_OLD = "Gear Rules"
local shown         -- item id the swap macro shows; false: question mark; nil: not written yet
local hasSwap       -- false: there is no swap macro, so nothing to keep up to date; nil: not looked yet

local function swapBody(id)
	return (id and ("#showtooltip item:" .. id) or "#showtooltip") .. "\n" .. MADE_BY .. "\n/gr swap"
end

-- Never touch a macro the player wrote under the same name.
local function ours(i)
	local _, _, body = GetMacroInfo(i)
	return type(body) == "string" and (body:find(MADE_BY, 1, true) ~= nil or body:find(MADE_BY_OLD, 1, true) ~= nil)
end

-- what: a slot number, or "swap". Returns the macro's index (made if missing), or nil and why not.
local function ensureMacro(what)
	if not GetMacroIndexByName or not CreateMacro or not GetMacroInfo then return nil, "This client has no macros." end
	local name, body
	if what == "swap" then
		name, body = SWAP_MACRO, swapBody()
	elseif E.SLOT_LABEL[what] then
		name = "GR " .. E.SLOT_LABEL[what]
		body = "#showtooltip " .. what .. "\n" .. MADE_BY .. "\n/use " .. what
	else
		return nil, "No such slot."
	end
	local i = GetMacroIndexByName(name)
	if what == "swap" and not (i and i > 0) then
		-- one made before the rename serves: no second macro beside it
		local old = GetMacroIndexByName(SWAP_MACRO_OLD)
		if old and old > 0 and ours(old) then i = old end
	end
	if i and i > 0 then
		if not ours(i) then return nil, ('You already have a macro named "%s". Rename it in /macro first.'):format(name) end
		if what == "swap" then hasSwap = true end
		return i
	end
	if InCombatLockdown() then return nil, "Macros cannot be made in combat." end
	local ok, made = pcall(CreateMacro, name, "INV_MISC_QUESTIONMARK", body, nil)
	if ok and type(made) == "number" and made > 0 then
		if what == "swap" then shown, hasSwap = nil, true end
		return made
	end
	return nil, "Could not make the macro: the general tab of /macro may be full."
end

-- Puts the macro on the cursor, to be dropped on an action bar. Returns true, or false and why not.
function ns.pickupMacro(what)
	if InCombatLockdown() then return false, "Action bars cannot be changed in combat." end
	if not PickupMacro then return false, "This client has no macros." end
	if GetCursorInfo and GetCursorInfo() then return false, "Put down what you are holding first." end
	local i, why = ensureMacro(what)
	if not i then return false, why end
	if what == "swap" and ns.showNext then ns.showNext() end  -- before it is on the cursor: nothing is told with a full cursor
	PickupMacro(i)
	return true
end

-- The swap macro's index, if there is one and it is ours.
local function swapIndex()
	if not GetMacroIndexByName or not EditMacro or not GetMacroInfo then return nil end
	local i = GetMacroIndexByName(SWAP_MACRO)
	if not (i and i > 0 and ours(i)) then i = GetMacroIndexByName(SWAP_MACRO_OLD) end
	return i and i > 0 and ours(i) and i or nil
end

function ns.showNext()
	if hasSwap == false or InCombatLockdown() or not E.settings() then return end
	local i = swapIndex()
	hasSwap = i ~= nil
	if not i then return end
	local id, _, unknown = E.nextSwap(GetTime())
	if unknown then
		-- casting, something on the cursor, bags not read yet: the icon stays, and is looked at again
		if shown == nil then pcall(EditMacro, i, nil, nil, swapBody()); shown = false end
		return true
	end
	id = id or false
	if id == shown then return end
	if pcall(EditMacro, i, nil, nil, swapBody(id)) then shown = id end
end

-- Several events in a row make one look.
local showQueued = false
local looks = 0  -- looks in a row made without an event asking
local showNextSoon
local function showRun()
	showQueued = false
	local unknown = ns.showNext()
	if not hasSwap or InCombatLockdown() then return end  -- leaving combat is an event
	local db = E.settings()
	looks = looks + 1
	if unknown and looks <= 30 then
		-- no event tells when a cast ends or the cursor empties; given up after half a minute
		-- (dead, a trade left open), the next event starts it again
		showNextSoon(1, true)
	elseif not unknown and db and (not db.auto or next(db.manual)) and looks <= 120 then
		-- slots the engine is not swapping get no wake when a cooldown ends: a slow look instead
		showNextSoon(5, true)
	end
end
showNextSoon = function(after, own)
	if not own then looks = 0 end
	if hasSwap == nil then hasSwap = swapIndex() ~= nil end
	if showQueued or not hasSwap then return end
	showQueued = true
	C_Timer.After(after or 0.3, showRun)
end

-- Returns true, or false and why nothing happened.
function ns.swapNow(slot)
	local ok, why, busy = E.swapNow(slot, GetTime())
	arm()
	showNextSoon()
	return ok, why, busy
end

local H = {}

function H.ADDON_LOADED(name)
	if name == ADDON then
		GruleCharDB = GruleCharDB or {}
		-- first, so a problem in the settings cannot leave the addon deaf
		for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA",
			"PLAYER_TARGET_CHANGED", "GROUP_ROSTER_UPDATE", "BAG_UPDATE_DELAYED", "PLAYER_EQUIPMENT_CHANGED",
			"PLAYER_REGEN_ENABLED", "PLAYER_MOUNT_DISPLAY_CHANGED", "BAG_UPDATE_COOLDOWN",
			"ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_SPECIALIZATION_CHANGED", "PLAYER_TALENT_UPDATE",
			"LOADING_SCREEN_DISABLED", "GET_ITEM_INFO_RECEIVED", "UPDATE_MACROS",
			-- flight paths, and what the player is doing
			"PLAYER_CONTROL_LOST", "PLAYER_CONTROL_GAINED", "PLAYER_UPDATE_RESTING", "UPDATE_SHAPESHIFT_FORM",
			"UPDATE_STEALTH", "PLAYER_FLAGS_CHANGED", "UNIT_FACTION", "TRADE_SKILL_SHOW", "TRADE_SKILL_CLOSE",
			"CRAFT_SHOW", "CRAFT_CLOSE", "DIEL_CYCLE_CHANGED", "PLAYER_SOFT_INTERACT_CHANGED", "UPDATE_MOUSEOVER_UNIT",
			-- The game's own complaints about this addon. Both events exist on this client
			-- (EllesmereUISimpleLootCouncil and OneForAll listen to them) and the handler signature
			-- is (event, addon, function), which is where the two arguments below come from.
			"ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }) do
			pcall(frame.RegisterEvent, frame, e)
		end
		E.init(GruleCharDB)
		-- After E.init, which is what makes the saved table safe to read, and in a pcall because
		-- nothing about learning is allowed to stop the addon loading (it only watches).
		if ns.learn then pcall(ns.learn.init, GruleCharDB) end
		setLog(GruleCharDB.log ~= nil)
	end
end

-- Leaving a battleground, the zone name at PLAYER_ENTERING_WORLD and ZONE_CHANGED_NEW_AREA is still
-- the old one; the right one arrives about a second later, with no zone event to announce it. So the
-- place is read again shortly after every loading screen.
local function placeAgain()
	E.update("place")
	ns.arm()
end

-- The macros changed (made, deleted, renamed, or not loaded until now): look again.
function H.UPDATE_MACROS() hasSwap = nil end

-- (event, addon, function). Only this addon's blocks are recorded; the others are the game telling
-- somebody else about somebody else.
function H.ADDON_ACTION_BLOCKED(addonName, what) noteBlocked("blocked", addonName, what) end
function H.ADDON_ACTION_FORBIDDEN(addonName, what) noteBlocked("forbidden", addonName, what) end

function H.PLAYER_ENTERING_WORLD(login, reload)
	hasSwap = nil
	if E.enteredWorld then E.enteredWorld() end
	if E.note then E.note("PLAYER_ENTERING_WORLD(" .. tostring(login) .. ", " .. tostring(reload) .. ")") end
	C_Timer.After(1.5, placeAgain)
	C_Timer.After(5, placeAgain)
	E.baseline()
	E.readAll()
	-- Said once, at the first login after an upgrade that left these slots off: they are not
	-- swapping, and no profile will dress them until they are turned back on.
	if E.offAtUpgrade then
		local names, cmds = {}, {}
		for i, slot in ipairs(E.offAtUpgrade) do
			names[i] = E.SLOT_LABEL[slot] or tostring(slot)
			cmds[i] = "/gr auto " .. (E.SLOT_KEY[slot] or tostring(slot))
		end
		E.offAtUpgrade = nil
		say(("auto-swap is off for %s, so no profile will dress %s."):format(
			table.concat(names, ", "), #names == 1 and "it" or "them"))
	end
	-- One line at every login while switching is off: a setting that stops the profiles switching
	-- must not be something the player forgets they left off.
	if not E.profileAuto() then
		say(('profile triggers are off; "%s" stays applied. /gr profile auto on to turn them back on.'):format(E.settings().active))
	end
	E.specChanged()
	-- The hook goes on after every addon has loaded, and the first reading of EllesmereUI's profile is
	-- taken here so that it is a starting point and not a change: a login cascades nothing.
	if ns.hookUI then ns.hookUI() end
	if E.uiSeen then E.uiSeen() end
	E.markAll()
end

local function place() E.update("place") end
H.ZONE_CHANGED, H.ZONE_CHANGED_INDOORS, H.ZONE_CHANGED_NEW_AREA = place, place, place
function H.PLAYER_TARGET_CHANGED() E.targetChanged() end
function H.GROUP_ROSTER_UPDATE() E.update("group") end
function H.BAG_UPDATE_DELAYED() E.bagsChanged() end
function H.PLAYER_EQUIPMENT_CHANGED(slot)
	E.equipmentChanged(slot)
	if slot == 16 then E.update("self") end   -- a fishing pole went on or came off
end
function H.PLAYER_REGEN_ENABLED()
	E.leftCombat()
	-- anything the client would not let the addon set up during the fight
	if ns.ui and ns.ui.passNow then ns.ui.passNow() end
end

-- EllesmereUI's own switch, whether from its options, a keybind, or a spec rule of its own. A post
-- hook, so its work is done first and nothing here changes what it does. Installed once, after the
-- addons are up, and only if it is actually loaded.
local uiHooked = false
local function hookUI()
	if uiHooked then return end
	local A = E.uiAddon and E.uiAddon()
	if not (A and A.SwitchProfile and hooksecurefunc) then return end
	-- The callback is wrapped as well as the install: it runs inside EllesmereUI's own call, so an
	-- error here would surface as an error in whoever switched -- its options panel, a keybind, its
	-- spec handler -- and be blamed on EllesmereUI.
	-- The name it was asked for is not passed on: uiProfileChanged re-reads which profile EllesmereUI
	-- actually ended up on, because SwitchProfile returns early for one it does not have.
	local ok = pcall(hooksecurefunc, A, "SwitchProfile", function()
		local fine, err = pcall(function()
			if E.uiProfileChanged then E.uiProfileChanged() end
		end)
		if not fine then
			say("error: " .. tostring(err))
		else
			arm()
		end
	end)
	uiHooked = ok and true or false
end
ns.hookUI = hookUI
-- An item the game did not know yet at login is known now: its slots look again (is it on-use?).
function H.GET_ITEM_INFO_RECEIVED(id)
	if id and E.itemPending and E.itemPending(id) then E.markAll() end
end
H.LOADING_SCREEN_DISABLED = place
function H.ACTIVE_TALENT_GROUP_CHANGED(...)
	if E.note then E.note("ACTIVE_TALENT_GROUP_CHANGED(" .. tostring((...)) .. ", " .. tostring((select(2, ...))) .. ")") end
	E.specChanged()
	-- The talent switch is a cast, so the group arriving is the only proof that a switch the addon
	-- asked for happened.
	if E.specSettled then E.specSettled() end
end
function H.PLAYER_SPECIALIZATION_CHANGED(unit)
	if unit ~= nil and unit ~= "player" then return end
	if E.note then E.note("PLAYER_SPECIALIZATION_CHANGED") end
	E.specChanged()
end
function H.PLAYER_TALENT_UPDATE()
	E.specChanged()
	if E.specSettled then E.specSettled() end
end
function H.PLAYER_MOUNT_DISPLAY_CHANGED() E.update("move") end
-- Taking off and landing: control goes and comes back with a flight path.
H.PLAYER_CONTROL_LOST, H.PLAYER_CONTROL_GAINED = H.PLAYER_MOUNT_DISPLAY_CHANGED, H.PLAYER_MOUNT_DISPLAY_CHANGED
local function doing() E.update("self") end
H.PLAYER_UPDATE_RESTING, H.UPDATE_SHAPESHIFT_FORM, H.UPDATE_STEALTH = doing, doing, doing
local function flags(unit) if unit == nil or unit == "player" then E.update("self") end end
H.PLAYER_FLAGS_CHANGED, H.UNIT_FACTION = flags, flags
function H.TRADE_SKILL_SHOW() E.setCrafting(true) end
function H.TRADE_SKILL_CLOSE() E.setCrafting(false) end
H.CRAFT_SHOW, H.CRAFT_CLOSE = H.TRADE_SKILL_SHOW, H.TRADE_SKILL_CLOSE
function H.DIEL_CYCLE_CHANGED() E.update("time") end
-- Read at once only while a rule asks: the once-a-second look would otherwise be the first to see
-- a node, and a second is a long time to stand at one.
local function node() if E.usedVar.gather then E.update("gather") end end
H.PLAYER_SOFT_INTERACT_CHANGED, H.UPDATE_MOUSEOVER_UNIT = node, node
function H.BAG_UPDATE_COOLDOWN() E.cooldownsChanged() end
function H.UNIT_HEALTH() E.targetHealth() end

frame:SetScript("OnEvent", function(_, event, ...)
	local h = H[event]
	if not h then return end
	local t0 = perfOn and debugprofilestop and debugprofilestop()
	local ok, err = pcall(h, ...)
	if t0 then
		local p = perf[event]
		if not p then p = { n = 0, ms = 0, max = 0 }; perf[event] = p end
		local ms = debugprofilestop() - t0
		p.n, p.ms = p.n + 1, p.ms + ms
		if ms > p.max then p.max = ms end
	end
	if not ok then say("error in " .. event .. ": " .. tostring(err)) end
	arm()
	if event ~= "UNIT_HEALTH" then showNextSoon() end
	if ns.windowShown then ns.queueRefresh(event) end
end)
frame:RegisterEvent("ADDON_LOADED")

----------------------------------------------------------------------------------------------------
-- Commands

-- A slot as people type it: trinket2, "Trinket 2", <trinket2>, 14.
local function slotOf(text)
	local word = (text or ""):lower():gsub("[%s<>%[%]_]", "")
	if E.SLOT_ID[word] then return E.SLOT_ID[word] end
	local n = tonumber(word)
	if n and E.SLOT_LABEL[n] then return n end
	if word == "ring" or word == "trinket" then return nil, word end
end

local function itemIds(text)
	local ids = {}
	for id in text:gmatch("item:(%d+)") do ids[#ids + 1] = tonumber(id) end
	return ids
end

local function parseWhen(words)
	local when = {}
	for _, w in ipairs(words) do
		local neg = w:sub(1, 1) == "!"
		local id = (neg and w:sub(2) or w):gsub("_", " "):lower()
		if not E.varOf(id) then return nil, w end
		when[#when + 1] = { id = id, neg = neg or nil }
	end
	if #when == 0 then return nil, "" end
	return when
end

-- Every While line, its conditions joined with "and" and the lines themselves with "or".
local function describeWhen(e)
	local lines = {}
	for _, when in ipairs(E.linesOf(e)) do
		local parts = {}
		for i, w in ipairs(when) do parts[i] = (w.neg and "not " or "") .. w.id end
		lines[#lines + 1] = table.concat(parts, " and ")
	end
	return table.concat(lines, " or ")
end

local function describe(e)
	return ("%d. %s: while %s -> %s %s%s%s"):format(e.id, E.SLOT_LABEL[e.slot], describeWhen(e),
		e.action == "never" and "NEVER" or "FIRST", E.itemName(e.item), "",
		e.on == false and " [off]" or "")
end

local function status()
	local db = E.settings()
	say(("profile \"%s\", automatic swapping %s."):format(db.active, db.auto and "on" or "off"))
	local any
	for _, slot in ipairs(E.ORDER) do
		local s = db.profiles[db.active].slots[slot]
		local excs = E.exceptionsOf(slot)
		if (s and #s.queue > 0) or #excs > 0 then
			any = true
			local names = {}
			for i, id in ipairs(s and s.queue or {}) do names[i] = E.itemName(id) end
			say(("%s%s: queue %s"):format(E.SLOT_LABEL[slot], E.offReason(slot, E.viewed()) and " (auto-swap off)" or "",
				#names > 0 and table.concat(names, " > ") or "empty"))
			for _, e in ipairs(excs) do say("   " .. describe(e)) end
		end
	end
	if not any then say("nothing set. /gr queue <slot> [items], /gr first <slot> <when> [item]. Slots: head neck shoulder back chest wrist hands waist legs feet ring1 ring2 trinket1 trinket2 mainhand offhand ranged.") end
	-- A profile is chosen by its own While clause, so the listing is that clause, and which one is in
	-- use is a fact about the clauses rather than about the last edge that fired.
	for _, name in ipairs(db.order) do
		local p = db.profiles[name]
		local groups = E.linesOf(p)
		local empty = #groups == 0 or (#groups == 1 and #groups[1] == 0)
		-- which slots this profile has turned off, so status can say it per profile
		local offSlots = {}
		local offSet = E.offSet(name)
		if offSet then
			for _, s in ipairs(E.ORDER) do
				if offSet[s] then offSlots[#offSlots + 1] = E.SLOT_LABEL[s] or tostring(s) end
			end
		end
		local spec, ui = E.linkOf(name)
		local links = {}
		if spec then links[#links + 1] = "talents: " .. (E.SPEC_LABEL[spec] or ("group " .. spec)) end
		if ui then links[#links + 1] = 'interface: "' .. ui .. '"' end
		say(('profile "%s"%s: %s%s'):format(name, name == db.active and " (applied)" or "",
			empty and "no trigger, so it is used only when you pick it"
			or ("switches in when " .. describeWhen(p) .. " becomes true"),
			#links > 0 and ("  [linked to " .. table.concat(links, ", ") .. "]") or ""))
		if #offSlots > 0 then
			say(("    auto-swap off in this profile: %s"):format(table.concat(offSlots, ", ")))
		end
	end
end

-- A condition the game hides inside instances, together with an instance place: it can never hold.
local function warnHidden(when, place)
	for _, w in ipairs(when) do
		if E.outdoorsOnly(w.id) then
			if place and (place == "dungeon" or place == "raid" or place:find("^inst:")) then
				say(("Never fires: %s can't be read inside %s. Saved anyway."):format(w.id, place))
			end
			for _, o in ipairs(when) do
				if not o.neg and (o.id == "dungeon" or o.id == "raid" or o.id:find("^inst:")) then
					say(("Never fires: %s can't be read inside %s. Saved anyway."):format(w.id, o.id))
				end
			end
		end
	end
end

local function exception(action, rest)
	local before, links = rest:match("^(.-)%s*(|c.+)$")
	if not before then before, links = rest:match("^(.-)%s*(|H.+)$") end
	local ids = links and itemIds(links) or {}
	local words = {}
	for w in (before or rest):gmatch("%S+") do words[#words + 1] = w end
	local slot = slotOf(words[1])
	if not slot or #ids ~= 1 then
		say("/gr " .. action .. " <slot> <when> [item link], for example /gr first trinket2 mounted [Carrot on a Stick]")
		return
	end
	table.remove(words, 1)
	-- A trailing word "all" used to make the rule shared. It is accepted and ignored now rather than
	-- refused, so an old habit does not turn into an error.
	local saidAll = false
	if words[#words] and words[#words]:lower() == "all" then saidAll = true; table.remove(words) end
	local when, bad = parseWhen(words)
	if not when then say(bad == "" and "say when: for example mounted, or dungeon !elite." or ('"' .. bad .. '" is not a context.')); return end
	local id = E.addException(slot, when, action, ids[1])
	say("added " .. describe(E.settings().exceptions[id]))
	if saidAll then say('"all" no longer shares a rule: copy the profile instead.') end
	warnHidden(when)
end

-- /gr trigger ... adds a line to the viewed profile's While clause. "trigger" is kept as the name
-- of the command; what it writes is a line, and the listing says so.
local function trigger(rest)
	local db = E.settings()
	local name = E.viewed()
	local words = {}
	for w in rest:gmatch("%S+") do words[#words + 1] = w end
	local verb = (words[1] or ""):lower()
	local groups = E.linesOf(db.profiles[name])
	if verb == "del" then
		local n = tonumber(words[2])
		if not n or not groups[n] then
			say(('profile "%s" has no While line with that number; /gr lists them.'):format(name))
			return
		end
		local keep = {}
		for i, line in ipairs(groups) do if i ~= n then keep[#keep + 1] = line end end
		E.setProfileWhile(name, keep)
		say(('line %d of profile "%s" deleted.'):format(n, name))
	elseif (verb == "enter" or verb == "spec") and words[2] then
		local place = words[2]:gsub("_", " "):lower()
		local group = verb == "spec" and ((place == "main" or place == "1") and 1 or (place == "off" or place == "2") and 2 or nil)
		table.remove(words, 1); table.remove(words, 1)
		if words[1] and words[1]:lower() == "if" then table.remove(words, 1) end
		local when = {}
		if #words > 0 then
			local bad
			when, bad = parseWhen(words)
			if not when then say('"' .. bad .. '" is not a context.'); return end
		end
		local head
		if verb == "spec" then
			if not group then say("/gr trigger spec main, or /gr trigger spec off."); return end
			head = "spec:" .. group
			if not E.specGroup() then say("This client cannot read your spec.") end
		else
			if E.varOf(place) ~= "place" or place == "place" then
				say('"' .. place .. '" is not a place. Places: world dungeon raid battleground arena indoors outdoors zone:<z> sub:<s> inst:<i>.')
				return
			end
			head = place
		end
		local line = { { id = head } }
		for _, w in ipairs(when) do line[#line + 1] = w end
		local keep = {}
		for i, g in ipairs(groups) do if #g > 0 then keep[#keep + 1] = g end end
		keep[#keep + 1] = line
		E.setProfileWhile(name, keep)
		say(('profile "%s" is used %s.'):format(name, ns.cat and ns.cat.sentence and ns.cat.sentence({ line }) or ("while " .. head)))  -- sentence() already starts with "while"
		warnHidden(when, verb ~= "spec" and place or nil)
	else
		say("/gr trigger enter <place> [conditions] or /gr trigger spec main|off [conditions] adds a line to the While clause of the profile you are viewing; /gr trigger del <n>. Example: /gr trigger enter battleground")
	end
end

local swapSaid
local function slash(text)
	text = text or ""
	local cmd, rest = text:match("^%s*(%S*)%s*(.-)%s*$")
	cmd = cmd:lower()
	local db = E.settings()
	if not db then return end
	if cmd == "" then
		if ns.toggleWindow then ns.toggleWindow() else status() end
	elseif cmd == "status" then
		status()
	elseif cmd == "queue" then
		local name, tail = rest:match("^(%S+)%s*(.*)$")
		local slot = slotOf(name)
		if not slot then say("/gr queue <slot> [item links in order], or /gr queue <slot> clear"); return end
		local ids = itemIds(tail)
		if #ids == 0 and tail:lower() ~= "clear" then say("link the items in the order you want them, or say clear."); return end
		E.setQueue(slot, ids)
		say(E.SLOT_LABEL[slot] .. " queue: " .. (#ids > 0 and (#ids .. " item(s).") or "empty."))
	elseif cmd == "first" or cmd == "never" then
		exception(cmd, rest)
	elseif cmd == "del" or cmd == "on" or cmd == "off" then
		local id = tonumber(rest)
		local ok
		if cmd == "del" then ok = id and E.removeException(id) else ok = id and E.setExceptionOn(id, cmd == "on") end
		say(ok and ("exception " .. id .. (cmd == "del" and " deleted." or " switched " .. cmd .. ".")) or "no exception with that number; /gr lists them.")
	elseif cmd == "auto" then
		local word = rest:lower()
		if word == "on" or word == "off" then
			db.auto = word == "on"
			if db.auto then E.markAll() end
			say("automatic swapping " .. word .. ".")
		else
			local slot, half = slotOf(word)
			if slot then
				-- on the profile being viewed, which is the profile the window's controls write
				local who = E.viewed()
				local was = E.offReason(slot, who)
				E.setManual(slot, false, who)
				say(was and ('auto-swap is back on for %s in "%s".'):format(E.SLOT_LABEL[slot], who)
					or ('auto-swap was already on for %s in "%s"; nothing changed.'):format(E.SLOT_LABEL[slot], who))
			elseif half then
				say(("which one? /gr auto %s1 or /gr auto %s2"):format(half, half))
			else
				local off = {}
				for _, s in ipairs(E.ORDER) do
					if E.offReason(s, E.viewed()) then off[#off + 1] = "/gr auto " .. E.SLOT_KEY[s] end
				end
				say(('"%s" is not a slot. '):format(rest) .. (#off > 0 and ("Off right now: " .. table.concat(off, ", ") .. ".")
					or "No slot is off right now."))
			end
		end
	elseif cmd == "swap" then
		local slot, half
		if rest ~= "" then
			slot, half = slotOf(rest)
			if not slot then
				say(half and ("which one? /gr swap %s1 or /gr swap %s2"):format(half, half)
					or ('"%s" is not a slot. /gr swap does every slot; /gr swap trinket2 does one.'):format(rest))
				return
			end
		end
		local ok, why, busy = ns.swapNow(slot)
		-- from an action bar it is pressed in combat, dead or mid-cast too: that line is said
		-- once in ten seconds, not at every press; any other reason always
		if not ok and not (busy and swapSaid and GetTime() - swapSaid < 10) then
			say(why)
			swapSaid = busy and GetTime() or nil
		end
	elseif cmd == "terrain" then
		-- Read-only. Endgame loot on this server keys off terrain families the game never names, so
		-- this command is here to find out what can be observed before anything is built on it.
		if not ns.terrainReport then
			say("the terrain probe is not loaded.")
		elseif rest == "watch" then
			ns.terrainWatch(true); arm()
			say("terrain: watching. Walk somewhere with a terrain item on and /gr terrain to read it back.")
		elseif rest == "stop" then
			ns.terrainWatch(false)
			say("terrain: stopped watching.")
		elseif rest == "clear" then
			ns.terrainClear()
			say("terrain: log cleared.")
		elseif rest == "log" then
			local lines = ns.terrainLog()
			say(#lines .. " line(s) logged:")
			for i = math.max(1, #lines - 24), #lines do say("  " .. lines[i]) end
		else
			for _, line in ipairs(ns.terrainReport()) do say(line) end
		end
	elseif cmd == "why" then
		-- Read-only: what the scorer makes of this moment, and why, so that it can be checked.
		if not ns.learn then
			say("learning is not loaded.")
		elseif rest ~= "" then
			-- "/gr why <item>" takes an id or a link, since a link is what a player has to hand.
			local id = tonumber(rest) or tonumber(rest:match("item:(%d+)"))
			if not id then
				say("give an item id or link: /gr why 11122")
			else
				for _, line in ipairs(ns.learn.whyItem(id)) do say(line) end
			end
		else
			for _, line in ipairs(ns.learn.why()) do say(line) end
		end
	elseif cmd == "learn" then
		-- Read-only, and the only way to see any of this. Learning watches and stores; it decides
		-- nothing and changes nothing about what goes on the character.
		if not ns.learn then
			say("learning is not loaded.")
		elseif rest == "reset" then
			ns.learn.reset()
			say("learning: everything watched so far is forgotten.")
		elseif rest == "off" then
			ns.learn.setOff(true)
			say("learning: off. Nothing more is watched. /gr learn on to start again.")
		elseif rest == "on" then
			ns.learn.setOff(false)
			say("learning: on.")
		else
			for _, line in ipairs(ns.learn.status()) do say(line) end
		end
	elseif cmd == "version" then
		say(ns.version and ("version " .. ns.version .. " (from the TOC of the files the game loaded).")
			or "the game would not say which version is loaded: no GetAddOnMetadata on this client.")
	elseif cmd == "profile" then
		local auto = rest:match("^auto%s*(%a*)$")
		local new = rest:match("^new%s+(.+)$")
		if auto then
			-- on / off / toggle, and a bare "auto" reports
			local want
			if auto == "on" then want = true
			elseif auto == "off" then want = false
			elseif auto == "toggle" then want = not E.profileAuto()
			elseif auto ~= "" then
				say("profile auto: say on, off or toggle.")
				return
			end
			if want ~= nil then
				local was = db.active
				E.setProfileAuto(want)
				if want then ns.hintFrom = was end
			end
			if E.profileAuto() then
				say("profiles switch on their triggers: one comes in the moment its conditions become true.")
			else
				say(('profile triggers are OFF; "%s" stays applied. /gr apply <name> to change it, or /gr profile auto on.'):format(db.active))
			end
		elseif new then
			if E.newProfile(new) then
				E.setView(new)          -- as the window does: making one shows it
				say(('profile "%s" made and now shown. It has no While clause, so it is a default: set one with /gr trigger or in the window.'):format(new))
			else
				say("that name is taken or empty.")
			end
		elseif rest == "" then
			say(("profiles: %s. In use: %s. Shown: %s"):format(table.concat(db.order, ", "), db.active, E.viewed()))
		else
			-- This shows a profile; `/gr apply` is what puts one in use.
			say(E.setProfile(rest) and ('now showing profile "' .. rest .. '". /gr apply ' .. rest .. ' to wear it.')
				or "no profile with that name.")
		end
	elseif cmd == "link" then
		-- /gr link talents main|off|none , /gr link ui <name>|none -- on the profile being viewed
		local what, rest2 = rest:match("^(%a+)%s*(.*)$")
		local who = E.viewed()
		if what == "talents" or what == "talent" or what == "spec" then
			local g = (rest2 == "main" and 1) or (rest2 == "off" and 2) or nil
			if not g and rest2 ~= "none" then
				say("/gr link talents main | off | none")
			elseif E.setLink(who, "spec", g) then
				say(g and ('profile "%s" is linked to %s.'):format(who, E.SPEC_LABEL[g] or ("group " .. g))
					or ('profile "%s" is no longer linked to a talent group.'):format(who))
				if g and who == db.active then E.wantSpec(g, who) end
			end
		elseif what == "ui" then
			if rest2 == "none" then
				E.setLink(who, "ui", nil)
				say(('profile "%s" is no longer linked to an interface profile.'):format(who))
			elseif rest2 == "" then
				local have = E.uiProfiles()
				say(have and ("EllesmereUI profiles: " .. table.concat(have, ", "))
					or "EllesmereUI is not loaded, so its profiles cannot be listed.")
			elseif E.setLink(who, "ui", rest2) then
				say(('profile "%s" is linked to the EllesmereUI profile "%s".'):format(who, rest2))
				local have, known = E.uiProfiles(), false
				if have then
					for _, nm in ipairs(have) do if nm == rest2 then known = true end end
					if not known then say(('EllesmereUI has no profile called "%s" -- check the spelling with /gr link ui.'):format(rest2)) end
				end
				-- and acted on at once when it is the applied profile, as the window's picker does
				if who == db.active then E.wantUI(rest2, who) end
			end
		else
			say("/gr link talents main|off|none , /gr link ui <name>|none")
		end
	elseif cmd == "apply" or cmd == "use" then
		-- The player's own switch: the same path a trigger takes, and it stays until one fires.
		-- `use` is an undocumented alias for `apply`, which is what the window calls it.
		if rest == "" then
			say(('applied: "%s". /gr apply <name> to change it.'):format(db.active))
		elseif E.useProfile(rest) then
			say(('profile "%s" applied%s. It stays until a profile trigger fires.'):format(rest,
				InCombatLockdown() and ", and the gear follows at the end of combat" or ""))
		else
			say("no profile with that name.")
		end
	elseif cmd == "trigger" then
		trigger(rest)
	elseif cmd == "now" then
		-- read on asking, so the answer does not depend on a rule already using them
		E.update("near"); E.update("gather"); E.update("self"); E.update("move")
		local ids = {}
		for id in pairs(E.active) do ids[#ids + 1] = id end
		table.sort(ids)
		say("now: " .. table.concat(ids, ", "))
		say("target as the game lets it be read: " .. E.targetProbe())
		if ns.biomeProbe then
			local okB, line = pcall(ns.biomeProbe)
			say(okB and line or "biomes: could not be read here.")
		end
		local g, by = E.specGroup()
		say(g and ("spec: " .. (E.SPEC_LABEL[g] or g) .. " (group " .. g .. ", from " .. by .. ")") or "spec: this client does not say which is active.")
	elseif cmd == "log" then
		if rest == "on" or rest == "off" then setLog(rest == "on")
		elseif rest == "clear" then
			if db.log then db.log = {}; setLog(true) end
			db.blocked = nil
		end
		-- What the game itself complained about, whether or not the record was switched on: nothing
		-- will have been switched on before an unpredictable fault happens.
		if type(db.blocked) == "table" and #db.blocked > 0 then
			say(#db.blocked .. " action(s) the game blocked in this addon:")
			for _, b in ipairs(db.blocked) do
				say(("  %s %s in %s%s x%d (while %s, first %s)"):format(b.event or "?", b.fn or "?",
					b.where or "?", b.combat and ", in combat" or "", b.n or 1, b.doing or "?",
					b.first or "?"))
			end
		end
		say("the record is " .. (db.log and ("on, " .. #db.log .. " line(s); saved at /reload or logout.") or "off."))
		if db.log and rest == "" then
			for i = math.max(1, #db.log - 14), #db.log do say("  " .. db.log[i]) end
		end
	elseif cmd == "perf" then
		if rest == "on" or rest == "off" then perfOn = rest == "on"; if perfOn then perf = {} end end
		say("timing is " .. (perfOn and "on" or "off") .. (debugprofilestop and "" or " (this client has no timer)") .. ".")
		for event, p in pairs(perf) do
			say(("%s: %d call(s), %.3f ms each, worst %.3f ms"):format(event, p.n, p.ms / p.n, p.max))
		end
	elseif cmd == "bug" then
		if rest == "record" then ns.recStart()
		elseif rest == "stop" then ns.recStop()
		elseif rest == "discard" then ns.recDiscard()
		elseif rest == "file" then say("after a /reload, send " .. ns.reportWhere())
		else
			local ok, why = ns.report(rest); say(why)
			if ok then say("/reload, then send " .. ns.reportWhere()) end
		end
	else
		say("/gr (window), /gr status, /gr swap [slot], /gr bug <what went wrong>, /gr queue, /gr first, /gr never, /gr del|on|off <n>, /gr auto, /gr profile, /gr profile auto, /gr apply, /gr link, /gr trigger, /gr now, /gr log, /gr perf, /gr version")
	end
	arm()
	showNextSoon()
	if ns.windowShown then ns.queueRefresh() end
end

SLASH_GRULE1, SLASH_GRULE2, SLASH_GRULE3 = "/gr", "/grule", "/gearrules"
SlashCmdList.GRULE = function(text)
	local ok, err = pcall(slash, text)
	if not ok then say("error: " .. tostring(err)) end
end
