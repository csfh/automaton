-- Mail: takes the money and the attachments of every mail when a mailbox opens, as fast as the server takes them.
-- Holding Shift as the mailbox opens pauses it for that visit.
--
-- The pace is the game's own Open All Mail button's (Blizzard_MailFrame/MailFrame.lua, OpenAllMailMixin): one command
-- at a time, at least GAP seconds apart, and never while the client still has one on its way
-- (C_Mail.IsCommandPending). On top of that a command waits until the mail it was sent to visibly changed (its money
-- or items went down, or it is gone): the flag can clear before the inbox shows the result, and a command sent then is
-- the one the server refuses ("mail could not be ..."). If the mail does not change within TIMEOUT, the inbox is read
-- again anyway, and a mail that does not change for ATTEMPTS commands in a row is left.
--
-- As the game's button does: a mail's money first (TakeInboxMoney), then one attachment at a time, from the last slot
-- (TakeInboxItem). Never the whole mail in one command (AutoLootMailItem): the game's button does not use it, and this
-- server answers it with "Internal mail database error" and MAIL_FAILED. An item the server refuses (MAIL_FAILED: a
-- unique item you have, say) is left in its mail, and the rest is taken around it, as the game's button does.
--
-- Nothing is deleted: the server removes a system mail (auction house and the like) by itself once it is emptied, and
-- a mail with a letter in it is yours to keep. Never touched: a mail with cash on delivery (never paid for you) and a
-- mail from a GM (the game wants those opened by hand).
--
-- Mails are looked at from the last to the first, so what is taken from one never moves the ones still to be looked
-- at. The run lasts from MAIL_SHOW to MAIL_CLOSED: the inbox arrives from the server after the mailbox opens, and more
-- can arrive while it is open (the game's mail frame fetches the mails past the first 50 by itself), so an empty inbox
-- is something to wait on, not the end.

local _, Automaton = ...
local Mail = {}
Automaton.Mail = Mail

Mail.GAP = 0.15     -- seconds between commands at the least (the game's OPEN_ALL_MAIL_MIN_DELAY)
Mail.TIMEOUT = 1.5  -- seconds to wait for a mail to change after a command before reading the inbox again anyway
Mail.ATTEMPTS = 3   -- the same command to an unchanged mail this many times in a row: it is left
local SLOTS = 16    -- the most attachments a mail holds

--------------------------------------------------------------------------------
-- Pure
--------------------------------------------------------------------------------

-- The next thing to do, or nil if nothing is left.
--   headers  { { money, cod, items, isGM, slots = { [n] = itemID } }, ... } in inbox order
--   state    { freeSlots = n, failed = { [itemID] = true }, skip = { [index] = true } (left) }
-- Returns { kind = "money", index } | { kind = "item", index, slot } | { kind = "stop", reason }.
-- Money is taken from every mail even when the bags are full; only then does a mail with items stop the run.
function Mail.nextAction(headers, state)
    local failed, skip = state.failed or {}, state.skip or {}
    local free = state.freeSlots or 0
    local blocked = false
    for i = #headers, 1, -1 do
        local h = headers[i]
        if (h.cod or 0) <= 0 and not h.isGM and not skip[i] then
            -- the slots still holding an item the server has not refused, the last first
            local takeable = {}
            for n = SLOTS, 1, -1 do
                local id = h.slots and h.slots[n]
                if id and not failed[id] then takeable[#takeable + 1] = n end
            end
            if (h.money or 0) > 0 then
                return { kind = "money", index = i }
            end
            if #takeable > 0 then
                if free > 0 then return { kind = "item", index = i, slot = takeable[1] } end
                blocked = true
            end
        end
    end
    if blocked then return { kind = "stop", reason = "bags full" } end
    return nil
end

--------------------------------------------------------------------------------
-- The run
--------------------------------------------------------------------------------

local run -- see Mail.start
local driver = CreateFrame("Frame")

local function readHeaders()
    local headers = {}
    local count = Automaton.call("GetInboxNumItems") or 0
    for i = 1, count do
        local _, _, sender, subject, money, cod, _, items, _, _, _, _, isGM = Automaton.call("GetInboxHeaderInfo", i)
        local h = {
            sender = sender, subject = subject, money = money or 0, cod = cod or 0, items = items or 0,
            isGM = isGM and true or false, slots = {},
        }
        if h.items > 0 then
            if type(Automaton.api("GetInboxItem")) == "function" then
                for n = 1, SLOTS do
                    local name, itemID = Automaton.call("GetInboxItem", i, n)
                    if name or itemID then h.slots[n] = itemID or 0 end
                end
            else
                for n = 1, h.items do h.slots[n] = 0 end -- (no word on which: the count's worth, from the first)
            end
        end
        headers[i] = h
    end
    return headers
end

-- Say what was taken since the last time, and start counting again. The run goes on.
local function flush()
    local r = run
    local gold = (Automaton.call("GetMoney") or 0) - r.moneyAt
    local parts = {}
    if gold > 0 then parts[#parts + 1] = Automaton.money(gold) end
    if r.items > 0 then parts[#parts + 1] = ("%d item%s"):format(r.items, r.items == 1 and "" or "s") end
    if #parts > 0 then Automaton.say("mail: collected " .. table.concat(parts, " and ")) end
    r.moneyAt, r.items = Automaton.call("GetMoney") or 0, 0
end

local function idle()
    driver:SetScript("OnUpdate", nil)
end

-- The run cannot go on (bags full): say so, once, and do nothing more until the mailbox closes.
local function halt(reason)
    idle()
    run.sent = nil
    flush()
    Automaton.say("mail: stopped, " .. reason)
    run.halted = true
end

-- Is the client free for a command? Not within GAP of the last, and not while it has one on its way. (Asked before
-- the inbox is read, so the waiting between commands costs nothing.)
local function free(now)
    local sent = run.sent
    if not sent then return true end
    if now - sent.t < Mail.GAP then return false end
    return not Automaton.call("C_Mail.IsCommandPending")
end

-- Has the last command shown? The mail it went to changed (or TIMEOUT passed, or the server refused it).
local function shown(headers, now)
    local sent = run.sent
    if not sent then return true end
    if sent.answered or #headers ~= sent.count then return true end
    local h = headers[sent.index]
    if not h or h.money < sent.money or h.items < sent.items then return true end
    return now - sent.t >= Mail.TIMEOUT
end

local LOOK = 0.05 -- seconds between reads of the inbox at the most
local sinceLook = LOOK

local function tick(_, elapsed)
    if not run or run.halted then return idle() end
    sinceLook = sinceLook + (elapsed or LOOK)
    if sinceLook < LOOK then return end
    sinceLook = 0
    local now = Automaton.now()
    if not free(now) then return end
    local headers = readHeaders()

    -- items taken: every drop in the inbox's attachments (new mail only ever raises it)
    local total = 0
    for _, h in ipairs(headers) do total = total + h.items end
    if run.total and total < run.total then run.items = run.items + (run.total - total) end
    run.total = total

    if not shown(headers, now) then return end
    run.sent = nil

    local action = Mail.nextAction(headers, {
        freeSlots = Automaton.freeSlots(),
        failed = run.failed,
        skip = run.skip,
    })
    if not action then
        idle()
        return flush() -- nothing to do now: an inbox update starts it again
    end
    if action.kind == "stop" then return halt(action.reason) end

    -- the same command to a mail that did not change, again and again: it is not working
    local h = headers[action.index]
    local key = table.concat({ action.kind, action.index, action.slot or 0, h.money, h.items, #headers }, ":")
    run.same = (run.last == key) and run.same + 1 or 1
    run.last = key
    if run.same > Mail.ATTEMPTS then
        run.skip[action.index] = true
        run.same, run.last = 0, nil
        Automaton.say(("mail: could not take from \"%s\", left it"):format(tostring(h.subject or h.sender or "?")))
        return
    end

    if action.kind == "money" then
        Automaton.call("TakeInboxMoney", action.index)
    else
        Automaton.call("TakeInboxItem", action.index, action.slot)
    end
    run.sent = {
        kind = action.kind, index = action.index, item = action.slot and h.slots[action.slot],
        money = h.money, items = h.items, count = #headers, t = now,
    }
end

local function wake()
    if run and not run.halted then driver:SetScript("OnUpdate", tick) end
end

-- MAIL_SHOW. Holding Shift as the mailbox opens leaves that visit to the player.
function Mail.start()
    run = nil
    idle()
    if not Automaton.db().mail then return end
    if Automaton.call("IsShiftKeyDown") then return end
    run = {
        failed = {}, skip = {},                -- see Mail.nextAction
        sent = nil,                            -- the last command: { kind, index, item, money, items, count, t, answered }
        same = 0, last = nil,                  -- the same command to an unchanged mail, how many times in a row
        moneyAt = Automaton.call("GetMoney") or 0, items = 0, total = nil, -- for "collected ..."
    }
    wake()
end

-- MAIL_INBOX_UPDATE: mail arrived or changed; look again.
function Mail.update() wake() end

-- MAIL_FAILED: the server refused the last command. With an item: that item is left wherever it is (without one, the
-- attempts guard leaves a mail that keeps failing).
function Mail.failed(itemID)
    if not (run and run.sent) then return end
    if itemID then run.failed[itemID] = true end
    run.sent.answered = true
    wake()
end

-- UI_ERROR_MESSAGE's message, while a command is on its way.
function Mail.uiError(message)
    if not (run and run.sent) or run.halted or message == nil then return end
    if message == ERR_INV_FULL then
        halt("bags full")
    elseif message == ERR_ITEM_MAX_COUNT then -- a unique item you have already
        if run.sent.kind == "item" and run.sent.item and run.sent.item ~= 0 then run.failed[run.sent.item] = true end
        run.sent.answered = true
    elseif message == ERR_MAIL_DATABASE_ERROR then -- the server's own failure: no need to wait out the timeout
        run.sent.answered = true
    end
end

-- MAIL_CLOSED: the run ends where it is (what it did is said; nothing is left to say twice).
function Mail.stop()
    if run then flush() end
    run = nil
    idle()
end

function Mail.running() return run ~= nil end
