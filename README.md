# Openfall

Competitive first-person spell-slinger arena (Odin). Headless 60Hz server + SDL3/Vulkan client with prediction, Dominion capture, and projectile combat.

MIT-licensed — see [LICENSE](LICENSE) and [CONTRIBUTING.md](CONTRIBUTING.md) for contribution guidelines. Design docs (minions, towers, HUD) are in `docs/`; test harnesses are in `tests/`.

Three teams (Ember / Tide / Verdant) fight over seven obelisks on a three-lane map: each lane runs from a team base through a far and near objective to an open central plaza. Bring the golden centre tower down, then raise your own in its place: only one team's tower stands there at a time, and the first to finish theirs wins the round. Towers are mined with a pickaxe, not spells: walk up to rival rock, look at it, and the pick swings on its own until you cast (see `docs/TOWERS.md`). Rounds auto-reset. By default each team has 1 bot. Humans can join up to `TEAM_SIZE` per team (currently 6), and bots stay in the match alongside them.

## Requirements (Windows)

- [Odin](https://odin-lang.org/) (dev-2026-07 or newer)
- Visual Studio 2022/2026 x64 C++ build tools and Windows SDK (linker)
- A Vulkan-capable graphics driver
- `glslangValidator` from the Vulkan SDK, or a standalone glslang build

Set `ODIN_ROOT` to your Odin installation directory, or put `odin.exe` on PATH.
Set `GLSLANG` to the shader compiler executable, or install the Vulkan SDK / put
`glslangValidator` on PATH. The Windows scripts also read saved user values for
`ODIN_ROOT` and `GLSLANG`, so a terminal opened before installation still works.
SDL3.dll is copied from Odin's vendor directory beside the client automatically.

## Build

```powershell
.\build.ps1                 # server + client
.\build.ps1 -Target server
.\build.ps1 -Target client
.\build.ps1 -Release
```

Output:

- `bin\nexus_server.exe` (Windows dedicated server)
- `bin\nexus_client.exe` and `bin\SDL3.dll`

### Browser

```bash
./build_web.sh              # WebAssembly + WebGPU, into bin/web
```

It joins the live server through a WebSocket gateway, or plays a practice match against bots inside the page when there is none. See [docs/WEB.md](docs/WEB.md).

### Source layout

Every target is one Odin package built from the shared game code in `src/*.odin` plus its own folders, so nothing is excluded by file name:

| Target | Folders on top of `src/` |
|---|---|
| Server | `src/server` |
| Client | `src/client`, `src/client/vk` |
| Headless test client | `src/test_client` |
| Browser client | `src/client`, `src/client/web` |
| Browser practice server | `src/server` |

`src/client` is the client's game side and talks to the window only through the `platform_*` procedures. It also decides everything that is drawn: `render_scene.odin` places the camera and packs every object into a `Render_Scene`, `robe_cloth.odin` and `camera_fx.odin` animate the robes and the view, and `hud.odin` lays out every screen of the interface, drawn through `ui_draw.odin`. `src/client/vk` is the SDL3 + Vulkan backend: it implements the platform procedures, uploads the `Render_Scene` to the ray-tracing shader, and draws the interface's quads over it (see [Vulkan client](#vulkan-client)). `src/client/web` is its WebGPU counterpart for the browser, and `src/ws_gateway` is a separate program that lets browsers reach the server. `src/persistence` is unwired scaffolding that no target builds yet.

## Playtest

The graphical client defaults to `primord.io:27015`. Launch it after the dedicated server is up on that host:

```powershell
.\bin\nexus_client.exe
```

Local dedicated server (this machine):

```powershell
.\bin\nexus_server.exe
$env:SERVER_IP = "127.0.0.1"
.\bin\nexus_client.exe
```

On connect the client shows a team-select screen with live player counts and a name field. Type a name of up to sixteen characters and press `Enter` to finish it, then `1` / `2` / `3` to join Ember / Tide / Verdant. The field has to be finished before the number keys mean teams rather than letters, and leaving it blank gets you a `Player-NN`. You cannot join the team that currently has strictly the most players.

The server seats sixteen, at most four of them from one internet address and at most four of them spectators; the lobby or the menu says so when a limit turns you away. This machine is exempt from the address limit, and browser players are counted by the gateway instead ([docs/WEB.md](docs/WEB.md)).

In a match, hold `Tab` for the scoreboard.

`NEXUS_PORT` moves both ends off the default 27015, so a second server can run beside a live one.

Headless prediction/network test (joins the least-populated team, walks around for 30 s, reports correction rate, and prints the roster and combat log it received). `NEXUS_TEST_NAME` sets the name it joins under; `NEXUS_TEST_FIGHT=1` sends it to the middle of the arena shooting, which is what exercises the scoreline and the combat log:

```powershell
.\bin\nexus_client_test.exe
```

`check.ps1` type-checks the server, Vulkan client and headless test client without linking, which `build.ps1` cannot do while a server is holding `bin\`. `tests\run_wire_test.ps1` builds all three into `%TEMP%` and runs a server plus two named clients against each other end to end.

## Configuration

Server tuning knobs (environment variables):

- `BOTS_PER_TEAM`: bots spawned per team (default: 1, range: 0–6)
- `NEXUS_TEST_ESSENCE`: essence that wins a round, for testing (default: unset, so essence never ends a round and only the golden centre does)
- `NEXUS_TEST_FAST`: essence income multiplier for faster testing (default: 1)

Build flags: `-define:NEXUS_VERBOSE=true` for combat logs, `-define:NEXUS_BOT_DEBUG=true` for bot positions in the stats line.

Example with more bots for testing:

```powershell
$env:BOTS_PER_TEAM = "3"
.\bin\nexus_server.exe
```

## Controls

| Input | Effect |
|---|---|
| Click | Lock mouse |
| Mouse | Look |
| WASD | Walk |
| Shift | Sprint (drains stamina) |
| Ctrl | Crouch; at speed, enter a slide. Jump out to keep momentum. |
| Space | Jump; release and press again for one extra air jump. Wall contact takes priority. |
| E | Gust: drop a wind rune a stride ahead that throws whoever steps on it |
| 1–5 | Select spell (Missile / Orb / Lance / Bolt / Thunder) |
| Z / X / C | Stamina to mana / health to stamina / hold to wind Friendly Heal |
| Hold LMB | Charge the selected spell (Thunderbolt runs for as long as it is held) |
| Release LMB | Commit the cast — it finishes charging to full power, then fires. Holding through the full wind-up still waits for the release. |
| Hold RMB | Aim lock: draw the view onto the hostile sticky target (drains stamina faster than sprinting) |
| Look at rock in reach | Mine: with no spell in hand, your pickaxe swings at the tower by itself |
| Hold F | Vacuum: pull loose rocks ahead of you into your pack |
| Hold G | Shoot rocks out of your pack; into the crusher in your base they become minions |
| Esc | Open menu (while playing) or unlock mouse (in lobby) |

### In-Game Menu

Pressing Esc while playing opens the game menu and releases the mouse. From the menu you can:

- **Join a team** (1/2/3): Switch to Ember, Tide, or Verdant. The same population lock applies — you cannot join the most populated team.
- **Spectate** (4): Leave your playing body and observe the match. You can look around freely but cannot cast spells or interact.
- **Resume**: Press Esc again to close the menu and return to the game (or to spectating).

Opening the menu lets go of every control: movement, aim lock, the current charge and the target. The match does not pause: your body stays in the lane and can still be hit, and the client keeps sending it hands-down inputs so the server does not time you out while the menu is open.

## Movement

Wall running, air jumps and sliding share tuning in `src/movement_config.odin`. Approach a
wall at an angle while airborne to run along it; Space pushes outward and forward.
The departed wall briefly locks out, while the opposite wall is immediately
eligible. Ctrl enters a slide at speed or crouches when slow; standing requires
clearance. A slide jump retains horizontal speed.

One extra air jump is available by default. Release and press Space in midair;
landing or entering a new wall run refreshes it. Ground jumps, wall jumps and
wall grace take priority. Air jumps keep horizontal speed and preserve stronger
upward launches. Once the extra jump is spent, early presses still buffer for
ground or wall contact. The debug overlay shows the remaining air jumps.

For the dedicated parallel/angled/short-wall, corner and low-tunnel course, run
`./tests/play_wallrun_course.ps1`. Behavioral and graphical verification commands
and pass-by-pass results are in [WALLRUN_NOTES.md](WALLRUN_NOTES.md). See
[the movement implementation guide](docs/MOVEMENT.md) for the PR review map
and focused checks.

Speed comes from movement boosts and external impulses. Wall entries, wall jumps and slides add small capped boosts; Gust runes, Arcane Orb blasts and knockbacks can add more. Air jumps preserve horizontal momentum. The horizontal cap is 30 m/s.

**Bunny hopping.** There is no bunny-hop rule; the hop falls out of when your feet grip. You count as landed the moment you touch down: you can jump, and the landing is charged. But friction only takes hold after 50 ms (three ticks) of contact. Jump inside that gap and friction never runs, so all of your speed carries into the next jump. Jump after it and you keep whatever the grip has not taken yet: one tick of grip keeps about three quarters of your speed above a walk, three ticks keeps under half, and much later you are at a walk. Jumping takes a fresh press, so holding Space jumps once and then lands and grips like anyone else. Once the extra air jump has been spent, a press up to 50 ms *before* touchdown waits and fires the moment your feet arrive, so an early press is not a lost one. The two windows are `HOP_SETTLE_TICKS` and `HOP_GRACE_TICKS` in `src/simulation.odin`.

**Air control.** Below run speed the air works as it always did. Above it, strafing bends your heading without bleeding speed, so a hop chain can be steered round a corner. Pulling straight back against your momentum is the only way to shed it in the air.

**Landings cost health.** Every landing is charged for what you hit the ground with, both down and across, and the two charges add. Coming down faster than 11 m/s costs 6 HP per m/s past that; a normal jump and a drop off a crate are free, and a rocket jump is not. Hitting the ground faster than a sprint costs 1.2 HP per m/s of horizontal speed past 8 m/s: a hop at 20 m/s costs about 14 HP and one at 30 m/s about 26. A chain of hops is health traded for distance. A perfect chain at 25 m/s crosses a lane (86 m) in under three and a half seconds for about 120 HP, which is how you escape a fight or catch someone leaving one. Landing damage goes through the same damage path as everything else, so it shows in your combat log. A landing that kills you is credited to whoever last hit you, if that hit was within 8 seconds: throwing someone off a pillar is a kill.

**Gust (E).** Darkfall's Begone, by another name. It is instant (30 mana, 2 s cooldown) and drops a wind rune 1.5 m ahead of you on whatever is below: the floor, or the top of a crate. The first time anyone steps on it (you, an ally or an enemy), it throws them 8 m/s up and adds 9 m/s along the way they were already moving; someone standing still goes the way they face. From a sprint that is 16.8 m/s, and the arc lands just short of fall damage. Runes stack: hop off one, land on the next, and the speed adds. A rune lasts 5 seconds and throws each body once, so a rune left on your escape route will also throw the person chasing you. Your own client predicts the throw the tick your feet reach the rune, so it happens with no round trip. The server still decides, and tells each client which runes it has already ridden.

**Rocket jumping.** An Arcane Orb blast throws everyone it reaches in three dimensions, you included. Enemies take the full blast and the throw: 20 m/s at the centre, falling off with distance, so an orb at someone's feet puts them several metres away and airborne. You take 30% of the splash damage and 75% of the throw. An orb aimed at your own feet costs about 12 HP, lifts you about 4.6 m (onto a crate, or with a jump first, onto a pillar at 7.4 m), and lands hard enough to cost another 20 HP or so. Allies are never touched.

The hop timing is simulated identically on both ends. Your own jump timing and spent air jumps ride the snapshot back to you as two bytes, so a correction replays your hops exactly as the server ran them.

## Combat

Most spells are charge-cast: holding LMB winds them up over their cast time. Releasing early commits the remaining wind-up — the spell still charges to full power, then fires. Holding through the full bar still waits for the release, so a shot can be timed. You can move and look freely while charging, but dying, unlocking the mouse, swapping slots or the match ending all drop the charge.

The server times the wind-up itself — the client only reports which spell it is winding — so a modified client cannot claim charge it never held, and an early release cannot fire a half-charged shot. What it is winding is in every snapshot, so a wind-up is visible on the caster as a cast orb (below) rather than being something only they know about.

Thunderbolt is the exception: it is a held beam with no wind-up, and nothing happens on release. Holding it lights a beam that draws mana every tick it does work, until it is released or the caster runs dry.

| Spell | Cast | Cooldown | Mana | Effect |
|---|---|---|---|---|
| Arcane Missile | 0.6s | 0.2s | 12 | 18 + splash |
| Arcane Orb | 1.2s | 7.0s | 40 | 55 + heavy splash; throws everyone in it, you too (30% damage, 75% throw) |
| Friendly Heal | 1.0s | 8.0s | 40 | 32 to you over the cooldown; an instant 50 to an ally in reach |
| Frost Lance | 0.9s | 4.5s | 32 | 68, pierces 4 |
| Call Lightning | 1.8s | 8.0s | 60 | 85 on the target + 40% splash in 2.5 m |
| Thunderbolt | held | 2.0s after running dry | 24/s | 48/s on the first body under the crosshair, 50% arcing to up to 2 more within 6 m |
| Gust (E) | instant | 2.0s | 30 | A wind rune 1.5 m ahead: throws whoever steps on it 8 m/s up and 9 m/s on |

Arcane Missile is the cheap dart you bank down a lane. The first flight is still a skill shot; a ricochet off a wall or the floor then leans 60% of the way toward the nearest living enemy within 12 m who is on the outgoing side of that surface and in the open. A wild bank still misses, and a bounce into a crate does not seek through it. It pops after three ricochets. Friendly fire is off, so it will never lean toward a teammate or the caster.

Friendly Heal is the only spell that does something for someone else, and it lives on `C` rather than the number row. It is a 1.0s wind-up that costs 40 mana and rests for 8 s. Your half is sustain, not a burst: 32 health dripped across the cooldown, ending when the cooldown does. If a teammate is under the crosshair within 18 m and in the open when it fires, they get an instant 50. A heal with nobody missing health, you or the ally in front of you, is refused rather than eating the mana, so it cannot be pre-charged before a fight. Cover breaks the ally half: if they duck out of sight before it fires, you still get your drip if you are hurt, and the whole cast fizzles only if nobody was missing health. Blink is still in the spell table but off the hotbar.

Call Lightning is the one spell that cannot be dodged, so everything else about it is slow. It lands on the crosshair's target (below) from the sky when the wind-up completes, with the biggest mana bill and the longest charge on the bar. The wind-up needs a hostile target within 24 m to start, and it does not care about cover — you can call a bolt on someone who has just ducked behind a pillar and wait them out. When it fires does care: if the target is out of range, well off your crosshair, or out of your line of sight at that moment, the bolt fizzles and nothing is spent. Stepping behind cover before the bolt comes down is the counterplay; the caster has then spent 1.8 s for nothing.

Thunderbolt is the exception to charge-cast: there is no wind-up and nothing happens on release. Holding it lights a beam from your hand to whatever the crosshair is on, out to 20.8 m, clipped by the world, and every server tick the first hostile body on it takes damage and arcs jump from body to body behind it. It needs 10 mana to light and then drains 24 a second against 4 a second of regen, so a full bar (300) buys about fifteen seconds of continuous fire, and a player standing in it from full health (300, regenerating 2 a second) dies in about six and a half seconds. Running it dry rests it for two seconds, and the server, not the client, decides when it is lit: the client draws its own beam from its own crosshair for responsiveness but the damage is only ever traced on the server. That trace is lag-compensated: everyone else is drawn a little in the past and an input takes time to arrive, so each input says which tick its player was looking at, and the server meets bodies, minions included, where they stood at that tick. Holding the crosshair on a strafing player lands nearly every tick of it up to about 120 ms of ping. The rewind stops at 250 ms, so past that the beam starts to trail its target, and nobody is hit longer than that after reaching cover. Walls are never rewound, and an arc also needs its two bodies to be near and in sight of each other now. No other spell is rewound. The beam has no burst, no splash and no reach past a wall; it punishes people who stand in the open at mid range and pays nothing against someone who keeps moving between cover.

### Cast orbs

Every wisp winding a spell up holds an orb out along its aim, and the orb is the whole telegraph: its colour names the spell, its size and heat say how far the wind-up has come, and where it points is where the spell is going. A cast is answerable because of it — an opponent who can read "heavy indigo orb, nearly full, pointed at me" has time to break line of sight, and the wind-up is only counterplay if it can be seen. It is server-authoritative like the cast it warns about, so no client can hide a charge, and it is drawn on bots exactly as it is on players.

The shape of each tell is the shape of what is about to happen, so the spell is readable before the colour is:

| Spell | Orb | Tell |
|---|---|---|
| Arcane Missile | small, violet | a short dart along the aim, stuttering 14 times a second |
| Arcane Orb | large, indigo | the lob it will fly, sagging under its own weight, and a slow heavy swell |
| Frost Lance | cyan, tapered | the charge draws out into the spear it becomes, dead straight and the longest reach on the bar |
| Call Lightning | white-blue | a crackling column climbing to the sky the bolt falls out of, plus the line to whose head it lands on |
| Thunderbolt | electric blue | crackles in place for as long as the beam pouring out of it is lit |
| Friendly Heal | soft green | a slow swell, the only orb that promises nobody harm |
| Blink | white | a flash with nowhere aimed, since nothing is thrown (off the hotbar) |

The last quarter of a wind-up runs white, so the moment before a release is unmistakable even at a range where the colour has washed out. Held beams never get that flash — there is no release to warn about — and they leave from the orb rather than from the middle of the robe. The orb lights its own caster too: a wisp charging a lance washes its own cloth and the stone under it cyan. Your own hand orb is the same object seen from the inside, so it takes the charging spell's colour and swells with it.

### Targeting

The crosshair carries a sticky soft target: the nearest living wisp or player it sweeps over, shown by name and health bar under the crosshair. It holds through aim wobble and only changes when the crosshair covers someone else, when the target dies, or when you unlock the mouse — so a spell wound up on someone stays wound up on them. Selection is slightly more forgiving than a projectile hit and reaches 100 m.

**Context-aware targeting:** The sticky target respects the selected spell. Offensive spells (Missile, Orb, Lance, Call Lightning, Thunderbolt) only stick to enemies. Heal only sticks to teammates (not yourself). Switching spells clears an invalid target or retargets under the crosshair to a valid one, so the bar stays predictable when you swap slots mid-fight.

The selected entity goes up with every input, and targeted spells land on it — after the server has re-checked, from its own state, that it is alive, on the right side, in range, roughly where the caster is looking and in the open. Friendly Heal reads it the same way for the ally half: point at the teammate you mean to keep alive and they are mended with you. Without a teammate under the crosshair it still mends you. The server trusts nothing the client picks; the client runs the same reach test only so the bar never offers a cast the server would refuse. The name under the crosshair comes from the roster (below), so it is the name its owner typed and it is the same on every screen.

Strikes are instantaneous, so there is no projectile for the client to watch vanish. The server keeps each bolt in its snapshots for a third of a second and clients deduplicate by sequence number, so one dropped packet does not lose the flash.

**Target brackets:** The sticky target is framed in the world by four corner brackets around the wisp — red for a hostile mark, green for an ally the heal will reach. The frame turns to face the eye, so it reads the same whichever way the arena is crossed, and its stroke thickens with range so a mark on the far side of the plaza is still a mark. It rides the drawn body, bob and all, and only a wisp near enough to be drawn gets one: a frame around nothing marks nothing. Nothing is drawn with no target, or once the target is down.

### Aim lock

Holding the right mouse button leans on the sticky target: the view is drawn toward it at 3.5 rad/s rather than snapped there, so what you get is tracking help, not a shot placed for you. It pulls to `strike_center`, the same point the server validates a cast against, so the crosshair settles exactly where a strike is legal.

It is paid for in legs. Aim lock empties the stamina bar at 28/s against the 24/s a sprint costs, which is about ten and a half seconds from full, and it cannot be held while sprinting. Tracking therefore costs you the ability to close or break away, and the server charges for it rather than the client: the flag only goes up on the wire when the lock actually ran, and the drain happens in the shared simulation both ends step.

The lock needs a healthy bar (20) to engage but runs until the bar is dry, so it does not chatter on and off around the threshold. It ends when the button comes up, the bar empties, the target dies or stops being hostile, the player dies, or the mouse unlocks.

### Names, the scoreboard and the combat log

Every hit in the game goes through one procedure on the server, `combat_apply_damage`, and every death through one transition in `entity_tick_death_respawn`. The scoreline and the combat log both read from those two places rather than from the spells, so a new damage source is scored and logged without touching either feature, and the two can never disagree about who hit whom.

Who is playing, what they are called and how they are doing ride a **roster** packet at 2 Hz, separate from the snapshot. The snapshot is interest-managed — it carries the nearest fourteen bodies, because that is all you can see — and names and scores are the opposite shape: you need them for players you cannot see, and they change a few times a minute rather than sixty. Putting them in the snapshot would have meant paying for every name on every body thirty times a second and cutting the number of visible bodies to afford it. In their own packet they cost about a kilobyte every half second and the snapshot keeps its bodies. It also means the scoreboard behind `Tab` is the whole match rather than your neighbours, and a name stays put when its owner steps behind a wall.

Combat events do belong in the snapshot: they are addressed to one player, they are wanted the instant they happen, and they are gone a second later. Each client is sent only the lines it is party to. Damage from the same attacker with the same spell inside a second is folded into one line whose tally climbs, named by a sequence number — without that a lit Thunderbolt would push sixty lines a second and nothing else would ever be readable. The same sequence number is how a line survives packet loss: the server replays it until it ages out, and a client that already has it updates it in place instead of printing it twice.

Names are fixed-size on the wire and in memory, never Odin strings, because a name arrives inside a receive buffer that is reused on the next packet. They are stripped to printable ASCII when they are read off the wire, since a name reaches every HUD in the match.

The snapshot and roster byte budgets are `#assert`ed against `MAX_PACKET_SIZE` from the per-record sizes in `network.odin`: adding a field to a replicated record breaks the build rather than silently truncating packets in the first crowded fight.

## Rendering

The client is a single fullscreen fragment shader (`shaders/scene.glsl`) that ray-traces the whole scene: boxes for the arena, quadrics for nearly everything else. The ore towers are the exception - a compute pass bakes each one into a small distance-field volume whenever it changes, and the scene shader marches that (see `docs/TOWERS.md`). There is no mesh pipeline. The build compiles it to Vulkan SPIR-V with glslang.

Asking every pixel about every wisp, bolt, glow and light in the match would be most of the cost of a frame, so the CPU first works out where on the screen each one can reach. The screen is cut into 32 x 18 tiles, each with a bit per thing, and a pixel only looks at what is marked in its own tile (`src/client/render_tiles.odin`). The bounds err on the large side and the picture is the same as without them. How far a glow or a light carries is written down twice, in the shader and beside the bounds: make one brighter or wider in `scene.glsl` and the reach in `render_tiles.odin` has to grow with it, or it is cut off along the edge of a tile. `tests/run_tiles.ps1` checks the bounds, and fails when one of those numbers has changed in the shader.

Other players are wisps: a hooded robe with nothing inside it but light, and three motes orbiting it. The hood is an ellipsoid leaned back so its peak droops behind, with an opening cut toward the front; through it is the dark lining and a face - two eyes and a smile - drawn as light on a disc, which is also where the wisp's light comes from. The body is two stacked open cones, shoulder to waist to hem, with an elliptical cross-section and pleats that displace the surface so the silhouette scallops. The cloth is simulated on the CPU per entity (`robe_simulate`, ported from the cloak in [blendi/oil-paint](https://patch.gg/blendi/oil-paint)): a tube of 10 x 6 points sewn to the shoulder ring and held together by threads that pull when stretched and barely push when slack, stepped at a fixed 120 Hz with Verlet integration. Gravity hangs it, the air it moves through drags it back and sends ripples down it that grow toward the hem, rubbing against the body settles a swing in one overshoot, a core of light keeps the front from swinging through the back, and the floor stops the hem. Travel lifts the hem out behind, a stop swings it forward past the body, a turn wrings it, and a Blink carries it along unchanged. Each step takes the shoulders where they were at that step's moment, so the result does not depend on the frame rate. The shader is handed the centres of the cloth's waist and hem rows, kept inside its bounding sphere, and how far the hem has been wrung round; it draws the surface through those two rings with two ray-cone intersections per wisp refined onto the pleats by two Newton steps, twists the pleats between the body's yaw and a lagging hem yaw, runs ripples down them, flutters the hem edge with a travelling wave that speeds up with the wearer, and stitches team-coloured trim along the hem and the hood's rim. It is all analytic - no marching - and only evaluated for rays that pass the wisp's bounding sphere.

A wisp that is killed swells where it fell, as though the light inside were filling the cloth: over 0.40 seconds the robe and the motes orbiting it ease out to 1.8 times their size, the cloth and the face brighten, and the halo around the hood widens with them. Then it bursts. The body is gone in one frame and what was inside it is thrown wide - a sphere of the team's colour with a white core, blooming from the point the face was lighting a moment before and out in 0.12 seconds, flaring the stone underfoot as it goes. The wisp stays gone for the rest of the respawn delay and comes back with its cloth at rest, since it respawns somewhere else. The phases are timed on the CPU per wisp off the `dead` flag in the snapshot and read by the shader out of `robe_fx[i].y`, so everyone watching sees the same swell and the same burst; a wisp that died out of a client's sight, or before that client was watching it, stays gone rather than replaying a burst nobody saw. A player never draws their own robe, so their own death still reads as it did: the screen desaturates and the respawn count runs down.

## Interface

The lobby, menu and HUD are laid out in `src/client/hud.odin`, in units of one pixel at 1080p that shrink or grow with the window, on a canvas never smaller than 1280 by 720 of them. `src/client/ui_draw.odin` turns boxes, rings, icons and text into one list of quads, which each backend draws in a single instanced call (`shaders/vk/hud.vert`, `shaders/vk/hud.frag`). Text is shaped and rasterised by [Runa](https://github.com/BuLEEto/Runa), a pure Odin text engine kept in `third_party/runa`, so desktop and browser draw the same glyphs. The typefaces are Cinzel for titles and Barlow Semi Condensed for the rest, both under the SIL Open Font License (`assets/fonts`), and are built into the client.

## Vulkan client

The Vulkan client (`src/client/vk`) is the only renderer, on the way to standalone VR (OpenXR on Steam Frame and Quest). SDL3 owns the window and input; the renderer is Vulkan 1.1 with classic render passes, which is what mobile drivers support best and what multiview and fragment-density-map foveation attach to. For now it draws the scene with the reference ray-tracing shader (`shaders/scene.glsl`), and it times every frame on the GPU with timestamp queries: the HUD's top line and the `[Perf]` log show `gpu … ms`. The analytic renderer replaces that pass next and is measured against it.

With vsync a frame spends most of its time waiting for the display. The loop does that waiting first and only then reads the mouse and keyboard, so what is drawn is as fresh as it can be. While the window is minimized nothing is drawn, but the game goes on running and stays connected.

It needs SDL 3.4 (`libSDL3`), a Vulkan driver, and `glslangValidator` to build (`apt install glslang-tools`, or the Vulkan SDK on Windows). Debug builds turn on the Khronos validation layer when it is installed.

```bash
./build_vk_client.sh                    # bin/nexus_client
SERVER_IP=127.0.0.1 ./bin/nexus_client
```

```powershell
.\build.ps1 -Target client               # bin\nexus_client.exe, with SDL3.dll beside it
```

## Linux

```bash
./check.sh                           # type-check every target
ODIN_TARGET=linux_arm64 ./check.sh   # ...for 64-bit ARM
./build.sh server
./build_vk_client.sh
./bin/nexus_server
./bin/nexus_client
```

## Testing

Test harnesses are in `tests/`. Run them from the repo root:

```bash
./tests/verify_phase1.sh           # Phase 1 verification (build + 3-bot smoke test)
./tests/test_dominion_match.sh     # Full dominion match end-to-end
./tests/test_combat_hardened.sh    # Combat system with lag simulation
```

```powershell
.\tests\run_wire_test.ps1          # Full protocol test (server + 2 clients)
.\tests\run_rocks.ps1              # Rocks, vacuum and crusher (or run_rocks.sh)
.\tests\run_bots.ps1               # Bot matches: nobody gets stuck (or run_bots.sh)
.\tests\run_ui.ps1                 # Interface layout at many window sizes, and hit markers (or run_ui.sh)
.\tests\run_wallrun.ps1            # Movement, camera and prediction replay (or run_wallrun.sh)
.\tests\run_net.ps1                # Packet handling, seats and the beam's rewind (or run_net.sh)
.\tests\run_tiles.ps1              # Screen tiles cover everything the shader draws (or run_tiles.sh)
```

GitHub runs `check.sh` and every `tests/run_*.sh` on each pull request and each push to `main` (`.github/workflows/test.yml`). A script with that name is picked up on its own, so it has to be able to run without the internet, a GPU or a window.

## Deploy (primord.io)

Builds both binaries locally, uploads one archive, then on the VPS installs the Linux dedicated server and publishes the Windows client for download. The VPS does not compile.

- **Linux server** via WSL → `/opt/nexus-arena/nexus_server` + systemd
- **Windows client** via `build.ps1 -Target client -Release` → `/downloads/nexus_client.exe` (under the site document root when present). The client needs `SDL3.dll` in the same folder, so the download has to carry it too.

Needs WSL with `gcc` or `clang` for the server build. The server uses Box3D, so linking it there also takes Odin's `vendor/box3d/lib/linux-amd64/libbox3d.a`, `-lm` and `-lpthread`.

```powershell
.\deploy.ps1 -User root -IdentityFile $env:USERPROFILE\.ssh\id_ed25519
.\deploy.ps1 -User root -Status
.\deploy.ps1 -User root -Logs
```

Client download: `https://primord.io/downloads/nexus_client.exe`

Options: `-SkipBuild`, `-Binary` / `-ClientBinary`, `-DownloadDir` (override publish path), `-Interactive` (password auth).
