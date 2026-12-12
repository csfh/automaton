-- Settings: Automaton's page in the game's own Settings (Options > AddOns): first whether this character has its own
-- switches, then a switch per chore, all on at first but Repair with guild funds.
--
--   Automaton.registerSettings()   adds the page (at ADDON_LOADED: Events.lua; the switches read Automaton.db())

local _, Automaton = ...

local SWITCHES = {
    { key = "accept", label = "Accept quests",
      tip = "Opens and accepts the quests an NPC offers. Hold Shift as you talk to the NPC to do it yourself." },
    { key = "turnIn", label = "Hand in quests",
      tip = "Hands in finished quests. Never one with a reward to choose, one that costs gold, or a repeatable one." },
    { key = "gossip", label = "Pick the only chat option",
      tip = "When an NPC has no quests to accept or hand in and one chat option, picks it. Never answers a confirmation." },
    { key = "mail", label = "Take mail",
      tip = "Takes the gold and items of every mail at a mailbox, as fast as the game allows. Nothing is deleted " ..
          "(emptied auction mail goes by itself), cash on delivery is never paid, and mail from a GM is left for you. " ..
          "Hold Shift as you open the mailbox to do it yourself." },
    { key = "containers", label = "Open containers",
      tip = "Opens satchels, clams and other containers in your bags, one at a time. Never a locked box, and never " ..
          "while a vendor, mailbox, bank, trade or auction house is open." },
    { key = "loot", label = "Fast loot",
      tip = "Loots everything at once, as fast as the game allows, and closes the window when it is empty. Turns on " ..
          "the game's Auto Loot; switching this off puts your earlier setting back. Hold your loot key (Shift) to " ..
          "loot by hand.",
      changed = function() Automaton.Loot.sync() end },
    { key = "junk", label = "Sell junk",
      tip = "Sells your junk (grey items) when you open a vendor, with the game's own Sell All Junk, and says how much " ..
          "it made. Hold Shift as you open the vendor to do it yourself." },
    { key = "repair", label = "Repair",
      tip = "Repairs everything with your own gold when you open a vendor who repairs, after the junk is sold. If you " ..
          "are short, it says so when you close the vendor. Hold Shift as you open the vendor to do it yourself." },
    { key = "guildRepair", label = "Repair with guild funds",
      tip = "With Repair on: repairs from the guild bank instead of your own gold, when your guild lets you and its money (and what " ..
          "you may still withdraw today) covers the whole cost; otherwise your own gold. The guild bank's money may " ..
          "only be known once you have opened the guild bank this session." },
    { key = "ranks", label = "Update spell ranks",
      tip = "When you train a higher rank of a spell, puts it on your action bars in place of the rank you use. A " ..
          "lower rank you keep on another button on purpose stays. Never in combat: it waits for combat to end." },
}

-- The first switch on the page: this character's own switches, or the ones every character shares (Automaton.lua).
local OWN = { label = "Settings for this character only",
    tip = "On: the switches below are this character's own, and changing them leaves your other characters alone. " ..
        "They start as a copy of the shared ones. Off: this character uses the shared switches again (its own are " ..
        "kept for the next time you turn this on)." }

local registered = false
local category -- the page, once registered
local shown = {} -- the switches' settings, to show the other set when this character's settings change

function Automaton.registerSettings()
    if registered or not (Settings and Settings.RegisterVerticalLayoutCategory) then return end
    registered = true
    category = Settings.RegisterVerticalLayoutCategory("Automaton")
    -- (no default: the page's Defaults button skips a setting without one, so it resets the switches in force and never
    -- changes which set is in force, or it could turn this off partway and reset the shared switches of every other
    -- character. Never a function as the default (or the name): the game calls it while it builds the setting, outside
    -- its own protection, so the setting comes out tainted, and every later lookup of any setting is tainted with it.
    -- That broke mouse clicks on every action button, as each click reads Lock Action Bars.)
    local own = Settings.RegisterProxySetting(category, "Automaton_perCharacter", Settings.VarType.Boolean, OWN.label,
        nil,
        function() return Automaton.ownSettings() end,
        function(on)
            Automaton.setOwnSettings(on)
            for _, setting in ipairs(shown) do
                if setting.NotifyUpdate then setting:NotifyUpdate() end
            end
            Automaton.Loot.sync() -- (Fast loot may be set the other way in the other set)
        end)
    Settings.CreateCheckbox(category, own, OWN.tip)
    for _, switch in ipairs(SWITCHES) do
        local key = switch.key
        local setting = Settings.RegisterProxySetting(category, "Automaton_" .. key, Settings.VarType.Boolean,
            switch.label, Automaton.DEFAULTS[key],
            function() return Automaton.db()[key] == true end,
            function(on)
                Automaton.db()[key] = on and true or false
                if switch.changed then switch.changed() end
            end)
        Settings.CreateCheckbox(category, setting, switch.tip)
        shown[#shown + 1] = setting
    end
    Settings.RegisterAddOnCategory(category)
end

--------------------------------------------------------------------------------
-- The line in the game's Addon Compartment (the TOC names these three): a click opens this page, hovering says what
-- the addon does (its Notes).
--------------------------------------------------------------------------------

-- The game will not open its Settings for an addon in combat (ShowUIPanel refuses and says an addon was blocked), so a
-- click in combat opens the page once combat ends.
local combatWait
local function openWhenFree(id)
    if not (InCombatLockdown and InCombatLockdown() == true) then return Settings.OpenToCategory(id) end
    if not combatWait then
        combatWait = CreateFrame("Frame")
        combatWait:SetScript("OnEvent", function(self)
            self:UnregisterEvent("PLAYER_REGEN_ENABLED")
            if self.id then Settings.OpenToCategory(self.id) end
        end)
    end
    combatWait.id = id
    combatWait:RegisterEvent("PLAYER_REGEN_ENABLED")
    print("|cff55ff55Automaton|r settings open when combat ends")
end

function Automaton_OnAddonCompartmentClick()
    Automaton.registerSettings() -- (normally done already, at login)
    if category then openWhenFree(category:GetID()) end
end

function Automaton_OnAddonCompartmentEnter(addonName, button)
    local meta = C_AddOns and C_AddOns.GetAddOnMetadata
    GameTooltip:SetOwner(button, "ANCHOR_LEFT")
    GameTooltip:SetText(meta and meta(addonName, "Title") or addonName)
    local notes = meta and meta(addonName, "Notes")
    if notes then GameTooltip:AddLine(notes, 1, 1, 1, true) end
    GameTooltip:Show()
end

function Automaton_OnAddonCompartmentLeave()
    GameTooltip:Hide()
end
