# Automaton

A World of Warcraft addon for the Forever client (Interface 16001). It needs no other addon.

Automaton does the chores at the quest giver, the mailbox and in your bags:

- **Accept quests**: opens and accepts the quests an NPC offers, in gossip and quest windows.
- **Hand in quests**: hands in finished quests. Never one with a reward to choose, one that costs gold, or a repeatable
  one (daily, weekly): those are left to you.
- **Pick the only chat option**: when an NPC has no quests to accept or hand in and exactly one chat option, picks it.
  The game itself already goes straight to a lone vendor, trainer or flight master; Automaton never answers a
  confirmation (a cost).
- **Sell junk**: sells your junk (grey items) when you open a vendor, with the game's own Sell All Junk, and says how
  much it made.
- **Repair**: repairs everything at a vendor who repairs, with your own gold, after the junk is sold; if you are short,
  it says so when you close the vendor. **Repair with guild funds** (off at first; with Repair on) pays from the guild bank instead,
  when the guild lets you and it covers the whole cost.
- **Update spell ranks**: when you train a higher rank of a spell, puts it on your action bars in place of the rank
  you use (every button with that rank). A lower rank you keep on another button on purpose stays. Never in combat.
- **Take mail**: takes the gold and items of every mail when a mailbox opens, at the pace of the game's own Open All
  button: a mail's gold, then its items one by one, one command at a time, each sent only once the last one shows.
  Nothing is deleted (the server removes emptied auction mail by itself). Cash on delivery is never paid, mail from a
  GM is left for you, and an item the server refuses (a unique one you have) is left in its mail.
- **Open containers**: opens satchels, clams and other containers in your bags, one at a time. Never a locked box, and
  never while a vendor, mailbox, bank, trade or auction house is open (using the item would sell, send or move it).
- **Fast loot**: loots as fast as the game allows. It asks for every slot at once on `LOOT_READY` (before the loot
  window even opens), asks again every 0.05 s for any the server still holds, and closes the window the moment it is
  empty. It turns on the game's Auto Loot and sets its pace (`autoLootRate`, 150 ms a slot by default) to 0; switching
  it off puts your earlier settings back. Your loot key (Shift) still loots by hand. With master loot only coin and
  items under the threshold are taken; binding on pickup and rolls are never confirmed for you. If nothing can be
  taken for half a second (bags full), the window stays open.

Hold **Shift** as you talk to an NPC or open the mailbox or a vendor to do that visit yourself. Each chore has a switch on
Automaton's page in the game's Settings, under AddOns (its line in the game's Addon Compartment, by the minimap,
opens it); all are on at first but Repair with guild funds. What it did is said in one chat line
("accepted …", "mail: collected …").

The switches are shared by all your characters at first. Turn on **Settings for this character only** at the top of
the page to give one character its own: they start as a copy of the shared ones, and changing them leaves your other
characters alone. Turned off, that character uses the shared switches again (its own are kept for the next time). The
earlier auto loot settings that Fast loot puts back are kept the way the game keeps them: Auto Loot for the account,
its pace for each character.

## Installing

Put `src/` in the game's `Interface/AddOns/` folder under the name `Automaton` (or run `../link.sh automaton`), then
restart the game.

## Tests

Offline, from the repository root: `lua5.1 tools/test_logic.lua` (the decisions and flows) and
`lua5.1 tools/test_load.lua` (the files load, the events, the Settings page). Lint: `luacheck src tools`.

## License

MIT. See [LICENSE](LICENSE). Copyright (c) 2026 Christoffer Hallas.

If you send a pull request or other contribution, you agree to the [CLA](CLA.md).
