-- Loot: auto loot as fast as the client allows.
--
-- What makes it fast:
--   * The engine's own auto loot takes one slot per tick of the autoLootRate setting (150 ms by default). The setting
--     is put at 0, and the game's Auto Loot setting (autoLootDefault) on, while the switch is on; their earlier values
--     are kept (AutomatonDB, AutomatonCharDB: Loot.sync) and put back when it is switched off.
--   * LOOT_READY is the first word that a loot window is coming, before the window opens (LOOT_OPENED). Every slot is
--     asked for there, at once, from the last to the first (taking one does not move the ones before it), so the server
--     gets every request in the same moment: what is left is its round trip.
--   * A slot the server still holds (locked) is asked for again every RETRY seconds; each slot taken (LOOT_SLOT_CLEARED)
--     counts as progress. When the window is empty it is closed at once, without waiting for the game.
--   * Nothing taken for STALL seconds (bags full, a quest item you cannot carry, a master looter's item): the run ends
--     and the window stays, so you can see what is left.
-- The game's loot key (Shift unless rebound: AUTOLOOTTOGGLE) loots by hand as usual. With master loot, only coin and
-- items under the loot threshold are taken (the rest is the master looter's to hand out). Binding on pickup and rolls
-- are never confirmed: those are yours.
--
-- The choice of slots (Loot.slotsToTake) is pure, so the tests can run it alone.

local _, Automaton = ...
local Loot = {}
Automaton.Loot = Loot

Loot.RETRY = 0.05     -- seconds between asking again for slots still held
Loot.STALL = 0.5      -- seconds without a slot taken after which the run ends and the window stays
Loot.THRESHOLD = 2    -- the loot threshold when the client does not say (uncommon)

--------------------------------------------------------------------------------
-- Pure decisions
--------------------------------------------------------------------------------

-- The slots to ask for, last first. `slots[i]` = { locked, quality, isCoin, empty } for loot slot i; `masterLoot`
-- whether a master looter hands out what is at or over `threshold`.
function Loot.slotsToTake(slots, masterLoot, threshold)
    local take = {}
    for i = #slots, 1, -1 do
        local slot = slots[i]
        if slot and not slot.empty and not slot.locked then
            if not masterLoot or slot.isCoin or (type(slot.quality) == "number" and slot.quality < threshold) then
                take[#take + 1] = i
            end
        end
    end
    return take
end

--------------------------------------------------------------------------------
-- The game
--------------------------------------------------------------------------------

local function slotCount()
    return tonumber(Automaton.call("GetNumLootItems")) or 0
end

-- Occupied loot slots remaining: GetNumLootItems returns the highest slot index, so cleared lower slots leave nil holes.
local function count()
    local n = 0
    for i = 1, slotCount() do
        local icon, name = Automaton.call("GetLootSlotInfo", i)
        if icon ~= nil or name ~= nil then n = n + 1 end
    end
    return n
end

local function readSlots()
    local slots = {}
    for i = 1, slotCount() do
        local icon, name, _, _, quality, locked, _, _, _, isCoin = Automaton.call("GetLootSlotInfo", i)
        if icon ~= nil or name ~= nil then
            slots[i] = { quality = quality, locked = locked and true or false, isCoin = isCoin and true or false }
        else
            slots[i] = { empty = true }
        end
    end
    return slots
end

local function masterLoot()
    local method = Automaton.call("C_PartyInfo.GetLootMethod")
    local master = Enum and Enum.LootMethod and Enum.LootMethod.Masterlooter
    if method == nil or master == nil then return false end
    return method == master
end

local function threshold()
    return tonumber(Automaton.call("GetLootThreshold")) or Loot.THRESHOLD
end

-- Ask for every slot that may be taken now. Returns how many slots the window still has after.
local function sweep()
    local slots = readSlots()
    for _, i in ipairs(Loot.slotsToTake(slots, masterLoot(), threshold())) do Automaton.call("LootSlot", i) end
    return count()
end

local function cvar(name)
    if type(Automaton.api("C_CVar.GetCVar")) == "function" then return Automaton.call("C_CVar.GetCVar", name) end
    return Automaton.call("GetCVar", name)
end

local function setCVar(name, value)
    if type(Automaton.api("C_CVar.SetCVar")) == "function" then
        Automaton.call("C_CVar.SetCVar", name, value)
    else
        Automaton.call("SetCVar", name, value)
    end
end

-- Is the game auto looting this window? LOOT_READY says; else the game's rule: Auto Loot on, unless the loot key is held.
local function autoLooting(said)
    if type(said) == "boolean" then return said end
    local on = cvar("autoLootDefault") == "1"
    local key = Automaton.call("IsModifiedClick", "AUTOLOOTTOGGLE") and true or false
    return on ~= key
end

local runner = CreateFrame("Frame")
local run -- { left = slots in the window, stalled = seconds without progress, since = seconds since the last sweep }

local function stop()
    run = nil
    runner:SetScript("OnUpdate", nil)
end

local function empty()
    stop()
    Automaton.call("CloseLoot")
end

local function onUpdate(_, elapsed)
    local left = count()
    if left == 0 then return empty() end
    if left < run.left then
        run.left, run.stalled = left, 0
    else
        run.stalled = run.stalled + elapsed
        if run.stalled >= Loot.STALL then return stop() end
    end
    run.since = run.since + elapsed
    if run.since >= Loot.RETRY then
        run.since = 0
        if sweep() == 0 then return empty() end
    end
end

-- LOOT_READY.
function Loot.ready(autoloot)
    if run or not Automaton.db().loot or not autoLooting(autoloot) then return end
    local left = sweep()
    if left == 0 then return Automaton.call("CloseLoot") end
    run = { left = left, stalled = 0, since = 0 }
    runner:SetScript("OnUpdate", onUpdate)
end

-- LOOT_SLOT_CLEARED: a slot was taken.
function Loot.slotCleared()
    if not run then return end
    local left = count()
    if left == 0 then return empty() end
    run.left, run.stalled = left, 0
end

-- LOOT_CLOSED.
function Loot.closed() stop() end

function Loot.running() return run ~= nil end

local pending = false -- a change of the settings waits for the end of combat

-- The game's settings for auto loot, as the switch says: on, the fastest (earlier values kept); off, put back.
-- At login, when the switch changes (or this character's settings do), and after combat if one had to wait.
--
-- The game keeps Auto Loot (autoLootDefault) for the whole account and its rate (autoLootRate) for each character, so
-- their earlier values are kept the same way: AutomatonDB.lootSaved and AutomatonCharDB.lootRateSaved. (Automaton
-- 0.10 kept the rate in lootSaved too: that one is the rate from before Automaton, lootRateBefore, for a character
-- whose rate is still the 0 it set. Only at a character's first sync since (lootRateSeen): a 0 after that is not ours.)
function Loot.sync()
    if Automaton.call("InCombatLockdown") then
        pending = true
        return
    end
    pending = false
    local account, char = Automaton.account(), Automaton.character()
    if type(account.lootSaved) == "table" and account.lootSaved.autoLootRate ~= nil then
        if account.lootRateBefore == nil then account.lootRateBefore = account.lootSaved.autoLootRate end
        account.lootSaved.autoLootRate = nil
    end
    local rate = cvar("autoLootRate")
    local before = not char.lootRateSeen and rate == "0" and account.lootRateBefore or nil
    char.lootRateSeen = true
    if Automaton.db().loot then
        if account.lootSaved == nil then account.lootSaved = { autoLootDefault = cvar("autoLootDefault") } end
        setCVar("autoLootDefault", "1")
        if rate ~= nil then
            if char.lootRateSaved == nil then
                char.lootRateSaved = before or rate
            end
            setCVar("autoLootRate", "0")
        end
    else
        if type(account.lootSaved) == "table" then
            if account.lootSaved.autoLootDefault ~= nil then setCVar("autoLootDefault", account.lootSaved.autoLootDefault) end
            account.lootSaved = nil
        end
        if char.lootRateSaved ~= nil then
            setCVar("autoLootRate", char.lootRateSaved)
            char.lootRateSaved = nil
        elseif before ~= nil then
            setCVar("autoLootRate", before)
        end
    end
end

-- PLAYER_REGEN_ENABLED.
function Loot.combatEnded()
    if pending then Loot.sync() end
end
