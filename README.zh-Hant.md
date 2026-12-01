[English](README.md) | **繁體中文**

# line-album-backup

將 **macOS 版 LINE 桌面相簿**以**可中斷續傳、零漏圖的 SQLite WAL 帳本**備份至本機磁碟 — 輕量到在 **2015 年款 MacBook Pro（8 GB RAM）** 上也能穩定跑完。

![macOS 12+](https://img.shields.io/badge/macOS-12%2B-0F172A?logo=apple)
![Swift + Python 3.12](https://img.shields.io/badge/Swift%20%2B%20Python-3.12-1E293B)
![Zero Runtime Deps](https://img.shields.io/badge/Python%20deps-0-065F46)
![SQLite WAL](https://img.shields.io/badge/ledger-SQLite%20WAL-0369A1)
![MIT License](https://img.shields.io/badge/license-MIT-334155)

![從 FakeLINE.app 渲染的 line-album-backup Demo](docs/assets/demo-overview.png)

*以上畫面以 [`fake_line_app/`](fake_line_app/)（`FakeLINE.app`，30 本合成相簿、零真實個資）搭配實測 CLI 輸出渲染。*

LINE 沒有提供相簿匯出 API。本工具透過 macOS 輔助使用（Accessibility）與離線 Apple Vision OCR（支援繁中與英文）自動操作官方桌面版，屬於**非官方 UI 自動化方案**。

## 為什麼可靠

- **輕量且經過大量實測**：在 **2015 MacBook Pro 13"（雙核心 i5、8 GB RAM、macOS 12.7.6）** 上，核心引擎實測備份 **173 本真實相簿（約 12,000 張照片）達成零漏圖**。\* **零第三方 Python 套件依賴**（原生 `swiftc -O` + Python 標準函式庫，不需 Docker 或瀏覽器驅動）。
- **預定義零漏失 Schema**：以 `SQLite WAL`（`synchronous=FULL`）與 4 張已索引資料表持久化狀態，重跑 `ledger-init` 具冪等性，當機或手動暫停皆不會重洗進度。
- **Fail-Closed 前置檢查**：綁定目標 Bundle ID / PID、點選前雙重 OCR 核對、按鈕白名單僅放行 `Save all`（絕不點刪除）、`NSOpenPanel` 驗證 `Where:` 路徑後才開啟，並以 `實收張數 == 預期張數` 硬門檻把關再搬移資料夾。
- **預先索引與續傳驗證**：掃描時以 `AXScrollBar` 捲動突破 Qt 100 列上限；`Ctrl+C` 會在該本結束後安全存檔；`verify-local` 以 SHA-256 逐檔驗證。

*\*註：精簡開源後的獨立 CLI 已通過 `FakeLINE.app` 端對端 UI 測試與 15 組合成 OCR 測試；首次實機使用建議先以 `--probe-only` 與 `--dry-run` 試跑單本。*

## 運作架構

![架構與確定性備份流程圖](docs/assets/architecture-flow.png)

所有步驟皆以磁碟暫存與帳本狀態驅動，斷線或中斷後重跑可直接接續。實作細節可參考 [ledger.py](src/line_album_backup/ledger.py) 與 [ParsingCore.swift](scripts/ParsingCore.swift)。

## 快速開始

**系統需求**：macOS 12+、已登入的 LINE 桌面版（9.8.1，建議英文介面）、Xcode CLT（`swiftc`）、Python 3.12 + [`uv`](https://docs.astral.sh/uv/)，以及終端機的**輔助使用**與**螢幕錄製**權限。

```bash
uv sync

# 1. 開啟 LINE「所有相簿」視窗並建立全格索引（執行時勿動滑鼠鍵盤）
uv run line-album-backup scan

# 2. 設定優先序（P0 / P1 / P2 / Skip）並建立 ledger.sqlite
uv run line-album-backup triage --p0-chats "Chat A" --skip-unlisted --save-rules
uv run line-album-backup ledger-init

# 3. 先試跑一本（--dry-run），再分批下載（隨時可用 Ctrl+C 安全暫停）
uv run line-album-backup download --chats "Chat A" --priority P0 -- --only-row 0 --dry-run
uv run line-album-backup download --chats "Chat A" --priority P0

# 4. 本機重算張數與 SHA-256，並輸出進度儀表板
uv run line-album-backup verify-local --priority P0
uv run line-album-backup status
```

常用參數：`--bundle-id <id>`（指定 `FakeLINE.app` 或特定視窗）、`--retry-failed`、`--dest-base DIR`（預設 `~/Downloads/LINE_Albums`）、`--work-dir DIR`（預設 `./data`）。

## 無個資 Demo 與測試

無須任何真實 LINE 帳號即可重現展示或執行自動化測試，詳見 [docs/DEMO.md](docs/DEMO.md) 與 [`fake_line_app/`](fake_line_app/)：

```bash
uv run pytest -q                                  # 24 項合成資料與 OCR 單元測試
RUN_UI_TESTS=1 uv run pytest tests/integration -q # 針對 FakeLINE.app 的實機 UI 整合測試
```

## 範圍與免責聲明

- **非官方且僅限本機**：自動化操作 LINE 桌面版可能違反服務條款，請自行評估風險並僅備份個人資料。下載檔僅留存本機（不包含 NAS/雲端上傳或 EXIF 修改）。
- **純 UI 操作與商標界線**：不攔截流量、不解密或繞過官方機制，亦不含任何 LINE 商標與圖示。`data/` 含聊天室與相簿名稱，請勿提交至公開空間，詳見 [docs/PRIVACY.md](docs/PRIVACY.md)。
- **使用提醒**：大量下載前建議開啟 macOS「勿擾模式」（避免通知橫幅遮擋右上角按鈕）；LINE 匯出檔案時間會壓成下載當天，實際相簿日期保存於 `ledger.sqlite`。
- **授權條款**：[MIT](LICENSE)。
