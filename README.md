**English** | [繁體中文](README.zh-Hant.md)

# line-album-backup

Zero-loss, resumable local backup for **LINE Desktop (macOS) albums** — backed up **173 albums (12,091 photos, 5.22 GiB)** in **3h 17m** of active download time on a **2015 MacBook Pro (8 GB RAM)** with **0 Python runtime dependencies**.

![macOS 12+](https://img.shields.io/badge/macOS-12%2B-0F172A?logo=apple)
![LINE Desktop 9.8.1](https://img.shields.io/badge/LINE%20Desktop-9.8.1-00B900)
![Zero Python Deps](https://img.shields.io/badge/Python%20deps-0-065F46)
![SQLite WAL](https://img.shields.io/badge/ledger-SQLite%20WAL-0369A1)
![MIT License](https://img.shields.io/badge/license-MIT-334155)

## Demo

![line-album-backup demo rendered from FakeLINE.app](docs/assets/demo-overview.png)

*Rendered from [`fake_line_app/`](fake_line_app/) (`FakeLINE.app`, 30 synthetic albums, zero real data) — try it locally via [docs/DEMO.md](docs/DEMO.md).*

## Prerequisites

- **macOS 12+** (tested on macOS 12.7.6 Intel; Apple Silicon should work)
- **LINE Desktop 9.8.1 (build 3599)**, signed in (tested version; newer updates may alter UI layout; English UI recommended, Chinese `全部儲存`/`全部下載`/`全部保存` supported)
- **Xcode Command Line Tools** (`swiftc`) + **Python 3.12+** with [`uv`](https://docs.astral.sh/uv/)
- **Accessibility** and **Screen Recording** permissions granted to your terminal

## How to Use

```bash
uv sync

# 1. Open LINE's "All albums" window and scan (do not touch mouse/keyboard)
uv run line-album-backup scan

# 2. Assign priorities (P0 / P1 / P2 / Skip) and seed ledger.sqlite
uv run line-album-backup triage --p0-chats "Chat A" --skip-unlisted --save-rules
uv run line-album-backup ledger-init

# 3. Dry-run one row, then download safely
uv run line-album-backup download --chats "Chat A" --priority P0 -- --only-row 0 --dry-run
uv run line-album-backup download --chats "Chat A" --priority P0

# 4. SHA-256 verify on disk and print progress
uv run line-album-backup verify-local --priority P0
uv run line-album-backup status
```

Press `Ctrl+C` anytime to pause cleanly after the current album, and re-run `download` (or add `-- --retry-failed`) to resume. Turn on **Do Not Disturb** during batches so notification banners never block clicks.

## Docs

- **[Architecture & Guarantees](docs/ARCHITECTURE.md)** — flow diagram, real-world run metrics, SQLite WAL schema, fail-closed guards, CLI flags & tests
- **[Demo Without Real Data](docs/DEMO.md)** — run the full workflow against `FakeLINE.app`
- **[Privacy & Safety](docs/PRIVACY.md)** — privacy scanner and keeping `data/` private

## Disclaimer & License

Unofficial UI automation (no private APIs or LINE trademarks; may violate LINE Terms of Service — use at your own risk on your own data). Strictly local disk only (no NAS/cloud upload, no EXIF edits). Licensed under [MIT](LICENSE).
