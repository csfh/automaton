-- Merchant: at a vendor, sells the junk in the bags and repairs everything.
--
-- When a vendor's window opens (MERCHANT_SHOW), unless Shift is held (that visit is the player's):
--   1. Sell junk (switch "junk"): the game's own Sell All Junk (C_MerchantFrame.SellAllJunkItems, what the vendor
--      window's button does after its confirmation), when the game offers it here and there is junk. The chat line
--      says how many items went and for how much; that is counted from the bags first (grey items with a sell price,
--      each stack whole), as the items are gone once sold.
--   2. Repair (switch "repair"), if this vendor repairs and anything needs it: RepairAllItems, with the player's own
--      gold, as the window's Repair All button. With the switch "guildRepair" on (off at first: it is the guild's
--      money), from the guild bank instead when the guild lets the player and has enough left for the whole cost.
--      When the gold is short (the junk's money is still on its way), it tries again each time the gold changes
--      (PLAYER_MONEY) while the window is open; once the window closes without a repair it says so, once.
--
-- Pure decision: Merchant.repairWith (guild, own gold, short, or nothing).

local _, Automaton = ...
local Merchant = {}
Automaton.Merchant = Merchant

-- How to pay for a repair costing `cost` copper: "guild", "own", "short" (not enough gold) or nil (nothing to repair,
-- or this vendor does not repair). `guild` is what the guild bank would pay (0 when it may not be used).
function Merchant.repairWith(cost, canRepair, guild, money)
    cost = tonumber(cost) or 0
    if not canRepair or cost <= 0 then return nil end
    if (tonumber(guild) or 0) >= cost then return "guild" end
    if (tonumber(money) or 0) >= cost then return "own" end
    return "short"
end

-- What the guild bank would pay towards a repair now: 0 unless the switch is on and the guild lets the player repair
-- from it; otherwise what the player may still withdraw (-1: no limit), at most what the bank holds.
local function guildFunds()
    if not Automaton.db().guildRepair then return 0 end
    if not (Automaton.call("IsInGuild") and Automaton.call("CanGuildBankRepair")) then return 0 end
    local bank = tonumber(Automaton.call("GetGuildBankMoney")) or 0
    local allowed = tonumber(Automaton.call("GetGuildBankWithdrawMoney")) or 0
    if allowed == -1 then return bank end
    return math.min(allowed, bank)
end

-- The junk in the bags: how many items and what they sell for (an uncounted price is 0).
local function junkInBags()
    local count, value = 0, 0
    local poor = (Enum and Enum.ItemQuality and tonumber(Enum.ItemQuality.Poor)) or 0
    for _, bag in ipairs(Automaton.bags()) do
        for slot = 1, Automaton.numSlots(bag) do
            local info = Automaton.itemInfo(bag, slot)
            if info and info.quality == poor and not info.hasNoValue then
                local stack = tonumber(info.stackCount) or 1
                local price = 0
                if info.itemID then
                    price = tonumber((select(11, Automaton.call("C_Item.GetItemInfo", info.itemID)))) or 0
                end
                count = count + stack
                value = value + price * stack
            end
        end
    end
    return count, value
end

local open = false
local wanted -- the cost of a repair still to make while the window is open, or nil

local function sellJunk()
    if type(Automaton.api("C_MerchantFrame.SellAllJunkItems")) ~= "function" then return end
    if not Automaton.call("C_MerchantFrame.IsSellAllJunkEnabled") then return end
    if (tonumber(Automaton.call("C_MerchantFrame.GetNumJunkItems")) or 0) <= 0 then return end
    local count, value = junkInBags()
    Automaton.call("C_MerchantFrame.SellAllJunkItems")
    if count > 0 then
        Automaton.say(("sold %d junk item%s for %s"):format(count, count == 1 and "" or "s", Automaton.money(value)))
    else
        Automaton.say("sold your junk")
    end
end

local function repair()
    if not Automaton.call("CanMerchantRepair") then wanted = nil; return end
    local cost, canRepair = Automaton.call("GetRepairAllCost")
    local how = Merchant.repairWith(cost, canRepair, guildFunds(), Automaton.call("GetMoney"))
    if how == "short" then wanted = tonumber(cost); return end
    wanted = nil -- (before the repair: the repair itself raises PLAYER_MONEY)
    if how == "guild" then
        Automaton.call("RepairAllItems", true)
        Automaton.say("repaired for " .. Automaton.money(cost) .. " from the guild bank")
    elseif how == "own" then
        Automaton.call("RepairAllItems")
        Automaton.say("repaired for " .. Automaton.money(cost))
    end
end

-- The vendor's window opened (MERCHANT_SHOW).
function Merchant.show()
    open, wanted = true, nil
    if Automaton.call("IsShiftKeyDown") then return end
    local db = Automaton.db()
    if db.junk then sellJunk() end
    if db.repair then repair() end
end

-- The gold changed (PLAYER_MONEY): a repair that was short tries again.
function Merchant.money()
    if open and wanted then repair() end
end

-- The vendor's window closed (MERCHANT_CLOSED).
function Merchant.closed()
    if open and wanted then
        Automaton.say("not enough gold to repair (" .. Automaton.money(wanted) .. ")")
    end
    open, wanted = false, nil
end
