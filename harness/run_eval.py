#!/usr/bin/env python3
"""Run an isolated Minecraft 26.1 evaluation episode for rosegold-dragon."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import shlex
import shutil
import subprocess
import sys
import time
from pathlib import Path


HARNESS_DIR = Path(__file__).resolve().parent
REPO_ROOT = HARNESS_DIR.parent
COMPOSE_FILE = HARNESS_DIR / "docker-compose.yml"
SEEDS_FILE = HARNESS_DIR / "seeds.json"
GRADE_SCRIPT = HARNESS_DIR / "grade.py"
DATA_DIR = HARNESS_DIR / "data"
COMPOSE_PROJECT = "rosegold-dragon-eval"


def resolve_seed(seed_id: str | None, explicit_seed: str | None) -> tuple[str, str]:
    if explicit_seed is not None:
        return (seed_id or f"seed-{explicit_seed}", explicit_seed)

    seeds_data = json.loads(SEEDS_FILE.read_text(encoding="utf-8"))
    fixed = seeds_data.get("fixed_seeds", [])
    if not fixed:
        raise RuntimeError(f"No fixed_seeds found in {SEEDS_FILE}")

    if seed_id is None:
        entry = fixed[0]
        return (str(entry["id"]), str(entry["seed"]))

    for entry in fixed:
        if entry.get("id") == seed_id:
            return (str(entry["id"]), str(entry["seed"]))

    available = ", ".join(str(e.get("id")) for e in fixed)
    raise ValueError(f"Unknown --seed-id '{seed_id}'. Available: {available}")


def wipe_data_dir(data_dir: Path) -> None:
    if data_dir.exists():
        shutil.rmtree(data_dir)
    data_dir.mkdir(parents=True, exist_ok=True)


def compose_cmd(docker_cmd: str, *args: str) -> list[str]:
    base = shlex.split(docker_cmd)
    return [
        *base,
        "compose",
        "-p",
        COMPOSE_PROJECT,
        "-f",
        str(COMPOSE_FILE),
        *args,
    ]


def wait_for_server_ready(
    docker_cmd: str,
    env: dict[str, str],
    timeout_seconds: int,
) -> None:
    deadline = time.monotonic() + timeout_seconds
    cmd = compose_cmd(docker_cmd, "logs", "--no-color")
    while time.monotonic() < deadline:
        proc = subprocess.run(
            cmd,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        combined = proc.stdout + "\n" + proc.stderr
        if "Done (" in combined:
            return
        time.sleep(2.0)

    raise TimeoutError(
        f"Minecraft server did not log 'Done (' within {timeout_seconds} seconds."
    )


def copy_advancements(data_dir: Path, out_dir: Path) -> Path | None:
    src_dir = data_dir / "world" / "advancements"
    if not src_dir.is_dir():
        return None
    files = sorted(src_dir.glob("*.json"))
    if not files:
        return None

    dst_dir = out_dir / "advancements"
    dst_dir.mkdir(parents=True, exist_ok=True)
    for src_file in files:
        shutil.copy2(src_file, dst_dir / src_file.name)
    return dst_dir


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Run a reproducible rosegold-dragon evaluation episode."
    )
    seed_group = parser.add_mutually_exclusive_group()
    seed_group.add_argument(
        "--seed-id",
        default=None,
        help="Seed ID from harness/seeds.json (defaults to first fixed seed)",
    )
    seed_group.add_argument(
        "--seed",
        default=None,
        help="Explicit world seed value",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=25585,
        help="Localhost port for ephemeral Minecraft server (default: 25585)",
    )
    parser.add_argument(
        "--model-url",
        default="http://127.0.0.1:10101/inference/v1",
        help="OpenAI-compatible base URL",
    )
    parser.add_argument(
        "--model",
        default="hf:unsloth/Qwen3.5-9B-GGUF/Qwen3.5-9B-Q4_K_M.gguf",
        help="Model identifier",
    )
    parser.add_argument(
        "--milestone",
        default="M0",
        help="Target milestone (default: M0)",
    )
    parser.add_argument(
        "--timeout",
        type=int,
        default=180,
        help="Timeout in seconds for server startup and bot execution (default: 180)",
    )
    parser.add_argument(
        "--bin",
        dest="binary",
        default="./bin/rosegold-dragon",
        help="Path to compiled rosegold-dragon binary",
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=None,
        help="Output directory for trace, logs, and scorecard",
    )
    parser.add_argument(
        "--docker-cmd",
        default="docker",
        help="Docker CLI command (default: docker)",
    )
    parser.add_argument(
        "--keep-server",
        action="store_true",
        help="Leave the evaluation container running after the episode ends",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    seed_label, seed_value = resolve_seed(args.seed_id, args.seed)
    timestamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    out_dir = args.out_dir or (
        REPO_ROOT / "runs" / f"{timestamp}-{args.milestone.lower()}-{seed_label}"
    )
    out_dir.mkdir(parents=True, exist_ok=True)

    binary_path = Path(args.binary)
    if not binary_path.is_absolute():
        binary_path = (REPO_ROOT / binary_path).resolve()
    if not binary_path.is_file():
        print(
            f"Error: binary not found at {binary_path}. Build it first with 'shards build'.",
            file=sys.stderr,
        )
        return 2

    env = os.environ.copy()
    env["MC_PORT"] = str(args.port)
    env["MC_SEED"] = seed_value

    compose_started = False
    try:
        # Ensure any stale compose container is stopped before wiping data.
        subprocess.run(
            compose_cmd(args.docker_cmd, "down", "-v"),
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        wipe_data_dir(DATA_DIR)

        up_proc = subprocess.run(
            compose_cmd(args.docker_cmd, "up", "-d"),
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        if up_proc.returncode != 0:
            print(up_proc.stdout, file=sys.stderr)
            print(up_proc.stderr, file=sys.stderr)
            raise RuntimeError(
                f"docker compose up failed with exit code {up_proc.returncode}"
            )
        compose_started = True

        wait_for_server_ready(args.docker_cmd, env, args.timeout)

        bot_cmd = [
            str(binary_path),
            "--server",
            f"127.0.0.1:{args.port}",
            "--seed",
            seed_value,
            "--model-url",
            args.model_url,
            "--model",
            args.model,
            "--milestone",
            args.milestone,
            "--trace-dir",
            str(out_dir),
        ]

        try:
            bot_proc = subprocess.run(
                bot_cmd,
                env=env,
                capture_output=True,
                text=True,
                timeout=args.timeout,
                check=False,
            )
            (out_dir / "bot.stdout.log").write_text(bot_proc.stdout, encoding="utf-8")
            (out_dir / "bot.stderr.log").write_text(bot_proc.stderr, encoding="utf-8")
        except subprocess.TimeoutExpired as exc:
            stdout_text = exc.stdout if isinstance(exc.stdout, str) else (exc.stdout.decode("utf-8", "replace") if exc.stdout else "")
            stderr_text = exc.stderr if isinstance(exc.stderr, str) else (exc.stderr.decode("utf-8", "replace") if exc.stderr else "")
            (out_dir / "bot.stdout.log").write_text(stdout_text, encoding="utf-8")
            (out_dir / "bot.stderr.log").write_text(
                stderr_text + f"\nTimed out after {args.timeout} seconds.\n",
                encoding="utf-8",
            )

        advancements_dir = copy_advancements(DATA_DIR, out_dir)
        trace_path = out_dir / "trace.jsonl"
        score_path = out_dir / "score.json"

        grade_cmd = [
            sys.executable,
            str(GRADE_SCRIPT),
            "--trace",
            str(trace_path),
            "--milestone",
            args.milestone,
            "--out",
            str(score_path),
        ]
        if advancements_dir is not None:
            grade_cmd.extend(["--advancements", str(advancements_dir)])

        grade_proc = subprocess.run(
            grade_cmd,
            capture_output=True,
            text=True,
            check=False,
        )
        if grade_proc.stdout:
            print(grade_proc.stdout, end="")
        if grade_proc.stderr:
            print(grade_proc.stderr, end="", file=sys.stderr)

        return grade_proc.returncode
    finally:
        if compose_started and not args.keep_server:
            subprocess.run(
                compose_cmd(args.docker_cmd, "down", "-v"),
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )


if __name__ == "__main__":
    raise SystemExit(main())
