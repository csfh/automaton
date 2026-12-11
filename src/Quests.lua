-- Quests: picks up and hands in quests at an NPC, and picks its only chat option, so the dialogs do not have to be
-- clicked through.
--
--   Gossip and greeting windows: the quests in them are opened, finished ones first (to hand in), then the ones on offer.
--   Quest windows: an offered quest is accepted; one that can be handed in is completed and its reward taken.
--   Gossip: when the NPC has no quests to accept or hand in and exactly one chat option the game can take, it is picked
--   (Quests.gossipOption). The game itself already goes straight to a lone vendor, trainer or flight master option (the
--   option's selectOptionWhenOnlyOption, GossipFrameShared.lua): those are left to it. A confirmation the option asks
--   for (GOSSIP_CONFIRM, a cost) is never answered.
--
-- A hand-in is left to the player when it would cost something they did not agree to:
--   more than one reward to choose from (never picked for them), gold to pay, or a repeatable quest (daily, weekly,
--   or any that takes items again and again).
-- Holding Shift when an NPC's window opens pauses all of this for that visit.
--
-- Pure decisions (Quests.mayTurnIn, rewardChoice, pick, pause, gossipOption) are separate from the game calls, so the tests can
-- run them alone. Every game call goes through Automaton, and one this client lacks does nothing.

local _, Automaton = ...
local Quests = {}
Automaton.Quests = Quests

Quests.TRY_WINDOW = 5   -- seconds before the same quest may be opened again (a quest that cannot be taken must not loop)
Quests.PAUSE_IDLE = 30  -- seconds without a quest or gossip window after which a pause (Shift) is over

--------------------------------------------------------------------------------
-- Pure decisions
--------------------------------------------------------------------------------

-- The reward to take for a quest with `count` rewards to choose from: 0 for none, 1 for the only one, nil for "the
-- player chooses" (more than one, or not known).
function Quests.rewardChoice(count)
    if type(count) ~= "number" then return nil end
    if count > 1 then return nil end
    return count == 1 and 1 or 0
end

-- May this quest be handed in without asking? q = { choices = number of rewards to choose from, money = gold the
-- hand-in costs (copper), repeatable = boolean }. Anything not known is a no. Returns true, or false and the reason.
function Quests.mayTurnIn(q, repeatableOk)
    if type(q.money) ~= "number" then return false, "cost unknown" end
    if q.money > 0 then return false, "costs gold" end
    if Quests.rewardChoice(q.choices) == nil then return false, "a reward to choose" end
    if q.repeatable and not repeatableOk then return false, "repeatable" end
    return true
end

-- The NPC's chat option to pick, or nil. `options` are the game's (C_GossipInfo.GetOptions), `quests` = whether the
-- NPC lists a quest to accept or a finished one to hand in. Only a lone option, one the game can take now (status
-- Available, 0, or not given), and not one the game picks itself (selectOptionWhenOnlyOption).
function Quests.gossipOption(options, quests)
    if quests or type(options) ~= "table" or #options ~= 1 then return nil end
    local option = options[1]
    if type(option) ~= "table" or option.selectOptionWhenOnlyOption then return nil end
    if option.status ~= nil and option.status ~= 0 then return nil end
    if type(option.orderIndex) ~= "number" then return nil end
    return option
end

-- The first of `entries` (the order they come in) that was not tried in the last TRY_WINDOW seconds. `tried` maps an
-- entry's key to the time it was tried; the caller records the one it acts on.
function Quests.pick(entries, tried, now)
    return Automaton.pick(entries, tried, now, Quests.TRY_WINDOW)
end

-- Is the player's pause (Shift held when the window opened) in force? `state` is the caller's, kept between calls.
-- The pause lasts for the whole visit, whatever the key does after: until another NPC is talked to, or nothing has
-- opened for PAUSE_IDLE seconds. Holding Shift at any window starts it.
function Quests.pause(state, now, npc, shiftDown)
    npc = Automaton.readable(npc)
    local previous = Automaton.readable(state.npc)
    if previous ~= npc or (state.seen and now - state.seen > Quests.PAUSE_IDLE) then state.paused = false end
    state.npc, state.seen = npc, now
    if shiftDown then state.paused = true end
    return state.paused == true
end

--------------------------------------------------------------------------------
-- The game
--------------------------------------------------------------------------------

local tried = {}       -- entry key -> time it was opened
local pauseState = {}
local accepting        -- the quest detail being accepted: { id, title }, said once the game confirms it

local function positive(id)
    if type(id) == "number" and id > 0 then return id end
    return nil
end

local function creatureIdOf(guid)
    if guid == nil then return nil end
    return positive(Automaton.readable(Automaton.call("C_CreatureInfo.GetCreatureID", guid)))
end

-- An identifier for the NPC being talked to that can be compared and kept across windows, or nil when none is readable.
-- UnitGUID can return a secret string inside instances or under combat restrictions; a readable creature ID stands in
-- when available so Shift-pause still separates visits to different NPCs.
local function npcKey()
    local guid = Automaton.call("UnitGUID", "npc")
    local key = Automaton.readable(guid)
    if key ~= nil then return key end
    local questGuid = Automaton.call("UnitGUID", "questnpc")
    key = Automaton.readable(questGuid)
    if key ~= nil then return key end
    return positive(Automaton.readable(Automaton.call("UnitCreatureID", "npc")))
        or positive(Automaton.readable(Automaton.call("UnitCreatureID", "questnpc")))
        or creatureIdOf(guid)
        or creatureIdOf(questGuid)
end

local function paused()
    return Quests.pause(pauseState, Automaton.now(), npcKey(), Automaton.call("IsShiftKeyDown")) -- (1 or nil on an older client, true or false on a newer)
end

local REPEATABLE_OK = false -- repeatable quests (daily, weekly) are left to the player

local function settings()
    local db = Automaton.db()
    return db.accept, db.turnIn, REPEATABLE_OK, db.gossip
end

local function repeatable()
    local id = Automaton.call("GetQuestID")
    if id and Automaton.call("C_QuestLog.IsRepeatableQuest", id) then return true end
    return Automaton.call("QuestIsDaily") and true or Automaton.call("QuestIsWeekly") and true or false
end

-- Open the first quest of the window that is due, if any.
local function open(entries)
    local entry = Automaton.pick(entries, tried, Automaton.now(), Quests.TRY_WINDOW)
    if not entry then return false end
    tried[entry.key] = Automaton.now()
    return Automaton.act(entry.select, entry.id)
end

-- Is a quest of the gossip window finished? The window's own answer can be missing (the game's gossip frame asks the quest
-- log then), and the log is asked for a "no" as well: a finished quest left unopened is the worse mistake, and a hand-in
-- is only made when the quest window says it can be completed.
local function complete(quest)
    if quest.isComplete then return true end
    return quest.questID ~= nil and Automaton.call("C_QuestLog.IsComplete", quest.questID) and true or false
end

-- GOSSIP_SHOW: the quests an NPC lists in the gossip window, then (with none to take or hand in) its only chat option.
function Quests.gossip()
    local accept, turnIn, _, gossip = settings()
    if not (accept or turnIn or gossip) or paused() then return end
    local active, available = {}, {}
    for _, quest in ipairs(Automaton.call("C_GossipInfo.GetActiveQuests") or {}) do
        if quest.questID and not quest.isIgnored and complete(quest) then
            active[#active + 1] = { key = "g" .. quest.questID, id = quest.questID, select = "C_GossipInfo.SelectActiveQuest" }
        end
    end
    for _, quest in ipairs(Automaton.call("C_GossipInfo.GetAvailableQuests") or {}) do
        if quest.questID and not quest.isIgnored then
            available[#available + 1] = { key = "g" .. quest.questID, id = quest.questID,
                select = "C_GossipInfo.SelectAvailableQuest" }
        end
    end
    local entries = {}
    if turnIn then for _, entry in ipairs(active) do entries[#entries + 1] = entry end end
    if accept then for _, entry in ipairs(available) do entries[#entries + 1] = entry end end
    if open(entries) then return end
    if not gossip then return end
    local option = Quests.gossipOption(Automaton.call("C_GossipInfo.GetOptions"), #active > 0 or #available > 0)
    if option then
        open({ { key = "o" .. tostring(option.gossipOptionID or option.name), id = option.orderIndex,
            select = "C_GossipInfo.SelectOptionByIndex" } })
    end
end

-- QUEST_GREETING: the same in the older window, where quests are listed by position. A quest being active is not
-- enough to open it: only one the game says is complete.
function Quests.greeting()
    local accept, turnIn = settings()
    if not (accept or turnIn) or paused() then return end
    local entries = {}
    if turnIn then
        for i = 1, tonumber(Automaton.call("GetNumActiveQuests")) or 0 do
            local id = Automaton.call("GetActiveQuestID", i)
            local title = Automaton.call("GetActiveTitle", i)
            if id and title and Automaton.call("C_QuestLog.IsComplete", id) then
                entries[#entries + 1] = { key = "t" .. title, id = i, select = "SelectActiveQuest" }
            end
        end
    end
    if accept then
        for i = 1, tonumber(Automaton.call("GetNumAvailableQuests")) or 0 do
            local title = Automaton.call("GetAvailableTitle", i)
            if title then entries[#entries + 1] = { key = "t" .. title, id = i, select = "SelectAvailableQuest" } end
        end
    end
    open(entries)
end

-- QUEST_DETAIL: a quest on offer. One the game already accepted (auto-accept) needs nothing.
function Quests.detail()
    accepting = nil
    local accept = settings()
    if not accept or paused() then return end
    if Automaton.call("QuestGetAutoAccept") then return end
    local title = Automaton.call("GetTitleText")
    accepting = title and { id = Automaton.call("GetQuestID"), title = tostring(title) } or nil
    if not Automaton.act("AcceptQuest") then accepting = nil end
end

-- QUEST_ACCEPTED: the game has the quest, so it is said. A quest the game did not take is not. Some clients send the
-- quest's ID alone, others the log position first and the ID second: the quest is ours if either is its ID.
function Quests.accepted(...)
    local mine = accepting
    if not mine then return end
    local n = select("#", ...)
    if mine.id and n > 0 then
        local seen = false
        for i = 1, n do
            if select(i, ...) == mine.id then seen = true end
        end
        if not seen then return end
    end
    accepting = nil
    Automaton.say("accepted " .. mine.title)
end

-- QUEST_PROGRESS: a quest's "bring me this" window. Completed if everything is there and it asks for nothing else.
function Quests.progress()
    local _, turnIn, repeatableOk = settings()
    if not turnIn or paused() then return end
    if not Automaton.call("IsQuestCompletable") then return end
    local ok = Quests.mayTurnIn({ choices = 0, money = Automaton.call("GetQuestMoneyToGet"), repeatable = repeatable() }, repeatableOk)
    if ok then Automaton.act("CompleteQuest") end
end

-- QUEST_COMPLETE: the reward window. The reward is taken only when there is nothing to choose.
function Quests.complete()
    local _, turnIn, repeatableOk = settings()
    if not turnIn or paused() then return end
    local q = { choices = Automaton.call("GetNumQuestChoices"), money = Automaton.call("GetQuestMoneyToGet"), repeatable = repeatable() }
    if not Quests.mayTurnIn(q, repeatableOk) then return end
    local title = Automaton.call("GetTitleText")
    if Automaton.act("GetQuestReward", Quests.rewardChoice(q.choices)) and title then
        Automaton.say("handed in " .. tostring(title))
    end
end
