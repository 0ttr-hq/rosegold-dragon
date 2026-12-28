# M2 Benchmark Run 14

Date: 2026-12-28
Commit: e362393 (paige/233)
Model: `hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf`
GPU: RTX 2080 Ti on vanservium
Max turns: 400, Max minutes: 90, 5 seeds parallel

| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| forest-plains-01 | 1001 | FAIL | S3 | 0 | 8 | 186 | 768 | 4400 | 0 |
| hills-coast-02 | 2048 | FAIL | S3 | 0 | 1 | 214 | 780 | 4025 | 0 |
| savanna-plains-03 | 4099 | FAIL | S3 | 0 | 7 | 145 | 782 | 4810 | 0 |
| taiga-forest-04 | 7331 | FAIL | S3 | 0 | 2 | 142 | 795 | 4576 | 0 |
| mixed-biome-05 | 9876 | FAIL | S3 | 0 | 3 | 193 | 750 | 4779 | 0 |

Pass rate: 0/5 (0%)

## Changes from run 13 (6aa7caa)

1. `nav/executor.cr`: Added wall-clock watchdog `bounded_move_to` to prevent multi-ten-minute `bot.move_to` hangs (`e362393`).
2. `mining.cr` and `progress_m2.cr`: Added coastal `lava_search` blocked-cycle abort (`blocked_by_water_or_terrain`) and underground escape override (`trapped_underground?`) (`e362393`).
3. `portal.cr` and `fluids.cr`: Added persistent failed lava-source blacklisting within `build_portal`, in-place cobble/stone cast repair retry, and `exclude` filtering on `Fluids.collect` (`e362393`).

## Improvements vs run 13

- Zero 50-minute single-call hangs across all 5 seeds: total turns jumped from 526 (run 13) to 880 (run 14), with every seed completing 142-214 turns.
- New high-water mark for obsidian portal casting: `savanna-plains-03` cast `cells_done=5/10` on turn 45 (up from `2/10` in run 12 and `0/10` in run 13) before hitting the 180s `build_portal` budget (`lava_collect_failed:timeout`).
- All 5/5 seeds reached S3; zero runtime errors; max snapshot tokens stayed well under the 2000-token budget (max 795 tokens).

## Remaining failures

- **1-bucket casting churn (`savanna-plains-03`)**: Carrying only 1 bucket forces `dump_water_safely` -> collect lava -> place lava -> collect water -> place water -> scoop water on every single cell, burning the 180s `build_portal` timeout at `5/10` cells.
- **Repeated unreachable `collect_fluid(water)` timeouts (`mixed-biome-05`, `hills-coast-02`, `forest-plains-01`)**: `mixed-biome-05` failed `collect_fluid(water)` 15/15 times at `dist=18.5` (timeout); `hills-coast-02` failed 9/10 times at `dist=22-23`. The same unreachable source behind terrain was retried across turns without persisting an unreachable-source blacklist.
- **LLM stuck-loop on `move_to` and `craft_item obsidian` (`hills-coast-02`, `taiga-forest-04`)**: `hills-coast-02` called `move_to (27, 45, 46)` 81 times in a row while stuck; `taiga-forest-04` called `craft_item obsidian` 11 times.
- See `docs/scripted-mc-wins-research.md` for how winning scripted Minecraft bots (AltoClef, UnionClef, MineAgen, Karakuri, Gemini 4 Argon) solve portal construction (2-bucket casting vs. flood-and-mine obsidian with a diamond pickaxe + 14-block cornered frame) and unreachable-target blacklisting.
