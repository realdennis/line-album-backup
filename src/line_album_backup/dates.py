"""Minimal date parsing for album header dates."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime


@dataclass(frozen=True)
class ParsedDate:
    dt: datetime
    has_time: bool


def parse_user_date_string(raw: str) -> ParsedDate | None:
    """Parse ``2021-12-24``, ``2021.12.24``, ``2021/12/24``, ``20211224`` or ``2021-12`` (plus time forms)."""
    text = raw.strip()
    if not text:
        return None
    for fmt, has_time in (
        ("%Y-%m-%d %H:%M:%S", True),
        ("%Y-%m-%dT%H:%M:%S", True),
        ("%Y/%m/%d %H:%M:%S", True),
        ("%Y-%m-%d", False),
        ("%Y/%m/%d", False),
        ("%Y.%m.%d", False),
        ("%Y%m%d", False),
        ("%Y-%m", False),
        ("%Y/%m", False),
    ):
        try:
            dt = datetime.strptime(text, fmt)
        except ValueError:
            continue
        if 2000 <= dt.year <= 2099:
            if not has_time:
                dt = dt.replace(hour=12, minute=0, second=0)
            return ParsedDate(dt=dt, has_time=has_time)
    return None
