# M2 Benchmark Summary

Date: 2026-12-26
Model: `hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf` on the RTX 2080 Ti

## Run 4 (latest full run): commit `c664af5`, 5 fixed seeds in parallel, 90 minute limit per seed

This is the first run at the full 90 minute limit. The `score.json` files in this directory are from this run.

| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| forest-plains-01 | 1001 | FAIL | S1 | 0 | 2 | 164 | 832 | 7059 | 0 |
| hills-coast-02 | 2048 | FAIL | S3 | 0 | 0 | 72 | 722 | 5014 | 0 |
| savanna-plains-03 | 4099 | FAIL | S3 | 0 | 0 | 400 | 699 | 5621 | 0 |
| taiga-forest-04 | 7331 | FAIL | S3 | 0 | 0 | 314 | 726 | 5646 | 0 |
| mixed-biome-05 | 9876 | FAIL | S3 | 0 | 0 | 400 | 704 | 5984 | 0 |

Pass rate: 0/5 (0%)

Four seeds reached S3 (portal) and none lit a portal or entered the Nether. How each run ended:

- forest-plains-01: 90 minute limit. Sealed underground with no fuel; `gather_blocks log` failed with `out_of_reach` and `explore` moved 0.09 m.
- hills-coast-02: the server dropped the bot (`Disconnected: Timed out`) after 26 minutes, at turn 72. The trace records this as `max_turns_reached`, which is wrong. `build_portal` had failed 16 times with `lava_collect_failed`.
- savanna-plains-03 and mixed-biome-05: 400 turn limit. No lava or obsidian was known, and the ladder repeated `gather_blocks obsidian` (`no_candidates`) and `build_portal` (`no valid method`).
- taiga-forest-04: 90 minute limit. The nearest lava was 47 blocks away and 31 blocks lower; `collect_fluid lava` returned after 8 seconds without moving, and `build_portal` failed 16 times with `lava_collect_failed`.

## Round 5 smoke run: commit `451184f` plus the `PROJECT_TAG` script change, 2 seeds, 45 minute limit

Not a benchmark. Run beside run 4 on the same GPU to check the round 5 fixes on the two S3 failure classes.

| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| savanna-plains-03 | 4099 | FAIL | S3 | 0 | 1 | 89 | 746 | 6299 | 0 |
| taiga-forest-04 | 7331 | FAIL | S3 | 0 | 0 | 63 | 735 | 6700 | 0 |

Pass rate: 0/2 (0%)

- taiga-forest-04: `build_portal` still failed 4 times with `lava_collect_failed`, now taking about 5 minutes per call (the new lava time budget), and the bot did not end nearer the lava. The failure reason was not in the trace of this build; commit `cd6668c` adds it. 42 of 63 turns were `wait_or_unstuck` at night.
- savanna-plains-03: died once, fell back to S0, and rebuilt the kit; 49 of 89 turns were `wait_or_unstuck`. It reached S3 as the limit hit, so the new lava search step (`mine_ore lava_search`) was never called.
- Neither run was dropped by the server.

The round 5 code has not had a full 5-seed, 90 minute run.

## Run 3: commit `123e2ec` plus the seed fix, 5 fixed seeds in parallel, 24 minute limit per seed

This was the first M2 run on the fixed seeds.

| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| forest-plains-01 | 1001 | FAIL | S1 | 0 | 3 | 53 | 700 | 5265 | 0 |
| hills-coast-02 | 2048 | FAIL | S1 | 0 | 0 | 69 | 721 | 4745 | 0 |
| savanna-plains-03 | 4099 | FAIL | S2 | 0 | 0 | 50 | 703 | 5812 | 0 |
| taiga-forest-04 | 7331 | FAIL | S3 | 0 | 1 | 70 | 750 | 5320 | 0 |
| mixed-biome-05 | 9876 | FAIL | S3 | 0 | 0 | 59 | 745 | 5400 | 0 |

Pass rate: 0/5 (0%)

All five runs ended on the 24 minute limit (the script default is 90). The furthest stage was S3 (portal) on two seeds. No seed entered the Nether.

## Earlier runs on random worlds

`scripts/run-m2-benchmark.sh` passed the seed to the Docker image as `LEVEL_SEED`, which the image ignores (`level-seed=` was empty in `server.properties`), so every run before the seed fix used a random world per seed id. The seed labels in the table below do not describe the worlds that were played.

Run 1, the first M2 build, 38 minute limit per seed:

| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| forest-plains-01 | 1001 | FAIL | S0 | 0 | 3 | 99 | 732 | 5452 | 0 |
| hills-coast-02 | 2048 | FAIL | S0 | 0 | 18 | 89 | 752 | 5387 | 0 |
| savanna-plains-03 | 4099 | FAIL | S1 | 0 | 11 | 78 | 831 | 5685 | 0 |
| taiga-forest-04 | 7331 | FAIL | S0 | 0 | 10 | 187 | 828 | 5188 | 0 |
| mixed-biome-05 | 9876 | FAIL | S0 | 0 | 0 | 61 | 693 | 5373 | 0 |

Pass rate: 0/5 (0%)

Run 2 (commit `710c7e0`) was stopped by hand after 38 minutes, and a first run of commit `123e2ec` after 11 minutes, each to start the next run. Neither passed a seed. The furthest stage in each was S2.
