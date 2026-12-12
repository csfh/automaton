-- Automaton: the chores at the quest giver, the mailbox and in the bags, done for you.
--   Automaton.lua  this file: the namespace, the saved settings (shared, or per character), chat output, the one lookup the chores use for the game
--   Quests.lua     accepts and hands in quests, and picks an NPC's only chat option (pure decisions: Quests.mayTurnIn,
--                  pick, pause, gossipOption)
--   Loot.lua       auto loots as fast as the client allows (pure: Loot.slotsToTake)
--   Mail.lua       takes the money and items of every mail, at the game's Open All pace (pure: Mail.nextAction)
--   Containers.lua opens the containers in the bags, one at a time (pure: Containers.shouldOpen, busy, pick, settle)
--   Merchant.lua   at a vendor, sells the junk and repairs (pure: Merchant.repairWith)
--   Ranks.lua      a new rank of a spell takes the old one's place on the action bars (pure: rankOf, slotsToReplace)
--   Settings.lua   the page in the game's Settings: a switch per chore
--   Events.lua     listens to the game and calls the above
-- Every file of the addon receives the same table as its second argument (`local _, Automaton = ...`).

local _, Automaton = ...

-- The switches, saved in AutomatonDB (or per character: below), all on at first but guildRepair. (Keys from
-- Automaton 0.4 and before, such as acceptQuests, may still be in the file: they are not read.)
Automaton.DEFAULTS = {
    accept = true,     -- open and accept the quests an NPC offers
    turnIn = true,     -- hand in finished quests (never one with a reward to choose, one that costs gold, or a repeatable one)
    gossip = true,     -- pick an NPC's only chat option when there are no quests to accept or hand in
    mail = true,       -- take the money and items of every mail when a mailbox opens
    containers = true, -- open the containers in the bags (satchels, clams), one at a time, when no window would take them
    loot = true,       -- auto loot as fast as the client allows (lootSaved: the game's auto loot settings from before)
    junk = true,       -- sell the junk (grey items) at a vendor
    repair = true,     -- repair everything at a vendor that repairs, with the player's own gold
    guildRepair = false, -- ... with the guild bank's money instead, where the guild allows it (off: it is the guild's)
    ranks = true,      -- put a newly trained rank of a spell in place of the rank used on the action bars
}

-- The switches are shared by every character (AutomatonDB), unless a character has its own: "Settings for this
-- character only" on the page. That character's own are in AutomatonCharDB (saved per character):
--   AutomatonCharDB = { own = true or false, switches = { accept = ..., ... }, lootRateSaved = "150", lootRateSeen = true }
-- `switches` is made from the shared ones the first time `own` goes on, and kept when it goes off (for the next time).

local function fill(switches)
    for key, value in pairs(Automaton.DEFAULTS) do
        if switches[key] == nil then switches[key] = value end
    end
    return switches
end

-- The shared settings, with whatever is missing put in. Valid once the addon has loaded (ADDON_LOADED for
-- "Automaton"). Also what is not a switch and belongs to the whole account (Loot.lua: lootSaved).
function Automaton.account()
    AutomatonDB = type(AutomatonDB) == "table" and AutomatonDB or {}
    return fill(AutomatonDB)
end

-- This character's table (never nil): `own`, its own `switches` once it has had them, and what belongs to this
-- character alone (Loot.lua: lootRateSaved).
function Automaton.character()
    AutomatonCharDB = type(AutomatonCharDB) == "table" and AutomatonCharDB or {}
    return AutomatonCharDB
end

-- Whether this character has its own switches.
function Automaton.ownSettings()
    local char = Automaton.character()
    return char.own == true and type(char.switches) == "table"
end

-- Give this character its own switches (on: the shared ones copied, the first time) or go back to the shared ones.
function Automaton.setOwnSettings(on)
    local char = Automaton.character()
    if on and type(char.switches) ~= "table" then
        local shared, copy = Automaton.account(), {}
        for key in pairs(Automaton.DEFAULTS) do copy[key] = shared[key] end
        char.switches = copy
    end
    char.own = on and true or false
end

-- The switches in force for this character, with whatever is missing put in: its own, or the shared ones.
function Automaton.db()
    if Automaton.ownSettings() then return fill(Automaton.character().switches) end
    return Automaton.account()
end

-- One line in the chat.
function Automaton.say(text)
    print("|cff55ff55Automaton|r " .. text)
end

-- Copper as "3g 4s 5c" (leaving out what is zero).
function Automaton.money(copper)
    copper = math.floor(tonumber(copper) or 0)
    if copper <= 0 then return "0c" end
    local gold, silver, rest = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
    local parts = {}
    if gold > 0 then parts[#parts + 1] = gold .. "g" end
    if silver > 0 then parts[#parts + 1] = silver .. "s" end
    if rest > 0 then parts[#parts + 1] = rest .. "c" end
    return table.concat(parts, " ")
end

--------------------------------------------------------------------------------
-- The game. Every chore reaches it through here, looked up by name at the call, so one this client lacks does
-- nothing.
--------------------------------------------------------------------------------

-- The value at a dotted name ("C_GossipInfo.GetOptions", "GetTime"), or nil when a segment is missing. A bare name is
-- taken from C_Container when that client has it there (the bag functions moved), and from _G otherwise.
function Automaton.api(path)
    if not path:find(".", 1, true) then
        local containers = _G.C_Container
        if type(containers) == "table" and containers[path] then return containers[path] end
        return _G[path]
    end
    local value = _G
    for part in path:gmatch("[^.]+") do
        if type(value) ~= "table" then return nil end
        value = value[part]
    end
    return value
end

-- Every answer that function gives, or nil when it is missing or the call errors. (A yes or no from an older client
-- may be 1 or nil rather than true or false: callers only test those for truth.)
local function finish(ok, ...)
    if ok then return ... end
    return nil
end

function Automaton.call(path, ...)
    local func = Automaton.api(path)
    if type(func) ~= "function" then return nil end
    return finish(pcall(func, ...))
end

-- True when that function is there and ran; false when it is missing or the call errors.
function Automaton.act(path, ...)
    local func = Automaton.api(path)
    if type(func) ~= "function" then return false end
    local ok = pcall(func, ...)
    return ok
end

-- A value the client will not let an addon read (a secret value): nil when it is, so callers never compare or store it.
function Automaton.readable(value)
    if value == nil then return nil end
    local isSecret = Automaton.api("issecretvalue")
    if type(isSecret) == "function" and isSecret(value) then return nil end
    return value
end

-- The game's clock, or 0 when it cannot be asked.
function Automaton.now()
    return Automaton.call("GetTime") or 0
end

-- The first of `entries` (in order) that was not tried in the last `window` seconds. `tried` maps an entry's key to
-- the time it was tried; this does not write it. Tried exactly `window` seconds ago is due again.
function Automaton.pick(entries, tried, now, window)
    for _, entry in ipairs(entries) do
        local at = tried[entry.key]
        if not (at and now - at < window) then return entry end
    end
    return nil
end

-- The bags that hold items: the backpack and the bag slots (and the reagent bag, on a client that has one).
function Automaton.bags()
    local last = (Automaton.api("NUM_BAG_SLOTS") or 4) + (Automaton.api("NUM_REAGENTBAG_SLOTS") or 0)
    local list = {}
    for bag = 0, last do list[#list + 1] = bag end
    return list
end

function Automaton.numSlots(bag)
    return Automaton.call("GetContainerNumSlots", bag) or 0
end

function Automaton.itemInfo(bag, slot)
    local info = Automaton.call("GetContainerItemInfo", bag, slot)
    if type(info) == "table" then return info end
    return nil
end

function Automaton.useItem(bag, slot)
    Automaton.call("UseContainerItem", bag, slot)
end

-- Free slots across the bags. A bag whose free-slot call answers with a kind other than 0 is a profession bag: most
-- items do not fit, so it is not counted. Missing, the answer is 0.
function Automaton.freeSlots()
    if type(Automaton.api("GetContainerNumFreeSlots")) ~= "function" then return 0 end
    local free = 0
    for _, bag in ipairs(Automaton.bags()) do
        local slots, kind = Automaton.call("GetContainerNumFreeSlots", bag)
        if (kind or 0) == 0 then free = free + (tonumber(slots) or 0) end
    end
    return free
end

-- Run `func` after `seconds`; nothing happens on a client without C_Timer.
function Automaton.after(seconds, func)
    Automaton.call("C_Timer.After", seconds, func)
end
