# Auto Drop Bobber - Measured Proof

All numbers below were measured live in Fisch (`PlaceId 16732694052`) inside the Roblox client through the executor on 2026-12-29. They are not estimates.

## Files

| File | Purpose |
| --- | --- |
| `bench_bobber.luau` | Live harness: ABBA detection timing, output equality, compile and load timing. |
| `baseline_auto_bobber.lua` | Previous uncached direct-below version (state-5 fix applied). |
| `auto_bobber.lua` (repo root) | Optimized version under test. |
| `results/run1.json` ... `run3.json` | Three complete benchmark runs (raw per-call samples stripped). |
| `results/grid_scan.json` | 1,333-point output + aggregate timing comparison. |
| `results/live_validation.json` | End-to-end cast results (covered dock, shore close, dry-land fallback). |

## Method

- **Points:** `dock_covered` (body X/Z on the solid Moosewood dock, water hidden underneath), `open_water`, `shore_close` (land beside water), `pond_open`, `dry_land_far` and `dry_land_near` (inland, expects no target).
- **Order:** baseline -> optimized -> optimized -> baseline (ABBA) so machine drift does not favor one version.
- **Samples:** 2 passes per version x 120 timed calls = 240 samples per point per version, after 12 warmups per pass. Three complete runs were recorded; tables show the median of the three per-run values.
- **Timer:** `os.clock()` wraps only `api.detectAt(x, z, rootY)`. Cast network wait, state changes and bobber physics are excluded.
- **Equality:** every timed call is string-compared with the expected target (`mode`, `x`, `y`, `z`, `offset`). There were zero mismatches in all runs.

## Detection cost (milliseconds per call)

| Point | Baseline mean | Optimized mean | Speedup | Baseline p95 | Optimized p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| `dock_covered` | 0.0277 | 0.0086 | 3.23x | 0.0405 | 0.0153 |
| `open_water` | 0.0287 | 0.0064 | 4.46x | 0.0418 | 0.0084 |
| `shore_close` | 0.5746 | 0.1743 | 3.30x | 0.8566 | 0.2707 |
| `pond_open` | 0.0263 | 0.0058 | 4.52x | 0.0377 | 0.0109 |
| `dry_land_far` | 2.2927 | 0.7424 | 3.09x | 3.3276 | 0.9948 |
| `dry_land_near` | 2.2747 | 0.7355 | 3.09x | 3.2528 | 1.0278 |

Absolute cost is sub-millisecond for every case, including the worst path (inland where the close-water ring is fully searched). The practical win is largest exactly where the script spends the most work: dry land (`~2.29 ms -> ~0.74 ms`) and shore searches (`~0.57 ms -> ~0.17 ms`).

## 1,333-point grid equivalence

Fixed grid around Moosewood (`x = 282..402` step 4, `z = 186..354` step 4, ray-classified):

- Outputs identical on all 1,333 cases (`0` differences): 761 open-water below, 64 covered-water below, 61 close, 447 none.
- Aggregate detect time: `1052.4 ms -> 371.5 ms` (**2.83x faster**).

## Compile and load cost (milliseconds, one-time)

| Measure | Baseline p50 | Optimized p50 | Baseline p95 | Optimized p95 |
| --- | ---: | ---: | ---: | ---: |
| `loadstring(source)` only (60 samples) | 0.527 | 0.683 | 0.729 | 0.871 |
| compile + execute (12 samples) | 1.209 | 1.522 | 1.411 | 1.902 |

The optimized script is 4.5 KB larger (17,631 vs 14,447 bytes; 527 vs 429 lines) because it keeps cache management and a rotated-zone fallback. That costs about **+0.3 ms** one-time load at p50. A single shore close-search cast saves about `0.4 ms` and a dry-land cast about `1.6 ms` on average, so the extra load cost is repaid on the first such cast; every later cast keeps saving.

## Reproduce

Copy `auto_bobber.lua`, `bench/baseline_auto_bobber.lua` and `bench/bench_bobber.luau` into the executor workspace, then execute:

```lua
return assert(loadstring(readfile("bench_bobber.luau")))()
```

The harness leaves the optimized `auto_bobber.lua` loaded and active when it finishes.

## Notes on claims

- The script has **zero per-frame and zero idle work**: it does not connect to `Heartbeat`, `RenderStepped` or `Stepped`, and holds no polling loop. It runs only from the equipped rod's `values.state` property signal.
- One cast = one detect + one CFrame write. The only wait is for the bobber to unanchor (typically already true when state 5 arrives), bounded by `BOBBER_WAIT = 1.2 s`.
- Cast completion time is dominated by the game's cast request (`InvokeServer` ~0.24-0.28 s) and physics; the detector difference of ~0.02 ms on open water is below measurement relevance there. Optimization claims above are about script CPU, not game cast latency.
