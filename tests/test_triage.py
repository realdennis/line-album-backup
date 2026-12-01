"""Tests for album triage, priority rules, and date normalization."""

from __future__ import annotations

import json
from pathlib import Path

from line_album_backup.cli import main
from line_album_backup.selection import load_album_selection, parse_priority_filter


def _write_sample_inventory(path: Path) -> None:
    payload = {
        "albums": [
            {
                "row_index": 0,
                "parsed": {
                    "chat_name": "Alice Chen",
                    "title": "2026/9/27 Taipei Walk",
                    "date_text": "2026/9/27",
                    "photo_count": 10,
                },
            },
            {
                "row_index": 1,
                "parsed": {
                    "chat_name": "Alice Chen",
                    "title": "Fridge Receipt",
                    "photo_count": 2,
                },
            },
            {
                "row_index": 2,
                "parsed": {
                    "chat_name": "Family Group",
                    "title": "2026/11/21 Birthday Dinner",
                    "date_text": "2026/11/21",
                    "photo_count": 5,
                },
            },
            {
                "row_index": 3,
                "parsed": {
                    "chat_name": "Noise Chat",
                    "photo_count": 64,
                },
            },
        ]
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2, ensure_ascii=False), encoding="utf-8")


def test_triage_cli_generation_note_and_edit_preservation(tmp_path: Path) -> None:
    work = tmp_path / "work"
    inv = work / "all-albums-inventory.json"
    _write_sample_inventory(inv)

    rc = main(
        [
            "--work-dir",
            str(work),
            "triage",
            "--p0-chats",
            "Alice Chen",
            "--p1-chats",
            "Family Group",
            "--skip-chats",
            "Noise Chat",
            "--note",
            "1=check receipt",
            "--save-rules",
        ]
    )
    assert rc == 0
    assert (work / "album-selection.json").exists()
    assert (work / "album-selection.md").exists()
    assert (work / "priority-rules.json").exists()

    sel = load_album_selection(work / "album-selection.json")
    assert sel["summary"]["total_albums"] == 4
    assert sel["summary"]["keep_albums"] == 3
    assert sel["summary"]["skip_albums"] == 1
    assert sel["summary"]["by_priority"]["P0"] == {"albums": 2, "photos": 12}
    assert sel["summary"]["by_priority"]["P1"] == {"albums": 1, "photos": 5}
    assert sel["summary"]["by_priority"]["Skip"] == {"albums": 1, "photos": 64}

    by_row = {a["row_index"]: a for a in sel["albums"]}
    assert by_row[0]["date"] == "2026-09-27"
    assert by_row[1]["note"] == "check receipt"
    assert by_row[2]["date"] == "2026-11-21"
    assert by_row[3]["decision"] == "skip"
    assert by_row[3]["album_name"] == ""

    md = (work / "album-selection.md").read_text(encoding="utf-8")
    assert "check receipt" in md
    assert "Alice Chen" in md

    # Simulate user editing date & custom_name on row 1, then re-running triage without overriding Alice Chen
    by_row[1]["date"] = "2025-08-15"
    by_row[1]["custom_name"] = "2025-08-15 Custom Receipt"
    (work / "album-selection.json").write_text(json.dumps(sel, indent=2), encoding="utf-8")

    rc2 = main(["--work-dir", str(work), "triage"])
    assert rc2 == 0
    sel_after = load_album_selection(work / "album-selection.json")
    row1_after = next(a for a in sel_after["albums"] if a["row_index"] == 1)
    assert row1_after["date"] == "2025-08-15"
    assert row1_after["custom_name"] == "2025-08-15 Custom Receipt"
    assert row1_after["note"] == "check receipt"
