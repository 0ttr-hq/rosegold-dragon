# M2 Benchmark Run 13

Date: 2026-12-28
Commit: 6aa7caa (paige/233)
Model: `hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf`
GPU: RTX 2080 Ti on vanservium
Max turns: 400, Max minutes: 90, 5 seeds parallel

| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| forest-plains-01 | 1001 | FAIL | S3 | 0 | 2 | 71 | 828 | 3688 | 0 |
| hills-coast-02 | 2048 | FAIL | S3 | 0 | 0 | 60 | 683 | 3969 | 0 |
| savanna-plains-03 | 4099 | FAIL | S3 | 0 | 0 | 50 | 702 | 4676 | 0 |
| taiga-forest-04 | 7331 | FAIL | S3 | 0 | 0 | 168 | 775 | 3228 | 0 |
| mixed-biome-05 | 9876 | FAIL | S3 | 0 | 3 | 177 | 843 | 3739 | 0 |

Pass rate: 0/5 (0%)

## Changes from run 12 (c78f171)

1. `progress_m2.cr` and `main.cr`: Added `nearby_water` flag (48-block water source scan), prioritized `collect_fluid {"fluid": "water"}` in S3 before `lava_search` or `build_portal` whenever water is nearby and no `water_bucket` is carried yet, and added `collect_fluid` stagnation rotation (`6aa7caa`).
2. `portal.cr`: Collected nearby surface water before descending to a distant `lava_pool` waypoint, added `"reason" => "no_water"` on missing water, refined `dump_water_safely` to prefer Manhattan distance >= 3 from the portal cell, added `Portal.cast_stand_positions` for front-side stand navigation before clearing/backing/lava placement, added `BuildBacking` navigation, added `find_placement_support` fallback for lava placement, and placed casting water against the backing block behind `wpos` with fallbacks (`6aa7caa`).
3. `fluids.cr`: Guarded `Fluids.place` so non-solid/nil `against` blocks return `false` immediately instead of retrying against air (`6aa7caa`).
4. `spec/brain/progress_m2_spec.cr` and `spec/skills/portal_spec.cr`: Added 5 unit specs (161/161 specs pass).

## Improvements vs run 12

- All 5/5 seeds reached S3 again, with total deaths dropping from 19 to 5 (3 seeds had 0 deaths).
- Zero `Cannot cast portal: no water source block found within 48 blocks` errors (was 35 in run 12).
- Zero `lava_place_failed` errors across all 5 seeds.
- Three seeds (`hills-coast-02`, `savanna-plains-03`, `mixed-biome-05`) collected a `water_bucket` in 1 attempt before descending for lava (7/7 successful `collect_fluid(water)` calls on those seeds).
- Zero errors across all 5 seeds; all snapshots stayed well under the 2000-token budget (max 843 tokens).

## Remaining failures

- `hills-coast-02` hung inside `collect_fluid(water)` on turn 60 for >50 minutes (past its 60s `max_time_s` budget, hitting the 5700s hard timeout), and earlier hit `lava_collect_failed:timeout` on turns 55 and 57 when approaching underground lava from the surface.
- `savanna-plains-03` collected a `water_bucket` cleanly on turn 49, then spent ~37 minutes in `mine_ore(lava_search)` (127 blocks dug to y=14) before ending on turn 50.
- `forest-plains-01` and `taiga-forest-04` hit `collect_fluid(water)` timeouts (`dist=13.9` to `27.5`) when water sources were separated by cave walls or terrain.
