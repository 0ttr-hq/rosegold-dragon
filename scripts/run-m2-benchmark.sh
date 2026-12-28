#!/usr/bin/env bash
# Run the M2 benchmark suite across the 5 fixed seeds in harness/seeds.json.
# Drives Docker Compose and the Crystal runner/grader directly with bash and jq.
#
# Environment variables:
#   MODEL_URL    OpenAI-compatible base URL (default: http://127.0.0.1:10101/inference/v1)
#   MODEL        Model identifier (default: hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf)
#   MAX_TURNS    Maximum turns per seed (default: 400)
#   MAX_MINUTES  Wall-clock episode limit in minutes (default: 90)
#   BOT_TIMEOUT  Hard process timeout in seconds (default: 5700)
#   BASE_PORT    Starting localhost port; seed i uses BASE_PORT + i (default: 25585)
#   PARALLEL     Unset/0/false for sequential, 1/true/yes for all 5, or N >= 2 workers
#   PROJECT_TAG  Optional suffix for the Docker Compose project names, so two suites can run at once

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"

command -v jq >/dev/null 2>&1 || { echo "ERROR: jq is required"; exit 1; }
command -v docker >/dev/null 2>&1 || { echo "ERROR: docker is required"; exit 1; }

MODEL_URL="${MODEL_URL:-http://127.0.0.1:10101/inference/v1}"
MODEL="${MODEL:-hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf}"
MAX_TURNS="${MAX_TURNS:-400}"
MAX_MINUTES="${MAX_MINUTES:-90}"
BOT_TIMEOUT="${BOT_TIMEOUT:-5700}"
BASE_PORT="${BASE_PORT:-25585}"
PARALLEL="${PARALLEL:-}"
PROJECT_TAG="${PROJECT_TAG:-}"

TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
BENCH_DIR="runs/m2-benchmark-${TIMESTAMP}"
mkdir -p "$BENCH_DIR"

STARTED_LIST="$BENCH_DIR/.started-projects"
: > "$STARTED_LIST"

cleanup() {
  if [ -f "$STARTED_LIST" ]; then
    while IFS=$'\t' read -r project compose_file; do
      [ -n "$project" ] && [ -f "$compose_file" ] || continue
      docker compose -p "$project" -f "$compose_file" down -v >/dev/null 2>&1 || true
    done < "$STARTED_LIST"
  fi
}
trap cleanup EXIT INT TERM

if [ ! -f bin/rosegold-dragon ] || [ ! -f bin/rosegold-dragon-grade ]; then
  echo "Building rosegold-dragon and rosegold-dragon-grade..."
  shards build
fi

mapfile -t SEED_ROWS < <(jq -r '.fixed_seeds[] | "\(.id)\t\(.seed)"' harness/seeds.json)
TOTAL="${#SEED_ROWS[@]}"
if [ "$TOTAL" -eq 0 ]; then
  echo "ERROR: no fixed_seeds found in harness/seeds.json"
  exit 1
fi

WORKERS=1
case "${PARALLEL,,}" in
  ""|"0"|"false"|"no") WORKERS=1;;
  "1"|"true"|"yes")    WORKERS="$TOTAL";;
  *)
    if [[ "$PARALLEL" =~ ^[0-9]+$ ]] && [ "$PARALLEL" -ge 1 ]; then
      WORKERS="$PARALLEL"
    else
      echo "ERROR: invalid PARALLEL value '$PARALLEL'"
      exit 1
    fi
    ;;
esac

echo "=== M2 Benchmark Suite ==="
echo "Date:        $(date -u)"
echo "Model:       $MODEL"
echo "Model URL:   $MODEL_URL"
echo "Max turns:   $MAX_TURNS"
echo "Max minutes: $MAX_MINUTES"
echo "Timeout:     ${BOT_TIMEOUT}s per seed"
echo "Base port:   $BASE_PORT"
echo "Workers:     $WORKERS"
echo "Output:      $BENCH_DIR"
echo ""

run_seed() {
  local idx="$1"
  local seed_id="$2"
  local seed_value="$3"
  local port=$((BASE_PORT + idx))
  local seed_dir="$BENCH_DIR/$seed_id"
  local data_dir="$seed_dir/mc-data"
  local compose_file="$seed_dir/docker-compose.yml"
  local project="rosegold-dragon-m2-${seed_id}${PROJECT_TAG:+-$PROJECT_TAG}"
  local log_file="$seed_dir/run.log"

  mkdir -p "$seed_dir"
  rm -rf "$data_dir"
  mkdir -p "$data_dir"

  cat > "$compose_file" <<EOF
services:
  mc:
    image: itzg/minecraft-server:java25
    ports:
      - "127.0.0.1:${port}:25565"
    environment:
      EULA: "TRUE"
      TYPE: "VANILLA"
      VERSION: "26.1"
      MEMORY: "2G"
      ONLINE_MODE: "FALSE"
      SPAWN_PROTECTION: "0"
      MAX_TICK_TIME: "-1"
      DIFFICULTY: "normal"
      SEED: "${seed_value}"
      VIEW_DISTANCE: "8"
      SIMULATION_DISTANCE: "8"
      ENABLE_RCON: "false"
    volumes:
      - ./mc-data:/data
EOF

  printf "%s\t%s\n" "$project" "$compose_file" >> "$STARTED_LIST"

  {
    echo "=== Seed: $seed_id ($seed_value) on port $port ==="
    docker compose -p "$project" -f "$compose_file" down -v >/dev/null 2>&1 || true
    docker compose -p "$project" -f "$compose_file" up -d

    local wait_timeout=180
    local start_t
    start_t="$(date +%s)"
    while true; do
      local logs
      logs="$(docker compose -p "$project" -f "$compose_file" logs --no-color 2>&1 || true)"
      if echo "$logs" | grep -q "Done ("; then
        echo "Server ready on port $port"
        break
      fi
      local now_t
      now_t="$(date +%s)"
      if [ $((now_t - start_t)) -ge "$wait_timeout" ]; then
        echo "ERROR: Server for $seed_id did not start within ${wait_timeout}s"
        docker compose -p "$project" -f "$compose_file" logs --tail=20 || true
        docker compose -p "$project" -f "$compose_file" down -v >/dev/null 2>&1 || true
        return 1
      fi
      sleep 3
    done

    timeout "$BOT_TIMEOUT" ./bin/rosegold-dragon \
      --server "127.0.0.1:${port}" \
      --seed "$seed_value" \
      --model-url "$MODEL_URL" \
      --model "$MODEL" \
      --milestone M2 \
      --trace-dir "$seed_dir" \
      --max-turns "$MAX_TURNS" \
      --max-minutes "$MAX_MINUTES" || {
        local rc=$?
        if [ "$rc" -eq 124 ]; then
          echo "WARNING: Bot timed out after ${BOT_TIMEOUT}s"
        else
          echo "Bot exited with code $rc"
        fi
      }

    ./bin/rosegold-dragon-grade \
      --trace "$seed_dir/trace.jsonl" \
      --milestone M2 \
      --out "$seed_dir/score.json" || true

    docker compose -p "$project" -f "$compose_file" down -v >/dev/null 2>&1 || true
  } > "$log_file" 2>&1

  if [ -f "$seed_dir/score.json" ]; then
    local passed
    local stage
    passed="$(jq -r '.passed // false' "$seed_dir/score.json")"
    stage="$(jq -r '.metrics.highest_stage // "none"' "$seed_dir/score.json")"
    echo "Seed $seed_id: passed=$passed stage=$stage"
  else
    echo "Seed $seed_id: NO SCORE (see $log_file)"
  fi
}

if [ "$WORKERS" -le 1 ]; then
  for idx in "${!SEED_ROWS[@]}"; do
    IFS=$'\t' read -r sid sval <<< "${SEED_ROWS[$idx]}"
    run_seed "$idx" "$sid" "$sval" || true
  done
else
  active=0
  pids=()
  for idx in "${!SEED_ROWS[@]}"; do
    IFS=$'\t' read -r sid sval <<< "${SEED_ROWS[$idx]}"
    run_seed "$idx" "$sid" "$sval" &
    pids+=("$!")
    active=$((active + 1))
    if [ "$active" -ge "$WORKERS" ]; then
      wait "${pids[0]}" || true
      pids=("${pids[@]:1}")
      active=$((active - 1))
    fi
  done
  for pid in "${pids[@]}"; do
    wait "$pid" || true
  done
fi

SUMMARY="$BENCH_DIR/SUMMARY.md"
PASS=0
{
  echo "# M2 Benchmark Summary"
  echo ""
  echo "Date: $(date -u +%Y-%m-%d)"
  echo "Model: \`$MODEL\`"
  echo ""
  echo "| Seed | Value | Result | Stage | Rods | Deaths | Turns | Max Tokens | Avg Latency (ms) | Errors |"
  echo "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |"
  for row in "${SEED_ROWS[@]}"; do
    IFS=$'\t' read -r sid sval <<< "$row"
    score_file="$BENCH_DIR/$sid/score.json"
    if [ -f "$score_file" ]; then
      passed="$(jq -r '.passed // false' "$score_file")"
      res="FAIL"
      if [ "$passed" = "true" ]; then
        res="PASS"
        PASS=$((PASS + 1))
      fi
      stage="$(jq -r '.metrics.highest_stage // "?"' "$score_file")"
      rods="$(jq -r '.metrics.max_blaze_rods // "?"' "$score_file")"
      deaths="$(jq -r '.metrics.deaths // "?"' "$score_file")"
      turns="$(jq -r '.metrics.turns // "?"' "$score_file")"
      max_tok="$(jq -r '.metrics.max_snapshot_tokens // "?"' "$score_file")"
      avg_lat="$(jq -r '(.metrics.avg_llm_latency_ms // 0) | floor' "$score_file")"
      errors="$(jq -r '.metrics.errors // "?"' "$score_file")"
      echo "| $sid | $sval | $res | $stage | $rods | $deaths | $turns | $max_tok | $avg_lat | $errors |"
    else
      echo "| $sid | $sval | NO DATA | ? | ? | ? | ? | ? | ? | ? |"
    fi
  done
  pct=$((PASS * 100 / TOTAL))
  echo ""
  echo "Pass rate: ${PASS}/${TOTAL} (${pct}%)"
} > "$SUMMARY"

rm -f "$STARTED_LIST"
cat "$SUMMARY"
echo ""
echo "Artifacts: $BENCH_DIR"
