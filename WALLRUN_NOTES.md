# Wall-running development log

## Pass 1 — shared movement and playable course

Goal: shared, predicted wall running with momentum-preserving entry, curved
gravity, outward/forward jumps, same-face lockout, opposite-wall chains,
coyote jumps and an eased camera bank.

All tuning lives in `src/wallrun.odin` in `WALLRUN`. The opt-in course uses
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
