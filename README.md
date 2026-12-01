**English** | [繁體中文](README.zh-Hant.md)

# line-album-backup

Back up **LINE Desktop (macOS) albums** to local disk with a **deterministic, zero-loss SQLite WAL ledger** and fail-closed UI guards — lightweight enough to run smoothly on a **2015 MacBook Pro (8 GB RAM)**.

![macOS 12+](https://img.shields.io/badge/macOS-12%2B-0F172A?logo=apple)
![Swift + Python 3.12](https://img.shields.io/badge/Swift%20%2B%20Python-3.12-1E293B)
![Zero Runtime Deps](https://img.shields.io/badge/Python%20deps-0-065F46)
![SQLite WAL](https://img.shields.io/badge/ledger-SQLite%20WAL-0369A1)
![MIT License](https://img.shields.io/badge/license-MIT-334155)

![line-album-backup demo rendered from FakeLINE.app](docs/assets/demo-overview.png)

*Rendered from [`fake_line_app/`](fake_line_app/) (`FakeLINE.app` — 30 synthetic albums, zero personal data) paired with actual CLI output.*

LINE has no album export API. This unofficial tool drives LINE Desktop using macOS Accessibility and Apple Vision OCR (`zh-Hant` + `en-US`).

## Why It Works

- **Lightweight & Battle-Tested**: Built and run on a **2015 MacBook Pro 13" (Dual-Core i5, 8 GB RAM, macOS 12.7.6)** — the core engine backed up **173 real albums (~12,000 photos)** with **0 dropped photos**.\* **0 third-party Python dependencies** (`swiftc -O` + Python stdlib; no Docker or browser driver).
- **Predefined Loss-Free Schema**: Idempotent **SQLite WAL** ledger (`synchronous=FULL`) with 4 indexed tables keeps triage, retries, and crash recovery fast and consistent.
- **Predefined Preconstraints**: Locks onto the target bundle/PID, double-checks OCR before clicking, allows **only** `Save all` (never `Delete`), verifies the `NSOpenPanel` `Where:` path, and enforces `downloaded == expected` before moving out of staging.
- **Upfront Indexing & Resume**: Steps `AXScrollBar` across the full grid (past Qt's 100-row cap), pauses cleanly on `Ctrl+C`, and SHA-256 verifies files on disk.

*\*This trimmed standalone CLI is verified via `FakeLINE.app` E2E + 15 synthetic OCR tests; run `--probe-only` / `--dry-run` on one row first.*

## How It Works

![Architecture and deterministic backup flow](docs/assets/architecture-flow.png)

Every stage is file- and ledger-backed so interrupted runs never lose progress or duplicate completed albums. See [ledger.py](src/line_album_backup/ledger.py) and [ParsingCore.swift](scripts/ParsingCore.swift) for implementation details.

## Quick Start

**Requirements**: macOS 12+, signed-in LINE Desktop (9.8.1, English UI recommended), Xcode CLT (`swiftc`), Python 3.12 + [`uv`](https://docs.astral.sh/uv/), and **Accessibility + Screen Recording** permission for your terminal.

```bash
uv sync

# 1. Open LINE's "All albums" window and index the full grid (leave mouse untouched)
uv run line-album-backup scan

# 2. Assign priorities (P0 / P1 / P2 / Skip) and seed ledger.sqlite
uv run line-album-backup triage --p0-chats "Chat A" --skip-unlisted --save-rules
uv run line-album-backup ledger-init

# 3. Dry-run one row, then download in guarded batches (Ctrl+C pauses cleanly)
uv run line-album-backup download --chats "Chat A" --priority P0 -- --only-row 0 --dry-run
uv run line-album-backup download --chats "Chat A" --priority P0

# 4. Verify counts & SHA-256 hashes on disk, then view progress
uv run line-album-backup verify-local --priority P0
uv run line-album-backup status
```

Useful flags: `--bundle-id <id>` (target `FakeLINE.app` or specific app), `--retry-failed`, `--dest-base DIR` (default `~/Downloads/LINE_Albums`), `--work-dir DIR` (default `./data`).

## Demo & Tests

No real LINE data required — run the synthetic [`fake_line_app/`](fake_line_app/) walkthrough in [docs/DEMO.md](docs/DEMO.md) or execute the test suites:

```bash
uv run pytest -q                                  # 24 fast synthetic unit & OCR tests
RUN_UI_TESTS=1 uv run pytest tests/integration -q # live macOS UI test against FakeLINE.app
```

## Scope & Disclaimer

- **Unofficial & local-only**: Automating LINE Desktop may violate Terms of Service; use at your own risk on your own data. Downloads stay strictly on local disk (no NAS/cloud upload, no EXIF edits).
- **UI-only & no trademarks**: Never bypasses APIs or encryption; contains zero LINE logos or assets. Keep `data/` private — see [docs/PRIVACY.md](docs/PRIVACY.md).
- **Known quirks**: Turn on macOS Do Not Disturb (banners can swallow top-right clicks); LINE downloads stamp file mtimes with today's date, so original album dates are stored in `ledger.sqlite`.
- **License**: [MIT](LICENSE).
