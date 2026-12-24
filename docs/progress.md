# Progress Log

## 2026-12-24: Relaunch on vanservium

**Infrastructure verified and running:**
- Crystal 1.22.3 on vanservium (Arch Linux, kernel 7.3.9)
- Magnitude serving `Qwen3.5-9B-Q4_K_M` on RTX 2080 Ti at `http://127.0.0.1:10101/inference/v1`
- Docker 29.10.2 with compose for ephemeral Minecraft 26.1 servers
- `agent` user has Docker group access, linger enabled

**M0 (Harness and Baseline): PASS**
- Single eval run, seed `forest-plains-01` (1001)
- 2 turns: move_to via A* (36m), gather_blocks (5 oak_log)
- LLM latency: ~15s first call (cold), ~3.3s second call
- All checks passed: connected, valid_snapshot, llm_move_to_ok, llm_gather_oak_log_ok

**M1 (Overworld Early Game): 80% pass rate (from Dec 23 benchmark)**
- 4/5 fixed seeds passed the full M1 criteria
- Typical completion: 13-20 turns, all within first Minecraft night
- Achievements per passing run: crafting_table, wooden_pickaxe, stone_pickaxe, stone_sword, furnace, 8+ food, enclosed shelter
- Average LLM latency: ~4.0-4.5s per turn (warm Magnitude)
- One seed (`mixed-biome-05`) failed due to 11 safety interrupts consuming turns before food goal (3/8)
- Advancements earned: Stone Age, Getting an Upgrade

**Known issues:**
- Docker data dir creates root-owned files; `agent` user can't `rm -rf` between runs
- Gather_blocks can hang if A* navigation gets stuck approaching a block (needs timeout in approach_target)
- Mixed-biome seed triggers many safety interrupts (drowning, falls) that consume planner turns

**Added:**
- `scripts/run-eval.sh`: Single eval runner with configurable milestone, seed, model, timeout
- `scripts/run-m1-benchmark.sh`: Full 5-seed M1 benchmark suite with summary generation

## 2026-12-23: Milestone 0 and 1 built

- Milestone 0: harness, runner, trace logger, bounded snapshot encoder, strict JSON planner, automated grader (commit `3dbe97e`)
- Milestone 1: 3D A* pathfinding, hazard reflexes, crafting/smelting, stone tools, food gathering, shelter building (commit `dacdffc`)

## Next: Milestone 2 (Nether Progression)

Target capabilities for M2:
- Bucket-cast or mined obsidian portal construction
- Nether navigation (lava, ghasts, terrain)
- Blaze Rod collection from Nether Fortress
- Ender Pearl acquisition (Enderman hunting or Piglin bartering)

Dependencies:
- rosegold.cr: Need to verify Nether dimension support, portal mechanics, Blaze/Enderman entity handling
- Local LLM: May need longer context or better reasoning for multi-step Nether goals
- Safety layer: Extend for Nether hazards (lava lakes, Ghast fireballs, Wither Skeletons)
