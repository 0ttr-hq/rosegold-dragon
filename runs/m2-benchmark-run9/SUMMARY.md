# M2 Benchmark Run 9

Date: 2026-12-27
Commit: a635051 (paige/233)
Model: `hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf`
GPU: RTX 2080 Ti on vanservium
Max turns: 400, Max minutes: 90, 5 seeds parallel

| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| forest-plains-01 | 1001 | FAIL | S3 | 0 | 16 | 200 | 773 | 4009 | 0 |
| hills-coast-02 | 2048 | FAIL | S3 | 0 | 0 | 100 | 722 | 4495 | 0 |
| savanna-plains-03 | 4099 | FAIL | S3 | 0 | 0 | 23 | 655 | 3897 | 0 |
| taiga-forest-04 | 7331 | FAIL | S3 | 0 | 0 | 41 | 735 | 4436 | 0 |
| mixed-biome-05 | 9876 | FAIL | S3 | 0 | 5 | 187 | 828 | 4237 | 0 |

Pass rate: 0/5 (0%)

## Changes from run 5 (ab6f499)

1. Fix mine_ore lava_search: dig toward known distant lava instead of early return (a635051)
2. Fix lava_search distance-check at mid-loop break and post-loop (c7ec67b, a635051)
3. Horizontal dig fallback and increased A* budget for lava no_path (1dcae1d)
4. Navigate to lava waypoint, tolerate first 2 lava_collect_failed (c7b6005, ab6f499)

## Improvements vs run 5

- All 5 seeds reach S3 (was 3/5 in run 5; taiga and mixed now also reach S3)
- savanna-plains-03 and taiga-forest-04 reach S3 very quickly (23 and 41 turns)
- Zero errors across all seeds
- Deaths reduced on 3 seeds (savanna=0, taiga=0, hills=0)

## Remaining failures

- Portal casting still fails: lava_collect_failed:no_path is the dominant failure mode
- forest-plains-01 has 16 deaths from skeletons, suggesting combat/shelter issues in that biome
- savanna and taiga disconnect after reaching S3 with very few turns (23, 41) which suggests the bot disconnects during long build_portal calls
- LLM planner loops on build_portal retries without trying different approaches
