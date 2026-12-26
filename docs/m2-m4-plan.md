# M2 to M4 Plan

Written 2026-12-26 against `rosegold-dragon` main `8bfc75a` and `RosegoldMC/rosegold.cr` main `d06b12e` (`v0.13.0`). M0 passes 1/1 and M1 passes 4/5 fixed seeds (see `runs/m1-qwen3.5-9b/SUMMARY.md`).

This document is the design. `docs/rosegold-gaps.md` holds the upstream capability audit and the list of upstream issues that matter for each milestone.

## 1. Where the code stands

| Layer | Present on main | Missing for M2 to M4 |
| --- | --- | --- |
| Planner (`src/brain/planner.cr`) | One system prompt, 10 tools, strict JSON validation, 2 retries. | Per-milestone tool sets and prompts. No iron, bucket, portal, Nether, eye, or End tools. |
| Snapshot (`src/brain/snapshot.cr`) | `StateSnapshot#bounded(2000)`, fixed `KEY_BLOCKS` list of overworld blocks, nearest 24 entities. | Phase views, waypoint memory, progress flags, entity aggregation, inventory filtering. |
| Goal ladder (`src/main.cr`) | `current_m1_goal` computes a "Recommended next step" from inventory. This is what makes a 9B model reliable. | The same ladder for M2, M3, and M4. Runner only knows M0 and M1. |
| Navigation (`src/nav/`) | 3D A* with dig, bridge, pillar, safe drops, hazard costs. Radius bounded. | Long-distance travel (segmented), Nether hazard profile, tunnel mode, void awareness. |
| Skills (`src/skills/`) | gather, craft (2x2 and 3x3 patterns), smelt, melee hunt, eat, shelter, safety reflex. | Ore mining by depth, buckets, portal building, shield, bow, blaze fight, eye throws, crystal and dragon logic. |
| Harness | Docker vanilla 26.1, one seed at a time, `harness/grade.py` for M0 and M1. | M2 to M4 graders, parallel seeds, longer episodes. |

Two defects on main that the M2 build fixes:

1. `Planner#decide` sends `recent_outcomes` twice: once inside the snapshot and once beside it. The second copy sits outside the 2,000-token bound.
2. `SnapshotBuilder` hardcodes `dimension` handling for the overworld (`time_of_day` uses `Math.max(tod, tick)`), and `KEY_BLOCKS` has no Nether or End blocks, so a snapshot taken in the Nether is nearly empty.

## 2. Planner contract for M2 to M4

The contract stays the same: one JSON tool call per turn, executed to completion by Crystal code. Three things change.

**Per-milestone prompts.** `Planner` takes the milestone and builds the system prompt from a tool table (`ToolSpec`: name, args line, one-sentence description, milestones). Each milestone lists only its own tools, so the system prompt stays at or under 700 estimated tokens. The LLM never sees an End tool while it is mining iron.

**Deterministic goal ladder.** Each milestone has a pure `Progress` module (`src/brain/progress_m2.cr` and so on) that maps inventory, dimension, and memory to a stage and a recommended next tool call. The LLM follows the recommendation unless `recent_outcomes` shows it failing, in which case the prompt tells it to pick the listed fallback. The ladder is pure and unit-tested.

**Phase views in the snapshot.** The snapshot gains three fields and three filters:

| Field | Content | Cap |
| --- | --- | --- |
| `phase` | Stage id, for example `m2.s3_portal`. | 1 string |
| `progress` | Flat map of stage flags and counters (`iron_ingot: 4`, `portal_lit: false`, `blaze_rod: 2`). | 12 keys |
| `memory` | Named waypoints with dimension and integer coordinates (`home_portal`, `nether_portal`, `fortress`, `spawner`, `lava_pool`, `death`). | 6 entries |

Filters: `KEY_BLOCKS` comes from the phase (at most 10 block names, 4 hits each, 24 total); entities are split into `threats` (hostile, nearest 8, full coordinates) and `others` (a count per type, no coordinates); inventory shows phase-relevant items plus one `other_stacks` count.

**Token budget.** Estimated with the existing `(bytes + 3) / 4` rule:

| Part | Budget (tokens) |
| --- | --- |
| Vitals, position, dimension, tick, stuck, last_action | 110 |
| `goal` text with recommended step and fallback | 120 |
| `phase`, `progress`, `memory` | 190 |
| Inventory (at most 20 names) | 140 |
| `nearby_blocks` (at most 24) | 560 |
| `threats` (at most 8) and `others` | 300 |
| `recent_outcomes` (last 5, summaries cut to 120 characters) | 260 |
| Total | 1,680 |

`bounded(2000)` stays as the last guard. Its trim order becomes: `others`, far `nearby_blocks`, far `threats`, old outcomes, inventory, `last_action`. It never trims `phase`, `progress`, `memory`, vitals, or goal. A spec builds a worst-case snapshot for every phase and asserts `estimated_tokens <= 2000`.

## 3. M2: Nether progression

Exit criterion: on a fresh world, the bot enters the Nether and holds at least 6 `blaze_rod`, alive, for 3 of 5 fixed seeds. Ender pearls are tracked as stage S7 and become the entry requirement for M3 (16 pearls), so M3 cannot start without them, but a run that reaches S6 counts as an M2 pass.

### 3.1 Stages

| Stage | Done when | Recommended tool call | Fallback |
| --- | --- | --- | --- |
| S0 base kit | M1 items held: stone pickaxe, sword, furnace, 8 food. | The M1 ladder (reused). | n/a |
| S1 iron | 7 `iron_ingot` made in total (pickaxe 3, bucket 3, flint and steel 1). | `mine_ore ore=iron count=7`, then `smelt_item input=raw_iron count=7`. | `explore` then retry; `mine_ore` at a new column. |
| S2 kit | `iron_pickaxe`, `bucket`, `flint_and_steel`, `shield` (1 more ingot, optional), 32 cobblestone. | `craft_item` for each; `gather_blocks name=gravel` until 1 `flint`. | If no gravel within 48: `explore`. |
| S3 portal | A lit `nether_portal` block exists; `home_portal` saved. | `build_portal method=auto`. | `explore` toward `lava` if no pool known; complete a ruined portal if `obsidian` is in view. |
| S4 enter | `dimension` is `the_nether`; `nether_portal` saved. | `enter_portal`. | `move_to` portal coordinates, then retry. |
| S5 fortress | `nether_bricks` seen; `fortress` saved; `spawner` saved when seen. | `nether_travel direction=<d> distance=64`. | Rotate direction clockwise after 4 failed legs (256 blocks) without bricks. |
| S6 rods | `blaze_rod >= 6`. | `fight_blazes count=<6 - rods>`. | `eat_food`, `retreat` to cover, retry; `nether_travel` to find a spawner. |
| S7 pearls | `ender_pearl >= 16`. | `hunt_mobs mob_type=enderman` in a warped forest or on return to the overworld at night. | Piglin barter (design only, see 3.6). |

### 3.2 New tools (planner side)

```text
mine_ore       {"ore": "iron"|"coal"|"gold"|"diamond", "count": 1..32}
collect_fluid  {"fluid": "water"|"lava"}
build_portal   {"method": "auto"|"cast"|"mine"|"repair"}
enter_portal   {}
nether_travel  {"direction": "north"|"south"|"east"|"west", "distance": 16..128, "mode": "tunnel"|"surface"}
fight_blazes   {"count": 1..12, "max_time_s": 30..300}
retreat        {"to": "cover"|"portal"|"fortress"}
```

`move_to`, `gather_blocks`, `craft_item`, `smelt_item`, `hunt_mobs`, `eat_food`, `build_shelter`, `explore`, `wait_or_unstuck`, and `done` stay. The M2 prompt lists 17 tools in one line each.

### 3.3 M2 system prompt (design)

```text
You plan for a Minecraft survival bot. Reply with ONE JSON object and nothing else:
{"tool": "<name>", "args": {...}, "reason": "<under 15 words>"}

Milestone M2: reach the Nether and collect 6 blaze rods.
The snapshot has: phase, progress, memory (saved waypoints), pos, dimension, health, food,
inventory, nearby_blocks, threats, others, recent_outcomes, and goal.

Rules, in priority order:
1. health <= 8 or threats within 6 blocks while health <= 12: call retreat {"to":"cover"}, then eat_food.
2. food <= 8: call eat_food.
3. Otherwise do the "Recommended next step" in goal.
4. If the last 2 recent_outcomes for that same tool have ok=false, do the "Fallback" in goal instead.
5. In the_nether never call explore or build_shelter; use nether_travel and retreat.
6. Never invent tools, arguments, or coordinates. Use coordinates only from memory, nearby_blocks, or threats.

Tools:
<one line per tool from the M2 tool table>
```

The user message is `Current state:\n<snapshot JSON>\n\nRespond with one JSON tool call.` and nothing else. Parse failures keep the current 2-retry loop.

### 3.4 New Crystal skills

| File | Skill | Behaviour |
| --- | --- | --- |
| `src/skills/mining.cr` | `Mining.mine_ore` | Uses visible ore first (`iron_ore`, `deepslate_iron_ore` through `find_blocks`). Otherwise digs a 1x2 staircase to the ore's best Y (iron 16, diamond -54, gold -16, coal 96 or surface), then a 1x2 branch tunnel with a side check every 3 blocks. Before each dig: refuse if any face neighbour of the target is `lava` or `water` above head, plug with cobblestone, and turn. Never digs straight down. Places a torch every 8 blocks when it has them. Returns to the entry column on completion so the planner's next `move_to` is reachable. |
| `src/skills/fluids.cr` | `Fluids.collect`, `Fluids.place`, `Fluids.pickup` | Confirmed bucket use: aim at a source block (`level=0`), `use_hand`, then verify the inventory changed from `bucket` to `water_bucket` or `lava_bucket` and the block changed. Retry up to 3 times from a new stand position. |
| `src/skills/portal.cr` | `Portal.plan` (pure), `Portal.build`, `Portal.light`, `Portal.enter` | See 3.5. |
| `src/skills/nether.cr` | `Nether.travel`, `Nether.scan_fortress`, `Nether.retreat` | See 3.6. |
| `src/skills/blaze.cr` | `Blaze.fight` | See 3.7. |
| `src/skills/shield.cr` | `Shield.raise`, `Shield.lower`, `Shield.equip_offhand` | Moves `shield` to the off hand through the player menu, `start_using_hand(:off_hand)` to block, `stop_using_hand` before each attack. |
| `src/nav/hazards.cr` (extend) | `Hazards.profile(dimension)` | Nether profile: `lava`, `fire`, `soul_fire`, `magma_block` lethal or hazard; `soul_sand` and `soul_soil` cost x2; standing next to a drop of more than 3 blocks costs x3; `nether_portal` passable. |
| `src/brain/memory.cr` | `Memory` | Named waypoints, at most 6, written by skills, serialised into the snapshot, and appended to the trace. |
| `src/brain/progress_m2.cr` | `ProgressM2` | The ladder in 3.1 as a pure function. |

### 3.5 Portal building

`Portal.plan(world, anchor, facing)` returns an ordered list of steps over a 4 wide by 5 tall frame without corners (10 obsidian). It is pure and runs against `InMemoryWorldView` in specs.

Method selection for `auto`:

1. `repair`: at least 4 `obsidian` within 32 blocks in the overworld (ruined portal). Fill the missing frame cells by casting, clear the interior, and light.
2. `mine`: `diamond_pickaxe` and 10 `obsidian` held. Place the frame directly.
3. `cast`: `bucket` or `water_bucket` held and a `lava` source within reach of `memory.lava_pool` or `nearby_blocks`.

Cast procedure (2 buckets preferred, 1 bucket works):

1. Site: a flat 4x1 strip within 12 blocks of the lava pool, floor solid, 5 clear blocks above. Build a 4 wide by 5 tall cobblestone backing wall one block behind the frame plane so every frame cell has a face to place against.
2. For each frame cell in order (bottom row, then both columns bottom to top, then top row; pillar up with cobblestone as needed): fetch `lava_bucket` from the pool, place lava in the cell, pour water from one block above and to the side so it flows over the cell, confirm the cell reads `obsidian`, pick the water back up.
3. Remove the temporary scaffold inside the 2x3 interior, confirm 6 interior cells are air, use `flint_and_steel` on the top face of a bottom obsidian block, and confirm a `nether_portal` block appears.
4. Save `home_portal` in memory.

Confirmation is per cell. A cell that reads `cobblestone` or `stone` (water met flowing lava) is mined and redone. The skill stops with `ok=false` and a precise summary (`cells_done=7/10, failed_cell=(x,y,z), reason=...`) after 3 failures on the same cell.

`Portal.enter`: path to an interior cell, stand still, wait up to 200 ticks for `bot.world.name` to change, then wait 40 ticks for chunks, save `nether_portal`, and step 3 blocks clear of the portal.

### 3.6 Nether travel, fortress finding, ghast avoidance

Default mode is `tunnel`: a 1x2 tunnel through netherrack along a cardinal direction at the arrival Y (clamped to 40..90). The tunnel is the ghast answer: no line of sight, no falls, no lava lakes, and piglins rarely path into it. Each step:

- Check the 5 blocks around the next cell. If any is `lava`, place cobblestone there and shift the tunnel 2 blocks sideways.
- If the next cell is air (a cavern), switch to `surface` for that stretch: A* with the Nether hazard profile, bridging with cobblestone only (never netherrack over lava when a ghast is tracked), sneaking on edges.
- Every 16 blocks: `Nether.scan_fortress` runs `find_blocks("nether_bricks", radius: 96)` on loaded chunks. A hit saves `fortress`. A `spawner` hit inside 16 blocks of nether bricks saves `spawner`.
- Every 32 blocks: place a cobblestone marker and record the leg in the trace so `retreat to=portal` can walk the tunnel back.

Search pattern: 4 legs of 64 blocks in one direction, then rotate clockwise. Fortresses in 26.1 sit on a 27-chunk grid, so 256 blocks along one axis and then another crosses a structure cell in most worlds. A bastion (`polished_blackstone_bricks`, `gilded_blackstone`) is recorded as `bastion` and avoided.

Ghast reflex (in `Safety`, Nether only): a tracked `ghast` within 64 blocks while the bot is in the open triggers `retreat to=cover`: step back into the tunnel mouth or dig 3 blocks into the nearest netherrack wall and seal the opening with cobblestone, then wait until the ghast is gone or 200 ticks pass. Tracked `fireball` entities with a closing velocity trigger a sidestep of 3 blocks at right angles. The bot does not try to deflect fireballs in M2.

Other reflexes: on fire and not in lava, keep moving to cover and eat; `hoglin` or `piglin_brute` within 8 blocks, pillar up 3 with cobblestone; `wither_skeleton` within 6 blocks, retreat down a 1x2 tunnel (they are 2.4 tall and cannot follow a 2-high tunnel).

Pearls (S7) are design only in this round: a warped forest (`warped_nylium` in view) is the best enderman source. The bot digs a 3-wide, 2-high notch, stands inside, looks at an enderman's feet to aggro it, and hits its legs while it cannot enter. Piglin bartering (drop `gold_ingot`, wait 6 seconds, collect) is the fallback and needs gold from `mine_ore ore=gold` in the Nether (`nether_gold_ore`).

### 3.7 Blaze fight

- Preconditions checked by the skill: `health >= 14`, food in inventory, sword in hand, `shield` in off hand if held, 16 cobblestone.
- Position: within 12 blocks of `spawner`, in a 1 wide corridor or a cobblestone alcove 2 high with one open side facing the spawner, so at most one blaze has line of sight.
- Loop per tick: if a `small_fireball` is tracked and closing, raise the shield (or step behind the alcove wall when there is no shield). If a blaze is within 3.2 blocks and the weapon cooldown is done, lower the shield, attack, and raise it again. If no blaze is within 6 blocks, wait in cover; do not chase into open air.
- Rods: collect `item` entities within 8 blocks after each kill, only when no blaze has line of sight.
- Exit: requested rods held, `health <= 8` (retreat and eat, then resume), or the time limit.
- Expected yield: 0 or 1 rod per kill, so 6 rods needs about 12 kills.

### 3.8 Expected failure modes

| Failure | Stage | Mitigation |
| --- | --- | --- |
| No iron found in the time budget | S1 | Visible ore first; staircase to Y 16; branch mine with 3-block spacing; report blocks dug so the planner can move column. |
| Dig into lava or water underground | S1 | Peek check before each dig; plug and turn. |
| No gravel, so no flint | S2 | `explore` near water (gravel beaches and river beds); count gravel broken in `progress`. |
| No lava pool within reach | S3 | Scan `lava` at radius 48 each turn; `explore`; if Y < 0 during mining, record any lava as `lava_pool`. Ruined portal repair when obsidian is visible. |
| Cast makes cobblestone, not obsidian | S3 | Per-cell confirmation and redo; water is poured from above so it meets the source block, not flowing lava. |
| Bucket use does not register | S3 | Confirm by inventory change; re-aim from a new stand position. |
| Portal frame valid but not lit | S3 | Check interior is 6 air cells; retry flint and steel on each bottom block. |
| Dimension change stalls the client | S4 | Wait for `bot.world.name` to change and chunks to arrive; upstream issue #303 tracks the missing event. Treat 400 ticks without change as failure and step out and in again. |
| Portal exits over lava or on a ledge | S4 | First action in the Nether: build a 3x3 cobblestone pad and a 2-high wall on open sides. |
| Ghast destroys bridge or knocks the bot off | S5 | Tunnel mode by default; cover reflex; explosion knockback is not modelled client-side (upstream #270), so expect a server position correction after a blast. |
| Falls in lava | S5, S6 | Fatal in practice: lava physics is not modelled upstream. Avoidance only. On death the run fails for M2. |
| No fortress within 512 blocks | S5 | Rotate direction; the episode time limit, not the turn limit, decides. Reported as `fortress_not_found`. |
| Blaze fight attrition | S6 | Cover-only fighting, shield, eat between kills, cap of 2 blazes in line of sight before retreat. |
| LLM ignores the ladder | all | Rule 3 in the prompt; the grader records `ladder_followed` per turn so drift is measurable. |
| Snapshot over budget in dense Nether scenes | S5, S6 | Entity aggregation; worst-case spec per phase. |

### 3.9 M2 grading

A Crystal grader (`src/eval/grade.cr`, target `rosegold-dragon-grade`) reads `trace.jsonl` and writes `score.json`. It reports the highest stage reached (S0 to S7), each stage's first tick, deaths, turns, maximum snapshot tokens, and `passed` (S6 reached and alive at `run_end`). `passed` requires `max_snapshot_tokens <= 2000` on every turn, not on any one turn. The existing Python grader stays for M0 and M1.

## 4. M3: stronghold and End portal

Entry: 8 `blaze_rod` and 16 `ender_pearl` (16 eyes: 12 for the frame in the worst case, 4 for throws at a 20 percent break rate), iron armour, 64 cobblestone, 16 food, a bed.

### 4.1 Required rosegold.cr capabilities

`use_hand` with `ender_eye` (present), entity tracking for `eye_of_ender` with positions over time (present through `bot.entities`), block state properties for `end_portal_frame[eye=true|false]` (present through `block_at(...).properties`), a dimension change on entering `end_portal` (present, same path as the Nether), ladders (missing upstream, #265; the bot digs its own staircase instead), and bed use to set spawn (`use_hand` on a bed works; no confirmation API, upstream #300).

### 4.2 Planner tools

```text
craft_item      {"item": "blaze_powder"|"ender_eye", "count": n}   (existing tool, new recipes)
throw_eye       {}
travel_to       {"x": n, "z": n, "max_distance": 64..512}
descend_to      {"y": n}
find_portal_room {}
clear_room      {}
fill_portal     {}
set_spawn       {}
enter_portal    {}
```

### 4.3 New Crystal skills

| File | Skill | Behaviour |
| --- | --- | --- |
| `src/skills/eye.cr` | `Eye.throw`, `Eye.fit_bearing` (pure) | Look up at pitch -30, `use_hand`, find the new `eye_of_ender` entity within 20 ticks, sample its position for 40 ticks, fit a horizontal ray by least squares over the samples, and return origin, bearing, and whether the eye sank (stronghold within 12 blocks horizontally). Recover the dropped eye item when it survives. |
| `src/skills/triangulate.cr` | `Triangulate.intersect` (pure), `Triangulate.next_baseline` (pure) | Intersect two rays; reject when the angle between them is under 8 degrees; otherwise return the point and an error radius from a 1 degree bearing error. `next_baseline` returns a point 200 blocks at right angles to the first bearing. |
| `src/nav/travel.cr` | `Travel.to` | Segmented long-distance movement: A* in 48-block legs toward the target, shelter at dusk, eat, swim or bridge rivers, and report distance left. |
| `src/skills/stronghold.cr` | `Stronghold.descend`, `Stronghold.find_portal_room`, `Stronghold.clear_room`, `Stronghold.fill_portal` | Staircase down at the estimate. Once `stone_bricks` are in loaded chunks, `find_blocks("end_portal_frame", radius: 96)` and dig a 1x2 tunnel straight to the room. Never dig `infested_*` blocks (they are named in chunk data). In the room: break the `spawner` first, then fight. Fill each frame with `eye=false`. |
| `src/skills/silverfish.cr` | `Silverfish.fight` | Stand on a 2-high cobblestone pillar in a corner of the portal room so silverfish reach from one side only, attack on cooldown, and do not mine wall blocks during the fight (it wakes more). |

### 4.4 Triangulation procedure

1. `throw_eye` at the surface and save bearing 1.
2. `travel_to` the `next_baseline` point (200 blocks sideways). `throw_eye` and save bearing 2.
3. `intersect`. If rejected (rays near parallel), travel 200 more and throw again.
4. `travel_to` the estimate. `throw_eye`. If the eye sinks, go to 5. Otherwise re-intersect with the newest two rays and repeat. At most 6 throws.
5. `descend_to` Y 30, then `find_portal_room`.

Stage ladder: T0 craft eyes, T1 first bearing, T2 second bearing, T3 at estimate, T4 underground in stronghold, T5 portal room found, T6 room clear and spawn set, T7 frame filled, T8 portal active. Pass at T8 with at least 1 bed set and the bot alive.

Snapshot phase view: `memory` holds `throw1`, `throw2`, `estimate`, `portal_room`; `progress` holds `eyes`, `frames_filled`, `distance_to_estimate`.

### 4.5 Expected failure modes

| Failure | Mitigation |
| --- | --- |
| Eye entity not tracked or lost early | Retry once; fall back to a 20-tick fit; report sample count. |
| Bearing error grows with distance | Re-throw at the estimate; never trust one intersection beyond 600 blocks. |
| Eyes break and run out | Entry requirement of 16; stop throwing at 13 left. |
| Night travel deaths | `Travel.to` shelters at `time_of_day` 12500 and resumes at 23500. |
| Ocean between bot and stronghold | Swim with the existing buoyancy; bridge is too slow. Boat steering is missing upstream (#274). Flagged as a seed-dependent failure. |
| Descent opens into a cave, ravine, or lava | Staircase, never straight down; reuse the mining peek checks. |
| Stronghold found but portal room far | The chunk scan finds the frame through walls within 96 blocks; widen by tunnelling along library and corridor blocks. |
| Silverfish swarm | Break the spawner first; pillar in a corner; no wall mining in the fight. |
| Frame already partly filled | Read `eye` per frame; fill only the empty ones. |

Policy note: finding the frame through loaded chunk data is not line of sight. It uses only data the server sends every client and injects nothing from the seed, so it is inside the "LLMs and Rosegold only" rule, but it should be stated in the README so the evaluation claim is exact.

## 5. M4: Ender Dragon

Entry: iron armour (diamond if found), iron sword, bow, 64 arrows (128 preferred), `water_bucket`, 128 cobblestone, 32 food, a bed and a supply chest beside the End portal with a second kit, spawn set at the bed.

### 5.1 Required rosegold.cr capabilities

Boss bar health through `Client#boss_bar_states` (present; no Bot-level event, #280), entity tracking for `end_crystal`, `ender_dragon`, and `area_effect_cloud` (present), dragon phase through `Entity#tracked_data` (present on `bot.world.entities`, not on `EntitySnapshot`), bow charge through `start_using_hand` and `stop_using_hand` (present), self knockback through `SetEntityMotion` (present), explosion knockback (missing, #270), respawn and dimension change after death (present), dragon part entities for head hits (missing, #430: Rosegold picks the dragon as one 16 x 8 box and every melee hit is scored as a quartered body hit), and leaving the End after the kill, which needs a perform-respawn on the win event (missing, #431: the event is only logged; not needed to score the kill).

### 5.2 Planner tools

```text
prepare_end     {}
secure_platform {}
destroy_crystals {"max_time_s": 60..600}
fight_dragon    {"max_time_s": 60..600}
recover         {}
```

The fight is mostly reflex. The planner chooses between 5 coarse actions and the Crystal loop handles ticks. A 4-second LLM turn cannot react to a dragon.

### 5.3 New Crystal skills

| File | Skill | Behaviour |
| --- | --- | --- |
| `src/skills/bow.cr` | `Bow.aim` (pure), `Bow.shoot` | Ballistic solution for a full-charge arrow (speed 3.0 blocks per tick, gravity 0.05, drag 0.99): solve pitch by iteration, lead a moving target by its tracked velocity. Charge 22 ticks, release, confirm arrow count dropped. |
| `src/skills/end_platform.cr` | `EndPlatform.secure` | On arrival at the obsidian platform (100, 49, 0): if enclosed, dig a 1x2 staircase up and out; if the platform is detached, bridge with cobblestone, sneaking, toward (0, 0). Build a 3x3 cobblestone hut with a 2-high roof 20 blocks inside the main island as a fallback shelter. Save `platform` and `hut`. |
| `src/skills/crystals.cr` | `Crystals.survey`, `Crystals.destroy` | Walk a ring at radius 60 to load all 10 towers; record each `end_crystal` position and whether `iron_bars` surround it. Open crystals: shoot from the ground at 25 to 40 blocks. Caged crystals (2): pillar up 3 blocks short of the cage on a cobblestone column offset 4 blocks from the tower, shoot between the bars from the side, and if 6 arrows fail, break one bar and shoot. Never stand within 8 blocks of a crystal when it is hit. Pillar with the water bucket ready. |
| `src/skills/dragon.cr` | `Dragon.fight` | Loop on dragon phase from tracked data and position: flying, shoot when within 48 blocks and approaching; perching (dragon within 6 blocks of the fountain at (0, y, 0) and slow), run in from the side and melee the head on cooldown by sending `Serverbound::Attack` with entity id `dragon_id + 1` through `bot.client` (the vanilla head part id; see upstream #430) while within 3 blocks of the head position, leaving when an `area_effect_cloud` is within 4 blocks; charging, sidestep at right angles. Boss bar health is logged every 20 ticks. |
| `src/skills/pillar.cr` | `Pillar.up`, `Pillar.down` | Confirmed jump-place pillaring with a height cap, and a controlled descent by digging down the column. |
| `src/skills/fall.cr` | `Fall.save` (reflex) | When vertical velocity exceeds 0.6 upward (dragon launch) or the fall exceeds 6 blocks: select `water_bucket`, look down, place water at 3 blocks above ground, and pick it up after landing. |
| `src/skills/recovery.cr` | `Recovery.run` | After death: respawn at the bed, take the second kit from the chest, check the entry list, re-enter. At most 3 deaths per run. The dragon heals only from remaining crystals, so crystal progress is kept in memory across deaths. |
| `src/skills/safety.cr` (extend) | Enderman rule | In the End, cap look pitch so the crosshair never rests on an `enderman` head; if one is aggroed, fight it under the hut's 2-high roof. |

### 5.4 Fight loop

1. `secure_platform`.
2. `destroy_crystals` until `progress.crystals_left` is 0. The loop shelters in the hut when health is at or under 10.
3. `fight_dragon` until the boss bar is gone and the dragon entity is removed.
4. On death at any point: `recover`, then resume at the saved step.

Stage ladder: D0 in the End, D1 platform secure, D2 survey done, D3 5 crystals down, D4 10 crystals down, D5 dragon at or under 50 percent, D6 dragon dead. Pass at D6 on freshly generated held-out seeds (`harness/seeds.json`, `held_out_protocol`).

Snapshot phase view: `progress` holds `crystals_left`, `caged_left`, `dragon_hp_pct`, `dragon_phase`, `arrows`, `deaths`; `threats` holds the dragon (distance and bearing), breath clouds within 12 blocks, and aggroed endermen only.

### 5.5 Expected failure modes

| Failure | Mitigation |
| --- | --- |
| Spawn platform enclosed or detached | `EndPlatform.secure` handles both before anything else. |
| Void fall while bridging or from knockback | Sneak-bridge; 2-wide bridge on the first trip; no pillaring within 3 blocks of an island edge. |
| Crystal explosion kills the bot on a pillar | Never melee crystals; minimum 8 blocks; shoot only. |
| Arrows run out | 128 preferred; pick up missed arrows on the ground between towers; open crystals first. |
| Bow aim wrong at range | `Bow.aim` unit tests against a simulated trajectory; walk closer when 3 shots miss. |
| Dragon knocks the bot into the air | `Fall.save` water bucket reflex. |
| Explosion knockback desync | Not modelled upstream (#270); expect a server correction and re-read position before the next move. |
| Enderman aggro | Pitch cap; hut fight. |
| Dragon breath on the fountain | Leave at the first `area_effect_cloud` within 4 blocks. |
| Death with the kit lost in the End | Second kit in the chest; items on the End floor are recovered if within 30 blocks of the fountain. |
| Melee scored as body hits (quarter damage) | Attack the head part id directly until upstream #430 lands; verify in the staged End spike by comparing boss bar drop per hit. |
| Bot stuck after entering the exit portal | Queue `ClientStatus` respawn through `bot.client` on game event 4 (upstream #431). The kill is already scored before this. |
| Perch never observed | After 120 seconds with no perch, shoot only; the dragon perches more as crystals fall. |

## 6. Order of work

1. M2 build: tools, prompt, phase view, ladder, skills in 3.4, Crystal grader, parallel 5-seed benchmark script. Exit at 3 of 5.
2. M2 hardening from the first benchmark's stage histogram.
3. M3 pure parts first (`Eye.fit_bearing`, `Triangulate`), then travel, then the stronghold skills.
4. M4 pure parts first (`Bow.aim`), then a staged End spike before any full run.

Full-run wall clock is the main constraint: Minecraft runs at 20 ticks per second and the bot cannot speed that up, so an M2 episode from a fresh world is expected to take 40 to 90 minutes and a full dragon run several hours. Benchmarks run seeds in parallel on separate ports.