# Milestone 1 Benchmark Summary (vanservium Magnitude Qwen3.5-9B)

Date: 2026-12-23
Milestone: M1 (Survival & Tools)
Model: `hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf` (vanservium RTX 2080 Ti via Magnitude `http://127.0.0.1:10101/inference/v1`)
Minecraft Server: Vanilla `26.1` (Java 25, isolated native mode on `127.0.0.1:25585`, `-Xmx2G`, `difficulty=normal`, `online-mode=false`, fresh world per seed)
Bot Stack: Crystal `rosegold-dragon` on `RosegoldMC/rosegold.cr` (`d06b12e`), 3D A* navigation (`src/nav/`), reactive safety interrupts (`src/skills/safety.cr`), deterministic Day-1 survival skills (`src/skills/`), strict JSON tool calling (`response_format: json_object`).

## Exit Criterion

Pass rate: **4 / 5 fixed seeds (80%)** (exit criterion: `>= 4/5`).

All 4 passing seeds reached `stone_pickaxe`, `stone_sword`, `furnace`, `crafting_table`, `>= 8` food items, and an enclosed shelter well before Night 1 end (`time_of_day < 23000`, actual completion between ticks `5147` and `9080`), with `0` errors and snapshot sizes strictly under `1000` tokens (`<= 2000` budget).

## Per-Seed Scorecard

| Seed ID | Seed | Passed | Turns | Max Food | Shelter | Completion ToD | Max Snapshot Tokens | Avg LLM Latency (ms) | Interrupts | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `forest-plains-01` | `1001` | PASS | 18 | 9 | true | 7268 | 771 | 4016.28 | 0 | All tools, 9 food, enclosed shelter |
| `hills-coast-02` | `2048` | PASS | 18 | 12 | true | 5923 | 839 | 4107.78 | 0 | All tools, 12 food, enclosed shelter |
| `savanna-plains-03` | `4099` | PASS | 13 | 12 | true | 5147 | 914 | 4383.08 | 0 | Fastest run; 13 turns, 12 food |
| `taiga-forest-04` | `7331` | PASS | 20 | 11 | true | 9080 | 995 | 4536.85 | 0 | Sweet berry + hunting food, enclosed shelter |
| `mixed-biome-05` | `9876` | FAIL | 19 | 3 | true | null | 873 | 4534.89 | 11 | Reached all tools + shelter, timed out at 540s short on food (3/8) after 11 safety interrupts |

## Artifacts

Per-seed `manifest.json` and `score.json` are stored under `runs/m1-qwen3.5-9b/<seed-id>/`.
