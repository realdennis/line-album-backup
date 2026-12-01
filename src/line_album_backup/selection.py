"""Album triage, priority rules, and selection filtering for LINE album backups."""

from __future__ import annotations

import json
import re
from collections import defaultdict
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .constants import PRIORITY_TIERS
from .dates import parse_user_date_string
from .fs_utils import atomic_write_json, atomic_write_text
from .state import WorkPaths, utc_now_iso

_PRIORITY_CANONICAL: dict[str, str] = {p.lower(): p for p in PRIORITY_TIERS}
_PRIORITY_ORDER: dict[str, int] = {p: idx for idx, p in enumerate(PRIORITY_TIERS)}
_FS_UNSAFE_RE = re.compile(r'[<>:"/\\|?*\x00-\x1f]')




def normalize_priority(raw: str) -> str:
    """Normalize a priority tier token to ``P0``, ``P1``, ``P2``, or ``Skip``."""
    token = raw.strip().lower()
    if token not in _PRIORITY_CANONICAL:
        valid = ", ".join(PRIORITY_TIERS)
        raise ValueError(f"Invalid priority {raw!r}; expected one of: {valid}")
    return _PRIORITY_CANONICAL[token]


def parse_priority_filter(raw: str | Sequence[str] | None) -> set[str] | None:
    """Parse ``--priority`` CLI/API filter (e.g. ``'P0'`` or ``'P0,P1'``)."""
    if raw is None:
        return None
    tokens: list[str] = []
    if isinstance(raw, str):
        tokens.extend(part.strip() for part in raw.split(",") if part.strip())
    else:
        for item in raw:
            tokens.extend(part.strip() for part in str(item).split(",") if part.strip())
    if not tokens:
        raise ValueError("--priority cannot be empty.")
    return {normalize_priority(tok) for tok in tokens}


def normalize_decision(raw: str | None, *, priority: str | None = None) -> str:
    """Normalize a selection decision to ``'keep'`` or ``'skip'``."""
    if raw is not None and raw.strip():
        val = raw.strip().lower()
        if val in ("keep", "skip"):
            return val
        raise ValueError(f"Invalid selection decision {raw!r}; expected 'keep' or 'skip'")
    return "skip" if priority == "Skip" else "keep"


def normalize_date_text(raw: str | None) -> str:
    """Normalize OCR/selection date string (e.g. ``'2026/9/27'``) to ``YYYY-MM-DD`` when possible."""
    if not raw or not raw.strip():
        return ""
    parsed = parse_user_date_string(raw)
    if parsed is None:
        return raw.strip()
    if parsed.has_time:
        return parsed.dt.strftime("%Y-%m-%d %H:%M:%S")
    return parsed.dt.strftime("%Y-%m-%d")


def _title_variants(title: str) -> set[str]:
    """Return raw and filesystem-sanitized variants for matching OCR titles to disk folders."""
    base = title.strip()
    if not base:
        return set()
    variants = {base, base.casefold()}
    for repl in ("-", "_", " "):
        sanitized = re.sub(r"\s+", " ", _FS_UNSAFE_RE.sub(repl, base)).strip()
        if sanitized:
            variants.add(sanitized)
            variants.add(sanitized.casefold())
        compact_sanitized = _FS_UNSAFE_RE.sub(repl, base).strip()
        if compact_sanitized:
            variants.add(compact_sanitized)
            variants.add(compact_sanitized.casefold())
    return variants


def load_priority_rules(path: Path) -> dict[str, Any]:
    """Load optional ``priority-rules.json`` configuration."""
    if not path.exists():
        return {
            "version": 1,
            "default_priority": "P2",
            "default_decision": "keep",
            "chat_rules": {},
            "album_overrides": [],
        }
    with path.open("r", encoding="utf-8") as fh:
        raw = json.load(fh)
    if not isinstance(raw, dict):
        raise ValueError(f"Invalid priority rules structure in {path}")
    raw.setdefault("version", 1)
    raw.setdefault("default_priority", "P2")
    raw.setdefault("default_decision", "keep")
    raw.setdefault("chat_rules", {})
    raw.setdefault("album_overrides", [])
    return raw


def save_priority_rules(path: Path, rules: dict[str, Any]) -> None:
    """Persist ``priority-rules.json`` atomically."""
    atomic_write_json(path, rules)


def load_album_selection(path: Path) -> dict[str, Any]:
    """Load ``album-selection.json`` from disk."""
    with path.open("r", encoding="utf-8") as fh:
        raw = json.load(fh)
    if not isinstance(raw, dict) or not isinstance(raw.get("albums"), list):
        raise ValueError(f"Invalid album-selection.json structure in {path}")
    return raw


def load_inventory_albums(path: Path) -> list[dict[str, Any]]:
    """Load album entries from ``all-albums-inventory.json``."""
    if not path.exists():
        raise FileNotFoundError(f"Inventory JSON not found at {path}")
    with path.open("r", encoding="utf-8") as fh:
        raw = json.load(fh)
    if not isinstance(raw, dict) or not isinstance(raw.get("albums"), list):
        raise ValueError(f"Invalid inventory JSON structure in {path}")
    return list(raw["albums"])
















def _build_note_lookup(notes: dict[str, str] | None) -> dict[str, str]:
    out: dict[str, str] = {}
    for k, v in (notes or {}).items():
        clean_k = str(k).strip()
        clean_v = str(v).strip()
        if clean_k and clean_v:
            out[clean_k] = clean_v
    return out


def _resolve_note(
    note_map: dict[str, str],
    *,
    row_index: int | None,
    album_key: str,
    chat_name: str | None,
    album_name: str,
    existing_note: str,
) -> str:
    candidates: list[str] = []
    if row_index is not None:
        candidates.extend([str(row_index), f"#{row_index}"])
    candidates.append(album_key)
    if chat_name and album_name:
        candidates.append(f"{chat_name}/{album_name}")
    if album_name:
        candidates.append(album_name)
    for key in candidates:
        if key in note_map:
            return note_map[key]
    return existing_note


def render_selection_markdown(selection: dict[str, Any]) -> str:
    """Render a concise, human-inspectable ``album-selection.md`` summary."""
    summary = selection["summary"]
    by_priority = summary["by_priority"]
    lines: list[str] = [
        "# LINE Album Backup Selection",
        "",
        f"- **Generated At**: {selection['generated_at']}",
        f"- **Inventory**: `{selection['inventory_path']}`",
        f"- **Total Albums**: {summary['total_albums']:,} ({summary['total_photos']:,} OCR photos)",
        f"- **Keep**: {summary['keep_albums']:,} albums ({summary['keep_photos']:,} photos)",
        f"- **Skip**: {summary['skip_albums']:,} albums ({summary['skip_photos']:,} photos)",
        "",
        "## Priority Tiers",
        "",
        "| Priority | Albums | OCR Photos |",
        "| :--- | ---: | ---: |",
    ]
    for tier in PRIORITY_TIERS:
        tier_stats = by_priority.get(tier, {"albums": 0, "photos": 0})
        lines.append(f"| `{tier}` | {tier_stats['albums']:,} | {tier_stats['photos']:,} |")
    lines.extend(
        [
            "",
            "## Per-Chat Summary",
            "",
            "| Chat | Priority | Decision | Albums | OCR Photos |",
            "| :--- | :--- | :--- | ---: | ---: |",
        ]
    )
    for row in summary["by_chat"]:
        chat_label = row["chat_name"] or "(unknown)"
        lines.append(
            f"| {chat_label} | `{row['priority']}` | `{row['decision']}` | "
            f"{row['albums']:,} | {row['photos']:,} |"
        )
    lines.append("")

    albums = selection["albums"]
    p0_albums = [a for a in albums if a["priority"] == "P0"]
    if p0_albums:
        lines.extend(["## P0 Albums (Immediate Priority)", ""])
        for a in p0_albums:
            note_suffix = f" — *{a['note']}*" if a.get("note") else ""
            date_suffix = f" ({a['date']})" if a.get("date") else ""
            lines.append(
                f"- `#{a['row_index']}` [{a['chat_name']}] **{a['album_name']}** "
                f"({a['photo_count']:,} photos){date_suffix}{note_suffix}"
            )
        lines.append("")

    noted_albums = [a for a in albums if a.get("note")]
    if noted_albums:
        lines.extend(["## Flagged / Noted Albums", ""])
        for a in noted_albums:
            lines.append(
                f"- `#{a['row_index']}` [`{a['priority']}`] [{a.get('chat_name') or ''}] "
                f"**{a['album_name']}** ({a['photo_count']:,} photos): {a['note']}"
            )
        lines.append("")

    skip_albums = [a for a in albums if a["decision"] == "skip"]
    if skip_albums:
        lines.extend(["## Skipped Albums", ""])
        for a in skip_albums:
            title = a["album_name"] or "(untitled)"
            lines.append(
                f"- `#{a['row_index']}` [{a.get('chat_name') or ''}] {title} ({a['photo_count']:,} photos)"
            )
        lines.append("")

    return "\n".join(lines)


def triage_inventory(
    inventory_path: Path,
    output_path: Path,
    *,
    p0_chats: Sequence[str] = (),
    keep_chats: Sequence[str] = (),
    p1_chats: Sequence[str] = (),
    p2_chats: Sequence[str] = (),
    skip_chats: Sequence[str] = (),
    default_priority: str = "P2",
    skip_unlisted: bool = False,
    notes: dict[str, str] | None = None,
    rules_path: Path | None = None,
    save_rules: bool = False,
    md_output_path: Path | None = None,
) -> dict[str, Any]:
    """Generate or update ``album-selection.json`` and ``album-selection.md`` from inventory JSON."""
    abs_inv = Path(inventory_path).expanduser().resolve()
    abs_out = Path(output_path).expanduser().resolve()
    abs_md = Path(md_output_path).expanduser().resolve() if md_output_path else abs_out.with_suffix(".md")

    inventory_albums = load_inventory_albums(abs_inv)
    existing_selection = load_album_selection(abs_out) if abs_out.exists() else None
    rules = load_priority_rules(rules_path) if (rules_path and rules_path.exists()) else None

    effective_default = "Skip" if skip_unlisted else normalize_priority(
        (rules or {}).get("default_priority") or default_priority
    )

    chat_rules: dict[str, dict[str, str]] = {}
    if existing_selection:
        for chat, rule in (existing_selection.get("chat_rules") or {}).items():
            if isinstance(rule, dict):
                p = normalize_priority(str(rule.get("priority") or effective_default))
                chat_rules[str(chat)] = {
                    "priority": p,
                    "decision": normalize_decision(rule.get("decision"), priority=p),
                }
    if rules:
        for chat, rule in (rules.get("chat_rules") or {}).items():
            if isinstance(rule, dict):
                p = normalize_priority(str(rule.get("priority") or effective_default))
                chat_rules[str(chat)] = {
                    "priority": p,
                    "decision": normalize_decision(rule.get("decision"), priority=p),
                }

    cli_override_chats: set[str] = set()
    for chat in p2_chats:
        c = str(chat).strip()
        if c:
            chat_rules[c] = {"priority": "P2", "decision": "keep"}
            cli_override_chats.add(c)
    for chat in (*keep_chats, *p1_chats):
        c = str(chat).strip()
        if c:
            chat_rules[c] = {"priority": "P1", "decision": "keep"}
            cli_override_chats.add(c)
    for chat in p0_chats:
        c = str(chat).strip()
        if c:
            chat_rules[c] = {"priority": "P0", "decision": "keep"}
            cli_override_chats.add(c)
    for chat in skip_chats:
        c = str(chat).strip()
        if c:
            chat_rules[c] = {"priority": "Skip", "decision": "skip"}
            cli_override_chats.add(c)

    existing_by_row: dict[int, dict[str, Any]] = {}
    existing_by_key: dict[tuple[str | None, str], dict[str, Any]] = {}
    if existing_selection:
        for item in existing_selection.get("albums", []):
            if isinstance(item.get("row_index"), int):
                existing_by_row[int(item["row_index"])] = item
            c = item.get("chat_name")
            a = str(item.get("album_name") or "")
            if a:
                existing_by_key[(str(c).strip() if c else None, a)] = item

    note_map = _build_note_lookup(notes)
    selection_albums: list[dict[str, Any]] = []
    by_priority: dict[str, dict[str, int]] = {t: {"albums": 0, "photos": 0} for t in PRIORITY_TIERS}
    by_chat_acc: dict[str, dict[str, Any]] = {}

    for idx, raw_entry in enumerate(inventory_albums):
        row_idx_val = raw_entry.get("row_index")
        row_index = int(row_idx_val) if isinstance(row_idx_val, int) else idx
        parsed = raw_entry.get("parsed") if isinstance(raw_entry.get("parsed"), dict) else {}

        chat_raw = parsed.get("chat_name")
        chat_name = str(chat_raw).strip() if chat_raw is not None and str(chat_raw).strip() else None
        album_name = str(parsed.get("title") or "").strip()
        photo_count = int(parsed.get("photo_count") or 0)
        date_text = str(parsed.get("date_text") or "").strip()

        if chat_name and album_name:
            album_key = f"{chat_name}/{album_name}"
        elif album_name:
            album_key = album_name
        elif chat_name:
            album_key = f"{chat_name}/#row_{row_index}"
        else:
            album_key = f"#row_{row_index}"

        prev = existing_by_row.get(row_index) or (
            existing_by_key.get((chat_name, album_name)) if album_name else None
        )

        if chat_name and chat_name in cli_override_chats:
            rule = chat_rules[chat_name]
            priority = rule["priority"]
            decision = rule["decision"]
        elif prev is not None and prev.get("priority"):
            priority = normalize_priority(str(prev["priority"]))
            decision = normalize_decision(prev.get("decision"), priority=priority)
        elif chat_name and chat_name in chat_rules:
            rule = chat_rules[chat_name]
            priority = rule["priority"]
            decision = rule["decision"]
        else:
            priority = effective_default
            decision = "skip" if priority == "Skip" else "keep"

        if chat_name and chat_name not in chat_rules:
            chat_rules[chat_name] = {"priority": priority, "decision": decision}

        existing_date = str((prev or {}).get("date") or "").strip()
        date_val = existing_date or normalize_date_text(date_text)
        custom_name = str((prev or {}).get("custom_name") or "").strip()
        note_val = _resolve_note(
            note_map,
            row_index=row_index,
            album_key=album_key,
            chat_name=chat_name,
            album_name=album_name,
            existing_note=str((prev or {}).get("note") or "").strip(),
        )

        entry_payload: dict[str, Any] = {
            "row_index": row_index,
            "chat_name": chat_name,
            "album_name": album_name,
            "album_key": album_key,
            "photo_count": photo_count,
            "priority": priority,
            "decision": decision,
            "date": date_val,
            "custom_name": custom_name,
        }
        if date_text:
            entry_payload["date_text"] = date_text
        if note_val:
            entry_payload["note"] = note_val

        selection_albums.append(entry_payload)
        by_priority[priority]["albums"] += 1
        by_priority[priority]["photos"] += photo_count

        chat_label = chat_name or ""
        c_stat = by_chat_acc.setdefault(
            chat_label,
            {
                "chat_name": chat_name,
                "priority": chat_rules.get(chat_label, {}).get("priority", priority),
                "decision": chat_rules.get(chat_label, {}).get("decision", decision),
                "albums": 0,
                "photos": 0,
            },
        )
        c_stat["albums"] += 1
        c_stat["photos"] += photo_count

    keep_albums = sum(1 for a in selection_albums if a["decision"] == "keep")
    keep_photos = sum(a["photo_count"] for a in selection_albums if a["decision"] == "keep")
    skip_albums_cnt = sum(1 for a in selection_albums if a["decision"] == "skip")
    skip_photos = sum(a["photo_count"] for a in selection_albums if a["decision"] == "skip")

    by_chat_sorted = sorted(
        by_chat_acc.values(),
        key=lambda r: (
            _PRIORITY_ORDER.get(r["priority"], 99),
            -r["albums"],
            -r["photos"],
            r["chat_name"] or "",
        ),
    )

    selection_payload: dict[str, Any] = {
        "version": 1,
        "generated_at": utc_now_iso(),
        "inventory_path": str(abs_inv),
        "summary": {
            "total_albums": len(selection_albums),
            "total_photos": keep_photos + skip_photos,
            "keep_albums": keep_albums,
            "keep_photos": keep_photos,
            "skip_albums": skip_albums_cnt,
            "skip_photos": skip_photos,
            "by_priority": by_priority,
            "by_chat": by_chat_sorted,
        },
        "chat_rules": dict(sorted(chat_rules.items())),
        "albums": selection_albums,
    }

    atomic_write_json(abs_out, selection_payload)
    atomic_write_text(abs_md, render_selection_markdown(selection_payload))

    if save_rules and rules_path is not None:
        save_priority_rules(
            Path(rules_path).expanduser().resolve(),
            {
                "version": 1,
                "default_priority": effective_default,
                "default_decision": "skip" if effective_default == "Skip" else "keep",
                "chat_rules": dict(sorted(chat_rules.items())),
                "album_overrides": [
                    {
                        "row_index": a["row_index"],
                        "chat_name": a["chat_name"],
                        "album_name": a["album_name"],
                        "note": a["note"],
                    }
                    for a in selection_albums
                    if a.get("note")
                ],
            },
        )

    return {
        **selection_payload,
        "output_path": str(abs_out),
        "markdown_path": str(abs_md),
    }
