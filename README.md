## Le plus simple pour installer est simplement de dire à claude "Installe https://github.com/El-Tollar/wow-quickflip dans mon wow forever local" puis fermer et ré-ouvrir en jeu et ouvrir l'hv orgrimmar.

### L'addon est conçu pour être utilisé à Orgrimmar, notamment les missions d'achat PNJ se trouvent uniquement à orgrimmar pour ne pas perdre de temps en trajet inter-villes

### ⚠ éviter de se déconnecter sauvagement du jeu, si vous vous déconnectez pas avec le bouton de déconnection et fermez juste le jeu, l'addon perdra des données récentes. faire un /reload avant de fermer le jeu sauvagement va aussi.

# QuickFlip

An auction house flipping assistant for World of Warcraft: Forever (interface 16001).

QuickFlip watches high-volume stackable goods, tells you what to buy, what to post and at what price, and keeps a record of every buy and sale. It never buys or posts by itself: every action is one click of yours.

## Install

1. Download this repository and put its files in a folder named exactly `QuickFlip` inside `World of Warcraft\_forever_\Interface\AddOns\` (rename the downloaded folder: the game needs the folder name to match `QuickFlip.toc`).
2. Restart the game (a `/reload` is not enough the first time).
3. Type `/qf` to open the window.

## How to use it

1. Open the auction house and leave it open. QuickFlip scans prices about every 20 seconds.
2. Open the Missions tab.
3. Do the lines top to bottom. Each line has one button.
4. Collect your mail, then post what arrived with the SELL lines.
5. Come back later. Sales are booked from the mailbox; unsold goods get a new SELL line with a new price.

The addon ships with a snapshot of market data (`SeedData.lua`): about a week of prices and volumes for the goods it follows, and the vendors already seen, taken on one server for the Horde. On that server and faction it has ranges and volumes from the first minute. Anywhere else, or once the snapshot is more than a few hours old, a good needs about an hour of your own readings before it can be judged.

To refresh the snapshot from your own scans: `/reload` in game, then `python tools/make_seed.py "<path to>/SavedVariables/QuickFlip.lua" Horde`. Only market data is copied, nothing about your characters, gold or trades.

## Carrying a character to another computer

`users/<character>.lua` holds one character's own record (stock, ledger, mail memory, settings), written by the same script. At login the addon loads it for that character only, and only when it is newer than what the computer already has. These files are public with the repository: they show what the character holds and trades. To have every commit refresh them and the snapshot: `cp tools/pre-commit .git/hooks/pre-commit`.

## The kinds of line

Each kind has its own colour, shown as a bar at the left of the line. Point at a line in game to see what it is and what its button does.

| Line | What it is |
|---|---|
| SELL (Post / Repost / Exit) | Stock in your bags that should be on the auction house. |
| MAILBOX | A sale to book or unsold goods to take back. |
| VENDOR DEAL | Listed for less than a vendor pays. Buy it, sell it to a vendor. |
| WALL BUY | A few units listed well under the price where most of the stock sits. |
| RANGE BUY | A good in the cheap part of its usual range, with a record of selling back up. |
| NPC RUN | Goods a vendor in your capital sells for less than they fetch on the auction house, offered as one run sized to your gold and bag room. |
| GO | A stop of your vendor run. A button at the vendor buys everything in one click. |

## Tabs

- **Missions**: what to do now.
- **Settings**: every limit and every kind of buy, grouped by feature, with a line of help each.

## Limits you should know

- The game only lets an addon buy or post on a hardware click, so nothing is automatic.
- Prices are only read while the auction house window is open.
- Profit figures count the auction house cut and deposits. A sale booked without its mail is counted at the listed price.
- Vendor runs stay in your capital city. Ammunition is left out by default.

## Optional addons

- **Crafter's Journal**: if installed, QuickFlip reads its vendor list and its saved price scans.
- **TomTom**: used to point at the next vendor of a run.

## Credits

The vendor list in `VendorData.lua` (who sells what, where, and at what price) is generated from the vendor data of the Crafter's Journal addon by Bruno.

## Status

Early version, built and tested by one player on one realm. Expect rough edges; errors are printed in the chat window.
