-- Who the characters are (CONTEXT.md): a key per character, its 0-based character number from when first seen (kept for the run; a temporary character's only while present; shared by the two characters of a duo, told apart by their twin letter), the player group it belongs to,
-- whether it is stored or left the run, and its innate item counts per player type. Roster.observe also returns the characters merged into another of their group.
local Roster = {}

local numberOf, nextNumber = {}, 0 -- character number by key, and the next free one
local MAX_NUMBER = 63 -- sanity cap for saved character and group numbers, far above any real roster
-- shortcut: a run with 64+ characters has the later ones refused on restore, so their items go to player 0; raise the cap if that gets reported.
-- A player group is one human: a duo's two characters and its Jr.s share their human's ControllerIndex (keyboard -2 reads as 4294967294).
-- Groups are numbered first seen like characters; groupFor maps a ControllerIndex to its group and is relearned from present characters after a continue.
local groupOf, groupFor, nextGroup = {}, {}, 0

-- Tainted Lazarus's Flip and Esau Jr. put another character at the same GetPlayer index and store the old one. The stored character's items are frozen like a ghost's, and shown, rather than marked as left.
-- A Flip's twin has its own seed. A Jr. gets a new seed, or its presser's twin's (stored, or a Birthright twin), or after a Continue the presser's own once its original was lost,
-- or, from a third fresh copy, an earlier Jr.'s (in-game 2026-11-21 and 2026-11-22). A Jr. on Dead Tainted Lazarus's seed flipped to type 38 on that seed (in-game 2026-11-22); a fresh-seed Dead Tainted Lazarus Jr. flipped, after a Continue, to the stored Tainted Lazarus Jr. (harness sessions 5a, 5b, 2026-11-23).
-- When a player leaves, the player's stored characters leave too: nobody is left to bring them back (see Roster.markLeft).
-- A character can vanish, not stored, while its group has fewer members than at the last update and another living one of it is still present (a ghost cannot use Clicker).
-- That is a character who left, not a player: it merged into that one (Clicker turning Jacob & Esau into one character moves Esau's owned items to it, in-game 2026-11-21).
-- It is forgotten, and observe returns it so the tracker moves its items.
-- A Tainted Lazarus duo's twins are linked (twinOf). A stored twin whose twin in play stops being the other type of the duo merges into it like Esau:
-- Clicker and ChangePlayerType out of Tainted Lazarus, or into the stored twin's own type, gave the one in play both twins' items, and the stored one never returns (in-game 2026-11-21).
-- An Esau Jr. swap links the stored character with the live one it swapped with (esauJrLink, both ways): the stored one stays listed until the run ends (user decision 2026-11-22), so it never merges:
-- each Esau Jr. copy keeps the character it last swapped out, wherever the copy lies, and the engine never frees one of its four slots (in-game 2026-11-22), so a count of 0 or a lost copy says nothing.
-- Soul of Jacob and Esau's Esau (type 20 with a Parent) is a temporary character: once he is not passed, he is forgotten with his items (user decision 2026-11-22),
-- and his character number is free again (agent choice 2026-11-23, not put to the user; mod-notes.md ReHUD 2.8 roster).
-- So is Soul of the Forgotten's Forgotten, taken as type 16 with a Parent like the summoned Esau; both leave play once not passed (ITF batch-1206, 2026-12-06).
-- Any other character with a Parent is Strawman's Keeper (type 14, Parent the summoner, the summoner's ControllerIndex): killed, he leaves play, never merged, whoever of his group plays on (ITF batch-1206, 2026-12-06).
-- shortcut: other players with a Parent are unobserved and read as Strawman's Keepers (they leave, never merge); test for type 14 if one gets reported.
local stored, keyAt, lastPlayers = {}, {}, 0 -- stored characters' keys; key by GetPlayer index and player count at the last observe
local left = {} -- keys of players who left the run; their items stay, hidden unless the menu shows them
local TAINTED_LAZARUS = { [PlayerType.PLAYER_LAZARUS_B] = true, [PlayerType.PLAYER_LAZARUS2_B] = true }

-- The one Tainted Lazarus type saved innate rows show, for saves without a type.
local function savedLazarusType(innate)
	if not innate then return end
	local a, b = innate[PlayerType.PLAYER_LAZARUS_B], innate[PlayerType.PLAYER_LAZARUS2_B]
	if a and not b then return PlayerType.PLAYER_LAZARUS_B end
	if b and not a then return PlayerType.PLAYER_LAZARUS2_B end
end

-- Innate items: vanilla Lua counts them, like wisp, Zodiac and 3 Dollar Bill grants, only in GetCollectibleNum(id, false), and cannot ask the engine which is which.
-- So the copies a character holds the first SETTLE_UPDATES updates it appears as a player type (run start, Clicker, Lazarus rising) that are neither owned,
-- nor its item wisps, nor its Zodiac item count as innate (the tracker attributes those). Counts are kept per player type, so an earlier type's innate items
-- do not exempt later grants of them. They are saved, so grants held at a continue keep the clock; saves without innate counts re-learn on the first update.
-- shortcut: known limits (accepted): a 3 Dollar Bill grant inside a settle second (Eden's start, around Clicker, Lazarus rising, a co-op join, an older save's first load) is learned as innate for that type, so that item shows no clock while 3 Dollar Bill grants it to that type; and item wisps whose familiar does not point at the settling character (mod wisps without a Player; a stored character's wisps after a first Flip or Esau Jr. swap, unchecked) count as innate. Read the engine's innate list (REPENTOGON's HasInnateCollectible) if that gets reported.
local SETTLE_UPDATES = 30 -- unmeasured margin: innate grants may land a few updates after the character appears
local innateOf, typeOf, settleRemaining = {}, {}, {} -- innate copy counts by key, player type, then id; current player type and remaining settle updates by key
local esauJrLink = {} -- by stored key, the character in play the stored one swapped places with through Esau Jr. (either way)
local twinOf = {} -- by key, both ways, a Tainted Lazarus character's twin: the one record of which two characters Flip switches between
local temporary = {} -- keys of temporary characters
local newcomer = {} -- keys first seen this update
local TEMPORARY_TYPE = { [PlayerType.PLAYER_ESAU] = true, [PlayerType.PLAYER_THEFORGOTTEN] = true } -- of a character with a Parent: Soul of Jacob and Esau, Soul of the Forgotten
local keeper = {} -- keys of Strawman's Keepers seen this session
-- Twins (CONTEXT.md Duo, Twin; user decisions 2026-11-23): the two characters of a duo share one character number and carry a twin letter, Jacob and Tainted Lazarus a, Esau and Dead Tainted Lazarus b.
-- A newcomer joins as twin a character of its group playing the other type of its duo that holds its number alone: Esau beside Jacob (run start, Clicker into Jacob and Esau),
-- Dead Tainted Lazarus by Flip or Birthright beside its Tainted Lazarus. A Tainted Lazarus first seen alone reserves its number and letter for Dead Tainted Lazarus's first Flip.
-- Not put to the user, read from CONTEXT.md Duo: a Jr. is a new character with its own number and no letter, also a Tainted Lazarus Jr.: the characters it was seen to Flip with (its presser's Dead Tainted Lazarus,
-- a Dead Lazarus Jr.) are characters with their own numbers (in-game 2026-11-22); only a Birthright twin or a Flip that brings a new character makes it a duo, and neither has been seen for an Esau Jr. character: Birthright on Tainted Lazarus Jr. and Dead Tainted Lazarus Jr.'s Flip both brought back stored characters (harness sessions 5a, 5b, 2026-11-23).
-- A merge (Clicker, ChangePlayerType) leaves the survivor alone with the plain number, and a later twin joins it again. The Forgotten and his Soul are one character, no duo.
local twinLetter = {} -- "a" or "b" by key; nil for a character outside a duo, or merged out of one
local DUO_TYPE = { [PlayerType.PLAYER_JACOB] = PlayerType.PLAYER_ESAU, [PlayerType.PLAYER_ESAU] = PlayerType.PLAYER_JACOB,
	[PlayerType.PLAYER_LAZARUS_B] = PlayerType.PLAYER_LAZARUS2_B, [PlayerType.PLAYER_LAZARUS2_B] = PlayerType.PLAYER_LAZARUS_B }
local function letterFor(playerType)
	return (playerType == PlayerType.PLAYER_ESAU or playerType == PlayerType.PLAYER_LAZARUS2_B) and "b" or "a"
end

-- The GetPlayer index shifts when a co-op player leaves; the Sad Onion RNG seed stays the player's for the whole run, saves included (IsaacScript getPlayerIndex; observed: obsyb1-2, harness sessions 5a, 5b).
-- shortcut: a mod calling Next() on that RNG changes the key only across a Continue (within a session the GetData tag below holds it), and that character's items then re-list under the current floor; switch to a sturdier key if that gets reported.
-- Characters can share one seed around Esau Jr. (a Jr. on its presser's twin's seed, a third copy's Jr. on an earlier Jr.'s seed, Birthright on a Jr.; in-game 2026-11-22),
-- so each character carries its key in a namespaced GetData() tag, which follows it through Esau Jr. storage within a session (in-game 2026-11-22). The first character of a seed keys by the seed;
-- one whose seed is already tagged this session is another character and takes the seed plus a multiple of SEED_SPAN (seeds are 32-bit), so a saved key still names its seed.
-- A tag stays with its character through a Tainted Lazarus Flip and back, and each Birthright twin keeps its own (harness sessions 5a, 5b, 2026-11-23); the same-seed Flip and twin cases rely on it.
-- The tag holds a token renewed by Roster.reset, so a tag from an earlier run or session never counts (a new run's player 0 had none, harness sessions 5a, 5b).
-- Exit & Continue wipes GetData (in-game 2026-11-22), and every character comes back with its own items (in-game 2026-11-22), already in place on its first update (harness sessions 5a, 5b, 2026-11-23), so after a Continue a character takes the saved key
-- on its seed whose owned items at the save equal its GetCollectibleNum(id, true) counts: the only such key, else the only one of those saved with its player type.
-- Failing that, the first character playing on a seed takes the key saved as live (not stored, not left) on it,
-- keeping its character N (user decision 2026-11-22): the game brings back the character playing at the save.
-- A saved stored key not yet handed out, and not matched by items, waits for its own character: a fresh Jr. on its seed (a newcomer holding Esau Jr. in its presser's place) is a new character
-- with a new character N, unless the key's saved Esau Jr. link is that presser (agent default 2026-11-22; a known limitation the user accepted 2026-12-06, the other checks covering it); a Flip or any other arrival may take it.
-- ReHUD saves only on exit (MC_PRE_GAME_EXIT), so after a crash the character numbers are those of the last exit; what the game restores after a crash is unobserved.
-- shortcut: matching leaves the rule above to decide for characters on one seed with identical owned items and type, items changed shortly before exit (the save holds the last scan), a learned innate count above what the engine still grants (see the innate shortcut:);
-- two characters may then swap character numbers,
-- or one returning through an Esau Jr. copy whose saved link names another gets a new character N; a fresh Esau Jr. character holding exactly a stored one's saved items takes that one's character N, and the stored one gets a new one when it returns (in play a fresh character holds the copy it was made with, while the copy a stored character used left with the next character, so this needs a stored one holding another Esau Jr. copy); no vanilla getter tells these apart (lua-api-notes.md Seeds and keys).
local SEED_SPAN = 1 << 32
local session, tagged = {}, {} -- this session's tag token; keys handed out this session
local liveAtSave = {} -- by seed, the keys of the saved rows that were live at the save
local ownedAtSave = {} -- by saved key, its owned item counts by id at the save (Roster.remember)
local itemConfig = Isaac.GetItemConfig()
local maxCollectibleID = itemConfig:GetCollectibles().Size - 1 -- includes modded items

local function holdsEsauJr(player)
	return player:GetCollectibleNum(CollectibleType.COLLECTIBLE_ESAU_JR, true) > 0
end

-- A character taking `old`'s place with `old`'s type and human: a Jr. keeps its presser's type (in-game 2026-11-22), Flip changes it, Clicker keeps the character.
-- Holding Esau Jr. is no test: pressed with a walked-on active still in the item queue, Isaac Jr. held that item and no Esau Jr. (harness sessions 5a, 5b).
local function esauJrPress(player, old)
	return player:GetPlayerType() == typeOf[old] and groupFor[player.ControllerIndex] == groupOf[old]
end

local function ownsExactly(player, counts)
	for id = 1, maxCollectibleID do
		if itemConfig:GetCollectible(id) and player:GetCollectibleNum(id, true) ~= (counts[id] or 0) then return false end
	end
	return true
end

-- The saved key on `seed`, not yet handed out, whose owned items at the save equal the player's: the only one, else the only one of those saved with the player's type.
local function matchByItems(player, seed)
	local equal, sameType = {}, {}
	for key, counts in pairs(ownedAtSave) do
		if key % SEED_SPAN == seed and not tagged[key] and ownsExactly(player, counts) then
			table.insert(equal, key)
			if typeOf[key] == player:GetPlayerType() then table.insert(sameType, key) end
		end
	end
	if #equal == 1 then return equal[1] end
	if #sameType == 1 then return sameType[1] end
end

-- `old`: the key at the player's GetPlayer index last update, the one a swap replaces.
local function playerKey(player, old)
	local seed, data = player:GetCollectibleRNG(1):GetSeed(), player:GetData()
	if type(data) ~= "table" then return seed end -- after a Mods-menu Lua reset GetData returns a number until restart
	local tag = data.ReHUD_key
	if tag and tag.session == session then return tag.key end
	local key = matchByItems(player, seed)
	if not key then
		key = seed
		for _, live in ipairs(liveAtSave[seed] or {}) do
			if not tagged[live] then key = live break end
		end
		local fresh = esauJrPress(player, old)
		while tagged[key] or (fresh and stored[key] and esauJrLink[key] ~= old) do key = key + SEED_SPAN end -- an untagged stored key is a saved one
	end
	tagged[key], data.ReHUD_key = true, { session = session, key = key }
	return key
end

function Roster.reset()
	session, tagged, temporary, keeper, liveAtSave, ownedAtSave = {}, {}, {}, {}, {}, {}
	numberOf, nextNumber = {}, 0
	stored, keyAt, lastPlayers = {}, {}, 0
	left = {}
	groupOf, groupFor, nextGroup = {}, {}, 0
	innateOf, typeOf, settleRemaining = {}, {}, {}
	twinOf, esauJrLink, twinLetter = {}, {}, {}
end

-- Registers a known character (from a save); a key already known keeps its number, and an out-of-range or taken number is refused.
-- A missing or out-of-range group (rows from before groups) gives the character a group of its own, after every real one and ordered by its number.
-- `row`: a validated saved row, fields as Roster.serialize writes them; key and number are integers of at least 0, swapped, left and summoned booleans, the rest may be nil.
-- Saved field names predate the glossary and stay for old saves: `swapped` is stored, `partner` the Tainted Lazarus twin, `summoned` a temporary character, `esauJr` the Esau Jr. link.
-- `innate`: parsed innate counts by player type, nil to re-learn. `type`: nil in saves before it was saved; a stored character's single Tainted Lazarus innate row stands in.
-- `twin`: the twin letter, "a" or "b"; a number is shared only by two rows with different letters. Saves before twin letters have none: their twins keep the numbers
-- they had and show no letter until the run ends; a twin first appearing after the Continue (Dead Tainted Lazarus's first Flip, Clicker into Jacob and Esau) is numbered by the twin rules.
function Roster.claim(row)
	local key, number, group = row.key, row.number, row.group
	if numberOf[key] or number > MAX_NUMBER then return end
	for other, taken in pairs(numberOf) do
		if taken == number and not (row.twin and twinLetter[other] and twinLetter[other] ~= row.twin) then return end
	end
	numberOf[key], twinLetter[key] = number, row.twin
	if not row.summoned then nextNumber = math.max(nextNumber, number + 1) end -- a temporary character's number is free once he goes
	stored[key], left[key], innateOf[key] = row.swapped or nil, row.left or nil, row.innate
	typeOf[key] = row.type or (row.swapped and savedLazarusType(row.innate)) or nil
	twinOf[key], esauJrLink[key], temporary[key] = row.partner, row.swapped and row.esauJr or nil, row.summoned or nil
	if not row.swapped and not row.left then
		local seed = key % SEED_SPAN
		liveAtSave[seed] = liveAtSave[seed] or {}
		table.insert(liveAtSave[seed], key)
	end
	if group and group <= MAX_NUMBER then
		nextGroup = math.max(nextGroup, group + 1)
	else
		group = MAX_NUMBER + 1 + number
	end
	groupOf[key] = group
end

-- Records each claimed character's owned item counts at the save, for matching after a Continue: its copies without a clock minus its innate ones for its saved type.
-- `unclocked`: copies without a clock by key, then id; false for a character holding a copy of unknown kind (saves before 2.8). That one gets no counts,
-- and neither does one without innate counts for its saved type (saved while settling, or saves without type or innate).
function Roster.remember(unclocked)
	for key in pairs(numberOf) do
		local innate = innateOf[key] and typeOf[key] and innateOf[key][typeOf[key]]
		if unclocked[key] ~= false and innate then
			local counts = {}
			for id, n in pairs(unclocked[key] or {}) do
				if n > (innate[id] or 0) then counts[id] = n - (innate[id] or 0) end
			end
			ownedAtSave[key] = counts
		end
	end
end

-- Counts down the settle window and starts one when the character appears as a player type it has no innate counts for.
local function settle(key, playerType)
	settleRemaining[key] = settleRemaining[key] and settleRemaining[key] > 1 and settleRemaining[key] - 1 or nil
	innateOf[key] = innateOf[key] or {}
	if innateOf[key][playerType] then return end -- a type seen before (The Forgotten and his Soul) does not settle again
	innateOf[key][playerType], settleRemaining[key] = {}, SETTLE_UPDATES
end

-- Whether no other character holds `key`'s character number.
local function alone(key)
	for other, n in pairs(numberOf) do
		if other ~= key and n == numberOf[key] then return false end
	end
	return true
end

-- Clears every record of `key` and its twin's link to it; esauJrLink links to it stay on purpose (mergeTarget skips linked keys, an Esau Jr. return matches only keys in play, and a saved link is restored only for stored rows).
-- A twin left alone by it (a merge) loses its letter.
local function forget(key)
	local number = numberOf[key]
	numberOf[key], twinLetter[key] = nil, nil
	for other, n in pairs(numberOf) do
		if n == number and alone(other) then twinLetter[other] = nil end
	end
	groupOf[key], stored[key], left[key] = nil, nil, nil
	innateOf[key], typeOf[key], settleRemaining[key] = nil, nil, nil
	if twinOf[key] then twinOf[twinOf[key]] = nil end
	twinOf[key], esauJrLink[key], temporary[key], keeper[key] = nil, nil, nil, nil
end

-- Fallback for twins no Flip linked (observe links the Flip itself): links each unlinked Tainted Lazarus character to the first unlinked one of the other type
-- in its group, oldest number first. That covers both twins appearing at once (Birthright before the first Flip) and saves without `partner`.
-- shortcut: in a save without esauJr (2.7 and 2.8 test builds), this fallback links a stored Esau Jr. original with its Jr. once that Jr. flips, so the Jr.'s flip back, Clicker or ChangePlayerType out merges the original into it. Drop this fallback once those saves are gone.
local function pairTwins()
	local unlinked = {}
	for key in pairs(numberOf) do
		if not left[key] and not twinOf[key] and not esauJrLink[key] and TAINTED_LAZARUS[typeOf[key]] then table.insert(unlinked, key) end
	end
	table.sort(unlinked, function(a, b) return numberOf[a] < numberOf[b] end)
	for i, a in ipairs(unlinked) do
		for j = i + 1, #unlinked do
			local b = unlinked[j]
			if not twinOf[a] and not twinOf[b] and groupOf[a] == groupOf[b] and typeOf[a] ~= typeOf[b] then twinOf[a], twinOf[b] = b, a end
		end
	end
end

-- The twin in play that stored character `key` merges into: one no longer the other type of their duo.
local function mergeTarget(key, byKey)
	if esauJrLink[key] then return end
	local twin = twinOf[key]
	local p = twin and byKey[twin]
	if not p or p.ghost then return end
	local t = typeOf[twin]
	if TAINTED_LAZARUS[t] and t ~= typeOf[key] then return end
	return twin
end

-- Key of the first living one of `players` in the group.
local function presentIn(players, group)
	for _, p in ipairs(players) do
		if groupOf[p.key] == group and not p.ghost then return p.key end
	end
end

-- Merges each stored Tainted Lazarus character whose twin is no longer the other type of their duo into `merged`.
local function resolveStored(byKey, merged)
	for key in pairs(stored) do
		local into = mergeTarget(key, byKey)
		if into then
			merged[key] = into
			forget(key)
		end
	end
end

local STORED, LEFT = "stored", "left"
-- What became of `old`, in play last update and gone now unstored: STORED, LEFT, or the key it merged into. `lost`: members each group has fewer than last update.
local function vanished(old, byKey, players, inBefore, lost)
	-- shortcut: a Flip or Esau Jr. swap in the same update as another group's count change (a co-op leave, or a Clicker merge or split) is not seen as a swap, so the stored character reads as left (items kept, hidden) until it plays again; compare counts per group if that gets reported.
	local twin = twinOf[old]
	-- Birthright lost: Flip stores the twin again; or an Esau Jr. swap stored its twin with it (in play last update, stored this one), not a long-stored twin of a leaver
	if byKey[twin] or (stored[twin] and inBefore[twin]) then return STORED end
	if keeper[old] then return LEFT end
	-- A group that kept its count swapped, so a co-op leave beside it stays a leave.
	return (lost[groupOf[old]] or 0) > 0 and presentIn(players, groupOf[old]) or LEFT
end

-- Stores `old`, no longer passed, when `p` (of type `t`) took its index by a swap rather than a join after a leave.
local function storeSwap(p, old, t, sameCount)
	local esauJrReturn = esauJrLink[p.key] == old
	-- A press or return can also send away a Birthright twin, so the count may drop.
	local pressed = esauJrPress(p.player, old)
	local esauJrNew = pressed and not numberOf[p.key]
	-- A stored character returning with Esau Jr. swapped too, whatever the count does (a Birthright pair coming back raises it; design guard, unobserved).
	local storedReturn = stored[p.key] and (sameCount or holdsEsauJr(p.player))
	if not (esauJrReturn or esauJrNew or storedReturn or (sameCount and not numberOf[p.key])) then return end
	stored[old] = true
	if esauJrReturn or pressed then esauJrLink[old] = p.key end
	-- Flip: each Flip relinks, as the characters it switches between change around Esau Jr. (Tainted Lazarus Jr. flips to Dead Tainted Lazarus; once Dead Tainted Lazarus uses Esau Jr., Flip switches Dead Tainted Lazarus Jr. and Tainted Lazarus Jr., in-game 2026-11-22).
	if esauJrReturn or not (TAINTED_LAZARUS[t] and TAINTED_LAZARUS[typeOf[old]] and t ~= typeOf[old]) then return end
	for _, key in ipairs({ old, p.key }) do
		if twinOf[key] then twinOf[twinOf[key]] = nil end
	end
	twinOf[old], twinOf[p.key] = p.key, old
end

-- A new character's number: a temporary character takes the lowest number nobody holds now; any other the next number, skipping those temporary characters hold.
local function numberFor(isTemporary)
	local held = {}
	for _, n in pairs(numberOf) do held[n] = true end
	local n = isTemporary and 0 or nextNumber
	while held[n] do n = n + 1 end
	if not isTemporary then nextNumber = n + 1 end
	return n
end

-- The character newcomer `p` (type `t`, group `group`) joins as twin, see twinLetter: `old` (the one it swapped with, a Flip) first, else one in play this update.
local function twinFor(p, t, group, old, players)
	local want = DUO_TYPE[t]
	if not want or temporary[p.key] or esauJrPress(p.player, old) then return end
	local function fits(key, keyType)
		return key ~= p.key and numberOf[key] and not temporary[key] and keyType == want and groupOf[key] == group and alone(key)
	end
	if old and fits(old, typeOf[old]) then return old end
	for _, q in ipairs(players) do
		if fits(q.key, q.player:GetPlayerType()) then return q.key end
	end
end

-- Numbers newcomer `p`: as a twin, or with a number of its own (a Tainted Lazarus not made by Esau Jr. reserving it for its Dead Tainted Lazarus).
local function numberNewcomer(p, t, old, players)
	local twin = twinFor(p, t, groupOf[p.key], old, players)
	if twin then
		numberOf[p.key], twinLetter[p.key], twinLetter[twin] = numberOf[twin], letterFor(t), letterFor(DUO_TYPE[t])
		return
	end
	numberOf[p.key] = numberFor(temporary[p.key])
	if TAINTED_LAZARUS[t] and not esauJrPress(p.player, old) then twinLetter[p.key] = letterFor(t) end
end

-- Sets `p.key` on each of `players` ({ index, player, ghost }), numbers newcomers and marks swaps; returns the players by key,
-- and the keys of characters merged this update, each with the key it merged into.
-- Must run every update: a swap is told from a leave by comparing with the previous update.
function Roster.observe(players)
	newcomer = {}
	pairTwins() -- by the types of the last update, so a crossing this update still finds its twin
	local byKey = {}
	for _, p in ipairs(players) do
		p.key = playerKey(p.player, keyAt[p.index])
		byKey[p.key] = p
	end

	-- A swap keeps the player count and puts a new or stored character at the index of one no longer passed.
	local sameCount, now = #players == lastPlayers, {}
	for _, p in ipairs(players) do
		local old = keyAt[p.index]
		local t = p.player:GetPlayerType()
		if old and not byKey[old] then storeSwap(p, old, t, sameCount) end
		stored[p.key], left[p.key], esauJrLink[p.key] = nil, nil, nil -- back in play: resumes
		if p.player.Parent then
			if TEMPORARY_TYPE[t] then temporary[p.key] = true else keeper[p.key] = true end
		end
		local controller = p.player.ControllerIndex
		if not numberOf[p.key] then
			newcomer[p.key] = true
			groupOf[p.key] = groupFor[controller] or nextGroup
			if groupOf[p.key] == nextGroup then nextGroup = nextGroup + 1 end
			numberNewcomer(p, t, old, players)
		end
		groupFor[controller] = groupFor[controller] or groupOf[p.key]
		now[p.index] = p.key
		if not p.ghost then -- a ghost learns once it is back
			typeOf[p.key] = t
			settle(p.key, t)
		end
	end
	local before, merged, lost, inBefore = keyAt, {}, {}, {} -- lost: members each group has fewer than at the last observe
	keyAt, lastPlayers = now, #players
	for _, key in pairs(before) do
		lost[groupOf[key]], inBefore[key] = (lost[groupOf[key]] or 0) + 1, true
	end
	for _, p in ipairs(players) do lost[groupOf[p.key]] = (lost[groupOf[p.key]] or 0) - 1 end
	for key in pairs(temporary) do
		if not byKey[key] and not stored[key] then forget(key) end -- also one saved but gone after a Continue
	end
	for _, old in pairs(before) do
		local fate = numberOf[old] and not byKey[old] and not stored[old] and vanished(old, byKey, players, inBefore, lost)
		if fate == STORED then
			stored[old] = true
			if typeOf[twinOf[old]] == typeOf[old] then esauJrLink[old] = twinOf[old] end -- Esau Jr. can take the twin's seed
		elseif fate == LEFT then
			Roster.markLeft(old) -- also catches a leaver without items
		elseif fate then
			merged[old] = fate
			forget(old)
		end
	end
	resolveStored(byKey, merged)
	return byKey, merged
end

function Roster.number(key)
	return numberOf[key]
end

function Roster.letter(key)
	return twinLetter[key]
end

function Roster.group(key)
	return groupOf[key]
end

function Roster.isStored(key)
	return stored[key] == true
end

function Roster.isNewcomer(key)
	return newcomer[key] == true
end

-- A known character no longer passed and not stored has left the run. With no character of the same player still present,
-- that player's stored characters leave too.
function Roster.markLeft(key)
	left[key] = true
	local group = groupOf[key]
	for _, present in pairs(keyAt) do
		if groupOf[present] == group then return end
	end
	for other in pairs(stored) do
		if groupOf[other] == group then stored[other], left[other], esauJrLink[other] = nil, true, nil end
	end
end

function Roster.isLeft(key)
	return left[key] == true
end

-- Innate copies of the item for the character's current type; while it settles, `unexplained` (copies the tracker could not attribute) raises the count.
function Roster.innate(key, id, unexplained)
	local counts = innateOf[key][typeOf[key]]
	if settleRemaining[key] and unexplained and unexplained > (counts[id] or 0) then counts[id] = unexplained end
	return counts[id] or 0
end

function Roster.isSettling(key)
	return settleRemaining[key] ~= nil
end

-- Saved form of a character's innate counts, { { type, ids } } with an id once per copy; nil when none were learned. A type still settling is left out, so it settles again after a continue.
local function innateRows(key)
	if not innateOf[key] then return end
	local rows = {}
	for playerType, counts in pairs(innateOf[key]) do
		if playerType == typeOf[key] and settleRemaining[key] then goto nextType end
		local ids = {}
		for id, n in pairs(counts) do
			for _ = 1, n do table.insert(ids, id) end
		end
		table.insert(rows, { type = playerType, ids = ids })
		::nextType::
	end
	return rows
end

-- Every known character, item-less ones included, so numbers survive a continue.
function Roster.serialize()
	local rows = {}
	for key, number in pairs(numberOf) do
		table.insert(rows, { key = key, number = number, group = groupOf[key], swapped = stored[key] == true, left = left[key] == true, innate = innateRows(key), type = typeOf[key], partner = twinOf[key], esauJr = esauJrLink[key], summoned = temporary[key], twin = twinLetter[key] })
	end
	return rows
end

return Roster
