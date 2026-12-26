#!/usr/bin/env bash
# Run the full M1 benchmark suite (all 5 fixed seeds).
# Outputs a summary table to stdout and writes per-seed artifacts under runs/m1-benchmark-<timestamp>/
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"

MODEL_URL="${MODEL_URL:-http://127.0.0.1:10101/inference/v1}"
MODEL="${MODEL:-hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf}"
MAX_TURNS="${MAX_TURNS:-50}"
BOT_TIMEOUT="${BOT_TIMEOUT:-540}"

TIMESTAMP=$(date -u +%Y%m%dT%H%M%SZ)
BENCH_DIR="runs/m1-benchmark-${TIMESTAMP}"
mkdir -p "$BENCH_DIR"

SEEDS=$(python3 -c "
import json
seeds = json.load(open('harness/seeds.json'))
for s in seeds['fixed_seeds']:
    print(s['id'])
")

echo "=== M1 Benchmark Suite ==="
echo "Date:       $(date -u)"
echo "Model:      $MODEL"
echo "Max turns:  $MAX_TURNS"
echo "Timeout:    ${BOT_TIMEOUT}s per seed"
echo "Output:     $BENCH_DIR"
echo ""

PASS=0
FAIL=0
TOTAL=0

for SEED_ID in $SEEDS; do
  TOTAL=$((TOTAL + 1))
  echo "--- Seed: $SEED_ID ---"

  SEED_DIR="$BENCH_DIR/$SEED_ID"
  mkdir -p "$SEED_DIR"

  bash scripts/run-eval.sh \
    --milestone M1 \
    --seed-id "$SEED_ID" \
    --max-turns "$MAX_TURNS" \
    --timeout "$BOT_TIMEOUT" \
    --model-url "$MODEL_URL" \
    --model "$MODEL" > "$SEED_DIR/run.log" 2>&1 || true

  # Extract the output directory from run-eval.sh's log
  LATEST_RUN=$(grep -oP '(?<=^Output: ).*' "$SEED_DIR/run.log" 2>/dev/null | tail -1 || true)
  if [ -n "$LATEST_RUN" ] && [ -d "$LATEST_RUN" ]; then
    cp -r "$LATEST_RUN"/* "$SEED_DIR/" 2>/dev/null || true
  fi

  if [ -f "$SEED_DIR/score.json" ]; then
    PASSED=$(python3 -c "import json; print(json.load(open('$SEED_DIR/score.json')).get('passed', False))")
    if [ "$PASSED" = "True" ]; then
      echo "  Result: PASS"
      PASS=$((PASS + 1))
    else
      echo "  Result: FAIL"
      FAIL=$((FAIL + 1))
    fi
  else
    echo "  Result: NO SCORE"
    FAIL=$((FAIL + 1))
  fi
  echo ""
done

echo "=== Summary ==="
echo "Pass: $PASS / $TOTAL"
echo "Fail: $FAIL / $TOTAL"
echo "Pass rate: $(python3 -c "print(f'{$PASS/$TOTAL*100:.0f}%')")"
echo ""
echo "Artifacts: $BENCH_DIR"

# Generate summary markdown
python3 -c "
import json, os, sys

bench_dir = '$BENCH_DIR'
seeds = json.load(open('harness/seeds.json'))['fixed_seeds']
rows = []
for s in seeds:
    sid = s['id']
    score_path = os.path.join(bench_dir, sid, 'score.json')
    if os.path.isfile(score_path):
        score = json.load(open(score_path))
        m = score.get('metrics', {})
        rows.append({
            'seed_id': sid,
            'seed': s['seed'],
            'passed': 'PASS' if score.get('passed') else 'FAIL',
            'turns': m.get('turns', '?'),
            'avg_latency': f\"{m.get('avg_llm_latency_ms', 0):.0f}\",
            'errors': m.get('errors', '?'),
        })
    else:
        rows.append({'seed_id': sid, 'seed': s['seed'], 'passed': 'NO DATA', 'turns': '?', 'avg_latency': '?', 'errors': '?'})

with open(os.path.join(bench_dir, 'SUMMARY.md'), 'w') as f:
    f.write('# M1 Benchmark Summary\n\n')
    f.write(f'Date: $(date -u +%Y-%m-%d)\n')
    f.write(f'Model: \`$MODEL\`\n\n')
    f.write('| Seed | Value | Result | Turns | Avg Latency (ms) | Errors |\n')
    f.write('| --- | --- | --- | --- | --- | --- |\n')
    for r in rows:
        f.write(f\"| {r['seed_id']} | {r['seed']} | {r['passed']} | {r['turns']} | {r['avg_latency']} | {r['errors']} |\n\")
    total = len(rows)
    passed = sum(1 for r in rows if r['passed'] == 'PASS')
    f.write(f'\nPass rate: {passed}/{total} ({passed/total*100:.0f}%)\n')
print(f'Summary written to {bench_dir}/SUMMARY.md')
" || true
