-- Containers: opens the containers in the bags (satchels, bags of loot, clams), so they do not have to be right-clicked.
--
-- One container per pass. A pass runs when the bags settle (BAG_UPDATE_DELAYED, see Events.lua), when a loot window
-- closes, and once after login; the open changes the bags, and that runs the next pass.
-- The game's "use this item" does whatever the open window asks of it: at a vendor it sells the item, at a mailbox it
-- attaches it, at a bank it moves it, in a trade it trades it, at an auction house it lists it. So nothing is opened
-- while one of those windows is open (by the game's open and close events, and by the frames, which also covers a
-- /reload with one open), nor in combat, while casting, while a spell waits for its target, while a loot
-- window waits for the player, with an item on the cursor, dead, or with no free bag slot (the loot would have nowhere
-- to go, and the loot window would stay). Only the bags (never the bank's), only items the
-- game says hold loot, and never a box whose tooltip says it is locked (a rogue's lockbox: a key or Pick Lock is the
-- player's own business).
-- A container that does not open is tried again after TRY_WINDOW seconds, and left alone for the session after GIVE_UP
-- tries that changed nothing.
--
-- Pure decisions (Containers.shouldOpen, busy, pick, settle, saysLocked) are separate from the game calls, so the tests
-- can run them alone. Every game call goes through Automaton, and one this client lacks does nothing.

local _, Automaton = ...
local Containers = {}
Automaton.Containers = Containers

Containers.TRY_WINDOW = 5   -- seconds before the same container may be opened again (one that does not open must not loop)
Containers.GIVE_UP = 3      -- tries that changed nothing before a container is left alone for the session
Containers.AFTER_LOOT = 1   -- seconds after a loot window closes before the next pass (the bags show what the loot did)

-- The windows in which "use this item" does something else with it, by their frame's name.
Containers.WINDOWS = {
    "MerchantFrame", "MailFrame", "BankFrame", "GuildBankFrame", "TradeFrame", "AuctionFrame", "AuctionHouseFrame",
}

-- The same windows by the game's events as they open (true) and close (false): the game sends these even when a bag or
-- bank addon has hidden Blizzard's own frame. Events.lua listens to each and hands it to Containers.windowEvent.
Containers.WINDOW_EVENTS = {
    MERCHANT_SHOW = { "vendor", true }, MERCHANT_CLOSED = { "vendor", false },
    MAIL_SHOW = { "mailbox", true }, MAIL_CLOSED = { "mailbox", false },
    BANKFRAME_OPENED = { "bank", true }, BANKFRAME_CLOSED = { "bank", false },
    GUILDBANKFRAME_OPENED = { "guild bank", true }, GUILDBANKFRAME_CLOSED = { "guild bank", false },
    TRADE_SHOW = { "trade", true }, TRADE_CLOSED = { "trade", false },
    AUCTION_HOUSE_SHOW = { "auction house", true }, AUCTION_HOUSE_CLOSED = { "auction house", false },
    -- (the same, by the kind of window, the event's first argument: a merchant, a banker, a trade partner and so on)
    PLAYER_INTERACTION_MANAGER_FRAME_SHOW = { "interaction", true, byKind = true },
    PLAYER_INTERACTION_MANAGER_FRAME_HIDE = { "interaction", false, byKind = true },
}

--------------------------------------------------------------------------------
-- Pure decisions
--------------------------------------------------------------------------------

-- Is this bag slot a container to open? `info` is the game's container item info (nil for an empty slot), `state` the
-- session's: { gaveUp = { [itemID] = true }, locked = { [itemID] = true } }. A locked item (being moved, traded or
-- already being opened) is left, and so is one whose id is not known.
function Containers.shouldOpen(info, state)
    if type(info) ~= "table" then return false end
    if not info.hasLoot or info.isLocked or info.itemID == nil then return false end
    if state.gaveUp[info.itemID] or state.locked[info.itemID] then return false end
    return true
end

-- Why nothing may be opened now, or nil. `s` is what the game shows: { window = the name of an open window that would
-- take the item, mail = Automaton's own run, combat, casting, targeting = a spell waits for its target, looting
-- = a loot window is open, cursor = an item is on the cursor, dead, full = no free bag slot }.
function Containers.busy(s)
    if s.window then return s.window end
    if s.mail then return "collecting mail" end
    if s.combat then return "combat" end
    if s.casting then return "casting" end
    if s.targeting then return "targeting" end
    if s.looting then return "looting" end
    if s.cursor then return "cursor" end
    if s.dead then return "dead" end
    if s.full then return "bags full" end
    return nil
end

-- The first of `entries` (the order they come in) that was not tried in the last TRY_WINDOW seconds. `tried` maps an
-- entry's key (bag:slot:itemID) to the time it was tried; the caller records the one it acts on.
function Containers.pick(entries, tried, now)
    return Automaton.pick(entries, tried, now, Containers.TRY_WINDOW)
end

-- What became of the last try (`state.pending` = { key, itemID, count, at }), now that its slot holds `info`:
-- "wait" while the item is still locked (being opened, for up to TRY_WINDOW seconds), "opened" if the slot is empty or
-- holds less or something else, "failed" if it holds the same as before. GIVE_UP failed tries in a row and the item is
-- left alone for the session. `state` = { pending, fails = { [itemID] = n }, gaveUp, tried }.
function Containers.settle(state, info, now)
    local p = state.pending
    if not p then return nil end
    local same = type(info) == "table" and info.itemID == p.itemID and (tonumber(info.stackCount) or 1) >= p.count
    if same and info.isLocked and now - p.at < Containers.TRY_WINDOW then return "wait" end
    state.pending = nil
    if same then
        local n = (state.fails[p.itemID] or 0) + 1
        state.fails[p.itemID] = n
        if n >= Containers.GIVE_UP then state.gaveUp[p.itemID] = true end
        return "failed"
    end
    state.fails[p.itemID] = nil
    state.tried[p.key] = nil -- (the next of a stack in the same slot need not wait)
    return "opened"
end

-- Does a tooltip (its lines' text, in order) say the item is locked? Only a whole line counts: "Locked" in an item's
-- name, or "Requires Lockpicking", does not. `words` are the game's own strings for it.
function Containers.saysLocked(lines, words)
    for _, line in ipairs(lines) do
        for _, word in ipairs(words) do
            if line == word then return true end
        end
    end
    return false
end

--------------------------------------------------------------------------------
-- The game
--------------------------------------------------------------------------------

local session = { gaveUp = {}, locked = {}, fails = {}, tried = {}, pending = nil }
local ready, bagsSeen, looting = false, false, false
local open = {} -- [name] = true while the game says that window is open (a bag or bank addon may hide Blizzard's frame)

-- Is a window of that name open? A frame that cannot answer counts as open.
local function shown(name)
    local frame = _G[name]
    if type(frame) ~= "table" or type(frame.IsShown) ~= "function" then return false end
    local ok, answer = pcall(frame.IsShown, frame)
    return not ok or (answer and true or false)
end

-- Short-circuiting busy check so combat, open windows, or a mail run exit before scanning bag free slots or unit state.
local function isBusy()
    if next(open) then return true end
    if Automaton.Mail.running() then return true end
    if Automaton.call("InCombatLockdown") then return true end
    if looting then return true end
    for _, name in ipairs(Containers.WINDOWS) do
        if shown(name) then return true end
    end
    if Automaton.call("UnitCastingInfo", "player") or Automaton.call("UnitChannelInfo", "player") then return true end
    if Automaton.call("SpellIsTargeting") then return true end
    if Automaton.call("CursorHasItem") then return true end
    if Automaton.call("UnitIsDeadOrGhost", "player") then return true end
    if Automaton.freeSlots() == 0 then return true end
    return false
end

-- The game's words for a locked box, in the player's language.
local function lockedWords()
    local words = {}
    for _, name in ipairs({ "LOCKED", "ITEM_LOCKED" }) do
        if type(_G[name]) == "string" then words[#words + 1] = _G[name] end
    end
    if #words == 0 then words[1] = "Locked" end
    return words
end

-- A tooltip line's text: the field itself, or (an early form of the same data) one of its args.
local function lineText(line)
    if type(line) ~= "table" then return nil end
    if line.leftText then return line.leftText end
    for _, arg in ipairs(type(line.args) == "table" and line.args or {}) do
        if arg.field == "leftText" then return arg.stringVal end
    end
    return nil
end

local scanner -- a hidden tooltip, made the first time C_TooltipInfo cannot answer

local function scan(bag, slot)
    if not scanner then
        if type(_G.CreateFrame) ~= "function" then return nil end
        local ok, frame = pcall(_G.CreateFrame, "GameTooltip", "AutomatonScanTooltip", nil, "GameTooltipTemplate")
        if not (ok and frame) then return nil end
        scanner = frame
    end
    local ok, lines = pcall(function()
        scanner:SetOwner(_G.WorldFrame or _G.UIParent, "ANCHOR_NONE")
        scanner:ClearLines()
        scanner:SetBagItem(bag, slot)
        local found = {}
        for i = 1, tonumber(scanner:NumLines()) or 0 do
            local text = _G["AutomatonScanTooltipTextLeft" .. i]
            found[#found + 1] = text and text:GetText() or ""
        end
        scanner:Hide()
        return found
    end)
    if ok and #lines > 0 then return lines end
    return nil
end

-- The text of the tooltip of the item in a bag slot, line by line, or nil when the game cannot say (yet).
local function tooltip(bag, slot)
    local data = Automaton.call("C_TooltipInfo.GetBagItem", bag, slot)
    if type(data) == "table" and type(data.lines) == "table" and #data.lines > 0 then
        local lines = {}
        for i, line in ipairs(data.lines) do lines[i] = lineText(line) or "" end
        return lines
    end
    return scan(bag, slot)
end

-- Is the container in this slot free to open: true, false if it is locked, nil if the tooltip cannot be read (it is
-- left then: a locked box must not be tried). "Locked" is kept for the session by item id; the answer "not locked" is
-- not: one box can be picked while another of the same kind is not.
local function unlocked(entry)
    local lines = tooltip(entry.bag, entry.slot)
    if not lines then return nil end
    if Containers.saysLocked(lines, lockedWords()) then
        session.locked[entry.itemID] = true
        return false
    end
    return true
end

-- The first eligible, untried, unlocked container in bag order (stops before scanning or tooltip-checking later bags).
local function nextCandidate(now)
    for _, bag in ipairs(Automaton.bags()) do
        for slot = 1, Automaton.numSlots(bag) do
            local info = Automaton.itemInfo(bag, slot)
            if Containers.shouldOpen(info, session) then
                local key = bag .. ":" .. slot .. ":" .. info.itemID
                local at = session.tried[key]
                if not (at and now - at < Containers.TRY_WINDOW) then
                    local entry = { bag = bag, slot = slot, itemID = info.itemID, count = tonumber(info.stackCount) or 1,
                        key = key }
                    if unlocked(entry) then return entry end
                end
            end
        end
    end
    return nil
end

-- One pass: settle the last try, then open the next container, if any. True if one was opened.
function Containers.pass()
    if not ready or not Automaton.db().containers then return false end
    if isBusy() then return false end
    local now = Automaton.now()
    local p = session.pending
    if p and Containers.settle(session, Automaton.itemInfo(p.bag, p.slot), now) == "wait" then return false end
    local entry = nextCandidate(now)
    if not entry then return false end
    session.tried[entry.key] = now
    local mine = { bag = entry.bag, slot = entry.slot, key = entry.key, itemID = entry.itemID, count = entry.count, at = now }
    session.pending = mine
    Automaton.useItem(entry.bag, entry.slot)
    -- a container that does not open may change nothing in the bags: no bag event then, so look again after a while
    Automaton.after(Containers.TRY_WINDOW, function()
        if session.pending == mine then Containers.pass() end
    end)
    return true
end

-- One of Containers.WINDOW_EVENTS, with the event's arguments: a window the game opened or closed. Beside the frames'
-- own IsShown, which still covers a window left open across a /reload.
function Containers.windowEvent(event, kind)
    local window = Containers.WINDOW_EVENTS[event]
    if not window then return end
    local name = window.byKind and window[1] .. " " .. tostring(kind) or window[1]
    open[name] = window[2] and true or nil
end

-- BAG_UPDATE_DELAYED.
function Containers.bagsChanged()
    bagsSeen = true
    Containers.pass()
end

-- PLAYER_LOGIN: from now on. The first pass needs the bags: at once if they were seen already, otherwise with the first
-- bag update.
function Containers.login()
    ready = true
    if bagsSeen then Containers.pass() end
end

-- LOOT_OPENED: the loot window waits for the player (without autoloot), so nothing more is opened until it closes.
function Containers.lootOpened() looting = true end

-- LOOT_CLOSED: look again once the bags show what the loot did (unless a pass came first).
function Containers.lootClosed()
    looting = false
    local mine = session.pending
    Automaton.after(Containers.AFTER_LOOT, function()
        if session.pending == mine then Containers.pass() end
    end)
end
