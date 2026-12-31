-- Grule engine: contexts, compiled exceptions, per-slot resolution, manual-equip detection,
-- weapons and profile triggers.
--
-- Each gear slot has a queue (wear the first item that is ready) and exceptions:
--   "goes first": while its conditions hold, its item is put at the front of the queue;
--   "never worn": while its conditions hold, its item is left out.
-- Resolution for a slot: drop the never-worn items, put the items of every holding goes-first
-- exception (list order) in front of the queue, wear the first of that list that is ready.
-- A used item is kept while its buff is up; a condition counts once it has lasted DWELL seconds.
--
-- Contexts are ids in one flat set, `active`, that always holds every ancestor of where the player
-- is ("dungeon", "inst:maraudon", "sub:zaetar's grave"): testing a condition is one table lookup.
-- Each id belongs to a variable (place, target, recent, move, group, bags, time); a variable is
-- re-read on its own event and only the slots whose exceptions use it are marked for another look.
-- No tables are created in the event path.

local ADDON, ns = ...
ns = ns or {}
local E = {}
ns.E = E

local READY = 30            -- seconds of cooldown left at which an on-use item counts as ready (the equip cooldown)
local RETRY_AFTER = 60      -- seconds before an item that did not go on is tried again
local DWELL = 1             -- seconds a condition must have lasted
local HOLD_AFTER_USE = 1.5  -- seconds after a use during which the buff may not be visible yet
local NIGHT_FROM, NIGHT_TO = 18, 6  -- server hours
local RECENT = 60           -- seconds of target history
local SWIM_DRY = 2          -- seconds out of the water before swimming stops counting (wading, shorelines)
local NEAR_HOLD = 8         -- seconds a creature type stays "nearby" after its last nameplate went
local GATHER_HOLD = 4       -- seconds a node stays "at hand" after the game stops offering it

local SLOTS = {
	{ 1, "head", "Head" }, { 2, "neck", "Neck" }, { 3, "shoulder", "Shoulder" }, { 15, "back", "Back" },
	{ 5, "chest", "Chest" }, { 9, "wrist", "Wrist" }, { 10, "hands", "Hands" }, { 6, "waist", "Waist" },
	{ 7, "legs", "Legs" }, { 8, "feet", "Feet" }, { 11, "ring1", "Ring 1" }, { 12, "ring2", "Ring 2" },
	{ 13, "trinket1", "Trinket 1" }, { 14, "trinket2", "Trinket 2" },
	{ 16, "mainhand", "Main hand" }, { 17, "offhand", "Off hand" }, { 18, "ranged", "Ranged" },
	-- Shirt and tabard are ordinary slots. Nothing in either is ever on use, so the first item of the
	-- queue simply wins and the exceptions pick by context -- a tabard in a city, a shirt for a
	-- particular look.
	{ 4, "shirt", "Shirt" }, { 19, "tabard", "Tabard" },
}
local ORDER, SLOT_ID, SLOT_LABEL, SLOT_KEY = {}, {}, {}, {}
for i, s in ipairs(SLOTS) do ORDER[i] = s[1]; SLOT_ID[s[2]] = s[1]; SLOT_LABEL[s[1]] = s[3]; SLOT_KEY[s[1]] = s[2] end
E.SLOT_KEY = SLOT_KEY
-- Slots that can hold the same item: one worn in the other slot of a pair is never moved across.
local PAIR = { [11] = 12, [12] = 11, [13] = 14, [14] = 13, [16] = 17, [17] = 16 }
local MAIN, OFF = 16, 17
E.ORDER, E.SLOT_ID, E.SLOT_LABEL = ORDER, SLOT_ID, SLOT_LABEL

local C = C_Container
local CI = C_Item or {}
local GetItemSpell = CI.GetItemSpell or GetItemSpell
local GetItemInfo = CI.GetItemInfo or GetItemInfo
local GetItemInfoInstant = CI.GetItemInfoInstant or GetItemInfoInstant
local GetInventoryType = CI.GetItemInventoryTypeByID

local wipe = wipe or function(t) for k in pairs(t) do t[k] = nil end return t end

local function readable(v)
	return not (issecretvalue and issecretvalue(v))
end

----------------------------------------------------------------------------------------------------
-- Contexts

local STATIC = {
	place = "place", world = "place", dungeon = "place", raid = "place", battleground = "place",
	arena = "place", indoors = "place", outdoors = "place",
	notarget = "target", target = "target", alive = "target", dead = "target", skinnable = "target", elite = "target",
	enemy = "target", enemyplayer = "target",
	mounted = "move", swimming = "move", onfoot = "move", taxi = "move",
	solo = "group", party = "group", raidgroup = "group",
	bagsfull = "bags", day = "time", night = "time",
	resting = "self", pvp = "self", stealthed = "self", fishing = "self", crafting = "self",
}
local PREFIX = { zone = "place", sub = "place", inst = "place", biome = "place",
	level = "target", type = "target", name = "target", recent = "recent",
	within = "range", reach = "range", spec = "spec", form = "self", near = "near", gather = "gather" }
-- The game hides these inside instances.
local OUTDOORS_ONLY = { type = true, name = true, recent = true, near = true }
-- Inside an instance UnitIsDead stays readable while every line of the target's tooltip is hidden.
-- "skinnable" is then read from the cursor picture (see skinnable()); whether that can be read
-- inside an instance is not known, so it is not listed here.
local OUTDOORS_ONLY_ID = {}
local INSTANCE_KIND = { none = "world", party = "dungeon", raid = "raid", pvp = "battleground", arena = "arena" }
local ELITE = { elite = true, rareelite = true, worldboss = true }
-- PLAYER_MOUNT_DISPLAY_CHANGED fires the instant IsMounted flips, UNIT_HEALTH fires for the target,
-- BAG_UPDATE_COOLDOWN on every item use. What is left without an event is re-read once a second,
-- and only while an exception of the active profile uses it.
local POLLED = { swimming = "move", onfoot = "move", skinnable = "target", day = "time", night = "time" }
local POLLED_PREFIX = { recent = "recent", within = "range", reach = "range", near = "near", gather = "gather" }

function E.varOf(id)
	-- A condition with no id at all reaches this from a pasted clipboard, which is a public entry
	-- point (ns.editor.pasteContext) and is not filtered the way the settings are at load.
	if type(id) ~= "string" then return nil end
	if STATIC[id] then return STATIC[id] end
	local p, rest = id:match("^(%a+):(.+)$")
	if p and PREFIX[p] and rest ~= "" then return PREFIX[p] end
	-- The level bounds. Without this they name no variable, so the rule registers under no variable
	-- and nothing re-judges it when the target changes: it would hold whatever it held when
	-- something else happened to wake the slot.
	local b = id:match("^level[<>](%d+)$")
	if b then return "target" end
	return nil
end

-- Every variable a stored condition can be about, and one id of each shape that produces it. The
-- catalogue has to have a subject for each, or a chip reads "? is 2". Built from the same two
-- tables the reader uses, so a variable added to one cannot be forgotten.
function E.variables()
	local out = {}
	for id, var in pairs(STATIC) do out[var] = out[var] or id end
	for p, var in pairs(PREFIX) do out[var] = out[var] or (p .. ":1") end
	return out
end

function E.outdoorsOnly(id)
	if OUTDOORS_ONLY_ID[id] then return true end
	local p = id:match("^(%a+):")
	return p ~= nil and OUTDOORS_ONLY[p] == true
end

local active = {}  -- [context id] = true
local cur = { place = {}, target = {}, recent = {}, move = {}, group = {}, bags = {}, time = {}, range = {}, spec = {},
	self = {}, near = {}, gather = {} }
local scratch = {}
E.active = active
E.curVar = cur       -- read by Learn.lua: every variable the engine reads, whether rules use it or not
-- A profile is chosen by its own While clause, judged exactly as an exception's is. profState[name]
-- holds the compiled lines and the dwell state, which outlives a compile the way an exception's
-- does; profVar is the set of variables any profile's clause reads. Declared up here because
-- `update` below is the earliest to read it, and a local is only in scope after it.
local profState, profVar, profileDirty = {}, {}, true
local specEdge               -- the talent group just moved to, for the links
local linkedProfile          -- defined with the links below; the pick is its earliest caller
local profileWake            -- when an unsettled clause is due to settle

local targets, targetN = {}, 0  -- ring of { at, kind, guid }, reused

local function recordTarget(now)
	if not UnitExists("target") then return end
	local ok, hostile = pcall(UnitCanAttack, "player", "target")
	if not ok or not readable(hostile) or not hostile then return end
	local ok2, kind = pcall(UnitCreatureType, "target")
	if not ok2 or not readable(kind) or type(kind) ~= "string" or kind == "" then return end
	local guid = UnitGUID and UnitGUID("target")
	if not readable(guid) then guid = nil end
	for i = 1, targetN do
		local t = targets[i]
		if guid and t.guid == guid then t.at = now; t.kind = kind; return end
	end
	local slot
	for i = 1, targetN do
		if now - targets[i].at > RECENT then slot = targets[i]; break end
	end
	if not slot then
		targetN = targetN + 1
		slot = targets[targetN] or {}
		targets[targetN] = slot
	end
	slot.at, slot.kind, slot.guid = now, kind, guid
end

local counts = {}
local READ = {}

-- A text the game gave and lets be read, or nil (a failed call, a hidden value, not a string).
local function text(ok, v)
	if ok and readable(v) and type(v) == "string" and v ~= "" then return v end
	return nil
end
-- A yes from the game that it lets be read. Anything else -- a failed call, a hidden value, a
-- missing function -- is a no.
local function flag(fn, ...)
	if type(fn) ~= "function" then return false end
	local ok, v = pcall(fn, ...)
	if not ok or not readable(v) then return false end
	return v == true or (type(v) == "number" and v ~= 0)
end

local biomeBuf = {}
function READ.place(t)
	local zone = text(pcall(GetRealZoneText))
	-- A loading screen reports nothing for a moment: keep what was known rather than "leave" the place.
	if not zone then return false end
	local ok, name, kind = pcall(GetInstanceInfo)
	name, kind = text(ok, name), text(ok, kind)
	t.place = true
	t[INSTANCE_KIND[kind or "none"] or "world"] = true
	t["zone:" .. zone:lower()] = true
	local sub = text(pcall(GetSubZoneText))
	if sub then t["sub:" .. sub:lower()] = true end
	if kind and kind ~= "none" and name then t["inst:" .. name:lower()] = true end
	local okIn, indoors = pcall(IsIndoors)
	if okIn and readable(indoors) and indoors then t.indoors = true else t.outdoors = true end
	-- The biomes of the area: several can hold at once (a forest in the mountains), and a place the
	-- data does not know has none.
	if ns.biomesHere then
		wipe(biomeBuf)
		local okB, source = pcall(ns.biomesHere, biomeBuf)
		if okB and source then
			for key in pairs(biomeBuf) do t["biome:" .. key] = true end
		end
	end
end

-- The cursor picture the game would show over the target (the same one it draws above a corpse
-- with interact icons on): the skinning knife once a corpse can be skinned. This is how OneForAll
-- tells herbs from ore. It does not need the tooltip, whose text is hidden inside instances.
-- Returns true / false, or nil when the game will not say; second value: what was read, for
-- /gr now.
local cursorProbe, cursorKinds
local CURSOR_FILES = { Skin = "skinning", UnableSkin = "skinning",  -- Unable: skill too low, still the same thing
	GatherHerbs = "herbalism", UnableGatherHerbs = "herbalism", Mine = "mining", UnableMine = "mining" }
-- What the cursor would turn into over `unit`: "skinning", "herbalism", "mining", false for
-- anything else, or nil when the game will not say. Second value: what was read.
local function cursorKind(unit)
	if not SetUnitCursorTexture then return nil, "this client has no SetUnitCursorTexture" end
	if not cursorProbe then
		cursorProbe = UIParent:CreateTexture(nil, "BACKGROUND")
		cursorProbe:Hide()
		cursorKinds = {}
		if GetFileIDFromPath then
			for _, dir in ipairs({ "Interface\\Cursor\\", "Interface\\Cursor\\Crosshair\\" }) do
				for file, kind in pairs(CURSOR_FILES) do
					local ok, id = pcall(GetFileIDFromPath, dir .. file)
					if ok and type(id) == "number" then cursorKinds[id] = kind end
				end
			end
		end
	end
	cursorProbe:SetTexture(nil)
	local ok, has = pcall(SetUnitCursorTexture, cursorProbe, unit, nil, true)
	if not ok then return nil, "call failed" end
	local tex = cursorProbe:GetTexture()
	if not readable(tex) or not readable(has) then return nil, "hidden" end
	if type(tex) == "number" then return cursorKinds[tex] or false, "file " .. tex end
	if type(tex) == "string" then
		local low = tex:lower()
		return (low:find("skin", 1, true) and "skinning") or (low:find("gather", 1, true) and "herbalism")
			or (low:find("mine", 1, true) and "mining") or false, tex
	end
	return false, "none"
end
local function cursorSkinnable()
	local kind, read = cursorKind("target")
	if kind == nil then return nil, read end
	return kind == "skinning", read
end

local function tooltipSkinnable()
	if not (C_TooltipInfo and C_TooltipInfo.GetUnit) then return false end
	local ok, data = pcall(C_TooltipInfo.GetUnit, "target")
	if not ok or type(data) ~= "table" or type(data.lines) ~= "table" then return false end
	local want = UNIT_SKINNABLE_LEATHER or "Skinnable"
	-- a hidden value must not even be indexed: the whole walk is protected
	local okWalk, found = pcall(function()
		for i = 1, #data.lines do
			local line = data.lines[i].leftText
			if line ~= nil and readable(line) and line == want then return true end
		end
		return false
	end)
	return okWalk and found == true
end

-- A corpse can be skinned only once it is looted, and the cursor picture says exactly that: the
-- loot bag before, the skinning knife after. So the cursor decides wherever it can be read; the
-- tooltip line, which is there before looting too, is only the fallback for a client without it.
local function skinnable()
	local byCursor = cursorSkinnable()
	if byCursor ~= nil then return byCursor end
	return tooltipSkinnable()
end

-- What the game lets the addon read about the target right now, in words: /gr now and problem
-- reports. Inside an instance some of it is hidden.
function E.targetProbe()
	if not UnitExists("target") then return "no target" end
	local out = {}
	local ok, dead = pcall(UnitIsDead, "target")
	out[#out + 1] = "dead: " .. ((not ok and "call failed") or (not readable(dead) and "hidden") or tostring(dead))
	if not (C_TooltipInfo and C_TooltipInfo.GetUnit) then
		out[#out + 1] = "tooltip: this client has no C_TooltipInfo.GetUnit"
	else
		local ok2, data = pcall(C_TooltipInfo.GetUnit, "target")
		if not ok2 then out[#out + 1] = "tooltip: call failed"
		elseif type(data) ~= "table" or type(data.lines) ~= "table" then out[#out + 1] = "tooltip: nothing returned"
		else
			local hidden, seen, meta = 0, {}, {}
			-- Another player's tooltip is their name and guild: its text is counted, never copied.
			-- Anything but a readable "false" is treated as a player.
			local okp, isPlayer = pcall(UnitIsPlayer, "target")
			local person = not (okp and readable(isPlayer) and isPlayer == false)
			for i = 1, #data.lines do
				local line = data.lines[i]
				local text = line.leftText
				if text == nil then
				elseif not readable(text) then hidden = hidden + 1
				elseif person then seen[#seen + 1] = "(a player: text not kept)"
				else seen[#seen + 1] = '"' .. tostring(text) .. '"' end
				-- what else each line carries: its kind and colour may tell lines apart where the text is hidden
				local kind, c = line.type, line.leftColor
				local m = "t" .. ((kind == nil and "-") or (not readable(kind) and "?") or tostring(kind))
				if c ~= nil and not readable(c) then
					m = m .. " colour hidden"  -- the whole colour is a hidden value: it must not even be indexed
				elseif type(c) == "table" then
					local okc, r, g, b = pcall(function() return c.r, c.g, c.b end)
					if okc and readable(r) and readable(g) and readable(b) and type(r) == "number" and type(g) == "number" and type(b) == "number" then
						m = m .. (" %.2f/%.2f/%.2f"):format(r, g, b)
					else
						m = m .. " colour hidden"
					end
				end
				meta[#meta + 1] = m
			end
			out[#out + 1] = "lines: " .. table.concat(meta, " | ")
			out[#out + 1] = ("tooltip: %d line(s), %d hidden, readable: %s; looking for \"%s\""):format(#data.lines, hidden,
				#seen > 0 and table.concat(seen, " ") or "none", tostring(UNIT_SKINNABLE_LEATHER or "Skinnable"))
		end
	end
	-- What the level reads as. The bounds treat any negative as "too high to read"; this line says
	-- what the client actually gives.
	do
		local okL, lv = pcall(UnitLevel, "target")
		out[#out + 1] = ("target level: %s (readable %s) -> %s"):format(
			tostring(okL and lv), tostring(okL and readable(lv)),
			(okL and readable(lv) and type(lv) == "number" and lv < 0) and "unknown, over any level"
				or "an exact level")
	end
	local skin, read = cursorSkinnable()
	out[#out + 1] = "cursor picture: " .. tostring(read) .. " -> skinnable " .. tostring(skin)
	return table.concat(out, ". ")
end

-- Which level bounds any rule asks about. `active` is a plain set and rawHolds is the hot
-- path, so a comparison there would cost every rule on every pass; instead only the cuts in use are
-- turned into keys when the target is read. Any number is expressible and nothing is precomputed.
local levelCuts = { gt = {}, lt = {} }
E.levelCuts = levelCuts

-- The target's level as the game last gave it: nil with no target, -1 for a skull, otherwise the
-- number. Kept beside the reading rather than re-read elsewhere, so there is exactly one place that
-- knows how this client answers and one guard protecting it. `active` cannot carry it: its keys are
-- condition ids, and anything else in there would read as a condition that holds.
local targetLevel
function E.targetLevel() return targetLevel end

function READ.target(t)
	targetLevel = nil
	if not UnitExists("target") then t.notarget = true; return end
	t.target = true
	local ok, dead = pcall(UnitIsDead, "target")
	if ok and readable(dead) then
		if dead then
			t.dead = true
			if skinnable() then t.skinnable = true end
		else
			t.alive = true
		end
	end
	local ok2, class = pcall(UnitClassification, "target")
	if ok2 and readable(class) and ELITE[class] then t.elite = true end
	-- The level bounds are strict, so "over 47, under 52" on one line is 48 to 51.
	local ok3, level = pcall(UnitLevel, "target")
	targetLevel = (ok3 and readable(level) and type(level) == "number") and level or nil
	if ok3 and readable(level) and type(level) == "number" then
		if level >= 0 then
			t["level:" .. level] = true
			for n in pairs(levelCuts.gt) do if level > n then t["level>" .. n] = true end end
			for n in pairs(levelCuts.lt) do if level < n then t["level<" .. n] = true end end
		else
			-- Unreadable height (the game reports -1 for a target too high to read, shown as "??"):
			-- above everything, below nothing. The exact form still does not match it: there is no
			-- number to match.
			for n in pairs(levelCuts.gt) do t["level>" .. n] = true end
		end
	end
	local ok4, kind = pcall(UnitCreatureType, "target")
	if ok4 and readable(kind) and type(kind) == "string" and kind ~= "" then t["type:" .. kind:lower()] = true end
	local ok5, name = pcall(UnitName, "target")
	if ok5 and readable(name) and type(name) == "string" and name ~= "" then t["name:" .. name:lower()] = true end
	if t.alive then
		local ok6, can = pcall(UnitCanAttack, "player", "target")
		if ok6 and readable(can) and can then
			t.enemy = true
			local ok7, isPlayer = pcall(UnitIsPlayer, "target")
			if ok7 and readable(isPlayer) and isPlayer then t.enemyplayer = true end
		end
	end
end

-- How far a live enemy target is. The game gives no distance, only "is this in range": of items
-- with a fixed range (the vanilla ones this client has; the same ladder EllesmereUI uses on
-- Forever) and of the player's own spells. Asked only for a target the player can attack: for
-- other units the item question is a protected call in combat and in instances.
--   within:<yards>   one of the ladder's steps, or farther ones (within 20 is also within 30)
--   reach:<spell>    in range of that spell of yours (exact, talents included)
local RANGE_STEPS = { 5, 10, 20, 25, 30, 35, 40 }
local RANGE_ITEMS = { [5] = { 8149 }, [10] = { 17626, 10699 }, [20] = { 10645, 21519 }, [25] = { 13289 },
	[30] = { 17202, 835, 7734 }, [35] = { 18904 }, [40] = { 18640 } }
E.RANGE_STEPS = RANGE_STEPS
local reachExc = {}  -- spell names the exceptions and the profile clauses ask about

local function itemInRange(ids)
	local sawFalse = false
	for i = 1, #ids do
		local ok, res = pcall(CI.IsItemInRange, ids[i], "target")
		if ok and readable(res) then
			if res == true then return true end
			if res == false then sawFalse = true end
		end
	end
	if sawFalse then return false end
	return nil
end

function READ.range(t)
	if not UnitExists("target") then return end
	local ok, dead = pcall(UnitIsDead, "target")
	if not ok or not readable(dead) or dead then return end
	local ok2, can = pcall(UnitCanAttack, "player", "target")
	if not ok2 or not readable(can) or not can then return end
	if CI.IsItemInRange then
		for i = 1, #RANGE_STEPS do
			if itemInRange(RANGE_ITEMS[RANGE_STEPS[i]]) == true then
				for j = i, #RANGE_STEPS do t["within:" .. RANGE_STEPS[j]] = true end
				break
			end
		end
	end
	local inRange = C_Spell and C_Spell.IsSpellInRange
	if inRange then
		for _, set in ipairs(E.reachSets) do
			for name in pairs(set) do
				local ok3, res = pcall(inRange, name, "target")
				if ok3 and readable(res) and (res == true or res == 1) then t["reach:" .. name] = true end
			end
		end
	end
end
E.reachSets = { reachExc }

function READ.recent(t)
	local now = GetTime()
	wipe(counts)
	local n, best, bestN = 0, nil, 0
	for i = 1, targetN do
		local x = targets[i]
		if now - x.at <= RECENT then
			n = n + 1
			local c = (counts[x.kind] or 0) + 1
			counts[x.kind] = c
			if c > bestN then best, bestN = x.kind, c end
		end
	end
	if best and bestN * 2 > n then t["recent:" .. best:lower()] = true end
end

-- A flight path is not riding: the game answers "mounted" on one, and gear for the saddle has no
-- business going on over the Barrens at altitude. Swimming lingers for SWIM_DRY seconds after the
-- last wet reading, so wading along a shore is one swim and not a dozen.
local lastWet
function READ.move(t)
	if flag(UnitOnTaxi, "player") then t.taxi = true; lastWet = nil; return end
	if flag(IsMounted) then t.mounted = true; lastWet = nil; return end
	local now = GetTime()
	if flag(IsSwimming) then
		lastWet = now
		t.swimming = true
	elseif lastWet and now - lastWet < SWIM_DRY then
		t.swimming = true
	else
		lastWet = nil
		t.onfoot = true
	end
end

-- What the player is doing or is, apart from how they move. Forms are named for what they are, so
-- one condition covers both bear forms.
local FORMS = { [1] = "cat", [3] = "travel", [4] = "aquatic", [5] = "bear", [8] = "bear", [16] = "ghostwolf",
	[27] = "travel", [31] = "moonkin" }
E.FORM_KEYS = { "bear", "cat", "travel", "aquatic", "moonkin", "ghostwolf" }
local crafting = false
-- A profession window opened or closed (Core hears the events).
function E.setCrafting(open)
	crafting = open and true or false
	return E.update("self")
end
function READ.self(t)
	if flag(IsResting) then t.resting = true end
	if flag(UnitIsPVP, "player") then t.pvp = true end
	if flag(IsStealthed) then t.stealthed = true end
	if crafting then t.crafting = true end
	if GetShapeshiftFormID then
		local ok, form = pcall(GetShapeshiftFormID)
		if ok and readable(form) and type(form) == "number" and FORMS[form] then t["form:" .. FORMS[form]] = true end
	end
	-- A fishing pole in the main hand, by the item's class rather than its name.
	if GetInventoryItemID and GetItemInfoInstant then
		local ok, id = pcall(GetInventoryItemID, "player", 16)
		if ok and readable(id) and type(id) == "number" then
			local ok2, _, _, _, _, _, class, sub = pcall(GetItemInfoInstant, id)
			if ok2 and class == 2 and sub == 20 then t.fishing = true end
		end
	end
end

-- Creature types of the living enemies whose nameplates are showing. A type stays for NEAR_HOLD
-- seconds after it was last seen, so riding past one pack does not swap twice.
local nearSeen, PLATES = {}, {}
for i = 1, 40 do PLATES[i] = "nameplate" .. i end
function READ.near(t)
	local now = GetTime()
	for i = 1, 40 do
		local unit = PLATES[i]
		if flag(UnitExists, unit) and flag(UnitCanAttack, "player", unit) and not flag(UnitIsDead, unit) then
			local ok, kind = pcall(UnitCreatureType, unit)
			if ok and readable(kind) and type(kind) == "string" and kind ~= "" then nearSeen[kind:lower()] = now end
		end
	end
	for kind, at in pairs(nearSeen) do
		if now - at > NEAR_HOLD then nearSeen[kind] = nil else t["near:" .. kind] = true end
	end
end

-- What the game is offering to gather: the thing its interact key would use, or failing that the
-- thing under the mouse, told apart by the cursor it would show. Held for GATHER_HOLD seconds, which
-- covers the cast that follows.
local gatherSeen = {}
function READ.gather(t)
	local now = GetTime()
	local kind
	if flag(UnitExists, "softinteract") then kind = cursorKind("softinteract") end
	if not kind and flag(UnitExists, "mouseover") then kind = cursorKind("mouseover") end
	if kind then gatherSeen[kind] = now end
	for k, at in pairs(gatherSeen) do
		if now - at > GATHER_HOLD then gatherSeen[k] = nil else t["gather:" .. k] = true end
	end
end

function READ.group(t)
	if IsInRaid and IsInRaid() then t.raidgroup = true
	elseif IsInGroup and IsInGroup() then t.party = true
	else t.solo = true end
end

function READ.bags(t)
	if not (C and C.GetContainerNumFreeSlots) then return end
	local free, size = 0, 0
	for b = 0, NUM_BAG_SLOTS or 4 do
		-- ordinary bags only: a quiver or a herb bag with room does not make the bags not full, and
		-- freeSlots below already reads it that way
		local n, family = C.GetContainerNumFreeSlots(b)
		if (family or 0) == 0 then
			free = free + (n or 0)
			size = size + (C.GetContainerNumSlots(b) or 0)
		end
	end
	if size == 0 then return false end  -- loading screen: unknown, not full
	if free == 0 then t.bagsfull = true end
end

-- The active spec group, as an ordinary context: "spec:1" is the main group, "spec:2" the off
-- group. Before the game will say, nothing is set and the reading is refused, so the last known
-- answer stands -- the same as place and time. That third state is why the two are separate ids
-- rather than one with is / is not: there is a moment, and a client, where neither holds.
function READ.spec(t)
	local g = E.specGroup()
	if type(g) ~= "number" then return false end
	t["spec:" .. g] = true
end

function READ.time(t)
	-- The game's own day and night where the client has it; the server clock otherwise.
	local isDay = C_DateAndTime and C_DateAndTime.IsDayTime
	if isDay then
		local ok, day = pcall(isDay)
		if ok and readable(day) and type(day) == "boolean" then
			if day then t.day = true else t.night = true end
			return
		end
	end
	local hour = GetGameTime and GetGameTime()
	if type(hour) ~= "number" then return false end
	if hour >= NIGHT_FROM or hour < NIGHT_TO then t.night = true else t.day = true end
end

local byVar = {}   -- [variable] = { [slot] = true }: slots whose exceptions use it
local dirty = {}   -- [slot] = true: needs another look
local used = {}    -- [variable] = true: some exception of the active profile uses it

-- [variable] = true once READ has answered for it at least once this session. A variable that has
-- not been read yet is not "nothing holds": at login the zone is stale for about a second and the
-- talent group is nil for about two, and treating that as a failed condition would dress the
-- character in a default before the right profile applies a second later.
local known = {}
-- Read by Learn.lua: which variables the game has answered for at least once. A snapshot must be
-- able to say "the client would not tell me" rather than record an unread variable as all-false.
E.knownVar = known

-- The last few condition edges, for "what changed just before the player swapped by hand". Kept
-- here rather than in Learn.lua because `update` is the only place that knows a variable's before
-- and after, and it already walks both sets against each other to decide whether anything changed:
-- the ids that flipped are in hand for nothing. A fixed ring, written round and round, so there is
-- no allocation after the first pass and nothing to grow. Nothing reads it unless learning is on.
local EDGES = 64
local edge = {}
for i = 1, EDGES do edge[i] = { id = false, became = false, at = 0 } end
local edgeAt = 0        -- the last slot written

-- Every edge newer than `since`, newest first, as (id, became, at) through `fn`. Walking backwards
-- from the newest and stopping at the first one too old is why the ring is in time order.
function E.edgesSince(since, fn)
	for k = 0, EDGES - 1 do
		local e = edge[(edgeAt - k - 1) % EDGES + 1]
		if not e.id or e.at < since then return end
		fn(e.id, e.became, e.at)
	end
end

local function noteEdge(id, became, now)
	edgeAt = edgeAt % EDGES + 1
	local e = edge[edgeAt]
	e.id, e.became, e.at = id, became, now
end

-- Re-read one variable. Returns true when it changed.
local function update(var)
	wipe(scratch)
	if READ[var](scratch) == false then return false end
	local old = cur[var]
	local wasKnown = known[var]
	known[var] = true
	local same = true
	for id in pairs(scratch) do
		if not old[id] then same = false; break end
	end
	if same then
		for id in pairs(old) do
			if not scratch[id] then same = false; break end
		end
	end
	if same then return false end
	-- Recorded before the swap below, while `old` is still the previous set and `scratch` the new one.
	if E.watchEdges then
		local now = GetTime()
		for id in pairs(scratch) do if not old[id] then noteEdge(id, true, now) end end
		for id in pairs(old) do if not scratch[id] then noteEdge(id, false, now) end end
	end
	for id in pairs(old) do active[id] = nil end
	cur[var], scratch = scratch, old
	for id in pairs(cur[var]) do active[id] = true end
	if profVar[var] then profileDirty = true end   -- a profile's While may read this
	-- A talent link behaves as a trigger "when your spec becomes this one": the group changing is the
	-- edge. Only when the group was already known, so the first reading of a session fires nothing.
	if var == "spec" and wasKnown then
		local g = select(1, E.specGroup())
		-- A group the addon asked for, arriving: the answer to its own push, not the player changing
		-- spec. It must not read as an edge, or a cast that lands seconds later re-applies the
		-- profile that asked for it over whatever the player has chosen since.
		local ours = E.specAsked and E.specAsked.group == g
		if type(g) == "number" and not ours then specEdge = g end
		profileDirty = true
	end
	local slots = byVar[var]
	if slots then
		for slot in pairs(slots) do
			dirty[slot] = true
			if E.unblock then E.unblock(slot) end
		end
	end
	if E.note and (var == "place" or E.noteAll) then
		local ids = {}
		for id in pairs(cur[var]) do ids[#ids + 1] = id end
		table.sort(ids)
		E.note(var .. ": " .. table.concat(ids, ", "))
	end
	-- Under pcall, like the equip hooks. This one is a chain -- learning sets it and the window
	-- wraps it -- so a single bad link would otherwise take the whole of `update` down with it, and
	-- on this path that means the engine stops reading the world. Each link still guards itself;
	-- this is the floor under all of them.
	if E.onChange then pcall(E.onChange, var) end
	return true
end
E.update = update

function E.targetChanged()
	pcall(recordTarget, GetTime())
	update("target")
	if used.recent then update("recent") end
	if used.range then update("range") end
end

function E.readAll()
	for var in pairs(cur) do update(var) end
end

local polled = {}  -- [variable] = true: re-read on the ticker
E.usedVar = used

-- Called every E.tickEvery seconds, only while something needs it (Core runs the ticker while
-- E.needsTick). While that is the fast pace of a distance condition, only the distance is read
-- each time; everything else keeps to about once a second.
local tickN = 0
function E.tick()
	if polled.range and (E.tickEvery or 1) < 1 then
		update("range")
		tickN = (tickN + 1) % 3
		if tickN ~= 0 then return end
		for var in pairs(polled) do
			if var ~= "range" then update(var) end
		end
		return
	end
	for var in pairs(polled) do update(var) end
end

-- An item was used or came off cooldown: the slots with more than one candidate look again.
function E.cooldownsChanged()
	for slot in pairs(E.timed) do dirty[slot] = true end
end

-- The target's health moved: only a change between dead and alive matters.
local lastDead
function E.targetHealth()
	local ok, dead = pcall(UnitIsDead, "target")
	if not ok or not readable(dead) then return end
	dead = dead and true or false
	if dead ~= lastDead then lastDead = dead; update("target") end
end

----------------------------------------------------------------------------------------------------
-- Settings and the compiled plan of the active profile

local db
local plans = {}  -- [slot] = { queue = {ids}, exc = { compiled exception, ... } }
E.plans = plans
E.timed = {}      -- [slot] = true: has more than one candidate, so cooldowns matter
E.needsTick = false

local compiled = {}  -- [exception id] = its compiled form in the active profile

-- The active profile: the one whose queues and exceptions the engine actually wears. Chosen by its
-- While clause and by nothing else.
local function profile()
	return db.profiles[db.active]
end

-- The viewed profile: the one the window shows and edits. It follows the active one whenever that
-- changes, and the profile menu moves it without changing anything the character wears. Every
-- editing entry point below works on this one; everything the engine does to the character works on
-- the active one. The window is not the only editor -- chat edits go through the same functions --
-- so `/gr profile <name>` moves the view too.
local function viewedName()
	if db.viewed and db.profiles[db.viewed] then return db.viewed end
	return db.active
end
local function viewed()
	return db.profiles[viewedName()]
end
function E.viewed() return viewedName() end
function E.activeName() return db.active end
function E.setView(name)
	if not db.profiles[name] then return false end
	db.viewed = name
	-- Nothing else. Viewing a profile shows its gear and its rules; it never changes which profile is
	-- in use, and so never moves a piece of gear.
	return true
end

----------------------------------------------------------------------------------------------------
-- The While clause: lines of conditions
--
-- A rule holds while any of its lines holds, and a line holds while every condition on it holds:
-- an OR of AND lines, one level deep and no deeper. The lines are `e.groups`, and `e.when` is
-- `e.groups[1]` -- the same table, not a copy.
--
-- Why line 1 is mirrored: a build that knows only `e.when` then reads a working first line. Without
-- it, its own repair pass would see no conditions at all, and an empty While clause means "always",
-- so the rule would wear its item around the clock -- the one failure mode worth paying a
-- duplicated line of settings to avoid. Line 1 only fires less often than the whole rule, never
-- more.
local EMPTY_WHEN = {}

-- A rule's lines. Anything stored has `groups` after E.init; the fallback is for rules put together
-- in memory (a draft, a clipboard) and for settings not through init yet.
function E.linesOf(e)
	local g = e.groups
	if type(g) == "table" and #g > 0 then return g end
	return { e.when or EMPTY_WHEN }
end

-- A caller may pass one list of conditions, or a list of lines as the editor does. The two are told
-- apart by what the first entry is: a condition has a string id, a line does not.
function E.asGroups(x)
	if type(x) ~= "table" or x[1] == nil then return { {} } end
	if type(x[1]) == "table" and type(x[1].id) == "string" then return { x } end
	local out = {}
	for _, line in ipairs(x) do
		if type(line) == "table" then out[#out + 1] = line end
	end
	if #out == 0 then out[1] = {} end
	return out
end

-- A deep copy, so a stored rule never shares a table with a draft or with another rule.
local function copyGroups(x)
	local out = {}
	for i, line in ipairs(E.asGroups(x)) do
		local l = {}
		for j, w in ipairs(line) do l[j] = { id = w.id, neg = w.neg } end
		out[i] = l
	end
	return out
end

-- Store `groups` on a rule: empty lines go, a rule left with none keeps one empty line (which means
-- "always", exactly as an empty `when` did), and `e.when` is pointed at line 1.
local function setGroups(e, groups)
	for i = #groups, 1, -1 do
		if type(groups[i]) ~= "table" or #groups[i] == 0 then table.remove(groups, i) end
	end
	if #groups == 0 then groups[1] = {} end
	e.groups, e.when = groups, groups[1]
end

-- A profile's While clause, through the same normaliser an exception's goes through.
function E.setProfileWhile(name, groups)
	local p = db.profiles[name]
	if not p then return false end
	setGroups(p, copyGroups(groups))
	E.compile()
	return true
end

local function slotData(p, slot, create)
	local s = p.slots[slot]
	if not s and create then
		s = { queue = {}, exc = {} }
		p.slots[slot] = s
	end
	return s
end

function E.init(saved)
	db = saved
	db.v = db.v or 1
	if type(db.profiles) ~= "table" then db.profiles = {} end
	if type(db.order) ~= "table" then db.order = {} end
	if type(db.exceptions) ~= "table" then db.exceptions = {} end
	-- Settings damaged by hand or by an older version must not stop the addon: what cannot be read is dropped.
	local function cleanWhen(when)
		if type(when) ~= "table" then return {} end
		for i = #when, 1, -1 do
			local w = when[i]
			if type(w) ~= "table" or type(w.id) ~= "string" then
				table.remove(when, i)
			else
				-- A level bound carries its number in the id, so the id has to be the one the
				-- engine will build. "level>007" and "level>7" are the same question but not the same
				-- string, and only the second is ever set, so the first would sit false for ever:
				-- normalise rather than leave a chip that reads right and never fires. A bound whose
				-- number will not parse, or is out of range, is dropped like any other damage -- never
				-- kept as a condition that cannot hold, and never widened into "always".
				local sign, digits = w.id:match("^level([<>])(.*)$")
				if sign then
					local n = digits:match("^%d+$") and tonumber(digits)
					if n and n <= 999 then
						w.id = "level" .. sign .. n
					else
						table.remove(when, i)
					end
				end
			end
		end
		return when
	end
	for name, p in pairs(db.profiles) do
		if type(name) ~= "string" or type(p) ~= "table" then db.profiles[name] = nil end
	end
	-- Two lines hold the same conditions in the same order.
	local function sameLine(a, b)
		if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
		for i = 1, #a do
			if a[i].id ~= b[i].id or (a[i].neg and true or false) ~= (b[i].neg and true or false) then return false end
		end
		return true
	end
	-- A rule as it comes off disk, in whatever shape its last writer left: `when` alone (an older
	-- build), or `groups` with `when` mirroring line 1. Saved variables are written by value, so the
	-- two arrive as separate tables and are linked up again here.
	local function cleanGroups(e)
		local g = type(e.groups) == "table" and e.groups or nil
		e.when = cleanWhen(e.when)
		if g then
			for i = #g, 1, -1 do
				if type(g[i]) ~= "table" then table.remove(g, i) else cleanWhen(g[i]) end
			end
			-- Nothing readable was in `groups` at all (it came off disk empty, or held only junk that
			-- the loop above threw away). `when` is then the only record of the clause there is, and
			-- taking the empty list instead would leave the rule with no conditions, which means
			-- "always": a goes-first rule would wear its item around the clock. Said here rather
			-- than left to the test below, which happens to give the same answer through
			-- `sameLine(nil, ...)`: this is where a reader looks for it.
			if #g == 0 then g = nil end
			-- Line 1 no longer matches `when`: a build that knows only `when` edited this rule since
			-- it was written. What it wrote is the newer truth, and the lines it could not see go
			-- with it -- it had no way to keep them.
			if g and #e.when > 0 and not sameLine(g[1], e.when) then g = { e.when } end
		end
		setGroups(e, g or { e.when })
	end
	for id, e in pairs(db.exceptions) do
		if type(e) ~= "table" or type(e.slot) ~= "number" or type(e.item) ~= "number" then db.exceptions[id] = nil
		else
			cleanGroups(e)
			-- A damaged or pointless items list is dropped and the single item stands: the mirror is
			-- what every older build reads, so it is the one thing that must always be right.
			if e.items ~= nil then
				local keep = nil
				if e.action == "never" and type(e.items) == "table" then
					keep = {}
					local seen = {}
					for _, iid in ipairs(e.items) do
						if type(iid) == "number" and iid > 0 and not seen[iid] then keep[#keep + 1] = iid; seen[iid] = true end
					end
					if #keep < 2 then keep = nil end
				end
				e.items = keep
				if keep and keep[1] ~= e.item then
					-- the mirror is the truth about which item comes first
					for i, iid in ipairs(keep) do
						if iid == e.item then table.remove(keep, i); table.insert(keep, 1, iid); break end
					end
					if keep[1] ~= e.item then table.insert(keep, 1, e.item) end
				end
			end
		end
	end
	if type(db.manual) ~= "table" then db.manual = {} end
	-- Only two reasons a slot is off: "hand" (an equip by hand, cleared when a profile dresses the
	-- character) or true (the player's own choice, which stays). Anything a settings file holds that
	-- is neither counts as the player's choice: a slot that was off stays off rather than starting to
	-- swap on the next profile switch. On the first load before the addon has ever dressed the
	-- character, those slots are collected into E.offAtUpgrade and named once, with the command to
	-- turn each back on -- a slot an accidental hand equip turned off long ago would otherwise sit
	-- there, never dressed by any profile and never mentioned.
	local wasOff = (db.dressed == nil) and {} or nil
	-- The player's own "off" belongs to the profile. A settings file that keeps it in db.manual, for
	-- every profile at once, is migrated: the slots are copied into every profile's set and taken out
	-- of db.manual, so the first load after the upgrade behaves exactly as the last one did.
	local moved = {}
	for slot, why in pairs(db.manual) do
		if type(slot) ~= "number" then db.manual[slot] = nil
		else
			if wasOff and why ~= "hand" then wasOff[#wasOff + 1] = slot end
			if why ~= "hand" then moved[#moved + 1] = slot; db.manual[slot] = nil end
		end
	end
	if #moved > 0 then
		for _, p in pairs(db.profiles) do
			p.off = p.off or {}
			for _, slot in ipairs(moved) do p.off[slot] = true end
		end
	end
	-- and a damaged off set is dropped rather than left to be indexed
	for _, p in pairs(db.profiles) do
		if p.off ~= nil then
			if type(p.off) ~= "table" then p.off = nil
			else
				for slot in pairs(p.off) do
					if type(slot) ~= "number" or p.off[slot] ~= true then p.off[slot] = nil end
				end
				if next(p.off) == nil then p.off = nil end
			end
		end
	end
	-- Rules are not shared between profiles. A shared rule off disk becomes one independent copy per
	-- profile, at the same place in each profile's list and in the same on/off state, and the shared
	-- original is removed -- so the first load after the upgrade behaves exactly as the last one did.
	--
	-- A shared rule was listed in no profile's own slot list, so position is taken from the order the
	-- ids sort in, which is the order they were shown in.
	local shared = {}
	for id, e in pairs(db.exceptions) do
		if type(e) == "table" and (e.all or e.owner == nil) then shared[#shared + 1] = id end
	end
	if #shared > 0 then
		table.sort(shared)
		for _, id in ipairs(shared) do
			local e = db.exceptions[id]
			for name, p in pairs(db.profiles) do
				local new = db.nextId
				db.nextId = new + 1
				local ne = { id = new, slot = e.slot, action = e.action, item = e.item,
					on = e.on, owner = name }
				if type(e.items) == "table" then
					ne.items = {}
					for k, iid in ipairs(e.items) do ne.items[k] = iid end
				end
				setGroups(ne, copyGroups(E.linesOf(e)))
				db.exceptions[new] = ne
				local sl = p.slots[e.slot]
				if not sl then sl = { queue = {}, exc = {} }; p.slots[e.slot] = sl end
				sl.exc = sl.exc or {}
				-- where it was shown: a shared rule came after the profile's own, in id order
				local already = false
				for _, k in ipairs(sl.exc) do if k == new then already = true end end
				if not already then sl.exc[#sl.exc + 1] = new end
			end
			db.exceptions[id] = nil
			-- and out of every slot list that did happen to carry it
			for _, p in pairs(db.profiles) do
				for _, sl in pairs(p.slots or {}) do
					for i = #(sl.exc or {}), 1, -1 do
						if sl.exc[i] == id then table.remove(sl.exc, i) end
					end
				end
			end
		end
		E.sharedConverted = #shared
	end
	db.dressed = true
	if wasOff and #wasOff > 0 then
		table.sort(wasOff)
		E.offAtUpgrade = wasOff
	end
	if type(db.rest) ~= "table" then db.rest = {} end
	db.nextId = db.nextId or 1
	if db.auto == nil then db.auto = true end
	if not db.active or not db.profiles[db.active] then
		if not db.profiles.Default then
			db.profiles.Default = { slots = {}, triggers = {} }
			db.order[#db.order + 1] = "Default"
		end
		db.active = "Default"
	end
	if not db.viewed or not db.profiles[db.viewed] then db.viewed = db.active end
	local listed = {}
	for i = #db.order, 1, -1 do
		local name = db.order[i]
		if not db.profiles[name] or listed[name] then table.remove(db.order, i) else listed[name] = true end
	end
	for name, p in pairs(db.profiles) do
		if not listed[name] then db.order[#db.order + 1] = name end
		if type(p.slots) ~= "table" then p.slots = {} end
		if type(p.triggers) ~= "table" then p.triggers = {} end
		for slot, sl in pairs(p.slots) do
			if type(sl) ~= "table" then p.slots[slot] = nil
			else
				if type(sl.queue) ~= "table" then sl.queue = {} end
				if type(sl.exc) ~= "table" then sl.exc = {} end
			end
		end
		for i = #p.triggers, 1, -1 do
			local t = p.triggers[i]
			if type(t) ~= "table" then table.remove(p.triggers, i) else t.when = cleanWhen(t.when) end
		end
	end
	-- "any target" is kept as "no target", negated (one condition, shown as "Target is any")
	local function oneTarget(when)
		if type(when) ~= "table" then return end
		for _, w in ipairs(when) do
			if w.id == "target" then w.id = "notarget"; w.neg = (not w.neg) or nil end
		end
	end
	-- A profile is chosen by a While clause of its own, not by trigger edges. A file without one is
	-- migrated once -- the presence of `groups` is the marker -- and its triggers are left exactly as
	-- they are, so a build that still reads them has them. They cannot be kept in step afterwards,
	-- because most While clauses do not describe a trigger at all.
	for _, p in pairs(db.profiles) do
		if type(p.groups) ~= "table" then
			local lines = {}
			for _, t in ipairs(p.triggers) do
				if type(t) == "table" then
					local head = (t.event == "spec" and type(t.group) == "number") and ("spec:" .. t.group)
						or (t.event == "enter" and type(t.place) == "string") and t.place or nil
					if head then
						local line = { { id = head } }
						for _, w in ipairs(t.when or EMPTY_WHEN) do
							if type(w) == "table" and type(w.id) == "string" then line[#line + 1] = { id = w.id, neg = w.neg } end
						end
						lines[#lines + 1] = line
					end
				end
			end
			p.groups = lines
		end
		cleanGroups(p)
	end
	for _, e in pairs(db.exceptions) do
		for _, line in ipairs(e.groups) do oneTarget(line) end  -- every line, line 1 (e.when) included
	end
	for _, p in pairs(db.profiles) do
		for _, line in ipairs(p.groups) do oneTarget(line) end
	end
	for _, p in pairs(db.profiles) do
		for _, t in ipairs(p.triggers) do oneTarget(t.when) end
	end
	E.compile()
	return db
end

E.SPEC_LABEL = { "Main spec", "Off spec" }

----------------------------------------------------------------------------------------------------
-- Links: a profile tied to a talent group and / or to an EllesmereUI profile, both ways, so a change
-- of role is one action rather than one in each addon.
--
-- Stored on the profile as `link = { spec = 1|2, ui = "<name>" }`. Nothing here ever writes another
-- addon's saved variables: the talent group goes through the game's own setter and the UI profile
-- through EllesmereUI's own public SwitchProfile.
--
-- Every push is idempotent -- it does nothing when the target is already where it should be -- and a
-- switch that came from a link does not push back down the link it came from, while still pushing
-- the other one, giving the cascade talents -> Grule -> UI and UI -> Grule -> talents. Which link a
-- switch arrived through is passed down the call, never parked in a module field: see the comment
-- on pushLinks.
local pendingSpec, pendingUI   -- a push that has to wait: for the end of combat, or for a cast
local countUILinks             -- defined with the links below; compile is its earliest caller
local uiPushing                -- true only across the addon's own SwitchProfile call, for its hook
local lastUIProfile            -- what EllesmereUI last said was active, to notice a change
-- [profile] = { spec = "...", ui = "..." }: what the last attempt at that profile's link ran into.
-- Per profile: one table for all of them would show a failure for the applied profile while the
-- window was looking at another one, and leave a complaint standing after its link was cleared.
local linkTrouble = {}
-- What has already been said about a link, so a trigger that keeps running into the same refusal
-- says it once rather than on every attempt. Not cleared by the clear at the top of each push --
-- that happens on every attempt -- but by the push succeeding, or by the link changing.
local linkSaid = {}
local SPEC_WAIT = 6            -- seconds to wait for the talent cast before saying it did not happen
local function trouble(forName, kind, why, refused)
	if not forName then return end
	local t = linkTrouble[forName]
	if not t then
		if why == nil then return end
		t = {}; linkTrouble[forName] = t
	end
	-- Said in chat once per profile and kind, and only when the link was refused rather than merely
	-- put off: the window is the place for a wait, but a refusal a trigger ran into would otherwise be
	-- silent. Not gated on db.quiet, which is "Chat line for each swap" -- the running commentary on
	-- swaps, not failures. A link the player asked for and cannot have is said whatever that setting
	-- is, once, which is what linkSaid is for.
	local key = forName .. "|" .. kind
	if refused and why and linkSaid[key] ~= why and E.say then
		E.say(('profile "%s": %s'):format(forName, why))
		linkSaid[key] = why
	end
	t[kind] = why
	if t.spec == nil and t.ui == nil then linkTrouble[forName] = nil end
end

local function uiAddon()
	if not C_AddOns or not C_AddOns.IsAddOnLoaded then return nil end
	local ok, loaded = pcall(C_AddOns.IsAddOnLoaded, "EllesmereUI")
	if not ok or not loaded then return nil end
	return EllesmereUI
end
E.uiAddon = uiAddon

-- The EllesmereUI profiles, in its own order, and which one is active. Read through its public
-- accessors (GetProfileList / GetActiveProfileName), never out of its saved variables.
-- Cached: the window asks for this from the panel paint, from the menu and from linkStatus, ten
-- times a second between them, and each ask is a pcall into another addon plus a fresh table. The
-- one-a-second link tick drops the cache, so the list is at most a second old -- the same bargain
-- the equipment-set list makes.
local uiNamesCache
function E.forgetUIProfiles() uiNamesCache = nil end
function E.uiProfiles()
	if uiNamesCache ~= nil then return uiNamesCache or nil end
	local A = uiAddon()
	if not A or not A.GetProfileList then return nil end
	local ok, order, profiles = pcall(A.GetProfileList)
	if not ok or type(profiles) ~= "table" then return nil end
	local out = {}
	if type(order) == "table" then
		for _, nm in ipairs(order) do
			if profiles[nm] then out[#out + 1] = nm end
		end
	end
	if #out == 0 then
		for nm in pairs(profiles) do out[#out + 1] = nm end
		table.sort(out)
	end
	uiNamesCache = out
	return out
end

function E.uiActive()
	local A = uiAddon()
	if not A or not A.GetActiveProfileName then return nil end
	local ok, nm = pcall(A.GetActiveProfileName)
	return ok and type(nm) == "string" and nm or nil
end

-- Whether the character has a second talent group at all. Below two, the game has nothing to switch.
function E.dualSpec()
	if not GetNumSpecGroups then return false end
	local ok, n = pcall(GetNumSpecGroups)
	return ok and type(n) == "number" and n >= 2
end

-- The name of the talent tree a spec group has most of its points in, when the client will say, so a
-- spec condition can read "Off spec (Holy)" rather than only "Off spec".
--
-- Forever answers the classic tab API with one tab named after the class and no points at all; the
-- real trees live in the trait tree. Scanning that costs a table per node, far too much for a label,
-- so this asks the cheap API, takes the answer only when it is worth anything, and otherwise leaves
-- the spec named "Main spec" / "Off spec". Kept until the talents can have changed.
local specTrees = {}
local function tabCount()
	local S = C_SpecializationInfo
	if S and S.GetNumTalentTabs then
		local ok, c = pcall(S.GetNumTalentTabs)
		if ok and type(c) == "number" then return c end
	end
	if GetNumTalentTabs then
		local ok, c = pcall(GetNumTalentTabs)
		if ok and type(c) == "number" then return c end
	end
	return 0
end
-- The classic call answers in two shapes, so both are read: name first, or an icon first with the
-- name second.
local function tabInfo(tab, group)
	local S = C_SpecializationInfo
	if S and S.GetTalentTabInfo then
		local ok, info = pcall(S.GetTalentTabInfo, tab, nil, nil, group)
		if ok and type(info) == "table" then return info.name, info.pointsSpent end
	end
	if GetTalentTabInfo then
		local ok, a, b, c, _, e = pcall(GetTalentTabInfo, tab, nil, nil, group)
		if ok then
			if type(a) == "string" then return a, c end
			return b, e
		end
	end
end
function E.specTree(group)
	if type(group) ~= "number" then return nil end
	local got = specTrees[group]
	if got ~= nil then return got or nil end
	local best, bestPoints, total = nil, -1, 0
	local count = tabCount()
	for tab = 1, count do
		local name, spent = tabInfo(tab, group)
		if type(spent) == "number" then
			total = total + spent
			if spent > bestPoints and type(name) == "string" then best, bestPoints = name, spent end
		end
	end
	if count < 2 or total == 0 then best = nil end   -- the single class-named tab says nothing
	specTrees[group] = best or false
	return best
end

-- The active spec group and the function that gave it (for /gr now), or nil.
function E.specGroup()
	local S = C_SpecializationInfo
	if S and S.GetActiveSpecGroup then
		local ok, g = pcall(S.GetActiveSpecGroup)
		if ok and type(g) == "number" then return g, "C_SpecializationInfo.GetActiveSpecGroup" end
	end
	if GetActiveTalentGroup then
		local ok, g = pcall(GetActiveTalentGroup)
		if ok and type(g) == "number" then return g, "GetActiveTalentGroup" end
	end
end

-- Called on the talent events and on entering the world. The spec group is an ordinary context, so
-- this is a reading like any other, and the first one of a session counts: logging in already in
-- the off spec has to choose the off-spec profile.
function E.specChanged()
	wipe(specTrees)   -- the trees can have changed with the group
	update("spec")
end

local PLACE_LABEL = { world = "the open world", dungeon = "a dungeon", raid = "a raid", battleground = "a battleground",
	arena = "an arena", indoors = "a building or cave", outdoors = "the outdoors" }
function E.placeLabel(id)
	return PLACE_LABEL[id] or (id:gsub("^%a+:", ""))
end

-- A profile is now in use: every slot an equip by hand had turned off is swapping again, so the new
-- profile dresses the whole character. A slot turned off by hand through the window or `/gr auto`
-- stays off -- that was a decision about the slot, not about one outfit. Declared up here because
-- the profile pick below is the earliest of its callers, and a local is only in scope after it.
local function wokeProfile()
	for slot, why in pairs(db.manual) do
		if why == "hand" then db.manual[slot] = nil end
	end
	-- And the per-item waits go. An item the game refused is left alone for 1, 2, 4 ... minutes so a
	-- piece the character cannot use does not error every minute, but a profile taking over is a
	-- fresh statement of what to wear: without this a refusal from minutes ago would keep a slot in
	-- the wrong piece for up to an hour after the switch, with nothing said. The preview and "swap
	-- now" still respect a wait they did not clear: the preview must not offer an item the game has
	-- just refused.
	if E.unblock then E.unblock() end
end

-- A profile's clause fires on the rising edge of one of its lines: the instant a line goes from not
-- holding to holding, after the usual one-second dwell, that profile becomes the one in use. Nothing
-- ever switches back when a line stops holding, and a profile that is already in use switching to
-- itself is no switch at all. An edge rather than a continuous test, because a state the player is
-- in could not then be left by hand: the engine would put them straight back.
--
-- Per line, not per clause. The clause's own answer is the OR of its lines, so with a clause of four
-- dungeons, moving from one straight to the next leaves that answer unchanged; a line-level edge
-- fires again, which is what lets a profile come back after the player has picked another by hand.
-- When the profile is already in use the two readings are indistinguishable, because the switch is
-- to the profile already in use.
--
-- A line is only judged once every variable it names has been read at least once. The first settled
-- reading of a line is its starting point and fires nothing: logging in inside a battleground does
-- not switch.
local function lineReady(L)
	for i = 1, L.n do
		local var = E.varOf(L.ids[i])
		if var and not known[var] then return false end
	end
	return true
end

-- The line whose rise is newest, or nil. Keeps the dwell state of every line, whether or not one
-- fires, so each line's second is its own.
local function risingLine(c, now)
	local edge
	c.raw, c.held = false, false      -- kept for the note on the panel: does any line hold now
	for li = 1, c.nl do
		local L = c.lines[li]
		if lineReady(L) then
			local good = true
			for i = 1, L.n do
				if (active[L.ids[i]] == true) == L.neg[i] then good = false; break end
			end
			local st = c.st[L.sig]
			if not st then st = {}; c.st[L.sig] = st end
			if st.was == nil then
				-- The first reading this line can be given is its starting point, taken raw and with no
				-- dwell, and it fires nothing. That is what makes logging in or reloading inside a
				-- battleground leave the profile alone: the edge is a change from a known state, and
				-- before this reading there was no known state. Seeding the settled answer instead
				-- would read "false" for a line that is true on arrival, and a second later the
				-- character would be switched by its own login.
				st.raw, st.since, st.seen, st.held, st.was = good, now, now, good, good
			else
				if good ~= st.raw or not st.seen or now - st.seen > DWELL + 1 then st.raw, st.since = good, now end
				st.seen = now
				if st.raw ~= (st.held or false) then
					if now - st.since >= DWELL then
						st.held = st.raw
					else
						-- not settled: one wake at the instant it would be, never a spin
						local due = st.since + DWELL
						if not E.nextWake or due < E.nextWake then E.nextWake = due end
						if not profileWake or due < profileWake then profileWake = due end
					end
				end
				local heldNow = st.held or false
				if heldNow ~= st.was then
					if heldNow and not edge then edge = li end
					st.was = heldNow
				end
			end
			if st.held then c.raw, c.held = true, true end
		end
	end
	return edge
end

-- Which profile a judgement switches to: the first in list order whose clause has a line rising on
-- this very judgement. Every profile is judged, so each keeps its own per-line state; order decides
-- only between edges that rise together.
local becomeActive   -- defined below: the one path into "this profile is now in use"
local function repickProfile(now)
	profileDirty, profileWake = false, nil
	-- Triggers off: the clauses are not judged at all, and profileDirty is cleared above so a context
	-- change does not leave the pass asking to run for ever. Only the button and `/gr use` switch
	-- then. Queues and exceptions inside the profile in use carry on exactly as they are -- this is
	-- about which profile, not about whether to swap.
	if db.profileAuto == false then
		specEdge = nil   -- not judged now, and not held over until the triggers are turned back on
		return false
	end
	local fired, firedLine
	for i = 1, #db.order do
		local name = db.order[i]
		local c = profState[name]
		if c then
			local edge = risingLine(c, now)
			if edge and not fired then fired, firedLine = name, edge end
		end
	end
	if fired then
		specEdge = nil        -- a clause of its own has already answered for this judgement
		return becomeActive(fired, firedLine)
	end
	-- No clause rose. A talent link is the same kind of statement, so it answers next: the profile
	-- linked to the group just moved to. A profile with both a spec trigger and a spec link cannot
	-- fire twice, because this only runs when nothing fired.
	local g = specEdge
	specEdge = nil
	if g then
		local want = linkedProfile("spec", g)
		if want and want ~= db.active then
			return becomeActive(want, nil, "spec")
		end
	end
	return false
end
E.repickProfile = repickProfile

-- One path into "this profile is now the one in use", whether a context chose it or the player did
-- with automatic switching off.
function becomeActive(pick, pickLine, skip)
	if not pick or not db.profiles[pick] or pick == db.active then return false end
	-- A push still waiting for the end of combat, or for the player to stand still, belongs to the
	-- profile that asked for it. Another profile becoming applied cancels it; left alone it would
	-- fire at the end of combat and silently undo an explicit Apply made in the meantime.
	if pendingSpec and pendingSpec.who ~= pick then pendingSpec = nil end
	if pendingUI and pendingUI.who ~= pick then pendingUI = nil end
	local was = db.active
	db.active = pick
	db.viewed = pick          -- the window follows the character
	db.switched = { at = time and time() or 0, line = pickLine }
	wokeProfile()
	E.compile(true)
	if E.note then E.note(("profile %s -> %s (line %s)"):format(tostring(was), pick, tostring(pickLine))) end
	if E.say then
		local p, why = db.profiles[pick], nil
		local groups = p and E.linesOf(p)
		local line = groups and pickLine and groups[pickLine]
		if line then
			if ns.cat and ns.cat.sentence then
				why = ns.cat.sentence({ line })
			else
				-- no catalogue loaded: the ids read well enough
				local ids = {}
				for i, w in ipairs(line) do ids[i] = (w.neg and "not " or "") .. w.id end
				why = "while " .. table.concat(ids, " and ")
			end
		end
		if not db.quiet then E.say(('profile "%s"%s.'):format(pick, why and (": " .. why) or "")) end
	end
	if E.pushLinks then E.pushLinks(pick, skip) end   -- the talent group and the interface profile
	if E.onProfile then E.onProfile() end
	return true
end


function E.settings() return db end

-- The exceptions of a slot in the active profile, in the profile's own list order.
local excCache = {}  -- [slot] = list, until the next compile. Callers must not change the list.
local loose = {}      -- [id] = compiled lines, for exceptions outside the active profile's plan
-- [name] = { [slot] = list }: the same answer for a profile that is not in use. The window asks for
-- these 18+ times per repaint, ten times a second, for as long as it views a profile that is not in
-- use; building the list fresh each time walks every exception and sorts.
local excByName = {}
local function byId(a, b) return a.id < b.id end

-- One exception by id, or nil when it has been deleted since. Navigation needs this to tell a page
-- it can still go back to from one it cannot.
function E.exceptionById(id)
	if type(id) ~= "number" then return nil end
	return db.exceptions[id]
end

-- `name`: whose exceptions, so the window can show the profile it is viewing. The cache is only for
-- the active profile, the one asked for ten times a second while swapping; a named one is built
-- fresh, which happens only while the window looks at a profile that is not in use.
function E.exceptionsOf(slot, name)
	if type(slot) ~= "number" then return EMPTY_WHEN end   -- no slot, nothing to list (and no nil key)
	local which = (name and name ~= db.active and db.profiles[name]) or nil
	local cached = which and (excByName[name] and excByName[name][slot]) or (not which and excCache[slot])
	if cached then return cached end
	local out, seen = {}, {}
	if which then
		local bySlot = excByName[name]
		if not bySlot then bySlot = {}; excByName[name] = bySlot end
		bySlot[slot] = out
	else
		excCache[slot] = out
	end
	local s = slotData(which or profile(), slot)
	if s then
		for _, id in ipairs(s.exc) do
			local e = db.exceptions[id]
			if e and e.slot == slot and not seen[id] then out[#out + 1] = e; seen[id] = true end
		end
	end
	return out
end

-- `switching`: this compile comes from a profile switch, so an exception the new profile brings in
-- has no state to carry and nothing to debounce -- it must apply on this very pass.
function E.compile(switching)
	E.busyWith = "reading the rules"
	local old = {}
	for _, p in pairs(plans) do
		for _, c in ipairs(p.exc) do old[c.id] = c end
	end
	wipe(plans); wipe(byVar); wipe(used); wipe(E.timed); wipe(polled); wipe(compiled); wipe(excCache); wipe(reachExc)
	wipe(loose); wipe(excByName)
	-- The level bounds in use are rebuilt with everything else, so an edited-away bound stops costing
	-- anything. Which cuts there were is kept, to spot a change below.
	local hadCuts = {}
	for k in pairs(levelCuts.gt) do hadCuts["+" .. k] = true end
	for k in pairs(levelCuts.lt) do hadCuts["-" .. k] = true end
	wipe(levelCuts.gt); wipe(levelCuts.lt)
	for _, slot in ipairs(ORDER) do
		local s = slotData(profile(), slot)
		local excs = E.exceptionsOf(slot)
		if (s and #s.queue > 0) or #excs > 0 then
			local p = { queue = {}, exc = {} }
			if s then
				for i, id in ipairs(s.queue) do p.queue[i] = id end
			end
			if #p.queue > 0 then db.rest[slot] = nil end
			local items = #p.queue
			for _, e in ipairs(excs) do
				if e.on ~= false then
					-- One compiled line per While line. Every line's conditions register their
					-- variable: a swap has to fire when line 2 starts holding while line 1 does not.
					local c = { id = e.id, item = e.item, never = e.action == "never", lines = {}, nl = 0 }
					-- Every item a never-worn rule names, so the pass can ban the lot. A goes-first
					-- rule names one, and `items` is left nil for it.
					if c.never then
						local all = E.itemsOf(e)
						if #all > 1 then
							c.items = {}
							for k, iid in ipairs(all) do c.items[k] = iid end
						end
					end
					for _, when in ipairs(E.linesOf(e)) do
						local L = { n = #when, ids = {}, neg = {} }
						for i, w in ipairs(when) do
							L.ids[i], L.neg[i] = w.id, w.neg and true or false
							local gt = w.id:match("^level>(%d+)$")
							if gt then levelCuts.gt[tonumber(gt)] = true end
							local lt = w.id:match("^level<(%d+)$")
							if lt then levelCuts.lt[tonumber(lt)] = true end
							local var = E.varOf(w.id)
							if var then
								byVar[var] = byVar[var] or {}
								byVar[var][slot] = true
								used[var] = true
								local poll = POLLED[w.id] or POLLED_PREFIX[w.id:match("^(%a+):") or ""]
								if poll then polled[poll] = true end
								local spell = w.id:match("^reach:(.+)$")
								if spell then reachExc[spell] = true end
							end
						end
						c.nl = c.nl + 1
						c.lines[c.nl] = L
					end
					if c.nl == 0 then c.lines[1], c.nl = { n = 0, ids = {}, neg = {} }, 1 end
					local o = old[e.id]
					-- `seen` goes with `since`: without it the next `holds` takes the `not c.seen`
					-- path, resets `since` to the compile instant and makes the rule serve its dwell
					-- again, so carrying `since` would buy nothing.
					if o then
						c.raw, c.since, c.held, c.seen = o.raw, o.since, o.held, o.seen
					elseif switching then
						c.settle = true
					end
					p.exc[#p.exc + 1] = c
					compiled[e.id] = c
					if not c.never then items = items + 1 end
				end
			end
			plans[slot] = p
			if items > 1 then E.timed[slot] = true end
			dirty[slot] = true
		end
	end
	-- Every profile's While clause, compiled like an exception's. Done for all of them, not only the
	-- active one: which profile is active is the answer these produce.
	wipe(profVar)
	for name, p in pairs(db.profiles) do
		local c = profState[name]
		if not c then c = {}; profState[name] = c end
		c.lines, c.nl = {}, 0
		-- Per-line dwell and edge state, keyed by what the line says, not by its place in the clause.
		-- Kept across a recompile, so a clause rebuilt because another profile was edited does not read
		-- as a line rising; keyed by content, so a line the player has just changed is a new line with
		-- no history and is seeded rather than fired. Keyed by index instead, editing line 1 from "in
		-- a battleground" to "in a raid" while already in a raid would switch the character the
		-- moment Save was pressed.
		c.st = c.st or {}
		for _, when in ipairs(E.linesOf(p)) do
			local L = { n = #when, ids = {}, neg = {} }
			for i, w in ipairs(when) do
				L.ids[i], L.neg[i] = w.id, w.neg and true or false
				local var = E.varOf(w.id)
				if var then
					profVar[var] = true
					used[var] = true
					local poll = POLLED[w.id] or POLLED_PREFIX[w.id:match("^(%a+):") or ""]
					if poll then polled[poll] = true end
					local spell = w.id:match("^reach:(.+)$")
					if spell then reachExc[spell] = true end
				end
			end
			local sig = {}
			for i = 1, L.n do sig[i] = (L.neg[i] and "!" or "") .. tostring(L.ids[i]) end
			table.sort(sig)        -- the same conditions in another order are the same line
			L.sig = table.concat(sig, ",")
			c.nl = c.nl + 1
			c.lines[c.nl] = L
		end
		if c.nl == 0 then c.lines[1], c.nl = { n = 0, ids = {}, neg = {}, sig = "" }, 1 end
		-- A clause with nothing in it names no trigger, so it never rises and never switches anything:
		-- that profile is used when the player picks it, and at no other time.
		c.empty = c.nl == 1 and c.lines[1].n == 0
		-- lines the clause no longer has lose their state
		local live = {}
		for li = 1, c.nl do live[c.lines[li].sig] = true end
		for sig in pairs(c.st) do
			if not live[sig] then c.st[sig] = nil end
		end
	end
	for name in pairs(profState) do
		if not db.profiles[name] then profState[name] = nil end
	end
	-- A new bound asks a question of a target that was read before the bound existed, so its key is
	-- missing from `active` until the target next changes -- a rule just added would sit false with
	-- the target standing right there. Re-read when the set of cuts is not the one already answered.
	local cutsChanged = false
	for k in pairs(levelCuts.gt) do if not hadCuts["+" .. k] then cutsChanged = true; break end end
	if not cutsChanged then
		for k in pairs(levelCuts.lt) do if not hadCuts["-" .. k] then cutsChanged = true; break end end
	end
	if not cutsChanged then
		local now = 0
		for _ in pairs(levelCuts.gt) do now = now + 1 end
		for _ in pairs(levelCuts.lt) do now = now + 1 end
		local was = 0
		for _ in pairs(hadCuts) do was = was + 1 end
		cutsChanged = now ~= was
	end
	if cutsChanged and known.target then update("target") end
	profileDirty = true
	countUILinks()
	E.needsTick = next(polled) ~= nil
	-- a distance changes fast (someone riding at you): looked at three times a second while used
	E.tickEvery = polled.range and 0.3 or 1
	if E.onCompile then E.onCompile() end
end

----------------------------------------------------------------------------------------------------
-- Items

local info = {}        -- [item id] = { use = bool, spell = name, spellID = n }
local where = {}       -- [item id] = bag * 1000 + slot
local bagsDirty = true
local blocked = {}     -- [item id] = time until which it is left alone (it did not go on)
local fails = {}       -- [item id] = times in a row it did not go on: each doubles the wait, up to an hour
local blockedIn = {}   -- [item id] = slot it was refused in
local bagSig           -- what the bags held at the last reading

-- The wait of a refused item ends at once when something relevant changes: the contents of the
-- bags, a context one of the slot's exceptions uses, or the end of combat. (A refused equip changes
-- none of these, so this cannot loop.)
local function unblock(slot)
	for id, s in pairs(blockedIn) do
		if not slot or s == slot then blocked[id], fails[id], blockedIn[id] = nil, nil, nil end
	end
end
local pending = {}     -- [slot] = item id asked for; pendingAt[slot] = when
local worldAt = -100   -- GetTime() of the last arrival in the world (a loading screen just ended)
function E.enteredWorld() worldAt = GetTime and GetTime() or 0 end
local pendingAt = {}
local expect = {}      -- [slot] = { [item id] = true }: "slot is about to become item", the addon's own swaps
                       -- ([0]: about to become empty, the off hand when a two-hander goes on)
local noRoom           -- two-hander last reported as "no bag slot for the off hand"

-- Free slots in ordinary bags (a quiver or a herb bag cannot take an off hand).
local function freeSlots()
	local n = 0
	for b = 0, NUM_BAG_SLOTS or 4 do
		local free, family = C.GetContainerNumFreeSlots(b)
		if (family or 0) == 0 then n = n + (free or 0) end
	end
	return n
end

local unknown = {}  -- items asked about before the game knew them
function E.itemPending(id) return unknown[id] == true end
local function itemInfo(id)
	local t = info[id]
	if not t then
		t = {}
		local spell, spellID = GetItemSpell(id)
		t.use, t.spell, t.spellID = spell ~= nil, spell, spellID
		local loc
		if GetItemInfoInstant then loc = select(4, GetItemInfoInstant(id)) end
		if loc then t.two = loc == "INVTYPE_2HWEAPON"
		else t.two = GetInventoryType ~= nil and GetInventoryType(id) == 17 end
		-- Right after login the game may not have the item yet and then names no use effect: an
		-- on-use item must not be remembered as a passive one. Kept only once the item is known.
		local known = spell ~= nil
		if not known then
			if CI.IsItemDataCachedByID then
				local ok, cached = pcall(CI.IsItemDataCachedByID, id)
				known = ok and cached == true
			else
				known = GetItemInfo ~= nil and GetItemInfo(id) ~= nil
			end
		end
		if known then info[id] = t; unknown[id] = nil
		else
			unknown[id] = true
			t.use = true  -- until it is known its cooldown is asked for: a passive item simply has none
			if CI.RequestLoadItemDataByID then pcall(CI.RequestLoadItemDataByID, id) end
		end
	end
	return t
end

local function linkId(link)
	return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
end

local function wornId(slot)
	if GetInventoryItemID then return GetInventoryItemID("player", slot) end
	return linkId(GetInventoryItemLink("player", slot))
end
E.wornId = wornId

local function bagItemId(b, i)
	if C.GetContainerItemID then return C.GetContainerItemID(b, i) end
	return linkId(C.GetContainerItemLink(b, i))
end

local function readBags()
	wipe(where)
	local sig = 0
	for b = 0, NUM_BAG_SLOTS or 4 do
		for i = 1, C.GetContainerNumSlots(b) or 0 do
			local id = bagItemId(b, i)
			if id then
				sig = (sig + id * (b * 1000 + i)) % 2147483647
				if not where[id] then where[id] = b * 1000 + i end
			end
		end
	end
	if sig ~= bagSig then
		bagSig = sig
		if next(blockedIn) then unblock() end
	end
	bagsDirty = false
end
E.unblock = function(slot) if next(blockedIn) then unblock(slot) end end

-- Whether anything is linked to an EllesmereUI profile, so Core knows whether to run the backstop
-- read of its active profile at all. Counted here rather than only in compile, because a link made
-- from the menu or from chat does not compile anything: without this the poll would stay off for
-- the rest of the session and a rename or a delete in EllesmereUI would go unnoticed.
function countUILinks()
	E.needsUIPoll = false
	for _, p in pairs(db.profiles) do
		if type(p.link) == "table" and type(p.link.ui) == "string" then E.needsUIPoll = true; return end
	end
end

-- What a profile is linked to: a talent group, an EllesmereUI profile, or neither.
function E.linkOf(name)
	local p = db.profiles[name]
	local l = p and p.link
	if type(l) ~= "table" then return nil, nil end
	return (type(l.spec) == "number" and l.spec) or nil, (type(l.ui) == "string" and l.ui) or nil
end

function E.setLink(name, kind, value)
	local p = db.profiles[name]
	if not p or (kind ~= "spec" and kind ~= "ui") then return false end
	if value == nil then
		if p.link then p.link[kind] = nil
			if p.link.spec == nil and p.link.ui == nil then p.link = nil end
		end
		trouble(name, kind, nil)   -- and a cleared link leaves no complaint behind
		linkSaid[name .. "|" .. kind] = nil
		countUILinks()
		return true
	end
	if kind == "spec" and value ~= 1 and value ~= 2 then return false end
	if kind == "ui" and type(value) ~= "string" then return false end
	p.link = p.link or {}
	p.link[kind] = value
	trouble(name, kind, nil)    -- a new link is not answerable for the old one's trouble
	linkSaid[name .. "|" .. kind] = nil
	countUILinks()
	return true
end

-- The profile a talent group or an EllesmereUI profile points back at. Several profiles may name the
-- same thing: the one in use wins if it is one of them, so a deliberate choice is not overridden,
-- and otherwise the first in list order.
function linkedProfile(kind, value)
	local first
	for _, nm in ipairs(db.order) do
		local spec, ui = E.linkOf(nm)
		if (kind == "spec" and spec == value) or (kind == "ui" and ui == value) then
			if nm == db.active then return nm end
			first = first or nm
		end
	end
	return first
end
E.linkedProfile = linkedProfile

-- Whether the character can start the cast that changes talent group right now. On Forever the
-- switch is a cast: C_SpecializationInfo.SetActiveSpecGroup starts it, and like any cast it does not
-- start while the player moves or is already casting -- which is why a pcall returning true means
-- the call was made, not that the group changed. Two Forever details: the speed can read as a secret
-- value, and with no cast in progress the client returns nothing at all rather than nil, so the
-- result has to be wrapped in its own parentheses before type() sees it.
local function castBlocked()
	if GetUnitSpeed then
		local ok, speed = pcall(GetUnitSpeed, "player")
		if ok and not (issecretvalue and issecretvalue(speed)) and type(speed) == "number" and speed > 0 then
			return "moving"
		end
	end
	if UnitCastingInfo then
		local ok, info = pcall(function() return (UnitCastingInfo("player")) end)
		if ok and type(info) ~= "nil" then return "casting" end
	end
	if UnitChannelInfo then
		local ok, info = pcall(function() return (UnitChannelInfo("player")) end)
		if ok and type(info) ~= "nil" then return "casting" end
	end
	return nil
end
E.castBlocked = castBlocked

-- Ask the game for a talent group. Does nothing when it is already the one in use; waits for the end
-- of combat, and for the player to stand still and stop casting; says so when the character has no
-- second group at all.
function E.wantSpec(group, forName)
	forName = forName or db.active
	trouble(forName, "spec", nil)
	if type(group) ~= "number" then return false end
	if select(1, E.specGroup()) == group then pendingSpec = nil; return false end
	if not E.dualSpec() then
		trouble(forName, "spec", "Dual specialization is not learned, so the talent link cannot be used.", true)
		return false
	end
	local S = C_SpecializationInfo
	if not (S and S.SetActiveSpecGroup) then
		trouble(forName, "spec", "This client has no way to change talent group.", true)
		return false
	end
	if InCombatLockdown and InCombatLockdown() then
		pendingSpec = { group = group, who = forName }
		trouble(forName, "spec", "Talents change at the end of combat.")
		if ns.linkArm then ns.linkArm() end
		return false
	end
	local why = castBlocked()
	if why then
		pendingSpec = { group = group, who = forName }
		if ns.linkArm then ns.linkArm() end
		trouble(forName, "spec", why == "moving"
			and "Talents change when you stop moving: the switch is a cast."
			or "Talents change when the cast you are in finishes.")
		return false
	end
	pendingSpec = nil
	if not pcall(S.SetActiveSpecGroup, group) then
		trouble(forName, "spec", "The game would not change talent group.", true)
		return false
	end
	-- The call being made is not the group changing: it starts a cast. Looked at again shortly, and
	-- said plainly if the group never arrives.
	E.specAsked = { group = group, who = forName, at = (GetTime and GetTime() or 0) }
	if ns.linkArm then ns.linkArm() end   -- something has to come back and see whether it landed
	return true
end

-- Did the talent group we asked for arrive? Called from the talent events and from the link tick.
function E.specSettled()
	local asked = E.specAsked
	if not asked then return end
	if select(1, E.specGroup()) == asked.group then
		E.specAsked = nil
		trouble(asked.who, "spec", nil)
		linkSaid[(asked.who or "") .. "|spec"] = nil
		return true
	end
	local now = GetTime and GetTime() or 0
	if now - (asked.at or 0) >= SPEC_WAIT then
		E.specAsked = nil
		trouble(asked.who, "spec", "The game did not change talent group. Try again standing still and out of combat.")
		-- said whatever "Chat line for each swap" is set to, for the same reason
		if E.say then
			E.say("the talent group did not change. The switch is a cast: stand still, out of combat, and try again.")
		end
	end
	return false
end

-- Ask EllesmereUI for one of its profiles, through its own public switch, followed by its own public
-- refresh -- which is what actually re-lays the interface out. SwitchProfile alone only banks the
-- outgoing profile and repoints its databases, so without the refresh the link switches and the
-- player sees nothing move. Every one of its own switch sites makes the same two calls.
function E.wantUI(name, forName)
	forName = forName or db.active
	trouble(forName, "ui", nil)
	if type(name) ~= "string" then return false end
	local A = uiAddon()
	if not A then
		trouble(forName, "ui", "EllesmereUI is off, so the interface link is not used.", true)
		return false
	end
	if E.uiActive() == name then pendingUI = nil; return false end
	local have = E.uiProfiles()
	local found = false
	if have then
		for _, nm in ipairs(have) do if nm == name then found = true end end
	end
	if not found then
		trouble(forName, "ui", ('EllesmereUI has no profile called "%s" any more.'):format(name), true)
		return false
	end
	if not A.SwitchProfile then
		trouble(forName, "ui", "This build of EllesmereUI cannot switch profile.", true)
		return false
	end
	-- Out of combat only, and the whole push waits: the refresh repositions action bars, which the
	-- game forbids in combat, and EllesmereUI's own automatic switch defers in exactly the same way.
	if InCombatLockdown and InCombatLockdown() then
		pendingUI = { name = name, who = forName }
		trouble(forName, "ui", "The interface profile changes at the end of combat.")
		if ns.linkArm then ns.linkArm() end
		return false
	end
	pendingUI = nil
	-- Worked out before the switch: afterwards the incoming profile is the active one and every
	-- helper compares it against itself.
	if E.uiWantsReload(name) then E.uiReloadDue = true end
	-- Its own hook must not read this switch back as the player switching. This one is a field,
	-- because the hook fires from inside EllesmereUI and has no argument of ours to carry -- but it is
	-- set and cleared around two pcall'd calls with nothing else between them, so it cannot stay set.
	uiPushing = true
	local ok = pcall(A.SwitchProfile, name)
	if ok and A.RefreshAllAddons then
		-- true = budgeted, as its own manual swap sites ask for
		pcall(A.RefreshAllAddons, true)
	end
	uiPushing = nil
	if not ok then
		trouble(forName, "ui", "EllesmereUI would not switch profile.", true)
		return false
	end
	lastUIProfile = E.uiActive()
	uiNamesCache = nil
	linkSaid[forName .. "|ui"] = nil
	return true
end

-- A profile has just become the one applied: tell whatever it is linked to.
-- `skip`: the link this switch arrived through, which is not pushed back down. Passed in rather than
-- read from a field, so an error between setting and restoring it cannot leave both links dead for
-- the rest of the session.
function E.pushLinks(name, skip)
	local spec, ui = E.linkOf(name)
	-- The talent leg is pushed here, inside whatever call the engine is in -- including EllesmereUI's
	-- own SwitchProfile, under its hook. That re-entrancy, starting a cast from inside another addon's
	-- call, is answered by the cast guards rather than by putting the push off, because those guards
	-- are what make the call safe at any moment: if a cast is in progress, or the player is moving,
	-- wantSpec books it for the next tick instead of calling at all. Deferring it unconditionally
	-- stops the push landing at all.
	if spec and skip ~= "spec" then E.wantSpec(spec, name) end
	if ui and skip ~= "ui" then E.wantUI(ui, name) end
end

-- EllesmereUI switched profile: by its own UI, a keybind, or by this addon. Applies the Grule
-- profile linked to it, which then pushes that profile's other link, completing the cascade.
function E.uiProfileChanged()
	-- The name EllesmereUI was asked for is not the name it ended up on: SwitchProfile returns early
	-- for a profile it does not have. Believing the argument would let a keybind or macro naming a
	-- deleted profile apply the profile linked to that name and push its talent group, with the
	-- backstop poll correcting the profile a second later -- two gear switches and an unasked talent
	-- change out of one call. Only the real answer counts.
	local name = E.uiActive()
	if type(name) ~= "string" then return false end
	lastUIProfile = name
	if uiPushing then return false end              -- this switch is one we asked for
	local want = linkedProfile("ui", name)
	if not want or want == db.active then return false end
	return becomeActive(want, nil, "ui")
end

-- The first reading of a session: remembered, never acted on. A login must cascade nothing, the same
-- rule every trigger line follows.
function E.uiSeen()
	lastUIProfile = E.uiActive()
end

-- One beat of the link work: a push that had to wait for the end of combat, for the player to stand
-- still, or for a cast to finish, and the answer to a talent switch already asked for. Called once a
-- second while anything is linked or waiting, and at the end of combat.
function E.linkTick()
	uiNamesCache = nil        -- at most a second old
	E.specSettled()
	if pendingSpec and not (InCombatLockdown and InCombatLockdown()) and not castBlocked() then
		local want = pendingSpec
		pendingSpec = nil
		E.wantSpec(want.group, want.who)
	end
	if pendingUI and not (InCombatLockdown and InCombatLockdown()) then
		local want = pendingUI
		pendingUI = nil
		E.wantUI(want.name, want.who)
	end
	if E.needsUIPoll then E.uiPoll() end
end

-- Whether anything still has to be looked at every second: a link to an interface profile to notice
-- changes to, or a push of our own that is waiting for its moment.
function E.linksWaiting()
	return (E.needsUIPoll or pendingSpec ~= nil or pendingUI ~= nil or E.specAsked ~= nil) and true or false
end

-- What the panel should say about a profile's links: what cannot be met right now, read fresh, plus
-- what the last attempt ran into. One place, one order, no repetition: built in the window from both
-- sources it would say everything twice, in an order that changed between repaints.
function E.linkStatus(name)
	local out = {}
	local spec, ui = E.linkOf(name)
	local t = linkTrouble[name] or EMPTY_WHEN
	if spec and not E.dualSpec() then
		out[#out + 1] = "Dual specialization is not learned, so the talent link cannot be used."
	elseif t.spec then
		out[#out + 1] = t.spec
	end
	if ui and not uiAddon() then
		out[#out + 1] = "EllesmereUI is off; the link is kept and used again when it is on."
	elseif ui then
		local have, gone = E.uiProfiles(), false
		if have then
			gone = true
			for _, nm in ipairs(have) do if nm == ui then gone = false end end
		end
		if gone then
			out[#out + 1] = ('EllesmereUI has no profile called "%s" any more.'):format(ui)
		elseif t.ui then
			out[#out + 1] = t.ui
		end
	end
	-- Only when a switch this addon made would actually have made EllesmereUI ask; saying it
	-- whenever a link exists at all would be noise.
	if ui and uiAddon() and E.reloadWanted() then
		out[#out + 1] = E.RELOAD_NOTE
	end
	return out
end

E.RELOAD_NOTE = "EllesmereUI may require a /reload"

-- Would EllesmereUI itself ask for a reload if it switched to this profile? Worked out before the
-- switch, the way EllesmereUI does at its own switch sites: three public, pcall-guarded helpers
-- against the incoming profile's data.
--
-- What this can see: a font change, a window-skin change, a style change. What it cannot: the
-- "_settingsChanged plus synced modules" prompt inside SwitchProfile, which reads private state with
-- no public reader. For that case this answers false and nothing is shown -- showing nothing when
-- unsure beats showing it always.
function E.uiWantsReload(name)
	local A = uiAddon()
	if not A or type(name) ~= "string" then return false end
	if not (A.GetProfileList and A.ProfileChangesFont and A.ProfileChangesWindowSkins
		and A.ProfileChangesStyle) then return false end
	local okList, _, profiles = pcall(A.GetProfileList)
	if not okList or type(profiles) ~= "table" then return false end
	local data = profiles[name]
	if type(data) ~= "table" then return false end
	for _, fn in ipairs({ A.ProfileChangesFont, A.ProfileChangesWindowSkins, A.ProfileChangesStyle }) do
		local ok, changes = pcall(fn, data)
		if ok and changes then return true end
	end
	return false
end

-- Set when a switch we made (or saw EllesmereUI make) would have asked for a reload, and cleared by
-- the next load: session state, never saved.
function E.reloadWanted() return E.uiReloadDue and true or false end

-- The backstop for the paths that write EllesmereUI's active profile without going through
-- SwitchProfile -- a rename, a delete falling back, an import. One read a second, on the ticker the
-- engine already runs.
function E.uiPoll()
	local now = E.uiActive()
	if now and lastUIProfile ~= nil and now ~= lastUIProfile then E.uiProfileChanged(now) end
	lastUIProfile = now or lastUIProfile
end

function E.leftCombat()
	E.linkTick()
	if next(blockedIn) then unblock() end
	for slot in pairs(plans) do dirty[slot] = true end
end

function E.bagsChanged()
	bagsDirty = true
	for slot in pairs(plans) do dirty[slot] = true end
	update("bags")
end

local function left(start, duration, now)
	if not start or not duration or start == 0 or duration == 0 then return 0 end
	local l = start + duration - now
	return l > 0 and l or 0
end

-- Seconds left on an item wherever it is: worn, or in a bag the engine has already mapped. Read by
-- Learn.lua, which needs it for an item that has just come off and so is no longer in its slot.
-- Here rather than there because `where` and the two different cooldown calls are this file's
-- business, and a second copy of that knowledge would drift from this one.
function E.itemCooldownLeft(id, now)
	now = now or GetTime()
	if type(id) ~= "number" then return 0 end
	if not itemInfo(id).use then return 0 end
	for _, slot in ipairs(ORDER) do
		if wornId(slot) == id then
			local start, duration = GetInventoryItemCooldown("player", slot)
			return left(start, duration, now)
		end
	end
	if bagsDirty then readBags() end
	local at = where[id]
	if not at then return 0 end
	local b = math.floor(at / 1000)
	local start, duration = C.GetContainerItemCooldown(b, at - b * 1000)
	return left(start, duration, now)
end

-- Returns ready, and when not, the seconds until it is.
local function bagReady(id, at, now)
	if not itemInfo(id).use then return true end
	local b = math.floor(at / 1000)
	local start, duration = C.GetContainerItemCooldown(b, at - b * 1000)
	local l = left(start, duration, now)
	if l <= READY then return true end
	return false, l - READY
end

-- Returns ready, held for the item worn in a slot.
local function wornState(slot, id, now)
	local t = itemInfo(id)
	if not t.use then return true, false end
	local start, duration = GetInventoryItemCooldown("player", slot)
	local cd = left(start, duration, now)
	local held = false
	if cd > 0 then
		if now - start < HOLD_AFTER_USE then
			held = true
		else
			-- auras can be hidden (battlegrounds): a refused read counts as "no buff", never as an error
			local UA = C_UnitAuras
			if UA then
				local ok, aura
				if type(t.spellID) == "number" and UA.GetPlayerAuraBySpellID then
					ok, aura = pcall(UA.GetPlayerAuraBySpellID, t.spellID)
					if ok and aura then held = true end
				end
				if not held and type(t.spell) == "string" and UA.GetAuraDataBySpellName then
					ok, aura = pcall(UA.GetAuraDataBySpellName, "player", t.spell, "HELPFUL")
					if ok and aura then held = true end
				end
			end
		end
	end
	return cd <= READY, held
end

function E.itemName(id)
	local name, link = GetItemInfo(id)
	return link or name or ("item " .. tostring(id))
end

----------------------------------------------------------------------------------------------------
-- Resolution

local recheck = {}  -- [slot] = time to look again (a condition that has not lasted DWELL yet, a pending swap)
E.nextWake = nil

local function later(slot, at)
	if not recheck[slot] or at < recheck[slot] then recheck[slot] = at end
	if not E.nextWake or at < E.nextWake then E.nextWake = at end
end

-- Whether any line of a compiled exception holds this instant: every condition on the line, and any
-- one line is enough. A line with no conditions holds, so a rule with an empty While clause is
-- always on.
local function rawHolds(c)
	for li = 1, c.nl do
		local L = c.lines[li]
		local good = true
		for i = 1, L.n do
			if (active[L.ids[i]] == true) == L.neg[i] then good = false; break end
		end
		if good then return true end
	end
	return false
end

-- Whether a compiled exception holds, counted once its state has lasted DWELL seconds. The debounce
-- is on the rule's own answer, not on each line: moving straight from one line to another (one
-- dungeon to the next) is no change at all and waits for nothing.
local function holds(c, slot, now)
	local raw = rawHolds(c)
	if c.settle then
		-- Brought in by the switch that is happening now: no history, so no dwell. Without this the
		-- character is dressed in the answer the new profile's own exceptions forbid, and corrected a
		-- second later -- every switch, every time.
		c.settle, c.raw, c.since, c.held, c.seen = nil, raw, now, raw, now
		return raw
	end
	if raw ~= c.raw or not c.seen or now - c.seen > DWELL + 1 then c.raw, c.since = raw, now end
	c.seen = now
	if c.raw ~= (c.held or false) then
		if now - c.since >= DWELL then c.held = c.raw else later(slot, c.since + DWELL) end
	end
	return c.held or false
end

local list, banned, inList = {}, {}, {}
-- Which rule put list[k] there, for the entries that came from a rule: the queue's entries have no
-- cause. Kept beside `list` rather than threaded through, so nothing on the hot path changes shape.
-- Read by the undo check ("the player took off what this rule put on") and by /gr why.
local cause = {}
E.candidateCause = cause
local forcing = false  -- "swap now" and its preview: conditions count as they are this moment, and
                       -- nothing about how long they have lasted is touched

local function holdsNow(c)
	return rawHolds(c)
end
local claimed = {}  -- [item id] = slot wearing it or about to, for paired slots
local stuck = {}    -- [slot] = item id last reported as "never worn but nothing to replace it"
local swapPair = {} -- [slot] = item id last reported as "it is on the other slot of the pair"

-- Is this slot set to wear exactly one piece, and is that piece `id`? Read straight off the compiled
-- plan, without running the candidate list, which shares one set of tables with the slot being
-- resolved.
--
-- Exactly one, deliberately: it is the only arrangement where "the two are in each other's slots" is
-- unambiguous. A pair whose slots share a chain of several wants a particular piece first in each,
-- and freezing whatever order the two happen to be in would quietly undo that.
local function wantsOnly(slot, id)
	local p = plans[slot]
	if not p or not id then return false end
	return #p.exc == 0 and #p.queue == 1 and p.queue[1] == id
end

-- Both pieces this profile wants for a pair are on, just in each other's slots. Rings and trinkets
-- count as dressed then: both are usable where they sit and the two slots are interchangeable, so
-- resolve leaves them alone, and the window marks both tiles worn rather than "not here" -- one rule,
-- read from both places, because the narrowing above is easy to get subtly different twice.
-- Returns the other slot of the pair, or nil.
function E.pairDressed(slot)
	local other = PAIR[slot]
	if not other or slot == MAIN or slot == OFF then return nil end
	local mine, theirs = wornId(slot), wornId(other)
	if not mine or not theirs or mine == theirs then return nil end
	if wantsOnly(slot, theirs) and wantsOnly(other, mine) then return other end
	return nil
end

local function candidates(slot, p, now)
	wipe(list); wipe(banned); wipe(inList); wipe(cause)
	local n = 0
	local holds = forcing and holdsNow or holds
	for i = 1, #p.exc do
		local c = p.exc[i]
		if c.never and holds(c, slot, now) then
			banned[c.item] = true
			-- and every other item the same rule names: "never wear any trinket that buffs run
			-- speed" is one rule about several items, not several rules
			if c.items then
				for _, iid in ipairs(c.items) do banned[iid] = true end
			end
		end
	end
	for i = 1, #p.exc do
		local c = p.exc[i]
		if not c.never and holds(c, slot, now) and not banned[c.item] and not inList[c.item] then
			n = n + 1; list[n] = c.item; inList[c.item] = true; cause[n] = c.id
		end
	end
	local pinned = n
	for i = 1, #p.queue do
		local id = p.queue[i]
		if not banned[id] and not inList[id] then n = n + 1; list[n] = id; inList[id] = true end
	end
	-- A slot without a queue goes back to what an exception displaced.
	local rest = db.rest[slot]
	if #p.queue == 0 and rest and not banned[rest] and not inList[rest] then n = n + 1; list[n] = rest end
	return n, pinned
end

-- The last protected call this addon made, with when. `E.busyWith` cannot answer "what was the addon
-- doing" for a blocked action, because the game reports the block as an event, which arrives a frame
-- or more later -- by which time `judge` has finished and set the marker back to idle, so the block
-- would be recorded as "while idle".
E.lastProtected = nil

local function protectedNow(what)
	E.lastProtected = { what = what, at = GetTime(), combat = InCombatLockdown() and true or nil }
end
E.protectedNow = protectedNow

-- Combat, as the game will see it one instruction from now. `InCombatLockdown` is the gate on
-- protected calls, but it goes up a moment after `UnitAffectingCombat` -- so a pull that lands
-- between the check and the call is a block the check said was safe. Treating being in combat at all
-- as busy closes that, at the cost of refusing a swap in the gap, which is the right way round.
local function inCombatNow()
	if InCombatLockdown and InCombatLockdown() then return true end
	local okA, fighting = pcall(UnitAffectingCombat, "player")
	if okA and fighting and not (issecretvalue and issecretvalue(fighting)) then return true end
	return false
end
E.inCombatNow = inCombatNow

local function busy()
	return inCombatNow() or UnitIsDeadOrGhost("player")
		or (UnitCastingInfo and UnitCastingInfo("player")) or (UnitChannelInfo and UnitChannelInfo("player"))
		or (GetCursorInfo and GetCursorInfo()) or (SpellIsTargeting and SpellIsTargeting())
		or (TradeFrame and TradeFrame.IsShown and TradeFrame:IsShown())  -- an equip could pull an item out of the offer
end

-- The addon's own recent swaps, so "the player put back what the addon took off" can be recognised
-- after the fact. `expect` cannot answer it: its entry is consumed the moment the swap is seen
-- (judge), which is always before the player undoes anything. A small ring, newest last.
local SWAPS = 32
local ownSwap = {}
for i = 1, SWAPS do ownSwap[i] = { slot = 0, on = false, off = false, rule = false, at = 0 } end
local ownAt = 0

-- The addon's own swaps newer than `since`, newest first, through `fn(slot, on, off, rule, at)`.
function E.ownSwapsSince(since, fn)
	for k = 0, SWAPS - 1 do
		local w = ownSwap[(ownAt - k - 1) % SWAPS + 1]
		if w.slot == 0 or w.at < since then return end
		fn(w.slot, w.on, w.off, w.rule, w.at)
	end
end

local function equip(slot, id, at, now, worn, pinnedPick, rule)
	local b = math.floor(at / 1000)
	local i = at - b * 1000
	if bagItemId(b, i) ~= id then bagsDirty = true; dirty[slot] = true; return false end
	local lock = C.GetContainerItemInfo and C.GetContainerItemInfo(b, i)
	if (lock and lock.isLocked) or (IsInventoryItemLocked and IsInventoryItemLocked(slot)) then
		later(slot, now + 0.5)
		return false
	end
	E.busyWith = "equipping"
	expect[slot] = expect[slot] or {}
	expect[slot][id] = true
	ownAt = ownAt % SWAPS + 1
	local w = ownSwap[ownAt]
	w.slot, w.on, w.off, w.rule, w.at = slot, id, worn or false, rule or false, now
	if slot == MAIN and itemInfo(id).two and wornId(OFF) then
		expect[OFF] = expect[OFF] or {}
		expect[OFF][0] = true  -- the game puts the off hand in the bags
	end
	if pinnedPick and worn and #plans[slot].queue == 0 and not db.rest[slot] then db.rest[slot] = worn end
	-- Checked again here, immediately before the first protected call. Everything between the gate at
	-- the top of the pass and this line takes time -- reading bags, judging other slots, calling a
	-- hook -- and a pull that lands in that gap is a block the earlier check said was safe.
	--
	-- Refused this way is not a refusal: no back-off, nothing said, nothing marked as having failed.
	-- The slot is simply looked at again when combat ends, which the engine already does.
	if inCombatNow() then
		expect[slot][id] = nil
		if slot == MAIN and expect[OFF] then expect[OFF][0] = nil end
		dirty[slot] = true
		return false
	end
	protectedNow("PickupContainerItem/PickupInventoryItem for " .. SLOT_KEY[slot])
	ClearCursor()
	C.PickupContainerItem(b, i)
	-- If the game blocked the pickup, the item is on the cursor and the equip below would put it
	-- nowhere. Cleared and given up on rather than left there: an item stuck on the cursor stops the
	-- player clicking anything else, which is a far worse thing to leave behind than a missed swap.
	PickupInventoryItem(slot)
	ClearCursor()
	if GetCursorInfo and GetCursorInfo() then
		-- Something is still held: the pair did not complete. Clear it and let the slot be looked at
		-- again rather than carrying on as though the swap had happened.
		ClearCursor()
		expect[slot][id] = nil
		if slot == MAIN and expect[OFF] then expect[OFF][0] = nil end
		dirty[slot] = true
		bagsDirty = true
		return false
	end
	pending[slot], pendingAt[slot] = id, now
	later(slot, now + 2)
	bagsDirty = true
	claimed[id] = slot
	-- Not announced again while it is a retry of an equip the game already refused: the line claims a
	-- swap, and five of them for a swap that never happens is worse than none.
	if not db.quiet and E.say and not fails[id] then
		E.say(SLOT_LABEL[slot] .. ": " .. (worn and E.itemName(worn) or "empty") .. " -> " .. E.itemName(id))
	end
	if E.note then E.note("swap " .. SLOT_KEY[slot] .. ": " .. tostring(worn) .. " -> " .. id) end
	return true
end

local function resolve(slot, now)
	local p = plans[slot]
	if not p then return end
	local worn = wornId(slot)
	local want = pending[slot]
	if want then
		if worn ~= want and now - pendingAt[slot] < 2 then
			later(slot, pendingAt[slot] + 2)
			return
		end
		if worn == want then
			fails[want], blocked[want], blockedIn[want] = nil, nil, nil
		elseif worldAt > pendingAt[slot] - 5 then
			-- Asked for across a loading screen: the client drops every equip made just after arrival
			-- in the world. Not a refusal -- asked again below, nothing counted, nothing said. Bounded:
			-- an ask made 5 s after arrival is judged as usual.
			if E.note then E.note("dropped " .. SLOT_KEY[slot] .. ": " .. tostring(want) .. " (loading screen)") end
			if expect[slot] then expect[slot][want] = nil end
		else
			local n = (fails[want] or 0) + 1
			fails[want] = n
			blocked[want] = now + math.min(RETRY_AFTER * 2 ^ (n - 1), 3600)
			blockedIn[want] = slot
			-- Said once, whatever "Swap messages" is set to (that setting is about swaps, not
			-- failures). The usual cause on a new character is an item the class, level or weapon
			-- skill cannot use -- a one-hander queued for the off hand without dual wield, say.
			if n == 1 and E.say then
				pcall(function()
					E.say(SLOT_LABEL[slot] .. ": " .. E.itemName(want) .. " did not go on. Can this character wear it there? Trying again later.")
				end)
			end
			if E.note then E.note("refused " .. SLOT_KEY[slot] .. ": " .. tostring(want) .. " (attempt " .. n .. ")") end
			-- the swap did not happen: the same item put on by hand later is the player's doing
			if expect[slot] then expect[slot][want] = nil end
		end
		pending[slot] = nil
		if slot == MAIN and expect[OFF] then expect[OFF][0] = nil end
	end
	-- A two-hander leaves no off hand: that slot waits until the main hand is a one-hander again.
	if slot == OFF then
		local main = pending[MAIN] or wornId(MAIN)
		if main and itemInfo(main).two then return end
	end
	local ready, held = true, false
	if worn then ready, held = wornState(slot, worn, now) end
	if held then later(slot, now + 1); return end
	local n, pinned = candidates(slot, p, now)
	for k = 1, n do
		local id = list[k]
		if id == worn then
			if ready then stuck[slot] = nil; return end
		elseif not claimed[id] or claimed[id] == slot or wornId(claimed[id]) == id then
			-- (worn in the other slot of the pair and also in the bags: a second copy, free to use)
			local at = where[id]
			-- Both pieces the profile wants for this pair are already on, just in each other's
			-- slots. For rings and trinkets that is dressed: the two slots are interchangeable and
			-- both pieces are usable where they sit, so swapping them would be churn for nothing and
			-- a message would be noise. The only thing lost is which slot number a trinket sits in,
			-- which matters only to a player who bound the per-slot macro or action-bar button by
			-- position. Not the weapon pair: a one-hander in the off hand is not the same thing as
			-- the same one-hander in the main hand.
			if not at and PAIR[slot] and wornId(PAIR[slot]) == id and E.pairDressed(slot) then
				-- nothing asked for, so nothing refused: no pending swap and no back-off either
				stuck[slot], swapPair[slot] = nil, nil
				return
			end
			if not at and PAIR[slot] and wornId(PAIR[slot]) == id then
				-- Wanted here, worn in the other slot of the pair, and in no bag. Every equip this
				-- addon makes picks the item up from a bag, so it cannot move a piece straight from
				-- one equipped slot to the other: the two have to be exchanged by hand. Reachable
				-- whenever two profiles were recorded with a pair filled the other way round, or a
				-- one-hander is the main hand in one profile and the off hand in another. Said once
				-- per slot and item: left silent, the slots would simply stay wrong.
				if swapPair[slot] ~= id then
					swapPair[slot] = id
					if E.say then
						E.say(("%s: %s is on your %s. Swap the two by hand -- the addon only equips from your bags."):format(
							SLOT_LABEL[slot], E.itemName(id), SLOT_LABEL[PAIR[slot]]))
					end
				end
			elseif swapPair[slot] == id then
				swapPair[slot] = nil
			end
			if at then
				local till = blocked[id] or 0
				if till > now then
					later(slot, till)
				elseif slot == MAIN and itemInfo(id).two and wornId(OFF) and freeSlots() == 0 then
					-- not ready: the off hand has nowhere to go. Looked at again when the bags change.
					if noRoom ~= id then
						noRoom = id
						if E.say then E.say("Main hand: " .. E.itemName(id) .. " is not equipped, there is no free bag slot for the off hand.") end
					end
				else
					local isReady, wait = bagReady(id, at, now)
					if isReady then
						stuck[slot] = nil
						if noRoom == id then noRoom = nil end
						equip(slot, id, at, now, worn, k <= pinned, cause[k])
						return
					end
					later(slot, now + wait + 0.1)  -- no ticker: look again when it comes off cooldown
				end
			end
		end
	end
	-- Never worn, but nothing to put on instead: the item stays, said once (a slot is never emptied).
	if worn and banned[worn] and stuck[slot] ~= worn then
		stuck[slot] = worn
		if E.say then
			E.say(SLOT_LABEL[slot] .. ": " .. E.itemName(worn) .. " is set to never be worn here, but nothing else in the queue is ready, so it stays on.")
		end
	end
end

----------------------------------------------------------------------------------------------------
-- Telling the addon's swaps from the player's

local lastWorn = {}  -- [slot] = item id or false
local changed = {}   -- [slot] = true: changed since the last look
local baseline = false
local baselineAt = 0
local GRACE = 5  -- seconds after login or a loading screen in which worn items may still be arriving
local turnedOff, turnedOffCmd = {}, {}

-- What is worn now is the starting point: nothing before this counts as a change by anyone.
function E.baseline()
	for _, slot in ipairs(ORDER) do lastWorn[slot] = wornId(slot) or false end
	wipe(changed)
	baseline, baselineAt = true, GetTime()
end

function E.equipmentChanged(slot)
	if not baseline or not SLOT_LABEL[slot] then return end
	changed[slot] = true
	if plans[slot] then dirty[slot] = true end
	local other = PAIR[slot]
	if other and plans[other] then dirty[other] = true end
	bagsDirty = true
end

local function wornAnywhere(id)
	for _, slot in ipairs(ORDER) do
		if wornId(slot) == id then return true end
	end
	return false
end

-- What the engine was last doing, for attributing a blocked action to a moment. One string
-- assignment on each path, which is why it is a plain field and not a stack: the question it answers
-- is "what was going on when the game complained", and the last thing is the answer to that.
E.busyWith = "idle"

local function judge()
	if not next(changed) then return end
	E.busyWith = "judging a gear change"
	if bagsDirty then readBags() end
	wipe(turnedOff); wipe(turnedOffCmd)
	for _, slot in ipairs(ORDER) do
		if changed[slot] then
			changed[slot] = nil
			local new, old = wornId(slot) or false, lastWorn[slot]
			lastWorn[slot] = new
			-- Every change is classified here and reported, whatever happens to it below. The
			-- branches further down narrow hard -- the last one needs auto on, a plan for the slot, and
			-- the slot not off -- because its job is deciding whether to stop swapping. A
			-- watcher that read only that branch would never see a swap in a slot with no rules, which
			-- is exactly the slot worth learning from. `kind` says what happened; nothing acts on it.
			local kind
			if new ~= old and GetTime() - baselineAt < GRACE then
				kind = "grace"
			elseif new ~= old then
				if new and expect[slot] and expect[slot][new] then kind = "own"
				elseif not new and expect[slot] and expect[slot][0] then kind = "pair"
				elseif not new and old and not where[old] and not wornAnywhere(old) then kind = "gone"
				else kind = "hand" end
			end
			-- Under pcall: a watcher must not be able to stop the engine judging a slot. A value
			-- this client hides in a battleground can reach a concatenation in Learn.lua and raise
			-- on every change, and the watching is the part nobody needs.
			if kind and E.onEquip then pcall(E.onEquip, slot, new, old, kind) end
			-- One decision, read twice: the branches below switch on `kind` rather than testing the
			-- same things again. Said once because two copies of this would drift -- the watcher would
			-- go on reporting "the player did it" while the engine had decided otherwise, and nothing
			-- would look wrong from either side.
			if kind == "grace" then
				-- gear still loading after login: the starting point, not a change
				expect[slot] = nil  -- or a swap of the addon's own in that time would excuse a later hand equip
			elseif kind then
				if kind == "own" then
					expect[slot][new] = nil  -- the addon's own swap, however late
				elseif kind == "pair" then
					expect[slot][0] = nil  -- the off hand, put away by the addon's two-hander
				elseif kind == "gone" then
					-- gone from the slot and from the bags: used up or taken by the game, not by hand
				elseif db.auto and plans[slot] and not E.offReason(slot, db.active) then
					-- "hand", not true: a slot the player turned off stays off across profiles, but one
					-- an equip by hand turned off comes back when a profile dresses the character,
					-- which is what dressing the whole character has to mean.
					db.manual[slot] = "hand"
					db.rest[slot] = nil
					if expect[slot] then wipe(expect[slot]) end
					pending[slot] = nil
					turnedOff[#turnedOff + 1] = SLOT_LABEL[slot]
					turnedOffCmd[#turnedOffCmd + 1] = "/gr auto " .. SLOT_KEY[slot]
				end
			end
		end
	end
	if #turnedOff > 0 and E.say then
		local one = #turnedOff == 1
		-- Says what undoes it as well as how: an off state from an equip by hand lasts only until a
		-- profile takes over, and recording the profile clears it too -- which matters, because
		-- putting a set on by hand is how it is recorded.
		E.say(("Auto-swap is now off for %s: you equipped %s by hand. Turn it back on with %s, or record it into this profile -- the next profile switch turns %s back on either way."):format(
			table.concat(turnedOff, ", "), one and "it" or "them", table.concat(turnedOffCmd, " and "),
			one and "it" or "them"))
		if E.note then E.note("manual: " .. table.concat(turnedOff, ", ")) end
		if E.onManual then E.onManual() end
	end
	-- After the loop, never inside it. A watcher that wants to know what else was in the
	-- bags has to ask `E.itemsFor`, which re-reads them when they are dirty -- and an equip is
	-- exactly what makes them dirty. Rebuilding `where` halfway through the loop above would leave
	-- the slots judged after it reading a different bag map from the ones judged before.
	if E.afterJudge then pcall(E.afterJudge) end
	E.busyWith = "idle"
end

-- The player's own choice: `true`, which a profile switch leaves alone (E.setManual is what the
-- slot's Auto-swap toggle and `/gr auto <slot>` call).
-- A slot the player has turned off belongs to a profile, so it also applies to rules added to that
-- profile later. `db.manual[slot] == "hand"` stays global and still means an equip by hand, which a
-- profile switch clears.
function E.offSet(name, make)
	local p = db.profiles[name or db.active]
	if not p then return nil end
	if not p.off and make then p.off = {} end
	return p.off
end

-- Why a slot is not swapping, for one profile: "hand" (an equip by hand, cleared by the next profile
-- switch) or "profile" (the player turned it off, and it stays off in this profile only).
function E.offReason(slot, name)
	if db.manual[slot] == "hand" then return "hand" end
	local off = E.offSet(name)
	if off and off[slot] then return "profile" end
	return nil
end

-- `name`: whose. The window turns a slot off in the profile it is showing; the pass honours the one
-- that is applied.
function E.setManual(slot, off, name)
	name = name or viewedName()
	if off then
		local set = E.offSet(name, true)
		if set then set[slot] = true end
	else
		local set = E.offSet(name)
		if set then
			set[slot] = nil
			if next(set) == nil then db.profiles[name].off = nil end
		end
		-- turning a slot on clears an equip by hand too
		if db.manual[slot] == "hand" then db.manual[slot] = nil end
	end
	if plans[slot] then dirty[slot] = true end
end


----------------------------------------------------------------------------------------------------
-- One pass. Core calls this when something is marked or a wake time has come.

-- Who wears what in the paired slots, and what is on its way to a slot.
-- now: given by a real pass, which also forgets swaps nothing will settle; the preview gives none
-- and changes nothing.
local function claim(now)
	wipe(claimed)
	for _, slot in ipairs(ORDER) do
		local id = (PAIR[slot] and wornId(slot))
		if id then claimed[id] = slot end
	end
	for slot, id in pairs(pending) do
		-- A swap asked for a slot that has no plan any more (profile switched, queue cleared), or
		-- by "swap now" for a slot no pass looks at again (auto-swap off): forgotten, or its item
		-- would stay claimed for good and the other slot of the pair could never wear it.
		local gone = not plans[slot]
		local idle = (E.offReason(slot, db.active) or not db.auto) and now and now - pendingAt[slot] >= 2
		if now and (gone or idle) then
			if idle and wornId(slot) ~= id then
				-- it did not go on in two seconds: left alone for a while, as after any refused swap
				-- (not when only the plan went: that swap may still be on its way)
				if expect[slot] then expect[slot][id] = nil end
				local n = (fails[id] or 0) + 1
				fails[id] = n
				blocked[id] = now + math.min(RETRY_AFTER * 2 ^ (n - 1), 3600)
				blockedIn[id] = slot
			end
			-- The plan went while a swap was still on its way: drop the excuse with it, or the same
			-- item put on by hand later, under a profile that does have a plan here, is taken for the
			-- addon's own work and swapped away without the slot going off. Plans appear and
			-- disappear on every profile switch, which is what feeds this branch.
			if gone and expect[slot] then expect[slot][id] = nil end
			pending[slot] = nil
			if slot == MAIN and expect[OFF] then expect[OFF][0] = nil end
		elseif not gone and not idle then
			claimed[id] = slot
		end
	end
end

function E.run(now)
	judge()
	-- Which profile is active is judged like any other context, on every pass that something asked
	-- for, before the slots are looked at.
	if profileDirty or (profileWake and now >= profileWake) then repickProfile(now) end
	if E.nextWake and now >= E.nextWake then
		E.nextWake = nil
		for slot, at in pairs(recheck) do
			if now >= at then
				recheck[slot] = nil
				dirty[slot] = true
			elseif not E.nextWake or at < E.nextWake then
				E.nextWake = at
			end
		end
		-- A profile wake booked for later survives this: clearing E.nextWake here would stop Core's
		-- loop, and the pick that asked for the wake would never be made.
		if profileWake and (not E.nextWake or profileWake < E.nextWake) then E.nextWake = profileWake end
	end
	if not next(dirty) then return end   -- the profile pick above has already had its turn
	if bagsDirty and not InCombatLockdown() then readBags() end  -- also with swapping off: the window reads it
	if not db.auto then claim(now); wipe(dirty); return end
	if busy() then
		-- combat ends with an event (Core marks every slot then); the rest is looked at again shortly
		if not InCombatLockdown() then
			for slot in pairs(dirty) do later(slot, now + 0.5) end
			wipe(dirty)
		end
		return
	end
	if bagsDirty then readBags() end
	claim(now)
	for _, slot in ipairs(ORDER) do
		if dirty[slot] then
			dirty[slot] = nil
			if not E.offReason(slot, db.active) then resolve(slot, now) end
		end
	end
end

----------------------------------------------------------------------------------------------------
-- Swap now (/gr swap, the button on the profile page, the action-bar macro): one pass that also
-- covers slots whose auto-swap is off and runs with automatic swapping off. Nothing is switched
-- back on by it.

local SWAP_BUSY = "Cannot swap now: in combat, dead, casting, trading, or holding something on the cursor."

-- only: one slot, or nil for every slot. Returns true, or false and why nothing happened (and
-- true as a third result when the reason is only that the player is busy).
function E.swapNow(only, now)
	if only and not plans[only] then
		return false, SLOT_LABEL[only] .. " has no queue beyond what it wears and no exceptions, so there is nothing to swap."
	end
	judge()
	if busy() then return false, SWAP_BUSY, true end
	if bagsDirty then readBags() end
	claim(now)
	local did, waiting = false, false
	forcing = true
	for _, slot in ipairs(ORDER) do
		if (not only or slot == only) and plans[slot] then
			local before = pending[slot] and pendingAt[slot]
			local ok, err = pcall(resolve, slot, now)
			if not ok then forcing = false; error(err, 0) end
			if pending[slot] and pendingAt[slot] ~= before then did = true
			elseif pending[slot] then waiting = true end
		end
	end
	forcing = false
	if did then return true end
	return false, waiting and "Waiting for the last swap to finish."
		or "Nothing to swap: what the rules want is already on, or is not ready yet."
end

local function peek(slot, now)
	local p = plans[slot]
	if not p then return end
	local worn = wornId(slot)
	local want = pending[slot]
	if want and worn ~= want and now - pendingAt[slot] < 2 then return end
	-- asked for and not on after two seconds: the game refused it, and a press would pass it over
	local refused = want and worn ~= want and want or nil
	if slot == OFF then
		local main = pending[MAIN] or wornId(MAIN)
		if main and itemInfo(main).two then return end
	end
	local ready, held = true, false
	if worn then ready, held = wornState(slot, worn, now) end
	if held then return end
	local n = candidates(slot, p, now)
	for k = 1, n do
		local id = list[k]
		if id == worn then
			if ready then return end
		elseif id ~= refused and (not claimed[id] or claimed[id] == slot or wornId(claimed[id]) == id) then
			local at = where[id]
			if at and (blocked[id] or 0) <= now
				and not (slot == MAIN and itemInfo(id).two and wornId(OFF) and freeSlots() == 0)
				and bagReady(id, at, now) then
				return id
			end
		end
	end
end

-- What a press of "swap now" would put on first: item id and slot, or nothing. Changes nothing
-- but the reading of the bags, which the next pass would do anyway.
-- A third result, true: it cannot be told right now (busy), which is not the same as nothing to swap.
function E.nextSwap(now)
	if not db then return nil end
	if busy() then return nil, nil, true end
	if bagsDirty then readBags() end
	claim()
	forcing = true
	local found, at
	for _, slot in ipairs(ORDER) do
		local ok, id = pcall(peek, slot, now)
		if ok and id then found, at = id, slot; break end
	end
	forcing = false
	return found, at
end

-- Something for a pass to do. `profileDirty` counts too: which profile is in use is judged in the
-- pass, and a character with nothing queued at all must still be able to change profile --
-- otherwise the clause would only ever be re-judged when some slot happened to need a look.
function E.pending()
	return profileDirty or next(dirty) ~= nil or next(changed) ~= nil
end

function E.markAll()
	for slot in pairs(plans) do dirty[slot] = true end
end

----------------------------------------------------------------------------------------------------
-- Editing. Each of these ends with a compile.

-- name: another profile than the active one (the import uses it).
function E.setQueue(slot, ids, name)
	local s = slotData(name and db.profiles[name] or viewed(), slot, true)
	s.queue = ids
	E.compile()
end

----------------------------------------------------------------------------------------------------
-- A profile as a whole outfit
--
-- A one-item queue means "wear this in this profile": a passive item is always ready, and a profile
-- switch compiles a plan for every slot that has a queue. Recording an outfit fills every slot's
-- queue at once, without naming each item.

-- Record a slot -> item map into the active profile's queues. A slot the map says nothing about is
-- left alone: an empty shirt slot means "nothing to wear here", not "wear nothing".
--
-- The recorded piece goes to the front of the slot's queue. A piece already in the queue moves there
-- rather than being duplicated, everything else keeps its order behind it, and nothing is dropped.
--
-- Returns how many slots changed, how many were already right, and how many were left with an
-- always-ready piece in front of other items.
function E.dressFrom(map)
	if type(map) ~= "table" then return 0, 0 end
	local changed, same, unreachable = 0, 0, 0
	for _, slot in ipairs(ORDER) do
		local id = map[slot]
		if type(id) == "number" and id > 0 then
			local s = slotData(viewed(), slot, true)
			local kept = { id }
			for _, q in ipairs(s.queue) do
				if q ~= id then kept[#kept + 1] = q end
			end
			-- a passive item at the front makes everything behind it unreachable: counted, not refused
			if #kept > 1 and E.alwaysReady(id) then unreachable = unreachable + 1 end
			local differs = #kept ~= #s.queue
			if not differs then
				for i = 1, #kept do
					if kept[i] ~= s.queue[i] then differs = true; break end
				end
			end
			if differs then
				s.queue = kept
				changed = changed + 1
			else
				same = same + 1
			end
			-- Recording is the player saying what this profile wears here, so a slot an equip by hand
			-- turned off is swapping again: putting the set on by hand is how it is recorded.
			-- Only when the profile being recorded into is the one in use: recording into another
			-- profile says nothing about what to wear right now, and clearing the flags there would
			-- turn slots back on under a profile the player never touched.
			if db.manual[slot] == "hand" and viewedName() == db.active then db.manual[slot] = nil end
		end
	end
	if changed > 0 then E.compile() end
	return changed, same, unreachable
end

-- What the character wears now, as such a map. Every managed slot, the shirt and the tabard
-- included.
function E.wornMap()
	local map = {}
	for _, slot in ipairs(ORDER) do
		local id = wornId(slot)
		if type(id) == "number" and id > 0 then map[slot] = id end
	end
	return map
end

-- The game's own saved outfits, when this client has them: { { id, name }, ... }, or nil. Every call
-- is protected, the way other addons reaching this API guard it.
function E.equipmentSets()
	local ES = C_EquipmentSet
	if type(ES) ~= "table" or not (ES.GetEquipmentSetIDs and ES.GetEquipmentSetInfo and ES.GetItemIDs) then return nil end
	local ok, ids = pcall(ES.GetEquipmentSetIDs)
	if not ok or type(ids) ~= "table" then return nil end
	local out = {}
	for _, id in ipairs(ids) do
		local ok2, name = pcall(ES.GetEquipmentSetInfo, id)
		if ok2 and type(name) == "string" and name ~= "" then out[#out + 1] = { id = id, name = name } end
	end
	return out
end

-- One set's items as a slot -> item map, or nil when it cannot be read. The game keys the table by
-- inventory slot; a key that is not one of the managed slots is skipped, and 0 is a slot the set
-- leaves alone. Item ids only, as everywhere else here.
function E.setItems(setID)
	local ES = C_EquipmentSet
	if type(ES) ~= "table" or not ES.GetItemIDs then return nil end
	local ok, ids = pcall(ES.GetItemIDs, setID)
	if not ok or type(ids) ~= "table" then return nil end
	local map, n = {}, 0
	for slot, id in pairs(ids) do
		-- > 1, not > 0: nil is this client's documented marker for a slot a set ignores, but other
		-- addons treat 0, 1 and -1 all as "no location", and an id of 1 would be written into a
		-- queue as an item that is in no bag, so the slot would silently never swap and there is no
		-- undo from the menu. No real item has an id that low.
		if type(slot) == "number" and SLOT_KEY[slot] and type(id) == "number" and id > 1 then
			map[slot] = id
			n = n + 1
		end
	end
	if n == 0 then return nil end
	return map
end




-- Every item a never-worn rule names, in order. `item` stays as items[1] so a build that knows only
-- the single field still bans the first of them, the way `when` mirrors groups[1]. A goes-first rule
-- names one item: putting several items at the front of a queue would be a second ordering question,
-- so several items are only offered under Never worn.
function E.itemsOf(e)
	if type(e) ~= "table" then return EMPTY_WHEN end
	if e.action == "never" and type(e.items) == "table" and #e.items > 0 then return e.items end
	if type(e.item) == "number" then return { e.item } end
	return EMPTY_WHEN
end

-- Write the list, keeping the mirror in step. Anything that is not a number is left out and the same
-- item twice is kept once. Whether an item fits the slot is not asked here, for the same reason
-- addException does not ask it: this is the data layer, reached from chat and from import as well as
-- from the editor, and the editor already refuses an item that does not fit at all three of its
-- entry points -- the picker is filtered to the slot, typing searches only what fits, and a drop is
-- checked before it is taken.
function E.setExcItems(e, items)
	local out, seen = {}, {}
	for _, id in ipairs(type(items) == "table" and items or {}) do
		if type(id) == "number" and id > 0 and not seen[id] then
			out[#out + 1] = id; seen[id] = true
		end
	end
	if #out == 0 then return false end
	e.items = (e.action == "never" and #out > 1) and out or nil
	e.item = out[1]
	return true
end

-- when: one list of conditions { { id = "mounted", neg = false }, ... }, or a list of such lines
-- (any one line is enough). action: "first" or "never".
-- `item`: one id, or a list of them for a never-worn rule.
-- `forName`: the profile the rule belongs to, when it is not the one being viewed. The import uses
-- it to give every profile its own copy.
function E.addException(slot, when, action, item, forName)
	local list = type(item) == "table" and item or nil
	if list then item = list[1] end
	local id = db.nextId
	db.nextId = id + 1
	local owner = (type(forName) == "string" and db.profiles[forName]) and forName or viewedName()
	local e = { id = id, slot = slot, action = action, item = item, on = true, owner = owner }
	if list then E.setExcItems(e, list) end
	setGroups(e, copyGroups(when))
	db.exceptions[id] = e
	local s = slotData(db.profiles[owner] or viewed(), slot, true)
	s.exc[#s.exc + 1] = id
	E.compile()
	return id
end

function E.removeException(id)
	if not db.exceptions[id] then return false end
	db.exceptions[id] = nil
	for _, p in pairs(db.profiles) do
		for _, s in pairs(p.slots) do
			for i = #s.exc, 1, -1 do
				if s.exc[i] == id then table.remove(s.exc, i) end
			end
		end
	end
	E.compile()
	return true
end

function E.setExceptionOn(id, on)
	local e = db.exceptions[id]
	if not e then return false end
	e.on = on and true or false
	E.compile()
	return true
end

-- Change an exception in place (the window's editor).
-- `item`: one id, or a list of them for a never-worn rule.
function E.updateException(id, when, action, item)
	local e = db.exceptions[id]
	if not e then return false end
	local list = type(item) == "table" and item or nil
	if list then item = list[1] end
	local groups = copyGroups(when)
	setGroups(e, groups)
	e.action, e.item = action, item
	-- the list goes with the action: Goes first names one item, so switching to it drops the rest
	e.items = nil
	if list and action == "never" then E.setExcItems(e, list) end
	E.compile()
	return true
end

-- Whether profiles switch by themselves. Stored as nil when on, so a settings file that has never
-- held the field needs no migration, and every reader asks `~= false`.
function E.profileAuto() return db.profileAuto ~= false end

-- Turn it on or off. Turning it on judges the contexts again at once (with the usual dwell), so the
-- profile in use may change; turning it off holds whatever is in use now.
function E.setProfileAuto(on)
	local was = db.profileAuto ~= false
	-- Written as nil when on, so a settings file that has never held the field reads the same as one
	-- that has never been touched. Spelled out: `on and nil or false` is always false in Lua.
	if on then db.profileAuto = nil else db.profileAuto = false end
	if on and not was then
		local before = db.active
		profileDirty = true
		repickProfile(GetTime and GetTime() or 0)   -- judge the contexts now, and say what it meant
		if ns.arm then ns.arm() end
		return true, db.active ~= before and db.active or nil
	end
	return true
end

-- Picking a profile moves the view and nothing else, whatever the trigger setting says: browsing and
-- editing another profile must not dress the character.
function E.setProfile(name)
	return E.setView(name)
end

-- Use this profile: the player's own switch, by the same path a trigger takes. It holds until some
-- clause's line rises, and a context the player is already in never rises again, so picking a
-- profile by hand inside a battleground is not undone a second later.
function E.useProfile(name)
	if not db.profiles[name] then return false end
	E.setView(name)
	if name == db.active then return true end
	becomeActive(name, nil)
	return true
end

function E.newProfile(name)
	if name == "" or db.profiles[name] then return false end
	db.profiles[name] = { slots = {}, triggers = {} }
	db.order[#db.order + 1] = name
	E.compile()  -- so the new profile's While clause is compiled with the rest
	return true
end

-- A new profile with the queues, exceptions and While clause of `from`. The clause is copied too:
-- without it the copy would have no clause at all, which is a profile that never becomes active by
-- itself. Two profiles with the same clause mean the first in the list wins, which is visible on
-- the panel.
function E.copyProfile(from, name)
	local src = db.profiles[from]
	if not src or name == "" or db.profiles[name] then return false end
	local p = { slots = {}, triggers = {} }
	if type(src.off) == "table" then
		p.off = {}
		for slot in pairs(src.off) do p.off[slot] = true end
	end
	setGroups(p, copyGroups(E.linesOf(src)))
	for slot, s in pairs(src.slots) do
		local q, exc = {}, {}
		for i, id in ipairs(s.queue) do q[i] = id end
		for _, id in ipairs(s.exc) do
			local e = db.exceptions[id]
			if e then
				local new = db.nextId
				db.nextId = new + 1
				local ne = { id = new, slot = e.slot, action = e.action, item = e.item,
					on = e.on, owner = name }
				-- every item a never-worn rule names, not only the first
				if type(e.items) == "table" and #e.items > 1 then
					ne.items = {}
					for k, iid in ipairs(e.items) do ne.items[k] = iid end
				end
				setGroups(ne, copyGroups(E.linesOf(e)))  -- every line of the While clause, not only the first
				db.exceptions[new] = ne
				exc[#exc + 1] = new
			end
		end
		p.slots[slot] = { queue = q, exc = exc }
	end
	db.profiles[name] = p
	db.order[#db.order + 1] = name
	E.compile()
	return true
end

-- Profile clipboard, for the copy and paste entries on a profile name's right-click menu. The copy
-- is deep and taken at copy time, so editing the source afterwards changes nothing about what a
-- later paste writes.
-- It lives for the session only -- it is never saved -- and it is a different thing from the
-- exception "Copy context" clipboard, which holds While lines rather than a whole profile.
function E.copyProfileToClip(name)
	local src = db.profiles[name]
	if not src then return false end
	local clip = { from = name, slots = {} }
	if type(src.off) == "table" then
		clip.off = {}
		for slot in pairs(src.off) do clip.off[slot] = true end
	end
	for slot, s in pairs(src.slots or {}) do
		local q, exc = {}, {}
		for i, id in ipairs(s.queue or {}) do q[i] = id end
		for _, id in ipairs(s.exc or {}) do
			local e = db.exceptions[id]
			-- every rule a profile lists is its own, so every one is taken
			if e then
				local ne = { slot = e.slot, action = e.action, item = e.item, on = e.on }
				if type(e.items) == "table" and #e.items > 1 then
					ne.items = {}
					for k, iid in ipairs(e.items) do ne.items[k] = iid end
				end
				ne.groups = copyGroups(E.linesOf(e))   -- detached: never a pointer into db.exceptions
				exc[#exc + 1] = ne
			end
		end
		clip.slots[slot] = { queue = q, exc = exc }
	end
	E.profClip = clip
	return true
end

function E.profileClip() return E.profClip end

-- Replaces the queues, the exceptions the profile owns, and its off set. It keeps its name, its
-- While clause and its links: two profiles with the same trigger, or linked to the same talent group
-- or UI profile, would fight over which one applies.
function E.pasteProfile(name)
	local clip, p = E.profClip, db.profiles[name]
	if not clip or not p then return false end
	for _, s in pairs(p.slots or {}) do
		for _, id in ipairs(s.exc or {}) do
			local e = db.exceptions[id]
			if e and e.owner == name then db.exceptions[id] = nil end
		end
	end
	local slots = {}
	for slot, s in pairs(clip.slots) do
		local q, exc = {}, {}
		for i, id in ipairs(s.queue) do q[i] = id end
		for _, src in ipairs(s.exc) do
			local new = db.nextId
			db.nextId = new + 1
			local ne = { id = new, slot = src.slot, action = src.action, item = src.item,
				on = src.on, owner = name }
			if type(src.items) == "table" then
				ne.items = {}
				for k, iid in ipairs(src.items) do ne.items[k] = iid end
			end
			setGroups(ne, copyGroups(src.groups))
			db.exceptions[new] = ne
			exc[#exc + 1] = new
		end
		slots[slot] = { queue = q, exc = exc }
	end
	-- a paste replaces everything the profile had
	p.slots = slots
	if clip.off then
		p.off = {}
		for slot in pairs(clip.off) do p.off[slot] = true end
	else
		p.off = nil
	end
	E.compile()
	return true
end

function E.renameProfile(old, name)
	local p = db.profiles[old]
	if not p or name == "" or db.profiles[name] then return false end
	db.profiles[name], db.profiles[old] = p, nil
	profState[name], profState[old] = profState[old], nil  -- or the renamed one serves its dwell again
	for i, n in ipairs(db.order) do
		if n == old then db.order[i] = name end
	end
	for _, e in pairs(db.exceptions) do
		if e.owner == old then e.owner = name end
	end
	if db.active == old then db.active = name end
	if db.viewed == old then db.viewed = name end
	E.compile()
	return true
end

-- Move a profile one place up or down `db.order`. Order decides between clauses that rise together,
-- so it needs a lever. Returns true when the list changed, and the name of the profile now in use
-- when the move changed it.
function E.moveProfile(name, delta)
	if not db.profiles[name] or (delta ~= 1 and delta ~= -1) then return false end
	local at
	for i, n in ipairs(db.order) do
		if n == name then at = i; break end
	end
	local to = at and at + delta
	if not at or not to or to < 1 or to > #db.order then return false end
	db.order[at], db.order[to] = db.order[to], db.order[at]
	-- The pick is read from this list, so it is made again here and now: the caller wants to tell the
	-- player what the move meant, and that answer cannot wait for a later pass without being pinned to
	-- a switch that had nothing to do with the move. Returns the profile now in use when it changed.
	local was = db.active
	profileDirty = true
	repickProfile(GetTime and GetTime() or 0)
	if ns.arm then ns.arm() end
	return true, db.active ~= was and db.active or nil
end

-- Refused for the last profile. Its own exceptions go with it; the active profile falls back to
-- the first one left.
function E.deleteProfile(name)
	if not db.profiles[name] or #db.order < 2 then return false end
	for id, e in pairs(db.exceptions) do
		if e.owner == name then db.exceptions[id] = nil end
	end
	db.profiles[name] = nil
	for i = #db.order, 1, -1 do
		if db.order[i] == name then table.remove(db.order, i) end
	end
	if db.active == name then
		db.active = db.order[1]
		db.switched = { at = time and time() or 0 }
		wokeProfile()   -- the profile that is left over dresses the character, as any other switch does
	end
	if db.viewed == name or not db.profiles[db.viewed] then db.viewed = db.active end
	E.compile()
	return true
end

----------------------------------------------------------------------------------------------------
-- For the window

-- Whether the conditions of an exception of the active profile hold right now. Read straight from
-- the contexts (not the settled state the swaps use, which stands still in combat and while a
-- slot is off), so what the window shows is always current.
function E.isHeld(id)
	local c = compiled[id]
	if not c then
		local e = db.exceptions[id]
		if not e then return false end
		c = loose[id]
		if not c then
			c = { lines = {}, nl = 0 }
			for _, when in ipairs(E.linesOf(e)) do
				local L = { n = #when, ids = {}, neg = {} }
				for i, w in ipairs(when) do L.ids[i], L.neg[i] = w.id, w.neg and true or false end
				c.nl = c.nl + 1; c.lines[c.nl] = L
			end
			if c.nl == 0 then c.lines[1], c.nl = { n = 0, ids = {}, neg = {} }, 1 end
			loose[id] = c
		end
	end
	return rawHolds(c)
end

-- Whether a profile's While clause holds right now, and which line of it. Read straight
-- from the contexts, like E.isHeld above and for the same reason: what the window shows is always
-- current, where the pick works from the settled answer a dwell has let through.
function E.profileHolds(name)
	local c = profState[name]
	if not c then return false end
	for li = 1, c.nl do
		local L = c.lines[li]
		local good = true
		for i = 1, L.n do
			if (active[L.ids[i]] == true) == L.neg[i] then good = false; break end
		end
		if good then return true, li end
	end
	return false
end

-- Seconds until an item counts as ready (0: ready or passive); nil when it is neither worn in
-- `slot` nor in the bags as last read (the bags are not read again here: this runs while painting).
function E.waitOf(id, slot)
	local isWorn = slot and wornId(slot) == id
	if not isWorn and not where[id] then return nil end
	if not itemInfo(id).use then return 0 end
	local now = GetTime()
	local start, duration
	if isWorn then
		start, duration = GetInventoryItemCooldown("player", slot)
	else
		local at = where[id]
		local b = math.floor(at / 1000)
		start, duration = C.GetContainerItemCooldown(b, at - b * 1000)
	end
	local l = left(start, duration, now) - READY
	return l > 0 and l or 0
end

-- Read-only, for the window.

-- Whether the item has no use effect at all, so it is ready whatever its cooldown says. The game
-- names a use effect through C_Item.GetItemSpell; it also names none for an item it has not loaded
-- yet, so an item that is not known is not called passive (itemInfo keeps `use` true and asks the
-- game to load it). E.itemPending tells the caller it is still waiting.
function E.alwaysReady(id)
	if unknown[id] then return false end
	return not itemInfo(id).use
end

-- What the slot would wear from, right now and in order: the exceptions that hold (never-rules
-- already removed), then the queue, then what an exception displaced. The window dims a tile that
-- can never be reached, and this is the list that decides it, not the saved queue.
--
-- Read-only. The dwell path (`holds`) remembers when a condition last changed and asks for
-- a wake-up; painting the window must do neither, so this takes the same "as it is this moment"
-- route as the swap-now preview, saving and putting back the flag. The bags are not read again
-- either: this runs while painting, like E.waitOf.
--
-- Returns the ids in order, and a set of the ones the engine could actually put on right now: in
-- the bags (or already worn), not claimed by the paired slot, not blocked. Without that second
-- answer the window and the engine disagree about which item stops the queue.
function E.liveQueue(slot, now)
	local p = plans[slot]
	if not p then return {}, {} end
	now = now or GetTime()
	local was = forcing
	forcing = true
	local ok, n, pinned = pcall(candidates, slot, p, now)
	forcing = was
	if not ok then return {}, {}, 0 end
	local worn = wornId(slot)
	local out, usable = {}, {}
	for i = 1, n do
		local id = list[i]
		out[i] = id
		if id == worn then
			usable[id] = true
		elseif (not claimed[id] or claimed[id] == slot or wornId(claimed[id]) == id)
			and where[id] and (blocked[id] or 0) <= now
			and not (slot == MAIN and itemInfo(id).two and wornId(OFF) and freeSlots() == 0) then
			usable[id] = true
		end
	end
	return out, usable, pinned or 0  -- the first `pinned` are put there by exceptions, not by the queue
end

local FITS = { INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_CLOAK = { 15 },
	INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 }, INVTYPE_WAIST = { 6 },
	INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 }, INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 },
	INVTYPE_WEAPON = { 16, 17 }, INVTYPE_2HWEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 },
	INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_SHIELD = { 17 }, INVTYPE_HOLDABLE = { 17 },
	INVTYPE_RANGED = { 18 }, INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_THROWN = { 18 }, INVTYPE_RELIC = { 18 },
	INVTYPE_BODY = { 4 }, INVTYPE_TABARD = { 19 } }

-- Whether an item can go in a slot, by its equip type. An equip type not listed above, or an item
-- the game has no data for yet, is refused; whether the character can use it (class, level, dual
-- wield) is not asked here -- the game has the last word when it is equipped, and resolve() says so.
function E.fits(id, slot)
	local loc
	if GetItemInfoInstant then loc = select(4, GetItemInfoInstant(id)) end
	if not loc or loc == "" then return GetItemInfoInstant == nil end
	local slots = FITS[loc]
	if not slots then return false end
	for i = 1, #slots do
		if slots[i] == slot then return true end
	end
	return false
end

-- Every item worn or in the bags that fits the slot, worn first. For the "add to queue" picker.
function E.itemsFor(slot)
	if bagsDirty then readBags() end
	local out, seen = {}, {}
	local worn = wornId(slot)
	if worn then out[1] = worn; seen[worn] = true end
	local ids = {}
	for id in pairs(where) do
		if not seen[id] and E.fits(id, slot) then ids[#ids + 1] = id end
	end
	table.sort(ids)
	for _, id in ipairs(ids) do out[#out + 1] = id end
	return out
end

-- The order of a slot's exceptions in `name`, or in the viewed profile. The window builds the list
-- it passes from E.exceptionsOf(slot, E.viewed()), so writing it back to the active profile would
-- reorder a list nobody is looking at and leave the active profile's own exceptions listed by no
-- profile at all.
function E.setExceptionOrder(slot, ids, name)
	local which = (name and db.profiles[name]) or viewed() or profile()
	local s = slotData(which, slot, true)
	s.exc = ids
	E.compile()
end
