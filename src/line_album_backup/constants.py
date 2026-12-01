"""Project constants."""

from __future__ import annotations

from pathlib import Path

DEFAULT_WORK_DIR = Path("data")
PRIORITY_TIERS = ("P0", "P1", "P2", "Skip")
SELECTION_DECISIONS = ("keep", "skip")

ALBUM_STATUSES = (
    "pending_download",
    "downloading",
    "downloaded",
    "verified",
    "download_incomplete",
    "paused",
    "needs_attention",
    "skipped",
)
PHOTO_STATUSES = ("discovered", "verified", "error")
RUN_STATUSES = ("running", "paused", "completed", "failed")
