# Auto Drop Bobber - Technical Notes

`auto_bobber.lua` is a standalone, client-side Fisch helper. It does not cast for you. It listens for **your** cast and, once the bobber has left the rod, moves that bobber to the best water position around your body.

## Behavior

Priority order for every cast:

1. **Directly below your body (preferred).** Target X/Z is your `HumanoidRootPart` X/Z exactly. If there is fishing water under your feet, the bobber is placed straight down at `(rootX, waterTop + 1.5, rootZ)`.
   - Solid cover over real water is valid: docks, piers, bridges, overhangs. The player can be standing on solid ground while the water surface sits underneath it. The ray from above will hit the cover first; the detector then verifies that the water surface itself is not buried in solid map geometry and accepts it.
   - Dry land is rejected. If the fishing-zone surface point is inside terrain/map geometry, no target is returned.
2. **Close water.** If nothing usable is directly below, the script checks rings up to `CLOSE_RADIUS` (3.0 studs) around the body in increasing radius order and returns the first usable water point. A verified push-in of up to `CLOSE_PUSH_IN` (1.0 stud) moves the target slightly inside the water edge, so the final offset can be up to 4.0 studs. If the pushed point fails the water test, the unpushed ring point is kept.
3. **Nothing found.** The script does not touch the bobber. Your cast lands exactly where the game put it (normal cast).

The script never writes to the character, `HumanoidRootPart`, camera, or facing direction. It never sends the cast remote.

## Configuration

| Constant | Default | Meaning |
| --- | ---: | --- |
| `ENABLED` | `true` | Start state. |
| `TOGGLE_KEY` | `RightShift` | Live on/off toggle (set to `nil` for none). |
| `DROP_HEIGHT` | `1.5` | Studs above the water surface where the bobber is released. |
| `MAX_WATER_DEPTH` | `30` | A water surface deeper than this below the root is not considered "below you". |
| `CLOSE_RADIUS` | `3.0` | Close-water ring search radius. |
| `CLOSE_RING_STEP` | `0.5` | Spacing between search rings. |
| `CLOSE_ARC_STEP` | `0.75` | Spacing between samples along a ring. |
| `CLOSE_PUSH_IN` | `1.0` | Extra distance pushed into a found water edge. |
| `SURFACE_CLEARANCE` | `0.35` | Radius tested at the water surface for solid obstruction. |
| `BOBBER_WAIT` | `1.2` | Max seconds to wait for the released (unanchored) bobber after state 5. |

## Cast lifecycle

Fisch's rod exposes its phase through `tool.values.state`:

| State | Name | Script action |
| ---: | --- | --- |
| 0-3 | Destroyed / Unequipped / Equipping / Equipped | Idle. |
| 4 | Casting | Ignored. The part named `bobber` is still anchored on the rod tip; moving it here gets overwritten when the cast launches. |
| 5 | Searching | Trigger. Wait for `tool.bobber` to exist and be **unanchored** (poll every 5 ms, max 1.2 s), detect once, write once. |
| 6 | Luring | Active cast; no further work. |
| 7-9 | PreReel / Reeling / CatchFinished | Idle until the rod returns to state 3. |

On placement the script writes:

```lua
bobber.CFrame = CFrame.new(tx, ty + DROP_HEIGHT, tz)
bobber.AssemblyLinearVelocity = Vector3.zero
bobber.AssemblyAngularVelocity = Vector3.zero
```

After the bobber is thrown, the game keeps it upright and settles it vertically onto the water surface while preserving the X/Z written here. Verified live: state 5 -> 6 in ~96-133 ms after state 5 (or ~343-408 ms from cast start) with zero horizontal drift.

Tool binding handles changing rods and respawns: it binds on `Character.ChildAdded` for any `Tool`, resolves `values.state` immediately or on `ChildAdded` if it replicates late, and drops the binding on `ChildRemoved` / `CharacterRemoving`.

## Water detector

Data source: every `BasePart` directly inside `Workspace.zones.fishing`. For each `(x, z)`:

1. **`zoneTopAt(x, z)`** scans cached zone boxes and returns the highest top face covering that X/Z. Zone boxes are stored as world-axis bounds + `top` when axis-aligned; rotated boxes fall back to `CFrame:PointToObjectSpace`. A zone only counts when its top is within `rootY - MAX_WATER_DEPTH .. rootY + 4`.
2. **Ray from above:** origin `(x, max(rootY, top) + 1.5, z)`, direction straight down to `top - 1.5`, excluding the character.
   - Hits a fishing-zone part first: **open water**, returns `hit.Position.Y`.
   - Hits `Workspace.Terrain`: rejected (terrain above water).
   - Hits any other part (dock, pier, bridge, prop, map mesh): candidate **covered water**. Continue.
3. **Covered-water test:** `GetPartBoundsInRadius((x, top - 0.05, z), 0.35)` excluding the character, `Workspace.zones` and its descendants.
   - Nothing found: the water surface point is clear, so the solid cover sits above real water -> accept, return `top`.
   - Something found: the water surface point is buried inside solid geometry -> reject.

Server-side validation provides a second safety net: in live probes a bobber teleported inside solid land was reset by the server instead of entering Luring, while the same action under the Moosewood dock was accepted.

## Optimizations

1. **Event-driven, no idle loop.** Only one property-changed connection on the equipped rod's `values.state`. No `RenderStepped` / `Heartbeat` / `Stepped` listeners and no background polling when not casting.
2. **Below-first lookup.** The common case is one zone scan + one raycast + one CFrame write. The ring search only runs when below-water is absent.
3. **Cached zone descriptors.** `rebuildZones()` stores axis-aligned bounds and `top` per zone part, plus a set for O(1) hit classification. Rebuilds only when the folder or its children change.
4. **Cached engine parameter objects.** One `RaycastParams` and one `OverlapParams` reused across casts; filters updated only when the character or zone folder changes.
5. **Precomputed close-water probes.** All 94 ring offsets and push-in offsets are computed once at load instead of 94 `sin/cos` pairs per failed cast.
6. **One placement write.** No correction retries; waiting for the unanchor flag prevents writing to the rod-tip visual and eliminates the retry loop an early-write bug would need.
7. **Allocation-light detection path.** Internal finding returns scalars (`tx, ty, tz, mode, offset`); tables are built only for the public `detectAt` probe.

### Measured result

From `bench/README.md` (median of 3 live runs, 240 samples per point per version):

- Detection cost reduced ~3.1-4.5x: dock 0.0277 -> 0.0086 ms, open water 0.0287 -> 0.0064 ms, shore close 0.5746 -> 0.1743 ms, dry land 2.2927 -> 0.7424 ms.
- 1,333-point grid outputs identical, aggregate time 1052.4 -> 371.5 ms (2.83x).
- One-time load: p50 1.209 -> 1.522 ms, p95 1.411 -> 1.902 ms (compile p50 0.527 -> 0.683 ms). The optimized file is 4.5 KB larger; the extra ~0.3 ms load is already exceeded by the ~0.4 ms saved on one shore close-search cast or ~1.6 ms on one dry-land cast.
- Dock drop completion (optimized): state 5 -> state 6 in 96-133 ms after the state change (343-408 ms from cast start); bobber settled at the exact body X/Z.
- Dry-land fallback: `casts=+1`, `noWater=+1`, `placedBelow=+0`, `placedClose=+0`; bobber followed the normal game trajectory onto land.

## Public debug handle

```lua
getgenv().__AutoBobber.stats        -- counters + last detection info
getgenv().__AutoBobber.detectAt(x, z, rootY) -- probe detector at an X/Z
getgenv().__AutoBobber.unload()     -- disconnect and clean up
getgenv().__AutoBobberUnload        -- same function, used by re-execution
```

Re-executing the script unloads the previous copy first, so it can be reloaded safely without stacking listeners.

## Files

- `auto_bobber.lua` - standalone script (527 lines, 17,631 bytes, SHA-256 `B3249FE5A350D5523CE38B75DE67471421DC19BDDD09B7B3DC254DEDCBE7FDDE`).
- `bench/baseline_auto_bobber.lua` - uncached pre-optimization version.
- `bench/bench_bobber.luau` - live benchmark harness.
- `bench/results/` - measured runs, grid scan and live validation.
