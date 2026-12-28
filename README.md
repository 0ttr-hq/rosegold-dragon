# rosegold-dragon

`rosegold-dragon` is an open-source Crystal project by 0ttr that pairs [RosegoldMC/rosegold.cr](https://github.com/RosegoldMC/rosegold.cr) with a local large language model to play survival Minecraft from a fresh world through defeating the Ender Dragon.

## Hard Constraint

**LLMs and Rosegold only; no Baritone, no Fabric automation mods, no external botting clients.**

Every movement, mining step, crafting recipe, combat exchange, and strategic decision runs inside this repository on top of `rosegold.cr` and an OpenAI-compatible local LLM endpoint. The server runs stock vanilla Minecraft `26.1` with no plugins or mods.

## Architecture Summary

`rosegold-dragon` splits work across two layers:

1. **Local LLM planner (`src/brain/`):** Receives a compact, bounded `StateSnapshot` (at most 2,000 estimated tokens) plus recent action outcomes, then returns one strict JSON tool call (`move_to`, `gather_blocks`, `wait_or_unstuck`, or `done` in M0).
2. **Deterministic Crystal executor (`src/main.cr` and future `src/skills/`):** Connects to Minecraft `26.1` via `rosegold/26.1`, runs tick-level physics, confirmed block mining, drop pickup, and safety checks, then writes structured JSONL telemetry for offline grading.

See [docs/architecture.md](docs/architecture.md) for the full planner-executor contract and trace schema, and [docs/rosegold-gaps.md](docs/rosegold-gaps.md) for the audited capability and gap matrix against `rosegold.cr` commit `d06b12e`.

## Requirements

- **Crystal:** `>= 1.17.0` and `shards`
- **Python:** Python 3.10+ (standard library only; no `pip` packages required)
- **Docker:** Docker Engine with `docker compose` (used by `harness/run_eval.py` to launch an isolated vanilla Minecraft `26.1` server on `127.0.0.1:25585`)
- **Local LLM:** Any OpenAI-compatible `/chat/completions` server, such as Magnitude serving `hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf` on `http://127.0.0.1:10101/inference/v1` (around 6 to 8 GB VRAM for Q4_K_M quantization)

## Status

| Milestone | Status | Pass Rate | Notes |
| --- | --- | --- | --- |
| M0 | **Done** | 100% | 2 turns, A* nav + gather oak_log |
| M1 | **Done** | 80% (4/5 seeds) | Stone tools, furnace, food, shelter before Night 1 |
| M2 | Implemented, failing | 0% (0/5 seeds) | Latest benchmark 2026-12-26 (24 minute limit): furthest stage S3 (portal), no seed entered the Nether. See `runs/m2-qwen3.5-9b/SUMMARY.md` |
| M3 | Planned | - | Stronghold and End Portal |
| M4 | Planned | - | Ender Dragon fight |

Running on vanservium (RTX 2080 Ti) with `Qwen3.5-9B-Q4_K_M` via Magnitude, averaging 4s per LLM turn.

## Milestone Roadmap

- **M0 (Harness and Baseline):** ✅ Single-version `rosegold/26.1` build, isolated Docker evaluation harness, JSONL trace logger, bounded `<= 2000`-token snapshot encoder, strict JSON planner, automated grader, and end-to-end verification that an LLM moves the bot and gathers at least 4 `oak_log` blocks.
- **M1 (Overworld Early Game):** ✅ 3D A* pathfinding, hazard reflexes, crafting table and furnace workflows, stone tools, food gathering, and first-night survival. 80% pass rate across 5 fixed seeds.
- **M2 (Nether Progression):** Branch mining, bucket fluid collection, portal casting/repair, Nether tunneling, fortress scanning, shield and blaze combat, Crystal grader (`rosegold-dragon-grade`), and 5-seed benchmark script (`scripts/run-m2-benchmark.sh`). Implemented. The latest 5-seed benchmark scored 0/5; the portal, Nether, and blaze skills have not yet completed in a live game.
- **M3 (Stronghold and End Portal):** Eye of Ender crafting, two-point stronghold triangulation, safe descent, and End Portal activation.
- **M4 (Ender Dragon and Held-Out Eval):** End crystal destruction, dragon combat loop, full fresh-world runs, and final evaluation on freshly generated held-out random seeds.

## Quickstart

Install dependencies, build the `rosegold-dragon` binary, and run the offline unit test suite:

```bash
shards install
shards build
crystal spec
```

Run a single eval episode (starts a Docker Minecraft server, runs the bot, grades, cleans up):

```bash
# M0 baseline
bash scripts/run-eval.sh --milestone M0

# M1 survival
bash scripts/run-eval.sh --milestone M1 --seed-id forest-plains-01

# M1 with custom timeout and turns
bash scripts/run-eval.sh --milestone M1 --max-turns 100 --timeout 600
```

Run the full M1 benchmark suite (all 5 fixed seeds):

```bash
bash scripts/run-m1-benchmark.sh
```

Run the M2 benchmark suite (5 fixed seeds; set `PARALLEL=1` to run all 5 in parallel on separate ports):

```bash
bash scripts/run-m2-benchmark.sh
```

Or use the Python harness directly:

```bash
python3 harness/run_eval.py \
  --seed-id forest-plains-01 \
  --milestone M0 \
  --model-url http://127.0.0.1:10101/inference/v1 \
  --model hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf
```

To grade an existing trace manually:

```bash
python3 harness/grade.py --trace runs/<run-dir>/trace.jsonl --milestone M0
./bin/rosegold-dragon-grade --trace runs/<run-dir>/trace.jsonl --milestone M2
```

## License

MIT License. Copyright (c) 2026 0ttr.