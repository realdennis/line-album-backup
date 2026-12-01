"""End-to-end test: scanner + downloader against the fake LINE app.

macOS only. Needs Accessibility + Screen Recording permission and a free screen.
Run with: RUN_UI_TESTS=1 uv run pytest tests/integration -q -s
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
FAKE = ROOT / "fake_line_app"
BID = "com.example.fakeline"

pytestmark = pytest.mark.skipif(
    sys.platform != "darwin" or os.environ.get("RUN_UI_TESTS") != "1",
    reason="macOS UI test: set RUN_UI_TESTS=1 to run",
)


def _run(cmd: list[str], timeout: int = 300, **kw: object) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, check=False, **kw)  # type: ignore[call-overload]


@pytest.fixture(scope="module")
def fake_env(tmp_path_factory: pytest.TempPathFactory):
    tmp = tmp_path_factory.mktemp("fakeline")
    assert _run([str(FAKE / "build.sh")]).returncode == 0
    tools = tmp / "tools"
    tools.mkdir()
    for n, o in (("scan_line_albums", "scan-line-albums"), ("download_line_albums", "download-line-albums")):
        r = _run(["swiftc", "-O", str(ROOT / "scripts" / f"{n}.swift"), "-o", str(tools / o)])
        assert r.returncode == 0, r.stderr
    events = tmp / "events.log"
    subprocess.run(["pkill", "-f", "fake_line_app/build/FakeLINE.app"], check=False)
    _run(["open", "-n", "--env", f"FAKE_LINE_EVENT_LOG={events}", str(FAKE / "build" / "FakeLINE.app")])
    for _ in range(40):
        if events.exists():
            break
        time.sleep(0.25)
    assert events.exists(), "fake app did not start"
    time.sleep(1.5)
    yield {"tmp": tmp, "tools": tools, "events": events}
    subprocess.run(["pkill", "-x", "FakeLINE"], check=False)


def test_scan_download_and_safety(fake_env: dict) -> None:
    tmp, tools, events = fake_env["tmp"], fake_env["tools"], fake_env["events"]
    work = tmp / "work"
    work.mkdir()

    # 1. Scan the full grid.
    r = _run([str(tools / "scan-line-albums"), "--bundle-id", BID, "--output", str(work / "all-albums-inventory.json")])
    assert r.returncode == 0, r.stdout + r.stderr
    inv = json.loads((work / "all-albums-inventory.json").read_text())
    assert inv["expected_total_albums"] == 30
    assert inv["cards_scanned"] == 30
    titles = {a["parsed"]["title"] for a in inv["albums"]}
    assert {"Demo Trip", "週末聚餐"} <= titles

    # 2. Seed the ledger through the real CLI code.
    sys.path.insert(0, str(ROOT / "src"))
    from line_album_backup.cli import main as cli_main

    assert cli_main(["triage", "--work-dir", str(work), "--p0-chats", "Alice", "--skip-unlisted"]) == 0
    assert cli_main(["ledger-init", "--work-dir", str(work)]) == 0

    # 3. Download one album (row 0 = Demo Trip, 3 photos, chat Alice).
    dest, inbox = tmp / "dest", tmp / "inbox"
    r = _run(
        [
            str(tools / "download-line-albums"), "--bundle-id", BID, "--work-dir", str(work), "--chats", "Alice",
            "--priority", "P0", "--only-row", "0", "--dest-base", str(dest), "--inbox", str(inbox),
        ],
        timeout=240,
    )
    assert r.returncode == 0, r.stdout + r.stderr
    files = sorted((dest / "Friends" / "Alice" / "Demo Trip").glob("LINE_ALBUM_Demo Trip_*_*.jpg"))
    assert len(files) == 3
    assert all(f.read_bytes()[:2] == b"\xff\xd8" for f in files)

    # 4. Safety: the tools must never press "Delete album".
    log = events.read_text()
    assert "save_all_clicked Demo Trip" in log
    assert "DELETE_CLICKED" not in log
