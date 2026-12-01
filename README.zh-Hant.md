[English](README.md) | **繁體中文**

# line-album-backup

零漏圖、可中斷續傳的 **LINE 桌面版（macOS）相簿本機備份工具** — 於 **2015 MacBook Pro（8 GB RAM）** 實測備份 **173 本相簿（12,091 張照片、5.22 GiB）**、實際下載耗時 **3 小時 17 分**，且**零第三方 Python 依賴**。

![macOS 12+](https://img.shields.io/badge/macOS-12%2B-0F172A?logo=apple)
![LINE Desktop 9.8.1](https://img.shields.io/badge/LINE%20Desktop-9.8.1-00B900)
![Zero Python Deps](https://img.shields.io/badge/Python%20deps-0-065F46)
![SQLite WAL](https://img.shields.io/badge/ledger-SQLite%20WAL-0369A1)
![MIT License](https://img.shields.io/badge/license-MIT-334155)

## Demo

![從 FakeLINE.app 渲染的 line-album-backup Demo](docs/assets/demo-overview.png)

*以上由 [`fake_line_app/`](fake_line_app/)（`FakeLINE.app`，30 本合成相簿、零真實個資）渲染 — 本機試玩見 [docs/DEMO.md](docs/DEMO.md)。*

## 使用前準備

- **macOS 12+**（實測 macOS 12.7.6 Intel；Apple Silicon 應可運作）
- **LINE 桌面版 9.8.1（build 3599）**，已登入（實測版本，更新改版可能影響版面座標；建議英文介面，亦支援「全部儲存 / 全部下載 / 全部保存」）
- **Xcode Command Line Tools**（`swiftc`）＋ **Python 3.12+** 與 [`uv`](https://docs.astral.sh/uv/)
- 開啟終端機的 macOS **輔助使用** 與 **螢幕錄製** 權限

## 如何使用

```bash
uv sync

# 1. 開啟 LINE「所有相簿」視窗並建立索引（執行時勿動滑鼠鍵盤）
uv run line-album-backup scan

# 2. 設定優先序（P0 / P1 / P2 / Skip）並建立 ledger.sqlite
uv run line-album-backup triage --p0-chats "Chat A" --skip-unlisted --save-rules
uv run line-album-backup ledger-init

# 3. 先試跑單本（--dry-run），再分批安全下載
uv run line-album-backup download --chats "Chat A" --priority P0 -- --only-row 0 --dry-run
uv run line-album-backup download --chats "Chat A" --priority P0

# 4. 本機 SHA-256 驗證並查看進度
uv run line-album-backup verify-local --priority P0
uv run line-album-backup status
```

隨時可按 `Ctrl+C` 安全暫停，重跑 `download`（或加 `-- --retry-failed`）即可續傳。建議執行時開啟 macOS「勿擾模式」，避免通知橫幅遮擋點擊。

## 進階文件

- **[架構設計與可靠性保證](docs/ARCHITECTURE.zh-Hant.md)** — 運作流程圖、實機數據紀錄、SQLite WAL Schema、防護機制、CLI 參數與測試
- **[無個資 Demo 教學](docs/DEMO.md)** — 用 `FakeLINE.app` 跑完整端對端流程
- **[隱私與安全指引](docs/PRIVACY.md)** — 隱私掃描與本機 `data/` 防護

## 免責聲明與授權

本工具為非官方 UI 自動化（不使用私有 API，亦無任何 LINE 商標），可能違反服務條款，請自行評估風險並僅備份個人資料；下載僅留存本機（不含 NAS／雲端上傳或 EXIF 修改）。採用 [MIT](LICENSE) 授權。
