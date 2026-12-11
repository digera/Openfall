# Wall-running development log

## Try the course

From the repository in PowerShell, run `./tests/play_wallrun_course.ps1`.
Use `-Section Tunnel`, `-Section Angle`, `-Section Short`, `-Section Corner`,
`-Section Bend`, `-Section Segments`, `-Section Ore`, `-Section OreSeam`,
`-Section OreReverse`, or `-Section OreChain`
to start at a specific obstacle; the default is `-Section Corridor`.
It tests and builds the playable Vulkan course, opens a local server on 27126,
and stops that server when you close the game. Choose a team and click to
capture the mouse. You face east down the parallel-wall corridor. Shift+W
sprints; jump toward a wall, then release and press Space to jump outward.
Aim toward the opposite wall to chain. Ctrl crouches or slides at speed; jump
out of the slide to carry momentum. A low tunnel lies southeast of the corridor.
An airborne Space press up to 50 ms before wall contact is buffered; holding
Space after a ground jump does not automatically jump off the wall.
Releasing movement or pressing against
travel exits a run. The east section has angled and short walls; the north end
has corners. Debug lines show movement state, horizontal speed, normal and timers.
They also show total camera bank and its wall/strafe components in degrees.
The Ore section starts on a raised platform: sprint north off its end, aim
slightly toward the core on your left, then press Space while attached.
OreSeam adds a tangent flat wall beyond the core. Follow the curve onto that
wall without jumping, then jump outward after the transition.
OreReverse starts north of the core facing south: sprint off the platform along
the flat wall, follow it around the core, then jump outward.
OreChain uses three tall exposed cores. Sprint north onto the first core, jump
outward shortly after entry, carry that heading to the second core to the east,
then jump onward to the third core to the north and jump again.

Automated checks: `./tests/run_wallrun.ps1 -BuildGame -Autoplay`, then
`./tests/run_wallrun_game.ps1` (optionally `-PacketLoss`). Autoplay is an explicit
build flag; the playable launcher rebuilds with it disabled. Normal arena builds
use `./build.ps1 -Target server -Release` and `-Target client_vk -Release`.
Both ends need the same protocol version (currently 24) and matching course/arena builds.
For live geometry checks, add `-Geometry Angle`, `-Geometry Short`,
`-Geometry Corner`, `-Geometry Bend`, `-Geometry Segments`, or `-Geometry Ore` to the autoplay
build command, then run the same smoke runner.
Add `-BendInput` with `-Autoplay -Geometry Bend` to verify immediate input-driven
departure at the joined face and the following grace jump in the live client.
Use `-BendJump` instead to press jump exactly when the contact changes; the two
bend action flags are mutually exclusive.
After a normal corridor autoplay build, `./tests/run_wallrun_game.ps1 -Clients 2 -PacketLoss`
also checks that both clients observe remote crouch/slide state and stance easing.
Add `-RemoteGaps` to the autoplay build to withhold remote records for 20 ticks
every two seconds; run with two clients to verify capped extrapolation/recovery.
Add `-StaleOwner` to replay a received owner snapshot after its inputs expire.
Add `-OwnerCorrection` to corridor autoplay to introduce a clear 1.2 m local
prediction error during a wall run and verify that a real server snapshot
corrects it without a render-position jump. It cannot combine with `-StaleOwner`.
Add `-OreBreak` with `-Autoplay -Geometry Ore` to mine the supporting core on the
server while attached, then verify the authoritative removal and grace jump.
Use `-OreFast` instead to seed 30 m/s at ore entry on both endpoints and verify
a sustained curved circuit and outward jump. This explicit stress fixture does
not change normal sprint speed; it cannot be combined with `-OreBreak`.
Add `-OreSeam` to an ore build to test the curved-to-flat transition, optionally
with `-OreFast`. The seam and destruction variants are mutually exclusive.
Add `-OreReverse` with `-OreSeam` to test the opposite transition. Its fast fixture
seeds the cap on the initial flat face, then preserves it through the curved run.
Add `-OreInput` with `-Autoplay -Geometry Ore` to steer away during a curved
substep and jump on the next tick. It supports normal sprint speed or `-OreFast`,
and cannot combine with the seam or destruction variants.
With `-OreInput`, select `-OreJumpTiming LastGrace`, `Expired`, or `Immediate`
to test the last valid grace tick, the first expired tick, or jump priority over
the planned departure. The default timing is `NextTick`.
Use `-OreChain` with `-Geometry Ore` for the three-core course, adding `-Autoplay`
for the live chain check. This course uses ordinary sprint momentum and cannot
combine with the other ore variants.
Add `-OreChainBuffer` to an autoplay OreChain build to press jump three ticks
before the final contact and verify a same-tick entry/jump while Space stays held.
The ordinary test runner also runs `./tests/run_server_movement_inputs.ps1`,
which checks the real server queue against redundant missing input packets.
`./tests/check_movement_tuning.ps1` runs the behavioral suite and checks that
invalid movement tuning fails compilation, restoring its staging copy afterward.

## Pass 1 — shared movement and playable course

Goal: shared, predicted wall running with momentum-preserving entry, curved
gravity, outward/forward jumps, same-face lockout, opposite-wall chains,
coyote jumps and an eased camera bank.

All new movement tuning lives in `src/movement_config.odin` (`WALLRUN` and
`SLIDE`). The opt-in course uses
`WALLRUN_COURSE` and the diagnostic HUD uses `WALLRUN_DEBUG`. Run
`tests/run_wallrun.ps1 -BuildGame` to test and build both course executables.

Required adjacent changes:

- Protocol 21 carries exact owner wall-run state for prediction replay. Its
  24-byte payload exceeded the existing 1400-byte worst-case budget, so the
  nearest-body snapshot limit changes from 15 to 14; the owner remains included.
- Respawn now clears hop state as well as wall state so old jump edges cannot
  leak into the new life.
- The test course replaces map boxes only in explicitly flagged builds. Normal
  arena geometry and the shader record layout stay intact.

Verification:

- `tests/run_wallrun.ps1 -BuildGame -Autoplay`: 69 assertions passed (including
  every truncated length of an empty snapshot), release server/client built.
- `tests/run_wallrun_game.ps1`: actual Vulkan game connected to an isolated
  server on 27125; 600 ticks, 114 wall-running ticks, two entries with opposite
  normals, 8.48 m/s entry speed, 0.3% prediction corrections, no stderr.
- The first runtime caught an arena-coordinate startup self-test being applied
  to the course. That self-test now runs only for the arena; course collision
  gets its own behavioral fixtures.
- `git diff --check` passed.

Remaining / next pass: fast entry can reach a collision before the short probe
attaches; axis-separated collision can bleed speed on angled walls. Physical
corner traversal, camera visual inspection and worst-case packet replay still
need broader coverage. The scripted run proves opposite-wall entries, not yet
that the entire chain stayed airborne. Prioritize swept contact and real chains.

## Pass 2 — swept entry and rotated-wall travel

Issue: proximity detection could miss a fast approach before axis collision
discarded its normal velocity. Rotated faces also needed actual plane sliding.

Changes: airborne movement now uses short sweeps, binary contact refinement and
plane sliding, sharing the existing collision sample hull. Eligible contact
converts incoming speed to tangential speed plus the entry boost. Ground motion
keeps its existing behavior. This adjacent collision change is necessary to
preserve momentum and avoid staircase motion on angled walls.

Verification: 118 assertions passed, including 15 angle/speed combinations with
actual distance traveled, a 28.3 m/s swept entry, a physical opposite-wall chain
without teleporting or landing, and safe termination at a blocking inside
corner. Both release course binaries built and the graphical network playthrough
ran again; the live course and HUD were inspected with a window capture.

Remaining: the debug HUD overlaps the normal objective HUD (visible in capture).
Need exact replay coverage, a full-capacity packet test, tighter grace/lockout
boundary tests, and more evidence of camera easing. Inside corners currently
terminate a head-on path safely rather than forcing an impossible 90-degree turn.

## Pass 3 — replay, timing boundaries and live chaining

Issues: debug lines overlapped objectives; the smoke test did not distinguish
separate runs from an uninterrupted chain. Timing edges and packet capacity
needed executable evidence.

Changes: moved diagnostics below the objective strip, extracted shared camera
easing for tests, added exact grace/cooldown boundaries, full packet capacity and
delayed prediction replay tests. Autoplay now jumps from wall state rather than
fixed timestamps and requires a chain without landing to pass.

The stronger runtime check initially failed: the old 6.8 m/s upward / 0.48
outward launch landed before crossing the corridor at sprint speed. Tuning is
now 8.5 m/s upward and 0.58 outward fraction; horizontal total speed still grows
by only 0.8 m/s and respects the existing 30 m/s cap.

Verification: 136 assertions passed; full-capacity snapshot decoded within the
1400-byte ceiling; delayed replay matched position, velocity and wall state
exactly with zero smoothing correction. Camera easing tested at 30/60/144 Hz.
Release binaries rebuilt and the actual Vulkan client ran 600 ticks: four wall
entries, three uninterrupted chains, three wall jumps, entry speeds 8.48, 9.93,
11.38 and 12.83 m/s; 0.0% prediction corrections. Graphical smoke test passed,
stderr empty. Window capture confirmed the debug HUD no longer overlaps scores.

Remaining: upward motion on a long uninterrupted run may float too much;
external launch/teleport transitions, shallow corners, very short walls, packet
loss and reproducible course launching need another pass. Camera tilt direction
is unit-tested but still merits an active-run visual inspection.

## Pass 4 — vertical arcs and external movement

Issues: entering while rising could float upward for most of a run; a Gust or
blast could inherit attachment/grace; Blink could carry a wall jump from its
origin to its destination. Shallow normal changes needed to follow the surface.

Changes: rising wall runs use 0.65 normal gravity, then enter the existing curved
downward drift. Upward wall-jump speed is 9.5 m/s to keep repeated corridor
crossings viable with the shorter rising phase. External throws interrupt the
run and consume grace without modifying their impulse. Blink clears wall state.
Those adjacent movement hooks are required to avoid stale wall-jump authority.
Shallow face changes update the physics normal without resetting the run timer;
camera roll still eases independently.

Verification: 147 assertions passed, including upward-entry apex, blast/Gust,
respawn, arena boundary walls, short-segment exit, floor/ceiling rejection and
speed-cap entry/jump. Release game rebuilt and run with simulated 5% packet loss.
The graphical smoke test requires a real airborne chain and no stderr.
Result: five entries including the 30-degree wall, four uninterrupted chains,
three wall jumps, 0.0% prediction corrections, no stderr.

Remaining: user-friendly course launch, stricter collision corner cases,
momentum/input reversal, and running the normal arena with the new protocol.
Perceived feel still needs human playtesting; automated checks establish the
mechanics, not equivalence to Titanfall 2's controller.

## Pass 5 — manual course and input control

Issues: reverse input kept carrying the player along the wall; manual course
spawns faced into a wall; no single command owned the course server lifecycle.

Changes: reverse input now detaches before normal air braking, while releasing
movement detaches without speed loss. Shared spawn yaw preserves arena behavior
and faces east only in the course. Added a playable course launcher that builds
without autoplay and stops its own server on exit. Staging removes stale Odin
source files. Identical SDL DLLs are not recopied over a running arena's DLL.

Verification: 149 assertions passed. Live autoplay: five entries/four chains,
0.2% corrections, no stderr. Normal arena server, Vulkan and headless clients
built; a 30-second real network run had 1,800 predictions, zero corrections and
301 tower comparisons with zero drift. The first server link failed because the
original session's server still held the executable; stopped that known process
and rebuilt successfully. Manual launcher built, reached lobby, accepted team
selection, spawned facing down the corridor, and closed cleanly; UDP 27126 was
released by its cleanup. Manual client recorded 1,085 ticks with zero corrections.

Remaining / expanded user scope: add sliding, crouch clearance and slide-jump
momentum, then verify transitions into walls. Preserve current wall-run tests
and repeat both isolated and graphical checks for that larger movement change.

## Pass 6 — sliding, crouch and slide-jump momentum

Expanded scope: add sliding as part of Titanfall-style movement. Ctrl now lowers
the physical hull, enters a slide above 6 m/s with a 1.2 m/s additive boost, then
applies gentle drag and limited steering. Boost has a cooldown; holding crouch
does not repeatedly boost. Jumping preserves XY momentum; release grants the
existing short ground-friction grace. Landing with crouch held can enter a slide.
Standing is refused under low geometry and resumes once clear. Camera height
eases, with a geometry clamp to keep the eye out of overhead obstacles.

Required adjacent changes: protocol 22 adds crouch input, remote stance flags and
three owner slide-state bytes. Firing origins, direct cylinder/projectile hits,
target picking and lag-compensated height now follow stance; otherwise a low
camera would shoot from above its cover or retain a standing hitbox. Remote wisps
are positioned lower when crouched. Both input backends map Ctrl. New tuning is
centralized in `src/movement_config.odin`; added a low tunnel to the course.

Verification: 174 assertions passed, including slide entry/drag, boost-spam
rejection, clearance through a tunnel, stand-up safety, landing-slide,
slide-jump-to-wall-run, wire state/input, exact prediction replay, historical
stance and projectile height. Release server/client built. Live Vulkan test:
10 slide ticks, three wall entries at 9.33/10.78/12.23 m/s, two uninterrupted
chains, three wall jumps and 0.0% prediction corrections; no stderr.

Remaining: visually inspect the low tunnel and slide camera, smooth remote
stance changes, verify low-ceiling jumping and collision at ledges, and test
slide transitions under packet loss. The Sokol key mapping was updated but this
machine's runtime validation uses the Vulkan backend.

## Pass 7 — low-clearance and external-launch verification

Issues: tunnel traversal had only isolated physics coverage; remote crouching
snapped vertically; blasts could leave the slide active until the next tick.

Changes: remote stance height now eases using the shared camera smoothing rate.
External launches immediately clear the grounded slide, retaining the impulse
and checking clearance before unfolding. Added a tunnel autoplay variant that
slides under a low roof, releases Ctrl while blocked, walks out and stands.
Run it with `./tests/run_wallrun.ps1 -BuildGame -Autoplay -Tunnel`, then
`./tests/run_wallrun_game.ps1 -PacketLoss`. The tunnel spawn is compile-time
test-only; normal course and arena spawns are unchanged.

Verification: 178 assertions passed, adding low-ceiling jumping, sliding off
raised ledges, immediate blast interruption and complete historical hitscan
against changing stance. Both release graphical scenarios ran with 5% simulated
packet loss. Tunnel: 51 slide ticks, 111 crouched ticks under the roof, 70 ticks
refusing unsafe standing, successful exit, 0.3% prediction corrections. Movement:
three entries, two airborne chains, three wall jumps, 10 slide ticks, 0.2%
corrections. Neither run wrote stderr. The tunnel harness checks physical
penetration on every predicted tick.

Remaining: active camera/remote pose still needs visual inspection. Desktop
capture currently returns `GetCursorPos failed: Access is denied`; the actual
Vulkan runs succeeded, but this is not visual proof of the camera transition.
Next inspect slide steering and wall/crouch transition inputs, and run the
normal arena again with protocol 22.

## Pass 8 — consistent contact response when leaving a slide

Issue: releasing a slide switched back to axis-separated ground collision.
At a rotated wall this discarded an entire XY velocity component even during
the friction grace window. A new regression failed against the old path.

Change: all horizontal movement now uses the existing swept surface-normal
response (`character_sweep_xy`). Ground friction and air steering are unchanged;
grounded contact still cannot start a wall run. This adjacent ground-collision
change is necessary for a continuous slide-to-walk/jump handoff, and removes
the duplicate collision path.

Verification: 188 assertions passed, including slide release and continued
walking against four rotated faces, slide steering with exactly configured
drag, and deliberate reverse braking. Release graphical course with 5% packet
loss: three wall entries, two chains, three jumps, 10 slide ticks, 0.2%
corrections, no stderr. Normal arena server, headless client and Vulkan client
rebuilt with protocol 22. Two 30-second headless network runs completed with
1,800 predictions, 295 tower comparisons and zero tower drift each; no stderr.
Both reported 1.7% prediction corrections (concentrated in the first ten seconds),
which remains an investigation item rather than a claim of exact live replay.

Remaining: correct the wall-bank direction discovered in renderer basis math;
the existing easing tests check convergence but not whether the camera's up
vector leans away from the wall. Visual capture is still unavailable. Investigate
the normal-arena correction pattern after the camera fix.

## Pass 9 — bank away from the wall in the actual render basis

Issue: the previous roll-sign assertion assumed the wrong screen convention.
The renderer computes `up*cos(roll) - right*sin(roll)`, so the old wall target
leaned the camera toward the contacted wall. Easing alone did not catch this.

Changes: invert the wall bank target. Extract the existing camera-basis math
into a shared helper used by rendering and the directional regression. The
test checks the resulting up vector against the outward wall normal, rather
than assuming a positive or negative angle means "away".

Verification: the new geometric assertion failed before the sign fix. All
212 checks now pass, covering both walls at four headings and three pitches,
orthonormal camera axes, unchanged aiming direction, and the existing 30/60/144
Hz easing checks. Release graphical Vulkan run with 5% packet loss completed:
three entries, two chains, three jumps, 0.2% corrections, no stderr.

Remaining: human visual/feel validation is still pending because desktop
capture is unavailable. Investigate normal-arena prediction corrections and
continue testing the movement transitions through full serialized snapshots.

## Pass 10 — complete wire replay and a trustworthy network driver

Issue: earlier replay checks restored exact character positions directly, so
they did not exercise the complete snapshot-to-client path. Normal-arena live
corrections also needed investigation before blaming movement state.

Changes: add three 600-tick routes that serialize both inputs and full snapshots,
delay acknowledgments by six ticks and apply them through `client_world_apply_snapshot`.
They cover wall chains, sliding/blocked standing, and the normal arena. Fix the
headless driver's clock on welcome: connection time must not create a backlog
of movement inputs. The graphical client already resets its accumulator on join.
This test-harness change is needed to avoid false movement-regression reports;
production server queue policy is unchanged.

Verification: 220 checks passed. All three full-wire routes had zero positional
drift and zero corrections; the wall route included 209 attached ticks and the
tunnel route 29 slide ticks. Temporary trace builds in ignored `bin/` showed a
30-second normal-arena run with zero corrections and no skipped/repeated inputs.
Starting the client 700 ms before the server reproduced 30 corrections (6.7%)
and server input skips in eight seconds. With the clock fix, the same delayed
launch had one correction (0.2%) and one traced input repeat, with no skips.
The temporary instrumentation is not part of production sources. Release Vulkan
course with 5% packet loss also passed: three entries, two airborne chains,
three jumps, 0.2% corrections, no stderr.

Remaining: exercise vertical collision after a fast wall exit/landing, including
thin ledges; camera/remote pose still needs human visual inspection. The
live network can correct when inputs are repeated or dropped, even though
identical serialized input histories now replay without movement drift.

## Pass 11 — swept landings and ceiling contacts

Issue: vertical movement tested only its destination. At 30 m/s a falling body
could pass a thin ledge through the gaps between collision samples. A regression
with a 1 cm platform failed before the fix.

Change: split vertical travel using the existing collision sweep distance and
close the first blocked contact with a binary search. Both ceilings and landings
use this path. Horizontal speed, impact recording and buffered touchdown jumps
retain their existing rules. This adjacent vertical-collision change is needed
for safe fast landings after wall exits and momentum chains.

Verification: 243 checks passed, including 18 fall speed/height/stance cases,
ceiling contact at maximum upward speed, buffered jumping on the landing tick,
and one second of stable resting contact on the thin ledge. All complete wire
replays still have zero drift. Rebuilt and ran both graphical scenarios with
5% packet loss. Movement: three entries/two chains/three jumps, 0.3% corrections.
Tunnel: 51 slide ticks, 111 under-roof ticks, 70 refused stand-up ticks, successful
exit, 0.3% corrections. Both had no stderr.

Remaining: camera clearance needs its own check at the now-tighter ceiling
contact. The standing eye sits slightly above the top collision sample, and
the existing camera clamp only covers crouching. Also check render interpolation
near corners and correction offsets before calling camera clipping handled.

## Pass 12 — camera clearance through ceilings and interpolation

Issue: the standing eye is above the upper hull sample, so a tight ceiling
contact could put it inside the roof. The crouch-only endpoint clamp also
could not detect a thin wall crossed by interpolation when the far endpoint
was free. The standing-ceiling regression failed before the fix.

Changes: sweep the desired rendered eye from the character's checked upper
hull sample and stop at the first obstruction. This applies to both stances,
camera easing, bob and prediction offsets. Unobstructed eye positions remain
exact. Clearance is centralized in `MOVEMENT_CAMERA`; no physics state or aim
direction is changed. The autoplay renderer asserts eye clearance every frame.

Verification: 248 checks passed, including standing ceiling contact, a clear
endpoint across a thin wall, interpolation across an outside corner, exact
unobstructed positioning and low-roof crouch easing. Both release graphical
scenarios ran with 5% packet loss and the per-frame camera assertion. Tunnel:
successful traversal/stand-up, 0.3% corrections. Wall course: three entries,
two chains, three jumps, 0.2% corrections. No stderr; both stayed near the
existing 120 Hz presentation limit.

Remaining: the physical firing/targeting eye still uses nominal stance height.
Check that its origin also stays clear at tight ceilings, so camera clearance
does not leave a shot spawning inside overhead geometry. Human visual feel
assessment remains pending; geometry assertions do not replace it.

## Pass 13 — clear gameplay eyes at movement contacts

Issue: fixing the rendered camera alone left authoritative casts and client
targeting at the nominal eye height, which could still be inside a tight roof.

Change: add `character_eye_position` using the same geometric clearance with
no view bob or render interpolation. Server casts, beams and mining, client
target/cast/aim-lock checks, beam tracing, and bot/test-client eye calculations
now share it. These adjacent combat-origin changes are required so low-clearance
movement does not make a visible shot originate inside cover. No spell damage,
range, aim direction, or movement tuning changed.

Verification: 252 checks passed. The actual authoritative beam tick hits a
target while the caster is pressed against the thin ceiling, and hits another
target from crouched tunnel cover. Clear crouched origins retain the configured
height. Release graphical movement run with 5% packet loss and per-frame camera
clearance: three entries, two chains, three wall jumps, 0.3% corrections, no
stderr. Desktop inspection was retried, but the tool session had expired before
capture; visual playtesting is still outstanding.

Remaining: examine jump-input timing just before wall attachment. Current
wall jumps accept an active run or departure grace, but a press immediately
before the first contact may be lost even though ground jumps are buffered.
Keep checking narrow corridors, timers and cleanup without changing unrelated
combat behavior.

## Pass 14 — buffered wall-entry jumps and fresh-contact priority

Issues: an airborne Space press just before first contact was lost. In a narrow
corridor, a jump at the opposite wall could use the previous wall's departure
grace and push toward the new wall instead of away. Both regressions failed
before their respective fixes.

Changes: wall entry consumes the existing serialized jump buffer, shared with
ground jumps. Its unchanged 50 ms timing and ground-grip grace now live in the
central `JUMP_TIMING` config. Holding Space after a ground jump cannot auto-jump
off a wall because that press was already consumed. A valid new contact is
resolved before old-wall grace; absent new contact, the existing coyote jump
still works. No new network fields or protocol version are needed.

Verification: 263 checks passed. Added immediate/early/released/expired presses,
held-key suppression, exact buffer boundaries, same-wall lockout, immediate
opposite-wall entry jumps, and the narrow-corridor grace priority case. Full
serialized replay now begins with a buffered entry jump and still has zero
drift (194 attached ticks); the tunnel and arena routes also remain exact.
Release graphical course with 5% packet loss: three entries, two airborne
chains, three wall jumps, 0.3% corrections, no stderr or camera-clearance failure.

Remaining: extend real graphical autoplay to the angled, short-wall and corner
sections. Their isolated physics coverage is good, but the current live chain
route mostly exercises the parallel corridor. Visual feel testing remains
pending, and passing tests do not establish Titanfall 2 equivalence.

## Pass 15 — live angled-wall, short-wall and corner routes

Issue: the live driver mostly covered the parallel corridor; other sections
were exercised only by isolated physics fixtures.

Changes: add explicitly selected autoplay routes and matching course spawns for
the 30-degree wall, short wall and inside corner. They use normal input, server
authority and prediction, without runtime teleports. Each requires actual wall
attachment and its intended exit condition, plus per-tick physical clearance
and the existing per-frame camera-clearance check.

Verification: 263 automated checks passed before each release build. All three
graphical routes ran with 5% packet loss and no stderr. Angled wall: normal
(-0.500, 0.866), 30 attached ticks, 8.02 m/s entry and 8.82 m/s outward jump.
Short wall: 43 attached ticks, 8.02 m/s preserved at the edge, all seven grace
ticks available. Inside corner: 30 attached ticks, stopped safely at
(71.13, -40.72) on the head-on obstruction, with no penetration. A head-on
inside corner intentionally stops forward travel rather than forcing an
impossible turn through geometry. Each reported 0.2% prediction corrections.

Remaining: manual launch currently always starts at the parallel corridor;
make the other sections easy to select for human feel testing. A desktop capture
retry returned wallpaper instead of the game surface, so it does not count as
visual verification. Continue checking production builds and test-runner cleanup.

## Pass 16 — selectable playable sections and runner cleanup

Changes: the playable launcher accepts `-Section Corridor|Tunnel|Angle|Short|Corner`.
Angled and corner spawns face along their walls. Section selection no longer
requires autoplay, and the launcher still builds with scripted input disabled.
It reports an unexpected server exit and cleans up its client instead of leaving
an orphaned session. The smoke runner now checks server stderr/liveness too.

Verification: PowerShell parsing and all 263 movement checks passed. Live corner
autoplay with packet loss completed its safe-stop condition with 0.3%
corrections and no errors. The playable Angle build launched its Vulkan client
to the team-selection lobby. Deliberately killing that owned test server caused
the expected launcher error and cleanup of its client and UDP 27126; a separate
check confirmed no course process or bound port remained. This was an injected
failure test, not an unexplained runtime crash; manual in-game controls were
not reverified because usable desktop capture remains unavailable.

Normal arena server, Vulkan client and headless client were rebuilt with all
current movement changes. A fresh 30-second network run completed 1,798 predicted
steps, 0.1% corrections and 300 tower comparisons with zero drift; no stderr.

Remaining: inspect face-lock identity when normals change slightly. Comparing
a new normal against a plane stored in the old normal's basis may make re-grab
behavior depend on map position. Also continue runtime/feel checks and keep
normal executables current as mechanics change.

## Pass 17 — translation-invariant re-grab lockout

Issue: shallow face changes compared the current position in the new normal's
basis with a plane stored in the departed normal's basis. Moving the same setup
across the map could therefore bypass the lockout. The translated regression
failed before the fix.

Change: measure distance to the departed plane using its stored normal. The
normal-similarity check still distinguishes opposite/new faces. Move the existing
outward entry tolerance into `WALLRUN.approach_dot` without changing its value.
The debug overlay now includes buffered jump ticks and vertical speed to help
inspect input timing and the gravity curve during playtesting.

Verification: 287 checks passed, including four face orientations at three map
translations. Nearby shallow faces stay locked, while a separate parallel face
remains eligible in every case. Live angled-wall run with 5% loss retained the
8.02 to 8.82 m/s entry/jump behavior; live parallel-wall run completed three
entries/two chains/three jumps. Both reported 0.2% corrections, no stderr and no
camera-clearance failure.

Remaining: measure actual run duration from first attachment through timeout,
rather than only setting a timer to its limit in a fixture. Review tick counting
against slide duration, lockout and jump-buffer boundaries. Refresh normal
executables again after the next mechanics pass.

## Pass 18 — exact run duration and tuning guards

Issue: entry simulated an attached tick while leaving its timer at zero, making
a configured 120-tick run last 121 ticks. The end-to-end duration regression
failed even though the previous timer-at-limit fixture passed.

Changes: entry counts as attached tick one. Slide duration already counted its
entry correctly and remains unchanged. Add compile-time guards for invalid
duration, jump fraction, gravity, stance dimensions and camera clearance so
central tuning cannot silently introduce division by zero or invalid geometry.

Verification: 290 checks passed. A natural run now lasts exactly 120 ticks and
then grants lock/grace; a slide lasts exactly 90. The existing exact buffer,
lockout and grace-boundary tests still pass. Temporary invalid tuning builds
rejected zero duration and a jump-out fraction of 1.1, then restored the staged
configuration. Live graphical course with 5% loss completed five entries/four
airborne chains/four wall jumps, including the angled wall, with 0.2% corrections
and no stderr or camera failure.

All three normal executables were refreshed. A 30-second arena network run
completed 1,796 predictions, 0.1% corrections and 300 tower comparisons with zero
drift; no stderr. Remaining: live tests still mostly use one local client.
Exercise remote crouch/slide state and movement while two clients share the
course, and keep human visual validation marked as pending.

## Pass 19 — two-client movement and remote stance verification

Changes: the live runner can start two graphical clients and owns/cleans both.
Autoplay records remote crouch/slide observation and whether render stance easing
progressed; both clients must satisfy those checks. A second slide later in the
route gives the peer a clear observation window after joining.

The first two-client attempt failed usefully: the script always requested Alpha,
so the normal team-balance rule kept the second client out until the first left.
Autoplay now chooses the least-populated team from the lobby. This is a harness
fix; production team balancing is unchanged.

Verification: all 290 automated checks passed. The two Vulkan clients joined
different teams and ran concurrently with 5% simulated packet loss. Each completed
600 ticks, six wall entries, four uninterrupted chains, five wall jumps and
40 slide ticks. Each observed the other's crouch/slide state and smoothed render
stance, and each reported 0.2% corrections. Both client stderrs and the server
stderr were empty; camera assertions passed and owned processes were cleaned up.
Two windows sharing the GPU ran around 115-117 FPS versus the single-window
120 Hz presentation limit. This pass changes only autoplay/verification paths.

Remaining: remote stance timing while entering/leaving low cover is still
untested. Interpolation currently takes the newer snapshot's stance immediately,
which may unfold a remote player before its interpolated position clears a roof.
Test that transition and run both clients through the tunnel.

## Pass 20 — remote stance stays low until the interpolated exit clears

Issue: remote interpolation copied the newer standing flag before its position
reached that snapshot's cleared-roof endpoint. The serialized-snapshot regression
showed a standing remote hull inside the tunnel roof.

Change: interpolation can duck early when either endpoint is crouched, but only
unfolds at the newer standing endpoint. Positions, velocities and owner prediction
keep their existing paths. The live peer check now samples remote hull clearance
and requires zero unsafe poses as well as received stance/smoothing observations.

Verification: 294 checks passed, including remote tunnel entry, delayed stand-up,
exact standing endpoint and rejection of a late older crouch snapshot. Two Vulkan
clients ran the tunnel with 5% loss: both traversed, refused unsafe standing and
stood on exit; both observed their peer's stance with zero sampled unsafe poses.
Corrections were 0.3%/0.2%. The two-client wall-chain route also passed with four
airborne chains and zero unsafe peer poses for each client (0.3%/0.2% corrections).
All client/server stderr checks and camera assertions passed. These are geometry
and state checks, not a claim of human visual validation.

Remaining: the default Windows build instructions still lead through Sokol,
despite this task using the Vulkan backend and the user's earlier correction
that Sokol is no longer required. Align the default build/check path and README
with the verified backend so the movement work is straightforward to run.

## Pass 21 — default Windows workflow uses Vulkan

Issue: the default build/check scripts and README still required Sokol despite
all movement work using SDL3/Vulkan and the user's earlier dependency correction.
This adjacent tooling change makes the implemented controller straightforward to
build and play. No gameplay or deployment behavior was changed.

Changes: default `build.ps1` builds server + Vulkan; `check.ps1` checks server,
Vulkan and headless client. Legacy Sokol remains explicit (`-Target client` /
`-LegacySokol`). Odin resolves through process/user ODIN_ROOT or PATH, and the
shader compiler also reads saved user GLSLANG. Identical SDL DLLs are not recopied,
so another running client need not block an otherwise valid build. README lists
the current dependencies, outputs and legacy deployment distinction. Its snapshot
body count was also corrected to the protocol's existing fourteen-body limit.

Verification: default release build and default checks succeeded using installed
user settings, without manually injecting environment values and without Sokol.
All 294 movement checks passed. Two graphical clients ran the wall course with
5% packet loss: six entries/four chains each, 40 slide ticks each, remote stance
observed and zero unsafe peer poses. Corrections were 0.3%/0.2%; all stderr and
camera checks passed. Normal server/Vulkan executables now include pass 20.
The optional legacy backend was not built; its dependencies are not installed.

Remaining: remote extrapolation during longer snapshot gaps still moves straight
by velocity. Test collision clearance when a missing snapshot would otherwise
hide a wall contact; human visual feel validation remains pending.

## Pass 22 — remote extrapolation respects movement geometry

Issue reproduced: after two valid serialized snapshots, a remote moving at the
30 m/s cap extrapolated completely through a thin wall when its contact update
was missing. Constant-velocity display also skipped thin landing surfaces and
could send the upper hull through a ceiling.

Change: short remote extrapolation sweeps the current stance hull to its desired
position and closes the first obstruction. It does not guess remote inputs,
trigger movement abilities, or change the stored authoritative position/velocity.
The existing six-tick display horizon now lives in MOVEMENT_REMOTE in the tuning
file. Dead bodies remain still; the next authoritative snapshot resumes updates.

Verification: the pre-fix thin-wall assertion failed; all 303 checks now pass.
New cases cover thin wall crossing, standing/crouched falls, ceilings, horizon
freezing, update recovery, unchanged stored snapshots, unobstructed flight and
dead bodies. Actual two-client Vulkan course also passed with 5% packet loss plus
explicit 20-tick remote-update gaps every 120 ticks (`-RemoteGaps` on the build
harness). Both clients reached the capped extrapolation horizon and had zero
sampled unsafe remote poses, four airborne chains and 40 slide ticks. Client/server
stderr and camera checks passed. This test-only entity-record filter leaves owner
reconciliation and other snapshot data intact; normal builds compile it out.

Remaining: between two valid remote snapshots, linear interpolation can still
cut across an outside corner even though both endpoints are clear. Reproduce and
constrain that path next. Human visual feel validation is still pending.

## Pass 23 — remote corner interpolation uses verified clear bends

Issue reproduced: two clear serialized snapshots on adjacent sides of a box
produced an intersecting remote hull at intermediate render times. The same
failure occurred on rotated geometry.

Change: when the straight segment is obstructed, remote presentation tests a
short two-leg path using the received headings, plus cardinal alternatives for
stopped endpoints. Both entire legs must be clear with the interpolated stance;
the shortest acceptable route is traversed by distance, without a position step
at the bend or endpoint. The maximum inferred detour ratio is centralized in
MOVEMENT_REMOTE. Clear straight paths retain their original interpolation.

Verification: pre-fix corner regression failed. All 315 checks now pass, including
61 render samples each at three wall angles, continuity/exact endpoint checks,
stopped headings, an unexplained through-wall crossing, and unchanged clear
linear interpolation. Two real Vulkan clients completed the tunnel with 5% loss
and repeated 20-tick remote record gaps. Both crouched/slid, refused to stand
under cover, cleared the tunnel and observed remote stance smoothing with zero
unsafe peer poses. Both reached the extrapolation horizon; stderr and camera
checks passed. The outside-corner paths have automated geometric verification;
they have not yet received human visual assessment.

Limit: when no short clear bend exists (teleport, respawn, multiple obstacles),
the fallback holds at the first obstruction until the newer endpoint is due;
it cannot reconstruct unknown input. It can therefore jump to that endpoint.
Next separate actual respawns/large discontinuities from ordinary interpolation
so a newly spawned body is not drawn traversing its old movement history.

## Pass 24 — remote respawn and teleport history boundaries

Issue reproduced: after a dead snapshot followed by a respawn, interpolation
placed the living body along the departed body's route instead of at its spawn.
Large Blink/round-reset displacements could similarly be treated as movement.

Change: respawn and travel beyond the physical displacement budget reset the
remote interpolation history. The budget scales with actual snapshot separation,
the horizontal/upward limits, received falling velocities and gravity, with a
centralized half-metre tolerance. Falling remains uncapped; legitimate movement
through long packet gaps is not mistaken for a teleport. Duplicate/late packet
rejection still runs first, so old data cannot resurrect the previous body path.
No wire format or server movement changes were needed.

Verification: the pre-fix respawn assertion failed; all 322 checks passed after
the fix. New tests cover spawn placement, late pre-respawn data, immediately
resumed interpolation, horizontal and vertical teleports, full-speed travel and
fast falls across long gaps. Two Vulkan clients completed the wall course with
5% loss and repeated remote-update gaps: six entries/four chains/40 slide ticks
each, capped extrapolation observed, zero unsafe peer poses. All stderr and
camera checks passed. Lifecycle cases are serialized-snapshot tests; the live
course is a movement regression, not a scripted respawn visual test.

Remaining: the wall bank/stance easing is stable across frame rates, but the
older landing-camera spring still uses a single explicit frame step. Test long
frames after a high-momentum landing so a hitch cannot produce camera oscillation
or a large dip. Human visual feel validation remains pending.

## Pass 25 — landing camera stays stable through long frames

Issue reproduced: a 250 ms frame after a maximum landing kick made the existing
single-step spring gain energy and produce a large camera dip. Wall-run/slide
chains expose this adjacent camera path when they land, so it is part of movement
stability rather than an unrelated camera redesign.

Change: landing dip uses the exact damped-spring solution, including underdamped,
critical and overdamped tuning. Existing spring/impact values moved into
MOVEMENT_CAMERA with units/comments and validity guards. The landing trigger and
kick amounts are unchanged; zero/negative delta does not advance the spring.

Verification: the extracted original integrator failed the hitch-energy test.
All 337 checks passed with the fix, covering energy decay at 10/30/60/144 FPS,
identical frame-partition response, mixed hitches, resting state and multi-second
settling. The entire suite also passed against temporary critical/overdamped
staged tuning, then the normal config was restored. Actual Vulkan course with
5% loss completed six entries/four chains/five wall jumps/40 slide ticks, 0.2%
corrections, clean stderr and clear-camera assertions. Default release server and
Vulkan binaries were refreshed; all default package checks passed.

Remaining: active wall runs detach on reverse input, but the entry predicate
does not yet apply that same direction check. Verify an airborne player braking
against their travel at first contact cannot get a one-tick boosted attachment.
Human visual feel assessment remains pending.

## Pass 26 — reverse input consistently declines wall attachment

Issue reproduced: pressing against travel at first airborne contact still granted
an entry boost and a one-tick wall run, even though the same input detached an
already active run. A steep inward approach could also mask an opposed wish
when compared against the pre-contact velocity.

Change: entry tests the wish against the surviving wall tangent using the same
reverse threshold as sustain. Rejected entry applies normal airborne braking,
creates no artificial lock, and can attach immediately when forward input returns.
Jump/grace priorities and the existing reverse threshold are unchanged.

Verification: the pre-fix first-contact braking assertion failed. All 343 checks
passed after the fix, including steep approach, both threshold sides, clearance,
momentum braking and immediate recovery. A real Vulkan client completed the
angled-wall route with 5% loss: 29 attached ticks, one entry and a successful
outward exit, 0.3% corrections, no stderr or camera-clearance failure.

Remaining: directed edge cases are extensive but do not yet stress combinations
of angle, approach speed, rise/fall and changing jump/crouch/reverse input over
long sequences. Add a deterministic matrix with physical/state invariants to
look for interactions the individual fixtures miss. Visual feel is still pending.

## Pass 27 — deterministic combined movement stress and wire replay

Untested area: individual fixtures covered each mechanic, but not long sequences
mixing wall angle/side, entry speed, upward/downward motion and changing input.

Change: add a repeatable 216-case matrix (six angles, both sides, three speeds,
three vertical velocities and two approach angles), each running 240 ticks with
quantized forward/reverse/release/jump/crouch input. Every tick checks physical
clearance, finite positions/velocities, speed limits and mutually valid movement
states; sustained runs must preserve horizontal speed. Thirteen distributed
cases additionally round-trip inputs and delayed owner snapshots through the
actual serializer and prediction reconciliation paths.

Verification: all 346 top-level checks passed, including 51,840 stress ticks,
6,372 attached ticks, 376 wall jumps, 819 slide ticks and 5,858 sustained momentum
checks. The 3,120 serialized replay ticks had no position/velocity/state drift or
prediction corrections. No production movement defect was exposed by this pass.
The initial coverage-count assertion expected 1,000 slide ticks; the fixed route
produces 819, so that coverage floor is 500 (physical assertions are unchanged).
A real Vulkan short-wall route with 5% loss completed 42 attached ticks and a
natural edge exit, 0.2% corrections, clean stderr and camera assertions.

Remaining: ordinary air steering still has a literal reverse threshold while
wall entry/sustain and slides read the centralized value. They currently agree
at -0.25, but tuning that field would split their behavior. Remove that duplicate
and verify a non-default tuning, while continuing to keep visual feel unverified.

## Pass 28 — one reverse threshold across air, wall and slide movement

Issue reproduced under non-default tuning: WALLRUN.reverse_dot already controlled
wall entry/sustain and slide braking, but air steering still used a literal -0.25.
Changing the config to -0.5 made an input retain momentum on a wall but brake in
ordinary flight. The new threshold-relative air test failed against that variant.

Change: air steering reads the centralized threshold and uses the same boundary
as wall/slide behavior. Its config comment names all three uses, and a compile
assert bounds the cosine to the reverse hemisphere. Default tuning stays -0.25.

Verification: all 348 checks passed at default and temporary -0.5 tuning,
including the 51,840-tick stress matrix and 3,120 serialized replay ticks for each.
Temporary staging was restored before the game build. Two Vulkan clients ran
the wall course with 5% loss: six entries/four chains/40 slide ticks each, and
four/five wall jumps respectively. Remote stance had zero unsafe poses, clean stderr and camera
assertions. No production tuning values changed.

Remaining: geometric/runtime verification is strong, but the active camera bank
and rendered course have not had a successful recent visual inspection because
native desktop capture/input previously failed. Retry that explicit validation
path and keep any limitation visible rather than calling automated state checks
a visual playtest.

## Pass 29 — tuning safeguards and a repeated visual-access check

Visual attempt: the playable course rebuilt after all 348 checks and reached
its Vulkan lobby. Native activation failed twice, including refreshed window
selection, with `GetCursorPos failed: Access is denied (0x80070005)`. No visual
movement claim is made. The owned client was deliberately terminated after the
failure; its launcher reported exit -1 and cleaned up its server/port. That was
controlled cleanup, not a spontaneous game crash. No desktop permissions changed.

Independent improvement: tuning could still admit head-on/floor contacts, remove
entry/jump speed, disable face matching accidentally, or make camera/slide easing
diverge. Added compile-time validity checks for those domains without changing
any default value. The reusable `tests/check_movement_tuning.ps1` first runs the
behavior suite, then mutates only its ignored staging copy and verifies ten
invalid configurations fail specifically on a compile-time assertion. A finally
block restores the staged configuration even on failure.

Verification: all 348 checks and ten invalid-config checks passed. A real Vulkan
inside-corner route with 5% loss completed 30 attached ticks and a safe exit,
0.2% corrections, clean stderr and camera-clearance assertions. The updated notes
also document the remote-gap and invalid-tuning runners.

Remaining: sustained contact updates the normal on shallow face changes, but
only collision currently turns the velocity. A gently receding joined wall may
therefore be followed briefly and then lost despite valid input. Test connected
inside/outside bends, continuity and momentum next. Visual feel remains blocked
by the native desktop access failure, while automated/runtime work can continue.

## Pass 30 — continuous shallow wall bends and rounded player contact

Issue reproduced: a joined outside bend dropped the run and reduced 12.65 m/s
travel to about 3.13 m/s at its seam. Three causes were isolated: square horizontal
padding made a false protruding cap, a probe normal could come from a deep
endpoint inside the wrong overlapping box, and sustained movement did not turn
its velocity onto a receding face unless a collision forced it.

Changes: player cylinder samples use rounded horizontal solid padding and radial
corner normals; floor containment, vertical treatment, tower collision and the
default padding of non-player callers keep their existing paths. This adjacent
world-query option is necessary to remove the false movement ledge, not a map or
combat redesign. Probes refine to the first blocked point before choosing a
normal. Valid shallow contact projects velocity onto the new tangent at unchanged
horizontal speed; positions are never repositioned to the wall.

The course now includes a west joined bend, selectable with `-Section Bend` or
`-Geometry Bend`. Its autoplay requires one continuous attachment across the
join, preserved speed and an outward jump after crossing. HUD/launch instructions
include the new section.

Verification: all 515 checks passed. Fifty-four bend combinations cover both
inside/outside angles, three world orientations and 6/12/25 m/s approaches, with
attachment, clearance, speed and position continuity checks. Rounded corner
radius tests also confirm other callers retain their previous padding. The
51,840-tick stress matrix remains clear, and a new 600-tick serialized bend route
crosses with zero drift/corrections alongside the existing replay routes.

Actual Vulkan bend run with 5% loss: one continuous 74-tick attachment, entry and
minimum speed both 8.022 m/s, verified outward jump, 0.2% corrections. Two clients
then completed the corridor with 5% loss plus repeated 20-tick remote-update
gaps: both had six entries/four chains/five jumps/40 slide ticks, zero unsafe
remote poses, and 0.2%/0.3% corrections. Stderr and camera checks passed. All three
normal executables were refreshed and default package checks passed.

Remaining: lockout is still based on normal/plane proximity rather than a distinct
wall identity. Test whether jumping between separate coplanar short walls is
incorrectly treated as re-grabbing the departed wall, while preserving lockout
across connected shallow faces. Native visual assessment remains unavailable as
recorded in pass 29; numerical camera and live render checks are not a substitute.

## Pass 31 — distinct wall identity and short-segment continuity

Reproduced two lockout errors: a separate coplanar short wall inherited the
departed wall's lock, while a connected bent face could escape it by moving
beyond the old plane tolerance. Static contacts now carry a solid index and
departure records the touching component as a bit mask. Rotated-box separating
axes distinguish real joins from overlapping axis bounds. Opposite-facing
contacts remain immediately eligible; floor/ore contacts retain the plane fallback.
Join tolerance and same-solid corner matching are centralized with validity guards.

The new west Segments course exposed issues missed by the first unit fixture.
One live attempt dropped the incoming rounded cap; allowing same-solid curvature
then followed the outgoing cap behind the wall. A trailing radial contact now
releases when input points away, preserving the forward velocity and grace time.
Probes select the nearest body sample rather than the first sample in array order,
so a farther cap cannot override the flat face beside the player. Incoming and
outgoing end-cap regressions both pass without repositioning the character.

Network changes are required for authoritative replay of the new lock identity:
protocol 23 carries three additional owner bytes. Worst snapshot size is 1382 of
1400 bytes; entity capacity remains unchanged. Bounds, mask bits, truncation,
old-protocol rejection and exact movement-state round trips are tested. The
optional world-query output only exposes the solid already selected by collision.

Verification: 544 behavioral checks and 12 invalid-tuning checks passed, including
the existing 51,840-tick stress matrix and five 600-tick serialized routes with
zero drift/corrections. Actual Vulkan Segments run with 5% loss: two entries,
second entry during the first wall's lock, 37 attached ticks and a verified
outward jump at 9.47 m/s; 0.2% corrections. Two corridor clients with 5% loss and
20-tick remote gaps each completed six entries, four chains, five jumps and 40
slide ticks; zero unsafe remote poses and 0.3%/0.2% corrections. Stderr and live
camera assertions passed. All three normal binaries were rebuilt; package checks
and diff whitespace checks passed.

Remaining: incoming/outgoing rounded-cap coverage is still concentrated on one
axis and speed. Expand across rotated walls, both directions, grazing offsets
and high speed; verify that probe sample selection stays stable at those edges.
Human visual feel remains unverified for the desktop-access reason in pass 29.

## Pass 32 — physical wall faces at rounded collision caps

The first rotated-cap matrix reproduced 26 early detachments in 96 cases. The
rounded player padding sometimes supplied a tangent that sent a grazing run
away from the actual flat wall. Selecting the nearest sample alone did not solve
that rotation/speed-dependent behavior.

Wall-run entry and sustained contact can now resolve a padded corner to an
adjacent physical box face. Selection requires the entire collision hull to
already clear that face, the ordinary probe reach, the configured corner cosine,
and a tangent better aligned with input. Steep/unknown contacts retain their
normal. The character is never repositioned; rounded collision geometry and
its blocking response remain intact. No new tuning knob or protocol change.

Verification: 553 checks passed. The cap matrix now covers 368 cases across four
rotations, both travel directions and wall sides, three clearance gaps, 4–30 m/s
and parallel/inward approaches. All preserve speed, clearance and continuous
position through entry, sustained contact and forward departure with grace;
188 entries exercise raw radial contacts. The original failing 96 cases remain
included. Boundary cases at minimum speed and maximum reach use parallel grazes:
an inward trajectory can cross the side-plane clearance before reaching a cap,
so requiring uninterrupted side attachment for that different collision would
be an invalid fixture assumption. The speed invariant permits ordinary air
acceleration after departure while prohibiting any loss.

Guard regressions cover a face behind the hull, beyond reach, head-on input,
unknown identity, floors and steep normals. Existing stress/bend/replay tests
also pass. Actual Vulkan runs with 5% loss: Segments reached the second wall
during lockout, ran for 39 attached ticks and jumped outward at 9.47 m/s; Bend
kept one 74-tick run and all 8.022 m/s through its seam. Corrections were 0.2% and
0.3%, with clean stderr and live camera checks. All normal binaries and package
checks were refreshed successfully.

Remaining: sustain input rejection still compares against the previous wall
normal and velocity heading before following a new face. Test outward/reverse
input exactly as a shallow seam changes those directions. Visual feel remains
unverified as recorded in pass 29.

## Pass 33 — judge bend input against the current contact

Reproduced a one-tick error in six rotated seam fixtures: outward or reverse
input was accepted using the previous face/heading, then velocity was steered
onto the new face before the next tick could reject it. The converse also exists:
input sustainable on the new face could be rejected by the old one.

Sustained movement now resolves the current contact and its prospective tangent
before judging input. Rejection preserves the incoming velocity; acceptance
still projects at unchanged speed. A valid new contact is recorded before
departure so the grace jump and lock identity correspond to the face actually
beside the player. Missing/incompatible contacts retain their previous grace
behavior. No tuning, protocol or unrelated system changes.

Verification: 560 checks passed. Twelve seam fixtures cover both acceptance and
rejection, outward/reverse input and three world orientations; six follow-up
grace jumps check outward and forward components against the new face. Existing
368-case cap, 54-case bend, stress and serialized replay coverage also passes.
The new opt-in `-BendInput` autoplay identifies the live shallow transition and
submits input that the old face accepts but the current face rejects. With 5%
packet loss it observed immediate release after 38 attached ticks at unchanged
8.022 m/s, then a verified grace jump at 8.822 m/s. Corrections were 0.2%, stderr
was empty and live hull/camera assertions passed. All normal binaries were
rebuilt and package checks passed.

Remaining: an active jump press is still handled before sampling this tick's
wall contact, so a jump exactly on a bend may use the previous face even though
input-driven departure now uses the present one. Test that ordering while
preserving a jump at the very last contact tick. Human visual feel remains
unverified for the desktop-access reason in pass 29.

## Pass 34 — sample the current wall before an active jump

Reproduced: a jump on a shallow face transition still launched against the old
normal, giving the wrong outward/forward split even though total speed survived.
Active jump handling now samples the contact first and updates a compatible
face before launching. If contact has vanished or become incompatible, the last
valid wall still supplies the jump. A press retains priority over timeout and
outward/reverse/no-movement input; this avoids losing a last-contact jump.

Verification: 585 checks passed. Twelve rotated bend/input cases check exact
outward fraction, speed boost, upward launch, unchanged position and the new
connected-face lock. A missing-contact case also jumps on the timeout tick with
no movement input. Existing grace, chaining, stress, geometry and wire replay
coverage remains green.

The new `-BendJump` autoplay presses jump at the detected live face transition.
With 5% loss the Vulkan client used the current face, launched immediately at
8.822 m/s after 38 attached ticks, and recorded 0.3% corrections. The refactored
shared action harness also reran `-BendInput`: immediate speed-preserving release
and grace jump passed, with 0.2% corrections. Both runs had clean stderr and
passed live hull/camera checks. All normal binaries and package checks passed.
Only movement ordering, its tests and opt-in verification harness changed.

Remaining: the exact seam input and jump routes now have live checks, but the
serialized deterministic replay suite still exercises the ordinary bend route.
Replay both new action sequences through delayed, reordered and missing owner
snapshots to check the contact/lock state at the transition. Human visual feel
remains unverified for the desktop-access reason in pass 29.

## Pass 35 — serialized seam actions under transport disorder

Coverage gap: the new face-transition actions had unit and live tests, but the
deterministic serialized suite still used steady bend traversal. Added both
immediate outward release followed by a grace jump, and an active jump exactly
on the new contact. Input and owner snapshots pass through the actual wire
serializers and client-world reconciliation.

Verification: 600 checks passed. All seven 600-tick routes now compare velocity
and wall/slide/hop state on every tick, in addition to position and final state.
Each new seam route executes its action at tick 55 and receives 156 snapshots
with 3–24 tick delays: 71 arrive out of order, 36 scheduled updates are dropped,
and 31 are duplicated. Both retain exact movement state with zero positional
drift and zero corrections. Existing geometry/stress tests remain green.

The actual Vulkan seam-jump route with 5% loss also passed: current-face launch
at 8.920 m/s from 8.120 m/s, 38 attached ticks and 0.3% corrections, clean stderr
and live hull/camera assertions. This pass changes only tests and notes; normal
binaries remain the verified pass-34 builds because production code is unchanged.

Remaining: this transport test stays within the retained input history. An old
snapshot arriving after more than 128 prediction ticks may be replayed with
missing inputs and cause a hard correction. Test truly stale owner snapshots
after newer state has already been applied, including lock/grace state and
movement-related pad data. Human visual feel remains unverified as in pass 29.

## Pass 36 — reject stale snapshots before movement rewind

Reproduced a real discontinuity: applying a 219-tick-old attached-owner packet
after newer state had arrived moved the player backward 10.2963 metres and
rewound the render clock by 219 ticks. Prediction retains only 128 input ticks,
so replay from that obsolete state omitted part of the movement history.

The client now rejects older or duplicate full snapshots before they update the
clock, movement pads or owner prediction. The existing latest-server-tick value
is the ordering watermark; session reset clears it and the clock offset. This
adjacent network change is necessary for movement continuity: guarding only the
character reconciliation would still let stale pad state change later movement
and stale clock samples rewind remote rendering. Full packets are rejected
coherently; combat mechanics and wire layout are unchanged.

Verification: 609 checks passed. The original stale packet now produces exactly
zero displacement and zero clock change. Regressions also retain the current pad
set, prevent duplicate packets from clearing a predicted pad use, accept a
fresh server tick with an unchanged input acknowledgement, and accept tick zero
and lower ticks after session reset while rejecting their duplicates. All seven
serialized routes remain exact on every tick under the existing disorder matrix.

The new opt-in `-StaleOwner` harness replays an actual received packet after its
input history expires. Two Vulkan clients with 5% loss and remote-update gaps
both ignored a 190-tick-old attached snapshot without changing movement or the
render clock. Each completed six entries, four chains, five jumps and 40 slide
ticks, with zero unsafe remote poses and 0.3% corrections. Stderr and live
camera/hull checks passed. Normal server, Vulkan and test-client binaries were
rebuilt, and package/diff checks passed.

Remaining: the contact matrices focus on static boxes. Destructible ore uses the
fallback plane identity and different surface normals; exercise disappearing
wall contact, exposed node boundaries and subsequent grace/chaining behavior.
Human visual feel remains unverified for the desktop-access reason in pass 29.

## Pass 37 — exact contact normals on destructible ore cores

Ore collision is a union of analytic node spheres and, when exposed, a thin
cylindrical core. Reproduced a vertical core hit receiving the sloped normal of
a nearby surviving sphere that the player had not hit. The old normal lookup
searched with an extra node radius, allowing that unrelated sphere to override
the actual cylindrical contact and reject an otherwise valid wall entry.

Player movement queries now pass their exact collision padding to the ore normal
lookup. A sphere contributes a normal only if that padded contact actually hits
it; otherwise the exposed core supplies its radial horizontal normal. The
optional parameter preserves the previous nearest-node estimate for other
callers. This adjacent collision-query change is necessary to align wall-run
eligibility with the surface that blocked the player. Ore geometry, mining,
rendering and tuning are unchanged.

Verification: 633 checks passed. New tests cover the original core mismatch,
airborne momentum-preserving entry, 16 height/orientation combinations, and a
real sloping sphere whose normal must still reject a steep wall run. Removing
the contacted node/core preserves speed and grace; both a subsequent grace jump
and a jump on the destruction tick launch outward. Restoring the core cannot
bypass same-face lockout, while its opposite face remains eligible. The restored
face fixture also proves it can attach when the lock is cleared.

The updated real Vulkan game passed a two-client corridor run with 5% loss,
remote gaps and stale-owner injection: each had six entries, four chains, five
jumps and 40 slide ticks, zero unsafe remote poses, and 0.5%/0.2% corrections.
Stderr and live hull/camera checks passed. Normal binaries were rebuilt and
package/diff checks passed. Ore-specific behavior in this pass is verified by
the collision/simulation tests; the live corridor is a general regression run.

Remaining: add a playable ore-core section and a targeted live entry/jump route,
then exercise tower removal through authoritative snapshots. Distinct ore
towers still use the fallback plane lock rather than static-solid identity.
Human visual feel remains unverified for the desktop-access reason in pass 29.

## Pass 38 — playable ore course and curved-contact anticipation

Added the selectable Ore section, with a raised approach platform and a real
ore tower reduced to its surviving crown and exposed core. Both client and
server initialize/reset the same opt-in tower data; normal arena towers remain
unchanged. The manual launcher faces north and the HUD explains the approach.
The autoplay walks off the platform, attaches airborne, holds three attached
ticks and jumps outward through the normal input/network/controller paths.

The new traversal exposed a further movement issue: a straight tangent step
drifts outward on a curved surface, causing a valid core run to drop after two
ticks. Non-box contacts now anticipate a fraction of the observed normal turn
before choosing the next velocity tangent. The centralized `curve_lead` defaults
to half a tick and is compile-time bounded. Speed is preserved, position is never
repositioned, and swept collision still handles the movement. Actual contact
normals continue to govern input, jumping and camera bank. Static box faces keep
their existing tangent handling.

Verification: 641 behavioral checks and 13 invalid-tuning checks passed. The
playable approach fixture launches correctly; two 24-tick curved-core runs at
6 and 8 m/s retain attachment, speed and clearance. The eighth serialized replay
route executes the ore entry/jump with delayed, reordered, missing and duplicate
snapshots, retaining exact movement on every tick with zero corrections.

Actual Vulkan Ore run with 5% loss: one three-tick attachment at 8.23 m/s and a
verified outward jump at 9.03 m/s; 0.2% corrections, clean stderr and live
camera/hull assertions. This is now targeted runtime evidence for ore, in
addition to the previous collision tests. All normal binaries and package/diff
checks passed. The opt-in tower initialization hooks exist solely to make this
movement course reproducible across client/server joins and resets.

Remaining: test destruction arriving through an authoritative tower snapshot.
Tower node updates are currently applied after owner reconciliation, which may
replay movement against obsolete collision for that update. Distinct ore towers
still share the fallback plane identity. Human visual feel remains unverified
for the desktop-access reason in pass 29.

## Pass 39 — receive tower collision before owner replay

Reproduced an ordering bug: an authoritative packet could contain the last
attached owner state and the ore removal that happened later in that server
tick. Replaying subsequent inputs before applying those node bytes still used
the standing core. The regression produced 0.418723 m of positional error and
6.637311 m/s of velocity error, with incorrect departure grace timing.

Accepted snapshot tower updates now precede owner reconciliation, alongside
the already early movement-pad update. This adjacent snapshot-order change is
needed so replay uses the collision described by the packet. The stale-packet
guard still runs first, and wire layout and mining behavior are unchanged.

Verification: 645 checks passed. Serialized destruction fixtures cover continued
movement after contact loss and a subsequent grace jump. Both now retain exact
position, velocity, wall state and jump timing, and leave the owner clear of the
removed core. Existing static, curved, disorder and stale-packet tests pass.

The opt-in `-OreBreak` harness calls normal server mining after movement once the
course player has attached for three ticks; the ordinary dirty-tower snapshot
carries removal to the client. It is compile-time restricted to the Ore autoplay
section. In the real Vulkan run with 5% loss, the server mined at tick 72 while
the owner was attached, the client received removal with usable grace, and the
outward grace jump reached 9.032 m/s. Corrections were 0.5%, stderr was empty and
live hull/camera checks passed. All normal binaries and package/diff checks passed.

Remaining: static boxes have distinct connected-surface lock identity, while
separate ore towers still use normal/plane matching. Test distinct ore contacts
and same-core re-grabs under lockout before extending the identity representation.
Human visual feel remains unverified for the desktop-access reason in pass 29.

## Pass 40 — distinct ore identities in departure lockout

Reproduced: a second ore tower presenting a similar nearby face inherited the
first tower's plane lock, while a shallow turn around the same curved core could
escape that lock. Both contacts were independently proven eligible with the
timer cleared before testing the locked behavior.

Ore towers now receive stable contact identities after the static-box range.
The departure mask contains either the connected static component or one ore
tower bit; normal matching still permits the opposite face immediately. Mining
and rebuilding preserve tower identity. Curvature anticipation now explicitly
requires consecutive samples on the same ore tower, while static components
and unknown/floor plane fallback retain their existing paths.

The shared mask grows from 16 to 32 bits to cover all 15 boxes and seven towers.
Protocol 24 carries the two extra owner bytes: wall state is 29 bytes and the
worst full snapshot is 1384 of 1400 bytes, with entity capacity unchanged.
Client and server must both use protocol 24. Highest valid ore identity/mask
bits, invalid bits, previous-protocol rejection, truncation and full-capacity
packet round trips are included in the tests.

Verification: 651 checks passed. Separate towers attach during the old lock;
the departed core blocks a shallow curved re-grab; its opposite face and expiry
behavior still pass. The active new contact retains the old departure mask
until its own departure. All eight serialized routes remain exact, including
ore entry, destruction replay and the widened state.

Actual Vulkan ore-destruction run with 5% loss passed at 9.032 m/s on the grace
jump, with 0.5% corrections. Two protocol-24 corridor clients then each completed
six entries, four chains, five jumps and 40 slide ticks with remote gaps and
stale-owner injection; both reported zero unsafe remote poses. Stderr and live
camera/hull checks passed. All normal binaries and package/diff checks passed.

Remaining: retry native visual inspection, which has not been available since
the desktop-access failure in pass 29. Numerical and live state checks establish
movement invariants but cannot establish the subjective camera/movement feel.
Continue geometry edge coverage if desktop access remains unavailable.

## Pass 41 — short swept steps around fast curved walls

Reproduced: the exposed core lost contact at 18 m/s because a full tick turned
farther than the ordinary face-continuity tolerance. At 30 m/s a straight
tangent step could also drift beyond the short contact probe. A larger normal
tolerance and extra turn anticipation did not hold across orientations; those
experiments were discarded. Attachment reach and face tolerance remain unchanged.

Active ore runs now split XY travel into at most 0.10 m swept steps, configured
by WALLRUN.curve_step. Between steps the controller samples the same tower,
follows its actual normal and preserves speed using existing curvature lead.
Loss of contact exits with ordinary grace. Timers and gravity still advance once
per simulation tick. All movement remains collision swept, with no positional
correction. Static walls retain their previous sweep path. No wire layout or
unrelated systems changed.

Verification: 662 checks passed. A 224-case matrix covers 16 starting directions,
both travel directions and seven speeds from 4 to 30 m/s for all 120 attached
ticks (26,880 ticks total). It checks clear hulls, velocity, minimum real travel,
no excess displacement, continuous attachment and exact wall timers. Nine
600-tick serialized routes replay exactly; the new capped-speed ore route holds
24 wall ticks and jumps outward under delayed/reordered/lost/duplicate packets.
All 15 invalid-config cases were rejected, including zero/oversized curve steps.

Actual Vulkan ore course with 5% packet loss passed: 8.23 m/s entry, 9.03 m/s
outward jump, three attached ticks, 0.2% corrections and clean stderr/camera/hull
checks. This run exercises the shorter sweeps at ordinary entry speed. Normal
server, Vulkan and headless clients rebuilt; package and diff checks passed.

Native visual inspection was retried through the computer-use skill. Capture
showed no usable game view, and activation failed twice (with refreshed window
selection) with GetCursorPos Access is denied, 0x80070005. The owned playable
client was deliberately terminated; its launcher reported exit -1 and cleaned
up its server. Both stderr files were empty. No visual-feel claim is made.

Remaining: exercise capped-speed curved traversal in the actual networked
Vulkan game; it currently has automated geometry/replay coverage while the live
ore route enters at ordinary sprint speed. Also inspect entry during a collision
substep and transitions from ore to nearby static geometry.

## Pass 42 — live capped-speed curvature and input-buffer priming

Added the explicit OreFast stress fixture: after normal ore entry validation,
both endpoints seed the existing 30 m/s cap, then ordinary movement handles
curvature and the jump. The client follows its predicted heading, requires 24
attached ticks, checks speed every tick and measures a full circuit. The fixture
is compile-time opt-in, requires the ore autoplay course and excludes OreBreak.
It changes neither ordinary sprint speed nor the normal playable course.

The actual game exposed a transport issue absent from deterministic replay:
without loss the fast route passed; with 5% loss it released after four or seven
ticks. The platform-route unit test and a broadened 672-case geometry matrix
(three entry gaps, 16 orientations, both directions, seven speeds; 80,640 ticks)
passed. The server was consuming its first input immediately, never priming its
existing three-input jitter target. An isolated missing datagram could therefore
repeat old steering before redundancy recovered it; around a tight fast curve,
that stale direction correctly triggered the intentional-away exit.

Required adjacent server change: prime that existing target once before the
first input is applied. Authority waits two initial ticks (about 33 ms at 60 Hz),
while local prediction remains immediate. Steady-state simulation rate, queue
catch-up, wire format and long-underflow fallback are unchanged. The new server
test failed on startup before this fix. Afterward it recovers six missing
datagrams in three two-packet bursts through ordinary redundant sorted input,
applies all 180 inputs once and matches position, velocity, wall and hop state
exactly on every tick, including 24 fast wall ticks.

Verification: all 662 ordinary checks pass, plus the opt-in fast platform test
and real server input-queue test. Nine serialized routes remain exact. The live
Vulkan fast course now passes with 5% packet loss: 30.000 m/s entry and jump,
24 attached ticks, 12.203 radians of contact-normal rotation, clear hull/camera,
empty stderr and 0.2% corrections. Two ordinary corridor clients with loss,
remote gaps and stale-owner injection each retain six entries, four chains,
five jumps and 40 slide ticks, with zero unsafe remote poses and 0.2% corrections.
Normal server/Vulkan/headless builds, package checks and diff checks pass.

Remaining: test high-speed contact that begins inside the collision sweep,
rather than before it, and ore-to-static transitions. Packet gaps longer than
the existing redundancy/reserve can still require authoritative corrections;
this pass verifies recoverable two-packet gaps, not arbitrary network outages.
Native visual feel remains unverified for the access limitation in pass 41.

## Pass 43 — curved attachment inside a collision sweep

Reproduced: 180 of 748 eligible airborne approaches lost contact on the tick
after collision-driven ore entry. All fixtures start beyond the 0.14 m attach
probe, with an endpoint inside the swept collision hull. The ordinary sweep had
selected its longer step size before attachment and kept that schedule after
entering the curved wall, bypassing pass 41's shorter-step handling.

When collision starts an ore run, the solver now resumes only the unspent
portion of the tick with the curved step limit. The resumed call already has
that limit, so recursion cannot repeat. It does not reposition the player or
reapply timers/gravity. Buffered jumps that immediately leave remain on the
ordinary outward launch path. Static movement and protocol 24 are unchanged;
no unrelated systems changed.

Verification: 669 checks pass. All 748 approaches now stay attached for 24 ticks
at 18, 24 or 30 m/s across gaps, angles and both travel directions. Tests assert
clear hulls, preserved speed, bounded displacement, exact attached-tick count
and one gravity update per tick. A buffered-jump variant of every case verifies
one outward launch, consumed buffer/grace, departure lock and clear geometry.
The earlier 672 full-duration curve cases still pass. Ten serialized 600-tick
routes replay exactly, including a new 30 m/s collision-entry route; the real
server input-loss test still recovers all six missing datagrams exactly.

Actual Vulkan fast course with 5% packet loss passes at 30.000 m/s: 24 wall ticks,
12.203 radians of normal rotation, outward jump, clear camera/hull, empty stderr
and 0.2% corrections. This is the existing live curved-route regression; the
outside-probe collision-entry variants are verified by simulation and serialized
replay. Normal server, Vulkan and headless binaries rebuilt; package and diff
checks pass.

Remaining: ore-to-static transitions during a short sweep. The new mid-step
follow path currently demands the same ore identity, while the per-tick path
accepts a compatible neighboring face; verify that transition timing cannot
cause an avoidable detach/re-entry. Native visual feel remains unverified.

## Pass 44 — continuous curved-to-flat wall transitions

Reproduced: 704 of 960 tangent ore-to-flat crossings detached inside the short
sweep. The mid-step path required the same ore identity, while the ordinary
per-tick path accepted compatible neighboring faces. Crossing on a different
substep could therefore create grace/lockout, reset the timer, or add another
entry boost on the next tick despite a continuous surface.

Mid-step following now uses the same real-face resolution and compatibility
test as the per-tick path. A valid neighboring face keeps the run and receives
the new contact identity. Curvature anticipation remains limited to consecutive
samples on the same ore; transition onto the flat projects onto its real tangent
while preserving pace. Timers, lockout and entry boost are not restarted.

Added the opt-in OreSeam course variant, with a 20 m flat wall tangent to the
existing exposed core, manual launcher selection and HUD guidance. The autoplay
route validates one continuous 24-tick run, then an outward jump; after that
verified jump it releases steering so unrelated later course walls do not become
part of the seam assertion. The normal arena and protocol 24 are unchanged.

Verification: 683 checks pass. All 960 crossings now preserve one timer, no
departure lock/grace, unchanged speed and clear geometry across 16 orientations,
both directions, five seam offsets and six speeds from 4 to 30 m/s. The playable
platform route also passes. Twelve 600-tick serialized routes remain exact,
including ordinary-speed and capped-speed ore-to-flat transitions with delayed,
reordered, missing and duplicate snapshots. The server input-loss test passes.

Actual Vulkan runs with 5% packet loss passed at both speeds. Sprint-speed entry
crossed on wall tick 6 at 8.232 m/s and jumped at 9.03 m/s. The 30 m/s fixture
crossed on tick 2, retained that speed through tick 24 and jumped outward. Each
reported 0.2% corrections and clean stderr/camera/hull checks. Normal server,
Vulkan and headless binaries rebuilt; package and diff checks passed.

Remaining: reverse the transition (flat wall onto receding ore curvature), and
check whether input rejection on a newly sampled face is consistent inside a
sweep. Native visual feel remains unverified due the documented Windows access
failure; the new manual course is available for a future visual pass.

## Pass 45 — flat-to-curved continuation before a long step

Reproduced: 300 of 960 reverse seam cases lost the run at higher speeds. A flat
run still selected ordinary long steps; by the next tick, the receding core was
outside contact reach or past the face-continuity tolerance. Waiting until ore
was already the current contact was too late.

An active flat run now probes its projected XY endpoint to determine whether
ore curvature warrants the existing short sweep schedule. This forecast only
selects step size. Every actual contact still uses the original short probe,
real-face compatibility and swept collision. It cannot attach, pull the body,
or widen continuity tolerance. The short schedule follows the flat-to-ore
transition within the tick and retains one run without another entry boost.

Added an OreReverse course selection, north-side approach platform, south-facing
spawn and HUD directions. Its autoplay route follows three curved ticks after
the crossing, then jumps before reaching the unrelated back face of the attached
box. The capped fixture seeds 30 m/s on its first flat contact; normal gameplay
and the ordinary playable course do not receive that override. The fast unit
runner now exercises the selected seam direction as well.

Verification: 699 checks pass. All 960 cases pass in each direction, covering
orientation, travel direction, seam timing and speeds through the cap. A new gap
fixture proves that the forecast can see ore while the controller still exits
into free flight with grace, unchanged travel and momentum across the real gap.
Fourteen 600-tick serialized routes replay exactly, including normal and fast
reverse crossings. The real server redundancy/input-loss test also passes.

Actual Vulkan reverse runs with 5% loss passed. Normal entry was 8.022 m/s,
crossed on wall tick 12, kept one 14-tick run and jumped at 8.82 m/s. Capped entry
crossed on tick 4, kept one six-tick run with three curved ticks, and jumped at
30 m/s. Both reported 0.2% corrections with clear camera/hull and empty stderr.
Normal server/Vulkan/headless builds, package checks and diff checks passed.
No unrelated systems or protocol layout changed.

Remaining: deliberate outward/reverse input when the contact normal changes
inside a sweep. The main tick rejects such input before steering; verify the
mid-step path uses the same rule and retains the correct grace-jump normal.
Native visual feel remains unverified because of the documented desktop access
failure, although both seam directions now have playable course selections.

## Pass 46 — input release inside curved sweeps

Reproduced: all 88 outward-input fixtures continued steering around the core
when the next short sweep made their held input point away from the wall. The
opening tick already rejected this input correctly, but the curved substeps
only checked face continuity. They could therefore retain attachment and rotate
momentum after the input had become a departure command.

The opening tick and curved substeps now share the same input acceptance rule.
Each compatible substep records its actual contact normal and surface before
rejecting outward or reverse input. Rejection grants the ordinary departure
lock and grace window, preserves velocity, and still sweeps all remaining travel.
It does not advance timers again or apply a second entry boost. No tuning,
protocol, rendering, or unrelated gameplay systems changed.

Verification: 703 checks pass, including 88 outward and eight reverse cases
across orientations, directions and speeds. Each has a forward-input control
that remains attached, checks unchanged XY travel/pace and clear geometry on
release, then checks the next-tick grace jump uses the departure face. The cap
fixtures compute their contact expectation after opening-tick projection and
clamping: floating-point rounding can choose five or six short steps at exactly
30 m/s. The initial test incorrectly assumed the pre-tick step count in 16
cases; this was corrected without loosening normal or travel tolerances.

All existing seam matrices, serialized movement routes and server input-loss
checks pass. An actual Vulkan client completed the capped ore course with 5%
packet loss: one 24-tick run, retained 30 m/s, outward jump, 0.2% corrections,
clear camera/hull checks and empty stderr. Normal server, Vulkan and headless
binaries rebuilt; package checks and diff checks passed.

Remaining: exercise the new mid-sweep input release through serialized delayed
replay and the actual networked autoplay route. The current live run verifies
curved-following regressions, while the deliberate release is covered by shared
simulation tests. Native visual feel remains unverified due the documented
Windows desktop access failure.

## Pass 47 — networked curved input exits

Remaining from pass 46: deliberate mid-sweep departures were verified in shared
simulation, but live coverage only followed the curve with forward input. Added
an explicit OreInput autoplay variant that chooses a quantized wish accepted at
tick start and rejected at the first curved substep. It operates on a copied
character to select the input; normal gameplay never calls the fixture helper.
The real controller still performs the departure and jump.

The live route checks immediate release, unchanged horizontal velocity and full
remaining travel, exact lock/grace timers, the current departure normal, then a
next-tick outward grace jump with retained speed. It stops steering after the
verified jump. This test can run at ordinary sprint speed or with the existing
explicit 30 m/s entry fixture. Invalid flag combinations are rejected.

All 96 prior outward/reverse fixtures now also exercise delayed serialized
snapshots. The release arrives ten ticks late, followed by the jump, a duplicate
jump packet and the reordered old release. Position, velocity, wall state,
slide state and jump timing must remain exact after each delivery, without a
prediction correction. The suite passes 705 checks, the fast course fixture and
the server redundant-input loss test.

Actual Vulkan runs with 5% loss passed both variants. Sprint entry/release kept
8.232 m/s and the grace jump reached 9.032 m/s. Capped entry, release and jump
kept 30 m/s. Both exercised the input change after three attached ticks, reported
all release/travel/normal/jump assertions true and finished 600 ticks with 0.2%
corrections, clear camera/hull checks and empty stderr. Normal server, Vulkan
and headless builds, package checks and diff checks passed. No movement tuning,
protocol, or unrelated gameplay changed.

Remaining: check simultaneous jump priority over a mid-sweep departure and the
last valid/first expired grace ticks after this new release path. Native visual
feel remains unverified due the documented Windows desktop access failure.

## Pass 48 — curved jump priority and grace boundaries

Remaining from pass 47: only the next-tick grace jump had explicit curved-exit
coverage. Added simultaneous-press, held-press and every-grace-tick tests to all
96 outward/reverse fixtures. A fresh press must jump from the opening face before
the sweep can reject input; holding Space must never create a second press.
Each of the seven grace ticks launches once with the departed face and retained
pace. The eighth tick continues the exact no-jump trajectory, while retaining
the ordinary short input buffer for a future valid contact.

All 768 delayed boundary scenarios also serialize the release and jump/expired
press, deliver them late with a duplicate and reordered release, and require
exact position, velocity, movement state and jump buffer. The suite passes 713
checks. No controller changes were needed: pass 46's exit path uses the existing
jump timing correctly.

The OreInput live harness now accepts OreJumpTiming NextTick, LastGrace,
Expired or Immediate. Timings derive from WALLRUN.grace_ticks rather than a
second hard-coded grace duration. While waiting, it releases steering to isolate
timing from air-control effects and checks the grace counter on every tick.
Invalid combinations fail before building.

Actual Vulkan runs at 30 m/s with 5% loss passed all three added modes: delay 7
launched, delay 8 did not launch or boost, and delay 0 jumped before departure
without incrementing wall time. Each finished 600 ticks with 0.2% corrections,
clear camera/hull checks and empty stderr. The ordinary suite, fast-course and
server input-loss checks passed; normal server, Vulkan and headless builds,
package checks and diff checks passed. Changes are confined to test fixtures,
the explicit autoplay harness and these notes.

Remaining: physical airborne chains between separate curved cores, beyond the
existing direct-contact identity checks. Native visual feel remains unverified
due the documented Windows desktop access failure.

## Pass 49 — physical airborne chains between curved cores

Remaining from pass 48: distinct-core lockout was tested by moving a fixture
beside the second core. Added 288 measured physical chains with no character
pose changes during travel: three incoming speeds (8, 18 and 30 m/s), both travel
directions, 16 orientations and three gap travel times. Each course positions
the second core before the measured launch, then requires a real air gap,
attachment during the first lockout, three curved ticks and another outward
jump. Hull clearance, airborne state and momentum are checked throughout.

The initial follow-up-jump assertion used the previous tick's curved normal;
276 cases failed that stale-normal expectation even though the controller
launched correctly. The fixture now probes the actual compatible face at jump
time and checks both the locked normal and outward velocity against it. All
288 pass without a controller change. They also replay exact movement through
delayed snapshots, skipped delivery opportunities, duplicates and an older real
state delivered after a newer acknowledgement. No corrections are permitted.

Added the playable OreChain section and explicit autoplay route. Two 15 m
exposed cores leave headroom for both jumps; the second sits across the ordinary
sprint-speed launch path. This changes tower geometry only in the opt-in course
variant, using normal tower collision, rendering and snapshots. Both endpoints
rebuild the same fixture. The HUD and manual launcher describe the route.

Verification: 716 checks pass, including the physical matrix, serialized replay,
playable platform approach and real server redundant-input loss test. An actual
Vulkan run with 5% packet loss completed two entries and two jumps without
landing: 8.232 -> 9.032 -> 9.682 -> 10.482 m/s. There were ten airborne ticks
between cores; the second entry retained 14 ticks of the first core's lock.
The client finished 600 ticks with 0.2% corrections, clear camera/hull checks
and empty stderr. Normal server, Vulkan and headless builds, package checks
and diff checks passed. No normal-arena geometry, movement tuning or protocol
changed.

Remaining: extend the playable route to a sustained third curved attachment,
so repeated lock replacement and increasing altitude are tested beyond a single
transfer. Native visual feel remains unverified due the documented Windows
desktop access failure.

## Pass 50 — sustained three-core airborne chain

Remaining from pass 49: one transfer did not exercise replacement of the
previous departure lock across another curved attachment at increasing height.
Extended the playable OreChain route with a third exposed core north of the
second. Its positions now live in one course array, with a capacity assertion;
initialization, tests and autoplay derive the expected route length from it.
The normal arena remains unchanged.

The course test and live harness now require every core in order, three outward
jumps, no intervening landing, speed preserved through each curved run, and each
new attachment while the immediately preceding core's lock is still active.
Each jump must replace the lock with its own real tower identity and use the
current compatible contact normal. The HUD and manual course instructions now
describe all three cores.

Added serialized replay of the complete platform-to-third-jump route, including
missing delivery opportunities, delays, duplicates and out-of-order packets.
An additional attached snapshot from the third core is delivered after the final
jump so that departure and its replacement lock must actually replay. Movement,
velocity, wall state and jump timing remain exact with no corrections.

Verification: 717 checks pass, including all 288 two-core orientation/speed/gap
cases and the new full route. Simulation completes three jumps at 11.932 m/s
and 6.471 m above the floor. The actual Vulkan run with 5% packet loss matched:
three entries, three jumps, 20 airborne travel ticks, and both new attachments
with 14 lockout ticks remaining. Entry/jump speeds rose through 8.232, 9.032,
9.682, 10.482, 11.132 and 11.932 m/s. It completed 600 ticks with 0.2%
corrections, clear camera/hull checks and empty stderr. Normal server, Vulkan
and headless builds, package checks and diff checks passed. No movement tuning,
protocol or unrelated gameplay changed.

Remaining: buffered jump presses just before the second/third curved contact,
where attachment and departure can occur inside the same swept tick while the
previous core's lock is still active. Native visual feel remains unverified due
the documented Windows desktop access failure.

## Pass 51 — buffered presses on chained curved contact

Remaining from pass 50: the chain only jumped after spending three ticks on
each core. Added 960 buffered-transfer cases across 8/18/30 m/s, 16 orientations,
both directions and two physical gap lengths. They press on arrival, one/two/
three ticks before it, or four ticks before it (expired), after releasing the
previous jump. Every valid press must enter and jump in the same tick, consume
the buffer, retain momentum plus the one-time entry/jump boosts, and replace the
preceding core's active lock. An expired held press must attach without jumping.
Keeping Space held for three more ticks cannot jump again or restart lockout.

Each buffered/expired scenario also delivers the actual press and contact
snapshots late, followed by an older press and duplicate contact. Replayed
position, velocity, wall state and hop timing remain exact without corrections.
All cases pass with the existing controller; no movement changes were needed.

Added the explicit OreChainBuffer live variant. It selects the early press by
forecasting ordinary contact on a copied character, leaving actual movement to
the normal input/prediction/server path. The live test checks the buffer and old
lock each intervening tick, same-tick entry/jump on the third core, new lock,
outward velocity, speed and the subsequent held press. Normal manual controls
and gameplay do not run this fixture code.

Verification: 719 checks pass, including all 960 cases and the server input-loss
test. The actual Vulkan client with 5% packet loss pressed three ticks early and
reported same_tick_launch=true and replaced_lock=true at 11.932 m/s. It completed
all three jumps with 20 airborne transfer ticks, six observed attached ticks,
0.2% corrections, clear camera/hull checks and empty stderr. Normal server,
Vulkan and headless builds, package checks and diff checks passed. Changes are
confined to behavioral tests, opt-in autoplay and these notes.

Remaining: retry native visual inspection of the extended course and examine
camera easing across near-instant buffered transfers. Native visual feel is
still unverified due the previously documented Windows desktop access failure.

## Pass 52 — consistent combined camera easing

Retried native inspection with the computer-use skill on a fresh playable
OreChain build. Windows returned the Nexus Arena window, but capture showed
only an unusable dark background and activation failed with `GetCursorPos
failed: Access is denied. (0x80070005)`. Refreshing selection and retrying once
produced the same error. Stopped only that owned client; the launcher cleaned
its server, the deliberate stop produced exit -1, and both stderr files were
empty. No native visual-feel verification is claimed.

The camera review found a concrete issue despite that access failure. The
renderer adds ordinary strafe lean to wall tilt, but strafe lean used a linear
frame-sized step clamped to one while wall tilt used exponential easing. A
125 ms hitch instantly cleared residual strafe lean during wall entry. For
identical state and elapsed time, the regression differed by 0.065099 radians
(about 3.7 degrees) from split frames.

Moved the existing strafe gain (0.006 radians per m/s) and nominal easing rate
(8 per second) into MOVEMENT_CAMERA with comments and validation. The shared
strafe helper now uses exponential easing, matching the wall-tilt time model;
non-positive dt leaves it unchanged. Targets and normal movement physics are
unchanged. This adjacent camera change is necessary because both components
form the wall-running view. The debug overlay now shows total, wall and strafe
bank in degrees for later manual tuning.

Verification: 740 checks pass. Combined entry, departure, opposite-wall and
instant-jump phases agree within 0.000002 radians across frame partitions;
component bounds, unchanged aim direction, neutral settling and zero/negative
time are checked. All 17 invalid-tuning configurations fail as intended. The
live harness now checks component easing bounds and the rendered view basis
every frame.

Actual Vulkan runs with 5% loss passed the buffered three-core route and the
two-client corridor/slide route. The buffered jump retained 11.932 m/s. Each
corridor client completed 92 attached ticks, six entries, four airborne chains,
five jumps and 40 slide ticks, with visible remote crouch/slide state, smoothed
poses and zero unsafe poses. All runs reported 0.2% corrections, clear camera/
hull checks and empty stderr. Normal server, Vulkan and headless builds,
package checks and diff checks passed. No protocol or collision behavior changed.

Remaining: camera/movement transitions under a real authoritative correction,
rather than only exact deterministic replay, and continued edge-case checks.
Native visual feel remains unverified because desktop activation is denied.

## Pass 53 — smooth real wall-contact corrections

Remaining from pass 52: most replay checks had identical client and authority
states. Added 768 genuine missed/false-contact cases on flat walls and curved
cores: 16 orientations, both directions, 8/18/30 m/s, and ordinary movement or a
jump during the disagreement. The client starts 0.2 m nearer/farther from the
wall; a delayed serialized authoritative state must replay the remaining inputs
to exact position, velocity, wall/lock state, slide state and jump timing.

This exposed an unnecessary visual snap in 256 cases. All corrections remained
below the existing 2.5 m hard-snap boundary (maximum 1.922 m), but the separate
one-metre smoothing cap discarded part of the correction immediately. The visual
offset now uses the same 2.5 m budget as the hard-snap boundary. Larger individual
corrections still snap; repeated ordinary corrections still have a bounded
accumulated offset. The limit and existing decay rate (16 per second) now live
in MOVEMENT_CAMERA. Non-positive render time leaves the offset unchanged.

This adjacent prediction change is required to keep ordinary wall-entry and
jump corrections smooth; physical authority, input replay, momentum and the
protocol are unchanged. Camera clearance still runs after render interpolation.
All 768 cases now preserve interpolated position at alpha 0/0.5/1, and the final
collision-checked eye changes by at most about 0.000001 m on reconciliation.
The offset decays without penetration or physical-velocity changes. Additional
checks cover the inclusive budget boundary, hard snaps just beyond it, repeated
correction accumulation and frame-partition-independent decay.

Added an explicit OwnerCorrection live fixture. It introduces only a local
prediction displacement along a clear flat wall; unchanged server simulation
and an actual received snapshot must recover it. The live run with 5% packet
loss corrected 1.200 m with render_jump=0.000000, unchanged momentum/wall state
and retained camera easing history. It then completed four airborne chains,
five wall jumps and 40 slide ticks. The expected extra correction raised the
reported rate to 0.3%; camera/hull checks stayed clear and stderr was empty.

Verification: 753 checks and the server input-loss test pass; all 19 invalid
tuning configurations are rejected. Normal server, Vulkan and headless builds,
package checks and staged diff checks passed. No normal gameplay fault injection
runs unless the explicit autoplay flag is enabled.

Remaining: corrections at joined corners or across occluded sight lines, where
camera clearance may need to constrain an otherwise continuous interpolation.
Native visual feel remains unverified because Windows desktop activation is
denied, as rechecked in pass 52.

## Pass 54 — camera correction clearance at grazing corners

Remaining from pass 53: correction paths around joined corners and occluded
sight lines. A new matrix found 640 failures in 768 shallow crossings of the
configured camera clearance around a box corner. Both endpoints were clear,
and the intersection could fit between every fixed-distance sweep sample.
This demonstrates a skipped clearance margin, not proven penetration of the
unpadded rendered wall. Clear paths outside that margin already behaved well.

The camera now computes the exact segment interval of each rotated padded box
and makes the existing sweep end inside the earliest intersection. Its existing
occupancy checks and bisection then stop the eye before that corner while still
checking floor and ore occupancy. The slab bounds match box_contains, including
its asymmetric lower Z tolerance. This adjacent camera change is needed because
wall-running corrections and interpolation can cross a corner even when their
endpoints are free. Player collision, momentum and network state are unchanged.

Verification: all 768 corner cases and their clear-path controls pass, covering
four intersection depths, three sample offsets, all corner quadrants and 16
orientations. Another 160 interval cases cover reversed, vertical, parallel,
stationary, inside-start and out-of-segment paths with non-default padding.
All 756 movement checks and the server input-loss test pass. Normal server,
Vulkan and headless builds, package checks and diff checks pass.

Actual Vulkan runs with 5% packet loss passed both the corner course (30 wall
ticks, verified corner exit) and OwnerCorrection corridor (92 wall ticks, six
entries, four chains, five jumps and 40 slide ticks). The 1.200 m correction
still reported zero render jump and unchanged momentum, wall state and camera
history. Camera/hull assertions stayed clear, and client/server stderr was empty.

Remaining: grazing clearance on curved ore and floor-union boundaries still
uses the sampled sweep. An occluded correction may necessarily shorten visual
interpolation to retain collision safety. Native visual feel remains unverified
because Windows desktop activation is denied, as rechecked in pass 52.

## Pass 55 — camera correction clearance on curved ore

Remaining from pass 54: the fixed-distance camera sweep could still skip a
shallow curved clearance intersection. The initial 768-path core/sphere matrix
reproduced 256 such misses. Added analytic intervals for exposed padded cores
and live padded node spheres, clipped to the same tower bound as point
occupancy. Sphere intersection arithmetic uses f64 to reduce cancellation;
positions remain f32. The camera chooses the earliest static-box or ore
intersection before its normal occupancy sweep and bisection. This adjacent
camera work protects wall-running interpolation around curved cover without
changing physical collision, tower damage or network state.

Expanded coverage to 2,304 grazing paths: both core and sphere shapes, 16
directions, both travel signs, four depths, three offsets and three translated/
rotated tower poses. Clear-path and destroyed-tower controls retain their exact
desired eye positions. Additional tests cover vertical core caps, tower-bound
clipping of nodes, hidden cores, dead node holes and static-wall/ore ordering.

Precision limit: a 0.02 mm-deep graze at x=130 m is only about one f32 world
coordinate ULP deep. Actual point occupancy toggles across neighbouring grid
cells; its first blocked sample can differ from the bisected clear eye by
3.0212 mm along the tangent. The test retains these cases with an explicit
4 mm contact-position tolerance and requires the returned eye to be free.
Every other case must agree within 1 mm. The boundary oracle densely samples
actual occupancy at 0.025 mm spacing around the ideal chord, independently of
the production interval calculation. This is a clearance-margin precision
limit, not evidence of crossing the unpadded rendered core or sphere.

Verification: all 765 movement checks and server input-loss checks pass. The
actual Vulkan buffered three-core course passed with 5% loss: three entries,
three jumps, two transfers during lockout, 20 airborne transit ticks and
11.932 m/s after the final buffered launch. Camera/hull assertions remained
clear, corrections were 0.2%, and client/server stderr was empty. Normal server,
Vulkan and headless builds, package checks and staged diff checks passed.

Remaining: the walkable floor union still relies on spaced camera samples;
short gaps or concave boundaries may need interval coverage too. Native visual
feel remains unverified because desktop activation is denied.

## Pass 56 — camera correction coverage across floor unions

Remaining from pass 55: short exits from the padded walkable floor union could
fit between camera sweep samples, even when both correction endpoints were
inside walkable volumes. The new 768-case matrix reproduced 640 misses, with
four gap widths, three sample offsets, 16 orientations, both travel directions
and both floor-array orders. These are gaps in the configured padded union;
the regression does not establish crossing unpadded rendered floor geometry.

Added connected interval coverage for all inward-padded floor boxes using the
same slab bounds as occupancy. Coverage starts at the physical camera anchor
and extends transitively through overlapping volumes; the first uncovered
interval becomes a candidate alongside static walls and curved ore. The normal
occupancy sweep and bisection still choose the clear eye. This adjacent camera
change keeps wall-running correction paths inside the allowed volume without
altering player physics, map construction or network state.

All 768 gap cases now stop within 1 mm of the first boundary with a free eye.
Paired controls add a bridging floor volume and retain the exact desired eye.
Additional tests connect all eleven floor boxes in reverse order, stop at a
late gap after a long overlap chain, and choose the earlier obstruction when
ore and a floor gap appear on the same segment in either order.

Verification: all 771 movement checks and server input-loss checks pass. The
actual two-client Vulkan corridor run passed with 5% packet loss and deliberate
remote snapshot gaps. Both clients completed 92 attached ticks, six entries,
four chains, five jumps and 40 slide ticks, with observed remote crouch/slide,
smoothed poses and no unsafe poses. Each reported 50 dropped remote samples
and 49–50 capped extrapolation ticks, with 0.2% prediction corrections. Camera/hull
assertions passed and client/server stderr was empty. Normal server, Vulkan
and headless builds, package checks and staged diff checks passed.

Remaining: the new grazing-path regressions are automated geometry checks;
exercise those exact correction paths in the running renderer, including an
occluded correction that necessarily shortens interpolation. Continue checking
transition stability at the documented f32 precision limit. Native visual feel
remains unverified because desktop activation is denied.

## Pass 57 — rendered clearance and release fixtures

Remaining from pass 56: grazing paths were covered by shared geometry tests,
but their exact constrained eye positions had not been fed through the running
renderer. Added explicit `-CameraClearance` corridor autoplay mode. It renders
five 48-frame phases: padded box corner, exposed core, live ore sphere, floor
gap and a two-metre correction occluded by a solid wall. Each phase starts
across its obstruction and decays the requested offset back to the anchor.
Camera cuts between the five separate fixtures are deliberate test setup.

This is a render-only fault fixture, not a claim that these particular offsets
came from an authoritative snapshot. It temporarily substitutes scene geometry
and a clear camera anchor, uses the real scene builder and clearance path, and
restores geometry/tower pointers before returning to simulation or networking.
Both scene view and GPU camera data must receive the same constrained eye.
The underlying networked corridor run continues; every fixture frame asserts
that character state (including momentum and wall state) and camera easing
history remain unchanged. Normal builds do not enable the substitution.

Verification: the real Vulkan run with 5% packet loss rendered all 240 fixture
frames. Constrained/clear counts were 19/29, 21/27, 21/27, 21/27 and 30/18.
Maximum contact-position errors were respectively 0.054, 0.143, 0.121, 0.064
and 0.195 mm. Every returned eye was free, and release introduced no camera
step larger than the requested offset step plus 1 mm. The simultaneous
corridor run completed 92 attached ticks, six entries, four chains, five jumps
and 40 slide ticks, with 0.2% corrections and empty client/server stderr.

All 771 movement checks and server input-loss checks pass. Normal server,
Vulkan and headless builds, package checks and staged diff checks pass. The
adjacent renderer wrapper exists solely to verify wall-running camera clearance
through actual scene construction; movement rules and tuning are unchanged.

Reproduce with `tests/run_wallrun.ps1 -BuildGame -Autoplay -CameraClearance`,
then `tests/run_wallrun_game.ps1 -PacketLoss`.

Remaining: combine an actual authoritative correction with an occluded or
grazing wall transition, rather than independent render-offset injection.
Continue testing precision and transition stability; native visual feel remains
unverified because Windows desktop activation is denied.

## Pass 58 — actual authority correction across an obstructing wall

Remaining from pass 57: the rendered clearance fixtures used synthetic visual
offsets independently of authoritative reconciliation. Added 288 serialized
correction cases: a locally displaced attached player predicts on the wrong
side of a wall, then receives an earlier authoritative state after 1/3/6 ticks.
The matrix spans 16 wall orientations, both directions and 8/18/30 m/s. Replay
must recover exact authoritative position, velocity, wall/lock state, jump
timers and slide state. All three tested interpolation alphas preserve the raw
render position, while the final eye stays clear on the authoritative side.
Every case releases camera constraints after offset decay without changing
physical movement. Maximum correction distance was 2.003832 m.

Added explicit `-OwnerCorrection -OccludedCorrection` live mode. It displaces
only local prediction two metres across the existing corridor wall. A separate
unfaulted simulation consumes the same actual sent inputs; an actual received
server snapshot must restore that state exactly. Unlike pass 57, normal scene
geometry and the actual predicted player drive every rendered frame. The new
render observation checks that the authoritative correction both constrains
and releases the eye. The synthetic camera fixture cannot be combined with it.

The live Vulkan run with 5% loss passed. The received correction was 2.000 m,
raw interpolation jump was zero, and authority/momentum/wall state and camera
easing history were restored or retained as appropriate. The camera required
a 1.789836 m shift at reconciliation to get back onto the authoritative wall
side; after frame decay, the largest rendered constraint was 1.391021 m. There
were 16 constrained and 1,110 clear observed frames. This deliberately injected
wrong-side error cannot preserve both the old view and collision safety; the
test explicitly accepts that necessary camera shift and does not describe it
as a snap-free normal wall transition. The unit matrix's largest forced eye
shift was 1.876676 m.

The live run still completed 92 wall ticks, six entries, four chains, five
jumps and 40 slide ticks. Expected prediction corrections rose to 0.3%; camera/
hull assertions passed and client/server stderr was empty. All 773 movement
checks and server input-loss checks pass, as do normal server, Vulkan and
headless builds, package checks and staged diff checks. Production movement,
camera collision and tuning are unchanged; adjacent hooks are opt-in test
instrumentation for real network and renderer verification.

Remaining: sustained wall-jump-to-slide routes under simultaneous jump/crouch
input and genuine collision changes still deserve broader physical/replay
coverage. Continue feel and edge-case passes. Native visual feel remains
unverified because desktop activation is denied.

## Pass 59 — sustained wall-jump, slide and buffered-hop routes

Remaining from pass 58: individual slide/wall transitions were covered, but
longer physical loops with simultaneous jump/crouch and held landing input
needed stronger coverage. Added 192 routes spanning 16 wall orientations,
both travel directions, 8/18/30 m/s and ordinary versus buffered-hop landings.
After initial setup, every route moves only through normal simulation/input;
there are no intermediate body teleports or velocity edits.

Each route must complete exactly four wall entries, four wall jumps, four
ordinary landings, four slides and three slide jumps. The buffered variant
also presses jump up to three ticks before each initial landing, verifies
exactly four immediate landing hops, then holds jump through the following
landing and early slide. Held input must not generate another hop. Wall jumps
press crouch simultaneously; the follow-on ground slide retains that held
crouch request. Collision-safe body and gameplay-eye checks run every tick.

Speed assertions check the exact configured capped wall-entry, wall-jump and
slide-entry boosts, unchanged slide-jump/landing-hop momentum, and the expected
drag on every ordinary slide tick. These distinguish preserving momentum from
accidentally adding repeated boosts. All routes also send full serialized
snapshots through delayed, missing, duplicate and reordered delivery, verify
that each transport condition actually occurred, and require exact position,
velocity, wall/lock state, jump timers and stance with zero corrections.

All 192 routes pass with zero route, momentum or replay failures. All 776
movement checks and the server input-loss test pass. Rebuilt and ran the actual
two-client Vulkan corridor with 5% loss and deliberate remote gaps. Each client
completed 92 wall ticks, six entries, four chains, five jumps and 40 slide ticks;
remote crouch/slide and smoothed poses were observed with no unsafe pose. Each
lost 49 remote samples, with 45/46 capped extrapolation ticks respectively, and
reported 0.2% prediction corrections. Camera/hull checks passed and client/
server stderr was empty. Staged diff checks passed. This pass changes tests
only; production code and tuning remain as verified in pass 58.

Remaining: make the sustained loop an explicit playable/live autoplay course,
including the buffered-hop variant, so these exact longer transitions can be
inspected through networked rendering. Native visual feel remains unverified
because desktop activation is denied.

## Pass 60 — playable and live sustained slide cycle course

Remaining from pass 59: the long wall/landing/slide routes were shared-physics
tests rather than an explicit networked course. Added the opt-in SlideCycle
section with a long wall and open apron, plus ordinary and buffered-hop live
drivers. Normal arena geometry is unchanged. The driver uses real sent inputs
and predicted movement, and checks exact capped entry/jump boosts, slide drag,
landing-hop momentum and counts after every simulated tick. Four completed
cycles require four wall entries/jumps, four landings/slides and three slide
jumps; buffered mode additionally requires exactly four landing hops.

The first two-client attempt exposed a harness startup bug: the course checked
the default body at the origin before prediction received its first authority
state. The new driver and observer now wait for prediction initialization.
Both rerun clients logged the correct clear spawn before starting. This was
test initialization, not a player collision or spawn-geometry change.

Verification: ordinary live Vulkan autoplay with 5% loss completed four cycles
at tick 437, with 11.712 m/s on the fourth slide. The buffered two-client run,
with 5% loss and deliberate remote gaps, completed at tick 572 on both clients,
with 11.846 m/s. Each buffered client recorded four landing hops, 12 attached
ticks and 159 slide ticks before completion. Each observed remote crouch/slide
and smoothed poses, with no unsafe pose; 100 remote samples were withheld and
102/104 extrapolation ticks were capped. Both runs stayed at 0.1% prediction
corrections, passed camera/hull checks and had empty client/server stderr.
The harness observes each course through 1,200 ticks to verify its final state.

All 776 movement checks and server input-loss checks pass. Normal server,
Vulkan and headless builds, package checks, manual course builds and staged
diff checks pass. Adjacent client hooks and runner recognition are opt-in
course verification only; movement tuning and normal gameplay are unchanged.

Manual launch: `tests/play_wallrun_course.ps1 -Section SlideCycle`.
Buffered live verification: `tests/run_wallrun.ps1 -BuildGame -Autoplay
-SlideCycle -CycleBuffer -RemoteGaps`, then `tests/run_wallrun_game.ps1
-PacketLoss -Clients 2`.

Retried direct visual inspection using the computer-use skill on the actual
manual launcher. The game window was returned, but capture showed an unrelated
dark background; activation again failed with `GetCursorPos failed: Access is
denied. (0x80070005)`. Fresh selection and one retry failed identically. Stopped
only the owned manual client; its launcher cleaned the server, both stderr
files were empty, and UDP 27126 was released. The resulting deliberate client
exit -1 is not a game regression. No manual visual-feel claim is made.

Remaining: native desktop access still blocks direct feel inspection. Check
whether opt-in engine frame capture can provide actual rendered course images
for visual review without depending on desktop activation, then continue
movement edge-case and feel passes.

## Pass 61 — air jumps and PR cleanup

The user redirected the work to adding air jumps and refining the PR, with no
extensive testing. This supersedes the proposed frame-capture investigation
and open-ended verification passes above.

Added one configurable extra air jump by default, refreshed on landing or
entering a new wall run. Each jump needs a fresh press. Ground contact, wall
contact and wall grace resolve first, preventing a press from spending two
jumps. The extra jump preserves horizontal velocity and raises vertical speed
to the configured minimum without reducing a stronger upward launch. Once
spent, the existing contact buffer remains available. The debug overlay shows
remaining/maximum air jumps; all new tuning is in movement_config.odin.

Spent air jumps are authoritative owner state, serialized and replayed with
jump timing. Protocol 25 adds one byte and rejects older endpoints. Matching
client/server builds are required; the compile-time snapshot budget remains
within 1,400 bytes. The timing pack/unpack names now distinguish the packed
timing byte from the full jump state.

Moved opt-in course geometry/configuration out of wallrun.odin into
wallrun_course.odin, preserving the fixtures and leaving the controller easier
to review. Updated controls, movement documentation and course instructions;
docs/MOVEMENT.md provides a review map and explicit validation profiles.
No unrelated gameplay systems were changed.

Focused validation: all 12 air-jump checks pass, covering momentum, recharge,
held input, exhaustion, ground/wall/grace priority, delayed and duplicate
snapshot replay, wire round-trip and protocol rejection. Release server,
Vulkan client and headless client builds passed. The actual Vulkan corridor
smoke test ran with the production one-air-jump profile and 5% packet loss:
600 ticks, 92 wall ticks, six entries, four chains, five wall jumps, 40 slide
ticks and 0.2% prediction corrections. The runner reported PASS. This checks
live movement integration; specific air-jump inputs are covered by the focused
checks, and no new subjective visual-feel claim is made.

The extended suite was not rerun for this pass. Its original wall/slide/contact
buffering scenarios now explicitly use AIR_JUMP_COUNT=0, followed by the new
focused checks with the production default of one. Existing autoplay routes
also default to zero to retain their timing assertions; -AirJumps 1 overrides
that profile. Manual courses and -AirJumpOnly -BuildGame -Autoplay default to
one. This distinction is documented rather than claiming the old contact
buffering assertions hold unchanged with an available air jump.
