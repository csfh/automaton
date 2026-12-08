-- Ranks: a new rank of a spell, trained, takes the place of the rank you used on the action bars.
--
-- On this server spells have ranks ("Rank 3" under the name), and the bars keep the rank they held when a higher one
-- is learned. When the game says a spell was learned (LEARNED_SPELL_IN_SKILL_LINE, or LEARNED_SPELL_IN_TAB on a
-- client that has that instead), its ID waits until the spellbook has settled (the next SPELLS_CHANGED, or a moment
-- later), as the new rank's name and rank may not be known at the event. Then, for each spell name learned, only its
-- highest new rank counts (a trainer visit that buys ranks 3 and 4 puts rank 4 straight in):
--
--   * the action slots (1 to 180: the six pages, the form and stance pages, the extra bars) that hold that spell at a
--     lower rank are found, and of those, the ones with the highest such rank (the rank you use) get the new one. A
--     lower rank kept on purpose on another button (a healer's small heal) stays.
--   * each is swapped with the game's own calls: pick the new rank up (C_Spell.PickupSpell), put it on the slot
--     (PlaceAction, which leaves the old one on the cursor), and drop the cursor. The slot is then checked: if it does
--     not hold the new rank, the old one is put back (it is on the cursor) and the spellbook's own pick-up is tried
--     (C_SpellBook.PickupSpellBookItem); if that does not do it either, it says so once and leaves that spell.
--   * never in combat (the game forbids it: it waits for combat to end) and never with something on the cursor (the
--     player is dragging: it tries again shortly).
--
-- A spell with no number in its subtext ("Racial", "Passive", none) is never touched, and only spell slots are looked
-- at: macros and items stay. One line in the chat per spell changed.
--
-- Pure: Ranks.rankOf, Ranks.slotsToReplace.

local _, Automaton = ...
local Ranks = {}
Automaton.Ranks = Ranks

Ranks.SLOTS = 180  -- action slots looked at
Ranks.SETTLE = 0.5 -- seconds after a learn before it is handled, if SPELLS_CHANGED has not come first
Ranks.RETRY = 0.5  -- seconds before trying again (cursor busy, the new rank not known yet)
Ranks.TRIES = 6    -- tries for a spell whose rank is not known yet

-- The rank in a spell's subtext ("Rank 3", "Rang 3"): its trailing number, or nil.
function Ranks.rankOf(subtext)
    if type(subtext) ~= "string" then return nil end
    return tonumber(subtext:match("(%d+)%s*$"))
end

-- Which slots get rank `newRank`: of `slots` ({ slot, rank } holding the same spell), those below it with the highest
-- such rank. None when a slot holds that rank or a higher one already (the rank used is current: the game put it
-- there, or it was there before), so a lower rank kept on purpose is never taken for the one used. A list of slot
-- numbers, possibly empty.
function Ranks.slotsToReplace(slots, newRank)
    local top
    for _, s in ipairs(slots) do
        if s.rank and s.rank >= newRank then return {} end
    end
    for _, s in ipairs(slots) do
        if s.rank and s.rank < newRank and (not top or s.rank > top) then top = s.rank end
    end
    local out = {}
    if not top then return out end
    for _, s in ipairs(slots) do
        if s.rank == top then out[#out + 1] = s.slot end
    end
    return out
end

local queue = {}   -- spellID -> tries so far, learned and not handled yet
local waiting = false
local timerSet = false

local function spellInfo(id)
    local name = Automaton.call("C_Spell.GetSpellName", id)
    return name, Ranks.rankOf(Automaton.call("C_Spell.GetSpellSubtext", id))
end

local function holds(slot, id)
    local kind, actionID = Automaton.call("GetActionInfo", slot)
    return kind == "spell" and actionID == id
end

-- Put spell `id` on `slot` with `pickup`; true if the slot holds it after. Otherwise the slot is as it was.
local function placeWith(pickup, slot, id)
    pickup()
    if not Automaton.call("GetCursorInfo") then return false end
    Automaton.call("PlaceAction", slot)
    if holds(slot, id) then Automaton.call("ClearCursor"); return true end
    Automaton.call("PlaceAction", slot) -- (the old action was on the cursor: back in its slot)
    Automaton.call("ClearCursor")
    return false
end

local function place(slot, id)
    if placeWith(function() Automaton.call("C_Spell.PickupSpell", id) end, slot, id) then return true end
    if type(Automaton.api("C_SpellBook.FindSpellBookSlotForSpell")) ~= "function" then return false end
    if type(Automaton.api("C_SpellBook.PickupSpellBookItem")) ~= "function" then return false end
    local index, bank = Automaton.call("C_SpellBook.FindSpellBookSlotForSpell", id, true)
    if index then
        return placeWith(function() Automaton.call("C_SpellBook.PickupSpellBookItem", index, bank) end, slot, id)
    end
    return false
end

local process

local function later(seconds)
    if timerSet then return end
    timerSet = true
    Automaton.after(seconds, function() timerSet = false; process() end)
end

-- Handle what was learned: out of combat, with an empty cursor.
process = function()
    if next(queue) == nil then return end
    if not Automaton.db().ranks then queue = {}; return end
    if Automaton.call("InCombatLockdown") then waiting = true; return end
    if Automaton.call("GetCursorInfo") then return later(Ranks.RETRY) end
    waiting = false

    -- the highest new rank of each spell name (a name or rank not known yet: kept for another try)
    local best, again = {}, false
    for id, tries in pairs(queue) do
        local name, rank = spellInfo(id)
        if name and rank then
            if not best[name] or rank > best[name].rank then best[name] = { id = id, rank = rank, tries = tries } end
            queue[id] = nil
        elseif tries + 1 < Ranks.TRIES then
            queue[id] = tries + 1
            again = true
        else
            queue[id] = nil
        end
    end

    if next(best) then
        -- the spell slots, by name (a slot of that name whose rank is not known yet: that spell waits for another try,
        -- rather than a lower rank being taken for the one used)
        local byName = {}
        for slot = 1, Ranks.SLOTS do
            if Automaton.call("HasAction", slot) then
                local kind, id = Automaton.call("GetActionInfo", slot)
                if kind == "spell" and id then
                    local name, rank = spellInfo(id)
                    if name and best[name] then
                        if rank then
                            byName[name] = byName[name] or {}
                            table.insert(byName[name], { slot = slot, rank = rank })
                        elseif not best[name].unsure then
                            best[name].unsure = true
                            local tries = (best[name].tries or 0) + 1
                            if tries < Ranks.TRIES then
                                queue[best[name].id] = tries
                                again = true
                            end
                        end
                    end
                end
            end
        end
        for name, new in pairs(best) do
            local slots = new.unsure and {} or Ranks.slotsToReplace(byName[name] or {}, new.rank)
            local done, from = 0, nil
            for _, slot in ipairs(slots) do
                if not from then from = select(2, spellInfo(select(2, Automaton.call("GetActionInfo", slot)))) end
                if place(slot, new.id) then
                    done = done + 1
                else
                    Automaton.say(("could not put %s (Rank %d) on your action bars"):format(name, new.rank))
                    break
                end
            end
            if done > 0 then
                Automaton.say(("%s: Rank %d now in place of Rank %d (%d button%s)"):format(name, new.rank, from, done,
                    done == 1 and "" or "s"))
            end
        end
    end
    if again then later(Ranks.RETRY) end
end

-- A spell was learned (LEARNED_SPELL_IN_SKILL_LINE / LEARNED_SPELL_IN_TAB).
function Ranks.learned(spellID)
    if type(spellID) ~= "number" or not Automaton.db().ranks then return end
    queue[spellID] = queue[spellID] or 0
    later(Ranks.SETTLE)
end

-- The spellbook changed (SPELLS_CHANGED): what was learned is known now.
function Ranks.spellsChanged()
    process()
end

-- Combat ended (PLAYER_REGEN_ENABLED): what waited for it.
function Ranks.combatEnded()
    if waiting then process() end
end
