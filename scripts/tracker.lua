-- Collected item copies per character, oldest first. Each entry: { id, owner, number, letter, left, floor, type, temporary } is one copy: two copies of an item
-- (owned twice, owned plus innate, owned plus a wisp) are two entries, and the same item held by two characters is two entries too.
-- `owner` is the character's key, `number` its character number and `letter` its twin letter or nil (see roster.lua); `left` marks the items of a player who left the run.
-- `merged` marks a copy without a clock held through a merge, by either character, kept unmatched while the survivor settles (not saved).
-- At the last update: characterCount counts present players and stored characters with a list, leftCount players who left with a list.
local Tracker = { entries = {}, characterCount = 0, leftCount = 0 }

local roster = include("scripts.roster")
Tracker.roster = roster -- for ReHUD.dbg only: main.lua cannot include its own copy (include reloads the file)
local itemConfig = Isaac.GetItemConfig()
local maxCollectibleID = itemConfig:GetCollectibles().Size - 1 -- includes modded items

-- shortcut: 3 Dollar Bill grants and same-count swaps (rerolls: D4, D100, Spindown) have no change signal, so a full scan also runs every SCAN_INTERVAL updates; hook grant callbacks if the delay shows.
local SCAN_INTERVAL = 30
local lastCount, sinceScan = nil, 0 -- scan trigger value at the last scan and updates since; nil forces a scan
local ordered -- display order of the entries, rebuilt by Tracker.ordered() after any change; nil means stale
local hashOf, inherited = {}, {} -- GetPtrHash by key, of the players passed this update (read for merged keys before it is rebuilt); hashes of merged characters by the key they merged into, while it settles

-- `owner` nil (unresolved) shows as character 1.
local function add(id, owner, floor, temporary)
	local item = itemConfig:GetCollectible(id)
	if not item then return end
	local entry = { id = id, owner = owner, number = owner and roster.number(owner) or 0, letter = owner and roster.letter(owner), floor = floor, type = item.Type, temporary = temporary }
	table.insert(Tracker.entries, entry)
	ordered = nil
	return entry
end

local function reassign(entry, key)
	entry.owner, entry.number, entry.letter, ordered = key, roster.number(key), roster.letter(key), nil
end

-- A living character still learning its innate items.
local function learning(p)
	return not p.ghost and roster.isSettling(p.key)
end

-- A saved integer of at least 0 (integral floats count), else nil.
local function savedInteger(value)
	local n = type(value) == "number" and math.tointeger(value)
	if n and n >= 0 then return n end
end

-- Saved innate counts ({ { type, ids } }, an id listed once per innate copy; saves before 2.8 list each id once) by player type; nil when anything is malformed, so the character re-learns.
local function savedInnate(rows)
	if type(rows) ~= "table" then return end
	local byType = {}
	for _, row in pairs(rows) do
		local playerType = type(row) == "table" and savedInteger(row.type)
		if not playerType or type(row.ids) ~= "table" then return end
		local counts = {}
		for _, id in pairs(row.ids) do
			id = savedInteger(id)
			if not id then return end
			counts[id] = (counts[id] or 0) + 1
		end
		byType[playerType] = counts
	end
	return byType
end

local function currentFloorName()
	if StageAPI and StageAPI.Loaded and StageAPI.InOverriddenStage() then
		local name = StageAPI.GetCurrentStageDisplayName()
		if name then return name end
	end
	return Game():GetLevel():GetName()
end

-- While a character settles, its item wisps by id (`p.wisps`) and its Zodiac item (`p.zodiac`), so innate learning leaves them out.
-- Owners are matched by GetPtrHash only: a wisp's Player may be a removed entity, and methods on one crash natively.
local function attribute(players, wisps)
	local byHash = {}
	for _, p in ipairs(players) do
		if learning(p) then
			p.wisps, p.zodiac = {}, p.player:GetZodiacEffect()
			byHash[hashOf[p.key]] = p.wisps
		end
	end
	-- A merged character's wisp may still count for the character it merged into for some updates (unmeasured): kept out of innate learning like its own.
	for hash, key in pairs(inherited) do
		local own = byHash[hashOf[key]]
		if own then byHash[hash] = byHash[hash] or own else inherited[hash] = nil end
	end
	if not next(byHash) then return end
	for _, e in ipairs(wisps) do
		local familiar = e:ToFamiliar()
		local owner = familiar and familiar.Player
		local own = owner and byHash[GetPtrHash(owner)]
		if own then own[e.SubType] = (own[e.SubType] or 0) + 1 end
	end
end

-- Copies of the item the player `p` holds, as { without a clock (owned, innate), with one (wisps, Zodiac, 3 Dollar Bill) }; innate copies: see roster.lua.
-- The learned innate count is capped by what the engine still grants, so a stale count draws no phantom icon.
local function copies(p, id)
	local owned = p.player:GetCollectibleNum(id, true)
	local extra = math.max(p.player:GetCollectibleNum(id, false) - owned, 0)
	local unexplained = p.wisps and extra - (p.wisps[id] or 0) - (id == p.zodiac and 1 or 0)
	local innate = math.min(roster.innate(p.key, id, unexplained), extra)
	return { owned + innate, extra - innate }
end

local function size(set)
	local n = 0
	for _ in pairs(set) do n = n + 1 end
	return n
end

-- Due when the trigger value moved, the fixed cadence elapsed or a character is settling. The value sums GetCollectibleCount() (which ignores wisps
-- and innate copies), the wisp count and the Zodiac ids, so a new wisp or Zodiac item lists on the update it appears.
local function scanDue(players, wispCount)
	local count, settling = wispCount, false
	for _, p in ipairs(players) do
		count = count + p.player:GetCollectibleCount() + p.player:GetZodiacEffect()
		settling = settling or learning(p)
	end
	sinceScan = sinceScan + 1
	if count == lastCount and sinceScan < SCAN_INTERVAL and not settling then return false end
	lastCount, sinceScan = count, 0
	return true
end

function Tracker.reset()
	Tracker.entries, Tracker.characterCount, Tracker.leftCount = {}, 0, 0
	lastCount, sinceScan, ordered = nil, 0, nil
	hashOf, inherited = {}, {}
	roster.reset()
end

-- Rebuild from the saved parallel arrays and roster rows ({ key, number, group, swapped, left, innate = { { type, ids } }, type, partner, esauJr, summoned, twin }); entries whose item no longer exists are dropped.
-- An owner that is missing (saves from before co-op tracking), malformed or without a valid roster row is left unset
-- and goes to whoever is living player 0 on a later update; until then the items show as character 1.
-- A missing `temporary` (saves before 2.8) leaves the kind unknown: the first update fills copies without a clock first.
function Tracker.restore(ids, floors, owners, rows, temporaries)
	Tracker.reset()
	if type(rows) == "table" then
		for _, row in ipairs(rows) do
			if type(row) ~= "table" then goto nextRow end
			local key, number = savedInteger(row.key), savedInteger(row.number)
			if key and number then
				roster.claim({ key = key, number = number, swapped = row.swapped == true, left = row.left == true, group = savedInteger(row.group), innate = savedInnate(row.innate),
					type = savedInteger(row.type), partner = savedInteger(row.partner), esauJr = savedInteger(row.esauJr), summoned = row.summoned == true,
					twin = (row.twin == "a" or row.twin == "b") and row.twin or nil })
			end
			::nextRow::
		end
	end
	if type(ids) ~= "table" or type(floors) ~= "table" then return end
	if type(owners) ~= "table" then owners = {} end
	if type(temporaries) ~= "table" then temporaries = {} end
	for i, id in ipairs(ids) do
		if type(id) ~= "number" then goto continue end
		local owner = savedInteger(owners[i])
		if owner and not roster.number(owner) then owner = nil end -- no roster row: loads like an old save
		local temporary = temporaries[i]
		if type(temporary) ~= "boolean" then temporary = nil end
		local entry = add(id, owner, tostring(floors[i] or ""), temporary)
		if entry then entry.left = roster.isLeft(owner) or nil end
		::continue::
	end
	-- Each character's copies without a clock, so the roster can match characters sharing a seed by their items; false once a copy's kind is unknown.
	local unclocked = {}
	for _, entry in ipairs(Tracker.entries) do
		local key = entry.owner
		if key and unclocked[key] ~= false and entry.temporary ~= true then
			unclocked[key] = entry.temporary == false and (unclocked[key] or {}) or false
			if unclocked[key] then unclocked[key][entry.id] = (unclocked[key][entry.id] or 0) + 1 end
		end
	end
	roster.remember(unclocked)
end

function Tracker.serialize()
	local ids, floors, owners, temporaries = {}, {}, {}, {}
	for i, entry in ipairs(Tracker.entries) do
		-- false for an unresolved owner and 0 for an unknown kind, not nil: the game's json.lua drops nulls from arrays, which would shift later values.
		ids[i], floors[i], owners[i], temporaries[i] = entry.id, entry.floor, entry.owner or false, entry.temporary == nil and 0 or entry.temporary
	end
	return ids, floors, owners, roster.serialize(), temporaries
end

-- `players`: players as { index, player, ghost }, by index. A ghost's and a stored character's entries stay as they are; any other player not listed left the run, and that player's entries stay too, marked left.
-- A character who left while its group plays on (see roster.lua) hands its entries without a clock, floors and order kept, to the one it merged into, and its clocked ones go (seen for Esau's wisps, in-game 2026-11-21; a stored Tainted Lazarus character's clocked copies unobserved).
-- Drops copies a player lost and refreshes each copy's kind every update; scans for new ones only when due.
function Tracker.update(players)
	if #players == 0 then return end -- transient state: read as everyone leaving, it would wipe the list
	local byKey, merged = roster.observe(players)
	local free, firstKey, known, gone, survivors = {}, nil, {}, {}, {}
	for old, into in pairs(merged) do
		if hashOf[old] then inherited[hashOf[old]] = into end
		survivors[into] = true
	end
	hashOf = {}
	for _, p in ipairs(players) do
		free[p.key], known[p.key], hashOf[p.key] = {}, true, GetPtrHash(p.player)
		if p.index == 0 and not p.ghost then firstKey = p.key end
	end
	local wisps = Isaac.FindByType(EntityType.ENTITY_FAMILIAR, FamiliarVariant.ITEM_WISP)
	attribute(players, wisps)
	-- Copies of each kind not yet matched to an entry this update, by key then id.
	local function slots(p, id)
		local byId = free[p.key]
		byId[id] = byId[id] or copies(p, id)
		return byId[id]
	end
	-- Clicker into Jacob & Esau splits the owned items between the two in one use (in-game 2026-11-21): a character new to the same group this update
	-- (it holds no entries yet) with an unmatched copy without a clock takes the entry, so it keeps its floor.
	-- shortcut: assumes the new Esau appears in the update Jacob loses his share (both in-game splits did, 2026-11-21), else the moved copies list under the current floor; and which floors of one item go to Esau is a guess (Jacob keeps his newest; the engine's pick is unknown); measure the engine's order if that gets reported.
	local function heir(p, id)
		for _, q in ipairs(players) do
			if q ~= p and not q.ghost and roster.isNewcomer(q.key) and roster.group(q.key) == roster.group(p.key) and slots(q, id)[1] > 0 then return q end
		end
	end

	-- Matches one entry to a copy its owner still holds; true when the entry goes.
	local function refresh(entry)
		if not entry.owner and firstKey then reassign(entry, firstKey) end
		if not entry.owner then return end -- old save: waits for a living player 0
		local into = merged[entry.owner]
		if into and not entry.temporary then reassign(entry, into) end
		if survivors[entry.owner] and not entry.temporary then entry.merged = true end
		if not roster.number(entry.owner) then return true end -- a merged character's clocked copies, a stored Tainted Lazarus character merged away, or a temporary character who left
		local letter = roster.letter(entry.owner) -- a merge or a joining twin changes it
		if entry.letter ~= letter then entry.letter, ordered = letter, nil end
		local p = byKey[entry.owner]
		if not p and roster.isStored(entry.owner) then
			known[entry.owner], entry.merged = true, nil
			return
		end
		if not p then
			roster.markLeft(entry.owner)
			entry.left, gone[entry.owner] = true, true
			return
		end
		entry.left = nil -- back in the run
		if p.ghost then return end -- frozen
		if entry.merged and not roster.isSettling(p.key) then entry.merged = nil end
		local slot = slots(p, entry.id)
		local kind = entry.temporary and 2 or 1
		if entry.temporary == nil and slot[1] == 0 then kind = 2 end -- unknown kind (older save): fills copies without a clock first
		local q = slot[kind] == 0 and kind == 1 and heir(p, entry.id)
		if q then
			local s = slots(q, entry.id)
			s[1], entry.temporary = s[1] - 1, false
			reassign(entry, q.key)
			return
		end
		-- Copies without a clock held through a merge may reach the survivor some updates later (unmeasured): kept while it settles, so they keep their floors.
		-- shortcut: a copy the merge lost (Clicker's removal) shows for up to SETTLE_UPDATES before the oldest leaves, and copies that reach the survivor before the other character vanishes list under the current floor; measure the engine's order if that gets reported.
		-- shortcut: a merge into a player type the survivor already had does not settle, so merged copies that arrive after the merge update list under the current floor; give merges their own window if that gets reported.
		if slot[kind] == 0 and entry.merged then return end
		if slot[kind] == 0 then return true end
		slot[kind], entry.temporary = slot[kind] - 1, kind == 2
	end

	-- Newest first, so when a kind has fewer copies than entries the oldest entries of that kind go.
	-- shortcut: vanilla cannot tell which copy was lost, so the oldest icon of that kind leaves; track copies by source if that reads wrong.
	local entries = Tracker.entries
	for i = #entries, 1, -1 do
		if refresh(entries[i]) then
			table.remove(entries, i)
			ordered = nil
		end
	end
	Tracker.characterCount, Tracker.leftCount = size(known), size(gone)

	if not scanDue(players, #wisps) then return end

	-- shortcut: copies found by one scan (a reroll, a continue, wisps of several items at once) list in item-id order, not the order obtained; hook pickup callbacks if that gets reported.
	local floor = currentFloorName()
	for id = 1, maxCollectibleID do
		if not itemConfig:GetCollectible(id) then goto nextId end
		for _, p in ipairs(players) do
			if p.ghost then goto nextPlayer end
			local slot = slots(p, id)
			for _ = 1, slot[1] do add(id, p.key, floor, false) end
			for _ = 1, slot[2] do add(id, p.key, floor, true) end
			::nextPlayer::
		end
		::nextId::
	end
end

-- Entries in the order the HUD lists them, oldest first like `entries` (the HUD reads backwards): floors as collected, and within each run of one floor,
-- read newest first, by player group, then character number and twin letter, then newest item. Cached, since it is drawn every frame.
function Tracker.ordered()
	if ordered then return ordered end
	local entries, position = Tracker.entries, {}
	for i, entry in ipairs(entries) do position[entry] = i end
	local first, floorStart = {}, 1
	for i, entry in ipairs(entries) do
		if i > 1 and entry.floor ~= entries[i - 1].floor then floorStart = i end
		first[entry] = floorStart
	end
	local function rank(entry) return roster.group(entry.owner) or 0, entry.number, entry.letter or "" end
	ordered = {}
	for i, entry in ipairs(entries) do ordered[i] = entry end
	table.sort(ordered, function(a, b)
		if first[a] ~= first[b] then return first[a] < first[b] end
		local groupA, numberA, letterA = rank(a)
		local groupB, numberB, letterB = rank(b)
		if groupA ~= groupB then return groupA > groupB end -- reversed: the HUD reads from the end
		if numberA ~= numberB then return numberA > numberB end
		if letterA ~= letterB then return letterA > letterB end
		return position[a] < position[b]
	end)
	return ordered
end

return Tracker
