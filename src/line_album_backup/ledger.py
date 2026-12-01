"""SQLite WAL ledger: runs, albums, photos, audit events, and progress reports."""

from __future__ import annotations

import json
import sqlite3
import uuid
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .constants import PRIORITY_TIERS
from .fs_utils import atomic_write_json, atomic_write_text, sha256_file
from .selection import load_album_selection, load_inventory_albums, normalize_date_text
from .state import WorkPaths, utc_now_iso

# A status that download or verify-local already moved past ``pending_download``.
_PROGRESSED = frozenset(
    {"downloading", "downloaded", "verified", "download_incomplete", "paused", "needs_attention"}
)
_ATTENTION = ("download_incomplete", "needs_attention", "paused")


def list_album_files(directory: Path) -> list[Path]:
    """Regular, non-hidden files in an album folder (partial ``.download`` files excluded)."""
    if not directory.is_dir():
        return []
    return sorted(
        p
        for p in directory.iterdir()
        if p.is_file() and not p.name.startswith(".") and not p.name.endswith((".download", ".tmp"))
    )


class Ledger:
    """Durable state machine for the download pipeline."""

    def __init__(self, db_path: Path) -> None:
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.conn = sqlite3.connect(str(self.db_path), timeout=30.0)
        self.conn.row_factory = sqlite3.Row
        self._init_schema()

    def close(self) -> None:
        self.conn.close()

    def __enter__(self) -> Ledger:
        return self

    def __exit__(self, *args: object) -> None:
        self.close()

    def _init_schema(self) -> None:
        self.conn.execute("PRAGMA journal_mode=WAL;")
        self.conn.execute("PRAGMA synchronous=FULL;")
        self.conn.execute("PRAGMA foreign_keys=ON;")
        self.conn.executescript(
            """
            CREATE TABLE IF NOT EXISTS runs (
                run_id TEXT PRIMARY KEY,
                started_at TEXT,
                ended_at TEXT,
                status TEXT NOT NULL,
                scope_filter TEXT,
                last_album_id TEXT,
                notes TEXT
            );
            CREATE TABLE IF NOT EXISTS albums (
                album_id TEXT PRIMARY KEY,
                line_row_index INTEGER UNIQUE,
                chat_name TEXT NOT NULL,
                album_title TEXT NOT NULL,
                priority TEXT NOT NULL,
                decision TEXT NOT NULL,
                expected_line_count INTEGER,
                local_source_dir TEXT,
                album_date TEXT,
                status TEXT NOT NULL,
                downloaded_count INTEGER DEFAULT 0,
                count_delta INTEGER,
                error_message TEXT,
                updated_at TEXT
            );
            CREATE TABLE IF NOT EXISTS photos (
                photo_id TEXT PRIMARY KEY,
                album_id TEXT NOT NULL REFERENCES albums(album_id) ON DELETE CASCADE,
                path TEXT NOT NULL,
                filename TEXT NOT NULL,
                size INTEGER,
                sha256 TEXT,
                status TEXT NOT NULL,
                updated_at TEXT
            );
            CREATE TABLE IF NOT EXISTS audit_events (
                event_id INTEGER PRIMARY KEY AUTOINCREMENT,
                ts TEXT NOT NULL,
                run_id TEXT,
                album_id TEXT,
                event_type TEXT NOT NULL,
                detail_json TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_albums_status ON albums(status);
            CREATE INDEX IF NOT EXISTS idx_albums_priority ON albums(priority, decision);
            CREATE INDEX IF NOT EXISTS idx_photos_album ON photos(album_id, status);
            CREATE INDEX IF NOT EXISTS idx_audit_album ON audit_events(album_id, event_type);
            """
        )
        self.conn.commit()

    # -- audit & runs -----------------------------------------------------

    def log_audit(
        self,
        event_type: str,
        *,
        run_id: str | None = None,
        album_id: str | None = None,
        detail: dict[str, Any] | None = None,
        commit: bool = True,
    ) -> None:
        self.conn.execute(
            "INSERT INTO audit_events(ts, run_id, album_id, event_type, detail_json) VALUES (?, ?, ?, ?, ?)",
            (utc_now_iso(), run_id, album_id, event_type, json.dumps(detail, ensure_ascii=False) if detail else None),
        )
        if commit:
            self.conn.commit()

    def start_run(self, *, scope_filter: str | None = None, notes: str | None = None) -> str:
        run_id = f"run_{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}_{uuid.uuid4().hex[:8]}"
        self.conn.execute(
            "INSERT INTO runs(run_id, started_at, status, scope_filter, notes) VALUES (?, ?, 'running', ?, ?)",
            (run_id, utc_now_iso(), scope_filter, notes),
        )
        self.conn.commit()
        return run_id

    def finish_run(self, run_id: str, status: str, *, notes: str | None = None) -> None:
        self.conn.execute(
            "UPDATE runs SET status = ?, ended_at = ?, notes = COALESCE(?, notes) WHERE run_id = ?",
            (status, utc_now_iso(), notes, run_id),
        )
        self.conn.commit()

    # -- albums -----------------------------------------------------------

    def get_album(self, album_id: str) -> dict[str, Any] | None:
        row = self.conn.execute("SELECT * FROM albums WHERE album_id = ?", (album_id,)).fetchone()
        return dict(row) if row is not None else None

    def list_albums(self, priorities: set[str] | None = None) -> list[dict[str, Any]]:
        rows = self.conn.execute(
            "SELECT * FROM albums ORDER BY COALESCE(line_row_index, 999999), album_id"
        ).fetchall()
        out = [dict(r) for r in rows]
        if priorities is not None:
            out = [a for a in out if a["priority"] in priorities]
        return out

    def seed_from_selection(self, *, inventory_path: Path, selection_path: Path | None = None) -> dict[str, Any]:
        """Idempotently seed albums from the inventory without clobbering download progress."""
        inv_albums = load_inventory_albums(Path(inventory_path).expanduser().resolve())
        selection = (
            load_album_selection(Path(selection_path).expanduser().resolve())
            if (selection_path is not None and Path(selection_path).exists())
            else None
        )
        sel_by_row: dict[int, dict[str, Any]] = {}
        if selection:
            for item in selection.get("albums", []):
                if isinstance(item.get("row_index"), int):
                    sel_by_row[int(item["row_index"])] = item

        now = utc_now_iso()
        inserted = updated = 0
        for idx, raw in enumerate(inv_albums):
            rv = raw.get("row_index")
            row_index = int(rv) if isinstance(rv, int) else idx
            parsed = raw.get("parsed") if isinstance(raw.get("parsed"), dict) else {}
            sel = sel_by_row.get(row_index, {})
            chat_name = str(sel.get("chat_name") or parsed.get("chat_name") or "").strip()
            title = str(sel.get("album_name") or parsed.get("title") or "").strip() or f"(untitled #{row_index})"
            priority = str(sel.get("priority") or "P2")
            decision = str(sel.get("decision") or ("skip" if priority == "Skip" else "keep"))
            pc = sel.get("photo_count") if sel.get("photo_count") is not None else parsed.get("photo_count")
            expected = int(pc or 0)
            album_date = normalize_date_text(str(sel.get("date") or parsed.get("date_text") or "")) or None
            album_id = f"row:{row_index}"

            existing = self.conn.execute("SELECT * FROM albums WHERE album_id = ?", (album_id,)).fetchone()
            if existing is None:
                status = "skipped" if decision == "skip" else "pending_download"
                self.conn.execute(
                    """
                    INSERT INTO albums(album_id, line_row_index, chat_name, album_title, priority, decision,
                                       expected_line_count, album_date, status, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (album_id, row_index, chat_name, title, priority, decision, expected, album_date, status, now),
                )
                inserted += 1
            else:
                status = str(existing["status"])
                if status not in _PROGRESSED:
                    status = "skipped" if decision == "skip" else "pending_download"
                self.conn.execute(
                    """
                    UPDATE albums SET chat_name = ?, album_title = ?, priority = ?, decision = ?,
                        expected_line_count = ?, album_date = COALESCE(album_date, ?), status = ?, updated_at = ?
                    WHERE album_id = ?
                    """,
                    (chat_name, title, priority, decision, expected, album_date, status, now, album_id),
                )
                updated += 1
        self.log_audit("ledger_init", detail={"total": len(inv_albums), "inserted": inserted, "updated": updated}, commit=False)
        self.conn.commit()
        return {"total_albums": len(inv_albums), "inserted": inserted, "updated": updated}

    def record_download_check(
        self,
        album_id: str,
        *,
        downloaded_count: int,
        local_source_dir: str | None = None,
        allow_count_mismatch: bool = False,
        run_id: str | None = None,
    ) -> bool:
        """Hard gate: an album is complete only when ``downloaded == expected``.

        Returns True when the album passes (or the mismatch is explicitly allowed).
        """
        album = self.get_album(album_id)
        if album is None:
            return False
        expected = album.get("expected_line_count")
        now = utc_now_iso()
        delta = None if not expected else downloaded_count - int(expected)
        ok = not expected or downloaded_count == int(expected) or allow_count_mismatch
        if ok:
            status, message = "downloaded", None
        else:
            status = "download_incomplete"
            message = f"Download incomplete: found {downloaded_count} file(s), expected {expected}."
        if expected and downloaded_count != int(expected):
            self.log_audit(
                "count_mismatch_override" if allow_count_mismatch else "download_mismatch",
                run_id=run_id,
                album_id=album_id,
                detail={"expected": int(expected), "downloaded": downloaded_count},
                commit=False,
            )
        self.conn.execute(
            """
            UPDATE albums SET downloaded_count = ?, local_source_dir = COALESCE(?, local_source_dir),
                status = ?, count_delta = ?, error_message = ?, updated_at = ?
            WHERE album_id = ?
            """,
            (downloaded_count, local_source_dir, status, delta, message, now, album_id),
        )
        self.conn.commit()
        return ok

    def verify_local(
        self, album_id: str, *, allow_count_mismatch: bool = False, run_id: str | None = None
    ) -> dict[str, Any]:
        """Re-count files on disk, hash them, and reconcile against the ledger."""
        album = self.get_album(album_id)
        if album is None:
            raise KeyError(album_id)
        directory = Path(album["local_source_dir"]) if album.get("local_source_dir") else None
        files = list_album_files(directory) if directory else []
        now = utc_now_iso()
        self.conn.execute("DELETE FROM photos WHERE album_id = ?", (album_id,))
        for f in files:
            self.conn.execute(
                "INSERT INTO photos(photo_id, album_id, path, filename, size, sha256, status, updated_at) "
                "VALUES (?, ?, ?, ?, ?, ?, 'verified', ?)",
                (f"{album_id}/{f.name}", album_id, str(f), f.name, f.stat().st_size, sha256_file(f), now),
            )
        passed = self.record_download_check(
            album_id,
            downloaded_count=len(files),
            local_source_dir=str(directory) if directory else None,
            allow_count_mismatch=allow_count_mismatch,
            run_id=run_id,
        )
        if passed:
            self.conn.execute(
                "UPDATE albums SET status = 'verified', updated_at = ? WHERE album_id = ?", (now, album_id)
            )
            self.log_audit("album_verified", run_id=run_id, album_id=album_id, detail={"files": len(files)}, commit=False)
        self.conn.commit()
        updated = self.get_album(album_id) or {}
        return {
            "album_id": album_id,
            "chat_name": album["chat_name"],
            "album_title": album["album_title"],
            "expected": album.get("expected_line_count"),
            "found": len(files),
            "status": updated.get("status"),
            "ok": passed,
        }

    # -- reporting --------------------------------------------------------

    def build_summary(self) -> dict[str, Any]:
        albums = self.list_albums()
        by_status: dict[str, int] = defaultdict(int)
        by_priority: dict[str, dict[str, Any]] = {
            t: {"albums": 0, "expected_photos": 0, "downloaded_photos": 0, "statuses": defaultdict(int)}
            for t in PRIORITY_TIERS
        }
        by_chat: dict[tuple[str, str], dict[str, Any]] = {}
        attention: list[dict[str, Any]] = []
        for a in albums:
            st = str(a["status"])
            prio = str(a["priority"] or "P2")
            exp = int(a["expected_line_count"] or 0)
            got = int(a["downloaded_count"] or 0)
            by_status[st] += 1
            b = by_priority.setdefault(
                prio, {"albums": 0, "expected_photos": 0, "downloaded_photos": 0, "statuses": defaultdict(int)}
            )
            b["albums"] += 1
            b["expected_photos"] += exp
            b["downloaded_photos"] += got
            b["statuses"][st] += 1
            c = by_chat.setdefault(
                (prio, a["chat_name"]),
                {"chat_name": a["chat_name"], "priority": prio, "albums": 0, "expected_photos": 0, "statuses": defaultdict(int)},
            )
            c["albums"] += 1
            c["expected_photos"] += exp
            c["statuses"][st] += 1
            if st in _ATTENTION:
                attention.append(
                    {
                        "album_id": a["album_id"],
                        "chat_name": a["chat_name"],
                        "album_title": a["album_title"],
                        "status": st,
                        "downloaded_count": a["downloaded_count"],
                        "expected_line_count": a["expected_line_count"],
                        "error_message": a["error_message"],
                    }
                )
        latest = self.conn.execute("SELECT * FROM runs ORDER BY rowid DESC LIMIT 1").fetchone()
        order = {t: i for i, t in enumerate(PRIORITY_TIERS)}
        return {
            "generated_at": utc_now_iso(),
            "db_path": str(self.db_path),
            "total_albums": len(albums),
            "total_expected_photos": sum(int(a["expected_line_count"] or 0) for a in albums),
            "by_status": dict(sorted(by_status.items())),
            "by_priority": {
                k: {**v, "statuses": dict(sorted(v["statuses"].items()))} for k, v in by_priority.items()
            },
            "by_chat": [
                {**v, "statuses": dict(sorted(v["statuses"].items()))}
                for _, v in sorted(by_chat.items(), key=lambda kv: (order.get(kv[0][0], 99), kv[0][1]))
            ],
            "attention_albums": attention,
            "latest_run": dict(latest) if latest is not None else None,
            "next_command": _next_command(dict(by_status), attention, dict(latest) if latest else None),
        }


def _next_command(by_status: dict[str, int], attention: list[dict[str, Any]], latest: dict[str, Any] | None) -> str:
    if latest and latest.get("status") == "paused":
        return "line-album-backup download --chats <names> --priority <tier>   # resumes"
    if any(a["status"] == "download_incomplete" for a in attention):
        return "line-album-backup download --chats <names> --priority <tier> -- --retry-failed"
    if by_status.get("pending_download", 0):
        return "line-album-backup download --chats <names> --priority <tier>"
    if by_status.get("downloaded", 0):
        return "line-album-backup verify-local"
    return "Nothing pending."


def render_progress_dashboard_markdown(summary: dict[str, Any]) -> str:
    lines = [
        "# LINE Album Backup Progress",
        "",
        f"- **Generated**: {summary['generated_at']}",
        f"- **Albums**: {summary['total_albums']:,} ({summary['total_expected_photos']:,} expected photos)",
        f"- **Next**: `{summary['next_command']}`",
        "",
        "| Priority | Albums | Expected | Downloaded | Statuses |",
        "| :--- | ---: | ---: | ---: | :--- |",
    ]
    for tier in PRIORITY_TIERS:
        i = summary["by_priority"].get(tier)
        if not i:
            continue
        st = ", ".join(f"{k}={v}" for k, v in i["statuses"].items()) or "-"
        lines.append(f"| `{tier}` | {i['albums']:,} | {i['expected_photos']:,} | {i['downloaded_photos']:,} | {st} |")
    lines += ["", "| Priority | Chat | Albums | Expected | Statuses |", "| :--- | :--- | ---: | ---: | :--- |"]
    for r in summary["by_chat"]:
        st = ", ".join(f"{k}={v}" for k, v in r["statuses"].items())
        lines.append(f"| `{r['priority']}` | {r['chat_name'] or '(unknown)'} | {r['albums']:,} | {r['expected_photos']:,} | {st} |")
    if summary["attention_albums"]:
        lines += ["", "## Needs attention", ""]
        for a in summary["attention_albums"]:
            lines.append(
                f"- `{a['album_id']}` [{a['chat_name']}] **{a['album_title']}** (`{a['status']}`): "
                f"{a['downloaded_count']}/{a['expected_line_count']} {a['error_message'] or ''}"
            )
    return "\n".join(lines) + "\n"


def format_cli_status(summary: dict[str, Any]) -> str:
    lines = [f"Ledger: {summary['total_albums']:,} albums, {summary['total_expected_photos']:,} expected photos"]
    for tier in PRIORITY_TIERS:
        i = summary["by_priority"].get(tier)
        if not i or i["albums"] == 0:
            continue
        st = ", ".join(f"{k}={v}" for k, v in i["statuses"].items())
        lines.append(f"  [{tier}] {i['albums']:,} album(s), {i['downloaded_photos']:,}/{i['expected_photos']:,} photos -> {st}")
    if summary["attention_albums"]:
        lines.append(f"Attention ({len(summary['attention_albums'])}):")
        for a in summary["attention_albums"]:
            lines.append(f"  - {a['album_id']} ({a['status']}): {a['error_message']}")
    lines.append(f"Next: {summary['next_command']}")
    return "\n".join(lines)


def export_progress_reports(paths: WorkPaths) -> dict[str, Any]:
    if not paths.ledger_db.exists():
        raise FileNotFoundError(f"Ledger not found at {paths.ledger_db}. Run 'line-album-backup ledger-init' first.")
    with Ledger(paths.ledger_db) as ledger:
        summary = ledger.build_summary()
    atomic_write_json(paths.progress_summary_json, summary)
    atomic_write_text(paths.progress_dashboard_md, render_progress_dashboard_markdown(summary))
    return summary
