"""Command-line interface for line-album-backup."""

from __future__ import annotations

import argparse
import signal
import subprocess
import sys
from collections.abc import Sequence
from pathlib import Path

from .constants import DEFAULT_WORK_DIR, PRIORITY_TIERS
from .ledger import Ledger, export_progress_reports, format_cli_status
from .selection import parse_priority_filter, triage_inventory
from .state import WorkPaths

SCRIPTS_DIR = Path(__file__).resolve().parents[2] / "scripts"


def _split_chats(raw: list[list[str]] | None) -> list[str]:
    return [p.strip() for group in raw or () for item in group for p in item.split(",") if p.strip()]


def _parse_notes(raw: list[str] | None) -> dict[str, str]:
    notes: dict[str, str] = {}
    for item in raw or ():
        key, sep, value = item.partition("=")
        if not sep or not key.strip() or not value.strip():
            raise ValueError(f"Invalid --note {item!r}; expected KEY=TEXT.")
        notes[key.strip()] = value.strip()
    return notes


def build_parser() -> argparse.ArgumentParser:
    shared = argparse.ArgumentParser(add_help=False)
    shared.add_argument(
        "--work-dir", type=Path, default=argparse.SUPPRESS,
        help=f"State directory: inventory, selection, ledger, logs (default: {DEFAULT_WORK_DIR}).",
    )
    parser = argparse.ArgumentParser(
        prog="line-album-backup",
        description="Zero-loss, resumable LINE Desktop album download ledger (macOS UI automation).",
        parents=[shared],
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_scan = sub.add_parser("scan", parents=[shared], help="Scan the LINE 'All albums' window into an inventory JSON.")
    p_scan.add_argument("scan_args", nargs="*", help="Extra flags for the Swift scanner, after '--' (e.g. --probe-only).")

    p_tri = sub.add_parser("triage", parents=[shared], help="Assign P0/P1/P2/Skip per chat; write album-selection.{json,md}.")
    p_tri.add_argument("--inventory", type=Path, default=None)
    for name in ("p0", "p1", "p2", "skip"):
        p_tri.add_argument(f"--{name}-chats", nargs="+", action="append", default=None, help=f"Chat name(s) for {name.upper()}.")
    p_tri.add_argument("--default-priority", default="P2", choices=list(PRIORITY_TIERS))
    p_tri.add_argument("--skip-unlisted", action="store_true", help="Mark unlisted chats as Skip.")
    p_tri.add_argument("--note", action="append", default=None, help="Review note as KEY=TEXT.")
    p_tri.add_argument("--rules", type=Path, default=None)
    p_tri.add_argument("--save-rules", action="store_true")
    p_tri.add_argument("--output", type=Path, default=None)

    p_init = sub.add_parser("ledger-init", parents=[shared], help="Seed ledger.sqlite from inventory + selection (idempotent).")
    p_init.add_argument("--inventory", type=Path, default=None)
    p_init.add_argument("--selection", type=Path, default=None)

    p_dl = sub.add_parser("download", parents=[shared], help="Run the Swift downloader (resumable, ledger-driven).")
    p_dl.add_argument("--chats", required=True, help="Comma-separated chat names to download.")
    p_dl.add_argument("--priority", default="P0", help="Priority tier to download (default: P0).")
    p_dl.add_argument("extra", nargs="*", help="Extra flags for the Swift downloader after '--' (e.g. --dry-run --only-row 5).")

    p_ver = sub.add_parser("verify-local", parents=[shared], help="Check files on disk against ledger counts (SHA-256).")
    p_ver.add_argument("--priority", default=None, help="Priority tier(s), e.g. P0 or P0,P1.")
    p_ver.add_argument("--allow-count-mismatch", action="store_true", help="Accept albums whose count differs (audited).")

    p_st = sub.add_parser("status", parents=[shared], help="Print the progress dashboard and write progress-*.{json,md}.")
    p_st.add_argument("--json", action="store_true")
    return parser


def _swift_binary(name: str) -> Path:
    """Return the compiled helper, building it from ``scripts/<name>.swift`` when missing or stale."""
    src = SCRIPTS_DIR / f"{name.replace('-', '_')}.swift"
    binary = SCRIPTS_DIR / name
    if not src.exists():
        raise FileNotFoundError(f"Swift source not found: {src}")
    if not binary.exists() or binary.stat().st_mtime < src.stat().st_mtime:
        print(f"Compiling {src.name} ...", file=sys.stderr)
        subprocess.run(["swiftc", "-O", str(src), "-o", str(binary)], check=True)
    return binary


def _run_child(cmd: list[str]) -> int:
    """Run a child process, forwarding SIGINT/SIGTERM so it can checkpoint and exit cleanly."""
    child = subprocess.Popen(cmd)
    old = {s: signal.signal(s, lambda sig, _f: child.send_signal(sig)) for s in (signal.SIGINT, signal.SIGTERM)}
    try:
        return child.wait()
    finally:
        for s, h in old.items():
            signal.signal(s, h)


def main(argv: Sequence[str] | None = None) -> int:
    args = build_parser().parse_args(list(argv) if argv is not None else None)
    paths = WorkPaths.from_dir(getattr(args, "work_dir", DEFAULT_WORK_DIR))
    try:
        if args.command == "scan":
            paths.work_dir.mkdir(parents=True, exist_ok=True)
            cmd = [str(_swift_binary("scan-line-albums")), "--output", str(paths.all_albums_inventory_json), *args.scan_args]
            return _run_child(cmd)

        if args.command == "triage":
            res = triage_inventory(
                args.inventory or paths.all_albums_inventory_json,
                args.output or paths.album_selection_json,
                p0_chats=_split_chats(args.p0_chats),
                p1_chats=_split_chats(args.p1_chats),
                p2_chats=_split_chats(args.p2_chats),
                skip_chats=_split_chats(args.skip_chats),
                default_priority=args.default_priority,
                skip_unlisted=args.skip_unlisted,
                notes=_parse_notes(args.note),
                rules_path=args.rules or paths.priority_rules_json,
                save_rules=args.save_rules,
            )
            s = res["summary"]
            bp = s["by_priority"]
            print(
                f"Triaged {s['total_albums']:,} album(s) ({s['total_photos']:,} photos): "
                f"[P0={bp['P0']['albums']}, P1={bp['P1']['albums']}, P2={bp['P2']['albums']}, Skip={bp['Skip']['albums']}]"
            )
            print(f"Selection written to {res['output_path']} and {res['markdown_path']}")
            return 0

        if args.command == "ledger-init":
            sel = args.selection or paths.album_selection_json
            with Ledger(paths.ledger_db) as ledger:
                res = ledger.seed_from_selection(
                    inventory_path=args.inventory or paths.all_albums_inventory_json,
                    selection_path=sel if sel.exists() else None,
                )
            export_progress_reports(paths)
            print(f"Ledger ready: {res['total_albums']:,} albums (+{res['inserted']} new, ~{res['updated']} updated).")
            return 0

        if args.command == "download":
            if not paths.ledger_db.exists():
                print("Ledger not found. Run 'line-album-backup ledger-init' first.", file=sys.stderr)
                return 2
            paths.work_dir.mkdir(parents=True, exist_ok=True)
            with Ledger(paths.ledger_db) as ledger:
                run_id = ledger.start_run(scope_filter=f"{args.chats}|{args.priority}")
            cmd = [
                str(_swift_binary("download-line-albums")),
                "--work-dir", str(paths.work_dir),
                "--chats", args.chats,
                "--priority", args.priority,
                *args.extra,
            ]
            rc = _run_child(cmd)
            status = "completed" if rc == 0 else ("paused" if rc < 0 or rc in (130, 143) else "failed")
            with Ledger(paths.ledger_db) as ledger:
                ledger.finish_run(run_id, status, notes=f"exit={rc}")
            export_progress_reports(paths)
            return rc

        if args.command == "verify-local":
            priorities = parse_priority_filter(args.priority)
            bad = 0
            with Ledger(paths.ledger_db) as ledger:
                run_id = ledger.start_run(scope_filter=args.priority, notes="verify-local")
                for album in ledger.list_albums(priorities):
                    if album["status"] not in ("downloaded", "verified", "download_incomplete"):
                        continue
                    r = ledger.verify_local(album["album_id"], allow_count_mismatch=args.allow_count_mismatch, run_id=run_id)
                    if not r["ok"]:
                        bad += 1
                        print(f"MISMATCH {r['album_id']} [{r['chat_name']}] {r['album_title']}: found {r['found']}, expected {r['expected']}")
                ledger.finish_run(run_id, "completed" if bad == 0 else "failed")
            export_progress_reports(paths)
            print("verify-local: all checked albums match." if bad == 0 else f"verify-local: {bad} album(s) need attention.")
            return 0 if bad == 0 else 1

        if args.command == "status":
            summary = export_progress_reports(paths)
            if args.json:
                import json

                print(json.dumps(summary, indent=2, ensure_ascii=False))
            else:
                print(format_cli_status(summary))
            return 0
    except (FileNotFoundError, ValueError, subprocess.CalledProcessError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
