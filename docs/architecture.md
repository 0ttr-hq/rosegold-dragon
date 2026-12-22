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

`Planner.parse_tool_call` accepts raw JSON, markdown-fenced `json` blocks, and OpenAI `tool_calls` envelopes. It enforces:

- Allowlisted tool names (`move_to`, `gather_blocks`, `wait_or_unstuck`, `done`)
- Finite numeric coordinates (`x`, `y`, `z`) for `move_to`
- Non-empty string `name`, integer `count` in `1..64`, and optional integer `max_radius` in `1..64` (default `48`) for `gather_blocks`
- Optional integer `ticks` in `1..200` (default `20`) for `wait_or_unstuck`

If parsing or validation fails, `Planner#decide` sends the exact error message back to the model and retries up to 2 times before logging a turn error.

### 4. Safety Reflex Layer

M0 establishes the planner-executor loop in peaceful or lightly contested daytime wood gathering. Starting in M1, a deterministic tick-level reflex layer sits between `Rosegold::Bot` events and active tool execution so urgent survival reactions never wait on LLM latency:

- **Environmental hazards:** Halt movement before stepping into lava, fire, or deep drops; swim upward when submerged.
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

`harness/grade.py` reads `trace.jsonl` (and optional copied Minecraft advancement files) to produce a deterministic `score.json` scorecard.

## Local LLM Latency and VRAM Profile

The baseline target model is `Qwen3.5-9B` quantized to `Q4_K_M`, served locally via an OpenAI-compatible endpoint such as Magnitude (`http://127.0.0.1:10101/inference/v1`):

- **Model weights and KV cache:** Roughly 5.6 GB for `Q4_K_M` weights plus 1 to 2 GB for runtime overhead and a compact context window, fitting comfortably in an 8 GB to 12 GB GPU.
- **Request parameters:** `temperature: 0.0`, `max_tokens: 256`, and `reasoning_effort: "none"`. Disabling chain-of-thought reasoning avoids long hidden token bursts and keeps responses to 25 to 60 output tokens.
- **Turn latency:** With `StateSnapshot` bounded to `<= 2,000` tokens (typically 300 to 900 tokens in M0) and single-turn stateless prompts, prompt prefill plus short JSON decoding completes in roughly 0.4 to 1.5 seconds on consumer workstation GPUs. Because turns are event-driven rather than per-tick, a 20-turn M0 run spends most of its wall-clock time walking and mining inside Minecraft rather than waiting on inference.
