"""Ledger, download hard gate, verify-local, pause/resume status, and CLI tests."""

from __future__ import annotations

import json
import sqlite3
from pathlib import Path

from line_album_backup.cli import main
from line_album_backup.ledger import Ledger
from line_album_backup.state import WorkPaths


def _inventory(path: Path) -> None:
    albums = [
        {"row_index": 1, "parsed": {"chat_name": "Alice Chen", "title": "Trip", "date_text": "2024.05.01", "photo_count": 3}},
        {"row_index": 2, "parsed": {"chat_name": "Alice Chen", "title": "Receipts", "photo_count": 2}},
        {"row_index": 3, "parsed": {"chat_name": "Noise Chat", "title": "Memes", "photo_count": 9}},
    ]
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"albums": albums}), encoding="utf-8")


def _setup(tmp_path: Path) -> Path:
    work = tmp_path / "work"
    _inventory(work / "all-albums-inventory.json")
    assert main(["--work-dir", str(work), "triage", "--p0-chats", "Alice Chen", "--skip-chats", "Noise Chat"]) == 0
    assert main(["--work-dir", str(work), "ledger-init"]) == 0
    return work


def _make_files(directory: Path, n: int) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    for i in range(1, n + 1):
        (directory / f"LINE_ALBUM_Trip_240501_{i}.jpg").write_bytes(f"photo-{i}".encode())


def test_schema_wal_and_seed_is_idempotent(tmp_path: Path) -> None:
    work = _setup(tmp_path)
    paths = WorkPaths.from_dir(work)
    with Ledger(paths.ledger_db) as ledger:
        assert ledger.conn.execute("PRAGMA journal_mode").fetchone()[0] == "wal"
        tables = {r[0] for r in ledger.conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        assert {"runs", "albums", "photos", "audit_events"} <= tables
        a1, a3 = ledger.get_album("row:1"), ledger.get_album("row:3")
        assert (a1["priority"], a1["status"], a1["expected_line_count"], a1["album_date"]) == (
            "P0", "pending_download", 3, "2024-05-01",
        )
        assert a3["status"] == "skipped"
        ledger.record_download_check("row:1", downloaded_count=3, local_source_dir="/x")
    assert main(["--work-dir", str(work), "ledger-init"]) == 0  # does not clobber progress
    with Ledger(paths.ledger_db) as ledger:
        assert ledger.get_album("row:1")["status"] == "downloaded"
        assert ledger.conn.execute("SELECT COUNT(*) FROM albums").fetchone()[0] == 3


def test_download_hard_gate_requires_exact_count(tmp_path: Path) -> None:
    paths = WorkPaths.from_dir(_setup(tmp_path))
    with Ledger(paths.ledger_db) as ledger:
        assert ledger.record_download_check("row:1", downloaded_count=2) is False
        a = ledger.get_album("row:1")
        assert a["status"] == "download_incomplete" and a["count_delta"] == -1
        assert "expected 3" in a["error_message"]
        assert ledger.record_download_check("row:1", downloaded_count=4) is False  # surplus also fails
        assert ledger.record_download_check("row:1", downloaded_count=3) is True
        a = ledger.get_album("row:1")
        assert a["status"] == "downloaded" and a["error_message"] is None
        assert ledger.record_download_check("row:2", downloaded_count=1, allow_count_mismatch=True) is True
        events = [r[0] for r in ledger.conn.execute("SELECT event_type FROM audit_events")]
        assert "download_mismatch" in events and "count_mismatch_override" in events


def test_verify_local_cli_reconciles_disk_vs_ledger(tmp_path: Path, capsys: object) -> None:
    work = _setup(tmp_path)
    paths = WorkPaths.from_dir(work)
    good, bad = tmp_path / "dl" / "Trip", tmp_path / "dl" / "Receipts"
    _make_files(good, 3)
    _make_files(bad, 1)
    (good / ".hidden").write_text("x")
    (good / "partial.download").write_text("x")
    with Ledger(paths.ledger_db) as ledger:
        ledger.conn.execute("UPDATE albums SET local_source_dir=?, status='downloaded' WHERE album_id='row:1'", (str(good),))
        ledger.conn.execute("UPDATE albums SET local_source_dir=?, status='downloaded' WHERE album_id='row:2'", (str(bad),))
        ledger.conn.commit()

    assert main(["--work-dir", str(work), "verify-local"]) == 1
    with Ledger(paths.ledger_db) as ledger:
        assert ledger.get_album("row:1")["status"] == "verified"
        assert ledger.get_album("row:2")["status"] == "download_incomplete"
        rows = ledger.conn.execute("SELECT sha256 FROM photos WHERE album_id='row:1'").fetchall()
        assert len(rows) == 3 and all(len(r[0]) == 64 for r in rows)

    _make_files(bad, 2)  # fix the missing photo, then re-verify
    assert main(["--work-dir", str(work), "verify-local"]) == 0
    with Ledger(paths.ledger_db) as ledger:
        assert ledger.get_album("row:2")["status"] == "verified"


def test_status_json_dashboard_and_resume_hint(tmp_path: Path, capsys: object) -> None:
    work = _setup(tmp_path)
    paths = WorkPaths.from_dir(work)
    capsys.readouterr()  # type: ignore[attr-defined]
    assert main(["--work-dir", str(work), "status", "--json"]) == 0
    summary = json.loads(capsys.readouterr().out)  # type: ignore[attr-defined]
    assert summary["total_albums"] == 3
    assert summary["by_priority"]["P0"]["albums"] == 2
    assert summary["by_status"] == {"pending_download": 2, "skipped": 1}
    assert paths.progress_dashboard_md.exists() and paths.progress_summary_json.exists()

    with Ledger(paths.ledger_db) as ledger:  # a SIGINT-paused run is surfaced as the next step
        run_id = ledger.start_run(scope_filter="Alice Chen|P0")
        ledger.finish_run(run_id, "paused")
        assert "download" in ledger.build_summary()["next_command"]
        assert ledger.build_summary()["latest_run"]["status"] == "paused"


def test_ledger_survives_reopen_wal(tmp_path: Path) -> None:
    paths = WorkPaths.from_dir(_setup(tmp_path))
    with Ledger(paths.ledger_db) as ledger:
        ledger.record_download_check("row:1", downloaded_count=3)
    conn = sqlite3.connect(paths.ledger_db)
    assert conn.execute("SELECT status FROM albums WHERE album_id='row:1'").fetchone()[0] == "downloaded"
    conn.close()
