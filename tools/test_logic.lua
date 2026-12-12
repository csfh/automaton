-- Offline test for Automaton's decisions and flows: every file in Automaton.toc, loaded in its order against a fake
-- game that keeps each frame's events and delivers what it fires (game.fire) to every frame listening, with the
-- game's arguments. The flows are driven by the game's events, so Events.lua's routing is part of what is tested; the
-- pure decisions are called directly.
--   lua5.1 automaton/tools/test_logic.lua        (from anywhere)

local here = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "."
local src = here .. "/../src/"
local passed, failed = 0, 0

local function check(ok, what)
    if ok then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. what) end
end
local function is(got, want, what)
    check(got == want, ("%s: got %s, wanted %s"):format(what, tostring(got), tostring(want)))
end
-- A check of the fake game's own (every event fired): counted only when it fails, so the counts stay the tests'.
local function must(ok, what)
    if not ok then check(false, what) end
end

local files = {}
for line in io.lines(src .. "Automaton.toc") do
    if line:match("%.lua%s*$") then files[#files + 1] = line:match("^%s*(.-)%s*$") end
end

-- The game's Settings, as far as Automaton uses it: pages of proxy settings. A setting's SetValue calls the addon's
-- setter only when the value changes (Blizzard_Settings_Shared/Blizzard_Setting.lua, SettingMixin:ApplyValue).
-- game.settings[variable] is the setting, as the checkbox on the page holds it.
local function newSettings(game)
    local S = { VarType = { Boolean = "boolean" } }
    game.categories, game.settings = {}, {}
    function S.RegisterVerticalLayoutCategory(name)
        local category = { name = name, id = 100 + #game.categories }
        function category:GetID() return self.id end
        game.categories[#game.categories + 1] = category
        return category, {}
    end
    function S.RegisterAddOnCategory(category) category.added = true end
    function S.OpenToCategory(id) game.opened = id end
    function S.RegisterProxySetting(_, variable, varType, name, default, get, set)
        local setting = { variable = variable, varType = varType, name = name, default = default }
        function setting.GetValue() return get() end
        function setting.SetValue(_, value)
            assert(type(value) == varType, variable .. ": wrong type set")
            if get() ~= value then set(value) end
        end
        game.settings[variable] = setting
        return setting
    end
    function S.CreateCheckbox(_, setting, tooltip) setting.tooltip = tooltip end
    return S
end

-- A fresh fake game and the whole addon loaded into it, as the game does: the files in TOC order, ADDON_LOADED, then
-- (unless opts.login == false) PLAYER_LOGIN. `game` is what the tests set up and read back; opts.cvars, opts.saved and
-- opts.char are the game's settings, AutomatonDB and AutomatonCharDB from before (a /reload).
local function boot(opts)
    opts = opts or {}
    local game = {
        time = 100, money = 1000, printed = {}, timers = {},
        bags = { [0] = {} }, -- bag -> slot -> info
        spells = {}, actions = {},
        calls = {}, mails = {},
        frames = {}, cvars = opts.cvars,
    }
    local function log(...) game.calls[#game.calls + 1] = table.concat({ ... }, " ") end
    -- the mail server: carries out a command on mail i (taking needs a free bag slot; game.refuse[itemID] is refused
    -- with MAIL_FAILED), then removes a system mail (no letter, nothing to reply to) once it is empty, as the real one does
    game.queue, game.refused = {}, {}
    function game.serve(kind, i, n)
        local m = game.mails[i]
        if not m or game.deaf then return end
        local function take(slot)
            local id = m.slots and m.slots[slot]
            if not id then return end
            if game.refuse and game.refuse[id] then game.refused[#game.refused + 1] = id; return end
            for b = 1, (game.bags[0].n or #game.bags[0]) do
                if not game.bags[0][b] then
                    game.bags[0][b] = { itemID = id, quality = 1 }
                    m.slots[slot] = nil
                    return
                end
            end
        end
        if kind == "money" or kind == "all" then
            game.money = game.money + (m.money or 0)
            m.money = 0
        end
        if kind == "item" then take(n) end
        if kind == "all" then for slot = 16, 1, -1 do take(slot) end end
        if (m.money or 0) == 0 and next(m.slots or {}) == nil and not m.text and not m.canReply then
            table.remove(game.mails, i)
        end
        game.changed = true
    end
    function game.command(kind, i, n)
        log(kind, i, n)
        if game.pending then game.overlap = (game.overlap or 0) + 1 end
        if game.lastCommand and game.time - game.lastCommand < 0.15 - 1e-9 then game.tooSoon = (game.tooSoon or 0) + 1 end
        game.lastCommand = game.time
        if game.lag then
            game.pending = true
            game.queue[#game.queue + 1] = { kind, i, n, due = game.time + game.lag,
                clear = game.time + (game.pendingFor or game.lag) }
        else
            game.serve(kind, i, n)
        end
    end
    local env = setmetatable({
        print = function(text) game.printed[#game.printed + 1] = text end,
        -- a frame keeps the events it listens to and its scripts (game.fire delivers, the tests run OnUpdate)
        CreateFrame = function()
            local f = { scripts = {}, events = {} }
            function f:SetScript(name, fn) self.scripts[name] = fn end
            function f:GetScript(name) return self.scripts[name] end
            function f:RegisterEvent(event) self.events[event] = true end
            function f:UnregisterEvent(event) self.events[event] = nil end
            game.frames[#game.frames + 1] = f
            return f
        end,
        -- loot: game.loot is the window's slots { quality, locked, isCoin, takes = how many asks before it goes }
        GetNumLootItems = function() return #(game.loot or {}) end,
        GetLootSlotInfo = function(i)
            local s = game.loot[i]
            return "icon", "item", 1, nil, s.quality or 1, s.locked or false, false, nil, true, s.isCoin or false
        end,
        LootSlot = function(i)
            log("loot", i)
            local s = game.loot[i]
            if s and not s.locked and not s.stuck then
                s.takes = (s.takes or 1) - 1
                if s.takes <= 0 then table.remove(game.loot, i) end
            end
        end,
        CloseLoot = function() log("close") end,
        GetLootThreshold = function() return game.threshold end,
        IsModifiedClick = function() return game.lootKey or false end,
        C_PartyInfo = { GetLootMethod = function() return game.lootMethod or 0 end },
        C_CVar = {
            GetCVar = function(n) return (game.cvars or {})[n] end,
            SetCVar = function(n, v) game.cvars = game.cvars or {}; game.cvars[n] = tostring(v); log("cvar", n, tostring(v)) end,
        },
        NUM_BAG_SLOTS = 0,
        GetTime = function() return game.time end,
        GetMoney = function() return game.money end,
        C_Timer = { After = function(seconds, func) game.timers[#game.timers + 1] = { seconds, func } end },
        C_Container = {
            GetContainerNumSlots = function(bag) local b = game.bags[bag]; return b and (b.n or #b) or 0 end,
            GetContainerItemInfo = function(bag, slot) return game.bags[bag] and game.bags[bag][slot] end,
            UseContainerItem = function(bag, slot)
                game.uses = (game.uses or 0) + 1
                local info = game.bags[bag][slot]
                if info and info.hasLoot then -- a container: opened, one of its stack used up
                    log("open", bag, slot)
                    if not game.refuse then
                        info.stackCount = (info.stackCount or 1) - 1
                        if info.stackCount <= 0 then game.bags[bag][slot] = nil end
                    end
                    return
                end
                log("sell", bag, slot)
                game.sellLog = game.sellLog or {}
                if info and not game.refuse then
                    game.bags[bag][slot] = nil
                    game.money = game.money + (info.price or 0)
                end
            end,
            GetContainerNumFreeSlots = function(bag)
                local b, free = game.bags[bag], 0
                if not b then return 0 end
                for slot = 1, (b.n or #b) do if not b[slot] then free = free + 1 end end
                return free
            end,
        },
        -- mail: game.mails = { { sender, subject, money, cod, slots = { [n] = itemID }, text, canReply, isGM } };
        -- commands go to game.serve (at once, or after game.lag seconds with the pending flag up for game.pendingFor)
        GetInboxNumItems = function() return #game.mails end,
        GetInboxHeaderInfo = function(i)
            local m = game.mails[i]
            local items = 0
            for _ in pairs(m.slots or {}) do items = items + 1 end
            return nil, nil, m.sender, m.subject, m.money or 0, m.cod or 0, m.daysLeft or 30, items, false, false,
                m.text or false, m.canReply or false, m.isGM or false
        end,
        GetInboxItem = function(i, n)
            local m = game.mails[i]
            local id = m and m.slots and m.slots[n]
            if id then return "Item " .. id, id end
        end,
        TakeInboxMoney = function(i) game.command("money", i) end,
        TakeInboxItem = function(i, n) game.command("item", i, n) end,
        AutoLootMailItem = function(i) game.command("all", i) end,
        DeleteInboxItem = function(i) log("delete", i) end,
        C_Mail = { IsCommandPending = function() return game.pending or false end },
        ERR_INV_FULL = "Inventory is full.",
        ERR_ITEM_MAX_COUNT = "You can't carry any more of those items.",
        ERR_MAIL_DATABASE_ERROR = "Internal mail database error.",
        -- quests: what the NPC offers is set up in game.gossipAvailable / gossipActive (by id), or game.greeting
        -- ({ available = { titles }, active = { { title, id } } }); the open quest window in game.quest*
        UnitGUID = function() return game.npc end,
        IsShiftKeyDown = function() return game.shift end,
        C_GossipInfo = {
            GetAvailableQuests = function() return game.gossipAvailable or {} end,
            GetActiveQuests = function() return game.gossipActive or {} end,
            SelectAvailableQuest = function(id) log("gossip-offer", id) end,
            SelectActiveQuest = function(id) log("gossip-active", id) end,
            GetOptions = function() return game.gossipOptions or {} end,
            SelectOptionByIndex = function(index) log("gossip-option", index) end,
        },
        GetNumAvailableQuests = function() return game.greeting and #game.greeting.available or 0 end,
        GetAvailableTitle = function(i) return game.greeting.available[i] end,
        SelectAvailableQuest = function(i) log("greeting-offer", i) end,
        GetNumActiveQuests = function() return game.greeting and #game.greeting.active or 0 end,
        GetActiveTitle = function(i) return game.greeting.active[i][1] end,
        GetActiveQuestID = function(i) return game.greeting.active[i][2] end,
        SelectActiveQuest = function(i) log("greeting-active", i) end,
        C_QuestLog = {
            IsComplete = function(id) return game.complete and game.complete[id] or false end,
            IsRepeatableQuest = function() return game.repeatable or false end,
        },
        QuestGetAutoAccept = function() return game.autoAccept end,
        AcceptQuest = function() log("accept") end,
        IsQuestCompletable = function() return game.completable end,
        CompleteQuest = function() log("complete") end,
        GetNumQuestChoices = function() return game.choices end,
        GetQuestReward = function(choice) log("reward", choice) end,
        GetQuestMoneyToGet = function() return game.questMoney end,
        GetQuestID = function() return game.questID end,
        GetTitleText = function() return game.questTitle end,
        QuestIsDaily = function() return game.daily or false end,
        QuestIsWeekly = function() return false end,
        -- containers: what the player is doing is set up in game.combat, casting, channeling, targeting, cursor, dead;
        -- a container's tooltip says "Locked" when its info has lockbox = true, and nothing when game.noTooltip is set
        -- a vendor: game.repairCost (nil: this one does not repair), game.guild = { bank, withdraw } (nil: no guild
        -- repair); junk is the bags' quality-0 items, priced in game.prices[itemID]; selling and repairing pay at once
        CanMerchantRepair = function() return game.repairCost ~= nil end,
        GetRepairAllCost = function() return game.repairCost or 0, (game.repairCost or 0) > 0 end,
        RepairAllItems = function(guild)
            log("repair", guild and "guild" or "own")
            if not guild then game.money = game.money - game.repairCost end
            game.repairCost = 0
            game.moneyChanged = true
        end,
        IsInGuild = function() return game.guild ~= nil end,
        CanGuildBankRepair = function() return game.guild ~= nil end,
        GetGuildBankMoney = function() return game.guild and game.guild.bank or 0 end,
        GetGuildBankWithdrawMoney = function() return game.guild and game.guild.withdraw or 0 end,
        C_Item = { GetItemInfo = function(id)
            local price = game.prices and game.prices[id]
            if price then return "Item", nil, 0, 1, 1, "Junk", "Junk", 20, "", 1, price end
        end },
        C_MerchantFrame = {
            IsSellAllJunkEnabled = function() return not game.noSellAll end,
            GetNumJunkItems = function()
                local n = 0
                for slot = 1, (game.bags[0].n or #game.bags[0]) do
                    local info = game.bags[0][slot]
                    if info and info.quality == 0 and not info.hasNoValue then n = n + 1 end
                end
                return n
            end,
            SellAllJunkItems = function()
                log("sell junk")
                for slot = 1, (game.bags[0].n or #game.bags[0]) do
                    local info = game.bags[0][slot]
                    if info and info.quality == 0 and not info.hasNoValue then
                        game.bags[0][slot] = nil
                        game.sold = (game.sold or 0) + ((game.prices or {})[info.itemID] or 0) * (info.stackCount or 1)
                    end
                end
                game.moneyChanged = game.sold and game.sold > 0 -- (the money comes later: game.payJunk())
            end,
        },
        Enum = { LootMethod = { Masterlooter = 2 }, ItemQuality = { Poor = 0 } },
        -- spells and the action bars: game.spells[id] = { name, sub }; game.actions[slot] = { kind, id }; the cursor
        -- holds game.held ({ kind, id }); game.pickupAs[id] = what C_Spell.PickupSpell(id) really picks up
        C_Spell = {
            GetSpellName = function(id) return game.spells[id] and game.spells[id][1] end,
            GetSpellSubtext = function(id) return game.spells[id] and game.spells[id][2] end,
            PickupSpell = function(id)
                log("pickup", id)
                game.held = { "spell", (game.pickupAs or {})[id] or id }
            end,
        },
        C_SpellBook = {
            FindSpellBookSlotForSpell = function(id) if game.book and game.book[id] then return 7, 0 end end,
            PickupSpellBookItem = function(index)
                log("book", index)
                for id in pairs(game.book or {}) do game.held = { "spell", id } end
            end,
        },
        HasAction = function(slot) return game.actions[slot] ~= nil end,
        GetActionInfo = function(slot)
            local a = game.actions[slot]
            if a then return a[1], a[2] end
        end,
        PlaceAction = function(slot)
            assert(not game.combat, "PlaceAction in combat")
            log("place", slot)
            game.actions[slot], game.held = game.held, game.actions[slot]
        end,
        GetCursorInfo = function() if game.held then return game.held[1], game.held[2] end end,
        ClearCursor = function() game.held = nil end,
        InCombatLockdown = function() return game.combat end,
        UnitCastingInfo = function() return game.casting end,
        UnitChannelInfo = function() return game.channeling end,
        SpellIsTargeting = function() return game.targeting end,
        CursorHasItem = function() return game.cursor end,
        UnitIsDeadOrGhost = function() return game.dead end,
        C_TooltipInfo = {
            GetBagItem = function(bag, slot)
                local info = game.bags[bag] and game.bags[bag][slot]
                if not info or game.noTooltip then return nil end
                game.tooltips = (game.tooltips or 0) + 1
                return { lines = { { leftText = info.name or "Satchel" }, info.lockbox and { leftText = "Locked" } or nil } }
            end,
        },
    }, { __index = _G })
    env._G = env
    env.Settings = newSettings(game)
    env.AutomatonDB = opts.saved
    env.AutomatonCharDB = opts.char

    -- An event from the game: to every frame listening to it, with the game's arguments, as the game sends it. An event
    -- nothing listens to is a test that does what the game cannot (a FAIL), and so is a handler that fails (Events.lua
    -- turns that into a line in chat).
    function game.fire(event, ...)
        local said = #game.printed
        local heard = false
        local frames = {}
        for i, f in ipairs(game.frames) do frames[i] = f end
        for _, f in ipairs(frames) do
            if f.events[event] and f.scripts.OnEvent then
                heard = true
                f.scripts.OnEvent(f, event, ...)
            end
        end
        must(heard, event .. " is listened to")
        for i = said + 1, #game.printed do
            must(not game.printed[i]:find(" failed: ", 1, true), event .. " handled without an error: " .. game.printed[i])
        end
    end

    -- every file receives the same namespace table as its second argument, as the game does
    local ns = {}
    for _, name in ipairs(files) do
        local chunk = assert(loadfile(src .. name))
        setfenv(chunk, env)
        chunk("Automaton", ns)
    end
    game.fire("ADDON_LOADED", "Automaton")
    if opts.login ~= false then
        game.fire("PLAYER_LOGIN")
        game.calls = {} -- (login set the game's auto loot settings: the tests read what comes after)
    end
    return game, env, ns
end
local bootShared = boot

-- Flip a switch on Automaton's page in the game's Settings, as the player does.
local function switch(game, key, on) game.settings["Automaton_" .. key]:SetValue(on) end

-- Run the pending timers (C_Timer.After), `n` rounds of them.
local function timers(game, n)
    for _ = 1, n or 1 do -- (a timer may add more: bounded)
        local due = game.timers
        game.timers = {}
        for _, t in ipairs(due) do t[2]() end
    end
end

-- One frame of `seconds` (0.05 by default): every frame's OnUpdate runs.
local function frame(game, seconds)
    for _, f in ipairs(game.frames) do
        if f.scripts.OnUpdate then f.scripts.OnUpdate(f, seconds or 0.05) end
    end
end

--------------------------------------------------------------------------------
-- Mail.nextAction
--------------------------------------------------------------------------------

do
    local _, _, A = bootShared()
    local M = A.Mail
    local function mail(t) t.money = t.money or 0; t.slots = t.slots or {}; t.items = 0
        for _ in pairs(t.slots) do t.items = t.items + 1 end
        return t
    end
    local roomy = { freeSlots = 10 }
    local a = M.nextAction({ mail({ money = 10 }), mail({ slots = { 5, 6 } }) }, roomy)
    check(a.kind == "item" and a.slot == 2, "items: one at a time, from the last slot (never the whole mail)")
    is(a.index, 2, "... the last mail first")
    a = M.nextAction({ mail({ money = 10, slots = { 5 } }) }, roomy)
    is(a.kind, "money", "money and items: the money first, as the game's button does")
    a = M.nextAction({ mail({ money = 10 }) }, roomy)
    is(a.kind, "money", "money only: its money")
    a = M.nextAction({ mail({ slots = { 5, nil, 7 } }) }, { freeSlots = 5 })
    check(a.kind == "item" and a.slot == 3, "a gap in the slots: the last one holding an item")
    is(M.nextAction({ mail({ money = 10, cod = 5 }) }, roomy), nil, "cash on delivery: left alone")
    is(M.nextAction({ mail({ money = 10, isGM = true }) }, roomy), nil, "a GM's mail: left for the player")
    a = M.nextAction({ mail({ slots = { 5, 6 } }) }, { freeSlots = 5, failed = { [6] = true } })
    check(a.kind == "item" and a.slot == 1, "an item the server refused: the others are taken around it, one by one")
    is(M.nextAction({ mail({ slots = { 6 } }) }, { freeSlots = 5, failed = { [6] = true } }), nil,
        "... and a mail with only that left is done")
    is(M.nextAction({ mail({ money = 10 }) }, { freeSlots = 5, skip = { [1] = true } }), nil, "a mail left: skipped")
    a = M.nextAction({ mail({ money = 10 }), mail({ slots = { 5 } }) }, { freeSlots = 0 })
    check(a.kind == "money" and a.index == 1, "bags full: the money is still taken")
    a = M.nextAction({ mail({}), mail({ slots = { 5 } }) }, { freeSlots = 0 })
    check(a.kind == "stop" and a.reason == "bags full", "... then the run stops")
    is(M.nextAction({ mail({}) }, roomy), nil, "nothing left: nil (never a delete)")
end

--------------------------------------------------------------------------------
-- The mail run, end to end
--------------------------------------------------------------------------------

-- Run the mailbox for `seconds` of game time in 0.05 s frames: the server answers what is due, the game fires
-- MAIL_FAILED (the refused item's id) and MAIL_INBOX_UPDATE (the inbox changed: set game.changed to say mail arrived),
-- and every frame's OnUpdate runs.
local function mailbox(game, seconds)
    for _ = 1, math.floor(seconds / 0.05 + 0.5) do
        game.time = game.time + 0.05
        local keep, pending = {}, false
        for _, c in ipairs(game.queue) do
            if c.due <= game.time then game.serve(c[1], c[2], c[3]) else keep[#keep + 1] = c end
            if c.clear > game.time then pending = true end
        end
        game.queue, game.pending = keep, pending
        for _, id in ipairs(game.refused) do game.fire("MAIL_FAILED", id) end
        game.refused = {}
        if game.changed then game.changed = false; game.fire("MAIL_INBOX_UPDATE") end
        frame(game)
    end
end
-- UI_ERROR_MESSAGE's first argument: the error's number (the game's LE_GAME_ERR_*); its text is the second.
local ERROR_TYPE = 3

local function commands(game, what)
    local n = 0
    for _, c in ipairs(game.calls) do if c:find("^" .. what) then n = n + 1 end end
    return n
end

do -- ten auction mails: one command each, at the game's pace, nothing deleted by Automaton
    local game = bootShared()
    game.bags[0] = { n = 30 }
    game.lag = 0.1
    for i = 1, 10 do game.mails[i] = { sender = "AH", subject = "Auction won", money = 0, slots = { 100 + i } } end
    game.mails[11] = { sender = "AH", subject = "Auction successful", money = 5000, slots = {} }
    game.fire("MAIL_SHOW")
    mailbox(game, 5)
    is(#game.mails, 0, "every auction mail emptied (and so gone, by the server)")
    is(commands(game, "item"), 10, "one command for each item")
    is(commands(game, "all"), 0, "never the whole mail in one command (the server refuses it)")
    is(commands(game, "money"), 1, "... and one for the gold")
    is(commands(game, "delete"), 0, "Automaton never deletes")
    is(game.overlap, nil, "no command while one was pending")
    is(game.tooSoon, nil, "never two within 0.15 s")
    check(game.lastCommand - 100 < 11 * 0.35, "about the game's pace: done in " .. (game.lastCommand - 100) .. " s")
    game.fire("MAIL_CLOSED")
    local said = table.concat(game.printed, " / ")
    check(said:find("collected 50s and 10 items", 1, true), "it says what it collected: " .. said)
end

do -- the pending flag clears before the inbox shows the result: nothing is sent until it does
    local game = bootShared()
    game.bags[0] = { n = 10 }
    game.lag, game.pendingFor = 0.6, 0.1
    game.mails = { { sender = "AH", subject = "a", money = 10 }, { sender = "AH", subject = "b", money = 20 } }
    game.fire("MAIL_SHOW")
    mailbox(game, 0.5)
    is(#game.calls, 1, "one command, and none more while its mail has not changed")
    mailbox(game, 1)
    is(#game.calls, 2, "the next once it has")
end

do -- a command that does nothing: sent again after the timeout, and the mail left after a few
    local game = bootShared()
    game.bags[0] = { n = 10 }
    game.deaf = true
    game.mails = { { sender = "AH", subject = "Stuck", money = 5 } }
    game.fire("MAIL_SHOW")
    mailbox(game, 1)
    is(#game.calls, 1, "not again before the timeout")
    mailbox(game, 10)
    is(#game.calls, 3, "a few tries, not for ever")
    local said = table.concat(game.printed, " / ")
    check(said:find("could not take from \"Stuck\"", 1, true), "it says it left the mail: " .. said)
    check(not said:find("collected", 1, true), "nothing is said to be collected: " .. said)
end

do -- a player's letter is emptied and kept; cash on delivery and a GM's mail are not touched
    local game = bootShared()
    game.bags[0] = { n = 10 }
    game.mails = {
        { sender = "Friend", subject = "Letter", money = 50, canReply = true, text = true, slots = { 7 } },
        { sender = "Shop", subject = "COD", cod = 99, slots = { 8 } },
        { sender = "GM", subject = "Restored", isGM = true, slots = { 9 } },
    }
    game.fire("MAIL_SHOW")
    mailbox(game, 2)
    is(#game.mails, 3, "all three are still there")
    check(game.mails[1].money == 0 and next(game.mails[1].slots) == nil, "the letter was emptied")
    check(game.mails[2].slots[1] == 8 and game.mails[3].slots[1] == 9, "the COD and GM mails were not touched")
    is(game.money, 1050, "the letter's money arrived")
end

do -- an item the server refuses is left; the rest is taken around it
    local game = bootShared()
    game.bags[0] = { n = 10 }
    game.refuse = { [6] = true }
    game.mails = { { sender = "AH", subject = "Won", slots = { 5, 6 } }, { sender = "AH", subject = "Won", slots = { 4 } } }
    game.fire("MAIL_SHOW")
    mailbox(game, 3)
    is(#game.mails, 1, "the mail without it emptied")
    check(game.mails[1].slots[1] == nil and game.mails[1].slots[2] == 6, "the refused item stays, the other was taken")
    local before = #game.calls
    mailbox(game, 3)
    is(#game.calls, before, "... and it is not asked for again")
end

do -- full bags: the money is taken, then it stops, saying so once
    local game = bootShared()
    game.bags[0] = { n = 1 }
    game.mails = { { sender = "AH", subject = "Won", slots = { 5, 6 } }, { sender = "AH", subject = "Sold", money = 70 } }
    game.fire("MAIL_SHOW")
    mailbox(game, 3)
    is(game.money, 1070, "the gold was taken")
    is(commands(game, "item"), 1, "one item into the one free slot")
    local stops = 0
    for _, line in ipairs(game.printed) do if line:find("bags full", 1, true) then stops = stops + 1 end end
    is(stops, 1, "it says the bags are full once")
end

do -- the server says the bags are full (UI_ERROR_MESSAGE): stop
    local game, env = bootShared()
    game.bags[0] = { n = 10 }
    game.lag = 1
    game.mails = { { sender = "AH", subject = "Won", slots = { 5 } } }
    game.fire("MAIL_SHOW")
    mailbox(game, 0.1)
    game.fire("UI_ERROR_MESSAGE", ERROR_TYPE, env.ERR_INV_FULL)
    game.fire("UI_ERROR_MESSAGE", ERROR_TYPE, env.ERR_INV_FULL) -- (one command can raise it more than once)
    local said = table.concat(game.printed, " / ")
    check(said:find("stopped, bags full", 1, true), "it stops: " .. said)
    local stops = 0
    for _, line in ipairs(game.printed) do if line:find("stopped", 1, true) then stops = stops + 1 end end
    is(stops, 1, "... saying so once")
    local before = #game.calls
    mailbox(game, 3)
    is(#game.calls, before, "... and sends nothing more")
end

do -- a unique item already owned (ERR_ITEM_MAX_COUNT): that item is left, the next one taken
    local game, env = bootShared()
    game.bags[0] = { n = 10 }
    game.lag = 0.3
    game.mails = { { sender = "AH", subject = "Won", slots = { 5, 6 } } }
    game.fire("MAIL_SHOW")
    mailbox(game, 0.1)
    is(game.calls[1], "item 1 2", "the last slot first")
    game.fire("UI_ERROR_MESSAGE", ERROR_TYPE, env.ERR_ITEM_MAX_COUNT)
    game.deaf = true
    mailbox(game, 0.5)
    is(game.calls[2], "item 1 1", "then the other one")
end

do -- the server's own failure (Internal mail database error): no waiting out the timeout
    local game, env = bootShared()
    game.bags[0] = { n = 10 }
    game.deaf = true
    game.mails = { { sender = "AH", subject = "Won", money = 5 } }
    game.fire("MAIL_SHOW")
    mailbox(game, 0.1)
    game.fire("UI_ERROR_MESSAGE", ERROR_TYPE, env.ERR_MAIL_DATABASE_ERROR)
    mailbox(game, 0.3)
    is(#game.calls, 2, "tried again at the game's pace, not after 1.5 s")
end

do -- the inbox arrives after the mailbox opens, and more while it is open
    local game, _, A = bootShared()
    game.bags[0] = { n = 4 }
    game.fire("MAIL_SHOW")
    mailbox(game, 1)
    check(A.Mail.running(), "an empty inbox does not end the run")
    game.mails = { { sender = "AH", subject = "Sold", money = 70 } }
    game.changed = true -- (the game says so: MAIL_INBOX_UPDATE)
    mailbox(game, 1)
    is(game.money, 1070, "the mail that arrived later was collected")
    game.mails[1] = { sender = "AH", subject = "Later", money = 5 }
    game.changed = true -- (the game says so: MAIL_INBOX_UPDATE)
    mailbox(game, 1)
    is(game.money, 1075, "... and one that arrives while it is open")
    game.fire("MAIL_CLOSED")
    check(not A.Mail.running(), "the run ends when the mailbox closes")
end

do -- Shift as the mailbox opens: that visit is the player's
    local game, _, A = bootShared()
    game.shift = true
    game.mails = { { sender = "AH", subject = "Sold", money = 70 } }
    game.fire("MAIL_SHOW")
    mailbox(game, 1)
    check(not A.Mail.running() and #game.calls == 0, "nothing is taken")
end

do -- the mail events outside a run (the mailbox closed, or a Shift visit): no command, nothing said
    for _, shift in ipairs({ false, true }) do
        local game, env = bootShared()
        game.bags[0] = { n = 4 }
        game.mails = { { sender = "AH", subject = "Won", money = 70, slots = { 5 } } }
        local visit = shift and "a Shift visit" or "the mailbox closed"
        if shift then game.shift = true; game.fire("MAIL_SHOW") end
        game.fire("MAIL_INBOX_UPDATE")
        game.fire("MAIL_FAILED", 5)
        game.fire("UI_ERROR_MESSAGE", ERROR_TYPE, env.ERR_INV_FULL)
        mailbox(game, 1)
        is(#game.calls, 0, visit .. ": the mail events send nothing")
        is(#game.printed, 0, visit .. ": ... and say nothing")
    end
end

--------------------------------------------------------------------------------
-- Merchant
--------------------------------------------------------------------------------

do
    local _, _, A = bootShared()
    local M = A.Merchant
    is(M.repairWith(500, true, 0, 1000), "own", "own gold covers it: own")
    is(M.repairWith(500, true, 500, 1000), "guild", "the guild covers all of it: guild")
    is(M.repairWith(500, true, 499, 1000), "own", "the guild covers part: own gold")
    is(M.repairWith(500, true, 100, 400), "short", "not enough gold: short")
    is(M.repairWith(0, false, 0, 1000), nil, "nothing to repair: nil")
    is(M.repairWith(500, false, 0, 1000), nil, "a vendor who cannot repair it: nil")
end

-- a vendor visit: the bags hold a grey stack (3 x 25c), a grey with no value, a white item and an empty slot
local function vendor(opts)
    local game = bootShared()
    game.bags[0] = { n = 5, { itemID = 1, quality = 0, stackCount = 3 }, { itemID = 2, quality = 0, hasNoValue = true },
        { itemID = 3, quality = 1 }, { itemID = 4, quality = 0 } }
    game.prices = { [1] = 25, [3] = 1000, [4] = 50 }
    for k, v in pairs(opts or {}) do game[k] = v end
    function game.payJunk()
        game.money = game.money + (game.sold or 0)
        game.sold = 0
        game.fire("PLAYER_MONEY")
    end
    return game
end
local function said(game) return table.concat(game.printed, " / ") end

do -- junk, then the repair
    local game = vendor({ repairCost = 400 })
    game.fire("MERCHANT_SHOW")
    is(game.calls[1], "sell junk", "the junk is sold first")
    is(game.calls[2], "repair own", "then everything repaired, with own gold")
    check(said(game):find("sold 4 junk items for 1s 25c", 1, true), "it says what the junk made: " .. said(game))
    check(said(game):find("repaired for 4s", 1, true), "it says what the repair cost: " .. said(game))
    check(game.bags[0][3] and game.bags[0][2], "the white item and the grey with no value stay")
    is(game.money, 600, "the repair was paid")
    game.fire("PLAYER_MONEY") -- (the repair's own PLAYER_MONEY)
    game.payJunk()
    is(#game.calls, 2, "no second repair on the money changes after")
    game.fire("MERCHANT_CLOSED")
    check(not said(game):find("not enough", 1, true), "nothing said at closing")
end

do -- a junk item whose sell price the client does not know yet: counted, valued at nothing
    local game = vendor()
    game.prices[4] = nil
    game.fire("MERCHANT_SHOW")
    is(game.calls[1], "sell junk", "still sold")
    check(said(game):find("sold 4 junk items for 75c", 1, true), "its price left out of the sum: " .. said(game))
end

do -- short of gold until the junk's money arrives
    local game = vendor({ repairCost = 1100 })
    game.fire("MERCHANT_SHOW")
    is(#game.calls, 1, "short: the junk is sold, no repair yet")
    game.payJunk()
    is(game.calls[2], "repair own", "the repair once the junk's money arrives")
    game.fire("PLAYER_MONEY")
    is(#game.calls, 2, "... once")
    game.fire("MERCHANT_CLOSED")
    check(not said(game):find("not enough", 1, true), "nothing said at closing")
end

do -- short for good: one line at closing
    local game = vendor({ repairCost = 99999 })
    game.fire("MERCHANT_SHOW")
    game.payJunk()
    game.fire("PLAYER_MONEY")
    is(#game.calls, 1, "never repaired")
    game.fire("MERCHANT_CLOSED")
    game.fire("MERCHANT_CLOSED")
    local n = 0
    for _, line in ipairs(game.printed) do if line:find("not enough gold to repair (9g 99s 99c)", 1, true) then n = n + 1 end end
    is(n, 1, "it says so once, at closing: " .. said(game))
    game.fire("PLAYER_MONEY")
    is(#game.calls, 1, "and nothing after the window closed")
end

do -- guild funds: only with the switch on, and only for the whole cost
    local game = vendor({ repairCost = 400, guild = { bank = 100000, withdraw = -1 } })
    game.fire("MERCHANT_SHOW")
    is(game.calls[2], "repair own", "the guild switch off (as at first): own gold")
    game = vendor({ repairCost = 400, guild = { bank = 100000, withdraw = -1 } })
    switch(game, "guildRepair", true)
    game.fire("MERCHANT_SHOW")
    is(game.calls[2], "repair guild", "the switch on: from the guild bank")
    check(said(game):find("from the guild bank", 1, true), "... saying so")
    is(game.money, 1000, "... none of own gold")
    game = vendor({ repairCost = 400, guild = { bank = 100000, withdraw = 300 } })
    switch(game, "guildRepair", true)
    game.fire("MERCHANT_SHOW")
    is(game.calls[2], "repair own", "the player may withdraw less than the cost: own gold")
end

do -- Shift, the switches, nothing to do
    local game = vendor({ repairCost = 400, shift = true })
    game.fire("MERCHANT_SHOW")
    is(#game.calls, 0, "Shift as the vendor opens: nothing sold or repaired")
    game = vendor({ repairCost = 400 })
    switch(game, "junk", false)
    game.fire("MERCHANT_SHOW")
    is(table.concat(game.calls, ","), "repair own", "junk switched off: only the repair")
    game = vendor({ repairCost = 400 })
    switch(game, "repair", false)
    game.fire("MERCHANT_SHOW")
    is(table.concat(game.calls, ","), "sell junk", "repair switched off: only the junk")
    game = vendor()
    game.bags[0] = { n = 2, { itemID = 3, quality = 1 } }
    game.fire("MERCHANT_SHOW")
    is(#game.calls, 0, "no junk and a vendor who does not repair: nothing")
    game = vendor({ noSellAll = true })
    game.fire("MERCHANT_SHOW")
    is(#game.calls, 0, "the game offers no Sell All Junk here: nothing sold")
end

--------------------------------------------------------------------------------
-- Ranks
--------------------------------------------------------------------------------

do
    local _, _, A = bootShared()
    local R = A.Ranks
    is(R.rankOf("Rank 3"), 3, "Rank 3: 3")
    is(R.rankOf("Rang 12"), 12, "another language: the trailing number")
    is(R.rankOf("Racial"), nil, "no number: nil")
    is(R.rankOf(""), nil, "empty: nil")
    is(R.rankOf(nil), nil, "none: nil")
    local slots = { { slot = 1, rank = 3 }, { slot = 2, rank = 1 }, { slot = 3, rank = 3 } }
    is(table.concat(R.slotsToReplace(slots, 4), ","), "1,3", "the highest lower rank, on every slot that has it")
    is(#R.slotsToReplace({ { slot = 1, rank = 3 }, { slot = 2, rank = 1 }, { slot = 4, rank = 5 } }, 4), 0,
        "a button with a higher rank already: nothing")
    is(#R.slotsToReplace(slots, 1), 0, "nothing below the new rank: nothing")
    is(#R.slotsToReplace({ { slot = 1 } }, 4), 0, "a slot with no rank: left")
    is(#R.slotsToReplace({ { slot = 1, rank = 4 }, { slot = 2, rank = 1 } }, 4), 0,
        "the new rank on a button already: nothing (the low one is kept on purpose)")
end

-- a priest: Heal ranks 1 to 4 (ids 11 to 14), Renew 2 (22), Fireball-like spell of another name, a racial
local function trainer()
    local game = bootShared()
    game.spells = {
        [11] = { "Heal", "Rank 1" }, [12] = { "Heal", "Rank 2" }, [13] = { "Heal", "Rank 3" }, [14] = { "Heal", "Rank 4" },
        [22] = { "Renew", "Rank 2" }, [23] = { "Renew", "Rank 3" }, [50] = { "Stoneform", "Racial" },
    }
    game.actions = {
        [1] = { "spell", 12 }, [25] = { "spell", 12 }, [7] = { "spell", 11 }, -- Heal 2 twice, Heal 1 kept on purpose
        [2] = { "spell", 22 }, [3] = { "macro", 12 }, [4] = { "item", 12 }, [5] = { "spell", 50 },
    }
    return game
end
local function settle(game)
    game.fire("SPELLS_CHANGED")
    timers(game, 3)
end

do -- a new rank: on the buttons with the rank used, not the one kept low, nor anything else
    local game = trainer()
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13, 2, false)
    settle(game)
    check(game.actions[1][2] == 13 and game.actions[25][2] == 13, "Heal 2 on both its buttons is now Heal 3")
    is(game.actions[7][2], 11, "Heal 1, kept on purpose, stays")
    check(game.actions[2][2] == 22 and game.actions[3][1] == "macro" and game.actions[4][1] == "item"
        and game.actions[5][2] == 50, "another spell, a macro, an item and a racial stay")
    is(game.held, nil, "the cursor is empty after")
    check(said(game):find("Heal: Rank 3 now in place of Rank 2 (2 buttons)", 1, true), "it says so: " .. said(game))
    local before = #game.calls
    settle(game)
    is(#game.calls, before, "nothing more on the next spellbook change")
end

do -- ranks 3 and 4 bought together: straight to 4, one swap a button
    local game = trainer()
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13, 2, false)
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 14, 2, false)
    game.fire("LEARNED_SPELL_IN_TAB", 23, 2, false) -- (the event's name on older clients)
    settle(game)
    check(game.actions[1][2] == 14 and game.actions[25][2] == 14, "Heal 2 is now Heal 4")
    is(game.actions[2][2], 23, "Renew 2 is now Renew 3")
    local places = 0
    for _, c in ipairs(game.calls) do if c:find("^place") then places = places + 1 end end
    is(places, 3, "one place a button")
end

do -- the game put the new rank on the bars itself: the one kept low still stays
    local game = trainer()
    game.actions[1], game.actions[25] = { "spell", 13 }, { "spell", 13 }
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13, 2, false)
    settle(game)
    is(game.actions[7][2], 11, "Heal 1, kept on purpose, stays")
    is(#game.calls, 0, "nothing placed")
end

do -- a button of that spell whose rank is not known yet: wait for it, rather than take the low one for the one used
    local game = trainer()
    game.spells[12] = { "Heal", "" }
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13, 2, false)
    settle(game)
    is(game.actions[7][2], 11, "Heal 1 not touched while Heal 2's rank is unknown")
    game.spells[12] = { "Heal", "Rank 2" }
    timers(game, 3)
    check(game.actions[1][2] == 13 and game.actions[7][2] == 11, "once known: Heal 2 replaced, Heal 1 kept")
end

do -- in combat: after it
    local game = trainer()
    game.combat = true
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13, 2, false)
    settle(game)
    is(game.actions[1][2], 12, "nothing in combat")
    game.combat = false
    game.fire("PLAYER_REGEN_ENABLED")
    is(game.actions[1][2], 13, "done once combat ends")
end

do -- the player is dragging something: later
    local game = trainer()
    game.held = { "item", 99 }
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13, 2, false)
    game.fire("SPELLS_CHANGED")
    is(game.actions[1][2], 12, "not while the cursor holds something")
    check(game.held[1] == "item" and game.held[2] == 99, "... and the cursor is not touched")
    game.held = nil
    timers(game, 3)
    is(game.actions[1][2], 13, "done once the cursor is free")
end

do -- the new rank's subtext not known yet: tried again
    local game = trainer()
    game.spells[13] = { "Heal", "" }
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13, 2, false)
    game.fire("SPELLS_CHANGED")
    is(game.actions[1][2], 12, "rank not known: nothing yet")
    game.spells[13] = { "Heal", "Rank 3" }
    timers(game, 3)
    is(game.actions[1][2], 13, "done once it is known")
end

do -- the game picks up another spell than asked: the spellbook's pick-up instead
    local game = trainer()
    game.pickupAs = { [13] = 11 }
    game.book = { [13] = true }
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13, 2, false)
    settle(game)
    check(game.actions[1][2] == 13 and game.actions[25][2] == 13, "the spellbook's pick-up put the new rank in")
    is(game.held, nil, "the cursor is empty after")
end

do -- neither pick-up gives the new rank: the old one put back, said once, nothing more tried
    local game = trainer()
    game.pickupAs = { [13] = 11 }
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13, 2, false)
    settle(game)
    check(game.actions[1][2] == 12 and game.actions[25][2] == 12, "both buttons still hold Heal 2")
    is(game.held, nil, "the cursor is empty after")
    local n = 0
    for _, line in ipairs(game.printed) do if line:find("could not put Heal (Rank 3)", 1, true) then n = n + 1 end end
    is(n, 1, "it says so once: " .. said(game))
end

do -- the switch off
    local game = trainer()
    switch(game, "ranks", false)
    game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13, 2, false)
    settle(game)
    is(game.actions[1][2], 12, "switched off: nothing")
end

do -- a client without C_Spell.GetSpellName: the lookup does nothing, and ranks does not throw
    local game, env, A = bootShared()
    env.C_Spell = false
    local ok, err = pcall(function()
        is(A.call("C_Spell.GetSpellName", 13), nil, "call: no C_Spell.GetSpellName returns nothing")
        game.fire("LEARNED_SPELL_IN_SKILL_LINE", 13)
        game.fire("SPELLS_CHANGED")
        timers(game, 2)
    end)
    check(ok, "no C_Spell.GetSpellName: nothing thrown (" .. tostring(err) .. ")")
    is(#game.printed, 0, "no C_Spell.GetSpellName: nothing said")
end

--------------------------------------------------------------------------------
-- Quests
--------------------------------------------------------------------------------

do -- the pure decisions
    local Q = bootShared() and select(3, bootShared()).Quests
    is(Q.rewardChoice(0), 0, "no reward to choose: take none")
    is(Q.rewardChoice(1), 1, "one reward: take it")
    is(Q.rewardChoice(3), nil, "several rewards: the player chooses")
    is(Q.rewardChoice(nil), nil, "rewards not known: the player chooses")
    check(Q.mayTurnIn({ choices = 0, money = 0, repeatable = false }), "a plain quest may be handed in")
    check(not Q.mayTurnIn({ choices = 2, money = 0 }), "not with a reward to choose")
    check(not Q.mayTurnIn({ choices = 0, money = 50 }), "not when it costs gold")
    check(not Q.mayTurnIn({ choices = 0 }), "not when the cost is not known")
    check(not Q.mayTurnIn({ money = 0 }), "not when the rewards are not known")
    check(not Q.mayTurnIn({ choices = 0, money = 0, repeatable = true }), "not a repeatable one by default")
    check(Q.mayTurnIn({ choices = 0, money = 0, repeatable = true }, true), "...unless the settings say so")

    local entries = { { key = "a" }, { key = "b" } }
    is(Q.pick(entries, {}, 100).key, "a", "pick: the first")
    is(Q.pick(entries, { a = 98 }, 100).key, "b", "pick: not one tried a moment ago")
    is(Q.pick(entries, { a = 98, b = 99 }, 100), nil, "pick: nothing when all were just tried")
    is(Q.pick(entries, { a = 90 }, 100).key, "a", "pick: one tried long ago is due again")

    local st = {}
    check(not Q.pause(st, 100, "npc1", false), "no pause without Shift")
    check(Q.pause(st, 101, "npc1", true), "Shift at a window starts the pause")
    check(Q.pause(st, 102, "npc1", false), "...and it holds with Shift let go, for the rest of the visit")
    check(not Q.pause(st, 103, "npc2", false), "another NPC is a new visit")
    check(Q.pause(st, 104, "npc2", true), "...where Shift pauses again")
    check(not Q.pause(st, 200, "npc2", false), "a pause is over after a quiet while")
end

local function quests() -- a fresh game with an NPC, and the quest module (for its pure decisions)
    local game, _, A = bootShared()
    game.npc = "npc1"
    return game, A.Quests
end
local function calls(game) return table.concat(game.calls, ";") end

do -- a gossip window: finished quests first, then the offers
    local game = quests()
    game.gossipActive = { { questID = 11, isComplete = false }, { questID = 12, isComplete = true } }
    game.gossipAvailable = { { questID = 21 }, { questID = 22 } }
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-active 12", "gossip: the finished quest is opened first (not the unfinished one)")
    game.time = game.time + 1
    game.gossipActive = { { questID = 11, isComplete = false } }
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-active 12;gossip-offer 21", "gossip: then the first quest on offer")
    game.time = game.time + 1
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-active 12;gossip-offer 21;gossip-offer 22", "gossip: then the next")
    game.time = game.time + 1
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-active 12;gossip-offer 21;gossip-offer 22", "gossip: nothing left that was not just tried")
end

do -- a gossip window whose entry does not say it is finished (isComplete is nil): the quest log is asked
    local game = quests()
    game.gossipActive = { { questID = 11 }, { questID = 12 } }
    game.complete = { [12] = true }
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-active 12", "gossip: no isComplete in the entry: the quest log says which is finished")
    game.time = game.time + 1
    game.gossipActive = { { questID = 11, isComplete = false } }
    game.complete = { [11] = true }
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-active 12;gossip-active 11", "gossip: the log's yes counts when the entry says no")
end

do -- a quest that cannot be taken must not loop: the window comes back, and each is tried once a while
    local game = quests()
    game.gossipAvailable = { { questID = 21 } }
    for _ = 1, 4 do game.fire("GOSSIP_SHOW") end -- (the full quest log: the same window again and again)
    is(calls(game), "gossip-offer 21", "a quest that keeps coming back is opened once")
    game.time = game.time + 6
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-offer 21;gossip-offer 21", "...and again after the window")
end

do -- ignored quests, settings
    local game = quests()
    game.gossipAvailable = { { questID = 21, isIgnored = true } }
    game.gossipActive = { { questID = 12, isComplete = true, isIgnored = true } }
    game.fire("GOSSIP_SHOW")
    is(#game.calls, 0, "gossip: quests the game marks ignored are left alone")
    game.gossipAvailable, game.gossipActive = { { questID = 21 } }, { { questID = 12, isComplete = true } }
    switch(game, "accept", false)
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-active 12", "gossip: with accepting off, only the hand-in is opened")
    game.time = game.time + 10
    switch(game, "accept", true); switch(game, "turnIn", false)
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-active 12;gossip-offer 21", "gossip: with handing in off, only the offer is opened")
    game.time = game.time + 10
    switch(game, "accept", false)
    game.fire("GOSSIP_SHOW")
    is(#game.calls, 2, "gossip: both off, nothing")
end

do -- Shift pauses the visit
    local game = quests()
    game.gossipAvailable = { { questID = 21 }, { questID = 22 } }
    game.shift = true
    game.fire("GOSSIP_SHOW")
    game.shift = false
    game.time = game.time + 10 -- (quiet for a while, still the same visit)
    game.questTitle = "X"
    game.fire("QUEST_DETAIL")
    game.fire("GOSSIP_SHOW")
    is(#game.calls, 0, "Shift at the first window pauses the whole visit, though it is let go")
    game.npc = "npc2"
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-offer 21", "...and another NPC is automated again")
end

do -- secret UnitGUID values (in instances / combat restrictions): never compared or stored
    local secretMT = { __eq = function() error("attempt to compare field 'npc' (a secret string value)") end }
    local function secret() return setmetatable({}, secretMT) end

    local game, env, A = bootShared()
    env.issecretvalue = function(v) return type(v) == "table" and getmetatable(v) == secretMT end
    env.UnitGUID = function() return secret() end

    -- pure Quests.pause tolerates secret values directly and never keeps one in state.npc
    local st = { npc = secret(), seen = 100, paused = true }
    local ok, paused = pcall(A.Quests.pause, st, 101, secret(), false)
    check(ok and paused == true, "Quests.pause: secret npc values do not error and keep the visit paused")
    is(st.npc, nil, "Quests.pause: secret npc is not stored in state")

    -- multi-window quest flow with secret NPC GUIDs succeeds without error
    game.gossipAvailable = { { questID = 21 } }
    game.questTitle, game.questID, game.questMoney, game.choices, game.completable = "Wolves", 21, 0, 0, true
    game.fire("GOSSIP_SHOW")
    game.fire("QUEST_DETAIL")
    game.fire("QUEST_PROGRESS")
    game.fire("QUEST_COMPLETE")
    is(calls(game), "gossip-offer 21;accept;complete;reward 0", "secret UnitGUID: every quest window runs without error")

    -- Shift pause still holds across windows and expires after PAUSE_IDLE when GUIDs are secret
    game.calls = {}
    game.shift = true
    game.fire("QUEST_DETAIL")
    game.shift = false
    game.time = game.time + 5
    game.fire("QUEST_PROGRESS")
    is(#game.calls, 0, "secret UnitGUID: Shift pauses the visit across windows")
    game.time = game.time + 31
    game.fire("QUEST_PROGRESS")
    is(calls(game), "complete", "secret UnitGUID: pause expires after PAUSE_IDLE")

    -- readable questnpc GUID or creature ID still distinguishes NPCs when UnitGUID("npc") is secret
    local game2, env2 = bootShared()
    env2.issecretvalue = function(v) return type(v) == "table" and getmetatable(v) == secretMT end
    local npcGuid, questNpcGuid = secret(), "questnpc-1"
    env2.UnitGUID = function(unit) return unit == "npc" and npcGuid or questNpcGuid end
    game2.gossipAvailable = { { questID = 31 } }
    game2.shift = true
    game2.fire("GOSSIP_SHOW")
    game2.shift = false
    game2.fire("QUEST_DETAIL")
    is(#game2.calls, 0, "secret npc with readable questnpc: Shift holds for the visit")
    questNpcGuid = "questnpc-2"
    game2.fire("GOSSIP_SHOW")
    is(calls(game2), "gossip-offer 31", "secret npc with readable questnpc: another NPC is a new visit")

    -- when both GUIDs are secret, a readable creature ID distinguishes NPCs in instances
    local game3, env3 = bootShared()
    env3.issecretvalue = function(v) return type(v) == "table" and getmetatable(v) == secretMT end
    local creatureId = 10506
    env3.UnitGUID = function() return secret() end
    env3.C_CreatureInfo = { GetCreatureID = function() return creatureId end }
    game3.gossipAvailable = { { questID = 41 } }
    game3.shift = true
    game3.fire("GOSSIP_SHOW")
    game3.shift = false
    game3.fire("QUEST_DETAIL")
    is(#game3.calls, 0, "secret GUID with creature ID: Shift holds for the same NPC")
    creatureId = 10507
    game3.fire("GOSSIP_SHOW")
    is(calls(game3), "gossip-offer 41", "secret GUID with creature ID: another NPC starts a new visit")

    -- a secret or non-positive creature ID is ignored safely
    local game4, env4 = bootShared()
    env4.issecretvalue = function(v) return type(v) == "table" and getmetatable(v) == secretMT end
    env4.UnitGUID = function() return secret() end
    env4.UnitCreatureID = function() return secret() end
    env4.C_CreatureInfo = { GetCreatureID = function() return -1 end }
    game4.gossipAvailable = { { questID = 51 } }
    game4.questTitle, game4.questID = "Boars", 51
    game4.fire("GOSSIP_SHOW")
    game4.fire("QUEST_DETAIL")
    is(calls(game4), "gossip-offer 51;accept", "secret or non-positive creature ID: ignored without error")
end

do -- the older greeting window: by position, a quest only opened when complete
    local game = quests()
    game.greeting = { available = { "Wolves", "Boars" }, active = { { "Lost Ring", 31 }, { "Mail Run", 32 } } }
    game.complete = { [32] = true }
    game.fire("QUEST_GREETING")
    is(calls(game), "greeting-active 2", "greeting: the completed active quest, by its place")
    game.time = game.time + 1
    game.complete = {}
    game.fire("QUEST_GREETING")
    is(calls(game), "greeting-active 2;greeting-offer 1", "greeting: an incomplete active quest is not opened, the offer is")
    game.time = game.time + 1
    game.complete = nil -- (the game cannot say)
    game.greeting.active = { { "Mail Run", nil } }
    game.fire("QUEST_GREETING")
    is(calls(game), "greeting-active 2;greeting-offer 1;greeting-offer 2", "greeting: no id for an active quest: left alone")
end

do -- accepting
    local game = quests()
    game.questTitle = "Wolves"
    game.questID = 55
    game.fire("QUEST_DETAIL")
    is(calls(game), "accept", "an offered quest is accepted")
    is(#game.printed, 0, "...and not said until the game confirms it")
    game.fire("QUEST_ACCEPTED", 99)
    is(#game.printed, 0, "a confirmation for another quest says nothing")
    game.fire("QUEST_ACCEPTED", 55)
    check(game.printed[#game.printed]:find("accepted Wolves", 1, true), "...and said once QUEST_ACCEPTED confirms it")
    game.fire("QUEST_ACCEPTED", 55)
    is(#game.printed, 1, "...and said once only")
    game.fire("QUEST_DETAIL")
    game.fire("QUEST_ACCEPTED", 3, 99)
    is(#game.printed, 1, "a client that sends the log position then the ID: another quest says nothing")
    game.fire("QUEST_ACCEPTED", 3, 55)
    is(#game.printed, 2, "...and its own ID, second, is told")
    game.questID = nil
    game.calls = {}
    game.autoAccept = true
    game.fire("QUEST_DETAIL")
    is(#game.calls, 0, "a quest the game already accepted is not accepted again")
    game.autoAccept = false
    switch(game, "accept", false)
    game.fire("QUEST_DETAIL")
    is(#game.calls, 0, "with accepting off, nothing")
end

do -- an accept the game refuses is not said, even when a confirmation comes later
    local game, env = bootShared()
    game.npc, game.questTitle, game.questID = "npc1", "Boars", 56
    env.AcceptQuest = function() error("refused") end
    game.fire("QUEST_DETAIL")
    game.fire("QUEST_ACCEPTED", 56)
    is(#game.printed, 0, "a refused accept: nothing said")
end

do -- an accept that was not confirmed is not said by a later quest's confirmation
    local game = quests()
    game.questTitle, game.questID = "Wolves", 55
    game.fire("QUEST_DETAIL")
    game.questTitle, game.questID, game.autoAccept = "Boars", 56, true
    game.fire("QUEST_DETAIL")
    game.fire("QUEST_ACCEPTED", 55)
    is(#game.printed, 0, "the quest before the last one is not said: the last detail was left alone")
end

do -- progress and reward
    local game = quests()
    game.questTitle, game.questMoney, game.choices, game.completable = "Mail Run", 0, 0, true
    game.fire("QUEST_PROGRESS")
    is(calls(game), "complete", "a completable quest is completed")
    game.calls = {}
    game.fire("QUEST_COMPLETE")
    is(calls(game), "reward 0", "no reward to choose: the reward is taken")
    check(game.printed[#game.printed]:find("handed in Mail Run"), "...and said")
    game.calls = {}
    game.choices = 1
    game.fire("QUEST_COMPLETE")
    is(calls(game), "reward 1", "one reward: that one")
    game.calls = {}
    game.choices = 3
    game.fire("QUEST_COMPLETE")
    is(#game.calls, 0, "three rewards: left to the player")
    game.choices, game.questMoney = 0, 250
    game.fire("QUEST_PROGRESS"); game.fire("QUEST_COMPLETE")
    is(#game.calls, 0, "a hand-in that costs gold is left to the player")
    game.questMoney, game.completable = 0, false
    game.fire("QUEST_PROGRESS")
    is(#game.calls, 0, "a quest that is not completable is left alone")
    game.completable, game.questMoney = true, nil
    game.fire("QUEST_PROGRESS"); game.fire("QUEST_COMPLETE")
    is(#game.calls, 0, "...as is one whose cost the game does not say")
    game.questMoney, game.choices = 0, nil
    game.fire("QUEST_COMPLETE")
    is(#game.calls, 0, "...and one whose rewards the game does not say")
end

do -- repeatable quests
    local game = quests()
    game.questTitle, game.questMoney, game.choices, game.completable = "Daily", 0, 0, true
    game.daily = true
    game.fire("QUEST_PROGRESS"); game.fire("QUEST_COMPLETE")
    is(#game.calls, 0, "a daily is not handed in: repeatable quests are left to the player")
    game.calls, game.daily, game.repeatable, game.questID = {}, false, true, 77
    game.fire("QUEST_PROGRESS")
    is(#game.calls, 0, "a quest the log calls repeatable is left alone too")
end

do -- handing in off, and Shift
    local game = quests()
    game.questTitle, game.questMoney, game.choices, game.completable = "X", 0, 0, true
    switch(game, "turnIn", false)
    game.fire("QUEST_PROGRESS"); game.fire("QUEST_COMPLETE")
    is(#game.calls, 0, "with handing in off, nothing")
    switch(game, "turnIn", true)
    game.shift = true
    game.fire("QUEST_PROGRESS"); game.fire("QUEST_COMPLETE")
    is(#game.calls, 0, "with Shift held, nothing")
end

do -- an older client answers yes or no with 1 and nil
    local game, env = bootShared()
    game.npc = "npc1"
    env.IsShiftKeyDown = function() return game.shift and 1 or nil end
    env.IsQuestCompletable = function() return game.completable and 1 or nil end
    env.QuestIsDaily = function() return game.daily and 1 or nil end
    game.questTitle, game.questMoney, game.choices, game.completable = "X", 0, 0, true
    game.fire("QUEST_PROGRESS"); game.fire("QUEST_COMPLETE")
    is(calls(game), "complete;reward 0", "a completable quest (1) is handed in")
    game.calls, game.daily = {}, true
    game.fire("QUEST_PROGRESS")
    is(#game.calls, 0, "a daily (1) is left alone")
    game.daily, game.shift = false, 1
    game.fire("QUEST_PROGRESS")
    is(#game.calls, 0, "Shift (1) pauses")
end

do -- a client without the functions: nothing happens, nothing breaks
    local game, env = bootShared()
    for _, name in ipairs({ "C_GossipInfo", "AcceptQuest", "GetQuestReward", "CompleteQuest", "IsQuestCompletable" }) do
        env[name] = false
    end
    game.fire("GOSSIP_SHOW"); game.fire("QUEST_GREETING"); game.fire("QUEST_DETAIL"); game.fire("QUEST_PROGRESS"); game.fire("QUEST_COMPLETE")
    is(#game.calls, 0, "missing game functions: no calls, no errors")
end

do -- the only chat option
    local game, Q = quests()
    local function option(fields)
        local o = { gossipOptionID = 501, name = "Tell me more", status = 0, orderIndex = 3, selectOptionWhenOnlyOption = false }
        for k, v in pairs(fields or {}) do o[k] = v end
        return o
    end
    game.gossipOptions = { option() }
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-option 3", "no quests and one chat option: it is picked, by the game's index")
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-option 3", "...once: the same option coming back is not picked again at once")
    game.time = game.time + 6
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-option 3;gossip-option 3", "...and again after the window")

    game.calls, game.time = {}, game.time + 10
    game.gossipOptions = { option({ selectOptionWhenOnlyOption = true }) }
    game.fire("GOSSIP_SHOW")
    is(#game.calls, 0, "an option the game goes to by itself (a vendor, a flight master) is left to the game")
    game.gossipOptions = { option(), option({ gossipOptionID = 502, orderIndex = 4 }) }
    game.fire("GOSSIP_SHOW")
    is(#game.calls, 0, "two options: nothing is picked")
    game.gossipOptions = { option({ status = 1 }) }
    game.fire("GOSSIP_SHOW")
    is(#game.calls, 0, "an option the game says is unavailable is not picked")
    game.gossipOptions = { option() }
    game.gossipActive = { { questID = 11, isComplete = false } }
    game.gossipAvailable = {}
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-option 3", "an unfinished quest is not one to hand in: the option is picked")
    game.calls, game.time = {}, game.time + 10
    game.gossipActive = {}
    game.gossipAvailable = { { questID = 21 } }
    switch(game, "accept", false)
    game.fire("GOSSIP_SHOW")
    is(#game.calls, 0, "a quest on offer (even with accepting off): the option is not picked")

    game.gossipAvailable = {}
    switch(game, "accept", false); switch(game, "turnIn", false)
    game.fire("GOSSIP_SHOW")
    is(calls(game), "gossip-option 3", "with accepting and handing in off, the gossip switch still acts")
    game.calls, game.time = {}, game.time + 10
    switch(game, "gossip", false)
    game.fire("GOSSIP_SHOW")
    is(#game.calls, 0, "with the gossip switch off, nothing")
    switch(game, "gossip", true)
    game.npc, game.shift = "npc9", true
    game.fire("GOSSIP_SHOW")
    is(#game.calls, 0, "with Shift held, nothing")

    check(Q.gossipOption({ option() }, false) ~= nil, "gossipOption: a lone available option")
    is(Q.gossipOption({ option({ status = nil }) }, false) ~= nil, true, "gossipOption: no status given is taken as available")
    is(Q.gossipOption({}, false), nil, "gossipOption: no options")
    is(Q.gossipOption(nil, false), nil, "gossipOption: no answer from the game")
    is(Q.gossipOption({ option({ orderIndex = "x" }) }, false), nil, "gossipOption: no index to select it by")
end

do -- Shift at the mailbox leaves the visit to the player
    local game, _, A = bootShared()
    game.bags[0] = { n = 4 }
    game.mails = { { sender = "AH", subject = "Sold", money = 200 } }
    game.shift = true
    game.fire("MAIL_SHOW")
    check(not A.Mail.running(), "Shift as the mailbox opens: no run")
    is(#game.calls, 0, "...and nothing is taken")
    game.shift = false
    game.fire("MAIL_SHOW")
    check(A.Mail.running(), "without Shift the run starts")
    switch(game, "mail", false)
    game.fire("MAIL_CLOSED"); game.fire("MAIL_SHOW")
    check(not A.Mail.running(), "with the mail switch off: no run")
end

--------------------------------------------------------------------------------
-- Loot
--------------------------------------------------------------------------------

do -- the pure choice of slots
    local _, _, A = bootShared()
    local L = A.Loot
    local slots = { { quality = 1 }, { quality = 4, locked = true }, { quality = 0, isCoin = true }, { quality = 3 } }
    is(table.concat(L.slotsToTake(slots, false, 2), ","), "4,3,1", "every slot not held, last first")
    is(table.concat(L.slotsToTake(slots, true, 2), ","), "3,1", "master loot: coin and what is under the threshold")
    is(table.concat(L.slotsToTake(slots, true, 5), ","), "4,3,1", "... a higher threshold takes more")
    is(#L.slotsToTake({}, false, 2), 0, "an empty window: nothing")
end

-- A loot window with three slots. The game fires LOOT_READY (autoLoot) and then LOOT_OPENED (autoLoot, isFromItem).
local function looting()
    local game, env, A = bootShared()
    game.loot = { { quality = 1 }, { quality = 2 }, { isCoin = true, quality = 0 } }
    local function open(autoloot)
        game.fire("LOOT_READY", autoloot)
        game.fire("LOOT_OPENED", autoloot, false)
    end
    return game, env, A, open
end

do -- one sweep takes everything, last first, and the empty window is closed at once
    local game, _, A, open = looting()
    open(true)
    is(calls(game), "loot 3;loot 2;loot 1;close", "every slot asked for at once, last first, then closed")
    check(not A.Loot.running(), "nothing left to wait for")
end

do -- the game's loot key (or the game not auto looting) leaves the window to the player
    local game, _, _, open = looting()
    open(false)
    is(#game.calls, 0, "LOOT_READY says it is not auto loot: nothing")
    game.cvars.autoLootDefault = "0" -- (the player turned the game's Auto Loot off since)
    open(nil)
    is(#game.calls, 0, "no word from the event, Auto Loot off: nothing")
    game.cvars = { autoLootDefault = "1" }
    game.lootKey = true
    open(nil)
    is(#game.calls, 0, "Auto Loot on, the loot key held: nothing")
    game.lootKey = false
    switch(game, "loot", false)
    game.calls = {}
    open(true)
    is(#game.calls, 0, "the switch off: nothing")
end

do -- a slot the server still holds is asked for again, and the run ends when the window is empty
    local game, _, A, open = looting()
    game.loot[2].locked = true
    open(true)
    is(calls(game), "loot 3;loot 1", "the held slot is not asked for yet")
    check(A.Loot.running(), "the run waits for it")
    game.loot[1].locked = false
    frame(game, 0.02)
    is(#game.calls, 2, "not again before the retry time")
    frame(game, 0.04)
    is(calls(game), "loot 3;loot 1;loot 1;close", "asked again once it is free; empty: closed")
    check(not A.Loot.running(), "the run is over")
end

do -- a slot taken (LOOT_SLOT_CLEARED) counts as progress; nothing taken for a while ends the run, window left open
    local game, _, A, open = looting()
    game.loot = { { quality = 1, stuck = true }, { quality = 1, takes = 2 } }
    open(true)
    frame(game, 0.3)
    game.loot[2] = nil
    game.fire("LOOT_SLOT_CLEARED", 2)
    frame(game, 0.3)
    check(A.Loot.running(), "progress resets the wait")
    frame(game, 0.3)
    check(not A.Loot.running(), "nothing taken for half a second: the run ends")
    check(not calls(game):find("close", 1, true), "... and the window stays for the player (bags full, say)")
    local before = #game.calls
    frame(game, 0.1)
    is(#game.calls, before, "no more asks after it ends")
end

do -- the last slot cleared closes the window at once; LOOT_CLOSED ends a run
    local game, _, A, open = looting()
    game.loot = { { quality = 1, takes = 2 } }
    open(true)
    game.loot = {}
    game.fire("LOOT_SLOT_CLEARED", 1)
    is(calls(game), "loot 1;close", "the last slot taken: closed at once")
    game.fire("LOOT_CLOSED")
    game.calls, game.loot = {}, { { quality = 1, stuck = true } }
    open(true)
    game.fire("LOOT_CLOSED")
    check(not A.Loot.running(), "LOOT_CLOSED ends the run")
    game.fire("LOOT_READY", true)
    game.fire("LOOT_READY", true)
    is(calls(game), "loot 1;loot 1", "a second LOOT_READY during a run does not start another")
end

do -- master loot: what is over the threshold is left
    local game, _, _, open = looting()
    game.lootMethod, game.threshold = 2, 2
    game.loot = { { quality = 1 }, { quality = 4 } }
    open(true)
    is(calls(game), "loot 1", "master loot: the epic is left for the master looter")
end

do -- the game's auto loot settings: on and fastest while the switch is on, put back when it goes off
    local first, firstEnv = bootShared({ cvars = { autoLootDefault = "0", autoLootRate = "150" } })
    is(first.cvars.autoLootDefault, "1", "at login: Auto Loot on")
    is(first.cvars.autoLootRate, "0", "its rate 0")
    local game, _, A = bootShared({ cvars = first.cvars, saved = firstEnv.AutomatonDB, char = firstEnv.AutomatonCharDB }) -- (a /reload: login again)
    is(A.account().lootSaved.autoLootDefault, "0", "the earlier Auto Loot is kept once, for the account (as the game keeps it)")
    is(A.character().lootRateSaved, "150", "... the earlier rate for the character (as the game keeps it), not overwritten by ours")
    switch(game, "loot", false)
    check(game.cvars.autoLootDefault == "0" and game.cvars.autoLootRate == "150", "switched off: put back")
    check(A.account().lootSaved == nil and A.character().lootRateSaved == nil, "... and forgotten")
    game.cvars = { autoLootDefault = "1" } -- a client without autoLootRate
    switch(game, "loot", true)
    is(game.cvars.autoLootRate, nil, "a setting the client does not have is not made up")
    game.combat = true
    game.calls = {}
    switch(game, "loot", false)
    is(#game.calls, 0, "in combat the settings wait")
    game.combat = false
    game.fire("PLAYER_REGEN_ENABLED")
    is(game.cvars.autoLootDefault, "1", "... and are put back after it")
end

do -- auto loot across characters: Auto Loot is the account's, its rate each character's
    -- Automaton 0.10 kept both earlier values in AutomatonDB.lootSaved: the rate from there is the one from before
    -- Automaton, for a character whose rate is still the 0 it set
    local saved = { loot = true, lootSaved = { autoLootDefault = "0", autoLootRate = "150" } }
    local old = bootShared({ cvars = { autoLootDefault = "1", autoLootRate = "0" }, saved = saved })
    is(saved.lootSaved.autoLootRate, nil, "a save from 0.10: the rate leaves lootSaved")
    is(saved.lootRateBefore, "150", "... kept as the rate from before Automaton")
    is(saved.lootSaved.autoLootDefault, "0", "... the earlier Auto Loot stays")
    switch(old, "loot", false)
    check(old.cvars.autoLootDefault == "0" and old.cvars.autoLootRate == "150", "switched off: both put back")

    -- two characters of one account: A shares Fast loot (on), B has its own switches with Fast loot off
    local account = { loot = true }
    local cvarsA = { autoLootDefault = "0", autoLootRate = "150" }
    local _, aEnv = bootShared({ cvars = cvarsA, saved = account })
    check(cvarsA.autoLootDefault == "1" and cvarsA.autoLootRate == "0", "A logs in: Auto Loot on, A's rate 0")
    local charB = { own = true, switches = { loot = false } }
    local cvarsB = { autoLootDefault = cvarsA.autoLootDefault, autoLootRate = "100" } -- (Auto Loot is the account's)
    local _, _, B = bootShared({ cvars = cvarsB, saved = aEnv.AutomatonDB, char = charB })
    is(cvarsB.autoLootDefault, "0", "B logs in, its Fast loot off: the account's Auto Loot as it was before")
    is(cvarsB.autoLootRate, "100", "... B's own rate left alone")
    is(B.character().lootRateSaved, nil, "... nothing kept for B")
    local cvarsA2 = { autoLootDefault = cvarsB.autoLootDefault, autoLootRate = cvarsA.autoLootRate }
    local a2 = bootShared({ cvars = cvarsA2, saved = account, char = aEnv.AutomatonCharDB })
    check(cvarsA2.autoLootDefault == "1" and cvarsA2.autoLootRate == "0", "A again: on and fastest")
    switch(a2, "loot", false)
    check(cvarsA2.autoLootDefault == "0" and cvarsA2.autoLootRate == "150", "A switched off: A's own rate back, not B's")

    -- a character that kept the 0 from 0.10 (its rate was not put back then), with Fast loot off: put back
    local stale = bootShared({ cvars = { autoLootDefault = "0", autoLootRate = "0" },
        saved = { loot = false, lootRateBefore = "150" } })
    is(stale.cvars.autoLootRate, "150", "a rate of 0 left from 0.10, Fast loot off: the rate from before")
    -- ... only once: a 0 the player (or another addon) sets after that is theirs
    local seen = bootShared({ cvars = { autoLootDefault = "0", autoLootRate = "0" },
        saved = { loot = false, lootRateBefore = "150" }, char = { lootRateSeen = true } })
    is(seen.cvars.autoLootRate, "0", "a 0 set after the first sync is left alone")
    local mine = bootShared({ cvars = { autoLootDefault = "0", autoLootRate = "0" },
        saved = { loot = true, lootRateBefore = "150" }, char = { lootRateSeen = true } })
    switch(mine, "loot", false)
    is(mine.cvars.autoLootRate, "0", "... and is what Fast loot puts back")
end

--------------------------------------------------------------------------------
-- Containers
--------------------------------------------------------------------------------

local function satchel(id, count) return { itemID = id or 500, hasLoot = true, stackCount = count or 1, quality = 1 } end
local function bag(slots) slots.n = 16; return slots end -- (room for the loot: a bag of sixteen slots)

-- A fake game, the player logged in, the container switch as `on` says (on at first).
local function containers(on)
    local game, env, A = bootShared()
    if on == false then switch(game, "containers", false) end
    return game, env, A
end

local function opens(game)
    local n = 0
    for _, c in ipairs(game.calls) do if c:find("^open ") then n = n + 1 end end
    return n
end

do -- the pure decisions
    local _, _, A = bootShared()
    local C = A.Containers
    local state = { gaveUp = { [7] = true }, locked = { [8] = true } }
    check(C.shouldOpen({ itemID = 1, hasLoot = true }, state), "a container with loot is opened")
    check(not C.shouldOpen({ itemID = 1, hasLoot = false }, state), "an item without loot is not")
    check(not C.shouldOpen({ itemID = 1 }, state), "...nor one that does not say")
    check(not C.shouldOpen({ itemID = 1, hasLoot = true, isLocked = true }, state), "a locked item (being moved or opened) is not")
    check(not C.shouldOpen({ hasLoot = true }, state), "an item whose id is not known is not")
    check(not C.shouldOpen(nil, state), "an empty slot is not")
    check(not C.shouldOpen({ itemID = 7, hasLoot = true }, state), "one given up on this session is not")
    check(not C.shouldOpen({ itemID = 8, hasLoot = true }, state), "a box whose tooltip said Locked is not")

    check(C.busy({}) == nil, "nothing going on: not busy")
    for _, name in ipairs(C.WINDOWS) do
        check(C.busy({ window = name }) ~= nil, "busy with " .. name .. " open")
    end
    for _, what in ipairs({ "mail", "combat", "casting", "targeting", "looting", "cursor", "dead", "full" }) do
        check(C.busy({ [what] = true }) ~= nil, "busy: " .. what)
    end
    for _, name in ipairs({ "MerchantFrame", "MailFrame", "BankFrame", "GuildBankFrame", "TradeFrame", "AuctionFrame", "AuctionHouseFrame" }) do
        local listed = false
        for _, w in ipairs(C.WINDOWS) do if w == name then listed = true end end
        check(listed, name .. " is one of the windows that hold the opening")
    end

    local entries = { { key = "0:1:5" }, { key = "0:2:6" } }
    is(C.pick(entries, {}, 100), entries[1], "pick: the first")
    is(C.pick(entries, { ["0:1:5"] = 98 }, 100), entries[2], "pick: one tried in the window is skipped")
    is(C.pick(entries, { ["0:1:5"] = 95 }, 100), entries[1], "pick: ...and tried again once the window is over")
    is(C.pick(entries, { ["0:1:5"] = 99, ["0:2:6"] = 99 }, 100), nil, "pick: none when all were just tried")

    local function fresh() return { fails = {}, gaveUp = {}, tried = { k = 1 }, pending = { key = "k", itemID = 5, count = 2, at = 100 } } end
    local s = fresh()
    is(C.settle(s, nil, 101), "opened", "settle: the slot is empty, it opened")
    check(s.pending == nil and s.tried.k == nil, "...the try is over, and the slot need not wait")
    s = fresh()
    is(C.settle(s, { itemID = 5, stackCount = 1 }, 101), "opened", "settle: one fewer in the stack, it opened")
    s = fresh()
    is(C.settle(s, { itemID = 5, stackCount = 2, isLocked = true }, 101), "wait", "settle: still locked, being opened: wait")
    check(s.pending ~= nil, "...the try is still pending")
    is(C.settle(s, { itemID = 5, stackCount = 2, isLocked = true }, 106), "failed", "settle: locked for longer than the window: failed")
    s = fresh()
    is(C.settle(s, { itemID = 5, stackCount = 2 }, 101), "failed", "settle: the same as before: failed")
    is(s.fails[5], 1, "...one failure counted")
    check(s.gaveUp[5] == nil, "...not given up yet")
    s.fails[5] = 2
    s.pending = { key = "k", itemID = 5, count = 2, at = 100 }
    C.settle(s, { itemID = 5, stackCount = 2 }, 101)
    check(s.gaveUp[5], "settle: the third failure gives up on the item")

    local words = { "Locked" }
    check(C.saysLocked({ "Heavy Junkbox", "Locked", "Requires Lockpicking (75)" }, words), "a tooltip with a Locked line says locked")
    check(not C.saysLocked({ "Locked Chest of Things", "Requires Lockpicking (75)" }, words), "Locked in a name, or another line, does not")
    check(not C.saysLocked({ "Small Brown Pouch" }, words), "a satchel is not locked")
end

do -- with the setting off nothing is opened; it is on on a fresh install
    local game, _, A = containers(false)
    check(A.DEFAULTS.containers == true, "opening containers is on by default")
    game.bags[0] = bag { satchel() }
    game.fire("BAG_UPDATE_DELAYED")
    is(opens(game), 0, "setting off: no pass")
    is(game.uses or 0, 0, "setting off: nothing used")
end

do -- before login nothing; the first bag update after it opens
    local game = bootShared({ login = false })
    game.bags[0] = bag { satchel() }
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "before login: nothing")
    game.fire("PLAYER_LOGIN")
    local opened = {}
    for _, c in ipairs(game.calls) do if c:find("^open ") then opened[#opened + 1] = c end end
    is(table.concat(opened, ";"), "open 0 1", "at login, with the bags seen: the container is opened")
end

do -- one container per pass, the next with the next bag update
    local game = containers()
    game.bags[0] = bag { satchel(500), { itemID = 9, quality = 1 }, satchel(501) }
    game.fire("BAG_UPDATE_DELAYED")
    is(calls(game), "open 0 1", "one container per pass")
    game.fire("BAG_UPDATE_DELAYED")
    is(calls(game), "open 0 1;open 0 3", "the next with the next bag update")
    game.fire("BAG_UPDATE_DELAYED")
    is(opens(game), 2, "nothing else: the plain item is left")
    check(game.bags[0][2] ~= nil, "...and still there")
end

do -- four of the same kind in four slots, and a stack of five: all opened
    local game = containers()
    game.bags[0] = bag { satchel(), satchel(), satchel(), satchel(), satchel(600, 5) }
    for _ = 1, 12 do game.fire("BAG_UPDATE_DELAYED") end
    is(opens(game), 9, "four alike in four slots and a stack of five: nine opened")
    is(#game.calls, 9, "...nothing more")
    local left = 0
    for slot = 1, 5 do if game.bags[0][slot] then left = left + 1 end end
    is(left, 0, "...the bags are empty of them")
end

do -- a container that does not open: tried again after the window, given up after three tries
    local game = containers()
    game.refuse = true
    game.bags[0] = bag { satchel(700) }
    game.fire("BAG_UPDATE_DELAYED")
    is(opens(game), 1, "tried once")
    game.fire("BAG_UPDATE_DELAYED")
    is(opens(game), 1, "not again inside the window")
    game.time = game.time + 5
    game.fire("BAG_UPDATE_DELAYED")
    is(opens(game), 2, "tried again after the window")
    game.time = game.time + 5
    timers(game) -- (no bag event: the try's own timer looks again)
    is(opens(game), 3, "the try's timer tries it again when no bag event comes")
    game.time = game.time + 5
    timers(game)
    game.fire("BAG_UPDATE_DELAYED")
    game.time = game.time + 60
    game.fire("BAG_UPDATE_DELAYED"); timers(game); game.fire("BAG_UPDATE_DELAYED")
    is(opens(game), 3, "after three tries that changed nothing it is left alone")
    game.refuse = false
    game.bags[0][2] = satchel(701)
    game.fire("BAG_UPDATE_DELAYED")
    is(calls(game):match("open 0 2") ~= nil, true, "...other containers still open")
end

do -- the windows that would take the item: no use of the item at all
    for _, name in ipairs({ "MerchantFrame", "MailFrame", "BankFrame", "GuildBankFrame", "TradeFrame", "AuctionFrame", "AuctionHouseFrame" }) do
        local game, env = containers()
        game.bags[0] = bag { satchel() }
        env[name] = { IsShown = function() return true end }
        game.fire("BAG_UPDATE_DELAYED")
        is(game.uses or 0, 0, name .. " open: the item is not used")
        env[name] = { IsShown = function() return false end }
        game.fire("BAG_UPDATE_DELAYED")
        is(calls(game), "open 0 1", name .. " closed: opened")
    end
    local game, env = containers()
    game.bags[0] = bag { satchel() }
    env.MerchantFrame = { IsShown = function() error("no") end }
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "a window that cannot answer counts as open")
end

do -- the game's own open and close events count, though a bag or bank addon has hidden Blizzard's frame
    for _, w in ipairs({
        { "bank", "BANKFRAME_OPENED", "BANKFRAME_CLOSED" },
        { "guild bank", "GUILDBANKFRAME_OPENED", "GUILDBANKFRAME_CLOSED" },
        { "trade", "TRADE_SHOW", "TRADE_CLOSED" },
        { "auction house", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED" },
        { "vendor", "MERCHANT_SHOW", "MERCHANT_CLOSED" },
        -- (no mail run to hold it: the mailbox window alone must)
        { "mailbox, a Shift visit", "MAIL_SHOW", "MAIL_CLOSED", shift = true },
        { "mailbox, the mail switch off", "MAIL_SHOW", "MAIL_CLOSED", mailOff = true },
        { "interaction 8 (a banker)", "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", kind = 8 },
    }) do
        local name = w[1]
        local game, env = containers()
        game.bags[0] = bag { satchel() }
        env.BankFrame = { IsShown = function() return false end } -- (hidden by an addon)
        if w.mailOff then switch(game, "mail", false) end
        game.shift = w.shift
        game.fire(w[2], w.kind)
        game.shift = nil
        game.fire("BAG_UPDATE_DELAYED")
        is(game.uses or 0, 0, name .. " opened (by the game's event, frame hidden): the item is not used")
        if w.kind then
            game.fire(w[3], w.kind + 1)
            game.fire("BAG_UPDATE_DELAYED")
            is(game.uses or 0, 0, name .. ": another kind of window closing does not count")
        end
        game.fire(w[3], w.kind)
        game.fire("BAG_UPDATE_DELAYED")
        is(calls(game), "open 0 1", name .. " closed: opened")
    end
end

do -- a vendor open: no container is opened (using it would sell it)
    local game, env = containers()
    game.bags[0] = bag { satchel() }
    env.MerchantFrame = { IsShown = function() return true end }
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "at a vendor the container stays")
end

do -- Automaton's own mail run holds it too. (Called on Mail itself: by events, MAIL_SHOW marks the mailbox open as
   -- well, and that alone holds it.)
    local game, env, A = containers()
    game.bags[0] = bag { satchel() }
    local before = game.uses
    game.mails = { { sender = "Auction House", subject = "x", money = 5 } }
    env.TakeInboxMoney = function() end -- (the mail stays: the run goes on)
    A.Mail.start()
    check(A.Mail.running(), "a mail run is running")
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses, before, "a mail run running: no container opened")
end

do -- combat, casting, channeling, a spell waiting for its target, the cursor, dead
    for _, what in ipairs({ "combat", "casting", "channeling", "targeting", "cursor", "dead" }) do
        local game = containers()
        game.bags[0] = bag { satchel() }
        game[what] = what == "casting" and "Frostbolt" or true
        game.fire("BAG_UPDATE_DELAYED")
        is(game.uses or 0, 0, what .. ": nothing opened")
        game[what] = nil
        game.fire("BAG_UPDATE_DELAYED")
        is(calls(game), "open 0 1", what .. " over: opened")
    end
end

do -- full bags: nothing opened (the loot would have nowhere to go), until a slot is free
    local game = containers()
    game.bags[0] = { satchel(), { itemID = 9, quality = 1 } }
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "bags full: nothing opened")
    game.bags[0].n = 3
    game.fire("BAG_UPDATE_DELAYED")
    is(calls(game), "open 0 1", "a slot free: opened")
end

do -- a loot window waits for the player: nothing until it closes, then a pass
    local game = containers()
    game.bags[0] = bag { satchel(), satchel(501) }
    game.fire("LOOT_OPENED", false, false)
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "a loot window open: nothing opened")
    game.fire("LOOT_CLOSED")
    is(game.uses or 0, 0, "...not at once when it closes")
    timers(game)
    is(calls(game), "open 0 1", "...but once the bags have settled")
    game.fire("LOOT_OPENED", false, false); game.fire("LOOT_CLOSED")
    game.fire("BAG_UPDATE_DELAYED") -- (the bag update came first: the timer has nothing left to do)
    timers(game)
    is(opens(game), 2, "a pass after the close, once: one more opened")
end

do -- locked boxes: never opened, and the answer is kept for the session
    local game = containers()
    local box = satchel(800); box.lockbox = true
    game.bags[0] = bag { box }
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "a box that says Locked is not opened")
    box.lockbox = nil -- (picked: still the same kind of box, still left)
    local reads = game.tooltips
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "the kind stays left for the session")
    is(game.tooltips, reads, "...without reading its tooltip again")
end

do -- the game's own word for Locked
    local game, env = containers()
    env.LOCKED = "Verschlossen"
    env.C_TooltipInfo.GetBagItem = function() return { lines = { { leftText = "Schwere Kiste" }, { leftText = "Verschlossen" } } } end
    game.bags[0] = bag { satchel() }
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "the game's own LOCKED string is read")
end

do -- an early form of the tooltip data (the text in args)
    local game, env = containers()
    env.C_TooltipInfo.GetBagItem = function()
        return { lines = { { args = { { field = "leftText", stringVal = "Box" } } }, { args = { { field = "leftText", stringVal = "Locked" } } } } }
    end
    game.bags[0] = bag { satchel() }
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "Locked in the args is read too")
end

do -- the tooltip cannot be read: the container is left, and not taken to be locked
    local game, env = containers()
    game.noTooltip = true
    game.bags[0] = bag { satchel() }
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "no tooltip (yet): not opened")
    game.noTooltip = nil
    game.fire("BAG_UPDATE_DELAYED")
    is(calls(game), "open 0 1", "...opened once it can be read")
    game.calls = {}
    env.C_TooltipInfo = nil
    game.bags[0] = bag { satchel() }
    game.fire("BAG_UPDATE_DELAYED")
    is(#game.calls, 0, "no C_TooltipInfo and no tooltip frame: nothing opened")
end

do -- the bank's bags are never looked at
    local game, env = containers()
    env.NUM_BAG_SLOTS = 1
    game.bags[-1] = bag { satchel() }
    game.bags[1] = bag {}
    game.bags[5] = bag { satchel() }
    game.fire("BAG_UPDATE_DELAYED")
    is(game.uses or 0, 0, "containers in the bank's bags are left")
end

do -- a client without the functions: nothing breaks
    local game, env = containers()
    for _, name in ipairs({ "InCombatLockdown", "UnitCastingInfo", "UnitChannelInfo", "SpellIsTargeting", "CursorHasItem", "UnitIsDeadOrGhost" }) do
        env[name] = false
    end
    game.bags[0] = bag { satchel() }
    game.fire("BAG_UPDATE_DELAYED")
    is(calls(game), "open 0 1", "missing state functions: still opens")
    local game2, env2 = containers()
    env2.C_Container = {}
    game2.bags[0] = bag { satchel() }
    game2.fire("BAG_UPDATE_DELAYED")
    is(#game2.calls, 0, "no container functions: no calls, no errors")
    is(#game.printed + #game2.printed, 0, "nothing is said in chat")
end

do -- stuck mail skipped by identity (not shifting index): no repeat retries and new arrivals at lower indices are collected
    local game, env = bootShared()
    game.bags[0] = { n = 10 }
    game.mails = {
        { sender = "AH", subject = "Auction successful 1", money = 100, daysLeft = 29.1 },
        { sender = "AH", subject = "Auction successful 2", money = 200, daysLeft = 29.2 },
        { sender = "AH", subject = "Stuck", money = 50, daysLeft = 29.3 },
    }
    local origServe = game.serve
    function game.serve(kind, i, n)
        if game.mails[i] and game.mails[i].subject == "Stuck" then return end
        origServe(kind, i, n)
    end
    game.fire("MAIL_SHOW")
    mailbox(game, 15)
    local stuckPrints = 0
    for _, line in ipairs(game.printed) do
        if line:find("could not take from \"Stuck\"", 1, true) then stuckPrints = stuckPrints + 1 end
    end
    is(stuckPrints, 1, "a stuck mail shifted down by deleted earlier mails is reported once")
    is(game.money, 1300, "both non-stuck AH mails were collected")
    -- new AH mails arrive while the mailbox is still open, landing at indices previously occupied
    table.insert(game.mails, 1, { sender = "AH", subject = "New 1", money = 500, daysLeft = 29.9 })
    table.insert(game.mails, 2, { sender = "AH", subject = "New 2", money = 600, daysLeft = 29.8 })
    game.changed = true
    mailbox(game, 5)
    is(game.money, 2400, "newly arrived mails at indices of prior skipped mails are collected")
    is(#game.mails, 1, "...leaving only the stuck mail")
    -- lazy GetInboxItem scan: 20 single-item AH mails do not scan N^2*16 slots
    local game2, env2 = bootShared()
    game2.bags[0] = { n = 30 }
    local itemReads = 0
    local origGetItem = env2.GetInboxItem
    env2.GetInboxItem = function(i, n) itemReads = itemReads + 1; return origGetItem(i, n) end
    for i = 1, 20 do game2.mails[i] = { sender = "AH", subject = "Won " .. i, money = 0, slots = { 200 + i }, daysLeft = 29 + i * 0.01 } end
    game2.fire("MAIL_SHOW")
    mailbox(game2, 8)
    is(#game2.mails, 0, "20 single-item AH mails all collected")
    check(itemReads <= 40, "lazy GetInboxItem scan stays O(N), not O(N^2*16) (got " .. itemReads .. " calls)")
    -- ensure Automaton.call preserves embedded nils with zero table packing
    env.multiNil = function() return 1, nil, 3 end
    local _, _, A = bootShared()
    A.api("multiNil")
    local a, b, c = A.call("tonumber", "42")
    check(a == 42 and b == nil and c == nil, "Automaton.call returns cleanly")
end

do -- sparse loot window: cleared slots returning nil GetLootSlotInfo are not re-looted and empty window closes
    local game, env, A = bootShared()
    local slots = {
        [1] = { quality = 1, cleared = false },
        [2] = { quality = 1, stuck = true, cleared = false },
    }
    local asks = { [1] = 0, [2] = 0 }
    env.GetNumLootItems = function() return 2 end -- WoW keeps highest index even after slot 1 clears
    env.GetLootSlotInfo = function(i)
        local s = slots[i]
        if not s or s.cleared then return nil end
        return "icon", "item", 1, nil, s.quality, false, false, nil, true, false
    end
    env.LootSlot = function(i)
        asks[i] = asks[i] + 1
        if slots[i] and not slots[i].stuck then slots[i].cleared = true end
    end
    local closed = 0
    env.CloseLoot = function() closed = closed + 1 end
    game.fire("LOOT_READY", true)
    frame(game, 0.06)
    frame(game, 0.06)
    is(asks[1], 1, "a cleared loot slot returning nil is not asked for again")
    check(A.Loot.running(), "still waiting on the remaining occupied slot")
    slots[2].stuck = false
    frame(game, 0.06)
    is(closed, 1, "window closes once all slots return nil even if GetNumLootItems stays non-zero")
    check(not A.Loot.running(), "...and the loot run ends")
end

do -- containers: combat short-circuits before freeSlots, and opening N satchels reads O(N) tooltips
    local game, env = containers()
    local freeChecks = 0
    local origFree = env.C_Container.GetContainerNumFreeSlots
    env.C_Container.GetContainerNumFreeSlots = function(b) freeChecks = freeChecks + 1; return origFree(b) end
    game.combat = true
    game.bags[0] = bag { satchel(500), satchel(501), satchel(502) }
    game.fire("BAG_UPDATE_DELAYED")
    is(freeChecks, 0, "combat BAG_UPDATE_DELAYED short-circuits without scanning free bag slots")
    game.combat = false
    game.bags[0] = { n = 16 }
    for i = 1, 10 do game.bags[0][i] = satchel(500 + i) end
    for _ = 1, 10 do game.fire("BAG_UPDATE_DELAYED") end
    is(opens(game), 10, "all 10 satchels opened")
    is(game.tooltips, 10, "lazy candidate selection reads 10 tooltips for 10 satchels (not O(N^2))")
end

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
