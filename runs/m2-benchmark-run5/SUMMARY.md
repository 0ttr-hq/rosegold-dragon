# M2 Benchmark Run 5

Date: 2026-12-27
Commit: ab6f499 (paige/233)
Model: `hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf`
GPU: RTX 2080 Ti on vanservium
Max turns: 400, Max minutes: 90, 5 seeds parallel

| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| forest-plains-01 | 1001 | FAIL | S3 | 0 | 0 | 134 | 871 | 4240 | 0 |
| hills-coast-02 | 2048 | FAIL | S3 | 0 | 0 | 145 | 716 | 4975 | 0 |
| savanna-plains-03 | 4099 | FAIL | S3 | 0 | 0 | 119 | 746 | 5438 | 0 |
| taiga-forest-04 | 7331 | FAIL | S2 | 0 | 0 | 112 | 763 | 4977 | 0 |
| mixed-biome-05 | 9876 | FAIL | S2 | 0 | 0 | 111 | 759 | 5723 | 0 |

Pass rate: 0/5 (0%)

## Changes from run 4

1. Clear lava_pool waypoint on lava_collect_failed in build_portal (break build_portal loop)
2. Mine ore lava_search at night during S3 instead of waiting
3. Reduce stagnation threshold from 6 to 3 consecutive same recs
4. Increase lava collect time from 45s to 240s in cast_frame_cell
5. Navigate to lava waypoint before choosing portal site
6. Add line-of-sight check and dig-shaft-to-expose for underground lava collection

## Improvements vs run 4

- S1 stall fixed: all seeds reach S2+ (was 1/5 stuck at S1)
- Zero deaths (was 2 deaths in run 4)
- use_failed and no_path rates reduced but still present
- forest-plains-01 achieved "Hot Stuff" (collected lava bucket)

## Remaining failures

- Portal building still can't complete a 10-cell frame within 90 minutes
- Pathfinding to underground lava remains unreliable in complex cave geometry
- LLM planning with Qwen3.5-9B sometimes loops between lava_search and build_portal
