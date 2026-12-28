# Progress Log


## 2026-12-26: M2 rounds 4 and 5 (review fixes, first full 90 minute run)

- Round 4 (`c664af5`, agy-acp): fixed the three review findings. Portal casting works out its bucket plan (`Portal.cast_bucket_plan`) and no longer fills the only bucket with water before the lava trip; fluid stands include the distance-1 shore offsets and the bot navigates toward a source when no stand is found; `gather_blocks` rejects raw water and lava.
- Full benchmark of `c664af5`, 5 fixed seeds in parallel, 90 minute limit: **0/5 passed**, stages S1, S3, S3, S3, S3. No portal was lit. Details are in `runs/m2-qwen3.5-9b/SUMMARY.md`.
- Round 5 (`982ac34` to `cd6668c`, agy-acp plus two small direct commits), from the run 4 traces: multi-leg lava approach with failure reasons, S3 ladder that searches for lava (`mine_ore lava_search`) in place of repeating `gather_blocks obsidian`, escape from a sealed shelter and a coal fuel fallback, `Fiber.yield` in the A* loop and block scans, and `end_reason = "disconnected"`.
- Round 5 smoke run (2 seeds, 45 minutes): 0/2, both at S3. The lava approach still fails on taiga-forest-04, and night waiting used 42 of 63 and 49 of 89 turns.
- Open after round 5: why the lava approach makes no progress toward a pool 31 blocks below the surface; night waiting at S3 (the bot could dig for lava underground at night); no full run of the round 5 code yet.

## 2026-12-26: M2 live results after rounds 2 and 3, and the seed fix

- Seed bug: `scripts/run-m2-benchmark.sh` and `harness/docker-compose.yml` set `LEVEL_SEED`, which the `itzg/minecraft-server` image ignores. `server.properties` had an empty `level-seed=`, so every Docker run so far used a random world. Both files now set `SEED`, and `level-seed=1001` and `level-seed=2048` were confirmed inside the running containers. The first M2 benchmark and the round 2 run below were therefore on random worlds, not the fixed seeds. The M1 results used native server mode, which writes `level-seed` directly.
- Round 2 live run (commit `710c7e0`, random worlds, stopped by hand after 38 minutes): 0/5. Every seed finished the stone kit within 13 turns, four seeds smelted iron, and three reached S2. All 7 deaths in the server logs were drowning. Two seeds then looped on `gather_blocks` for `stick` or `coal`. These findings are the evidence for round 3.
- Round 3 live run (commit `123e2ec` plus the seed fix, fixed seeds, 5 in parallel, 24 minute limit per seed): **0/5 passed**. Stages reached: S1, S1, S2, S3, S3. No seed entered the Nether. The grader counted 3 deaths on forest-plains-01 and 1 on taiga-forest-04. The server logs, read 18 minutes into the run, showed no drowning deaths: 2 deaths to a zombie on forest-plains-01 and 1 to a drowned mob on taiga-forest-04. Results are in `runs/m2-qwen3.5-9b/`.
- What stopped each seed in the round 3 run:
  - taiga-forest-04 reached S3 by turn 18, then `build_portal` failed 15 times (13 with `reason=lava_collect_failed`, 2 failing to fill the water bucket), and `gather_blocks` for `water` failed 8 times. The bot then died and went back to S0.
  - mixed-biome-05 reached S3 near the end of the run. 28 of its 59 turns were `wait_or_unstuck`, recommended by the ladder at night while the bot held an iron pickaxe.
  - savanna-plains-03 spent 26 of its 50 turns on `wait_or_unstuck`, recommended at night in S1 while it held a stone pickaxe and 6 iron ingots.
  - hills-coast-02 made 34 failed `move_to` calls to the same target, (17, 64, -21), alternating with `wait_or_unstuck`, while the ladder recommended `mine_ore`.
  - forest-plains-01 died 3 times, and `build_shelter` failed 7 times.
- The fluid collection, portal, Nether, and blaze skills have still not completed once in a live game. The 24 minute limit is well under the 90 minute default, so this run does not show what a full-length run would reach.

## 2026-12-26: M2 drowning, intermediates, and stage regression fixes (round 3)

Offline fixes targeting the round 2 live M2 benchmark failures observed in the first 17 minutes of `runs/m2-benchmark-20261226T074918Z/` (no live rerun performed in this pass):

- Stop drowning (evidence A): all observed deaths in the first 17 minutes were drowning on forest-plains-01, hills-coast-02, and savanna-plains-03.
  - Root cause of `SwimUp` failure: reading vendored `lib/rosegold/src/rosegold/control/physics.cr` showed that `Physics#apply_input_state_transitions` clears `@jump_queued = false` and sets `@no_jump_delay = 10` whenever `@jumping_input && player.on_ground?` is true, even while `player.in_water?` is true. Because `Safety.react_swim_up` called `bot.start_jump` once, waited 12 ticks, and called `bot.stop_jump`, a bot standing on the bed of a water pool only received `WATER_SWIM_UP_SPEED` (0.04) for one tick before sinking back to the floor (matching repeated trace coordinates at y=60.0 and y=61.0 to 61.2). It also lacked ceiling/overhang detection, sideways movement to an air column, pocket digging, and eye-level air verification.
  - `src/skills/safety.cr`: added pure `Safety.breathable_air?`, `Safety.find_air_above`, and `Safety.plan_swim_escape` (`AlreadyDry`, `SwimUpOpen`, `MoveToAirColumn`, `DigCeiling`, `DigAirPocket`, `FallbackJump`). Rewrote `react_swim_up` to loop up to 12 seconds until `head_in_air?` is verified at eye level, re-calling `bot.start_jump` every tick inside `swim_hold_rise` and lifting off before `move_to`, digging breakable ceilings or sideways solid rock pockets and sealing the water side with a local `find_placement_support` helper, and stepping onto a nearby dry bank when clear. `Safety.check_and_react` also checks the block at eye level in addition to `eye_in_water?`.
  - `src/nav/hazards.cr`, `src/nav/astar.cr`, `src/nav/executor.cr`: added `Hazards.water_depth`, `OVERWORLD_PROFILE` deep-water cost multiplier (6.0 for depth >= 2, doubled when head is submerged), and six-face water/lava checks in `Hazards.safe_to_dig?`. Added `PathOptions#max_water_depth` and `AStar.water_depth_allowed?`, prevented `AStar.find_path` from ending with the head under water, and defaulted `Executor.navigate_to` to `Hazards.profile(bot.world.name)`. `execute_move_to` in `src/main.cr` now applies the hazard profile in the overworld as well and refuses raw `bot.move_to` fallback into a submerged head block.
  - `src/skills/mining.cr`: `Mining.peek_dig` checks all 6 faces for both lava and water, `Mining.staircase_step_safe?` rejects water floors/cells/ceilings, and `Mining.mine_ore` tracks `last_dry_pos` and `water_plugged`, aborts immediately if feet or head enter water, climbs back, seals the breach, and returns a failed result containing `"flooded"`.
  - `src/skills/gather.cr`: added `Gather.water_adjacent_candidate?` and updated `filter_and_sort_candidates` to skip water-adjacent blocks whenever dry candidates exist. `approach_target` sets `max_water_depth: 1` and blocks close-range fallback into deep or head-high water. `dig_staircase_for_stone` and `Gather.run` abort, recover to `last_dry_pos`, seal the breach, and return `"flooded"` when flooded.
  - `src/brain/progress_m2.cr` and `src/main.cr`: `Event::Died` in `rosegold.cr` carries no death message, so death handling checks water at feet/head/eyes and `ProgressM2.death_waypoint_hazardous?` (water or lethal block at waypoint or above). When drowning or hazardous, the `"death"` waypoint is cleared and death recovery `move_to` is skipped.
- Ladder resolves intermediates itself (evidence B): taiga-forest-04 failed `craft_item iron_pickaxe` on missing sticks and gathered `"stick"` 47 times; mixed-biome-05 failed `smelt_item` on missing fuel and gathered `"coal"` 40 times.
  - `src/skills/craft_smelt.cr`: normalized `"sticks"` to `"stick"`, called `resolve_item_name` across `pattern_for`, `required_ingredients`, and `missing_ingredients`, added mixed-plank handling in `pattern_for`/`missing_ingredients`, added pure `Craft.logs_needed_for`, drove `Craft.ensure_intermediates` from `required_ingredients` (crafting matching planks from logs and sticks from planks), and added `Smelt.has_fuel?` with `Smelt.pick_fuel` requiring at least 2 sticks when using sticks as fuel.
  - `src/brain/progress_m2.cr`: checked wood inputs via `Craft.logs_needed_for` before every craft recommendation in S0 and S2 (including shield and flint_and_steel) and checked `Smelt.has_fuel?` before recommending `smelt_item`, recommending `gather_blocks {"name": "log", "count": 4}` when short.
  - `src/skills/gather.cr`: added pure `Gather.resolve_target` mapping `"coal"`/`"coal_ore"`/`"deepslate_coal_ore"` to ore blocks with inventory key `"coal"` and pickaxe enforcement, and rejecting non-block items (`stick`, `planks`, `iron_ingot`, `raw_iron`, `blaze_rod`, `water_bucket`, `flint`, and related items) with a failed result naming the right tool to call instead.
- No stage regression for stations (evidence C): moving away during `mine_ore` caused the ladder to drop back to S0 and craft duplicate crafting tables and furnaces.
  - `src/brain/progress_m2.cr` and `src/main.cr`: added `passed_s0` tracking per life (reset only on death or losing pickaxe/sword). Once S0 is passed, missing stations stay inside the current stage as sub-steps rather than returning to S0, and stations count as present when materials to craft one are in hand.
  - `src/skills/craft_smelt.cr`: added `Craft.duplicate_station_held?` so `Craft.run` skips crafting a second `crafting_table` or `furnace` when one is already held. Confirmed `Craft.find_or_place_station` searches within 16 blocks and then places from inventory; `Smelt.run` now crafts a furnace from 8 cobblestone when none is nearby or held (or when an existing furnace is unreachable).
- Smaller fixes (evidence C):
  - Added `Mining.safe_collected_count` and clamped negative deltas in mining, gather, craft, smelt, combat, and blaze skills; when `bot.dead?` is true, skills return `ok: false` and include `"died during call"` in the summary.
  - `Gather.run` reports how many items are still missing in failed summaries, widens `collect_drops` to 22 ticks within 6 blocks (skipping drops in deep water or lethal hazards), and runs a final `sweep_nearby_drops` pass before exiting short.
  - At overworld night while in shelter with a pickaxe, `night_recommendation` prefers sealed underground work (`mine_ore iron` when iron is short with stone+ pickaxe, or `gather_blocks cobblestone` toward 32) over `wait_or_unstuck`. Waiting remains allowed with no pickaxe and no wood.
- Specs and checks: M0 and M1 code, prompts, and specs were kept untouched, as were `harness/` and `src/eval/grade.cr`. M2 prompt stays within 700 estimated tokens and worst-case snapshots within 2000. Offline checks: `shards install` failed offline because it could not resolve `github.com`; `shards install --local`, `shards check`, `crystal tool format --check src spec`, `crystal spec` (132 examples, 0 failures), and `shards build` passed. No live Minecraft benchmark has been run for these changes.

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