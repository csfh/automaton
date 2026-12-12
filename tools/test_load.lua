-- Offline smoke test: every file in Automaton.toc loads into a small stub game, the events a session sends are
-- listened to, and the page in the game's Settings has its eleven switches: Settings for this character only (off at
-- first), then one per chore, all on at first but Repair with guild funds.
--   lua5.1 tools/test_load.lua

local here = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "."
local src = here .. "/../src/"
local passed, failed = 0, 0
local function check(ok, what)
    if ok then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. what) end
end
local function is(got, want, what)
    check(got == want, ("%s: got %s, wanted %s"):format(what, tostring(got), tostring(want)))
end

local files, meta = {}, {}
for line in io.lines(src .. "Automaton.toc") do
    local key, value = line:match("^## ([%w%-]+): (.*)$")
    if key then meta[key] = value end
    if line:match("%.lua%s*$") then files[#files + 1] = line:match("^%s*(.-)%s*$") end
end
is(table.concat(files, ","), "Automaton.lua,Loot.lua,Mail.lua,Quests.lua,Containers.lua,Merchant.lua,Ranks.lua,Settings.lua,Events.lua", "toc order")
is(meta.Dependencies, nil, "no dependency: Automaton stands alone")
is(meta.AddonCompartmentFunc, "Automaton_OnAddonCompartmentClick", "a line in the Addon Compartment (checked in full: wow/tools/check_compartment.lua)")
is(meta.SavedVariables, "AutomatonDB", "its switches are saved")
is(meta.SavedVariablesPerCharacter, "AutomatonCharDB", "... and a character's own, apart")

-- The stub game: frames that keep their events and scripts, and the game's Settings (as Treasure's test has it).
local function boot(saved, char)
    local frames, printed, categories, settings, controls = {}, {}, {}, {}, {}
    local env = setmetatable({}, { __index = _G })
    env._G = env
    env.AutomatonDB = saved
    env.AutomatonCharDB = char
    env.print = function(text) printed[#printed + 1] = text end
    env.CreateFrame = function()
        local f = { events = {}, scripts = {} }
        function f:RegisterEvent(e) self.events[e] = true end
        function f:UnregisterEvent(e) self.events[e] = nil end
        function f:SetScript(name, fn) self.scripts[name] = fn end
        function f:GetScript(name) return self.scripts[name] end
        frames[#frames + 1] = f
        return f
    end
    env.GetTime = function() return 0 end
    env.NUM_BAG_SLOTS = 0
    env.C_Container = { GetContainerNumSlots = function() return 0 end, GetContainerNumFreeSlots = function() return 0 end }
    env.GetInboxNumItems = function() return 0 end
    env.Settings = {
        VarType = { Boolean = "boolean" },
        RegisterVerticalLayoutCategory = function(name)
            local c = { name = name }
            categories[#categories + 1] = c
            return c
        end,
        RegisterProxySetting = function(_, variable, varType, name, default, get, set)
            local s = { variable = variable, varType = varType, name = name, default = default, get = get, set = set,
                notified = 0 }
            function s:NotifyUpdate() self.notified = self.notified + 1 end
            settings[#settings + 1] = s
            return s
        end,
        CreateCheckbox = function(_, setting, tooltip) controls[#controls + 1] = { setting = setting, tooltip = tooltip } end,
        RegisterAddOnCategory = function(c) c.added = true end,
    }
    local ns = {}
    for _, name in ipairs(files) do
        local chunk = assert(loadfile(src .. name))
        setfenv(chunk, env)
        local ok, err = pcall(chunk, "Automaton", ns)
        check(ok, "runs: " .. name .. " " .. tostring(err or ""))
    end
    local events = ns.frame
    local function fire(event, ...) events.scripts.OnEvent(events, event, ...) end
    env.C_CVar = { GetCVar = function() return "0" end, SetCVar = function() end }
    return { env = env, ns = ns, events = events, fire = fire, printed = printed, categories = categories,
        settings = settings, controls = controls, frames = frames }
end

local w = boot(nil)
check(w.events and w.events.scripts.OnEvent, "Events.lua made its frame, and it listens")
for _, event in ipairs({ "ADDON_LOADED", "PLAYER_LOGIN", "GOSSIP_SHOW", "QUEST_GREETING", "QUEST_DETAIL", "QUEST_ACCEPTED",
    "QUEST_PROGRESS", "QUEST_COMPLETE", "MAIL_SHOW", "MAIL_INBOX_UPDATE", "MAIL_FAILED", "UI_ERROR_MESSAGE", "MAIL_CLOSED", "BAG_UPDATE_DELAYED",
    "LOOT_OPENED", "LOOT_CLOSED", "LOOT_READY", "LOOT_SLOT_CLEARED", "PLAYER_REGEN_ENABLED", "MERCHANT_SHOW", "MERCHANT_CLOSED", "PLAYER_MONEY", "LEARNED_SPELL_IN_SKILL_LINE", "SPELLS_CHANGED", "BANKFRAME_OPENED", "TRADE_SHOW" }) do
    check(w.events.events[event], "listens to " .. event)
end
check(not w.events.events.GET_ITEM_INFO_RECEIVED, "nothing left over from the old page")
-- every event any of Automaton's frames listens to once loaded: exactly these, no more, no fewer
local listened = {}
for _, f in ipairs(w.frames) do for event in pairs(f.events) do listened[#listened + 1] = event end end
table.sort(listened)
is(table.concat(listened, ","), "ADDON_LOADED,AUCTION_HOUSE_CLOSED,AUCTION_HOUSE_SHOW,BAG_UPDATE_DELAYED,BANKFRAME_CLOSED," ..
    "BANKFRAME_OPENED,GOSSIP_SHOW,GUILDBANKFRAME_CLOSED,GUILDBANKFRAME_OPENED,LEARNED_SPELL_IN_SKILL_LINE," ..
    "LEARNED_SPELL_IN_TAB,LOOT_CLOSED,LOOT_OPENED,LOOT_READY,LOOT_SLOT_CLEARED,MAIL_CLOSED,MAIL_FAILED,MAIL_INBOX_UPDATE," ..
    "MAIL_SHOW,MERCHANT_CLOSED,MERCHANT_SHOW,PLAYER_INTERACTION_MANAGER_FRAME_HIDE,PLAYER_INTERACTION_MANAGER_FRAME_SHOW," ..
    "PLAYER_LOGIN,PLAYER_MONEY,PLAYER_REGEN_ENABLED,QUEST_ACCEPTED,QUEST_COMPLETE,QUEST_DETAIL,QUEST_GREETING," ..
    "QUEST_PROGRESS,SPELLS_CHANGED,TRADE_CLOSED,TRADE_SHOW,UI_ERROR_MESSAGE",
    "the events listened to, exactly")
is(#w.categories, 0, "nothing is registered before the addon has loaded")

w.fire("ADDON_LOADED", "SomethingElse")
is(#w.categories, 0, "another addon's load does nothing")
w.fire("ADDON_LOADED", "Automaton")
is(#w.categories, 1, "one page in the game's Settings")
check(w.categories[1].name == "Automaton" and w.categories[1].added, "... named Automaton, under AddOns")
is(#w.controls, 11, "eleven switches")
-- (off at first: the guild's money, and a character's own switches)
local OFF = { ["Repair with guild funds"] = true, ["Settings for this character only"] = true }
local labels, keys = {}, {}
for i, s in ipairs(w.settings) do
    labels[i] = s.name
    keys[i] = s.variable
    local on = not OFF[s.name]
    if s.variable == "Automaton_perCharacter" then -- (no default: the page's Defaults button leaves it alone)
        check(s.varType == "boolean" and s.default == nil, s.name .. ": a checkbox, with no default")
    else
        check(s.varType == "boolean" and s.default == on, s.name .. ": a checkbox, " .. (on and "on" or "off") .. " by default")
    end
    is(s.get(), on, s.name .. (on and ": on" or ": off"))
    check(type(w.controls[i].tooltip) == "string" and #w.controls[i].tooltip > 0, s.name .. ": has a tooltip")
end
is(table.concat(labels, ","), "Settings for this character only,Accept quests,Hand in quests,Pick the only chat option,Take mail,Open containers,Fast loot," ..
    "Sell junk,Repair,Repair with guild funds,Update spell ranks",
    "the switches, in order")
is(table.concat(keys, ","),
    "Automaton_perCharacter,Automaton_accept,Automaton_turnIn,Automaton_gossip,Automaton_mail,Automaton_containers,Automaton_loot," ..
    "Automaton_junk,Automaton_repair,Automaton_guildRepair,Automaton_ranks",
    "their variables")

w.settings[4].set(false)
is(w.env.AutomatonDB.gossip, false, "a switch writes its setting")
is(w.settings[4].get(), false, "... and reads it back")

w.fire("PLAYER_LOGIN")
w.fire("GOSSIP_SHOW")
w.fire("MAIL_SHOW"); w.fire("MAIL_CLOSED")
w.fire("MERCHANT_SHOW"); w.fire("PLAYER_MONEY"); w.fire("MERCHANT_CLOSED")
w.fire("BAG_UPDATE_DELAYED")
is(#w.printed, 0, "a quiet session: no errors said in chat")
is(w.env.SLASH_AUTOMATON1, nil, "no slash command")

-- the Fast loot switch: off puts the game's auto loot settings back
local cvars = { autoLootDefault = "0", autoLootRate = "150" }
w.env.C_CVar = { GetCVar = function(n) return cvars[n] end, SetCVar = function(n, v) cvars[n] = tostring(v) end }
w.env.AutomatonDB.lootSaved = nil
w.env.AutomatonCharDB.lootRateSaved = nil
w.ns.Loot.sync()
check(cvars.autoLootDefault == "1" and cvars.autoLootRate == "0", "Fast loot on: Auto Loot on, its rate 0")
w.settings[7].set(false)
check(cvars.autoLootDefault == "0" and cvars.autoLootRate == "150", "switched off on the page: the earlier settings are back")

-- an older save (Automaton 0.4, its own keys) does not switch anything off
local old = boot({ acceptQuests = false, turnInQuests = false, openContainers = false, quiet = true, alwaysSell = {} })
old.fire("ADDON_LOADED", "Automaton")
for _, s in ipairs(old.settings) do
    is(s.get(), not OFF[s.name], "an older save: " .. s.name .. " as at first")
end

-- Settings for this character only: the switches below become this character's, then go back to the shared ones
do
    local shared = { accept = false, loot = true }
    local c = boot(shared, nil) -- (a character from before: nothing saved for it)
    c.fire("ADDON_LOADED", "Automaton")
    local cv = { autoLootDefault = "0", autoLootRate = "150" } -- (the game's auto loot settings, before Automaton)
    c.env.C_CVar = { GetCVar = function(n) return cv[n] end, SetCVar = function(n, v) cv[n] = tostring(v) end }
    local byName = {}
    for _, s in ipairs(c.settings) do byName[s.variable] = s end
    local own, accept = byName.Automaton_perCharacter, byName.Automaton_accept
    is(own.get(), false, "a character from before: the shared switches")
    is(accept.get(), false, "... as they were")

    own.set(true)
    is(c.env.AutomatonCharDB.own, true, "on: saved for this character")
    is(accept.get(), false, "... its switches start as a copy of the shared ones")
    local notified = 0
    for _, s in ipairs(c.settings) do if s ~= own and s.notified == 1 then notified = notified + 1 end end
    is(notified, 10, "... and every switch on the page shows them")

    accept.set(true)
    is(accept.get(), true, "a switch changed now")
    is(c.env.AutomatonCharDB.switches.accept, true, "... is this character's")
    is(shared.accept, false, "... and the shared one is left alone")

    own.set(false)
    is(accept.get(), false, "off: the shared switches again")
    is(c.env.AutomatonCharDB.switches.accept, true, "... this character's own are kept")
    own.set(true)
    is(accept.get(), true, "on again: its own, as it left them")

    local other = boot(shared, nil) -- (another character, the same account)
    other.fire("ADDON_LOADED", "Automaton")
    is(other.settings[1].get(), false, "another character: the shared switches")
    is(other.settings[2].get(), false, "... untouched by the first one's")

    -- Fast loot set the other way in the two sets: switching sets puts the game's auto loot settings right
    own.set(false)
    c.ns.Loot.sync() -- (shared: Fast loot on)
    check(cv.autoLootDefault == "1" and cv.autoLootRate == "0", "shared Fast loot on: Auto Loot on, its rate 0")
    own.set(true)
    byName.Automaton_loot.set(false)
    check(cv.autoLootDefault == "0" and cv.autoLootRate == "150", "this character's Fast loot off: put back")
    own.set(false)
    check(cv.autoLootDefault == "1" and cv.autoLootRate == "0", "back to the shared set (Fast loot on): on again")
    is(shared.loot, true, "... the shared Fast loot was never touched")
end

do -- a save with the flag on but no switches of its own (edited by hand): the shared ones, and the page says so
    local shared = { accept = false }
    local c = boot(shared, { own = true })
    c.fire("ADDON_LOADED", "Automaton")
    is(c.settings[1].get(), false, "own on but no switches: the page shows the shared set")
    is(c.settings[2].get(), false, "... and reads it")
end

-- No setting's default or name is a function: the game calls those while it builds the setting, outside its own
-- protection, and the tainted setting then taints every lookup of a setting (mouse clicks on every action button).
do
    local c = boot({}, { own = true, switches = {} })
    c.fire("ADDON_LOADED", "Automaton")
    for _, s in ipairs(c.settings) do
        check(type(s.default) ~= "function", s.variable .. ": a plain default, not a function")
        check(type(s.name) ~= "function", s.variable .. ": a plain name, not a function")
    end
    is(c.settings[1].default, nil, "this character only: no default, so the Defaults button leaves it alone")
end

-- The page's Defaults button, on a character with its own switches: every setting of the page to its default, in no
-- set order (the game goes through them with pairs). Only this character's switches are reset.
for _, order in ipairs({ "first", "last" }) do
    local shared = { accept = false, junk = false, guildRepair = true }
    local c = boot(shared, { own = true, switches = { accept = false, junk = false, guildRepair = true } })
    c.fire("ADDON_LOADED", "Automaton")
    local list = {}
    for i, s in ipairs(c.settings) do list[i] = s end
    if order == "last" then table.insert(list, table.remove(list, 1)) end
    for _, s in ipairs(list) do
        local default = s.default -- (the game skips a setting with no default)
        if type(default) == "function" then default = default() end
        if default ~= nil and s.get() ~= default then s.set(default) end
    end
    is(c.settings[1].get(), true, "Defaults (own setting " .. order .. "): still this character's own switches")
    local mine = c.env.AutomatonCharDB.switches
    check(mine.accept and mine.junk and not mine.guildRepair, "... its switches are at their defaults")
    check(not shared.accept and not shared.junk and shared.guildRepair, "... the shared ones are left alone")
end

-- The same, on a character that turned this character only on during this session (it loaded with the shared set)
for _, order in ipairs({ "first", "last" }) do
    local shared = { accept = false, junk = false, guildRepair = true }
    local c = boot(shared, nil)
    c.fire("ADDON_LOADED", "Automaton")
    c.settings[1].set(true)
    local list = {}
    for i, s in ipairs(c.settings) do list[i] = s end
    if order == "last" then table.insert(list, table.remove(list, 1)) end
    for _, s in ipairs(list) do
        local default = s.default
        if default ~= nil and s.get() ~= default then s.set(default) end
    end
    is(c.settings[1].get(), true, "Defaults after turning it on (" .. order .. "): still this character's own")
    check(not shared.accept and not shared.junk and shared.guildRepair, "... the shared ones are left alone")
end

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
