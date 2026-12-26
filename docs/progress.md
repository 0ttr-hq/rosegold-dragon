# Progress Log

## 2026-12-26: Milestone 2 (Nether Progression) implemented offline

- Added per-milestone planner `ToolSpec` table, compact M2 system prompt (under 700 estimated tokens), 7 validated M2 tools (`mine_ore`, `collect_fluid`, `build_portal`, `enter_portal`, `nether_travel`, `fight_blazes`, `retreat`), and fixed duplicate `recent_outcomes` in `Planner#decide`.
- Added waypoint memory (`src/brain/memory.cr`, 6-entry cap), pure stage ladder (`src/brain/progress_m2.cr`, S0 to S7), and M2 phase-view snapshots (`phase`, `progress`, `memory`, `threats`/`others`, filtered inventory + `other_stacks`, non-overworld `time_of_day`).
- Extended `src/nav/hazards.cr` with a Nether profile, `src/nav/world_view.cr` with passable `nether_portal`, `src/nav/astar.cr` and `src/nav/executor.cr` with profile cost hooks and cobblestone sneak-bridging, and `src/skills/safety.cr` with Nether reflexes.
- Implemented M2 skills (`shield.cr`, `fluids.cr`, `mining.cr`, `portal.cr`, `nether.cr`, `blaze.cr`), extended `craft_smelt.cr` with `flint_and_steel` and `shield` recipes plus raw iron smelting wait-loop fix, and wired `--milestone M2` (default 400 turns, `--max-minutes` default 90) into `src/main.cr`.
- Added Crystal grader (`src/eval/grade.cr`, target `rosegold-dragon-grade`) and parallel-capable 5-seed benchmark script (`scripts/run-m2-benchmark.sh`).
- Offline specs, build, and formatting pass (92 examples, 0 failures).
- First live M2 benchmark, 2026-12-26, Qwen3.5-9B Q4_K_M on the RTX 2080 Ti, 5 fixed seeds in parallel, 38 minute limit per seed (the default is 90): **0/5 passed**. Results are in `runs/m2-qwen3.5-9b/`.
  - Highest stage: S1 on savanna-plains-03, S0 on the other four. No seed mined iron, so the portal, Nether, and blaze skills have not run in a live game.
  - Every seed stalled in S0 on the food requirement (8 food). The ladder recommended `explore` whenever no food animal was in range, and `explore` with direction `random` walks a fixed 4-leg square, so the bot circled the same 32 block area.
  - The M2 ladder has no shelter step, so the bot stayed in the open at night. The grader counted 3 to 18 deaths on four seeds, and each death cost the tools already made.
  - mixed-biome-05 stalled on `gather_blocks` cobblestone with 0 broken in 14 attempts, repeated 16 times.
  - Snapshots stayed between 693 and 831 estimated tokens against the 2000 budget, with 0 planner errors and about 5.4 s per LLM call.
  - The run used 5 servers at once and a shortened time limit, so it understates what a full 90 minute run could reach, but the S0 stall is not a time problem.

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