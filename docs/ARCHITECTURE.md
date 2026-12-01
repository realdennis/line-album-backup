**English** | [繁體中文](ARCHITECTURE.zh-Hant.md) | ← Back to [README](../README.md)

# Architecture & Guarantees

`line-album-backup` combines native macOS Accessibility + Apple Vision OCR (`swiftc -O`) with a crash-safe SQLite WAL state machine (`dependencies = []` in `pyproject.toml`).

![Architecture and deterministic backup flow](assets/architecture-flow.png)

## Lightweight & Battle-Tested

| Dimension | Fact |
| :--- | :--- |
| **Tested Hardware** | **2015 MacBook Pro 13" (`MacBookPro12,1`)** — Dual-Core Intel Core i5 2.7 GHz, **8 GB RAM**, macOS 12.7.6 |
| **Real-World Proof** | Core scanner, downloader, and SQLite ledger engine backed up **173 real LINE Desktop 9.8.1 albums (~12,000 photos)** with **0 dropped photos** on that 2015 8 GB machine* |
| **Runtime Footprint** | **0 third-party Python dependencies** + compiled Swift binaries — no Docker, no browser/Electron driver, no heavy external ML libraries |
| **Safety & Scope** | Strictly local disk, read-only scan, strict save-button allowlist (never clicks delete), `downloaded == expected` hard gate, SHA-256 verification |

*\*After trimming personal workflows into this standalone open-source package, the CLI and Swift helpers were re-verified end-to-end against `FakeLINE.app` plus 15 synthetic OCR golden fixtures (`24 passed, 1 skipped` + `1 passed` live UI E2E). Test `--probe-only` and `--dry-run` on one row first on real LINE.*

## Why It Is Deterministic

### 1. Predefined Loss-Free Schema (`SQLite WAL`)
- **Crash-safe persistence**: Opens `ledger.sqlite` with `PRAGMA journal_mode=WAL`, `PRAGMA synchronous=FULL`, and `PRAGMA foreign_keys=ON`.
- **Canonical row identity**: Maps each album to `UNIQUE(line_row_index)` (`row:0`, `row:1`, ...). Re-running `ledger-init` is idempotent — the `_PROGRESSED` guard preserves `downloading`, `downloaded`, `verified`, `download_incomplete`, `paused`, and `needs_attention` states.
- **Tables**:
  - `runs` — execution runs (`running`, `paused`, `completed`, `failed`), scope, timestamps
  - `albums` — canonical state machine, `expected_line_count`, `downloaded_count`, `count_delta`, `album_date`, `local_source_dir`
  - `photos` — `FK ON DELETE CASCADE`, file path, byte size, and SHA-256 digest (`verify-local`)
  - `audit_events` — append-only trail (`ledger_init`, `download_mismatch`, `count_mismatch_override`, `album_verified`)

### 2. Predefined Preconstraints (Fail-Closed Gates)
- **Bundle-ID & PID binding**: Defaults to `jp.naver.line.mac`, overrides via `--bundle-id` or `LINE_BUNDLE_ID`, picks active then lowest PID, and logs `Driving bundle=... pid=...`.
- **Double OCR check**: Matches grid card metadata (`verifyCard`) before clicking, then parses the top 130 pt detail header (`readHeader`) before pressing save.
- **Strict button allowlist**: Clicks **only** OCR text matching `Save all` / `全部儲存` / `全部下載` / `全部保存` inside the upper-right header region (`cx > 0.5, 0.2 < cy < 0.5`). `Delete`, `刪除`, `删除`, `全部刪除`, `Remove all`, and bare `Save` are rejected.
- **`NSOpenPanel` `Where:` assertion**: Sends `Cmd+Shift+G` via HID `CGEvent` tap (`cghidEventTap`), sets `~/Downloads/LINE_Inbox/row_<idx>`, and verifies `Where:` matches before pressing `Open` (`開啟` / `打開`).
- **Inbox staging → hard count gate**: Ignores `.download` and hidden dotfiles, waits for counts to settle, moves folders atomically via `FileManager.moveItem`, and marks `downloaded` only when `downloaded == expected` (`0` delta). Partial runs become `download_incomplete` unless overridden with `--allow-count-mismatch` (audited in `audit_events`).
- **Clean pause / resume**: Forwards `SIGINT` and `SIGTERM` to finish the active album cleanly and skips completed directories on resume.

### 3. Upfront Indexing
- **Full-grid scan**: Steps `AXScrollBar` offsets pixel-by-pixel past Qt's 100-row `AXRows` limit and outputs `all-albums-inventory.json`.
- **4 predefined SQLite indexes**: `idx_albums_status`, `idx_albums_priority`, `idx_photos_album`, and `idx_audit_album` keep priority slicing, targeted retries, and `status` dashboard exports instantaneous.

Implementation details live in [ledger.py](../src/line_album_backup/ledger.py) and [ParsingCore.swift](../scripts/ParsingCore.swift).

## CLI Options & Tests

Useful flags (pass downloader flags after `--`):
- **Target & safety**: `--bundle-id <id>`, `--work-dir DIR` (default `./data`), `--only-row N`, `--dry-run`, `--probe-panel`, `--batch-size N` (default `10`), `--retry-failed`, `--trust-count`, `--allow-count-mismatch` (on `verify-local`)
- **Paths & layout**: `--dest-base DIR` (default `~/Downloads/LINE_Albums`), `--inbox DIR` (default `~/Downloads/LINE_Inbox`), `--chat-type "Chat B=Groups"`

Tests:

```bash
uv run pytest -q                                     # 24 fast synthetic unit & OCR tests
RUN_UI_TESTS=1 uv run pytest tests/integration -q -s # live macOS UI E2E against FakeLINE.app
```

## Known Quirks & Non-Goals

- **Notification banner occlusion**: Upper-right macOS banners can swallow **Save all** clicks — enable Do Not Disturb before running batches.
- **File mtimes vs album dates**: Downloaded `LINE_ALBUM_*_<YYMMDD>_<i>.jpg` files carry today's download date; original album header dates are saved in `albums.album_date`.
- **Single-window constraint**: UI automation supports one LINE album window at a time and may require updates if LINE changes layout.
- **Non-goals**: Strictly local disk only — no NAS/cloud upload, no EXIF rewriting, no cross-album deduplication, and no chat/Keep media.

See also [DEMO.md](DEMO.md), [PRIVACY.md](PRIVACY.md), and [LICENSE](../LICENSE).
