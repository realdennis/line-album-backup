# Demo: scan and download with a fake LINE

This demo needs no real LINE account and no real photos. It uses `fake_line_app/`, a fictional LINE Desktop with 30 synthetic albums. See [fake_line_app/README.md](../fake_line_app/README.md) for what it mimics.

**Requirements**: macOS, Xcode Command Line Tools, Accessibility and Screen Recording permission for your terminal. Do not touch the mouse while the tools run.

> [!WARNING]
> The tools default to the real LINE bundle id `jp.naver.line.mac`. Always pass `--bundle-id com.example.fakeline` (or set `LINE_BUNDLE_ID`) for the demo, especially if real LINE is open.

## 1. Build and launch

```bash
fake_line_app/build.sh
export LINE_BUNDLE_ID=com.example.fakeline
swiftc -O scripts/scan_line_albums.swift -o /tmp/fl_scan
swiftc -O scripts/download_line_albums.swift -o /tmp/fl_dl
export FAKE_LINE_EVENT_LOG=/tmp/fl_events.log
open -n --env FAKE_LINE_EVENT_LOG=$FAKE_LINE_EVENT_LOG fake_line_app/build/FakeLINE.app
```

## 2. Scan, triage, seed the ledger

```bash
W=/tmp/fl_work; mkdir -p $W
/tmp/fl_scan --bundle-id com.example.fakeline --output $W/all-albums-inventory.json
uv run line-album-backup triage --work-dir $W --p0-chats Alice "Weekend Club" --skip-unlisted
uv run line-album-backup ledger-init --work-dir $W
```

Expect `30` albums scanned, for example `Demo Trip` (3 photos, chat `Alice`) and `週末聚餐` (chat `Weekend Club`).

## 3. Download

```bash
/tmp/fl_dl --bundle-id com.example.fakeline --work-dir $W --chats Alice --priority P0 \
  --dest-base /tmp/fl_dest --inbox /tmp/fl_inbox
uv run line-album-backup verify-local --work-dir $W --priority P0
uv run line-album-backup status --work-dir $W
```

Files land in `/tmp/fl_dest/Friends/Alice/<album>/LINE_ALBUM_<Title>_<YYMMDD>_<i>.jpg`. The `Delete album` button never gets pressed: `grep DELETE_CLICKED $FAKE_LINE_EVENT_LOG` prints nothing.

Quit the app with `pkill -x FakeLINE`.

## Integration test

```bash
RUN_UI_TESTS=1 uv run pytest tests/integration -q -s
```

The test builds the app, scans 30 albums, downloads one, and asserts that `Delete album` was never clicked. Without `RUN_UI_TESTS=1` it skips.

## Record a GIF (no ffmpeg)

Only record the fake app. Never record a real LINE window.

1. Arrange the `All albums` window where you want it, then press `Cmd+Shift+5` and choose **Record Selected Portion**. Alternatively run `screencapture -v -V 60 demo.mov` and drag to select. Stop with `Ctrl+C`.
2. Start the scan or download in a terminal next to the window.
3. Convert `demo.mov` to a GIF with one of:
   - Open it in QuickTime, then use **File > Export As**, or the Shortcuts action **Encode Media**. Then drop the `.mov` onto a tool such as Gifski (GUI).
   - Keep the `.mov` and embed it in your README. GitHub plays `.mov` and `.mp4` files inline.
4. Check the frames show only fictional albums before you publish.
