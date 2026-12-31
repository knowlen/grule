-- Local learning. It records what the character's situation looked like and which gear changes the
-- player made by hand, scores how rare each condition is, and offers suggestions in the exception
-- editor. It never equips anything, and nothing it records is sent anywhere: everything stays in
-- this character's saved settings.
--
-- Commands: `/gr learn` (status; also `reset`, `off`, `on`), `/gr why` for what the scorer makes of
-- this moment, `/gr why <item id or link>` for what the addon thinks an item is for.
--
-- Everything here is per character, bounded, and written to disk, so every structure has a hard cap
-- and a fixed encoding rather than a shape that grows with how long someone plays.
--
-- Condition ids are strings ("zone:zaetar's grave", "level>47"), and a saved file holding a few
-- hundred snapshots and a few hundred swap events as strings is bigger than the entire settings file
-- next to it. They are interned once per character into a dictionary and stored as integers. The
-- snapshots and the swap log share that dictionary: the item scorer compares "these conditions
-- preceded this swap" against "how often these conditions held without a swap", and two encodings
-- would make that comparison quietly meaningless.

local ADDON, ns = ...

local L = {}
ns.learn = L

local E = ns.E
local wipe = wipe or function(t) for k in pairs(t) do t[k] = nil end return t end

-- How many distinct condition ids one character's dictionary holds. The fixed catalogue is well
-- under a hundred; the rest are the open-ended ones (`zone:`, `sub:`, `inst:`, `name:`, `recent:`,
-- `level>`/`level<`), which grow with where someone goes and what they target. 512 is a few times
-- what a character reaches in practice, and the count is reported by `/gr learn` so it can be looked
-- at rather than guessed about.
local DICT_MAX = 512
-- Here with the other caps, not beside the code that fills it: `L.init` validates every store and so
-- reads them all, and a cap declared further down the file reads there as a nil global -- the file
-- still compiles and it fails only when someone reloads.
local CHOICE_MAX = 200
local PRESS_MAX = 200
local EMPTY = {}

-- No single open-ended family may starve the rest. `READ.target` records a `name:` id for every mob
-- targeted, so without a budget a few hours of play fills the dictionary with mob names and then
-- refuses the next zone -- the ids that matter lose to the ids that do not, silently and for good.
-- A family's budget is spent on the first ids seen, which is arbitrary but bounded; what it protects
-- is that every other family still has room. The fixed catalogue ids have no prefix and no budget.
local FAMILY_MAX = { name = 64, recent = 32, zone = 96, sub = 96, inst = 48, level = 64, type = 32 }
local family = {}       -- [prefix] = how many are held

local db                 -- GruleCharDB.learn
local byId = {}          -- [condition id] = index, rebuilt from the saved dictionary on load

----------------------------------------------------------------------------------------------------
-- Containment
--
-- Learning watches; it must never be able to stop the addon working. Every entry point runs under
-- pcall, and the first error switches learning off for the session and records what happened. Off
-- rather than retried, because a hot-path error repeats as fast as the game fires events, and a
-- hundred identical messages tell nobody anything the first one did not. The engine calls these
-- hooks under its own pcall as well; two layers, because the one thing that must not happen is an
-- error from here surfacing as an error from the addon.

local FAIL_MAX = 8        -- distinct failures kept in the saved log

-- A value the game may be hiding. `readable` is the engine's guard and it is necessary but not
-- sufficient: `issecretvalue` may not exist on this client at all, in which case it answers "yes,
-- readable" for everything, and a hidden value then reaches whatever is done with it next. So the
-- type is checked too, always, before the value is used for anything -- arithmetic, comparison,
-- concatenation, tostring, or as a table key. A value that fails either test is not a reading.
local function safe(v, want)
	if v == nil then return nil end
	if issecretvalue and issecretvalue(v) then return nil end
	if type(v) ~= want then return nil end
	return v
end
L.safe = safe

-- Reads a value from the game and gives back only what can be used. Anything thrown, hidden or of
-- the wrong type comes back as nil, which every caller here treats as "not readable now".
local function readGame(want, fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, v = pcall(fn, ...)
	if not ok then return nil end
	return safe(v, want)
end
L.readGame = readGame

local failedThisSession = false

local function fail(hook, err)
	-- Off first, before anything that could itself fail: whatever else happens, the next event must
	-- not run this code again.
	if db then db.off = true end
	local text = tostring(err or "?")
	if db and type(db.fails) == "table" then
		-- Deduplicated with a count: the same error on a hot path is one fact, not four hundred.
		for _, f2 in ipairs(db.fails) do
			if f2.hook == hook and f2.err == text then
				f2.n = (f2.n or 1) + 1
				return
			end
		end
		if #db.fails < FAIL_MAX then
			local where = "?"
			local okW, w = pcall(function()
				local a = E.active
				return (a.battleground and "battleground") or (a.arena and "arena") or (a.dungeon and "dungeon")
					or (a.raid and "raid") or (a.world and "world") or "?"
			end)
			if okW and type(w) == "string" then where = w end
			db.fails[#db.fails + 1] = {
				hook = hook, err = text, n = 1, where = where,
				combat = (InCombatLockdown and InCombatLockdown()) and true or nil,
				when = (date and date("%Y-%m-%d %H:%M:%S")) or nil,
				trace = (debugstack and debugstack(2, 6, 0)) or nil,
			}
		end
	end
	if not failedThisSession then
		failedThisSession = true
		if E.say then
			pcall(E.say, "learning hit an error and has switched itself off. /gr learn status has the detail.")
		end
	end
end
L.fail = fail

-- Wraps one entry point. Nothing learning does is worth an error in the addon, so everything it does
-- is behind this.
-- The wrapped function is looked up by name when it is called, not captured when the wrapper is
-- made. `L.init` runs above most of the definitions in this file, so capturing would wrap nil for
-- anything defined below it -- and calling that lands in the error handler, which switches learning
-- off on the first event.
local function guarded(hook)
	return function(...)
		if not db or db.off then return end
		local fn = L[hook .. "Raw"]
		if type(fn) ~= "function" then return end
		local ok, err = pcall(fn, ...)
		if not ok then fail(hook, err) end
	end
end


-- The dictionary is the one part of this that cannot be thrown away and rebuilt: an index stored in
-- a snapshot means nothing without it. So it is validated strictly on load, and if it cannot be
-- trusted every snapshot and event that refers to it goes too. Dropping the data is right --
-- keeping samples whose conditions have been silently renumbered would teach the model nonsense,
-- which is worse than teaching it nothing.
local function readDict()
	wipe(byId); wipe(family)
	local d = db.dict
	-- Nothing stored yet is not damage: a new character has nothing to distrust. The answer is false
	-- only when something had to be thrown away, which is the one case worth reporting.
	if d == nil then db.dict, db.full = {}, nil; return true end
	if type(d) ~= "table" then db.dict, db.full = {}, nil; return false end
	local keep = true
	for i = 1, #d do
		local id = d[i]
		if type(id) ~= "string" or id == "" or byId[id] then keep = false; break end
		byId[id] = i
		local p2 = id:match("^(%a+)[:<>]")
		if p2 then family[p2] = (family[p2] or 0) + 1 end
	end
	if not keep or #d > DICT_MAX then
		wipe(byId)
		db.dict, db.full = {}, nil
		return false
	end
	return true
end

-- The index for a condition id, adding it if there is room. Returns nil when the dictionary is
-- full, and the caller records that the sample is incomplete rather than storing a wrong id: a
-- missing condition must never read as a condition that did not hold.
function L.idx(id)
	-- Used as a table key below, so it is checked for being hidden as well as for being a string:
	-- a hidden value cannot be a key on this client and would raise here rather than at its source.
	if not safe(id, "string") or id == "" then return nil end
	local at = byId[id]
	if at then return at end
	local d = db.dict
	if #d >= DICT_MAX then
		db.full = (db.full or 0) + 1
		return nil
	end
	local p2 = id:match("^(%a+)[:<>]")
	local budget = p2 and FAMILY_MAX[p2]
	if budget and (family[p2] or 0) >= budget then
		db.full = (db.full or 0) + 1
		return nil
	end
	if p2 then family[p2] = (family[p2] or 0) + 1 end
	d[#d + 1] = id
	at = #d
	byId[id] = at
	return at
end

function L.idOf(i)
	local d = db.dict
	return (type(i) == "number" and d[i]) or nil
end

-- What the dictionary costs on disk, counted the way the game writes it: each entry as a quoted
-- string plus its separator. Reported by `/gr learn` rather than estimated anywhere.
function L.dictBytes()
	local d, total = db.dict, 0
	for i = 1, #d do total = total + #d[i] + 6 end
	return total
end

----------------------------------------------------------------------------------------------------
-- The state vector
--
-- What the state vector leaves out is the design. A mob's name and the "mostly beasts lately" ids
-- are left out: a name is the most over-specific feature available, it is exactly what a model
-- overfits to, and the client hides it inside instances (CON-027), so it is present outdoors and
-- absent in a dungeon for reasons that have nothing to do with how anyone plays. The exact `level:N`
-- ids are left out for the same reason, replaced by where the target sits relative to the player,
-- which is the thing a player is actually reacting to. Swap events keep all of it: there, it is
-- evidence about one moment rather than a feature to generalise from.

local SKIP_FAMILY = { name = true, recent = true, level = true }

-- Target level against the player's. A fixed, tiny set -- no numbers, so no family to budget.
local function levelBucket()
	local lv = readGame("number", E.targetLevel)
	if lv == nil then
		-- No target, or a level this client will not give. The two are different and only the first
		-- is a fact: if there is a target and its level is hidden, nothing is recorded about it.
		local has = readGame("boolean", UnitExists, "target")
		if has == nil or has == false then return "tl:none" end
		return nil
	end
	if lv < 0 then return "tl:skull" end
	local mine = readGame("number", UnitLevel, "player")
	if not mine or mine <= 0 then return nil end
	local d = lv - mine
	if d <= -6 then return "tl:much lower" end
	if d <= -3 then return "tl:lower" end
	if d <= 2 then return "tl:same" end
	return "tl:higher"
end

-- Which variables the game would not answer, so a snapshot never records "not a beast" as a fact
-- when the truth is that the client was withholding it. `E.active` cannot carry this: it holds the
-- ids that hold, and absence there means either false or unreadable with no way to tell them apart.
local function unknowns(out)
	local known = E.knownVar
	local n = 0
	for var in pairs(E.curVar) do
		if not known[var] then n = n + 1; out[n] = var end
	end
	for k = #out, n + 1, -1 do out[k] = nil end
	table.sort(out)
	return n
end
L.unknownsInto = unknowns

-- The state as dictionary indexes, sorted, so two readings of the same state are the same list and
-- can be compared as one string. Returns the count, and how many ids had to be left out because the
-- dictionary was full -- a sample that is missing conditions says so rather than passing as
-- complete.
function L.stateInto(out)
	local n, lost = 0, 0
	for id in pairs(E.active) do
		local fam = id:match("^(%a+)[:<>]")
		if not (fam and SKIP_FAMILY[fam]) then
			local i = L.idx(id)
			if i then n = n + 1; out[n] = i else lost = lost + 1 end
		end
	end
	local b = levelBucket()
	if b then
		local i = L.idx(b)
		if i then n = n + 1; out[n] = i else lost = lost + 1 end
	end
	for k = #out, n + 1, -1 do out[k] = nil end
	table.sort(out)
	return n, lost
end

function L.counts()
	return #db.dict, db.full or 0, DICT_MAX
end

----------------------------------------------------------------------------------------------------
-- The reservoir: what this character's situation usually looks like
--
-- Sampling is weighted by time, not one per change, and that choice decides whether the scorer can
-- work at all. Rarity there is "the share of time this condition holds", so the sample has to be a
-- fair picture of time. One sample per change would make a condition that flickers -- mounting and
-- dismounting across a field -- look common next to the hours spent standing in a city, and the
-- rarity measure would be upside down for exactly the conditions people notice most.
--
-- The method is weighted reservoir sampling (A-Res): a state that lasted `w` seconds gets the key
-- `random() ^ (1/w)`, and the 500 largest keys are kept. Each entry needs only its key, so there is
-- no running total to maintain and no pass over the reservoir on a sample that does not make it in.
local SNAP_MAX = 500

-- Replaceable so sampling can be made deterministic. Nothing else here reads randomness.
L.rand = math.random

-- Records are packed into one string each. With one table per record the game writes about 290 bytes
-- a record once it has spelled out every key, and 500 snapshots plus 300 events come to about 143 KB
-- -- three times the whole settings file beside it, for a few hundred small numbers. Every text
-- field is interned too, so a packed record is digits and separators only: a profile or a pet
-- someone named with a "|" in it cannot break the format, which a free-text field would allow.
local SEP = "|"
local KIND_CODE = { hand = 1, pair = 2, own = 3, grace = 4, gone = 5 }
local KIND_OF = {}
for k, v in pairs(KIND_CODE) do KIND_OF[v] = k end

-- A field that is absent is an empty string, which costs one byte and reads back as nil.
local function f(v) return v == nil and "" or tostring(v) end

-- Whole hours since the epoch, not days. A day boundary here is a UTC midnight, which can fall in
-- the middle of a player's evening, so one sitting straddles two "days" and satisfies a floor meant
-- to mean "on two separate occasions". The question is not which calendar day it was; it is whether
-- the same thing happened twice, far enough apart to be a habit rather than one evening. Hours can
-- answer that and a day cannot.
local function nowHour()
	local t = readGame("number", time)
	if not t then return nil end
	return math.floor(t / 3600)
end
L.nowHour = nowHour

-- How many separate occasions a set of hour stamps represents: stamps less than SESSION_GAP apart
-- are the same sitting, however many of them there are. Three hours of play is one occasion whether
-- it produced four stamps or four hundred, and whether or not a midnight happened in the middle.
local SESSION_GAP = 12      -- hours between stamps before they are two different occasions

local sortBuf = {}
local function occasions(set)
	if type(set) ~= "table" then return 0 end
	local n = 0
	for h in pairs(set) do n = n + 1; sortBuf[n] = h end
	if n == 0 then return 0 end
	for k = #sortBuf, n + 1, -1 do sortBuf[k] = nil end
	table.sort(sortBuf)
	local count = 1
	for i = 2, n do
		if sortBuf[i] - sortBuf[i - 1] >= SESSION_GAP then count = count + 1 end
	end
	return count
end
L.occasions = occasions
local function num(x) return tonumber(x) end

local stateBuf, unkBuf, gearUnread = {}, {}, {}
local lastAt, lastKey = nil, nil

-- A state as one string: "4,9,17". A table of N numbers in the saved file is about eight bytes an
-- entry once the game writes it out with its indexes and newlines; this is two or three.
local function packState(out, n)
	return table.concat(out, ",", 1, n)
end

-- The worn item of each managed slot, as "13=1234,14=5678": only the slots that hold something,
-- because most characters leave several of the nineteen empty and an empty slot says nothing.
-- Gear hardly ever changes, so nearly every snapshot carries the same string. Interned separately
-- from the conditions: it has its own cap and must not compete with them for the dictionary, and the
-- strings are digits, "=" and "," so a literal one can be stored safely when the table is full --
-- the gear a sample was taken with is half of what the item scorer reads, so it is never dropped.
local GEAR_MAX = 128
local gearSeen = {}

local function gearIndex(str)
	local g = db.gear
	local at = gearSeen[str]
	if at then return "#" .. at end
	if #g >= GEAR_MAX then return str end
	g[#g + 1] = str
	gearSeen[str] = #g
	return "#" .. #g
end

function L.gearOf(field)
	if type(field) ~= "string" then return nil end
	local at = field:match("^#(%d+)$")
	if at then return db.gear[tonumber(at)] end
	return field ~= "" and field or nil
end

local gearBuf = {}

-- `E.wornId` hands back whatever `GetInventoryItemID` gave, and inside a battleground this client
-- hides things it does not hide outdoors. A hidden id raises the moment it reaches a concatenation,
-- and here that would be on every state change, which in a battleground is constant. The engine
-- never meets this because it only ever compares worn ids; this is the one place that writes one
-- down. So a slot whose item cannot be read is left out, and the state it could not read is reported
-- as unknown rather than recorded as empty.
local function packGear(unreadable)
	local n = 0
	for _, slot in ipairs(E.ORDER) do
		local id = readGame("number", E.wornId, slot)
		if id then
			n = n + 1; gearBuf[n] = slot .. "=" .. id
		elseif E.wornId then
			-- Something is in the slot but the game would not say what, or it said something that
			-- cannot be written down. Either way this snapshot's gear is incomplete and says so.
			local okAny, any = pcall(E.wornId, slot)
			if not okAny or (any ~= nil and id == nil) then unreadable[#unreadable + 1] = slot end
		end
	end
	return table.concat(gearBuf, ",", 1, n)
end

-- Seconds each condition has held, against the seconds watched. Halved when the total gets large,
-- so an old habit fades instead of outweighing a new one for ever, and no number can grow without
-- bound. Kept beside the reservoir because it answers a different question: the reservoir says what
-- a typical moment looks like, this says how much of the time each single condition was true.
local DECAY_AT = 36000      -- ten hours watched
local function account(n, secs)
	local held = db.held
	for i = 1, n do
		local k = stateBuf[i]
		held[k] = (held[k] or 0) + secs
	end
	db.seen = (db.seen or 0) + secs
	if db.seen > DECAY_AT then
		db.seen = db.seen / 2
		for k, v in pairs(held) do
			local h = v / 2
			-- below a tenth of a second it is noise taking up a row in the saved file
			if h < 0.1 then held[k] = nil else held[k] = h end
		end
	end
end

-- One observation: the state that has just ended lasted from lastAt until now.
function L.observeRaw(now)
	if db.off then return end
	if InCombatLockdown and InCombatLockdown() then
		-- Not sampled in combat, and the clock restarts afterwards rather than counting the fight as
		-- part of whatever held before it.
		lastAt = nil
		return
	end
	local n, lost = L.stateInto(stateBuf)
	local un = unknowns(unkBuf)
	-- Slots whose worn item the game would not say are collected here and added to the same unknown
	-- list: a snapshot that quietly recorded them as empty would teach the model that this character
	-- wears nothing in a battleground.
	for k = #gearUnread, 1, -1 do gearUnread[k] = nil end
	local was = lastAt
	lastAt = now
	if not was then return end
	local secs = now - was
	if secs <= 0 or secs > 3600 then return end   -- a clock that jumped is not an observation
	account(n, secs)
	-- A state that could not be recorded in full is not stored: a sample missing conditions would
	-- read as a sample where those conditions were false, which is worse than one fewer sample.
	if lost > 0 then return end
	local snaps = db.snaps
	local key = L.rand() ^ (1 / secs)
	local packed = table.concat({
		("%.6f"):format(key), packState(stateBuf, n), gearIndex(packGear(gearUnread)),
		(un > 0 or #gearUnread > 0)
			and (table.concat(unkBuf, ",", 1, un)
				.. (#gearUnread > 0 and ((un > 0 and "," or "") .. "slot" .. table.concat(gearUnread, ",slot")) or ""))
			or "",
		-- When, coarsely. One evening is not a pattern, and without a stamp there is no way to tell a
		-- habit from an evening: a reservoir filled in one sitting makes every place association
		-- really say "where they were that night".
		f(nowHour()),
	}, SEP)
	if #snaps < SNAP_MAX then
		snaps[#snaps + 1] = packed
		return
	end
	-- Full: find the smallest key and take its place, but only if this one is larger.
	local atMin, minKey = 1, L.snapKey(snaps[1])
	for i = 2, SNAP_MAX do
		local k2 = L.snapKey(snaps[i])
		if k2 < minKey then atMin, minKey = i, k2 end
	end
	if key <= minKey then return end
	snaps[atMin] = packed
end

-- The key is the first field, read without taking the record apart: this runs 500 times whenever a
-- full reservoir is offered a new sample, which is every state change once it fills up.
function L.snapKey(rec)
	return tonumber(rec:match("^([^|]*)")) or 0
end

-- A snapshot as a table, for anything that reads rather than writes. One decoder, so nothing else
-- has to know the field order.
--
-- The hour stamp is optional: a record without a fifth field is kept and read rather than thrown
-- away. What it cannot do is satisfy the "seen on two separate occasions" floor, which is the right
-- answer -- a record that cannot say when it was taken is not evidence about how often something
-- happened.
function L.snapAt(i)
	local rec = db.snaps[i]
	if type(rec) ~= "string" then return nil end
	local k, v, g, u, d = rec:match("^([^|]*)|([^|]*)|([^|]*)|([^|]*)|([^|]*)$")
	if not k then
		k, v, g, u = rec:match("^([^|]*)|([^|]*)|([^|]*)|([^|]*)$")
	end
	if not k then return nil end
	return { k = tonumber(k) or 0, v = v, g = L.gearOf(g), u = u ~= "" and u or nil,
		d = d and tonumber(d) or nil }
end

----------------------------------------------------------------------------------------------------
-- The swap log: what the player did by hand, and what was true when they did it
--
-- Unlike a snapshot, an event keeps everything, mob name and exact level included: there it is
-- evidence about one moment rather than a feature to generalise from, and the thing that explains a
-- swap is often exactly the specific thing.

local EV_MAX = 300
local EDGE_WINDOW = 15      -- seconds of "what changed just before this"
local UNDO_WINDOW = 30      -- seconds within which taking it off again counts as undoing the addon
local CAND_MAX = 12

-- Cooldown remaining, in buckets rather than seconds: the model has no use for 43.2, and a bucket
-- keeps the field one character.
local function cdBucket(id)
	if not id then return nil end
	if not safe(id, "number") then return nil end
	local left = readGame("number", E.itemCooldownLeft, id)
	if not left or left <= 0 then return nil end
	if left < 5 then return 1 end
	if left < 30 then return 2 end
	if left < 120 then return 3 end
	return 4
end

local pending = {}

-- Every item in the bags or worn that could go in this slot. For a slot with a plan the engine's own
-- candidate list is the right answer; for one without a plan there is no list, and "what else could
-- the player have put here" has to be worked out, or every event in a rule-free slot would look like
-- a choice between the item and nothing.
local function candidatesFor(slot, out)
	local n = 0
	local plan = E.plans and E.plans[slot]
	if plan then
		for _, id in ipairs(plan.queue) do
			if n >= CAND_MAX then break end
			if safe(id, "number") then n = n + 1; out[n] = id end
		end
	end
	-- No plan, so no list: work out what else could have gone here, or every event in a rule-free
	-- slot reads as a choice between the item and nothing.
	if n < CAND_MAX and E.itemsFor then
		local okFit, fits = pcall(E.itemsFor, slot)
		if okFit and type(fits) == "table" then
			local seen = {}
			for i = 1, n do seen[out[i]] = true end
			for _, id in ipairs(fits) do
				if n >= CAND_MAX then break end
				-- `seen[id]` would use the value as a table key, which a hidden one cannot be.
				if safe(id, "number") and not seen[id] then n = n + 1; out[n] = id; seen[id] = true end
			end
		end
	end
	return n
end

-- Which group an event belongs to. One `judge` pass is one group: the engine already collects a
-- whole frame's worth of equipment changes before judging them, so an equipment-set equip or a
-- profile apply arrives as one batch and needs no guessing from timestamps.
local group, groupAt = 0, 0

function L.onEquipRaw(slot, new, old, kind)
	if db.off then return end
	local now = GetTime()
	if now ~= groupAt then group, groupAt = group + 1, now end
	if not safe(slot, "number") then return end
	-- Every change is logged, with the classification as a field, not only the player's own. An own
	-- swap is what an undo refers to, and the engine's ring holding those lives only in memory, so
	-- without this nothing about them survives the session. And the base rate -- how often a slot
	-- changes at all, and under what -- is most of what makes "these conditions preceded this swap
	-- three times" mean anything.
	if not KIND_CODE[kind] then return end
	local n, lost = L.stateInto(stateBuf)
	-- `new` and `old` come from the engine, which got them from the game and only ever compares them.
	-- Here they are written down, so they have to be readable numbers or they are not written: a
	-- hidden id reaching `tostring` through the packer raises, the same fault as in the gear string.
	-- The event is still worth keeping without them -- the slot, the moment and the conditions are
	-- most of what it says.
	local onId, offId = safe(new, "number"), safe(old, "number")
	local ev = {
		t = math.floor(now),
		s = safe(slot, "number"),
		on = onId,
		off = offId,
		hid = ((new ~= nil and not onId) or (old ~= nil and not offId)) and 1 or nil,
		p = L.idx("prof:" .. tostring(E.activeName and E.activeName() or "?")),
		k = KIND_CODE[kind],
		g = group,
		v = packState(stateBuf, n),
		lost = lost > 0 and lost or nil,
	}
	local un = unknowns(unkBuf)
	if un > 0 then ev.u = table.concat(unkBuf, ",", 1, un) end
	-- The specific things a snapshot leaves out, kept here where they are evidence about one moment
	-- rather than a feature to generalise from. Interned like everything else, so the packed record
	-- is digits and separators and a mob someone named with a "|" in it cannot break the format.
	local tl = readGame("number", E.targetLevel)
	if tl then ev.tl = tl end
	-- a creature's name only: another player's name is never written down
	local isPlayer = readGame("boolean", function() return UnitIsPlayer("target") end)
	if isPlayer == false then
		for id in pairs(E.active) do
			if id:find("^name:") then ev.nm = L.idx(id); break end
		end
	end
	-- What changed in the last few seconds, with how long ago: "they mounted, then swapped".
	local ed, en = {}, 0
	E.edgesSince(now - EDGE_WINDOW, function(id, became, at)
		if en >= 8 then return end
		local i = L.idx(id)
		if i then en = en + 1; ed[en] = (became and "+" or "-") .. i .. "@" .. math.floor((now - at) * 10) / 10 end
	end)
	if en > 0 then ev.e = table.concat(ed, ",", 1, en) end
	-- The strongest negative signal there is: the player has just undone something the addon did.
	E.ownSwapsSince(now - UNDO_WINDOW, function(s2, on2, off2, rule, at)
		if ev.undo or s2 ~= ev.s then return end
		-- Compared as readable numbers only. A hidden value on either side of `==` is itself an error
		-- on this client, and the ring holds whatever the engine put there.
		on2, off2 = safe(on2, "number"), safe(off2, "number")
		if (offId and on2 == offId) or (onId and off2 == onId) then
			-- 0 when the rule is not known: a number, so the packed field stays digits and the reader
			-- never has to tell a rule id from the word "true".
			ev.undo = rule or 0
			ev.undoAge = math.floor((now - at) * 10) / 10
		end
	end)
	-- The other half of a pair displacement, so an off hand the game put away is not mined as a
	-- deliberate unequip.
	if kind == "pair" then ev.pair = true end

	-- Held as a table only until afterJudge has added the fields that need the bags; it is packed and
	-- stored there, so a half-filled record never reaches the saved file.
	pending[#pending + 1] = ev
end

-- The field order, written once. Anything that reads a record goes through L.eventAt, so this is
-- the only place that knows it.
local EV_FIELDS = { "t", "s", "on", "off", "p", "k", "g", "cd", "tl", "nm", "undo", "undoAge",
	"lost", "v", "e", "c", "u" }

local function packEvent(ev)
	local out = {}
	for i = 1, #EV_FIELDS do out[i] = f(ev[EV_FIELDS[i]]) end
	return table.concat(out, SEP)
end

-- A stored event as a table, with its text read back out of the dictionary. An index the dictionary
-- no longer holds decodes to nil and the field is simply absent: a record from before an id was
-- dropped stays readable instead of taking the whole log down with it.
function L.eventAt(i)
	local rec = db.events[i]
	if type(rec) ~= "string" then return nil end
	local ev, at = {}, 1
	for part in (rec .. SEP):gmatch("([^|]*)|") do
		local key = EV_FIELDS[at]
		if not key then break end
		if part ~= "" then ev[key] = part end
		at = at + 1
	end
	if at <= #EV_FIELDS then return nil end   -- not as many fields as this build writes
	for _, key in ipairs({ "t", "s", "on", "off", "p", "k", "g", "cd", "tl", "nm", "undoAge", "lost" }) do
		ev[key] = num(ev[key])
	end
	ev.kind = KIND_OF[ev.k]
	ev.profile = ev.p and (L.idOf(ev.p) or ""):match("^prof:(.*)$") or nil
	ev.name = ev.nm and (L.idOf(ev.nm) or ""):match("^name:(.*)$") or nil
	if ev.undo then ev.undo = num(ev.undo) or ev.undo end
	return ev
end

function L.eventCount() return #db.events end

-- The player's own swaps are the ones worth keeping when the store is full: they are rare and they
-- are the only deliberate thing in it. An addon swap is evicted before a hand one, so a busy addon
-- cannot crowd out the handful of changes the player actually made, which is what one flat cap would
-- allow -- the log fills with the addon's own work inside an hour.
local KEEP = { [KIND_CODE.hand] = true, [KIND_CODE.pair] = true }

local function store(rec)
	local evs = db.events
	evs[#evs + 1] = rec
	if #evs <= EV_MAX then return end
	-- Full: drop the oldest that is not the player's, falling back to the oldest of all only when
	-- every record in there is.
	for i = 1, #evs do
		local c = tonumber(evs[i]:match("^[^|]*|[^|]*|[^|]*|[^|]*|[^|]*|([^|]*)"))
		if not (c and KEEP[c]) then table.remove(evs, i); break end
	end
	while #evs > EV_MAX do table.remove(evs, 1) end
end

-- Fills in the fields that need the bags, once the engine has finished judging. Same frame, so the
-- answer is still the one that was true when the player swapped.
function L.afterJudgeRaw()
	if #pending == 0 then return end
	for i = 1, #pending do
		local ev = pending[i]
		-- Only for the player's own swaps. "What else could have gone here" is a question about a
		-- choice and the addon did not make one -- the rule that caused it is already recorded. It
		-- also keeps `E.itemsFor`, which re-reads the bags, off the common path.
		if KEEP[ev.k] then
			local cb = {}
			local cn = candidatesFor(ev.s, cb)
			if cn > 0 then ev.c = table.concat(cb, ",", 1, cn) end
			-- The cooldown of what came off: "it was on cooldown, so they reached for the other one"
			-- is the whole of the queue suggestion, and without it alternation looks arbitrary.
			ev.cd = cdBucket(ev.off)
		end
		store(packEvent(ev))
		pending[i] = nil
	end
end

-- The shape version of everything stored. A reader that does not know a shape throws the samples
-- away rather than guessing at them, because a sample read wrongly teaches the model something
-- untrue, which is the one outcome worse than having no sample.
local SHAPE = 2

-- Bringing an older shape forward. Returns true when it was handled; false means the records cannot
-- be carried and the caller blanks them.
--
-- Shape 1 -> 2 changed exactly one field: a snapshot carried a UTC day and now carries an hour. A
-- day number and an hour number are both small integers with no way to tell them apart by value, so
-- the stamps themselves cannot come across -- but everything else can, and everything else is nearly
-- all of it. Each shape-1 snapshot keeps its conditions and its gear and loses only its stamp, which
-- puts it in the same position as a record written before stamps existed: readable, usable for what
-- a condition correlates with, and unable to prove that something happened on two separate
-- occasions. Swap events are untouched -- their timestamp was always in seconds, so hours come out
-- of it exactly.
--
-- Converting day to day*24 would be wrong: it would place every snapshot at a UTC midnight, so a
-- single sitting that straddled midnight -- the reason the stamp became an hour -- would still read
-- as two occasions. Better to say "unknown" than to carry that forward.
local function migrate(from)
	if from ~= 1 then return false end
	local snaps = db.snaps
	if type(snaps) ~= "table" then return true end
	for i = 1, #snaps do
		local rec = snaps[i]
		if type(rec) == "string" then
			local k, v, g = rec:match("^([^|]*)|([^|]*)|([^|]*)|")
			if k then
				local u = rec:match("^[^|]*|[^|]*|[^|]*|([^|]*)") or ""
				snaps[i] = table.concat({ k, v, g, u, "" }, SEP)
			end
		end
	end
	return true
end

local function blank()
	db.v = SHAPE
	db.dict, db.full = {}, nil
	db.snaps, db.events, db.held, db.seen = {}, {}, {}, 0
	db.gear, db.choices, db.presses = {}, {}, {}
	db.fails = {}
	wipe(byId); wipe(family); wipe(gearSeen)
end

function L.init(saved)
	if type(saved.learn) ~= "table" then saved.learn = {} end
	db = saved.learn
	local fresh = db.v == nil and db.dict == nil
	-- A dictionary that cannot be trusted means the samples go. They are an opinion about how someone
	-- plays, not something anyone typed, so losing them costs a few hours of watching and nothing
	-- else -- while keeping them misread would be a model trained on conditions that have been
	-- silently renumbered.
	local okDict = readDict()
	if not okDict then
		-- The dictionary itself cannot be trusted: an index without it means nothing, so the samples
		-- that refer to it go with it. This is the one case where dropping is right.
		blank()
		okDict = fresh
	elseif db.v ~= nil and db.v ~= SHAPE then
		-- A shape this build does not know. Migrate rather than drop: blanking everything costs every
		-- snapshot, swap event, press, interned condition, gear set and time account the character has
		-- collected, which is hours of watching, and a shape change usually touches one field.
		if not migrate(db.v) then
			blank()
			okDict = fresh
		end
	end
	db.v = SHAPE
	if type(db.snaps) ~= "table" then db.snaps = {} end
	if type(db.events) ~= "table" then db.events = {} end
	if type(db.held) ~= "table" then db.held = {} end
	if type(db.gear) ~= "table" then db.gear = {} end
	if type(db.choices) ~= "table" then db.choices = {} end
	while #db.choices > CHOICE_MAX do table.remove(db.choices, 1) end
	if type(db.presses) ~= "table" then db.presses = {} end
	-- Kept across a reload on purpose: a fault that only happens in a battleground is one nobody can
	-- reproduce at will, so the record of it has to outlive the session it happened in.
	if type(db.fails) ~= "table" then db.fails = {} end
	while #db.fails > FAIL_MAX do table.remove(db.fails, 1) end
	while #db.presses > PRESS_MAX do table.remove(db.presses, 1) end
	wipe(gearSeen)
	for i = 1, #db.gear do
		if type(db.gear[i]) == "string" then gearSeen[db.gear[i]] = i end
	end
	if type(db.seen) ~= "number" then db.seen = 0 end
	-- Trim anything a previous build (or a hand edit) left over the cap, newest kept.
	while #db.snaps > SNAP_MAX do table.remove(db.snaps, 1) end
	while #db.events > EV_MAX do table.remove(db.events, 1) end
	lastAt = nil
	-- Edges are only collected while something reads them, and the swap log does, so this is where
	-- the engine's ring is switched on; it costs two set walks on a variable change and nothing else.
	E.watchEdges = true
	-- The engine's hooks are chained, never assigned over: Window.lua already wraps them, so taking
	-- one would stop the window repainting, and nothing warns about that -- the addon just quietly
	-- goes deaf. Guarded against a double install, because init runs again on every /reload and a
	-- chain that appends itself each time grows without end. Only learning's own entry points are
	-- wrapped in the guard; the previous link in each chain is called outside it, because swallowing
	-- an error from the window would hide somebody else's bug behind this one's containment.
	L.observe = guarded("observe")
	L.onEquip = guarded("onEquip")
	L.afterJudge = guarded("afterJudge")
	L.onPress = guarded("onPress")
	L.onSuggestionTaken = guarded("onSuggestionTaken")
	L.onChoice = guarded("onChoice")
	if not L.chained then
		local previous = E.onChange
		E.onChange = function(var)
			if previous then previous(var) end
			L.observe(GetTime())
		end
		local prevJudge = E.afterJudge
		E.afterJudge = function()
			if prevJudge then prevJudge() end
			L.afterJudge()
		end
		local prevEquip = E.onEquip
		E.onEquip = function(slot, new, old, kind)
			if prevEquip then prevEquip(slot, new, old, kind) end
			L.onEquip(slot, new, old, kind)
		end
		L.chained = true
	end
	return okDict
end

----------------------------------------------------------------------------------------------------
-- The choice log: what the player decided, and what they decided it about
--
-- A labelled sample. The swap log says what someone did with their gear; this says what they chose
-- to write down as a rule, which is the same judgement made deliberately: a rule the player typed is
-- the nearest thing to a stated answer there is.
--
-- A cancel leaves nothing. Only a save is a sample, because an abandoned editor is not a decision.

local CHOICE_FIELDS = { "t", "s", "k", "chose", "cands", "v", "p" }

function L.onChoiceRaw(kind, slot, chosen, items)
	if db.off then return end
	if type(slot) ~= "number" then return end
	local now = GetTime()
	local n = L.stateInto(stateBuf)
	-- What else was in the slot's reach at the moment of the decision, so "chose this one" can later
	-- be read against "out of these", which is the whole of what makes it a label.
	local cands, cn = {}, 0
	local okFit, fits = pcall(E.itemsFor, slot)
	if okFit and type(fits) == "table" then
		for _, id in ipairs(fits) do
			if cn >= CAND_MAX then break end
			if safe(id, "number") then cn = cn + 1; cands[cn] = id end
		end
	end
	local chose = {}
	if type(items) == "table" then
		for _, id in ipairs(items) do
			if safe(id, "number") then chose[#chose + 1] = id end
		end
	elseif safe(chosen, "number") then
		chose[1] = chosen
	end
	local rec = table.concat({
		math.floor(now), slot, f(KIND_CODE[kind] or kind),
		table.concat(chose, ","), table.concat(cands, ",", 1, cn),
		packState(stateBuf, n),
		f(L.idx("prof:" .. tostring(E.activeName and E.activeName() or "?"))),
	}, SEP)
	local cs = db.choices
	cs[#cs + 1] = rec
	while #cs > CHOICE_MAX do table.remove(cs, 1) end
end

function L.choiceAt(i)
	local rec = db.choices[i]
	if type(rec) ~= "string" then return nil end
	local out, at = {}, 1
	for part in (rec .. SEP):gmatch("([^|]*)|") do
		local key = CHOICE_FIELDS[at]
		if not key then break end
		if part ~= "" then out[key] = part end
		at = at + 1
	end
	if at <= #CHOICE_FIELDS then return nil end
	out.t, out.s = num(out.t), num(out.s)
	out.kind = KIND_OF[num(out.k)] or out.k
	out.profile = out.p and (L.idOf(num(out.p)) or ""):match("^prof:(.*)$") or nil
	return out
end

function L.choiceCount() return #db.choices end

-- Each press of "Like right now": what the scorer was looking at, and what it put in the clause.
-- Its own store, not the choice log's: there `chose` and `cands` are item ids, here they are
-- condition indexes, and one field meaning two things is how a reader ends up confidently wrong.
-- `item` is which item's suggestions these were and `clicked` is which of them the player took. A
-- suggestion offered and ignored is as informative as one offered and taken, and only the pair of
-- them says whether a source is any good.
local PRESS_FIELDS = { "t", "s", "picked", "offered", "v", "item", "clicked" }

function L.onPressRaw(slot, picked, offered, item)
	if db.off then return end
	local n = L.stateInto(stateBuf)
	local function ids(list)
		local out, k = {}, 0
		for _, e in ipairs(list or EMPTY) do
			local id = type(e) == "table" and e.id or e
			local i = safe(id, "string") and L.idx(id) or nil
			if i then k = k + 1; out[k] = i end
		end
		return table.concat(out, ",", 1, k)
	end
	local rec = table.concat({
		math.floor(GetTime()), f(type(slot) == "number" and slot or nil),
		ids(picked), ids(offered), packState(stateBuf, n),
		f(safe(item, "number")), "",
	}, SEP)
	local ps = db.presses
	ps[#ps + 1] = rec
	while #ps > PRESS_MAX do table.remove(ps, 1) end
end

function L.pressAt(i)
	local rec = db.presses[i]
	if type(rec) ~= "string" then return nil end
	local out, at = {}, 1
	for part in (rec .. SEP):gmatch("([^|]*)|") do
		local key = PRESS_FIELDS[at]
		if not key then break end
		if part ~= "" then out[key] = part end
		at = at + 1
	end
	if at <= #PRESS_FIELDS then return nil end
	out.t, out.s, out.item = num(out.t), num(out.s), num(out.item)
	return out
end

function L.pressCount() return #db.presses end

-- The player took one of the suggestions. Recorded against the press it came from rather than as its
-- own record: what matters is which of that list was taken, and a bare "they added mounted" without
-- the list it came out of says nothing about whether the suggesting worked.
function L.onSuggestionTakenRaw(id)
	if db.off then return end
	local idx = L.idx(id)
	if not idx then return end
	local at = #db.presses
	if at == 0 then return end
	local rec = db.presses[at]
	if type(rec) ~= "string" then return end
	local fields = {}
	for part in (rec .. SEP):gmatch("([^|]*)|") do fields[#fields + 1] = part end
	if #fields < #PRESS_FIELDS then return end
	local clicked = fields[#PRESS_FIELDS]
	-- the same one twice is one click: the chip is gone after the first
	for part in clicked:gmatch("[^,]+") do if tonumber(part) == idx then return end end
	fields[#PRESS_FIELDS] = (clicked ~= "" and (clicked .. ",") or "") .. idx
	db.presses[at] = table.concat(fields, SEP)
end

----------------------------------------------------------------------------------------------------
-- The live scorer
--
-- One question, asked of each condition that holds right now: how much of the watched time has it
-- held? A condition that is true most of the time says nothing about this moment -- "outdoors" and
-- "solo" are the weather -- while one that is true rarely is very likely why someone is reaching for
-- a different trinket. Below a quarter of the time counts as rare, and a rare condition that holds
-- now is pre-selected.
--
-- Until there is enough watched time to mean anything, a static table of priors stands in. Two hours
-- is the threshold: with less than that the share is mostly an accident of where someone happened to
-- be standing, and a scorer that swings on three minutes of data is worse than one that does not
-- move.
--
-- Those assumed shares do decide what is pre-selected, and the only thing that pre-selects is the
-- "Like right now" button. Someone pressing it has asked what is unusual about this moment, so
-- answering from the prior table is answering the question they asked. Pre-selecting on a new rule
-- opening instead would put four unwanted conditions in every clause a new character starts.
local RARE_BELOW = 0.25
local PRIOR_AFTER = 7200      -- two hours watched before the measured share is used at all

-- What a condition is expected to be worth before anything has been watched. Only the ones worth
-- saying: everything else is treated as common, because guessing that something is rare and
-- pre-selecting it is the error that puts a condition in someone's rule that they did not ask for.
-- Family priors catch the open-ended ids, where one particular zone out of a world of them is rare
-- by construction.
local PRIOR = {
	-- the weather: true most of the time, and so says nothing about this moment
	outdoors = 0.8, world = 0.8, onfoot = 0.8, solo = 0.7, alive = 0.6, day = 0.5, night = 0.5,
	notarget = 0.5, target = 0.5, ["tl:none"] = 0.5, ["tl:same"] = 0.4, ["tl:lower"] = 0.4,
	-- the moments
	mounted = 0.2, swimming = 0.05, indoors = 0.2, dead = 0.15, skinnable = 0.08,
	elite = 0.08, enemy = 0.3, enemyplayer = 0.05, bagsfull = 0.05,
	dungeon = 0.1, raid = 0.03, battleground = 0.05, arena = 0.02,
	party = 0.2, raidgroup = 0.05, ["tl:skull"] = 0.03, ["tl:much lower"] = 0.2,
	["tl:higher"] = 0.15,
}
local PRIOR_FAMILY = {
	zone = 0.1, sub = 0.06, inst = 0.05, type = 0.15, spec = 0.5, within = 0.15, reach = 0.2,
	name = 0.02, recent = 0.2, level = 0.1,
}

-- The share of watched time a condition has held, or nil when there is not enough watched time for
-- the answer to mean anything. Separate from L.share so that "we do not know yet" is a distinct
-- answer from "it holds a quarter of the time", which the window and /gr why both need to say.
function L.measured(id)
	if (db.seen or 0) < PRIOR_AFTER then return nil end
	local i = byId[id]
	if not i then return 0 end
	return (db.held[i] or 0) / db.seen
end

function L.prior(id)
	local p2 = PRIOR[id]
	if p2 then return p2 end
	local fam = type(id) == "string" and id:match("^(%a+)[:<>]")
	return (fam and PRIOR_FAMILY[fam]) or 0.5
end

-- What the scorer goes on: the measured share once there is enough of it, the prior until then.
-- Returns the share and where it came from, because "measured" and "assumed" are different claims
-- and anything showing a number to the player has to be able to tell them apart.
function L.share(id)
	local m = L.measured(id)
	if m then return m, "measured" end
	return L.prior(id), "assumed"
end

function L.rare(id)
	return (L.share(id)) < RARE_BELOW
end

-- Every condition holding right now, each with its share, where the share came from, and whether the
-- rarity scorer would pre-select it. Sorted rarest first, which is also the order the chips want.
-- One list built in one place, so the window and /gr why cannot disagree about what was suggested.
function L.suggestions(out)
	local n = 0
	for id in pairs(E.active) do
		local fam = id:match("^(%a+)[:<>]")
		-- the same families the state vector leaves out: a mob's name is never a suggestion
		if not (fam and SKIP_FAMILY[fam]) then
			local share, from = L.share(id)
			n = n + 1
			out[n] = { id = id, share = share, from = from, pick = share < RARE_BELOW }
		end
	end
	local b = levelBucket()
	if b then
		local share, from = L.share(b)
		n = n + 1
		out[n] = { id = b, share = share, from = from, pick = share < RARE_BELOW }
	end
	for k = #out, n + 1, -1 do out[k] = nil end
	table.sort(out, function(x, y)
		if x.share ~= y.share then return x.share < y.share end
		return x.id < y.id
	end)
	return n
end

L.RARE_BELOW = RARE_BELOW

-- `/gr why`: every condition holding now, what share of the watched time it has held, whether that
-- share is measured or assumed, and whether the scorer would pre-select it. The point is that the
-- player can disagree with it: a scorer nobody can inspect is a scorer nobody can correct.
function L.why()
	local sug = {}
	local n = L.suggestions(sug)
	local out = {}
	if db.off then out[#out + 1] = "learning is off; this is what it would say." end
	if n == 0 then
		out[#out + 1] = "nothing holds right now."
		return out
	end
	local hours = math.floor((db.seen or 0) / 360) / 10
	out[#out + 1] = ("%s hours watched; a condition is picked below %d%% of the time.")
		:format(tostring(hours), RARE_BELOW * 100)
	for i = 1, n do
		local e = sug[i]
		out[#out + 1] = ("%s %s  %d%% %s"):format(e.pick and "[x]" or "[ ]", e.id,
			math.floor(e.share * 100 + 0.5), e.from)
	end
	return out
end

-- The words a chip would show for a condition. Note the `ns.cat` check: `pcall(ns.cat.parts, id)`
-- evaluates its own argument before pcall is entered, so a missing catalogue would raise outside the
-- guard rather than inside it.
local function chipWords(id)
	if ns.cat and ns.cat.parts then
		local okW, group, value = pcall(ns.cat.parts, id)
		if okW and group then return group, value end
	end
	return "?", id
end

-- Where a suggestion came from, in words rather than a tag. "worn" and "0.50" mean nothing to
-- someone deciding whether the addon has a point; how often, out of how much, over how many sittings
-- does.
function L.sourceWords(e)
	if e.from == "its text" then return "from its own text" end
	if e.from == "worn" then
		return ("worn there %d of %d times it was on, over %d sitting%s (%.1fx more than chance)")
			:format(e.hits or 0, e.wornTotal or 0, e.days or 0, (e.days == 1) and "" or "s", e.score or 0)
	end
	if e.from == "equipped" then
		return ("put on by hand after it %d time%s, over %d sitting%s")
			:format(e.score or 0, (e.score == 1) and "" or "s", e.days or 0, (e.days == 1) and "" or "s")
	end
	if e.from == "removed" then
		return ("taken off by hand after it %d time%s"):format(e.score or 0, (e.score == 1) and "" or "s")
	end
	if e.from == "passed over" then
		return ("passed over %d time%s while it was there to use"):format(e.score or 0,
			(e.score == 1) and "" or "s")
	end
	if e.from == "undone" then
		return ("taken straight off again %d time%s after a rule put it on"):format((e.score or 10) - 10,
			((e.score or 11) - 10 == 1) and "" or "s")
	end
	return tostring(e.from)
end

-- `/gr why <item>`: what this addon thinks that item is for, and on what evidence. Chat only, and
-- the point is that the player can disagree with it -- a suggestion nobody can question is a
-- suggestion nobody can correct.
function L.whyItem(item, slot)
	local out = {}
	if not safe(item, "number") then
		out[1] = "that is not an item I can read."
		return out
	end
	local name = (E.itemName and E.itemName(item)) or tostring(item)
	local slots = {}
	if safe(slot, "number") then
		slots[1] = slot
	else
		-- every slot it could go in, since what it is for depends on where it goes
		for _, s2 in ipairs(E.ORDER) do
			local okFit, fits = pcall(E.fits, item, s2)
			if okFit and fits then slots[#slots + 1] = s2 end
		end
	end
	if #slots == 0 then
		out[1] = name .. ": not something that goes in a slot I manage."
		return out
	end
	for _, s2 in ipairs(slots) do
		local label = (E.SLOT_LABEL and E.SLOT_LABEL[s2]) or tostring(s2)
		for _, action in ipairs({ "first", "never" }) do
			local sug = {}
			local okFor, count = pcall(L.forItem, s2, item, action, nil, sug)
			local withheld = L.lastWithheld
			if okFor and ((count or 0) > 0 or (withheld and #withheld > 0)) then
				out[#out + 1] = ("%s, %s, %s:"):format(name, label,
					action == "never" and "reasons against" or "reasons for")
				for i = 1, count or 0 do
					local e = sug[i]
					-- The words the chip would show, with the id after them: the id is what someone
					-- would type into the search, and the words are what the suggestion actually says.
					local group, value = chipWords(e.id)
					out[#out + 1] = ("  %s %s  [%s]  -- %s"):format(group, value, e.id, L.sourceWords(e))
				end
				for _, w in ipairs(withheld or EMPTY) do
					local group, value = chipWords(w.id)
					out[#out + 1] = ("  %s %s  [%s]  -- not offered: %s"):format(group, value, w.id, w.why)
				end
			end
		end
	end
	if #out == 0 then
		out[1] = name .. ": nothing known about it yet."
	end
	return out
end

function L.setOff(off)
	db.off = off or nil
	lastAt = nil
end

function L.reset()
	blank()
	lastAt = nil
end

-- What `/gr learn` prints. Counts and bytes, per family, so what a character has collected can be
-- looked at rather than guessed at. Nothing here is a judgement about how anyone plays.
function L.status()
	local z = L.sizes()
	local out = {}
	out[1] = db.off and "learning: OFF (nothing is being watched)." or "learning: watching, deciding nothing."
	out[2] = ("%d snapshots (%d bytes), %d swap events (%d bytes), %d rules saved, %d presses, %s hours watched.")
		:format(z.snaps, z.snapBytes, z.events, z.eventBytes, z.choices, z.presses,
			tostring(math.floor(z.seen / 360) / 10))
	out[3] = ("conditions: %d known (%d bytes), %d with a time account (%d bytes), %d refused.")
		:format(z.dict, z.dictBytes, z.held, z.heldBytes, z.full)
	-- Which families are near their budget, since that is the thing that silently goes wrong: one
	-- open-ended family filling up and the next useful id being turned away.
	local parts = {}
	for fam, cap in pairs(FAMILY_MAX) do
		local used = family[fam] or 0
		if used > 0 then parts[#parts + 1] = ("%s %d/%d"):format(fam, used, cap) end
	end
	table.sort(parts)
	out[4] = #parts > 0 and ("families: " .. table.concat(parts, ", ") .. ".")
		or "families: none recorded yet."
	-- A fault, if there was one, is the first thing worth reading: it says why nothing is being
	-- watched any more.
	for _, f2 in ipairs(db.fails) do
		out[#out + 1] = ("FAULT in %s (%s%s, x%d): %s"):format(tostring(f2.hook),
			tostring(f2.where), f2.combat and ", in combat" or "", f2.n or 1, tostring(f2.err))
	end
	out[#out + 1] = ("stored shape %d; about %d bytes in all."):format(db.v or 0,
		z.dictBytes + z.snapBytes + z.eventBytes + z.heldBytes + z.choiceBytes + z.gearBytes)
	return out
end

function L.sizes()
	-- Each record is one string, so its cost is its length plus what the game spends writing one
	-- array entry: the quotes, the index and the newline. Counted, not estimated.
	local PER_ROW = 12
	local snapBytes = 0
	for _, rec in ipairs(db.snaps) do snapBytes = snapBytes + #rec + PER_ROW end
	local evBytes = 0
	for _, rec in ipairs(db.events) do evBytes = evBytes + #rec + PER_ROW end
	local chBytes = 0
	for _, rec in ipairs(db.choices) do chBytes = chBytes + #rec + PER_ROW end
	for _, rec in ipairs(db.presses) do chBytes = chBytes + #rec + PER_ROW end
	local gearBytes = 0
	for _, g in ipairs(db.gear) do gearBytes = gearBytes + #g + PER_ROW end
	local heldN = 0
	for _ in pairs(db.held) do heldN = heldN + 1 end
	return {
		dict = #db.dict, dictBytes = L.dictBytes(),
		snaps = #db.snaps, snapBytes = snapBytes,
		events = #db.events, eventBytes = evBytes,
		choices = #db.choices, choiceBytes = chBytes, presses = #db.presses,
		gear = #db.gear, gearBytes = gearBytes,
		held = heldN, heldBytes = heldN * 22,
		seen = db.seen or 0, full = db.full or 0,
	}
end

----------------------------------------------------------------------------------------------------
-- What this item is for
--
-- Which context an item is relevant, or detrimental, in. Three sources, in order of how much they
-- are worth:
--
--   1. What the player did by hand -- the conditions that turned true just before they equipped it.
--      A deliberate act, and the only evidence here that is unambiguously theirs.
--   2. What they were wearing -- how much more often a condition holds while this item is on than it
--      holds at all. Weaker: wearing something is not choosing it, and a rule may have put it there.
--   3. What the item says. No history needed, so it is the only source that works on day one, and
--      the least specific: it describes the item, not this player.
--
-- Nothing here is ever added to a clause. It is offered, dimmed, one click each.

-- A whole evening's worth of co-occurring conditions comes out at a lift of about 2.2 for every item
-- worn during it, while the associations that are really about an item measure 2.7 to 6.0. Three is
-- above the session noise and below everything that means something.
local LIFT_MIN = 3.0        -- how much more often than chance before a condition is worth offering
local LIFT_WORN_MIN = 8     -- snapshots with the item on, below which the share means nothing
local LIFT_COND_MIN = 5     -- of those, how many must hold the condition
local SWAP_MIN = 2          -- manual equips preceded by the same condition
-- On how many separate occasions a history-based association must be seen before it counts -- see
-- occasions() above for why that is not the same as days. One evening is not a pattern, and nothing
-- in a count of occurrences can tell the two apart: twenty snapshots from one session look exactly
-- like twenty from twenty sessions. Text-based suggestions are exempt: they are not claims about
-- this player at all.
local DAYS_MIN = 2
local EDGE_WINDOW_ITEM = 15 -- seconds before the equip that count as "just before"

-- The item worn in one slot, out of a snapshot's packed gear string ("13=5,14=1").
local function gearSlot(gear, slot)
	if type(gear) ~= "string" then return nil end
	local want = tostring(slot) .. "="
	for part in gear:gmatch("[^,]+") do
		if part:sub(1, #want) == want then return tonumber(part:sub(#want + 1)) end
	end
	return nil
end
L.gearSlot = gearSlot

-- The snapshots in which an existing rule for this item in this slot was already telling the addon
-- to wear it. Those are not evidence about the item; they are the rule restating itself through
-- whatever else was true at the time.
--
-- For example, a rule puts Carrot on a Stick on while mounted with no target. A player who rides
-- through the Barrens then has Carrot-worn correlating with the Barrens, and "in The Barrens" comes
-- back as a suggestion -- which is nothing learned about the item, it is the mounted rule seen from
-- the side. Only wear the rules do not account for says anything.
local function ruleHeld(slot, item, wantNever)
	local held = {}
	local okList, excs = pcall(E.exceptionsOf, slot)
	if not okList or type(excs) ~= "table" then return held, 0 end
	local lines, n = {}, 0
	for _, e in ipairs(excs) do
		-- Disabled rules are not telling the addon anything, so they explain nothing.
		if e and e.on ~= false and ((e.action == "never") == (wantNever and true or false)) then
			local names = false
			local okItems, items = pcall(E.itemsOf, e)
			if okItems and type(items) == "table" then
				for _, iid in ipairs(items) do if iid == item then names = true; break end end
			end
			if names then
				for _, when in ipairs(E.linesOf(e)) do
					local ids, ok2 = {}, true
					for _, w in ipairs(when) do
						local idx = type(w.id) == "string" and byId[w.id] or nil
						-- A condition this character has never recorded cannot be matched against a
						-- snapshot at all, so the line is not usable as an explanation.
						if not idx then ok2 = false; break end
						ids[#ids + 1] = { idx = idx, neg = w.neg and true or false }
					end
					if ok2 and #ids > 0 then n = n + 1; lines[n] = ids end
				end
			end
		end
	end
	return lines, n
end

-- Whether any of those lines was satisfied by one snapshot's conditions.
local function anyLineHeld(lines, n, present)
	for i = 1, n do
		local all = true
		for _, w in ipairs(lines[i]) do
			if (present[w.idx] == true) == w.neg then all = false; break end
		end
		if all then return true end
	end
	return false
end

-- How much more often each condition holds while this item is worn in this slot than it holds at
-- all. A condition that is just as common either way says nothing about the item, however often it
-- turns up -- which is why this is a ratio and not a count.
--
-- Both thresholds matter and they guard different things. Too few snapshots with the item on and the
-- share is noise; too few of those holding the condition and one lucky evening in a dungeon reads as
-- a rule about dungeons.
function L.itemLift(slot, item, out, wantNever)
	local n = 0
	for k = #out, 1, -1 do out[k] = nil end
	if not safe(slot, "number") or not safe(item, "number") then return 0 end
	local snaps = db.snaps
	local total, worn, explained = 0, 0, 0
	local allCount, wornCount, wornDays = {}, {}, {}
	local lines, nLines = ruleHeld(slot, item, wantNever)
	local present = {}
	for i = 1, #snaps do
		local snap = L.snapAt(i)
		if snap then
			total = total + 1
			local has = gearSlot(snap.g, slot) == item
			-- Which conditions held, as a set, so a rule's line can be matched against it.
			if has and nLines > 0 then
				for k in pairs(present) do present[k] = nil end
				for id in snap.v:gmatch("[^,]+") do
					local c = tonumber(id)
					if c then present[c] = true end
				end
				if anyLineHeld(lines, nLines, present) then
					-- A rule was already saying to wear it here: the rule restating itself.
					explained = explained + 1
					has = false
				end
			end
			if has then worn = worn + 1 end
			for id in snap.v:gmatch("[^,]+") do
				local c = tonumber(id)
				if c then
					allCount[c] = (allCount[c] or 0) + 1
					if has then
						wornCount[c] = (wornCount[c] or 0) + 1
						-- which occasions, not how many times: a record with no stamp cannot say.
						if snap.d then
							wornDays[c] = wornDays[c] or {}
							wornDays[c][snap.d] = true
						end
					end
				end
			end
		end
	end
	L.lastExplained = explained
	if worn < LIFT_WORN_MIN or total == 0 then return 0 end
	for c, wc in pairs(wornCount) do
		if wc >= LIFT_COND_MIN then
			local days = occasions(wornDays[c])
			if days >= DAYS_MIN then
				local pAll = (allCount[c] or 0) / total
				local pWorn = wc / worn
				if pAll > 0 then
					local lift = pWorn / pAll
					if lift >= LIFT_MIN then
						local id = L.idOf(c)
						if id then
							n = n + 1
							out[n] = { id = id, score = lift, from = "worn", days = days,
								hits = wc, wornTotal = worn }
						end
					end
				end
			end
		end
	end
	return n
end

-- What turned true just before the player equipped this item by hand. A deliberate act, so this
-- outranks anything read off what they happened to be wearing -- and the edges are already in the
-- swap event, with their ages.
--
-- An equip the addon made under a rule for this item is not evidence: it only restates the rule, and
-- counting it would have every existing rule confirm itself. Those are classified "own" and skipped.
function L.itemFromSwaps(slot, item, out, forRemoval)
	local n = 0
	for k = #out, 1, -1 do out[k] = nil end
	if not safe(slot, "number") or not safe(item, "number") then return 0 end
	local seen, days = {}, {}
	for i = 1, L.eventCount() do
		local ev = L.eventAt(i)
		-- Only the player's own doing. `pair` is the game moving an off hand, not a decision.
		if ev and ev.s == slot and ev.kind == "hand" then
			local day = ev.t and math.floor(ev.t / 3600) or nil
			local matches = forRemoval and (ev.off == item and ev.on ~= item)
				or (not forRemoval and ev.on == item)
			if matches and ev.e then
				for part in ev.e:gmatch("[^,]+") do
					-- "+12@3.4": which condition, which way it went, how long before
					local sign, idx, age = part:match("^([%+%-])(%d+)@([%d%.]+)$")
					local ageN = tonumber(age)
					if sign == "+" and ageN and ageN <= EDGE_WINDOW_ITEM then
						local id = L.idOf(tonumber(idx))
						if id then
							seen[id] = (seen[id] or 0) + 1
							if day then days[id] = days[id] or {}; days[id][day] = true end
						end
					end
				end
			end
		end
	end
	for id, count in pairs(seen) do
		local dn = occasions(days[id])
		if count >= SWAP_MIN and dn >= DAYS_MIN then
			n = n + 1
			out[n] = { id = id, score = count, from = forRemoval and "removed" or "equipped", days = dn }
		end
	end
	return n
end

-- The other direction, for a Never worn rule: when this item was there to be used and the player
-- reached past it. Only moments where it was available count -- the candidates field says so --
-- because "they did not wear it" in a moment when they could not have is not a preference.
function L.itemAgainst(slot, item, out)
	local n = 0
	for k = #out, 1, -1 do out[k] = nil end
	if not safe(slot, "number") or not safe(item, "number") then return 0 end
	local passedOver, chosen, pDays = {}, 0, {}
	local want = tostring(item)
	for i = 1, L.eventCount() do
		local ev = L.eventAt(i)
		if ev and ev.s == slot and ev.kind == "hand" and ev.c then
			local available = false
			for part in ev.c:gmatch("[^,]+") do if part == want then available = true; break end end
			if available then
				chosen = chosen + 1
				if ev.on ~= item and ev.v then
					local day = ev.t and math.floor(ev.t / 3600) or nil
					for part in ev.v:gmatch("[^,]+") do
						local c = tonumber(part)
						if c then
							passedOver[c] = (passedOver[c] or 0) + 1
							if day then pDays[c] = pDays[c] or {}; pDays[c][day] = true end
						end
					end
				end
			end
		end
	end
	if chosen < SWAP_MIN then return 0 end
	for c, count in pairs(passedOver) do
		local dn = occasions(pDays[c])
		if count >= SWAP_MIN and dn >= DAYS_MIN then
			local id = L.idOf(c)
			if id then n = n + 1; out[n] = { id = id, score = count, from = "passed over", days = dn } end
		end
	end
	return n
end

-- An undo of the addon putting this item on is the plainest "not this, not here" there is: the
-- player took off the very thing a rule had just equipped.
function L.itemUndone(slot, item, out)
	local n = 0
	for k = #out, 1, -1 do out[k] = nil end
	if not safe(slot, "number") or not safe(item, "number") then return 0 end
	local seen, uDays = {}, {}
	for i = 1, L.eventCount() do
		local ev = L.eventAt(i)
		if ev and ev.s == slot and ev.kind == "hand" and ev.undo and ev.off == item and ev.v then
			local day = ev.t and math.floor(ev.t / 3600) or nil
			for part in ev.v:gmatch("[^,]+") do
				local c = tonumber(part)
				if c then
					seen[c] = (seen[c] or 0) + 1
					if day then uDays[c] = uDays[c] or {}; uDays[c][day] = true end
				end
			end
		end
	end
	for c, count in pairs(seen) do
		local dn = occasions(uDays[c])
		if count >= SWAP_MIN and dn >= DAYS_MIN then
			local id = L.idOf(c)
			if id then n = n + 1; out[n] = { id = id, score = count + 10, from = "undone", days = dn } end
		end
	end
	return n
end

----------------------------------------------------------------------------------------------------
-- What the item says about itself
--
-- The only source that works on day one, and the least specific: it describes the item, not this
-- player. A short, data-driven table -- a long one would be a pile of guesses about wording, and
-- wrong guesses here put conditions in front of someone that have nothing to do with their item.
--
-- Creature types are the strongest of these: an item that names Undead almost always does something
-- to undead, and the catalogue has that condition exactly.
local TEXT_RULES = {
	{ words = { "undead" },            id = "type:undead" },
	{ words = { "demon" },             id = "type:demon" },
	{ words = { "beast" },             id = "type:beast" },
	{ words = { "dragonkin" },         id = "type:dragonkin" },
	{ words = { "elemental" },         id = "type:elemental" },
	{ words = { "humanoid" },          id = "type:humanoid" },
	{ words = { "giant" },             id = "type:giant" },
	{ words = { "critter" },           id = "type:critter" },
	{ words = { "mechanical" },        id = "type:mechanical" },
	{ words = { "at night", "during the night", "nighttime" }, id = "night" },
	{ words = { "during the day", "daytime", "in daylight" },  id = "day" },
	{ words = { "fishing" },           id = "fishing" },
	{ words = { "mining" },            id = "gather:mining" },
	{ words = { "herbalism" },         id = "gather:herbalism" },
	{ words = { "skinning" },          id = "gather:skinning" },
	-- movement: the wording varies, so a few forms of each rather than one
	{ words = { "mount speed", "mounted speed", "riding skill", "while mounted" }, id = "mounted" },
	{ words = { "swim speed", "swimming speed", "water breathing", "underwater" }, id = "swimming" },
}

-- Cached per item for the session: the tooltip is read once, and a second look costs a protected
-- call for an answer that cannot have changed.
local textSeen = {}

local function itemText(item)
	if textSeen[item] ~= nil then return textSeen[item] end
	textSeen[item] = false
	-- Never in combat: the reading is for a window somebody has open, and nothing here is worth a
	-- protected call during a fight.
	if E.inCombatNow and E.inCombatNow() then textSeen[item] = nil; return false end
	if not (C_TooltipInfo and C_TooltipInfo.GetItemByID) then return false end
	local ok, data = pcall(C_TooltipInfo.GetItemByID, item)
	if not ok or type(data) ~= "table" or type(data.lines) ~= "table" then return false end
	-- The whole walk is protected and every line checked: a hidden line must not even be indexed,
	-- and `lower()` on one would raise exactly as a concatenation does.
	local okWalk, text = pcall(function()
		local parts = {}
		for i = 1, #data.lines do
			local line = data.lines[i] and data.lines[i].leftText
			if safe(line, "string") then parts[#parts + 1] = line:lower() end
		end
		return table.concat(parts, " ")
	end)
	if not okWalk or type(text) ~= "string" or text == "" then return false end
	textSeen[item] = text
	return text
end
L.itemText = itemText

-- Conditions the item's own text points at, plus any place the catalogue knows by name. Scored below
-- everything measured: the text is about the item, and the history is about this player.
function L.itemFromText(item, out)
	local n = 0
	for k = #out, 1, -1 do out[k] = nil end
	if not safe(item, "number") then return 0 end
	local text = itemText(item)
	if type(text) ~= "string" then return 0 end
	local had = {}
	for _, rule in ipairs(TEXT_RULES) do
		for _, w in ipairs(rule.words) do
			if not had[rule.id] and text:find(w, 1, true) then
				had[rule.id] = true
				n = n + 1
				out[n] = { id = rule.id, score = 0.5, from = "its text" }
			end
		end
	end
	-- Terrain the item's effect is tied to, in the game's own families.
	if ns.terrainOfItem then
		local okT, fams = pcall(ns.terrainOfItem, item)
		if okT and type(fams) == "table" then
			for _, f in ipairs(fams) do
				local id = "biome:" .. tostring(f.fam)
				if not had[id] then
					had[id] = true
					n = n + 1
					out[n] = { id = id, score = 0.7, from = "its text" }
				end
			end
		end
	end
	-- A place named in the text, but only one the catalogue already knows: inventing a place id from
	-- an item's flavour text would offer a condition that can never hold.
	if ns.cat and ns.cat.placesNamedIn then
		local okP, places = pcall(ns.cat.placesNamedIn, text)
		if okP and type(places) == "table" then
			for _, id in ipairs(places) do
				if not had[id] then
					had[id] = true
					n = n + 1
					out[n] = { id = id, score = 0.6, from = "its text" }
				end
			end
		end
	end
	return n
end

----------------------------------------------------------------------------------------------------
-- The three sources, merged
--
-- They are not comparable by score: one is a count of deliberate acts, one a ratio, one a flat guess
-- from wording. So the source decides the order and the score only breaks ties within it. What the
-- player did by hand comes first, what they were wearing second, what the item says last -- which is
-- also the order of how much each one knows about this player rather than about this item.
local SOURCE_RANK = { undone = 4, ["passed over"] = 3, equipped = 3, removed = 3, worn = 2, ["its text"] = 1 }

-- One of each complement pair, and the narrower of a place pair. Both are the same idea: two
-- suggestions that answer one question are one suggestion, and the better-evidenced of them wins
-- because the list is already in that order when this runs.
--
-- An evening in a battleground makes `battleground`, `inst:arathi basin`, `zone:arathi basin`,
-- `raidgroup`, `enemyplayer` and `enemy` all come out at a lift of about 2.2 for every item worn
-- during it -- six suggestions saying one thing. They are not six facts; they are one fact at six
-- levels of detail, and a row that showed all of them would report where the player was that evening
-- rather than anything about the item.
--
-- So each family collapses to its single best-evidenced member. "Where you are" includes the kind of
-- place and the named place: they are the same question.
local COMPLEMENT = {
	mounted = "move", swimming = "move", onfoot = "move", taxi = "move",
	dead = "deadness", skinnable = "deadness", alive = "deadness",
	solo = "group", party = "group", raidgroup = "group",
	enemy = "hostility", enemyplayer = "hostility",
	world = "where", dungeon = "where", raid = "where", battleground = "where", arena = "where",
	indoors = "inside", outdoors = "inside",
	target = "has target", notarget = "has target",
	day = "time", night = "time",
}

-- The families whose members are a prefix rather than a fixed word.
local COMPLEMENT_FAMILY = { zone = "where", sub = "where", inst = "where", tl = "tlevel",
	level = "tlevel", type = "kind", recent = "kind", near = "kind", name = "named" }

-- Conditions already named by another rule for this same item in this slot. Offering one again is
-- offering to write down something the player has already written, which reads as the suggestion
-- not knowing what they have done.
local function alreadyRuled(slot, item, skipId)
	local have = {}
	local okList, excs = pcall(E.exceptionsOf, slot)
	if not okList or type(excs) ~= "table" then return have end
	for _, e in ipairs(excs) do
		if e and e.id ~= skipId then
			local names = false
			local okItems, items = pcall(E.itemsOf, e)
			if okItems and type(items) == "table" then
				for _, iid in ipairs(items) do if iid == item then names = true; break end end
			end
			if names then
				for _, when in ipairs(E.linesOf(e)) do
					for _, w in ipairs(when) do
						if type(w.id) == "string" then have[w.id] = true end
					end
				end
			end
		end
	end
	return have
end

-- The instance or battleground a subzone sits inside, read off the snapshots themselves: among the
-- ones where that subzone held, which instance-level condition held as well, nearly always.
--
-- A battleground's bases clear the lift threshold easily -- one trinket worn across a match
-- correlates with every base -- while "battleground" and the instance's own name sit near the
-- session's baseline and are filtered out before the place rule ever sees them. So dropping the
-- subzones leaves nothing, and keeping the best of them is the very answer the rule exists to avoid.
-- Lifting one to the thing it is inside says what the player would have said: not "at the Farm" but
-- "in Arathi Basin".
local function instanceOver(subId)
	local idx = byId[subId]
	if not idx then return nil end
	local INSTANCE_KIND = { battleground = true, arena = true, dungeon = true, raid = true }
	local withSub, counts = 0, {}
	for i = 1, #db.snaps do
		local snap = L.snapAt(i)
		if snap then
			local here, ids = false, {}
			for part in snap.v:gmatch("[^,]+") do
				local c = tonumber(part)
				if c then
					ids[#ids + 1] = c
					if c == idx then here = true end
				end
			end
			if here then
				withSub = withSub + 1
				for _, c in ipairs(ids) do
					local id = L.idOf(c)
					if id and (INSTANCE_KIND[id] or id:find("^inst:")) then
						counts[id] = (counts[id] or 0) + 1
					end
				end
			end
		end
	end
	if withSub == 0 then return nil end
	-- The named instance is worth more than the kind: "in Arathi Basin" says more than "in a
	-- battleground", and both are the middle level rather than a corner of the map.
	local best, bestN = nil, 0
	for id, c in pairs(counts) do
		if c >= withSub * 0.8 then
			local better = (not best)
				or (id:find("^inst:") and not best:find("^inst:"))
				or (c > bestN and (id:find("^inst:") ~= nil) == (best:find("^inst:") ~= nil))
			if better then best, bestN = id, c end
		end
	end
	return best
end

-- Everything worth offering about this item in this slot, best first. `action` picks the direction:
-- a Never worn rule wants the reasons not to wear it, which are different evidence and not merely
-- the same evidence negated.
function L.forItem(slot, item, action, skipId, out)
	for k = #out, 1, -1 do out[k] = nil end
	if not safe(slot, "number") or not safe(item, "number") then return 0 end
	local parts = {}
	local buf = {}
	local function take(count)
		-- Every field, not the three the ordering needs: the counts behind a suggestion are what
		-- `/gr why` turns into words, and copying only id/score/from leaves it reporting "0 of 0
		-- times it was on" under a lift of five.
		for i = 1, count do
			local src, copy = buf[i], {}
			for k, v in pairs(src) do copy[k] = v end
			parts[#parts + 1] = copy
		end
	end
	if action == "never" then
		-- No snapshot source here, so nothing to exclude. The mirror of "discount wear an existing
		-- rule explains" would be "discount wear a Never rule explains" -- but the Never direction
		-- does not read snapshots at all: it reads what the player did (undid an equip, or reached
		-- past the item while it was available), and a Never rule means the addon never put the item
		-- on in the first place, so there is no wear of its making to discount. Adding the lift here
		-- to have something to exclude would add evidence of the wrong sign: a high lift says a
		-- condition goes with wearing the item, which is an argument for it, not against.
		take(L.itemUndone(slot, item, buf))
		take(L.itemAgainst(slot, item, buf))
		take(L.itemFromSwaps(slot, item, buf, true))
	else
		take(L.itemFromSwaps(slot, item, buf, false))
		take(L.itemLift(slot, item, buf))
		take(L.itemFromText(item, buf))
	end
	table.sort(parts, function(a, b)
		local ra, rb = SOURCE_RANK[a.from] or 0, SOURCE_RANK[b.from] or 0
		if ra ~= rb then return ra > rb end
		if a.score ~= b.score then return a.score > b.score end
		return a.id < b.id
	end)
	local ruled = alreadyRuled(slot, item, skipId)
	-- What was withheld, and why. A condition left out because another rule for this item already
	-- uses it is not the same as one nothing is known about, and `/gr why` has to be able to say
	-- which -- otherwise the answer looks like ignorance where it is actually deference. Built from
	-- the rules themselves, not from whichever candidates happened to survive: a rule often accounts
	-- for all the wear, so the candidate list is empty and there is nothing left to mark as withheld,
	-- while "it is already in a rule here" is precisely the thing worth saying.
	L.lastWithheld = {}
	for id in pairs(ruled) do
		L.lastWithheld[#L.lastWithheld + 1] = { id = id, why = "already in a rule here" }
	end
	table.sort(L.lastWithheld, function(a, b) return a.id < b.id end)
	-- Which level of place to offer. Keeping whichever has the best evidence picks a subzone almost
	-- every time -- the most specific level, and the one "place at the middle level" exists to avoid.
	-- A battleground's bases are subzones, so a single trinket worn across one match correlates with
	-- every base in it, and the answer comes out as "at the Farm" when the fact is "in Arathi Basin".
	--
	-- Inside an instance or a battleground the named place and its kind are the whole of what is
	-- worth saying, and its subzones are never anything but where the player happened to stand. In
	-- the open world the zone is the middle level, and a subzone has to earn its place: twice the
	-- zone's lift, and seen on more than one occasion.
	do
		local INSTANCE_KIND = { battleground = true, arena = true, dungeon = true, raid = true }
		local inst, zone, best = nil, nil, nil
		for _, e in ipairs(parts) do
			if INSTANCE_KIND[e.id] or e.id:find("^inst:") then
				if not inst or e.score > inst.score then inst = e end
			elseif e.id:find("^zone:") then
				if not zone or e.score > zone.score then zone = e end
			end
		end
		if inst then
			-- An instance is in play: keep the best of kind-or-name and drop every other place.
			best = inst
		elseif zone then
			best = zone
			for _, e in ipairs(parts) do
				-- No occasion check here: `itemLift` has already refused anything not seen on
				-- DAYS_MIN separate occasions, so a subzone that reaches this point has cleared
				-- it. A second copy of that test would read as a safeguard while being
				-- unreachable, which is worse than no safeguard: it cannot be wrong, so nothing
				-- can show it is right.
				if e.id:find("^sub:") and e.score >= zone.score * 2 then
					if not best or best == zone or e.score > best.score then best = e end
				end
			end
		else
			-- Only subzones, with nothing coarser that cleared the threshold. The best of them
			-- stands -- but if it sits inside an instance, what is offered is the instance.
			for _, e in ipairs(parts) do
				if e.id:find("^sub:") and (not best or e.score > best.score) then best = e end
			end
			if best then
				local over = instanceOver(best.id)
				if over then
					best.id = over
					best.lifted = true
				end
			end
		end
		for i = #parts, 1, -1 do
			local id = parts[i].id
			local isPlace = INSTANCE_KIND[id] or id:find("^inst:") or id:find("^zone:") or id:find("^sub:")
			if isPlace and parts[i] ~= best then table.remove(parts, i) end
		end
	end
	local seen, group = {}, {}
	local n = 0
	for _, e in ipairs(parts) do
		local fam = e.id:match("^(%a+)[:<>]")
		local g = COMPLEMENT[e.id] or (fam and COMPLEMENT_FAMILY[fam])
		if not seen[e.id] and not ruled[e.id] and not (g and group[g]) then
			seen[e.id] = true
			if g then group[g] = true end
			n = n + 1
			out[n] = e
		end
	end
	return n
end
