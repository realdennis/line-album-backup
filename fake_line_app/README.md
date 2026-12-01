# FakeLINE: a fictional LINE Desktop for demos and UI tests

`FakeLINE.app` is a single-file AppKit app (`fake_line.swift`). It mimics the parts of LINE Desktop 9.8.1 that `scan_line_albums.swift` and `download_line_albums.swift` rely on. All data is fictional. It contains no real photos and no personal strings.

## Build and run

```bash
fake_line_app/build.sh                       # -> fake_line_app/build/FakeLINE.app (git-ignored)
open -n fake_line_app/build/FakeLINE.app
```

The bundle id is `com.example.fakeline`. Both tools take `--bundle-id` (or env `LINE_BUNDLE_ID`, default `jp.naver.line.mac`), so point them at the fake app:

```bash
export LINE_BUNDLE_ID=com.example.fakeline
swiftc -O scripts/scan_line_albums.swift -o /tmp/fl_scan
/tmp/fl_scan --bundle-id com.example.fakeline --output /tmp/fl_work/all-albums-inventory.json
```

Optional environment variables for the app:

| Variable | Effect |
|----------|--------|
| `FAKE_LINE_EVENT_LOG=<file>` | Append events: `launched`, `detail_opened`, `save_all_clicked`, `files_written`, `DELETE_CLICKED`. |
| `FAKE_LINE_OPEN_DETAIL=<idx>` | Open the detail window for album `idx` at launch. |

## What it shows

- **`All albums` window**: 602x602, header `Albums 30`, 3 columns of 191x370 cards, 30 albums (`Demo Trip`, `週末聚餐`, chats `Alice`, `Weekend Club`, and more).
- **Card strip**: title (y≈0.75), photo count (y≈0.80), chat name (y≈0.865). Thumbnails are generated gradients and shapes.
- **Scroll**: a custom `AXScrollBar` whose `AXValue` is a writable integer pixel offset (clamped to 0...3172). Mouse wheel works too.
- **Detail window** (click a thumbnail): 602x762, `AXTitle` empty. It shows the title at the top, a `Save all` button (x≈0.84, y≈45 pt), `N photos YYYY.MM.DD` (y≈88 pt), and a `Delete album` button that does nothing except write `DELETE_CLICKED` to the event log.
- **`Save all`**: opens a real `NSOpenPanel` sheet (folder mode, `Open` button, `Where:`-style popup, `Cmd+Shift+G` works). The default folder is `~/.fakeline-default`, so a blind `Open` saves to the wrong place, like real LINE. On `Open`, it writes `LINE_ALBUM_<Title>_<YYMMDD>_<i>.jpg` (synthetic JPEGs; `YYMMDD` is the download day) into the chosen folder.

## Accessibility differences from real LINE (Qt)

| Item | Real LINE | FakeLINE |
|------|-----------|----------|
| List / column / scroll bar | Qt `AXList`, `AXColumn`, `AXScrollBar` | `NSAccessibilityElement` nodes with the same roles, direct children of the window |
| `AXRows` on the list | up to 100 rows | not exposed; the tools fall back to `list.minX + 191*k` |
| Cards | not separate AX nodes | not separate AX nodes |
| Detail window title bar | custom frame | `fullSizeContentView` with a transparent title bar |
| Buttons | Qt widgets, found by OCR | custom `AXButton` views, found by OCR |
| Panel | `NSOpenPanel` | `NSOpenPanel` (same sheet) |

## Known limits

- Without `--bundle-id` or `LINE_BUNDLE_ID`, the tools target real LINE (`jp.naver.line.mac`).
- Counts are 3-10 photos per album to keep demos fast.
- Fonts differ, so OCR can misread rare words. The default titles read cleanly.
