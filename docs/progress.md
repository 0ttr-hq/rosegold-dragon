# Progress Log

## 2026-12-26: M2 stage S0 stall fixes (round 2)

Offline fixes targeting the 0/5 first live M2 benchmark traces in `runs/m2-benchmark-20261226T055500Z/` (no live rerun performed in this pass):

- Survival owned by the M2 ladder (evidence B, C, D): `ProgressM2::Flags` now receives live `health`, `food_bar`, `time_of_day`, `in_shelter`, `nearest_threat_dist`, `turns_in_stage`, `consecutive_same_rec`, `recent_tool_failures`, `last_tool`, `last_tool_noop`, death waypoint age/distance/attempts, and `explore_direction`. `M2_PROMPT_HEADER` in `src/brain/planner.cr` removes separate health and food rules so the planner follows the ladder recommendation (stays at or under 700 estimated tokens).
  - Low health with food recommends `eat_food`. Without food while already in cover or shelter, it avoids repeating `retreat` (addressing the taiga-forest-04 cover/move_to loop at hp 4.33, food bar 17) and either gathers food or continues stage work. A no-op guard prevents repeating the same no-op tool twice.
  - S0 no longer gates S1 iron mining on 8 food. Food is hunted opportunistically in overworld stages when passive food mobs are nearby and food count is under 8, and required (at least 6 items) only before entering the portal in S4.
  - Sticky `@placed_crafting_table` and `@placed_furnace` flags are no longer trusted in M2 (fixing post-death `smelt_item` failures seen on savanna-plains-03). M2 checks live inventory or a block within 24 blocks, resets the flags on death, and enables optional station pickup after `Craft.run` and `Smelt.run`.
  - After death, the ladder recommends one `move_to` to the `death` waypoint (up to 2 attempts) when in the same dimension, within 80 blocks, and under 240 seconds old, then clears the waypoint.
- Overworld night and shelter (evidence C): added `ProgressM2.night_overworld?` using `time_of_day % 24000` between 12500 and 23000 (traces showed raw values running past 24000). At night the ladder keeps underground work (`mine_ore` iron or cobblestone `gather_blocks` with a pickaxe) or directs `build_shelter` followed by `wait_or_unstuck`. `Build.staircase_seal_positions` and `Build.seal_staircase_behind` seal the 1x2 shaft behind descending mining and gather staircases. During the day, a hostile within 6 blocks while health is under 10 triggers `retreat` once before resuming.
- Expanding explore spiral and stagnation switch (evidence A): added `src/brain/explore_spiral.cr` with leg lengths 1, 1, 2, 2, 3, 3 so `explore` stops cycling a 32 block square (forest-plains-01, savanna-plains-03, hills-coast-02). `execute_explore` retains a persistent `@explore_origin`, turns 90 degrees immediately when blocked by water or a failed move, and reports distance from origin. After 6 consecutive identical recommendations with no progress change, the ladder switches to `mine_ore` (when pickaxe held and S1 incomplete) or `explore` at distance 64 on a rotated heading (or stays sheltered at night).
- `gather_blocks` robustness (evidence E): added pure helpers (`filter_and_sort_candidates`, `first_blocking_block`, `safe_collected_count`) in `src/skills/gather.cr`. Each call tracks failed target positions, skips blocks under crafting tables, furnaces, or the bot's own feet column when alternatives exist, checks line of sight and `block_break_target` to abort or clear blockers instead of timing out (mixed-biome-05 had 0 broken in 14 attempts), confirms a pickaxe is equipped for stone/cobblestone, falls back to a multi-direction staircase dig when no candidate is within 6 blocks or 3 fail, stops early after 3 consecutive failed attempts with `stop_reason`, and clamps negative collected counts (taiga-forest-04 reported `-1/1`).
- Cause F fix and loot pickup (evidence B, F): two bugs combined to drain cobblestone and fail first-try `craft_item furnace` calls (hills-coast-02, forest-plains-01, mixed-biome-05, taiga-forest-04). First, `InventoryMgr::SCAFFOLD_BLOCKS` puts `cobblestone` first, so `Craft.navigate_near` (which had `allow_pillar: true`) spent 1 to 3 cobblestone pillaring back to a surface crafting table. Second, when `bot.craft` raised on missing cobblestone, `craft_single` blindly called `bot.craft_pattern`, which placed remaining cobblestone into the grid and threw before clearing; closing the table returned items asynchronously, producing `cobblestone=0` in the next snapshot while `gather_blocks` later saw 6 or 7. Added `DISPOSABLE_SCAFFOLD_BLOCKS` / `best_disposable_scaffold` and `PathOptions#reserve_cobblestone`, guarded `Craft.run` and `craft_single` with `missing_ingredients` checks and `format_missing_summary` reporting have/need counts, added a 4-cobblestone margin to S0 and S2 ladder requests, and extended `Combat.collect_loot_near` to navigate to the kill site, wait for drops, walk onto items, and verify food pickup by inventory count (clamping negative deltas on death).
- Coordinate guard for M2 `move_to` (evidence G): added `src/brain/move_guard.cr` to reject M2 `move_to` calls outside 4 blocks of any same-dimension memory waypoint, `nearby_blocks`, `threats`, or `other_entities` entry, or beyond 24 blocks vertically unless named by the recommended step (blocking repeated attempts toward `lava_pool` at y=35 from the surface seen in forest-plains-01).
- Offline verification only: M0 and M1 code, prompts, and specs were kept untouched, as were `harness/` and `src/eval/grade.cr`. Offline checks passed: `shards check`, `crystal tool format --check src spec`, `crystal spec` (114 examples, 0 failures), and `shards build --no-color`. `shards install` could not run offline because it attempts to fetch `rosegold.cr` from GitHub. No live Minecraft benchmark has been run for these changes.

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