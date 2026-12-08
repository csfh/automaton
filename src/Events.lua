-- Events: listens to the game and calls the other files.
--
-- At a mailbox: the mail run (Mail.lua) from the opening to the closing.
-- At a quest giver: the quests and the chat option of the gossip and quest windows (Quests.lua).
-- In the bags: a container is opened when the bags settle (Containers.lua), never while a window would take it.
-- At a loot window: everything is looted at once (Loot.lua).
-- At a vendor: the junk is sold and everything repaired (Merchant.lua).
-- At a trainer: a new rank of a spell goes on the action bars in place of the old one (Ranks.lua).
-- Every call is guarded: a failure in one chore prints one line and leaves the others alone.

local _, Automaton = ...

local frame = CreateFrame("Frame")
Automaton.frame = frame

local function guarded(what, func, ...)
    local ok, err = pcall(func, ...)
    if not ok then print("|cff55ff55Automaton|r " .. what .. " failed: " .. tostring(err)) end
    return ok
end

local handlers = {}

function handlers.ADDON_LOADED(name)
    if name ~= "Automaton" then return end
    frame:UnregisterEvent("ADDON_LOADED")
    Automaton.db()
    Automaton.registerSettings() -- (Settings.lua)
end

function handlers.PLAYER_LOGIN()
    guarded("loot", Automaton.Loot.sync)
    guarded("containers", Automaton.Containers.login)
end

function handlers.PLAYER_REGEN_ENABLED()
    guarded("loot", Automaton.Loot.combatEnded)
    guarded("ranks", Automaton.Ranks.combatEnded)
end

-- A spell learned: a new rank on the action bars (Ranks.lua). (LEARNED_SPELL_IN_TAB: the name on older clients.)
function handlers.LEARNED_SPELL_IN_SKILL_LINE(spellID) guarded("ranks", Automaton.Ranks.learned, spellID) end
function handlers.LEARNED_SPELL_IN_TAB(spellID) guarded("ranks", Automaton.Ranks.learned, spellID) end
function handlers.SPELLS_CHANGED() guarded("ranks", Automaton.Ranks.spellsChanged) end

function handlers.MERCHANT_SHOW() guarded("vendor", Automaton.Merchant.show) end
function handlers.MERCHANT_CLOSED() guarded("vendor", Automaton.Merchant.closed) end
function handlers.PLAYER_MONEY() guarded("vendor", Automaton.Merchant.money) end

function handlers.BAG_UPDATE_DELAYED() guarded("containers", Automaton.Containers.bagsChanged) end

-- (a loot window waits for the player: no container is opened until it closes)
function handlers.LOOT_READY(autoloot) guarded("loot", Automaton.Loot.ready, autoloot) end
function handlers.LOOT_SLOT_CLEARED() guarded("loot", Automaton.Loot.slotCleared) end
function handlers.LOOT_OPENED() guarded("containers", Automaton.Containers.lootOpened) end
function handlers.LOOT_CLOSED()
    guarded("loot", Automaton.Loot.closed)
    guarded("containers", Automaton.Containers.lootClosed)
end

function handlers.MAIL_SHOW() guarded("mail", Automaton.Mail.start) end
function handlers.MAIL_INBOX_UPDATE() if Automaton.Mail.running() then guarded("mail", Automaton.Mail.update) end end
function handlers.MAIL_FAILED(itemID) if Automaton.Mail.running() then guarded("mail", Automaton.Mail.failed, itemID) end end
function handlers.UI_ERROR_MESSAGE(_, message)
    if Automaton.Mail.running() then guarded("mail", Automaton.Mail.uiError, message) end
end
function handlers.MAIL_CLOSED() guarded("mail", Automaton.Mail.stop) end

function handlers.GOSSIP_SHOW() guarded("quests", Automaton.Quests.gossip) end
function handlers.QUEST_GREETING() guarded("quests", Automaton.Quests.greeting) end
function handlers.QUEST_DETAIL() guarded("quests", Automaton.Quests.detail) end
function handlers.QUEST_ACCEPTED(...) guarded("quests", Automaton.Quests.accepted, ...) end
function handlers.QUEST_PROGRESS() guarded("quests", Automaton.Quests.progress) end
function handlers.QUEST_COMPLETE() guarded("quests", Automaton.Quests.complete) end

-- The windows in which "use this item" would do something else with it (Containers.WINDOW_EVENTS: a vendor, the
-- mailbox, a bank, a trade, an auction house): Containers hears of each first, then the chore of that window, if any.
for event in pairs(Automaton.Containers.WINDOW_EVENTS) do
    local chore = handlers[event]
    handlers[event] = function(...)
        Automaton.Containers.windowEvent(event, ...)
        if chore then chore(...) end
    end
end

-- (an event this client lacks must not stop the others from being listened to)
for event in pairs(handlers) do pcall(frame.RegisterEvent, frame, event) end
frame:SetScript("OnEvent", function(_, event, ...) guarded(event, handlers[event], ...) end)
