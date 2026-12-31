-- Grule condition catalogue: what the window's "While" and "if" controls offer. The menus, what a
-- chip reads as, the typed search, "Like right now", and the "never fires" warning. No frames here.

local ADDON, ns = ...
ns = ns or {}
local E = ns.E
local C = {}
ns.cat = C

local function cap(a, b) return a:upper() .. b end
local function title(s)
	return (s:gsub("(%a)([%w']*)", cap))
end

-- One wording per condition, wherever it is shown (editor chips, exception rows, trigger rows, the
-- typed matches): "<subject> <is|are> [not] <value>". Values are lower case unless they are a name
-- (a place, a creature, a spell).
local SUBJECT = { place = "Place", target = "Target", range = "Target", recent = "Recent targets", move = "You", group = "You",
	bags = "Bags", time = "It", spec = "Your spec", self = "You", gather = "You", near = "Nearby enemies",
	biome = "Biome" }   -- a biome is a place to the engine and reads as its own subject
local PLURAL = { recent = true, move = true, group = true, bags = true, self = true, gather = true, near = true }
local VALUE = {
	place = "anywhere", world = "the open world", dungeon = "any dungeon", raid = "any raid", battleground = "any battleground",
	arena = "any arena", indoors = "indoors", outdoors = "outdoors",
	notarget = "none", target = "any", alive = "alive", dead = "dead", skinnable = "skinnable", elite = "elite or boss",
	enemy = "an enemy", enemyplayer = "an enemy player",
	mounted = "mounted", swimming = "swimming", onfoot = "on foot", taxi = "on a flight path",
	solo = "solo", party = "in a party", raidgroup = "in a raid group",
	bagsfull = "full", day = "day", night = "night",
	resting = "resting", pvp = "flagged for PvP", stealthed = "stealthed", fishing = "holding a fishing pole",
	crafting = "crafting",
}
-- The terrain families the game's items speak of, in the items' own words.
local BIOME = { forest = "forest or grassland", snow = "snowy", mountain = "mountainous", marsh = "marsh or swamp",
	desert = "desert", volcanic = "volcanic", haunted = "haunted", waste = "wasteland",
	cave = "cavernous or underground", city = "a city" }
local BIOME_ORDER = { "forest", "snow", "mountain", "marsh", "desert", "volcanic", "haunted", "waste", "cave", "city" }
local FORM = { bear = "in Bear Form", cat = "in Cat Form", travel = "in Travel Form", aquatic = "in Aquatic Form",
	moonkin = "in Moonkin Form", ghostwolf = "in Ghost Wolf form" }
local FORM_CLASS = { DRUID = { "bear", "cat", "travel", "aquatic", "moonkin" }, SHAMAN = { "ghostwolf" } }
local GATHER = { mining = "at an ore vein", herbalism = "at a herb", skinning = "at a skinnable corpse" }
local GATHER_ORDER = { "herbalism", "mining", "skinning" }
-- creature types that are count nouns: "Target is a beast", "Recent targets are mostly beasts"
local COUNT = { beast = true, critter = true, demon = true, giant = true, humanoid = true }
local TYPES = { "Beast", "Critter", "Demon", "Dragonkin", "Elemental", "Giant", "Humanoid", "Mechanical", "Undead" }
-- Instance maps of the classic world (GetRealZoneText(id) names them in the client's language).
local DUNGEONS = { 389, 36, 43, 33, 34, 48, 90, 47, 189, 129, 70, 209, 349, 109, 230, 229, 429, 329, 289 }
local RAIDS = { 409, 249, 469, 309, 509, 531, 533 }
local BATTLEGROUNDS = { 489, 529, 30 }

-- A spec group in words: "Main spec", or "Off spec (Holy)" when the client will name the tree it
-- has most of its points in. See E.specTree for why that name is so often missing here.
function C.specName(group)
	local base = (E.SPEC_LABEL and E.SPEC_LABEL[group]) or ("spec " .. tostring(group))
	local tree = E.specTree and E.specTree(group)
	return tree and (base .. " (" .. tree .. ")") or base
end

-- A condition in parts: subject, value, and the two words between them ("is" / "is not").
-- Worked out once per id.
local partsOf = {}
local function parts(id)
	-- Reachable with no id from anything that hands over a condition it did not make itself: a
	-- pasted clipboard, chat, damaged settings. One wording for all of them beats a thrown error
	-- out of a repaint.
	if type(id) ~= "string" then return "?", "(nothing)" end
	local var = E.varOf(id)
	local subject = SUBJECT[var] or "?"
	if VALUE[id] then return subject, VALUE[id] end
	local p, rest = id:match("^(%a+):(.+)$")
	if p == "spec" then return subject, C.specName(tonumber(rest)) end
	if p == "level" then return subject, "level " .. rest end
	-- The bounds read as the chip's value, so the chip is "Target | is | over level 50" and its
	-- negation "Target | is not | over level 50", with no further wording needed.
	local sign, bound = id:match("^level([<>])(%d+)$")
	if sign then return subject, (sign == ">" and "over level " or "under level ") .. bound end
	-- The relative target-level buckets the state vector uses instead of an exact level. Without
	-- wording of their own they read as "? | Skull", because the prefix names no variable.
	local bucket = id:match("^tl:(.+)$")
	if bucket then
		return SUBJECT.target or "Target",
			(bucket == "none" and "no target")
			or (bucket == "skull" and "a skull")
			or (bucket == "same" and "about your level")
			or (bucket .. " level than you")
	end
	if p == "biome" then return SUBJECT.biome, BIOME[rest] or rest end
	if p == "form" then return subject, FORM[rest] or ("in " .. title(rest) .. " form") end
	if p == "gather" then return subject, GATHER[rest] or ("at " .. rest) end
	if p == "near" then rest = rest:lower(); return subject, rest .. (COUNT[rest] and "s" or "") end
	if p == "type" then rest = rest:lower(); return subject, (COUNT[rest] and rest ~= "humanoid") and ("a " .. rest) or rest end
	if p == "name" then return subject, "named " .. title(rest) end
	if p == "recent" then rest = rest:lower(); return subject, "mostly " .. rest .. (COUNT[rest] and "s" or "") end
	if p == "within" then return subject, "within " .. rest .. " yards" end
	if p == "reach" then return subject, "in range of " .. title(rest) end
	if rest then return subject, title(rest) end  -- a place by its name
	return subject, id
end
function C.parts(id)
	-- Not cached, and not even looked up: `partsOf[nil] = c` is itself an error, so the guard in
	-- `parts` alone would still throw one line further down.
	if type(id) ~= "string" then
		local subject, value = parts(id)
		return subject, value, "is", "is not"
	end
	if id:find("^spec:") then
		-- Not cached: the tree name arrives with the talents, so the first reading of this -- which
		-- may well be before they are known -- must not become the wording for the session.
		local subject, value = parts(id)
		return subject, value, "is", "is not"
	end
	local c = partsOf[id]
	if not c then
		local subject, value = parts(id)
		local plural = PLURAL[E.varOf(id)] == true and not id:find("^biome:")
		c = { subject, value, plural and "are" or "is", plural and "are not" or "is not" }
		partsOf[id] = c
	end
	return c[1], c[2], c[3], c[4]
end

-- The two words a subject takes between itself and its value, for the chips and for the condition
-- menu's operator row. Keyed by variable, not by id, because a menu column is opened for a whole
-- category before any value is picked: "You are / are not", "Place is / is not".
function C.operators(var)
	local plural = PLURAL[var] == true
	return plural and "are" or "is", plural and "are not" or "is not"
end

-- The whole wording of condition w ({ id, neg }): "Target is not elite or boss".
-- "No target", negated, reads "Target is any" (not "is not none"); the menus offer only "None".
-- `target` is the same pair the other way round: chat can still write it, the window does not.
-- Both halves of a complement pair, so a negated id reads as its partner rather than as a negation:
-- "It is night", not "It is not day". The listed half of each pair is the one the menus offer; the
-- other is still a valid id, so saved rules and conditions typed in chat keep working.
local FLIP = { notarget = "any", target = "none", day = "night", night = "day",
	outdoors = "indoors", indoors = "outdoors" }
-- Condition w in words: subject, the word between, value, and whether it shows as a negation.
function C.words(w)
	local subject, value, is, isNot = C.parts(w.id)
	if w.neg and FLIP[w.id] then return subject, is, FLIP[w.id], false end
	return subject, w.neg and isNot or is, value, w.neg and true or false
end
local sentences, notSentences = {}, {}
function C.label(w)
	-- A spec label is not cached, for the same reason its parts and its phrase are not: the tree name
	-- arrives with the talents and can change with the group.
	if type(w.id) == "string" and w.id:find("^spec:") then
		local subject, word, value = C.words(w)
		return subject .. " " .. word .. " " .. value
	end
	local cache = w.neg and notSentences or sentences
	local s = cache[w.id]
	if not s then
		local subject, word, value = C.words(w)
		s = subject .. " " .. word .. " " .. value
		cache[w.id] = s
	end
	return s
end

-- The short phrase for an exception row's sentence: every phrase has to read as a clause after
-- "while", so the target ones name whose target it is, and the bags and the time are spelled out.
-- The editor's chips, the menus and the typed matches keep the full wording from C.label; this is
-- only for reading a rule back at a glance. The list is in the package README.
local PHRASE = {
	place = "anywhere",  -- readable on its own; C.sentence leaves it out
	world = "in the open world", dungeon = "in any dungeon", raid = "in any raid",
	battleground = "in any battleground", arena = "in any arena", indoors = "indoors", outdoors = "outdoors",
	notarget = "with no target", target = "with a target",
	alive = "your target is alive", dead = "your target is dead", skinnable = "your target is skinnable",
	elite = "your target is elite or boss", enemy = "your target is an enemy",
	enemyplayer = "your target is an enemy player",
	mounted = "mounted", swimming = "swimming", onfoot = "on foot", taxi = "on a flight path",
	solo = "solo", party = "in a party", raidgroup = "in a raid group",
	bagsfull = "your bags are full", day = "it is day", night = "it is night",
	resting = "resting", pvp = "flagged for PvP", stealthed = "stealthed", fishing = "holding a fishing pole",
	crafting = "crafting",
}
-- The subjects a phrase can open with: a second phrase about the same one drops it (C.sentence).
local SUBJECTS = { "your target is ", "your recent targets are ", "your bags are ", "it is " }

-- Where "not" does not simply go in front.
local NOT_PHRASE = { notarget = "with a target", target = "with no target",
	day = "it is night", night = "it is day", outdoors = "indoors", indoors = "outdoors" }
-- "your target is elite or boss" negates inside the clause, not in front of it.
local function negate(p)
	local head, rest = p:match("^(.- is )(.+)$")
	if not head then head, rest = p:match("^(.- are )(.+)$") end
	if head then return head .. "not " .. rest end
	return "not " .. p
end
-- "Place is anywhere" says nothing a sentence needs: it is left out (C.sentence).
local SILENT = { place = true }
local phrases, notPhrases = {}, {}
function C.phrase(w)
	local cache = w.neg and notPhrases or phrases
	local s = cache[w.id]
	if s then return s end
	-- A spec phrase is not cached, for the same reason its parts are not: the tree name arrives with
	-- the talents, and the first reading of it may well be before they are known.
	if type(w.id) == "string" and w.id:find("^spec:") then
		local _, value = C.parts(w.id)
		local phrase = "in " .. value
		return w.neg and negate(phrase) or phrase
	end
	s = PHRASE[w.id]
	if not s then
		local var = E.varOf(w.id)
		local _, value = C.parts(w.id)
		if w.id:find("^biome:") then s = (w.id == "biome:city") and "in a city" or ("in " .. value .. " terrain")
		elseif var == "near" then s = value .. " are nearby"
		elseif var == "place" then s = "in " .. value
		elseif var == "spec" then s = "in " .. value   -- "while in Off spec (Holy)"
		elseif var == "recent" then s = "your recent targets are " .. value
		elseif var == "target" or var == "range" then s = "your target is " .. value
		else s = value end
	end
	if w.neg then s = NOT_PHRASE[w.id] or negate(s) end
	cache[w.id] = s
	return s
end

-- A rule's conditions as one sentence. `groups` is a list of lists: the conditions inside a group
-- all have to hold, and any one group is enough. Today the engine compiles one group; the window is
-- written for several so a later or-rule needs no change.
--
-- One group reads "while mounted, with no target". Several read "while mounted and with no target,
-- or swimming": with an "or" in the sentence a comma is no longer enough to tell the two apart.
-- "with no target" is a clause of its own, so a sentence that starts with one drops the "while".
function C.sentence(groups)
	local out = {}
	for _, g in ipairs(groups) do
		local parts, last = {}, nil
		for _, w in ipairs(g) do
			if not SILENT[w.id] then
				local phrase = C.phrase(w)
				-- Two conditions about the same thing, one after the other, say whose it is once:
				-- "your target is an enemy player, within 35 yards". The subject comes back
				-- as soon as something else is said in between.
				local subject
				for _, pre in ipairs(SUBJECTS) do
					if phrase:sub(1, #pre) == pre then subject = pre; break end
				end
				if subject and last == subject then phrase = phrase:sub(#subject + 1) end
				last = subject
				parts[#parts + 1] = phrase
			end
		end
		if #parts > 0 then out[#out + 1] = parts end
	end
	if #out == 0 then return "always" end
	local join = (#out > 1) and " and " or ", "
	local first = out[1][1]
	local lines = {}
	for i, parts in ipairs(out) do lines[i] = table.concat(parts, join) end
	local body = table.concat(lines, ", or ")
	if first:sub(1, 5) == "with " then return body end
	return "while " .. body
end

-- The value alone, as a menu row under its heading: "Elite or boss".
local function menuValue(id)
	local _, value = C.parts(id)
	return (value:gsub("^%l", string.upper))
end

-- Places known by name: where the player is, the classic instances, the zones of the world map,
-- and whatever the settings already use. { id = , label = , path = }
local places, placesAt
local function addPlace(seen, out, id, label, path)
	if seen[id] then return end
	seen[id] = true
	out[#out + 1] = { id = id, label = label, path = path, key = label:lower() }
end
local function instances(seen, out, ids, path)
	if not GetRealZoneText then return end
	for _, map in ipairs(ids) do
		local ok, name = pcall(GetRealZoneText, map)
		if ok and type(name) == "string" and name ~= "" then
			addPlace(seen, out, "zone:" .. name:lower(), name, path)
		end
	end
end
-- [zone id] = true for the dungeons and raids listed above, by name. Read once.
local instanceZone
local function instanceSet()
	if instanceZone then return instanceZone end
	instanceZone = {}
	if GetRealZoneText then
		for _, list in ipairs({ DUNGEONS, RAIDS }) do
			for _, map in ipairs(list) do
				local ok, name = pcall(GetRealZoneText, map)
				if ok and type(name) == "string" and name ~= "" then instanceZone["zone:" .. name:lower()] = true end
			end
		end
	end
	return instanceZone
end

local tree, treeSpec
-- The lists are kept until something they are made of changes: the place, or the settings.
function C.invalidate()
	places, tree = nil, nil
end

-- Places the catalogue already knows whose name appears in a piece of text. Used for an item whose
-- own words name an instance ("Scholomance", "Maraudon"). Only known places: inventing a place id
-- out of an item's flavour text would offer a condition that can never hold, which is worse than
-- offering nothing. The name has to stand as a word, so "Ironforge" inside a longer word is not a
-- match, and anything under four letters is skipped as too easy to hit by accident.
function C.placesNamedIn(text)
	local out = {}
	if type(text) ~= "string" or text == "" then return out end
	local low = text:lower()
	local seen = {}
	local okList, list = pcall(C.places)
	if not okList or type(list) ~= "table" then return out end
	for _, e in ipairs(list) do
		-- `key` is the place's name already lowered, which addPlace stores for exactly this kind of
		-- matching; the id carries the prefix and is not what appears in a sentence.
		local name = type(e) == "table" and type(e.key) == "string" and e.key or nil
		if name and #name >= 4 and e.id and not seen[e.id] then
			local at = low:find(name, 1, true)
			if at then
				local before = at > 1 and low:sub(at - 1, at - 1) or " "
				local after = low:sub(at + #name, at + #name)
				if not before:match("%a") and not after:match("%a") then
					seen[e.id] = true
					out[#out + 1] = e.id
				end
			end
		end
	end
	return out
end

function C.places()
	if places then return places end
	local seen, out = {}, {}
	-- here first: the zone, then the part of it; the instance only if it has another name than the zone
	local here = {}
	for id in pairs(E.active) do
		local p = id:match("^(%a+):")
		if p == "sub" or p == "zone" or p == "inst" then here[#here + 1] = id end
	end
	table.sort(here, function(a, b)
		local pa, pb = a:sub(1, 1), b:sub(1, 1)  -- z(one) before s(ub) before i(nst)
		if pa ~= pb then return pa > pb end
		return a < b
	end)
	for _, id in ipairs(here) do
		local p, rest = id:match("^(%a+):(.+)$")
		if p ~= "inst" or not seen["zone:" .. rest] then
			addPlace(seen, out, id, title(rest), p == "sub" and "Place > here, part of the zone" or "Place > here")
		end
	end
	instances(seen, out, DUNGEONS, "Place > Dungeon")
	instances(seen, out, RAIDS, "Place > Raid")
	instances(seen, out, BATTLEGROUNDS, "Place > Battleground")
	-- the zones of the world map, where the client lists them
	if C_Map and C_Map.GetMapChildrenInfo then
		for _, world in ipairs({ 947, 946 }) do
			local ok, continents = pcall(C_Map.GetMapChildrenInfo, world, 2, false)
			if ok and type(continents) == "table" then
				for _, cont in ipairs(continents) do
					local ok2, zones = pcall(C_Map.GetMapChildrenInfo, cont.mapID, 3, false)
					if ok2 and type(zones) == "table" then
						for _, z in ipairs(zones) do
							if type(z.name) == "string" and z.name ~= "" then
								addPlace(seen, out, "zone:" .. z.name:lower(), z.name, "Place > " .. tostring(cont.name or "Zone"))
							end
						end
					end
				end
			end
		end
	end
	-- places the settings already name
	local d = E.settings()
	local function used(id)
		local p, rest = id:match("^(%a+):(.+)$")
		if p == "zone" or p == "sub" or p == "inst" then addPlace(seen, out, id, title(rest), "Place > already used") end
	end
	for _, e in pairs(d.exceptions) do
		for _, line in ipairs(E.linesOf(e)) do
			for _, w in ipairs(line) do used(w.id) end
		end
	end
	for _, p in pairs(d.profiles) do
		for _, t in ipairs(p.triggers) do
			if t.place then used(t.place) end
			for _, w in ipairs(t.when) do used(w.id) end
		end
	end
	places = out
	return out
end

-- A row that adds a condition. label: its wording (what the search shows); menu: what the row reads
-- as under its heading. find: what typed text is matched against.
local function leaf(id, find)
	local _, value = C.parts(id)
	return { id = id, label = C.label({ id = id }), menu = menuValue(id), find = (find or value):lower(), tagged = E.outdoorsOnly(id) }
end

-- The cascading menus of the While control. menu: what a row reads as when its group already says
-- the rest ("Recent targets" > "Beast").
-- A spec row, built by hand rather than with leaf() so it can carry every word someone might type
-- for it. Its wording depends on the talents, which arrive after the catalogue is first asked for.
local function specLeaf(group)
	local id = "spec:" .. group
	local _, value = C.parts(id)
	return { id = id, label = C.label({ id = id }), menu = value,
		find = (value .. " spec specialization talents dual " ..
			(group == 1 and "main primary first" or "off second secondary")):lower() }
end

function C.tree()
	-- Rebuilt when the spec's wording changes: the tree name arrives with the talents, so a tree
	-- built before that would carry "Off spec" for the rest of the session.
	local nowSpec = C.specName(1) .. "|" .. C.specName(2)
	if tree and treeSpec == nowSpec then return tree end
	treeSpec = nowSpec
	local kinds, recent = {}, {}
	for i, t in ipairs(TYPES) do
		kinds[i] = leaf("type:" .. t:lower(), t)
		kinds[i].menu = t
		recent[i] = leaf("recent:" .. t:lower())
		recent[i].menu = t  -- the heading says the rest
		-- in the menus the group's row carries the one outdoors tag; the typed list tags each
		kinds[i].noMenuTag, recent[i].noMenuTag = true, true
	end
	local here = {}
	for _, p in ipairs(C.places()) do
		if p.path:find("here", 1, true) then here[#here + 1] = { id = p.id, label = "Here: " .. p.label } end
	end
	local within = {}
	for i, n in ipairs(E.RANGE_STEPS) do within[i] = leaf("within:" .. n) end
	within[#within + 1] = { label = "Spell range...", ask = "reach " }
	-- "Indoors" is not listed: it is exactly "not outdoors" (see the pair table in the README), and
	-- with the operator row the menus do not need both halves of a pair.
	local place = { leaf("world"), leaf("dungeon"), leaf("raid"), leaf("battleground"), leaf("arena"), leaf("outdoors") }
	local biomes = {}
	for i, key in ipairs(BIOME_ORDER) do biomes[i] = leaf("biome:" .. key) end
	place[#place + 1] = { label = "Biome", children = biomes }
	for _, h in ipairs(here) do place[#place + 1] = h end
	-- Nearby enemies by creature type: read off the nameplates, so outdoors only, like the target's.
	local near = {}
	for i, t in ipairs(TYPES) do
		near[i] = leaf("near:" .. t:lower())
		near[i].menu = t
		near[i].noMenuTag = true
	end
	-- What you are doing. The forms offered are the ones this class has.
	local doing = { leaf("resting"), leaf("pvp", "pvp flagged"), leaf("stealthed"), leaf("fishing", "fishing pole"), leaf("crafting") }
	local okClass, _, class = pcall(UnitClass, "player")
	local forms = okClass and FORM_CLASS[class]
	if forms then
		local list = {}
		for i, key in ipairs(forms) do list[i] = leaf("form:" .. key) end
		doing[#doing + 1] = { label = "Form", children = list }
	end
	local gather = {}
	for i, key in ipairs(GATHER_ORDER) do gather[i] = leaf("gather:" .. key) end
	doing[#doing + 1] = { label = "Gathering", var = "gather", children = gather }
	place[#place + 1] = { label = "Named...", ask = "place " }
	-- `var` names the subject a category speaks about, so the menu's operator row can word itself
	-- before any value is picked. "Recent targets" carries its own: it hangs under Target but its
	-- subject is plural, so the row re-words to "are / are not" when it is opened.
	tree = {
		{ label = "Place", var = "place", children = place },
		{ label = "Target", var = "target", children = {
			leaf("notarget", "no target"), leaf("alive"),
			{ label = "Dead", children = { leaf("dead"), leaf("skinnable") } },
			leaf("elite"),
			leaf("enemy", "enemy"), leaf("enemyplayer", "enemy player"),
			{ label = "Distance", children = within },
			{ label = "Level", children = {
				{ label = "Is level...", ask = "level " },
				{ label = "Over level...", ask = "over level " },
				{ label = "Under level...", ask = "under level " },
			} },
			{ label = "Creature type", children = kinds, tagged = true },
			{ label = "Recent targets", var = "recent", children = recent, tagged = true },
			{ label = "Nearby enemies", var = "near", children = near, tagged = true },
			{ label = "Named...", ask = "named ", tagged = true },
		} },
		{ label = "Movement", var = "move", children = { leaf("mounted"), leaf("swimming"), leaf("onfoot"), leaf("taxi") } },
		{ label = "Activity", var = "self", children = doing },
		{ label = "Group", var = "group", children = { leaf("solo"), leaf("party"), leaf("raidgroup") } },
		-- The spec: the one condition a gear manager has to get right.
		{ label = "Spec", var = "spec", children = { specLeaf(1), specLeaf(2) } },
		{ label = "Bags", var = "bags", children = { leaf("bagsfull", "bags full") } },
		{ label = "Time", var = "time", children = { leaf("day") } },  -- night is "not day"
	}
	return tree
end


local PLACE_EVENT = { battleground = "any battleground", arena = "any arena", dungeon = "any dungeon", raid = "any raid",
	world = "the open world", indoors = "a building or cave", outdoors = "the outdoors" }

-- Other words people type for a condition.
local ALSO = { party = "group grouped", raidgroup = "group grouped", solo = "alone group", battleground = "bg pvp",
	arena = "pvp", dungeon = "instance", raid = "instance", bagsfull = "bags inventory full", notarget = "none nothing",
	mounted = "mount riding", onfoot = "walking running", skinnable = "skinning skin dead and skinnable", enemy = "hostile attackable",
	enemyplayer = "pvp hostile player", taxi = "flying flight gryphon wind rider taxi", resting = "inn rested city",
	pvp = "pvp flagged", stealthed = "stealth prowl", fishing = "fish pole rod", crafting = "profession tradeskill craft",
	["gather:mining"] = "mine mining ore node", ["gather:herbalism"] = "herb herbalism gather node",
	["gather:skinning"] = "skin skinning corpse",
	["biome:forest"] = "forest grassland terrain", ["biome:snow"] = "snow terrain", ["biome:mountain"] = "mountain terrain",
	["biome:marsh"] = "marsh swamp terrain", ["biome:desert"] = "desert terrain", ["biome:volcanic"] = "volcanic terrain",
	["biome:haunted"] = "haunted terrain", ["biome:waste"] = "wasteland terrain",
	["biome:cave"] = "cave cavern underground terrain", ["biome:city"] = "city town terrain" }

-- Where typed text sits in a name, and how good a match that is: 1 the name starts with it, 2 one
-- of its words does, 3 it is somewhere inside. Returns rank, from, to; nil when it is not there.
function C.match(key, text)
	local a, b = key:find(text, 1, true)
	if not a then return nil end
	if a == 1 then return 1, a, b end
	local at = a
	while at do
		if not key:sub(at - 1, at - 1):find("[%w']") then return 2, at, at + #text - 1 end
		at = key:find(text, at + 1, true)
	end
	return 3, a, b
end

-- Everything the search can find, flat: { id, label, path, tagged, key (what is matched), off }.
-- off: where the matched words start in the label ("You are " comes before "mounted").
local flat
local function byRank(x, y)
	if x.rank ~= y.rank then return x.rank < y.rank end
	-- Equally good matches: the shorter word first, so "mou" is "mounted" before "mountainous".
	if (x.klen or 0) ~= (y.klen or 0) then return (x.klen or 0) < (y.klen or 0) end
	return x.label < y.label
end
local function flatten()
	flat = {}
	local function walk(list, path)
		for _, n in ipairs(list) do
			if n.children then
				walk(n.children, path and (path .. " > " .. n.label) or n.label)
			elseif n.id and not n.label:find("^Here: ") then
				local _, value = C.parts(n.id)
				-- the highlight only when what was matched is the end of the wording, as written
				local off = (n.find == value:lower()) and (#n.label - #value) or nil
				flat[#flat + 1] = { id = n.id, label = n.label, path = path, tagged = n.tagged, key = n.find, off = off, lower = n.label:lower(), also = ALSO[n.id] }
			end
		end
	end
	walk(C.tree())
	-- The half of a complement pair the menus do not list is still typed for by its own word, and
	-- answers as the listed half negated: one condition, reachable by either name.
	local function half(id, key, path, also)
		local label = C.label({ id = id, neg = true })
		flat[#flat + 1] = { id = id, neg = true, label = label, path = path, key = key, lower = label:lower(), also = also }
	end
	half("notarget", "any target", "Target", "has a target")   -- "any target" is "no target" the other way round
	half("day", "night", "Time", "dark nighttime")
	half("outdoors", "indoors", "Place", "inside building cave")
end

-- What the typed text can mean, best first, at most `limit`. only: "place" for the trigger's place.
-- An entry: { id, label, path, tagged, from, to } with from..to the part of the label that matched.
-- The literal search: what the typed text matches with no operator stripped off it.
local function literalSearch(text, limit, only)
	text = (text or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
	local out = {}
	-- "|" starts the game's colour and picture codes: no name typed here may carry one
	if text == "" or text:find("|", 1, true) then return out end
	limit = limit or 6
	-- "not indoors", or "!indoors" as chat writes it: the same search with every answer the other way
	-- round. `not` in front of an entry that is already a negation ("not any target") flips it back,
	-- so the two readings of a pair cannot both be offered as the same thing.
	local want = text:match("^not%s+(.+)$") or text:match("^!%s*(.+)$")
	if want then
		local out2 = {}
		for _, e in ipairs(literalSearch(want, limit, only)) do
			local neg = not e.neg
			local label = C.label({ id = e.id, neg = neg or nil })
			-- the matched part is found again in the new wording, which is a few letters longer
			local at = label:lower():find(want, 1, true)
			out2[#out2 + 1] = { id = e.id, neg = neg or nil, label = label, path = e.path, tagged = e.tagged,
				from = at or 0, to = at and (at + #want - 1) or 0, rank = e.rank }
		end
		return out2
	end
	local function add(e, from, to, rank)
		out[#out + 1] = { id = e.id, neg = e.neg, label = e.label, path = e.path, tagged = e.tagged or E.outdoorsOnly(e.id), from = from, to = to, rank = rank,
			klen = type(e.key) == "string" and #e.key or nil }
	end
	if not only then
		-- "over 50", "over level 50", "under 20": the bound forms, with "level" optional, so what the
		-- chip says is also what finds it.
		for sign, word in pairs({ [">"] = "over", ["<"] = "under" }) do
			local b = text:match("^" .. word .. "%s+level%s*(%d+)$") or text:match("^" .. word .. "%s*(%d+)$")
			local bn = b and tonumber(b)
			if bn and bn <= 999 then
				local bid = "level" .. sign .. bn
				add({ id = bid, label = C.label({ id = bid }), path = "Target > Level" }, 0, 0, 0)
			end
		end
		local n = text:match("^level%s*(%d+)$") or text:match("^(%d+)$")
		if n then add({ id = "level:" .. tonumber(n), label = C.label({ id = "level:" .. tonumber(n) }), path = "Target" }, 0, 0, 0) end
		local named = text:match("^named%s+(.+)$")
		if named then add({ id = "name:" .. named, label = C.label({ id = "name:" .. named }), path = "Target" }, 0, 0, 0) end
		local spell = text:match("^reach%s+(.+)$")
		if spell then add({ id = "reach:" .. spell, label = C.label({ id = "reach:" .. spell }), path = "Target > a spell of yours, by its exact name" }, 0, 0, 0) end
		-- "within 36": the two steps around a distance the ladder does not have
		local yards = tonumber(text:match("^within%s*(%d+)") or text:match("^(%d+)%s*y"))
		if yards then
			local below, above
			for _, n in ipairs(E.RANGE_STEPS) do
				if n <= yards then below = n elseif not above then above = n end
			end
			if below then add({ id = "within:" .. below, label = C.label({ id = "within:" .. below }), path = "Target > Distance" }, 0, 0, 0.1) end
			if above and below ~= yards then add({ id = "within:" .. above, label = C.label({ id = "within:" .. above }), path = "Target > Distance" }, 0, 0, 0.2) end
		end
		if not flat then flatten() end
		for _, e in ipairs(flat) do
			local rank, a, b = C.match(e.key, text)
			-- what works everywhere before what the game hides in instances
			if rank then
				if not e.off then
					-- matched on other words than the wording ends with: mark them where the wording has them
					local _, la, lb = C.match(e.lower, text)
					a, b = la or 0, lb or 0
				else
					a, b = e.off + a, e.off + b
				end
				add(e, a, b, rank + (e.tagged and 0.5 or 0))
			elseif e.also and #text >= 2 and e.also:find(text, 1, true) then add(e, 0, 0, 3.7) end
		end
	end
	local free = text:match("^place%s+(.+)$") or (only == "place" and text) or nil
	local find = free or text
	for _, p in ipairs(C.places()) do
		local rank, a, b = C.match(p.key, find)
		if rank then add(p, a, b, rank == 1 and 2 or rank == 2 and 3.2 or 4) end
	end
	if free and #free >= 3 then
		-- a place the lists do not know (a subzone, a zone of this server): by its exact name
		add({ id = "zone:" .. free, label = title(free), path = "a zone called exactly this" }, 0, 0, 5)
		add({ id = "sub:" .. free, label = title(free), path = "part of a zone called exactly this" }, 0, 0, 6)
	end
	table.sort(out, byRank)
	local seen, kept = {}, {}
	for _, e in ipairs(out) do
		local k = e.neg and ("!" .. e.id) or e.id
		if not seen[k] and #kept < limit then seen[k] = true; kept[#kept + 1] = e end
	end
	return kept
end

-- The search understands the operator words a person types in front of a condition, so that "in m"
-- finds the same places as "m".
--
-- Longest phrase first, so "is not in" is not read as "is". A positive phrase is only a way of
-- speaking and is dropped; a negative one is dropped and flips the answers. Filler the player might
-- say about themselves ("your", "i am") is positive.
local NEG_OPS = { "is not in", "isn't in", "are not in", "aren't in", "is not", "are not", "isn't",
	"aren't", "not in", "without", "not", "no" }
local POS_OPS = { "you are", "i am", "while", "when", "with", "have", "your", "has", "you", "are",
	"at", "in", "is", "on", "my" }

-- The remainder after a leading operator, and whether it negates; nil when there is no operator.
-- An operator on its own leaves an empty remainder, which the caller answers with suggestions
-- rather than with nothing.
local function stripOperator(text)
	if text:find("^!") then return (text:gsub("^!%s*", "")), true end
	for _, list in ipairs({ NEG_OPS, POS_OPS }) do
		local neg = (list == NEG_OPS)
		for _, op in ipairs(list) do
			if text == op then return "", neg end
			local rest = text:match("^" .. op:gsub("[%-%'%.]", "%%%0") .. "%s+(.*)$")
			if rest then return rest, neg end
		end
	end
end

-- The same answers the other way round, with the matched part found again in the new wording.
local function negated(list, want)
	local out = {}
	for _, e in ipairs(list) do
		local neg = not e.neg
		local label = C.label({ id = e.id, neg = neg or nil })
		-- a condition that cannot be negated reads the same either way: offer it as it is
		local at = want ~= "" and label:lower():find(want, 1, true) or nil
		out[#out + 1] = { id = e.id, neg = neg or nil, label = label, path = e.path, tagged = e.tagged,
			from = at or 0, to = at and (at + #want - 1) or 0, rank = e.rank }
	end
	return out
end

-- The search takes what a chip says, typed left to right: a chip reading "Place | is | the open
-- world" can be typed as "Place", "Place is", "Place is the open", and finds its own condition at
-- every step. This holds for every category.
--
-- The subjects come from SUBJECT, the catalogue's own table, so a new category is understood without
-- anything being added here.
local subjWords
local function subjects()
	if subjWords then return subjWords end
	local seen = {}
	subjWords = {}
	for _, label in pairs(SUBJECT) do
		local l = label:lower()
		if not seen[l] then seen[l] = true; subjWords[#subjWords + 1] = l end
	end
	-- longest first, so "your spec" is never read as the start of something shorter
	table.sort(subjWords, function(a, b) return #a > #b end)
	return subjWords
end

-- The remainder after a leading subject, and the subject itself; nil when there is none. A prefix
-- of three letters or more counts ("pla", "targ"), which is how a person types before they finish.
local function stripSubject(text)
	for _, w in ipairs(subjects()) do
		if text == w then return "", w end
		local rest = text:match("^" .. w:gsub("[%-%'%.]", "%%%0") .. "%s+(.*)$")
		if rest then return rest, w end
	end
	local first, rest = text:match("^(%S+)%s*(.*)$")
	if first and #first >= 3 then
		for _, w in ipairs(subjects()) do
			if #first < #w and w:sub(1, #first) == first then return rest or "", w end
		end
	end
end

-- Whether a result belongs to a subject, asked of the catalogue rather than of its wording.
local function inSubject(e, subj)
	local who = C.parts(e.id)
	return type(who) == "string" and who:lower() == subj
end

-- A category's own entries, in the order its menu lists them.
local function bySubject(subj, limit, neg)
	if not flat then flatten() end
	local out = {}
	for _, e in ipairs(flat) do
		if inSubject(e, subj) and #out < limit then
			local label = neg and C.label({ id = e.id, neg = true }) or e.label
			out[#out + 1] = { id = e.id, neg = neg or e.neg, label = label, path = e.path,
				tagged = e.tagged, from = 0, to = 0, rank = #out }
		end
	end
	if subj == "place" and #out < limit then
		for _, pl in ipairs(C.places()) do
			if #out < limit then
				out[#out + 1] = { id = pl.id, neg = neg or nil,
					label = neg and C.label({ id = pl.id, neg = true }) or pl.label,
					path = pl.path, from = 0, to = 0, rank = #out }
			end
		end
	end
	return out
end

-- Every leaf the menus offer. The invariant they are held to: what a chip reads, typed back in,
-- finds the leaf it came from.
function C.leaves()
	if not flat then flatten() end
	local out = {}
	for i, e in ipairs(flat) do out[i] = { id = e.id, label = e.label, path = e.path, neg = e.neg } end
	return out
end

function C.search(text, limit, only)
	local norm = (text or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
	limit = limit or 6
	if norm == "" or norm:find("|", 1, true) then return {} end
	-- Literal first: an entry that really begins with an operator word -- "indoors", "on foot",
	-- "no target" -- is what the player meant, and ranks ahead of anything the stripping finds.
	local lit = literalSearch(norm, limit, only)
	-- A leading subject restricts to that category: "Place is not mara" is a place, negated. The
	-- literal pass above has already had its say, so an entry that merely begins with a category
	-- word is not lost.
	local sRest, subj = stripSubject(norm)
	if subj then
		local oRest, oNeg = stripOperator(sRest or "")
		local q = oRest or sRest or ""
		local wantNeg = oNeg or false
		local found
		if q == "" then
			-- "Place", "Place is", "Place is not ": the category itself, negated or not
			found = bySubject(subj, limit, wantNeg or nil)
		else
			found = {}
			for _, e in ipairs(literalSearch(q, limit * 3, only)) do
				if inSubject(e, subj) and #found < limit then found[#found + 1] = e end
			end
			-- A chip's value is not always the word the catalogue searches by: "an enemy" is keyed as
			-- "enemy", so "Target is an" finds nothing by key. Within a subject, the value's own
			-- wording is matched too, which is what the player is reading off the chip.
			if #found < limit then
				local seenF = {}
				for _, e in ipairs(found) do seenF[(e.neg and "!" or "") .. tostring(e.id)] = true end
				for _, e in ipairs(bySubject(subj, 200)) do
					local _, val = C.parts(e.id)
					local at = type(val) == "string" and val:lower():find(q, 1, true)
					if at and #found < limit and not seenF[(e.neg and "!" or "") .. tostring(e.id)] then
						local base = #e.label - #val
						found[#found + 1] = { id = e.id, neg = e.neg, label = e.label, path = e.path,
							tagged = e.tagged, from = base + at, to = base + at + #q - 1, rank = 9 }
						seenF[(e.neg and "!" or "") .. tostring(e.id)] = true
					end
				end
			end
			if wantNeg then found = negated(found, q) end
			-- a value that merely begins with a category word still matches: fall back to the
			-- unrestricted reading rather than answering nothing
			if #found == 0 then
				found = literalSearch(q, limit, only)
				if wantNeg then found = negated(found, q) end
			end
		end
		local seen2, kept2 = {}, {}
		-- A literal match that begins with what was typed comes first; then the subject's own
		-- entries; then the looser literal matches, which must not crowd the subject out ("it"
		-- is inside "city" and "critter").
		for pass, src in ipairs({ lit, found, lit }) do
			for _, e in ipairs(src) do
				local k = (e.neg and "!" or "") .. tostring(e.id)
				local strong = (e.rank or 9) < 2
				if (pass == 2 or (pass == 1) == strong) and not seen2[k] and #kept2 < limit then
					seen2[k] = true; kept2[#kept2 + 1] = e
				end
			end
		end
		if #kept2 > 0 then return kept2 end
	end
	local rest, neg = stripOperator(norm)
	if not rest then return lit end
	if rest == "" then
		-- "in " on its own: the top suggestions, not an empty list
		if #lit > 0 then return lit end
		return C.likeNow and C.likeNow(limit) or lit
	end
	local more = literalSearch(rest, limit, only)
	if neg then more = negated(more, rest) end
	-- merge, literal ahead, no duplicate condition offered twice
	local seen, kept = {}, {}
	for _, src in ipairs({ lit, more }) do
		for _, e in ipairs(src) do
			local k = (e.neg and "!" or "") .. tostring(e.id)
			if not seen[k] and #kept < limit then seen[k] = true; kept[#kept + 1] = e end
		end
	end
	return kept
end

-- The situation right now as conditions: the most exact place, how the player moves, and what can
-- be read of the target.
function C.likeNow()
	local a = E.active
	local when = {}
	local function add(id) when[#when + 1] = { id = id } end
	local sub, zone
	for id in pairs(a) do
		if id:find("^sub:") then sub = id elseif id:find("^zone:") then zone = id end
	end
	if sub or zone then add(sub or zone) end
	-- The spec the character is in right now: the condition a gear manager most needs.
	for id in pairs(a) do
		if id:find("^spec:") then add(id) end
	end
	-- Complement pairs: one of each, never both. Mounted and swimming are the same question about
	-- how you are moving, and a dead target is either skinnable or it is not.
	if a.mounted then add("mounted") elseif a.swimming then add("swimming") elseif a.taxi then add("taxi") end
	if a.target then
		if a.dead then add(a.skinnable and "skinnable" or "dead") end
		if a.elite then add("elite") end
		-- What kind of thing it is, which keeps its meaning after this one dies. Its exact level
		-- does not, and neither does how far away it is standing: both hold only while this one
		-- target is targeted, so neither belongs in a rule meant to fire again tomorrow.
		for id in pairs(a) do
			if id:find("^type:") then add(id) end
		end
	end
	return when
end

-- A place that is inside a dungeon or raid: by its kind, by the list of instances, or because the
-- player stands in it right now and that is an instance.
local function insideInstance(id)
	if id == "dungeon" or id == "raid" or id:find("^inst:") then return true end
	if instanceSet()[id] then return true end
	local a = E.active
	return (a.dungeon or a.raid) and a[id] == true and (id:find("^zone:") or id:find("^sub:")) ~= nil
end

-- "Never fires: undead can't be read inside Stratholme." or nil (the chip's own wording and case).
-- place: a trigger's place. The second return value is the bare reason, "undead can't be read
-- inside Stratholme", which the editor puts behind "Line 2" when a rule has several While lines.
function C.neverFires(when, place)
	local inside
	if place and insideInstance(place) then inside = place end
	for _, w in ipairs(when) do
		if not w.neg and insideInstance(w.id) then inside = inside or w.id end
	end
	if not inside then return nil end
	for _, w in ipairs(when) do
		if E.outdoorsOnly(w.id) and not w.neg then
			local _, what = C.parts(w.id)
			local _, where = C.parts(inside)
			if #what > 28 then what = what:sub(1, 26) .. "..." end
			if #where > 28 then where = where:sub(1, 26) .. "..." end
			local bare = ("%s can't be read inside %s"):format(what, where == "any dungeon" and "a dungeon" or where == "any raid" and "a raid" or where)
			return "Never fires: " .. bare .. ". You can still save.", bare
		end
	end
	return nil
end
