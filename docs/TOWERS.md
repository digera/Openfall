# Towers

Seven ore towers: the golden one in the centre and a near and far tower in
each lane. Two things describe each of them, and they are kept apart on
purpose.

- **The truth** is a short list of bumps, each with HP. The server owns it.
  Damage, collision, minion rebuild, ore and the win condition all go
  through `src/tower_nodes.odin`, and it is 32 bytes per tower on the wire.
- **The picture** is a small 3D grid the client's GPU bakes from that list
  whenever it changes. It is never sent, never read back, and decides
  nothing. A client that drew it wrong would still collide, mine and score
  correctly.

The rule that ties them together: a bump's size is a function of its HP, the
same function on both sides (`tower_node_radius`). Strike a bump and it
shrinks, on the server's ray and on your screen, from the first strike. Kill
it and it is gone from both.

## What a tower is

- **Bumps (nodes).** 24 / 12 / 12 for gold / near-lane / far-lane. Each has
  a stable `Node_ID`, HP, an alive flag and, on the centre, the team that
  laid it. Identity for damage is the ID. Where it sits is the array index.
- **Spiral.** Position is a function of array index, not HP rank: a
  golden-angle helix, slot 0 on the floor (centre at `node_radius`), the
  last slot at the cap. Damage and death never move a neighbour. Rebuild
  fills the first dead slot.
- **Erosion.** A bump at full HP has radius `node_radius`; at no HP it would
  be `TOWER_ERODE_MIN` (0.60) of that. Linear in between
  (`tower_erode_scale`). The floor is well above zero so the last sliver of
  HP is still something you can see and hit.
- **Core.** A thin cylinder, radius 0.55 m, that only exists as a last stand
  once `TOWER_CORE_EXPOSE_LIVE` (2) or fewer bumps remain. While the shell
  is up there is no core to catch the pick. Derived, not synced.

Hits address the `Node_ID` found at the impact point: the bump whose
(eroded) surface is nearest. After a bite, live nodes re-sort by
`hp DESC, Node_ID ASC` for bookkeeping only. A later bite at the same world
point finds the same bump, or a hole if it died.

## Drawing

The old renderer evaluated the whole bump list at every step of a per-pixel
march: up to 32 steps, each one a loop over 32 slots with a smooth union and
noise, then four more of those for the normal. Up close a tower fills the
screen and that was 25 to 50 ms of GPU a frame. Now:

1. **Bake** (`shaders/vk/tower_bake.comp`). A compute pass writes each
   tower's signed distance into its slot of one `RGBA16F` volume
   (`TOWER_GRID_XY` x `TOWER_GRID_XY` x `TOWER_GRID_Z` = 32 x 32 x 128 cells
   per tower, seven slots side by side, about 7 MB). Red is distance in
   metres, green is bump-versus-core, blue is how chewed the nearest rock
   is. The smooth union that welds bumps into one column and the coarse
   rock grain are in the bake, so they cost nothing per pixel. Grain is
   biased inward: the drawn surface sits at or inside the bump the server
   tests, never out in front of it.
2. **When.** `renderer_bake_towers` compares each tower's bake record with
   the one it last baked and dispatches only for towers that changed. A
   standing tower costs nothing. Re-baking all seven in one frame is about
   0.1 ms on an Arc A770.
3. **March** (`pylon_trace_local` in `shaders/scene.glsl`). A ray that
   reaches a tower's box sphere-traces the baked field: one trilinear fetch
   per step, a secant refine at the surface, four more fetches for the
   normal. Fine grain, veins and glow are added in shading from analytic
   noise (`shaders/vk/ore_noise.glsl`, shared with the bake).

`Tower.shown` is the one client-only softener: each slot's drawn radius
eases toward what its HP says, so a bump laid by a wave swells in and a
killed one is gone in a blink rather than between two frames. Erosion from
a strike tracks within a frame or two.

Measured at 1920x1080 on the A770 with vsync off: 0.7 to 0.9 ms of GPU a
frame in every view, towers on screen or not. The old path was 26 ms at
2.6 m from the golden tower and 48 ms at its foot looking up.

## Mining: the pickaxe

Spells do not touch towers. Rock comes off with the pickaxe
(`src/pickaxe.odin`, ticked by `mining_pick_tick` in `src/mining.odin`):

- **It swings by itself.** Look at rock you may mine, within
  `PICK_REACH_M` (2.6 m) of your eye, and a pick of light comes out of your
  hand orb and swings every `PICK_PERIOD` (0.55 s) for as long as the rock
  stays under the crosshair. There is no button.
- **Spells put it away.** Winding, holding or firing any spell stops the
  swing at once, and it waits `PICK_CAST_QUIET_S` (0.45 s) after the cast
  before it comes back out. Mining is something you stand at the rock and
  commit to, with your spells down.
- **The slam is the strike.** Damage lands at `PICK_SLAM_END` of the stroke,
  on the bump under the crosshair at that moment, found by `Node_ID`
  (`tower_strike`) so a re-sort cannot move it and neighbours are not
  touched. A swing that started on rock finishes even if you look away; the
  head then lands on nothing.
- **Bodies shield the rock.** A hostile player or minion between your eye
  and the face blocks the strike, so a wave that walks in to defend a tower
  does defend it.

Each strike is `PICK_DAMAGE` (28) before toughness: two strikes kill a lane
bump (`NODE_HP` = `MINION_FODDER_HP` = 55), about nine a gold one
(toughness 4.5). Fractional HP counts: a chip must dirty the wire and stamp
a scar, not truncate to zero. A strike on the last-stand core (node 0)
snaps onto the nearest live bump.

The client runs the same stroke clock to draw the swing. Your own is
predicted: the client has the same towers, your view and what you are
casting, so the pick comes out the frame the rock is in reach. Everyone
else's comes from one bit in the entity snapshot (`mining`, flag 64); the
client starts the stroke on its rising edge and runs it at the shared period.
The swing's shape (raise, a cubic slam, the settle, the lunge that carries
the head out to the rock) is Yearning's.

Bots walk in to the face (`BOT_PICK_STAND_M` off the tower's outer radius)
and look at the nearest live bump, favouring low ones; with nobody to fight
they cast nothing and the pick does the work.

**Ore payout is 1:1 with node death.** One node killed yields one rock
carrying that node's full ore (8 team / 18 gold). Chips shrink the bump and
scar its face for immediate feedback, but do not pay ore. Gold toughness
still divides incoming amount.

You cannot mine your own rock: your lane towers, or the centre while your
team holds it (`tower_mineable_by`). A bump a team laid on the centre pays
that team's ore, not gold.

## Collapse

Holes stay until the column is cut. A run of **three or more consecutive
empty slots with live rock still above them** (`TOWER_COLLAPSE_GAP`) is rock
with nothing under it. Trailing empties at the cap do not count.

It hangs for `TOWER_COLLAPSE_DELAY` (0.6 s) and then comes down, every
time. There is no roll. Live nodes pack into the lowest slots; `Node_ID`, HP
and who laid it ride with the node. `live_count` and `intact` do not change.
The tower is shorter and its top is somewhere else, which is the point of
cutting it. One or two missing bumps are a notch and stay a notch.

Minion hops fill the first dead slot. After a collapse that is the new top,
so a wave grows the column back up.

The wire does not grow: a collapse is just HP bytes moving to lower indices.
The client notices a same-count gappy mask becoming packed and starts a
`collapse_t` settle (1 to 0 over 0.9 s): each bump corkscrews from its old
slot to its packed one (`tower_node_display_pos`) and the grid is re-baked
each frame of the settle, so the weld stretches and closes as it drops.

## Ore retrieval

A broken bump comes off as a real rock. It tumbles, rolls and piles up, and it
is worth nothing until it has been through your crusher.

- **Rocks** (`src/ore_chunks.odin`, `src/server/rock_physics.odin`): up to 96
  loose at once, simulated in Box3D on the server only. Blasts throw them
  about, players shove them with their feet, and one left alone for 90 s fades.
  Rocks never merge and are never picked up by walking over them.
- **Vacuum** (`src/vacuum.odin`): hold `F` to pull in rocks from a cone
  `VACUUM_REACH` (5.5 m) ahead. A rock goes in whole or not at all, so one too
  big for the room left stays out. The pick is put away while it runs, and
  winding a spell stops it.
- **Pack:** multi-kind with a shared 100-unit cap (`CARRY_CAPACITY_MAX`), about
  twelve ordinary rocks. It is drawn as the cluster of rocks held in front of
  whoever is carrying it, so everyone can see who is loaded and with what.
  Carrying slows walk and sprint linearly from 100% empty to `CARRY_SPEED_MIN`
  (60%) full, in the shared simulation step.
- **Shooting:** hold `G` to fire rocks down the crosshair, one every
  `SHOOT_INTERVAL` (0.1 s), the ore you have most of first. They can be shot
  anywhere: to a teammate, over a wall, or into the crusher.
- **Crusher** (`src/crusher.odin`, `src/server/rock_crusher.odin`): one in the
  back corner of each base. A rock that lands in the hopper or on the ramp
  behind it is delivered and can no longer be vacuumed. Two rolls take the
  rocks one at a time and minions come out of the front as they do
  ([MINIONS.md](MINIONS.md#four-wallets)). Rocks shot into a rival's crusher
  feed the rival. `CR_*` in `shaders/scene.glsl` must match `CRUSHER_*`.
- **Dying** spills the pack where you fell, for anyone to take.
- **Minions:** lane fodder still drop a rock of their ore (`MINION_ORE_DROP`).

**On the wire.** Rocks travel in their own packet (`Server_Rocks`), 30 a second
beside the snapshot: a bit per slot for which exist, then position, rotation
and size for each, at most 1363 bytes. Clients do no rock physics. They keep a
short history per rock and play it back at the same delay as other players, so
a lost packet is a slightly straighter tumble.

**On screen.** Each rock is a twelve-sided solid the shader traces exactly. The
CPU works out which rocks can show in each of 32x18 screen tiles
(`src/client/render_rocks.odin`), so a pixel only tests the few in its tile.

Bots clear up once a few rocks are lying about, walk home past
`CARRY_DUMP_THRESHOLD`, and shoot from in front of the machine.
`tests/run_rocks.sh` covers all of it without a network or a window.

The carry state is replicated in snapshots as four u8 tenths (4 bytes per
entity) so remotes and spectators see who is hauling what. Respawn clears carry.

## Minion rebuild

One hop restores `TOWER_DONATE_BASE` (2) nodes. Three free fodder over three
waves put back 6, which is half of a 12-node lane tower. Every 10 of its
own ore a team crushes is another body that can hop, not a bigger hop.

## The centre

The golden tower is the richest rock in the arena and belongs to nobody.
When its last bump dies the centre opens, and from then on it is a stump
every team wants its own tower on.

- **One team at a time.** Whoever has bumps standing on the stump holds it
  (`tower_holder`). The whole tower draws in that team's ore. There is never
  a second colour in it.
- **Raze before you build.** A wave body that reaches a centre another team
  holds knocks two of their bumps off the top instead of laying two
  (`tower_hop`). Only what is left over once the stump is bare goes into its
  own team's tower. If Verdant has two bumps up, Ember has to take those two
  down before its first red one appears.
- **Players do the same with a pick.** Rivals can mine the holder's bumps
  for the holder's ore. The holder cannot mine its own.
- **Win.** The first team whose tower stands whole (every bump live,
  `CENTRE_CLAIM_FRAC` = 1) takes the round. Chips do not delay it. There is
  no draw: the tower is one team's or it is not finished.

The HUD's centre bar shows a pip for each bump and names the holder and its
count ("Tide  14 / 24"), and the hint under it tells you whether to defend or to knock it down.

## Wire

One byte per node, 32 bytes per tower, 0 = dead: HP in the low six bits and
the team that laid it in the high two. Alive nodes never pack as 0 HP
(minimum 1) so a sliver does not look dead on the client. Unused slots
on smaller towers are zero. Snapshot still carries at most two dirty towers;
GameState carries all seven. `SNAPSHOT_WORST_BYTES` stays under MTU.

Entity snapshots now include carry state: four u8 tenths (4 bytes per entity).
With 15 entities max that is 60 bytes, and `SNAPSHOT_ENTITY_BYTES` is 44.
Four uncompressed floats would have been 240 bytes and blown the 1400-byte MTU.

The client unpacks HP by array index into the same `Tower` the server
ticks, so prediction collides against the same eroded bumps. None of the
grid is on the wire. `GameState.centre_share` is the holder's fraction of a
whole tower and zero for the other teams.

Erosion changed what a damaged bump collides as, so a client and server
from either side of this change disagree about where a chewed tower's
surface is. `PROTOCOL_VERSION` went to 26 with it so the two cannot be
mixed; deploy them together.

## Damage visualization

Drawing follows collision: a live bump is drawn at the radius its HP gives
it, a dead one is a hole, and the hole stays where you aimed until a
collapse packs the column. On top of the shrink, a chewed bump goes paler
and hotter (the bake's damage channel), and the bite itself leaves a
**scar** on the face (`Tower.wounds`, client visual, four per tower).

Lane light, apron dust, and the HUD use **mass** (`sum(hp) / sum(max_hp)`),
not `intact`. `intact` is still `live_count / max_count` for the win and
minion rebuild. Lighting and the percent readout therefore move on the
first chip, not the first kill. Collapse does not change mass or intact; it
only rearranges where that mass sits.

Gameplay authority is `g_towers` in `tower_nodes.odin`. `pylons.odin` holds
shared ore vocabulary and placement constants.

## Why not a server-side density grid

A voxel grid as the authority (carve cells, sync dirty bricks) would let a
pick dig an arbitrary hole. It would also put seven volumes on the wire and
in client prediction, and give minions, bots, the win condition and the
collapse rule nothing as simple as "how many bumps are up" to reason about.
Bumps that shrink give the feel of digging at 32 bytes a tower. If free-form
carving is ever wanted, the grid is already the picture; the work would be
making the server own one too.

## Out of scope

A custom node mesh, and bot pathing that aims at a specific low-HP node.
