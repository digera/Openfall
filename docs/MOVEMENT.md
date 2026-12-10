# Player movement

The controller supports momentum-preserving wall runs, wall jumps, slides and
one extra air jump. All gameplay tuning is in `src/movement_config.odin`.

## Jump rules

- A new key press is required for each jump.
- Ground and wall contact resolve before an air jump. Wall departure grace
  also wins, so a single press never spends two jumps.
- Landing and entering a new wall run reset the spent air-jump count.
- An air jump preserves horizontal velocity and raises vertical velocity to
  at least `AIR_JUMP.up_speed`, keeping stronger upward launches.
- A fresh airborne press uses an available air jump immediately. Once the
  budget is exhausted, the existing early-contact buffer remains available.
- `AIR_JUMP_COUNT` defaults to one; zero disables extra air jumps. Server and
  client builds must use the same movement tuning.

## Review map

| File | Responsibility |
| --- | --- |
| `src/simulation.odin` | Fixed-tick ordering, jump edges/budget, ground and vertical collision |
| `src/wallrun.odin` | Contact selection, wall motion, jumps, grace and re-grab locks |
| `src/slide.odin` | Slide momentum, stance and clearance |
| `src/movement_config.odin` | Shared tuning and validation |
| `src/camera_minimal.odin` | View basis, easing and collision-safe eye placement |
| `src/client_prediction.odin` | Authoritative replay and visual correction smoothing |
| `src/network.odin` | Explicit wire encoding and packet budget |
| `src/wallrun_course.odin` | Opt-in course geometry and diagnostic build flags |
| `src/client/wallrun_*demo.odin` | Opt-in live verification drivers |

Protocol **25** adds one owner-snapshot byte for spent air jumps. The jump
timing/held-key byte remains packed separately. Deploy matching client and
server builds; older protocol versions are rejected. The compile-time packet
budget remains below the 1,400-byte limit.

## Focused validation

```powershell
./tests/run_wallrun.ps1 -AirJumpOnly
./build.ps1 -Release
```

The focused checks cover spending/recharging the extra jump, held input,
momentum, ground/wall/grace priority and serialized prediction replay.

The extended `run_wallrun.ps1` suite retains the original wall/slide/contact
buffering scenarios with `AIR_JUMP_COUNT=0`, then runs the focused air-jump
checks with the production default of one. Existing autoplay routes also
default to zero extra jumps to isolate their original timing assertions;
`-AirJumps 1` selects the production movement profile. Combining
`-AirJumpOnly -BuildGame -Autoplay` uses one extra jump by default.

Manual courses use the production profile:

```powershell
./tests/play_wallrun_course.ps1
./tests/play_wallrun_course.ps1 -Section SlideCycle
```

Normal builds do not enable autoplay or fault injection. Historical pass
results and known verification limits are in `WALLRUN_NOTES.md`.
