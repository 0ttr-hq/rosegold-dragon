# Scripted Minecraft Wins: Research Notes for M2-M4

Date: 2026-12-28
Purpose: Compare proven scripted Minecraft-beating bots against `rosegold-dragon`'s current M2 bottlenecks (especially S3 portal construction and lava discovery) before designing the next M2 iteration.

## Sources Reviewed

1. **AltoClef (`gaucho-matrero/altoclef`)**: First bot to beat Minecraft autonomously (2021). Reviewed `BeatMinecraft2Task.java`, `ConstructNetherPortalBucketTask.java`, `ConstructNetherPortalObsidianTask.java`, `PlaceObsidianBucketTask.java`, `CollectBucketLiquidTask.java`, `CollectObsidianTask.java`, `CollectBlazeRodsTask.java`, and `SearchChunkForBlockTask.java`.
2. **UnionClef (`3ndetz/unionclef`)**: Actively maintained 2026 AltoClef fork with extensive live-benchmark postmortems in code comments. Reviewed `releases__0.95.15`, `CollectObsidianTask.java`, `PlaceObsidianFloodTask.java`, `PlaceObsidianBucketTask.java`, and `ConstructNetherPortalObsidianTask.java`.
3. **MineAgen (`aGamingGod1234/mineagen`)**: Autonomous Minecraft bot with practice-room ablations. Reviewed PR #555 (multi-pool lava memory) and PR #425 (lava-sound steering).
4. **Karakuri (`amatouhake/Karakuri`)**: C++ autonomous Minecraft bot. Reviewed PR #39 (Nether fortress search at y=15 and blaze spawner hunting).
5. **Gemini 4 Argon team (`arXiv:2610.22319`, Oct 2026)**: Four Mineflayer coding agents beating Minecraft end-to-end in 27h 14m.

## Key Lessons Mapped to `rosegold-dragon` M2

### 1. Portal Building: Flood-and-Mine Obsidian Beats Per-Block Bucket Casting

- **UnionClef abandoned bucket-casting in the Overworld (`releases__0.95.15`)**: Per-block bucket casting (`PlaceObsidianBucketTask`) requires 10 separate mold builds, 10 lava trips, 10 water placements, and 10 water pickups on a 5-high frame. Any single failure in cramped or dirty terrain causes a stall loop.
- **What UnionClef does instead (`PlaceObsidianFloodTask` + `ConstructNetherPortalObsidianTask`)**:
  1. Craft a `diamond_pickaxe` (requires 3 diamonds at y=-54, which `rosegold-dragon` already has an `iron_pickaxe` and `mine_ore(diamond)` for).
  2. Carry 1 `water_bucket`. Find a **surface lava source** (`air` above, horizontally adjacent solid rim block).
  3. Place water on the **top face of the rim block** (`rim.up()`). One water placement floods the entire lava pool and converts 15-25 lava sources into obsidian in a single shot.
  4. Scoop the water source back and wait ~2.5s for flowing water to drain.
  5. Mine 14 obsidian, filtering out any obsidian block that has lava on any of its 6 faces (`lavaSafe` predicate) so mining never drops the bot into deeper lava. If only lava-adjacent obsidian remains, run one more flood cycle.
  6. Site the portal on a clean, flat, non-obsidian pad (`isCleanFlatBuildSite` / `isDecentBuildSite`), rejecting obsidian floors so mining and building never fight over the same blocks.
  7. Build a **14-block full rectangle with corners** bottom-up (bottom row on floor pad, left column up, right column up, top row left-to-right), plus a temporary cobblestone standing wall one row in front so the top row is placed from a side stand rather than mid-air/pillaring.
- **If bucket-casting IS kept as a fallback (AltoClef `ConstructNetherPortalBucketTask`)**:
  - Always carry **2 buckets** (1 `water_bucket` + 1 `lava_bucket` simultaneously). Never dump water to reuse a single bucket for lava collection.
  - Require a lava lake with **>= 12 contiguous source blocks** (`findLavaLake` flood-fill) so a 1-3 block spring never traps the bot in a doomed cast site.
  - Clear `_pos`, `_pos.up()`, and `_pos.up(2)` before placing lava, stand at a fixed offset `(-1, +1, 0)`, place lava against the back wall, then place water at `_pos.up()` against the back-top wall.

### 2. Lava Discovery and Approach

- **Never commit to buried lava from the surface (`PlaceObsidianFloodTask`)**: On natural terrain, the nearest `lava` block is often a deep buried pocket 30-40 blocks below the bot. Only approach **surface/open lava sources** (`air` above) unless explicitly underground.
- **Remember multiple lava pools (`mineagen` PR #555)**: Storing a single `lava_pool` waypoint causes small 1-2 block springs to overwrite real lakes and forces full re-searches when one pool is exhausted or unreachable. Keep a bounded list of seen pools (with source counts) and try up to 3 before declaring no lava.
- **Approach progress = distance-to-target, not body displacement (`PlaceObsidianFloodTask`)**: Displacement-based stall detectors are fooled by unstuck shimmies. Track `best_dist_to_target` and blacklist any rim/source/stand that fails to decrease distance within a fixed tick/time window.

### 3. Nether Fortress Search and Blaze Rod Farming

- **Fortress search**: AltoClef uses chunk-by-chunk exploration scanning for `nether_bricks` (`SearchChunkForBlockTask`). Karakuri tunnels safely at y=15 and ascends through solid netherrack columns (`WayUp`) when bricks are detected, avoiding lava-sea bridging.
- **Blaze spawner safety (`CollectBlazeRodsTask`, `arXiv:2610.22319`)**:
  - Clear nearby `fire` blocks around the spawner so dropped `blaze_rod` items do not burn.
  - Skip blazes hovering over lava or > 23 blocks above solid ground (`isHoveringAboveLavaOrTooHigh`).
  - Retreat when >= 5 blazes are nearby and health <= 5, or fight from a 2-high cobblestone pillbox beside the spawner.

### 4. M3-M4 Takeaways (for later milestones)

- **Stronghold (`arXiv:2610.22319`)**: Two Eye-of-Ender throws sampled every 50ms intersect within ~43m of the portal room.
- **End Dragon (`BeatMinecraft2Task`, `arXiv:2610.22319`)**: Place a bed near the End portal before entering; on arrival in the End, immediately leave the obsidian spawn platform; destroy crystals by pillaring dirt beside pillars or shooting; attack during perch (or use bed-explosion strats); track dragon breath zones and avoid walking through them.

## Recommended Next Architecture Step for M2 (if Run 14 < 60%)

1. **Primary path**: Add a **flood-and-mine obsidian** option (or make it the default when a surface/cave lava lake is found and we mine 3 diamonds at y=-54, OR keep 2-bucket casting for surface pools with >= 10 sources). Even faster to ship first:
   - Require **2 buckets** in S2 (`iron_ingots` +3 -> 2 buckets: 1 `water_bucket` + 1 `lava_bucket`), eliminating the fragile `dump_water_safely` + re-collect cycle in bucket casting.
   - Require **lava pool size >= 10 contiguous sources** + **surface/reachable check** before committing a portal cast site.
   - Add **14-block cornered frame** + **front scaffold step** (or flood-and-mine via 3 diamonds) so top-row placement never fails mid-air.
   - Replace single `lava_pool` waypoint with a small ranked pool list + distance-to-target stall blacklist.
