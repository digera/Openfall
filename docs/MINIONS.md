# Minions and ore

Every 30 seconds each team gets a free wave of three **lane fodder**, and its crusher makes more whenever it is fed. They walk their lane toward the golden centre, suicide-rush the first enemy player or minion that comes in range, and explode on death. If a friendly tower is missing nodes, they hop onto the **nearest** one and donate a rebuild. A flattened lane tower takes about three waves to stand again. Once the golden tower is down the centre is one team's tower at a time: a wave that reaches a rival's knocks bumps off it, and builds its own once the stump is bare. The first team whose centre tower stands whole wins.

**Ore must be carried home and crushed.** Mined rock lies where it tumbles. Hold `F` to vacuum it into your pack (all kinds, one shared 100-unit cap), take it to the crusher in the back corner of your base, and hold `G` to shoot it into the hopper. The rolls take one rock at a time, and every 10 ore of a colour that goes through sends a minion out of the front on the spot. Dying spills your pack as loose rock that anyone can take. See [TOWERS.md](TOWERS.md#ore-retrieval) for the rocks, the vacuum and the machine.

Pinned in [src/minions.odin](src/minions.odin). Minions are a sidecar pool, not `Character_State`s.

## Spell interaction

Minions deliberately do not count as entities, so **targeted spells** (Call Lightning, Friendly Heal) pass them by — exactly the way they pass pylons. Only **positional** damage finds them: projectiles, splash, and beams.

**Thunderbolt** (and any future chain beam) can both hit and chain to minions. The primary ray damages the nearest hostile in front of the caster — player or minion — and the chain arcs jump to the nearest hostile within range, searching both. A wave between you and your target is genuine cover. Friendly minions never take damage.

## Four wallets

| Ore | Whose rock | What the crusher makes of it |
|---|---|---|
| Ember | Ember pylons | one body for every 10 |
| Tide | Tide pylons | one body for every 10 |
| Verdant | Verdant pylons | one body for every 10 |
| Gold | centre pylon | one lane-holding heavy, from 45 up |

Own ore and enemy ore buy different bodies. Gold is a third spend. Nothing converts between them. The wallet on the HUD is what has been crushed and not yet turned into a body, so a colour rarely shows more than 10.

The brake is the machine, not a timer. The rolls grind `CRUSHER_RATE` (2.5) ore a second, about three seconds for an ordinary rock, whoever is feeding them. A team at its minion cap still gets what it pays for: the new body takes the place of whichever one has stood still longest, once that is over `MINION_IDLE_S` (8 s), so a crowd waiting at the golden tower never stops the machine. Only if all sixteen are busy does a colour wait, once `CRUSHER_OWED_MAX` of it is owed, and the rolls go on with the other colours meanwhile.

## Own ore: more fodder

Every 10 of **your** ore is one more lane fodder, on your own lane. You are buying another body, not a thicker one. The free three (`WAVE_FODDER_BASE`) walk every wave whatever you crush.

## Enemy ore: pushers, triangle aim

Every 10 of a rival's ore summons **one** lane-offensive minion that walks the remaining rival's lane, not the team you just robbed. How many can come at once is down to how fast the rolls turn.

From Verdant (green): spend Ember (red) → the extra body attacks Tide (blue). Tide ore sends one at Ember. Same rotation for the other seat. Steal from one neighbour, hit the other.

## Gold: a heavy that holds your lane

Crushed gold is saved up for **one** heavy at a time: it is built as soon as there is `CRUSHER_HEAVY_GOLD` (45) and the last one is dead, and takes everything saved so far. Its HP scales with that (`HEAVY_GOLD_COST` is the 1.0x mark). It is a bodyguard for the fodder and for the pylons, not a pusher: it sits on the near tower of its own lane and swipes whatever walks into it. It does not explode.

## What drops

Only **standard lane fodder** drop ore, and only their team's ore. That is the renewable trickle: kill their wave, vacuum up their rock.

**Summoned minions drop nothing.** Extra pushers bought with enemy ore, and the gold heavy, are spent force. Killing them is the reward.

Players picking at pylons still knock chunks out of the tower itself. That is not minion loot. It is the pylon shedding.

## Rebuild

Fodder (and only fodder) jump into a damaged friendly tower and call `tower_build`. When two friendly towers are hurt, they take the **nearest** one: chip on the far pylon must not vacuum the wave that should be saving the inner one. A tower is "hurt" below `PYLON_REBUILD_FRAC` (not a 2% graze).

A hop restores two shield nodes. Own ore does not enlarge the hop; it adds a fourth fodder that can hop as well.

Flattening a lane tower does **not** open a super-minion push. It turns that team's next waves into a repair crew for about ninety seconds. The siege is camping the stump.

## Win

Essence does not end the round. There is no clock: the round ends only when one team has raised a whole tower at the centre.

While the golden pylon stands it is only the richest rock. The moment it is gone the centre is a stump every team's wave will hop. Whoever has bumps standing there holds it, and only one team does at a time: a body that reaches a rival's tower knocks two bumps off it instead of laying two, and what is left over once the stump is bare goes into its own. The first team whose tower stands whole (every bump live) wins. There is no draw. Chip damage does not delay the claim. See `docs/TOWERS.md`.
