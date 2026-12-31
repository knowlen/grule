-- Which biomes the player is standing in: the terrain families (forest, snow, marsh, cave, ...) that
-- item effects on this server key off, and that the game does not name anywhere on screen.
--
-- The game decides a biome by area, and every area is on zero or more of the biome lists in
-- BiomeData.lua. An addon is not told the area; it is told the map (the 8th value of
-- GetInstanceInfo) and the names of the zone and the part of it. So the names are matched against
-- the names of that map's areas, which the client gives in its own language (C_Map.GetAreaInfo);
-- the English names in the data are the fallback.
--
--   zone      the zone's own list
--   part      a named part of the zone whose list differs from the zone's (Booty Bay is a city)
--   room      an indoor room that belongs to such a part
--   instance default   inside an instance whose zone name matches nothing: the instance's own area
--   entrance  outside a dungeon whose name the game already shows as the zone
--
-- The lookup method comes from Biomes Forever by tovox (MIT, see THIRD-PARTY-NOTICES.md).
--
-- Nothing here creates a table once a map's names have been indexed, and every value the game
-- returns is checked before use: the zone strings are among the ones it hides.

local ADDON, ns = ...
ns = ns or {}

-- The keys, in the order they are listed anywhere they are shown.
ns.BIOMES = { "forest", "mountain", "snow", "marsh", "desert", "waste", "haunted", "volcanic", "cave", "city" }
-- No item effect in the game data uses this list, so its name is inferred from the places on it.
ns.BIOME_UNCONFIRMED = { volcanic = true }

-- Outside some dungeons the game already gives the dungeon's name as the zone while the player is
-- still outdoors. Where that name is no zone of the outdoor map, the data cannot say which area
-- the spot is, so each is listed with the outdoor zone around it and the spot counts as both.
-- { the dungeon's area, the dungeon's map, the outdoor zone's area }
local ENTRANCES = {
	{ 2057, 289, 28 },     -- Scholomance, Western Plaguelands
	{ 2017, 329, 139 },    -- Stratholme, Eastern Plaguelands
	{ 3456, 533, 139 },    -- Naxxramas, Eastern Plaguelands
	{ 796, 189, 85 },      -- Scarlet Monastery, Tirisfal Glades
	{ 209, 33, 130 },      -- Shadowfang Keep, Silverpine Forest
	{ 721, 90, 1 },        -- Gnomeregan, Dun Morogh
	{ 1337, 70, 3 },       -- Uldaman, Badlands
	{ 1477, 109, 8 },      -- The Temple of Atal'Hakkar, Swamp of Sorrows
	{ 1581, 36, 40 },      -- The Deadmines, Westfall
	{ 717, 34, 1519 },     -- The Stockade, Stormwind City
	{ 1977, 309, 33 },     -- Zul'Gurub, Stranglethorn Vale
	{ 1583, 229, 25 },     -- Blackrock Spire, Blackrock Mountain
	{ 1584, 230, 25 },     -- Blackrock Depths, Blackrock Mountain
	{ 2717, 409, 25 },     -- Molten Core, Blackrock Mountain
	{ 2677, 469, 25 },     -- Blackwing Lair, Blackrock Mountain
	{ 2437, 389, 1637 },   -- Ragefire Chasm, Orgrimmar
	{ 718, 43, 17 },       -- Wailing Caverns, The Barrens
	{ 491, 47, 17 },       -- Razorfen Kraul, The Barrens
	{ 722, 129, 17 },      -- Razorfen Downs, The Barrens
	{ 719, 48, 331 },      -- Blackfathom Deeps, Ashenvale
	{ 2100, 349, 405 },    -- Maraudon, Desolace
	{ 2557, 429, 357 },    -- Dire Maul, Feralas
	{ 1176, 209, 440 },    -- Zul'Farrak, Tanaris
	{ 2159, 249, 15 },     -- Onyxia's Lair, Dustwallow Marsh
	{ 3429, 509, 1377 },   -- Ruins of Ahn'Qiraj, Silithus
	{ 3428, 531, 1377 },   -- Ahn'Qiraj, Silithus
	{ 3478, nil, 1377 },   -- Gates of Ahn'Qiraj, Silithus
	{ 16919, 3065, 1 },    -- The Hall of Thanes, Dun Morogh
	{ 16611, 2999, 85 },   -- Ruins of Lordaeron, Tirisfal Glades
	{ 16732, 2998, 11 },   -- Excavation Site: Wetlands, Wetlands
	{ 16544, 2959, 36 },   -- City of Dalaran, Alterac Mountains
	{ 16550, 2970, 33 },   -- The Drowned City, Stranglethorn Vale
	{ 16842, 3039, 16591 },-- Krol'dok Stronghold, Riverglades
	{ 16620, 2994, 15 },   -- Alcaz Prison, Dustwallow Marsh
	{ 16554, 2974, 16 },   -- Blackmaw Hold, Azshara
	{ 16667, 3001, 490 },  -- The Shaper's Terrace, Un'Goro Crater
	{ 17191, 3109, 10 },   -- Manor Mistmantle, Duskwood
	{ 16870, 3049, 616 },  -- Archimonde's Fall, Mount Hyjal
	{ 16871, 3052, 616 },  -- The Barrow Deeps, Mount Hyjal
	{ 16597, 2981, 616 },  -- Hyjal Summit, Mount Hyjal
}

-- A string the game gave and lets be read, or nil: a failed call, a hidden value, not a string,
-- an empty one.
local function text(ok, v)
	if not ok or v == nil then return nil end
	if issecretvalue and issecretvalue(v) then return nil end
	if type(v) ~= "string" or v == "" then return nil end
	return v
end

-- An area's name in the client's language. Second value: false when the client would not say and
-- the English name from the data stands in.
local localName = {}
local function areaName(id)
	local known = localName[id]
	if known then return known, true end
	local get = C_Map and C_Map.GetAreaInfo
	if get then
		local name = text(pcall(get, id))
		if name then
			localName[id] = name
			return name, true
		end
	end
	local data = ns.biomeData
	return data and data.names[id] or nil, false
end

-- name -> lowest area id carrying it, so the answer never depends on table order. The English name
-- is indexed beside the client's own: it costs nothing where they are the same and keeps a client
-- that will not name an area working.
local function put(index, name, id)
	if name and (index[name] == nil or id < index[name]) then index[name] = id end
end
local function addNames(index, id)
	local name, own = areaName(id)
	put(index, name, id)
	local data = ns.biomeData
	if own and data then put(index, data.names[id], id) end
	return own
end

-- Per map: { zones = { name = area }, parts = { [zone area] = { name = area } }, partial = }.
-- `partial` says some area was indexed under its English name only, because the client did not
-- name it when the index was built; such an index is built again the next time a name misses.
local indexes = {}
local function indexOf(mapId, map, rebuild)
	local idx = indexes[mapId]
	if idx and not rebuild then return idx end
	idx = { zones = {}, parts = {}, partial = false }
	for zoneId, zone in pairs(map.zones) do
		if not addNames(idx.zones, zoneId) then idx.partial = true end
		if zone.parts then
			local parts = {}
			idx.parts[zoneId] = parts
			for partId in pairs(zone.parts) do
				if not addNames(parts, partId) then idx.partial = true end
			end
		end
	end
	indexes[mapId] = idx
	return idx
end

-- The entrance whose dungeon the zone text names, on a map where that name is no zone of its own.
local entranceOf = {}       -- [zone text] = entry, or false
local function entrance(zoneText)
	local e = entranceOf[zoneText]
	if e ~= nil then return e or nil end
	local complete = true
	for i = 1, #ENTRANCES do
		local name, own = areaName(ENTRANCES[i][1])
		if not own then complete = false end
		local data = ns.biomeData
		if name == zoneText or (data and data.names[ENTRANCES[i][1]] == zoneText) then
			entranceOf[zoneText] = ENTRANCES[i]
			return ENTRANCES[i]
		end
	end
	-- A miss is only remembered once every name was the client's own: before that it may be a
	-- name the client has not given yet.
	if complete then entranceOf[zoneText] = false end
	return nil
end

local function mark(out, list)
	if not list then return end
	for i = 1, #list do out[list[i]] = true end
end

-- What was read and what it matched, for ns.biomeProbe. Fields, not a new table per call.
local last = {}

-- Sets out[key] = true for every biome of where the player stands and returns how the place was
-- found: "zone", "part", "room", "instance default" or "entrance". Returns nil, leaving `out`
-- untouched, when the place is not known: the game hid the map or the zone, or the data has no such
-- place. `out` is never wiped here.
function ns.biomesHere(out)
	last.map, last.zone, last.sub, last.mini, last.zoneId, last.partId, last.source = nil, nil, nil, nil, nil, nil, nil
	local data = ns.biomeData
	if not data or type(out) ~= "table" then return nil end
	local ok, _, _, _, _, _, _, _, mapId = pcall(GetInstanceInfo)
	if not ok or mapId == nil or (issecretvalue and issecretvalue(mapId)) or type(mapId) ~= "number" then return nil end
	last.map = mapId
	local map = data.maps[mapId]
	if not map then return nil end
	local zoneText = text(pcall(GetRealZoneText))
	if not zoneText then return nil end
	last.zone = zoneText

	local idx = indexOf(mapId, map)
	local zoneId = idx.zones[zoneText]
	if not zoneId and idx.partial and idx.missed ~= zoneText then
		idx = indexOf(mapId, map, true)
		idx.missed = zoneText
		zoneId = idx.zones[zoneText]
	end
	local source = "zone"
	-- A dungeon's area that is on this map answers for itself; the entrance table is only for a
	-- name that is no zone here.
	local e = (not zoneId and not map.default) and entrance(zoneText) or nil
	if e then
		-- The dungeon's own list, from this map if the area is on it and from the dungeon's map
		-- otherwise, together with the outdoor zone's.
		local dungeon = map.zones[e[1]]
		if not dungeon and e[2] and data.maps[e[2]] then dungeon = data.maps[e[2]].zones[e[1]] end
		local outdoor = map.zones[e[3]]
		if not dungeon and not outdoor then return nil end
		mark(out, dungeon)
		mark(out, outdoor)
		last.zoneId, last.source = e[1], "entrance"
		return "entrance"
	end
	if not zoneId then
		zoneId, source = map.default, "instance default"
	end
	local zone = zoneId and map.zones[zoneId]
	if not zone then return nil end
	last.zoneId = zoneId

	local found = zone
	if zone.parts then
		local names = idx.parts[zoneId]
		local sub = text(pcall(GetSubZoneText))
		local partId, room
		if sub then
			last.sub = sub
			partId = names and names[sub]
			if not partId and zone.rooms and zone.rooms[sub] and zone.parts[zone.rooms[sub]] then
				partId, room = zone.rooms[sub], true
			end
		else
			-- With no subzone the minimap shows the zone's name; anything else is a part.
			local mini = text(pcall(GetMinimapZoneText))
			if mini and mini ~= zoneText and mini ~= areaName(zoneId) then
				last.mini = mini
				partId = names and names[mini]
				if not partId and zone.rooms and zone.rooms[mini] and zone.parts[zone.rooms[mini]] then
					partId, room = zone.rooms[mini], true
				end
			end
			-- A part of a raid can fill the zone text itself.
			if not partId and source == "instance default" then partId = names and names[zoneText] end
		end
		if partId then
			found = zone.parts[partId]
			source = room and "room" or "part"
			last.partId = partId
		end
	end
	mark(out, found)
	last.source = source
	return source
end

-- One line saying what was read and what it matched, for a debug command.
local probeOut = {}
function ns.biomeProbe()
	for k in pairs(probeOut) do probeOut[k] = nil end
	local source = ns.biomesHere(probeOut)
	local keys = {}
	for i = 1, #ns.BIOMES do
		if probeOut[ns.BIOMES[i]] then keys[#keys + 1] = ns.BIOMES[i] end
	end
	local function q(v) return v and ('"' .. v .. '"') or "none" end
	local function area(id) return id and (id .. " " .. tostring(areaName(id))) or "none" end
	local data = ns.biomeData
	return ("biomes: %s (%s). map %s, zone %s, subzone %s, minimap %s; matched zone %s, part %s; data build %s"):format(
		#keys > 0 and table.concat(keys, ", ") or "none", source or "place not known",
		tostring(last.map), q(last.zone), q(last.sub), q(last.mini), area(last.zoneId), area(last.partId),
		tostring(data and data.build))
end
