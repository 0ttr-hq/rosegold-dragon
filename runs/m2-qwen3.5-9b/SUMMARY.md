# M2 Benchmark Summary

Date: 2026-12-26
Model: `hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf` on the RTX 2080 Ti

## Run 3 (latest): commit `123e2ec` plus the seed fix, 5 fixed seeds in parallel, 24 minute limit per seed

This is the first M2 run on the fixed seeds. The `score.json` files in this directory are from this run.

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
