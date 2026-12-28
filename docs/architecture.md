# Architecture

`rosegold-dragon` separates slow, high-level planning from fast, tick-accurate Minecraft control. A local LLM decides what goal or tool to invoke next, while deterministic Crystal code executes that tool directly over `rosegold.cr` on Minecraft `26.1`.

## Two-Layer Architecture

```text
+-------------------------------------------------------------------------+
|                        LOCAL LLM PLANNER (Slow Loop)                    |
|                                                                         |
|   OpenAI-compatible /chat/completions (e.g. Magnitude Qwen3.5-9B)       |
|   Input:  System prompt + bounded StateSnapshot (<= 2,000 tokens)       |
|           + recent ActionOutcome history                                |
|   Output: Strict JSON tool call {"tool", "args", "reason"}              |
+------------------------------------+------------------------------------+
                                     |
                   Event-driven turn | (on completion, stall, or interrupt)
                                     v
+-------------------------------------------------------------------------+
|                 DETERMINISTIC CRYSTAL EXECUTOR (Fast Loop)              |
|                                                                         |
|  +------------------------+  +-------------------+  +----------------+  |
|  | Planner Parser & Retry |  | Safety Reflex     |  | Tool Skills    |  |
|  | (schema + arg bounds)  |  | (M1+: lava, fall, |  | move_to        |  |
|  |                        |  |  combat, hunger)  |  | gather_blocks  |  |
|  +-----------+------------+  +---------+---------+  | wait_or_unstuck|  |
|              |                         |            | done           |  |
|              +------------+------------+            +-------+--------+  |
|                           |                                 |           |
|                           v                                 v           |
|  +-------------------------------------------------------------------+  |
|  |   Rosegold::Bot (single-version build: require "rosegold/26.1")   |  |
|  |   20 TPS tick loop, world chunks, entities, inventory, physics    |  |
|  +---------------------------------+---------------------------------+  |
+------------------------------------+------------------------------------+
                                     |
                       TCP (MC 26.1) |          JSONL append + flush
                                     v                     |
                    +-----------------------------+        v
                    | Vanilla MC 26.1 Server      |  runs/<id>/trace.jsonl
                    | (Docker, 127.0.0.1:25585)   |        |
                    +-----------------------------+        v
                                                     harness/grade.py
```

## Planner-Executor Contract

### 1. Event-Driven Turns

The LLM is never polled at 20 Hz. Instead, the Crystal runner executes one tool call to completion (or until a stall, timeout, or safety interrupt occurs), rebuilds the world snapshot, and requests the next decision. This keeps inference overhead low while allowing multi-second actions such as walking to a tree, mining blocks, and collecting drops to finish cleanly.

### 2. Bounded `StateSnapshot` (`<= 2,000` Tokens)

Before each planner turn, `SnapshotBuilder.from_bot` extracts a structured snapshot containing:

- Tick counter, active milestone goal, dimension name, and `time_of_day`
- Player feet coordinates (`x`, `y`, `z`), `health`, `food`, `saturation`, `stuck` flag, and `last_action`
- Aggregated player inventory counts
- Nearby key blocks within radius 48 (`oak_log`, `birch_log`, `spruce_log`, `crafting_table`, `furnace`, and `water` in M0), sorted by distance
- Nearby tracked entities within radius 24, sorted by distance
- Recent `ActionOutcome` summaries

`StateSnapshot#estimated_tokens` computes a conservative token count using `(to_json.bytesize + 3) // 4`. `StateSnapshot#bounded(2000)` guarantees `estimated_tokens <= 2000` by trimming fields in deterministic priority order:

1. Furthest `nearby_entities`
2. Furthest `nearby_blocks`
3. Oldest `recent_outcomes`
4. Lowest-count `inventory` entries
5. Excess characters on `last_action`

Core vitals, coordinates, dimension, and goal text are always preserved.

### 3. Strict JSON Tool Calls

The planner expects a single JSON object matching:

```json
{"tool": "gather_blocks", "args": {"name": "oak_log", "count": 4}, "reason": "Collect initial wood"}
```

`rosegold-dragon` uses a per-milestone `ToolSpec` table in `src/brain/planner.cr`. M0 and M1 keep the original prompt text and 10 tools (`move_to`, `gather_blocks`, `craft_item`, `smelt_item`, `hunt_mobs`, `eat_food`, `build_shelter`, `explore`, `wait_or_unstuck`, `done`). M2 builds a compact system prompt (under 700 estimated tokens) covering those 10 tools plus 7 Nether progression tools:

- `mine_ore` (`{"ore": "iron"|"coal"|"gold"|"diamond", "count": 1..32}`)
- `collect_fluid` (`{"fluid": "water"|"lava"}`)
- `build_portal` (`{"method": "auto"|"cast"|"mine"|"repair"}`)
- `enter_portal` (`{}`)
- `nether_travel` (`{"direction": "north"|"south"|"east"|"west", "distance": 16..128, "mode": "tunnel"|"surface"}`)
- `fight_blazes` (`{"count": 1..12, "max_time_s": 30..300}`)
- `retreat` (`{"to": "cover"|"portal"|"fortress"}`)

`Planner.parse_tool_call` accepts raw JSON, markdown-fenced `json` blocks, and OpenAI `tool_calls` envelopes. It validates tool allowlists per milestone, numeric bounds, enums, and rejects unknown arguments on M2 tools. `Planner#decide` sends `recent_outcomes` once, inside the bounded snapshot.

If parsing or validation fails, `Planner#decide` sends the exact error message back to the model and retries up to 2 times before logging a turn error.

### 3.1 M2 Phase View, Waypoint Memory, and Goal Ladder

In M2, `ProgressM2.evaluate` (`src/brain/progress_m2.cr`) maps inventory, dimension, waypoint memory (`src/brain/memory.cr`, capped at 6 named waypoints), and runtime flags to a stage (`S0` to `S7`), a compact `progress` map (at most 12 keys), a recommended next tool call, and a fallback.

`SnapshotBuilder.from_bot_m2` populates optional JSON fields that are omitted from M0 and M1 snapshots:

- `phase`: stage identifier (for example `m2.s3_portal`)
- `progress`: flat stage flags and counters
- `memory`: saved waypoints (`home_portal`, `nether_portal`, `fortress`, `spawner`, `lava_pool`, `death`, `bastion`)
- `threats`: nearest 8 hostile entities with full coordinates
- `others`: count per non-threat entity type without coordinates
- `other_stacks`: count of omitted inventory stacks outside the phase-relevant filter

`StateSnapshot#bounded(2000)` trims in order: `others` (and far `nearby_entities` for M0/M1), far `nearby_blocks`, far `threats`, oldest `recent_outcomes`, smallest `inventory` stacks, and verbose `last_action`. It never trims `phase`, `progress`, `memory`, vitals, coordinates, dimension, or `goal`. Outside `minecraft:overworld`, `time_of_day` is reported as `0`.

### 4. Safety Reflex Layer

M0 establishes the planner-executor loop in peaceful or lightly contested daytime wood gathering. Starting in M1, a deterministic tick-level reflex layer sits between `Rosegold::Bot` events and active tool execution so urgent survival reactions never wait on LLM latency:

- **Environmental hazards:** Halt movement before stepping into lava, fire, or deep drops; swim upward when submerged.
- **Nether hazard profile and reflexes:** `Nav::Hazards.profile("the_nether")` doubles cost on `soul_sand`/`soul_soil`, triples cost adjacent to drops deeper than 3 blocks, raises lava/fire/magma penalties, and treats `nether_portal` as passable. When in the Nether, `Safety.check_and_react` adds reflexes for closing fireballs (perpendicular sidestep), ghasts in open terrain (cover tunnel and wait), hoglins/piglin brutes within 8 blocks (pillar up 3 with cobblestone), and wither skeletons within 6 blocks (retreat down a 1x2 tunnel).
- **Health and hunger:** Trigger eating when hunger drops below threshold and food is available; disengage from lethal melee damage.
- **Interrupt handoff:** Abort the active tool cleanly, record an `ActionOutcome` describing the reflex event, and return control to the planner immediately.

### 5. Stall and Death Recovery

- **Movement stalls:** `Rosegold::Physics::MovementStuck` triggers a jump and lateral nudge recovery attempt (plus local leaf clearing during wood gathering). Persistent failure returns `ok: false` and sets `stuck: true` in the next `StateSnapshot` so the planner can pick another coordinate or call `wait_or_unstuck`.
- **Death handling:** `Rosegold::Bot` has `auto_respawn` enabled by default. Later milestones will listen to `Rosegold::Event::Died`, reset in-flight tool state, record death coordinates in telemetry, and let the planner rebuild or recover dropped items.

## Telemetry JSONL Trace Schema

Every run writes newline-delimited JSON records to `<trace_dir>/trace.jsonl`, flushing after each line. Every record shares the same envelope:

```json
{"ts": "2026-12-22T23:45:10.123Z", "event": "<event_name>", "data": {}}
```

| Event | When Logged | Key Fields in `data` |
| --- | --- | --- |
| `run_start` | Runner initialization | `milestone`, `server`, `username`, `uuid`, `seed`, `model_url`, `model`, `max_turns` |
| `spawn` | After `join_game` and 30-tick chunk settle | `username`, `uuid`, `dimension`, `pos`, `health`, `food` |
| `snapshot` | Start of each planner turn | `turn`, `tick`, `estimated_tokens`, `snapshot` |
| `llm_response` | After a valid tool call is parsed | `turn`, `model`, `latency_ms`, `prompt_tokens`, `completion_tokens`, `tool`, `args`, `reason` |
| `tool_result` | After executor finishes a tool | `turn`, `tool`, `args`, `ok`, `summary`, `details` |
| `error` | On planner or runtime failure | `turn`, `phase`, `message` |
| `run_end` | Before clean disconnect | `reason`, `turns`, `m0_complete`, `move_to_succeeded`, `oak_log_count` |

`harness/grade.py` reads `trace.jsonl` (and optional copied Minecraft advancement files) to produce a deterministic `score.json` scorecard for M0 and M1. For M2, the Crystal binary `rosegold-dragon-grade` (`src/eval/grade.cr`) reads `trace.jsonl` and writes the same `passed`, `milestone`, `checks`, `metrics` JSON shape, tracking highest stage reached, first tick per stage, `max_blaze_rods`, `deaths`, `ladder_followed`, and requiring every snapshot to stay at or under 2,000 estimated tokens.

## Local LLM Latency and VRAM Profile

The baseline target model is `Qwen3.5-9B` quantized to `Q4_K_M`, served locally via an OpenAI-compatible endpoint such as Magnitude (`http://127.0.0.1:10101/inference/v1`):

- **Model weights and KV cache:** Roughly 5.6 GB for `Q4_K_M` weights plus 1 to 2 GB for runtime overhead and a compact context window, fitting comfortably in an 8 GB to 12 GB GPU.
- **Request parameters:** `temperature: 0.0`, `max_tokens: 256`, and `reasoning_effort: "none"`. Disabling chain-of-thought reasoning avoids long hidden token bursts and keeps responses to 25 to 60 output tokens.
- **Turn latency:** With `StateSnapshot` bounded to `<= 2,000` tokens (typically 300 to 900 tokens in M0) and single-turn stateless prompts, prompt prefill plus short JSON decoding completes in roughly 0.4 to 1.5 seconds on consumer workstation GPUs. Because turns are event-driven rather than per-tick, a 20-turn M0 run spends most of its wall-clock time walking and mining inside Minecraft rather than waiting on inference.
