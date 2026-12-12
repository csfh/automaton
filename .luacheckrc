std = "lua51"
max_line_length = false

-- The addon's own globals: its saved settings (shared, and per character).
globals = {
    "AutomatonDB", "AutomatonCharDB",
    -- its line in the game's Addon Compartment (the TOC names these)
    "Automaton_OnAddonCompartmentClick", "Automaton_OnAddonCompartmentEnter", "Automaton_OnAddonCompartmentLeave",
}

-- The game's API (read only: the addon calls these, it does not replace them).
read_globals = {
    "C_AddOns", "GameTooltip",
    "CreateFrame", "GetTime", "IsShiftKeyDown", "Settings", "InCombatLockdown", "Enum",
    -- loot
    "GetNumLootItems", "GetLootSlotInfo", "LootSlot", "CloseLoot", "GetLootThreshold", "IsModifiedClick",
    "GetCVar", "SetCVar", "C_CVar", "C_PartyInfo",
    -- mail
    "C_Spell", "C_SpellBook", "HasAction", "GetActionInfo", "PlaceAction", "GetCursorInfo", "ClearCursor",
    "C_MerchantFrame", "C_Item", "CanMerchantRepair", "GetRepairAllCost", "RepairAllItems", "IsInGuild",
    "CanGuildBankRepair", "GetGuildBankMoney", "GetGuildBankWithdrawMoney",
    "ERR_INV_FULL", "ERR_MAIL_DATABASE_ERROR", "ERR_ITEM_MAX_COUNT", "GetMoney",
    "GetInboxNumItems", "GetInboxHeaderInfo", "GetInboxItem", "TakeInboxMoney", "TakeInboxItem", "DeleteInboxItem",
    "C_Mail",
    -- namespaces
    "C_Container", "C_Timer", "C_GossipInfo", "C_QuestLog",
}
