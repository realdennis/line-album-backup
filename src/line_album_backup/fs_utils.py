"""Atomic file writes and streaming SHA-256."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
from typing import Any

STREAM_CHUNK = 4 * 1024 * 1024


def _temp_sibling(dest: Path) -> Path:
    return dest.with_name(f"{dest.name}.tmp.{os.getpid()}")


def atomic_write_bytes(dest: Path, data: bytes) -> None:
    """Write bytes to a ``.tmp.<pid>`` sibling, fsync, then ``os.replace`` onto ``dest``."""
    abs_dest = Path(os.path.abspath(os.path.expanduser(str(dest))))
    abs_dest.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = _temp_sibling(abs_dest)
    try:
        with tmp_path.open("wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, abs_dest)
    except BaseException:
        tmp_path.unlink(missing_ok=True)
        raise


def atomic_write_text(dest: Path, content: str) -> None:
    atomic_write_bytes(dest, content.encode("utf-8"))


def atomic_write_json(dest: Path, payload: Any) -> None:
    atomic_write_text(dest, json.dumps(payload, indent=2, ensure_ascii=False) + "\n")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while chunk := fh.read(STREAM_CHUNK):
            h.update(chunk)
    return h.hexdigest()
