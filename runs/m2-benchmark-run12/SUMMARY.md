# M2 Benchmark Run 12

Date: 2026-12-28
Commit: c78f171 (paige/233)
Model: `hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf`
GPU: RTX 2080 Ti on vanservium
Max turns: 400, Max minutes: 90, 5 seeds parallel

| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| forest-plains-01 | 1001 | FAIL | S3 | 0 | 5 | 108 | 811 | 4750 | 0 |
| hills-coast-02 | 2048 | FAIL | S3 | 0 | 2 | 103 | 815 | 4325 | 0 |
| savanna-plains-03 | 4099 | FAIL | S3 | 0 | 5 | 175 | 865 | 4173 | 0 |
| taiga-forest-04 | 7331 | FAIL | S3 | 0 | 1 | 279 | 761 | 3347 | 0 |
| mixed-biome-05 | 9876 | FAIL | S3 | 0 | 6 | 186 | 774 | 4367 | 0 |

Pass rate: 0/5 (0%)

## Changes from run 10 (bd66df0)

1. `mining.cr`: Distance-checked `lava_pool` (<= 10.0 blocks) at all 4 early-exit points in staircase and branch-tunnel loops (`caf30a8`).
2. `fluids.cr`: Added `lava_beneath_column?` (guards direct lava and air-over-lava in `dig_shaft_to_expose`), added ray-based `blocking_blocks_on_ray` and `clear_line_of_sight`, re-equipped empty bucket after clearing LOS, sorted stand positions by `{blockers.size, dist_sq}`, and distinguished `no_los` from `out_of_reach` (`caf30a8`, `c78f171`).
3. `nav/executor.cr`: Added optional `deadline` (default 60s cap) to `navigate_to`, `follow`, and `replan_and_follow` to eliminate multi-ten-minute single-call stalls (`c78f171`).
4. `portal.cr`: Clamped fluid collection budgets to `build_portal`'s remaining deadline and cleared stale `lava_pool` waypoints on `no_path`, `timeout`, `out_of_reach`, `no_los`, and `no_stand` (`c78f171`).
5. `spec/skills/fluids_spec.cr`: Added 6 unit specs (156/156 specs pass).

## Improvements vs run 10

- All 5/5 seeds reached S3 (up from 4/5 in run 10; `mixed-biome-05` advanced from S2/17 turns to S3/186 turns).
- Total turns nearly doubled from 470 to 851 (`taiga-forest-04`: 279 vs 52; `mixed-biome-05`: 186 vs 17), eliminating the 50+ minute single-call navigation hangs.
- First real obsidian portal frame casting achieved: `savanna-plains-03` cast `cells_done=2/10` before hitting `lava_place_failed`.
- Zero `lava_collect_failed:out_of_reach` loops across all 5 seeds (was 40+ turn loop in run 11).
- Zero errors across all 5 seeds; all snapshots stayed well under the 2000-token budget (max 865 tokens).

## Remaining failures

- `savanna-plains-03` cast 2/10 obsidian cells, then failed 3 times with `lava_place_failed` (bucket placement against backing block / stand reachability during casting).
- `taiga-forest-04` collected lava (`ok=1`), then failed 35 times with `Cannot cast portal: no water source block found within 48 blocks` because it went underground to `y=-55` without first carrying a `water_bucket` from the surface.
- `forest-plains-01` and `hills-coast-02` still hit `lava_collect_failed:timeout` when pathfinding from surface/mid-depth to underground lava pools.
