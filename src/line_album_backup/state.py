"""Work-directory paths and time helper."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


@dataclass(frozen=True)
class WorkPaths:
    """Artifact paths inside ``--work-dir`` (default ``./data``)."""

    work_dir: Path

    @classmethod
    def from_dir(cls, work_dir: Path | str) -> WorkPaths:
        return cls(work_dir=Path(work_dir).expanduser().resolve())

    @property
    def all_albums_inventory_json(self) -> Path:
        return self.work_dir / "all-albums-inventory.json"

    @property
    def album_selection_json(self) -> Path:
        return self.work_dir / "album-selection.json"

    @property
    def album_selection_md(self) -> Path:
        return self.work_dir / "album-selection.md"

    @property
    def priority_rules_json(self) -> Path:
        return self.work_dir / "priority-rules.json"

    @property
    def ledger_db(self) -> Path:
        return self.work_dir / "ledger.sqlite"

    @property
    def progress_summary_json(self) -> Path:
        return self.work_dir / "progress-summary.json"

    @property
    def progress_dashboard_md(self) -> Path:
        return self.work_dir / "progress-dashboard.md"
