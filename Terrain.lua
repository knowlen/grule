-- `/gr terrain`: an optional read-only research command. It runs only when it is typed. It equips
-- nothing, changes nothing and decides nothing: it reads what the client will say about where the
-- player is standing, writes what it saw to the saved file, and prints a summary.
--
-- Endgame loot on this server keys off terrain families -- Forest and Grassland, Snowy, Mountainous,
-- Marsh and Swamp, Desert, Volcanic, Haunted, Wasteland, Cavernous or Underground, in or on Water --
-- and the game does not name the one the player is standing in. Onyxia's Lair is the example: it
-- sits inside Dustwallow Marsh and is not Marsh. So the command is here to find out what can be
-- observed, before any condition is built on top of it.
--
--   /gr terrain              what can be read here, now
--   /gr terrain watch        log a line whenever the place, a terrain aura or a watched stat changes
--   /gr terrain stop         stop watching
--   /gr terrain log          print the last lines of the log
--   /gr terrain clear        forget the log
--
-- Everything is pcall-guarded and secret-safe: the readings this needs are exactly the ones the
-- client hides in instances and battlegrounds, which is where the interesting terrain is.

local ADDON, ns = ...

local E = ns.E
local L = ns.learn

local WATCH_MAX = 300       -- lines kept in the log

-- Shared with Learn.lua rather than copied: one definition of "this value cannot be used".
local function safe(v, want)
	if L and L.safe then return L.safe(v, want) end
	if v == nil then return nil end
	if issecretvalue and issecretvalue(v) then return nil end
	if type(v) ~= want then return nil end
	return v
end

local function read(want, fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, v = pcall(fn, ...)
	if not ok then return nil end
	return safe(v, want)
end

----------------------------------------------------------------------------------------------------
-- The terrain wording in an item's own text

local PHRASES = {
	{ pat = "forest",      fam = "forest" },
	{ pat = "grassland",   fam = "forest" },
	{ pat = "snow",        fam = "snow" },
	{ pat = "mountainous", fam = "mountain" },
	{ pat = "marsh",       fam = "marsh" },
	{ pat = "swamp",       fam = "marsh" },
	{ pat = "desert",      fam = "desert" },
	{ pat = "volcanic",    fam = "volcanic" },
	{ pat = "haunted",     fam = "haunted" },
	{ pat = "wasteland",   fam = "waste" },
	{ pat = "cavernous",   fam = "cave" },
	{ pat = "underground", fam = "cave" },
}

-- The families an item's tooltip names, and the phrase that said so. Only wording that ties the
-- effect to an area counts: an item that merely mentions snow is not a terrain item.
function ns.terrainOfItem(item)
	if not safe(item, "number") then return nil end
	local text = L and L.itemText and L.itemText(item)
	if type(text) ~= "string" then return nil end
	if not text:find("area", 1, true) then return nil end
	local fams, seen = {}, {}
	for _, p in ipairs(PHRASES) do
		if not seen[p.fam] and text:find(p.pat, 1, true) then
			seen[p.fam] = true
			fams[#fams + 1] = { fam = p.fam, phrase = p.pat }
		end
	end
	if #fams == 0 then return nil end
	return fams
end

----------------------------------------------------------------------------------------------------
-- Where the player is, at the finest grain this client offers
--
-- The area id is the most useful reading here. `C_Map.GetBestMapForUnit` gives a map,
-- GetPlayerMapPosition a position in it, and `C_MapExplorationInfo.GetExploredAreaIDsAtPosition`
-- turns the two into the area ids the player is standing in -- finer than the subzone string and,
-- unlike it, a number a table can be keyed by. AreaTable shows why that matters: Onyxia's Lair is
-- area 2159 with a parent of 0, so it is not nested under Dustwallow Marsh at all, and no amount of
-- zone or subzone nesting would ever place it.

local placeBuf = {}

function ns.terrainPlace()
	local p = placeBuf
	for k in pairs(p) do p[k] = nil end
	local C = C_Map
	if C then
		p.map = read("number", C.GetBestMapForUnit, "player")
		if p.map then
			local okInfo, info = pcall(C.GetMapInfo, p.map)
			if okInfo and type(info) == "table" then p.mapName = safe(info.name, "string") end
			local okPos, pos = pcall(C.GetPlayerMapPosition, p.map, "player")
			if okPos and type(pos) == "table" then
				local okXY, x, y = pcall(function() return pos:GetXY() end)
				if okXY then p.x, p.y = safe(x, "number"), safe(y, "number") end
			end
			-- the area ids, if this client will give them
			if p.x and p.y and C_MapExplorationInfo and C_MapExplorationInfo.GetExploredAreaIDsAtPosition then
				local okA, ids = pcall(C_MapExplorationInfo.GetExploredAreaIDsAtPosition, p.map, pos)
				if okA and type(ids) == "table" then
					local list = {}
					for _, id in ipairs(ids) do
						if safe(id, "number") then
							local name = read("string", C.GetAreaInfo, id)
							list[#list + 1] = id .. (name and ("=" .. name) or "")
						end
					end
					if #list > 0 then p.areas = table.concat(list, " ") end
				end
			end
		end
	end
	p.zone = read("string", GetRealZoneText)
	p.sub = read("string", GetSubZoneText)
	p.mini = read("string", GetMinimapZoneText)
	local okI, _, kind, _, _, _, _, _, instID = pcall(GetInstanceInfo)  -- name, instanceType, ..., instanceID (8th)
	if okI then
		p.instKind = safe(kind, "string")
		p.instID = safe(instID, "number")
	end
	local okIn, indoors = pcall(IsIndoors)
	if okIn then p.indoors = safe(indoors, "boolean") end
	local okSw, swim = pcall(IsSwimming)
	if okSw then p.swimming = safe(swim, "boolean") end
	return p
end

-- One short string standing for the place, for spotting a change without comparing every field.
function ns.terrainPlaceKey()
	local p = ns.terrainPlace()
	return table.concat({ tostring(p.map), tostring(p.areas), tostring(p.sub or p.mini),
		tostring(p.instID), tostring(p.indoors) }, "/")
end

----------------------------------------------------------------------------------------------------
-- Auras, and which of them are terrain bonuses
--
-- Auras can be secret. The predicate is asked first, the walk is guarded, and nothing is read in
-- combat: a reading for research is never worth a risk taken during a fight.

function ns.terrainAuras(out)
	local n = 0
	for k = #out, 1, -1 do out[k] = nil end
	if E and E.inCombatNow and E.inCombatNow() then return 0, "in combat" end
	if C_Secrets and C_Secrets.ShouldAurasBeSecret then
		local okS, secret = pcall(C_Secrets.ShouldAurasBeSecret)
		if okS and secret then return 0, "the game is hiding auras here" end
	end
	local UA = C_UnitAuras
	if not (UA and UA.GetAuraDataByIndex) then return 0, "no C_UnitAuras.GetAuraDataByIndex" end
	for i = 1, 40 do
		local okA, data = pcall(UA.GetAuraDataByIndex, "player", i, "HELPFUL")
		if not okA or type(data) ~= "table" then break end
		local id = safe(data.spellId, "number")
		local name = safe(data.name, "string")
		if id or name then
			n = n + 1
			out[n] = { id = id, name = name, terrain = id and ns.terrainSpells and ns.terrainSpells[id] or nil }
		end
	end
	return n
end

----------------------------------------------------------------------------------------------------
-- The stats a terrain bonus moves
--
-- The other way a terrain bonus can be observed: if it is not an aura that can be read, it is a
-- number that jumps when the terrain changes, so every stat is recorded and the changes compared.

local SCHOOLS = { "physical", "holy", "fire", "nature", "frost", "shadow", "arcane" }

function ns.terrainStats(out)
	for k in pairs(out) do out[k] = nil end
	for i = 1, 5 do
		local okS, base, stat = pcall(UnitStat, "player", i)
		if okS then out["stat" .. i] = safe(stat, "number") or safe(base, "number") end
	end
	local okAP, ap, pos, neg = pcall(UnitAttackPower, "player")
	if okAP then
		local a, b, c = safe(ap, "number"), safe(pos, "number"), safe(neg, "number")
		if a then out.ap = a + (b or 0) + (c or 0) end
	end
	if GetSpellBonusDamage then
		for i = 2, 7 do
			out["sp" .. SCHOOLS[i]] = read("number", GetSpellBonusDamage, i)
		end
	end
	out.heal = read("number", GetSpellBonusHealing)
	out.crit = read("number", GetCritChance)
	out.spellCrit = read("number", GetSpellCritChance, 2)
	return out
end

local function statKey(t)
	local keys = {}
	for k in pairs(t) do keys[#keys + 1] = k end
	table.sort(keys)
	local parts = {}
	for _, k in ipairs(keys) do parts[#parts + 1] = k .. "=" .. tostring(t[k]) end
	return table.concat(parts, ",")
end

----------------------------------------------------------------------------------------------------
-- The report

local auraBuf, statBuf = {}, {}

local function db()
	local d = GruleCharDB
	if not d then return nil end
	if type(d.terrain) ~= "table" then d.terrain = {} end
	return d.terrain
end

-- Worn and bagged items whose own text names a terrain family.
local function terrainItems(out)
	local n = 0
	local seen = {}
	local function look(id, where)
		if not safe(id, "number") or seen[id] then return end
		seen[id] = true
		local fams = ns.terrainOfItem(id)
		if fams then
			local parts = {}
			for _, f in ipairs(fams) do parts[#parts + 1] = f.fam .. " (\"" .. f.phrase .. "\")" end
			n = n + 1
			out[n] = { id = id, where = where, fams = table.concat(parts, ", "),
				name = (E.itemName and E.itemName(id)) or tostring(id) }
		end
	end
	for _, slot in ipairs(E.ORDER or {}) do look(read("number", E.wornId, slot), "worn") end
	for bag = 0, 4 do
		local size = read("number", C_Container and C_Container.GetContainerNumSlots or nil, bag) or 0
		for i = 1, size do
			local getID = C_Container and C_Container.GetContainerItemID
			look(read("number", getID, bag, i), "bag")
		end
	end
	return n
end

function ns.terrainReport()
	local out = {}
	local t = db()
	local p = ns.terrainPlace()
	out[#out + 1] = ("place: map %s (%s), zone %s, sub %s, minimap %s"):format(
		tostring(p.map), tostring(p.mapName), tostring(p.zone), tostring(p.sub), tostring(p.mini))
	out[#out + 1] = ("areas: %s"):format(tostring(p.areas))
	out[#out + 1] = ("instance: kind %s id %s; indoors %s, swimming %s"):format(
		tostring(p.instKind), tostring(p.instID), tostring(p.indoors), tostring(p.swimming))

	local items = {}
	local ni = terrainItems(items)
	if ni == 0 then
		out[#out + 1] = "terrain items: none worn or in the bags."
	else
		out[#out + 1] = ("terrain items: %d"):format(ni)
		for i = 1, ni do
			local it = items[i]
			out[#out + 1] = ("  %s (%s, %s): %s"):format(it.name, it.id, it.where, it.fams)
		end
	end

	local na, why = ns.terrainAuras(auraBuf)
	if why then
		out[#out + 1] = "auras: not read -- " .. why
	else
		local flagged = 0
		for i = 1, na do if auraBuf[i].terrain then flagged = flagged + 1 end end
		out[#out + 1] = ("auras: %d readable, %d of them a known terrain bonus"):format(na, flagged)
		for i = 1, na do
			local a = auraBuf[i]
			if a.terrain then
				out[#out + 1] = ("  TERRAIN %s (%s) -> %s"):format(tostring(a.name), tostring(a.id),
					table.concat(a.terrain, ", "))
			end
		end
	end

	ns.terrainStats(statBuf)
	out[#out + 1] = "stats: " .. statKey(statBuf)
	local known = 0
	for _ in pairs(ns.terrainSpells or {}) do known = known + 1 end
	out[#out + 1] = ("%d terrain spells known; %d line(s) logged; watching: %s"):format(
		known, t and #(t.log or {}) or 0, tostring(t and t.watch == true))

	if t then
		t.last = { when = date("%Y-%m-%d %H:%M:%S"), place = p.areas or p.sub or p.zone,
			stats = statKey(statBuf) }
	end
	return out
end

----------------------------------------------------------------------------------------------------
-- Watching

local lastPlace, lastStats, lastAuras

local function auraKey()
	local n, why = ns.terrainAuras(auraBuf)
	if why then return "?" end
	local parts = {}
	for i = 1, n do
		if auraBuf[i].terrain then parts[#parts + 1] = tostring(auraBuf[i].id) end
	end
	table.sort(parts)
	return table.concat(parts, ",")
end

local function logLine(text)
	local t = db()
	if not t then return end
	if type(t.log) ~= "table" then t.log = {} end
	t.log[#t.log + 1] = date("%H:%M:%S ") .. text
	while #t.log > WATCH_MAX do table.remove(t.log, 1) end
end

-- Called from the engine's own tick while watching. Read-only, out of combat, and it writes a line
-- only when something actually moved: a log of every second would bury the one change that matters.
function ns.terrainTick()
	local t = db()
	if not t or not t.watch then return end
	if E and E.inCombatNow and E.inCombatNow() then return end
	local place = ns.terrainPlaceKey()
	local auras = auraKey()
	ns.terrainStats(statBuf)
	local stats = statKey(statBuf)
	if place ~= lastPlace then
		local p = ns.terrainPlace()
		logLine(("PLACE %s | areas %s | sub %s | inst %s"):format(tostring(p.mapName),
			tostring(p.areas), tostring(p.sub), tostring(p.instID)))
		lastPlace = place
	end
	if auras ~= lastAuras then
		logLine("TERRAIN AURAS " .. (auras ~= "" and auras or "(none)"))
		lastAuras = auras
	end
	if stats ~= lastStats then
		-- only what moved, or the line is unreadable
		if lastStats then
			local was = {}
			for pair in lastStats:gmatch("[^,]+") do
				local k, v = pair:match("^([^=]+)=(.*)$")
				if k then was[k] = v end
			end
			local moved = {}
			for pair in stats:gmatch("[^,]+") do
				local k, v = pair:match("^([^=]+)=(.*)$")
				if k and was[k] ~= v then moved[#moved + 1] = k .. " " .. tostring(was[k]) .. "->" .. v end
			end
			if #moved > 0 then logLine("STATS " .. table.concat(moved, ", ")) end
		end
		lastStats = stats
	end
end

function ns.terrainWatch(on)
	local t = db()
	if not t then return end
	t.watch = on and true or nil
	lastPlace, lastStats, lastAuras = nil, nil, nil
	if on then ns.terrainTick() end
end

function ns.terrainClear()
	local t = db()
	if t then t.log = {} end
end

function ns.terrainLog()
	local t = db()
	return (t and t.log) or {}
end
