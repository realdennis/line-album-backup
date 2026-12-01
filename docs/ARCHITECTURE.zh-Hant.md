[English](ARCHITECTURE.md) | **繁體中文** | ← 回到 [README](../README.zh-Hant.md)

# 架構設計與可靠性保證

`line-album-backup` 將原生 macOS 輔助使用＋Apple Vision OCR（`swiftc -O`）與可斷點續傳的 SQLite WAL 狀態機結合，且 Python 端為零第三方套件依賴（`pyproject.toml` `dependencies = []`）。

![架構與確定性備份流程圖](assets/architecture-flow.png)

## 輕量設計與實戰紀錄

| 項目 | 實況 |
| :--- | :--- |
| **實測硬體** | **2015 MacBook Pro 13"（`MacBookPro12,1`）** — 雙核心 Intel Core i5 2.7 GHz、**8 GB RAM**、macOS 12.7.6 |
| **實機實績** | 核心掃描、下載器與 SQLite 帳本引擎於該台 2015 8 GB 機器實測完成 **173 本真實 LINE 9.8.1 相簿（約 12,000 張照片）零漏圖備份*** |
| **執行環境成本** | **零第三方 Python 依賴**＋原生編譯 Swift 工具 — 不需 Docker、不啟無頭瀏覽器或重量級 ML 套件 |
| **安全界線** | 僅存本機、掃描全唯讀、按鈕採嚴格白名單（絕不點刪除）、`實收 == 預期` 硬門檻、SHA-256 校驗 |

*\*註：拆分為精簡開源本機版後，獨立 CLI 與 Swift 輔助工具已透過 `FakeLINE.app` 端對端測試與 15 組合成 OCR golden 測試驗證（`24 passed, 1 skipped` + `1 passed` 實機 UI 整合測試）；首次實機使用建議先跑 `--probe-only` 與 `--dry-run`。*

## 為什麼能做到確定性備份

### 1. 預定義零漏失 Schema（`SQLite WAL`）
- **交易安全**：以 `PRAGMA journal_mode=WAL`、`PRAGMA synchronous=FULL` 與 `PRAGMA foreign_keys=ON` 開啟 `ledger.sqlite`。
- **唯一列識別**：每本相簿對應 `UNIQUE(line_row_index)`；重跑 `ledger-init` 時 `_PROGRESSED` 防護會保留已進行或已驗證狀態，不會覆蓋進度。
- **4 張資料表**：
  - `runs` — 每次執行範圍、狀態（`running` / `paused` / `completed` / `failed`）與時間戳
  - `albums` — 相簿狀態機、`expected_line_count`、`downloaded_count`、`count_delta`、`album_date`、`local_source_dir`
  - `photos` — `FK ON DELETE CASCADE`、檔案路徑、位元組大小與 SHA-256 雜湊值（由 `verify-local` 填入）
  - `audit_events` — 僅可附加（append-only）的稽核日誌（`ledger_init`、`download_mismatch`、`count_mismatch_override`、`album_verified`）

### 2. 預定義 Fail-Closed 前置約束
- **綁定 Bundle ID 與 PID**：預設 `jp.naver.line.mac`（可用 `--bundle-id` 或 `LINE_BUNDLE_ID` 覆寫），優先選前景或最小 PID 並印出 `Driving bundle=... pid=...`。
- **雙重 OCR 核對**：點擊列表卡片前先核對 `verifyCard`（聊天室/標題/張數），開啟明細視窗後再裁切上方 130 pt `readHeader` 確認標題與日期。
- **嚴格按鈕白名單**：僅允許點擊右上角區域（`cx > 0.5, 0.2 < cy < 0.5`）符合 `Save all` / `全部儲存` / `全部下載` / `全部保存` 的文字；`Delete`、`刪除`、`删除`、`全部刪除` 等全數拒絕。
- **`NSOpenPanel` `Where:` 路徑確認**：透過 HID `CGEvent` 送出 `Cmd+Shift+G`，指定 `~/Downloads/LINE_Inbox/row_<idx>` 後確認面板 `Where:` 名稱吻合才按 `Open`（`開啟` / `打開`）。
- **Inbox 暫存 → 張數硬門檻**：排除 `.download` 與隱藏暫存檔、等待穩定後以 `FileManager.moveItem` 原子搬移；僅在 `downloaded == expected` 時標記 `downloaded`，否則標為 `download_incomplete` 並寫入 `audit_events`（除非明確帶 `--allow-count-mismatch` 且同樣留存稽核）。
- **安全暫停／續傳**：轉發 `SIGINT` / `SIGTERM` 待當前相簿收尾後存檔；重跑會自動略過磁碟已完成的資料夾。

### 3. 預先建立全量索引
- **全格掃描**：以 `AXScrollBar` 逐偏移捲動繞過 Qt `AXRows` 100 列上限，輸出 `all-albums-inventory.json`。
- **4 組預定義索引**：`idx_albums_status`、`idx_albums_priority`、`idx_photos_album`、`idx_audit_album` 讓分級切片、鎖定列重試與 `status` 報告皆可瞬時查詢。

實作細節可參考 [ledger.py](../src/line_album_backup/ledger.py) 與 [ParsingCore.swift](../scripts/ParsingCore.swift)。

## CLI 參數與測試

常用旗標（下載器參數請放在 `--` 之後）：
- **範圍與防護**：`--bundle-id <id>`、`--work-dir DIR`（預設 `./data`）、`--only-row N`、`--dry-run`、`--probe-panel`、`--batch-size N`（預設 `10`）、`--retry-failed`、`--trust-count`、`--allow-count-mismatch`（用於 `verify-local`）
- **路徑與分類**：`--dest-base DIR`（預設 `~/Downloads/LINE_Albums`）、`--inbox DIR`（預設 `~/Downloads/LINE_Inbox`）、`--chat-type "Chat B=Groups"`

測試指令：

```bash
uv run pytest -q                                     # 24 項合成單元與 OCR 測試
RUN_UI_TESTS=1 uv run pytest tests/integration -q -s # 針對 FakeLINE.app 的實機 UI E2E 測試
```

## 已知注意事項與不做範圍

- **通知橫幅遮擋**：macOS 右上角通知會吃掉 **Save all** 點擊，執行前請開啟「勿擾模式」。
- **檔案時間與相簿日期**：LINE 下載檔名 `LINE_ALBUM_*_<YYMMDD>_<i>.jpg` 與 mtime 為下載當天日期；原始相簿日期保留於 `albums.album_date`。
- **單視窗限制**：每次僅操作一個 LINE 相簿視窗，LINE 改版時可能需要調整版面座標。
- **不做範圍**：僅存本機磁碟，不包含 NAS／雲端上傳、EXIF 寫入、跨相簿去重或聊天室／Keep 媒體備份。

相關文件：[DEMO.md](DEMO.md)、[PRIVACY.md](PRIVACY.md)、[LICENSE](../LICENSE)。
