#!/usr/bin/env python3
"""Grade a rosegold-dragon JSONL trace and optional Minecraft advancements."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any


def load_trace(trace_path: Path) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    if not trace_path.is_file():
        return events
    with trace_path.open("r", encoding="utf-8") as fh:
        for line in fh:
            stripped = line.strip()
            if not stripped:
                continue
            try:
                record = json.loads(stripped)
            except json.JSONDecodeError:
                continue
            if isinstance(record, dict):
                events.append(record)
    return events


def load_advancements(advancements_dir: Path | None) -> list[str]:
    earned: set[str] = set()
    if advancements_dir is None or not advancements_dir.is_dir():
        return []
    for path in sorted(advancements_dir.glob("*.json")):
        try:
            payload = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            continue
        if not isinstance(payload, dict):
            continue
        for key, value in payload.items():
            if key == "DataVersion":
                continue
            if isinstance(value, dict) and value.get("done") is True:
                earned.add(key)
    return sorted(earned)


def strip_mc_prefix(name: str) -> str:
    return name[len("minecraft:") :] if name.startswith("minecraft:") else name


def grade_m0(
    events: list[dict[str, Any]],
    advancements: list[str],
) -> dict[str, Any]:
    spawn_events = [e for e in events if e.get("event") == "spawn"]
    snapshot_events = [e for e in events if e.get("event") == "snapshot"]
    llm_events = [e for e in events if e.get("event") == "llm_response"]
    tool_events = [e for e in events if e.get("event") == "tool_result"]
    error_events = [e for e in events if e.get("event") == "error"]

    connected = len(spawn_events) > 0

    snapshot_tokens: list[int] = []
    for ev in snapshot_events:
        data = ev.get("data")
        if isinstance(data, dict) and isinstance(data.get("estimated_tokens"), int):
            snapshot_tokens.append(data["estimated_tokens"])

    valid_snapshot = any(tokens <= 2000 for tokens in snapshot_tokens)

    # Index LLM decisions by turn so tool results can be attributed to LLM calls.
    llm_by_turn: dict[int, dict[str, Any]] = {}
    latencies: list[int] = []
    prompt_tokens_total = 0
    completion_tokens_total = 0

    for ev in llm_events:
        data = ev.get("data")
        if not isinstance(data, dict):
            continue
        turn = data.get("turn")
        if isinstance(turn, int):
            llm_by_turn[turn] = data
        if isinstance(data.get("latency_ms"), (int, float)):
            latencies.append(int(data["latency_ms"]))
        if isinstance(data.get("prompt_tokens"), int):
            prompt_tokens_total += data["prompt_tokens"]
        if isinstance(data.get("completion_tokens"), int):
            completion_tokens_total += data["completion_tokens"]

    llm_move_to_ok = False
    llm_gather_oak_log_ok = False
    oak_log_collected_max = 0

    for ev in tool_events:
        data = ev.get("data")
        if not isinstance(data, dict):
            continue
        turn = data.get("turn")
        tool = data.get("tool")
        ok = data.get("ok") is True
        args = data.get("args") if isinstance(data.get("args"), dict) else {}
        details = data.get("details") if isinstance(data.get("details"), dict) else {}

        llm_turn = llm_by_turn.get(turn) if isinstance(turn, int) else None
        if llm_turn is None or llm_turn.get("tool") != tool:
            continue

        if tool == "move_to" and ok:
            llm_move_to_ok = True

        if tool == "gather_blocks":
            llm_args = llm_turn.get("args") if isinstance(llm_turn.get("args"), dict) else {}
            raw_name = details.get("block_name") or args.get("name") or llm_args.get("name") or ""
            block_name = strip_mc_prefix(str(raw_name))
            collected = details.get("collected")
            collected_int = collected if isinstance(collected, int) else 0
            if block_name == "oak_log":
                oak_log_collected_max = max(oak_log_collected_max, collected_int)
                if ok and collected_int >= 4:
                    llm_gather_oak_log_ok = True

    checks = {
        "connected": connected,
        "valid_snapshot": valid_snapshot,
        "llm_move_to_ok": llm_move_to_ok,
        "llm_gather_oak_log_ok": llm_gather_oak_log_ok,
    }
    passed = all(checks.values())

    avg_latency_ms = round(sum(latencies) / len(latencies), 2) if latencies else 0.0

    metrics = {
        "events_total": len(events),
        "turns": len(snapshot_events),
        "llm_calls": len(llm_events),
        "tool_calls": len(tool_events),
        "errors": len(error_events),
        "max_snapshot_tokens": max(snapshot_tokens) if snapshot_tokens else 0,
        "avg_llm_latency_ms": avg_latency_ms,
        "prompt_tokens_total": prompt_tokens_total,
        "completion_tokens_total": completion_tokens_total,
        "oak_log_collected_max": oak_log_collected_max,
        "advancements_count": len(advancements),
        "advancements_earned": advancements,
    }

    return {
        "passed": passed,
        "milestone": "M0",
        "checks": checks,
        "metrics": metrics,
    }


def grade_trace(
    trace_path: Path,
    milestone: str,
    advancements_dir: Path | None = None,
) -> dict[str, Any]:
    events = load_trace(trace_path)
    advancements = load_advancements(advancements_dir)

    normalized = milestone.strip().upper()
    if normalized == "M0":
        return grade_m0(events, advancements)

    raise ValueError(f"Unsupported milestone: {milestone}")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Grade a rosegold-dragon evaluation trace."
    )
    parser.add_argument(
        "--trace",
        required=True,
        type=Path,
        help="Path to trace.jsonl",
    )
    parser.add_argument(
        "--milestone",
        default="M0",
        help="Milestone to grade (default: M0)",
    )
    parser.add_argument(
        "--advancements",
        type=Path,
        default=None,
        help="Optional directory containing Minecraft advancement JSON files",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=None,
        help="Optional path to write scorecard JSON",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        scorecard = grade_trace(args.trace, args.milestone, args.advancements)
    except ValueError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 2

    rendered = json.dumps(scorecard, indent=2)
    if args.out is not None:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(rendered + "\n", encoding="utf-8")

    print(rendered)
    return 0 if scorecard["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
