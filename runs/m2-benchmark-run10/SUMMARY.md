# M2 Benchmark Run 10

Date: 2026-12-27
Commit: bd66df0 (paige/233)
Model: `hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf`
GPU: RTX 2080 Ti on vanservium
Max turns: 400, Max minutes: 90, 5 seeds parallel

| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| forest-plains-01 | 1001 | FAIL | S3 | 0 | 0 | 94 | 787 | 3249 | 0 |
| hills-coast-02 | 2048 | FAIL | S3 | 0 | 0 | 91 | 704 | 3816 | 0 |
| savanna-plains-03 | 4099 | FAIL | S3 | 0 | 7 | 216 | 778 | 3305 | 0 |
| taiga-forest-04 | 7331 | FAIL | S3 | 0 | 2 | 52 | 801 | 3236 | 0 |
| mixed-biome-05 | 9876 | FAIL | S2 | 0 | 0 | 17 | 646 | 3447 | 0 |

Pass rate: 0/5 (0%)

## Changes from run 9 (a635051)

1. Clear stale lava_pool waypoint on stagnation detection during S3 (bd66df0)
2. Clear lava_pool on lava_collect_failed:no_path/timeout in cast_frame_cell (bd66df0)
3. Fix dig_toward_source double call to dig_shaft_to_expose (5afaa43, not in this binary)

## Improvements vs run 9

- Latency improved ~20% (3200-3800 ms vs 3900-4500 ms) due to running 5 in parallel with Magnitude
- Savanna-plains-03 got 216 turns (was 23 in run 9) showing stagnation fix lets planner explore more
- Zero errors across all seeds
- Deaths reduced: forest 0 (was 16), mixed 0 (was 5)

## Remaining failures

- Portal casting still fails: lava_collect_failed:no_path remains the dominant failure mode
- forest-plains-01 was stuck in a single build_portal/collect_fluid call for 50+ minutes (alive_at_end=false)
- mixed-biome-05 spent most of 90 minutes in one long mine_ore or build_portal call (only 17 turns)
- Core issue: Fluids.approach_source cannot reliably pathfind to underground lava from the surface. The A* budget (24000 nodes) is insufficient for complex 3D cave geometry, and multi-leg approach stalls when it can't make progress toward the target
- Secondary issue: each build_portal attempt burns several minutes in lava collection that times out, leaving too few turns for the planner to try alternative approaches
