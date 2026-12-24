#!/usr/bin/env bash
# Run an isolated M0 or M1 eval episode on vanservium.
#
# Prerequisites (all present on vanservium as of 2026-12-24):
#   - Crystal >= 1.17.0 (shards install && shards build)
#   - Docker with compose plugin (agent in docker group)
#   - Magnitude serving Qwen3.5-9B on http://127.0.0.1:10101/inference/v1
#
# Usage:
#   ./scripts/run-eval.sh                      # M0, default seed
#   ./scripts/run-eval.sh --milestone M1        # M1, default seed
#   ./scripts/run-eval.sh --milestone M1 --seed-id hills-coast-02
#   ./scripts/run-eval.sh --milestone M1 --max-turns 100

set -euo pipefail

# --- Cleanup trap: always tear down the Minecraft container on exit ---
cleanup() {
  if [ -n "${COMPOSE_STARTED:-}" ]; then
    echo ""
    echo "--- Cleaning up (trap) ---"
    docker compose -p rosegold-dragon-eval -f harness/docker-compose.yml down -v 2>/dev/null || true
  fi
}
trap cleanup EXIT

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"

MILESTONE="M0"
SEED_ID="forest-plains-01"
MAX_TURNS=""
MODEL_URL="http://127.0.0.1:10101/inference/v1"
MODEL="hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf"
PORT=25585
BOT_TIMEOUT=300

while [[ $# -gt 0 ]]; do
  case "$1" in
    --milestone) MILESTONE="$2"; shift 2;;
    --seed-id) SEED_ID="$2"; shift 2;;
    --max-turns) MAX_TURNS="$2"; shift 2;;
    --model-url) MODEL_URL="$2"; shift 2;;
    --model) MODEL="$2"; shift 2;;
    --port) PORT="$2"; shift 2;;
    --timeout) BOT_TIMEOUT="$2"; shift 2;;
    *) echo "Unknown option: $1"; exit 1;;
  esac
done

# Resolve seed value from seeds.json
SEED_VALUE=$(python3 -c "
import json, sys
seeds = json.load(open('harness/seeds.json'))
for s in seeds['fixed_seeds']:
    if s['id'] == '$SEED_ID':
        print(s['seed']); sys.exit(0)
print('UNKNOWN', file=sys.stderr)
sys.exit(1)
" 2>/dev/null) || {
  echo "ERROR: Unknown seed-id '$SEED_ID'"
  exit 1
}

# Default max_turns by milestone
if [ -z "$MAX_TURNS" ]; then
  case "${MILESTONE^^}" in
    M0) MAX_TURNS=20;;
    M1) MAX_TURNS=50;;
    *)  MAX_TURNS=100;;
  esac
fi

TIMESTAMP=$(date -u +%Y%m%dT%H%M%SZ)
OUT_DIR="runs/${TIMESTAMP}-${MILESTONE,,}-${SEED_ID}"

echo "=== rosegold-dragon eval ==="
echo "Milestone:  $MILESTONE"
echo "Seed:       $SEED_ID ($SEED_VALUE)"
echo "Max turns:  $MAX_TURNS"
echo "Model:      $MODEL"
echo "Model URL:  $MODEL_URL"
echo "Output:     $OUT_DIR"
echo "Timeout:    ${BOT_TIMEOUT}s"
echo ""

# Ensure binary
if [ ! -f bin/rosegold-dragon ]; then
  echo "Building rosegold-dragon..."
  shards install
  shards build
fi

# Start Minecraft server via Docker
export MC_PORT=$PORT
export MC_SEED=$SEED_VALUE

echo "--- Starting Minecraft server ---"
docker compose -p rosegold-dragon-eval -f harness/docker-compose.yml down -v 2>/dev/null || true
# Wipe bind-mounted world data so MC_SEED takes effect (docker down -v doesn't delete host bind mounts)
rm -rf harness/data
COMPOSE_STARTED=1
docker compose -p rosegold-dragon-eval -f harness/docker-compose.yml up -d

WAIT_TIMEOUT=180
START_T=$(date +%s)
while true; do
  LOGS=$(docker compose -p rosegold-dragon-eval -f harness/docker-compose.yml logs --no-color 2>&1)
  if echo "$LOGS" | grep -q "Done ("; then
    echo "Server ready!"
    break
  fi
  NOW_T=$(date +%s)
  if [ $((NOW_T - START_T)) -ge $WAIT_TIMEOUT ]; then
    echo "ERROR: Server did not start within ${WAIT_TIMEOUT}s"
    docker compose -p rosegold-dragon-eval -f harness/docker-compose.yml logs --tail=20
    exit 1
  fi
  sleep 3
done

# Run the bot
mkdir -p "$OUT_DIR"
echo ""
echo "--- Running bot (${MILESTONE}, ${MAX_TURNS} turns, ${BOT_TIMEOUT}s timeout) ---"
timeout "$BOT_TIMEOUT" ./bin/rosegold-dragon \
  --server "127.0.0.1:${PORT}" \
  --seed "$SEED_VALUE" \
  --model-url "$MODEL_URL" \
  --model "$MODEL" \
  --milestone "$MILESTONE" \
  --trace-dir "$OUT_DIR" \
  --max-turns "$MAX_TURNS" 2>&1 || {
    RC=$?
    if [ $RC -eq 124 ]; then
      echo "WARNING: Bot timed out after ${BOT_TIMEOUT}s"
    else
      echo "Bot exited with code $RC"
    fi
  }

# Grade
echo ""
echo "--- Grading ---"
python3 harness/grade.py \
  --trace "$OUT_DIR/trace.jsonl" \
  --milestone "$MILESTONE" \
  --out "$OUT_DIR/score.json" 2>&1 || true

# Show results
echo ""
echo "=== Results ==="
if [ -f "$OUT_DIR/score.json" ]; then
  python3 -c "
import json
score = json.load(open('$OUT_DIR/score.json'))
print('Passed:', score.get('passed', False))
print('Checks:', json.dumps(score.get('checks', {}), indent=2))
metrics = score.get('metrics', {})
print(f\"Turns: {metrics.get('turns', '?')}\")
print(f\"LLM calls: {metrics.get('llm_calls', '?')}\")
print(f\"Errors: {metrics.get('errors', '?')}\")
print(f\"Avg LLM latency: {metrics.get('avg_llm_latency_ms', '?')}ms\")
"
else
  echo "No score file generated"
fi

# Cleanup handled by EXIT trap

echo ""
echo "Output: $OUT_DIR"
echo "Done."
