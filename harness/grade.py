#!/usr/bin/env python3
"""Grade a rosegold-dragon JSONL trace and optional Minecraft advancements."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any


FOOD_ITEMS = {
    "golden_apple",
    "cooked_beef",
    "cooked_porkchop",
    "cooked_mutton",
    "cooked_salmon",
    "cooked_chicken",
    "cooked_cod",
    "cooked_rabbit",
    "bread",
    "baked_potato",
    "pumpkin_pie",
    "rabbit_stew",
    "mushroom_stew",
    "beetroot_soup",
    "carrot",
    "apple",
    "melon_slice",
    "sweet_berries",
    "dried_kelp",
    "beetroot",
    "beef",
    "porkchop",
    "mutton",
    "chicken",
    "rabbit",
    "cod",
    "salmon",
}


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


def _inv_count(inv: dict[str, Any], item: str) -> int:
    total = 0
    for key, val in inv.items():
        if strip_mc_prefix(str(key)) == item and isinstance(val, int) and val > 0:
            total += val
    return total


def _inv_food_total(inv: dict[str, Any]) -> int:
    total = 0
    for key, val in inv.items():
        if strip_mc_prefix(str(key)) in FOOD_ITEMS and isinstance(val, int) and val > 0:
            total += val
    return total


def _common_metrics(
    events: list[dict[str, Any]],
    advancements: list[str],
) -> tuple[bool, bool, list[int], dict[int, dict[str, Any]], dict[str, Any]]:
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
        "advancements_count": len(advancements),
        "advancements_earned": advancements,
    }

    return connected, valid_snapshot, snapshot_tokens, llm_by_turn, metrics


def grade_m0(
    events: list[dict[str, Any]],
    advancements: list[str],
) -> dict[str, Any]:
    connected, valid_snapshot, _snapshot_tokens, llm_by_turn, metrics = _common_metrics(
        events, advancements
    )
    tool_events = [e for e in events if e.get("event") == "tool_result"]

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
            llm_args = (
                llm_turn.get("args") if isinstance(llm_turn.get("args"), dict) else {}
            )
            raw_name = (
                details.get("block_name")
                or args.get("name")
                or llm_args.get("name")
                or ""
            )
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
    metrics["oak_log_collected_max"] = oak_log_collected_max

    return {
        "passed": passed,
        "milestone": "M0",
        "checks": checks,
        "metrics": metrics,
    }


def grade_m1(
    events: list[dict[str, Any]],
    advancements: list[str],
) -> dict[str, Any]:
    connected, valid_snapshot, _snapshot_tokens, _llm_by_turn, metrics = (
        _common_metrics(events, advancements)
    )
    interrupt_events = [e for e in events if e.get("event") == "interrupt"]

    has_stone_pickaxe = False
    has_stone_sword = False
    has_furnace = False
    has_crafting_table = False
    has_enclosed_shelter = False
    max_food_count = 0
    max_time_of_day = 0
    max_alive_time_of_day = 0
    completion_time_of_day: int | None = None

    def _maybe_record_completion(tod: int | None, alive: bool) -> None:
        nonlocal completion_time_of_day
        if completion_time_of_day is not None or not alive or tod is None:
            return
        if (
            has_stone_pickaxe
            and has_stone_sword
            and has_furnace
            and has_crafting_table
            and max_food_count >= 8
            and has_enclosed_shelter
        ):
            completion_time_of_day = tod

    last_tod: int | None = None
    last_alive = True

    for ev in events:
        etype = ev.get("event")
        data = ev.get("data")
        if not isinstance(data, dict):
            continue

        if etype == "snapshot":
            snap = data.get("snapshot")
            if not isinstance(snap, dict):
                continue

            inv = snap.get("inventory")
            if isinstance(inv, dict):
                if _inv_count(inv, "stone_pickaxe") >= 1:
                    has_stone_pickaxe = True
                if _inv_count(inv, "stone_sword") >= 1:
                    has_stone_sword = True
                if _inv_count(inv, "furnace") >= 1:
                    has_furnace = True
                if _inv_count(inv, "crafting_table") >= 1:
                    has_crafting_table = True
                max_food_count = max(max_food_count, _inv_food_total(inv))

            nearby_blocks = snap.get("nearby_blocks")
            if isinstance(nearby_blocks, list):
                for blk in nearby_blocks:
                    if not isinstance(blk, dict):
                        continue
                    bname = strip_mc_prefix(str(blk.get("name") or ""))
                    if bname == "furnace":
                        has_furnace = True
                    elif bname == "crafting_table":
                        has_crafting_table = True

            if snap.get("in_shelter") is True:
                has_enclosed_shelter = True

            health = snap.get("health")
            alive = True if not isinstance(health, (int, float)) else health > 0
            last_alive = alive

            tod = snap.get("time_of_day")
            if isinstance(tod, int):
                last_tod = tod
                max_time_of_day = max(max_time_of_day, tod)
                if alive:
                    max_alive_time_of_day = max(max_alive_time_of_day, tod)
                _maybe_record_completion(tod, alive)

        elif etype == "tool_result":
            tool = data.get("tool")
            ok = data.get("ok") is True
            args = data.get("args") if isinstance(data.get("args"), dict) else {}
            details = (
                data.get("details") if isinstance(data.get("details"), dict) else {}
            )

            if tool == "craft_item" and ok:
                item = strip_mc_prefix(
                    str(details.get("item") or args.get("item") or "")
                )
                if item == "stone_pickaxe":
                    has_stone_pickaxe = True
                elif item == "stone_sword":
                    has_stone_sword = True
                elif item == "furnace":
                    has_furnace = True
                elif item == "crafting_table":
                    has_crafting_table = True
                if details.get("placed_table") is True:
                    has_crafting_table = True
            elif tool == "smelt_item":
                if ok or details.get("placed_furnace") is True:
                    has_furnace = True
            elif tool == "build_shelter":
                if ok and details.get("enclosed") is True:
                    has_enclosed_shelter = True

            _maybe_record_completion(last_tod, last_alive)

        elif etype == "run_end":
            m1_status = data.get("m1_status")
            if isinstance(m1_status, dict):
                if m1_status.get("has_stone_pickaxe") is True:
                    has_stone_pickaxe = True
                if m1_status.get("has_stone_sword") is True:
                    has_stone_sword = True
                if m1_status.get("has_furnace") is True:
                    has_furnace = True
                if m1_status.get("has_crafting_table") is True:
                    has_crafting_table = True
                if m1_status.get("in_shelter") is True:
                    has_enclosed_shelter = True
                fc = m1_status.get("food_count")
                if isinstance(fc, int):
                    max_food_count = max(max_food_count, fc)

                alive = m1_status.get("alive") is not False
                comp_tod = m1_status.get("completed_time_of_day")
                end_tod = m1_status.get("time_of_day")
                if isinstance(end_tod, int):
                    max_time_of_day = max(max_time_of_day, end_tod)
                    if alive:
                        max_alive_time_of_day = max(max_alive_time_of_day, end_tod)
                if isinstance(comp_tod, int):
                    _maybe_record_completion(comp_tod, alive)
                elif isinstance(end_tod, int):
                    _maybe_record_completion(end_tod, alive)

    has_enough_food = max_food_count >= 8
    all_items_and_shelter = (
        has_stone_pickaxe
        and has_stone_sword
        and has_furnace
        and has_crafting_table
        and has_enough_food
        and has_enclosed_shelter
    )
    before_night1_end_or_day2 = (
        all_items_and_shelter
        and completion_time_of_day is not None
        and completion_time_of_day < 23000
    ) or (max_alive_time_of_day >= 24000)

    checks = {
        "connected": connected,
        "valid_snapshot": valid_snapshot,
        "has_stone_pickaxe": has_stone_pickaxe,
        "has_stone_sword": has_stone_sword,
        "has_furnace": has_furnace,
        "has_crafting_table": has_crafting_table,
        "has_enough_food": has_enough_food,
        "has_enclosed_shelter": has_enclosed_shelter,
        "before_night1_end_or_day2": before_night1_end_or_day2,
    }
    passed = all(checks.values())

    metrics["max_food_count"] = max_food_count
    metrics["interrupts"] = len(interrupt_events)
    metrics["max_time_of_day"] = max_time_of_day
    metrics["completion_time_of_day"] = completion_time_of_day

    return {
        "passed": passed,
        "milestone": "M1",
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
    if normalized == "M1":
        return grade_m1(events, advancements)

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
        help="Milestone to grade (M0 or M1, default: M0)",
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
