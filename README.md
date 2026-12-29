# Fisch Standalone Helpers

Four independent client-side Luau scripts. Each file runs on its own with any executor; there is no shared library, no hub UI and no build step.

| Script | What it does | Toggle |
| --- | --- | --- |
| `auto_angler.lua` | Pins the reel bar to the fish during the reel minigame. | `RightShift` |
| `auto_shake.lua` | Presses the shake prompt at the fastest rate the game allows during a cast. | `RightShift` |
| `auto_progress.lua` | Accelerates reel progress (validated in-game mechanics). | `RightShift` |
| `auto_bobber.lua` | After **your** cast, moves the bobber onto water directly below your body (including water under solid cover), or to close water if none is below. Never casts for you. | `RightShift` |

Each script has `ENABLED` and `TOGGLE_KEY` at the top. Executing a script again unloads its previous copy first (`getgenv().__<Name>Unload`), so nothing stacks.

## Auto Drop Bobber

What happens on every cast you make:

1. The script waits for rod state `5` (Searching) and for the bobber to be unanchored (left the rod). State `4` (Casting, bobber still attached to the rod tip) is ignored.
2. **Water directly below body:** bobber is moved to your exact X/Z at `waterTop + 1.5`, then settles onto the water. Solid cover with real water underneath (dock, pier, bridge, overhang) is allowed. Dry land is rejected.
3. **No usable water below:** nearest water within 3 studs is used (with up to 1 stud push-in toward the water).
4. **No water below or close:** nothing is written; your cast lands exactly as the game intended.

It never writes to the character, `HumanoidRootPart`, camera or facing, and never invokes the cast remote.

### Live verification (optimized build, Fisch PlaceId 16732694052)

- **Covered dock (solid deck at y=131, water surface at y=126.79):** 3/3 casts reached Luring with the bobber at the exact body X/Z (318.61, 219.06), settled at y=126.58, facing delta `0`, body delta `0`. State 5 -> 6 in 96-133 ms after the state change.
- **Shore, no water below (body 357.5, 237.4):** close target 2.5 studs away at (355.07, 238.0), reached Luring in 342 ms.
- **Dry land (body 370, 237.4):** `noWater` incremented, `placedBelow` / `placedClose` did not, bobber followed the game's normal cast onto land untouched.
- **1,333-point grid scan:** identical outputs to the pre-optimization version on all points (761 open below, 64 covered below, 61 close, 447 none).

### Measured optimization proof

Live benchmark, three runs, 240 samples per point per version, ABBA load order (median of runs; `os.clock` wraps `detectAt` only):

| Point | Baseline mean | Optimized mean | Speedup | Optimized p95 |
| --- | ---: | ---: | ---: | ---: |
| Dock over water | 0.0277 ms | 0.0086 ms | 3.23x | 0.0153 ms |
| Open water | 0.0287 ms | 0.0064 ms | 4.46x | 0.0084 ms |
| Shore (close search) | 0.5746 ms | 0.1743 ms | 3.30x | 0.2707 ms |
| Pond | 0.0263 ms | 0.0058 ms | 4.52x | 0.0109 ms |
| Dry land, far | 2.2927 ms | 0.7424 ms | 3.09x | 0.9948 ms |
| Dry land, near | 2.2747 ms | 0.7355 ms | 3.09x | 1.0278 ms |

- 1,333-point grid aggregate: `1052.4 ms -> 371.5 ms` (2.83x), zero output differences.
- One-time load (compile + execute): p50 `1.209 -> 1.522 ms`, p95 `1.411 -> 1.902 ms`. Compile-only p50 `0.527 -> 0.683 ms`. The optimized file is 4.5 KB larger; the extra ~0.3 ms is repaid by the first dry-land or shore cast.
- Idle cost is zero loops: no `Heartbeat` / `RenderStepped` / `Stepped` connections; work starts only from the equipped rod's `values.state` signal.

Verdict: the script is optimized for its work profile (one small detection per cast, no idle CPU, bounded waits, single placement write). The measured proof supports the CPU/load claims above; it does not claim the game's own cast latency is faster, since that is dominated by the server round-trip (~0.24-0.28 s) and physics. Full numbers, raw runs and method: [`bench/README.md`](bench/README.md). Design details: [`docs/auto_bobber.md`](docs/auto_bobber.md).

## Repository layout

```
auto_angler.lua        standalone reel helper
auto_shake.lua         standalone shake helper
auto_progress.lua      standalone progress helper
auto_bobber.lua        standalone bobber placement helper (optimized)
docs/auto_bobber.md    technical notes for Auto Drop Bobber
bench/                 baseline, live benchmark harness, measured results
```

## Running the benchmark again

Copy to the executor workspace:

- `auto_bobber.lua`
- `bench/baseline_auto_bobber.lua`
- `bench/bench_bobber.luau`

Then execute this in-game:

```lua
return assert(loadstring(readfile("bench_bobber.luau")))()
```

The harness reloads both versions, validates that their outputs match, prints the load/detection timings from its return value, and leaves the optimized `auto_bobber.lua` loaded.
