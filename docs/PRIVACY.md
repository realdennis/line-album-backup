# Privacy Guide

## Never commit
- Real LINE chat, album, or person names; photos; screenshots of the real LINE app.
- Ledgers and state: `*.sqlite*`, `data/`, logs, inventory JSON.
- Absolute home paths (`/Users/<you>`), private IPs, emails, tokens, credentials.
- The local denylist `.privacy/denylist.txt` (gitignored).

## Guardrails
- Enable the hook: `git config core.hooksPath .githooks`
- Build the local denylist: `python3 scripts/privacy_scan.py --build-denylist <inventory.json>`
  (or set `LINE_BACKUP_PRIVACY_DENYLIST`).
- Run manually: `python3 scripts/privacy_scan.py`. CI runs `--generic-only` on every push and PR.
- Binary, image, and DB files fail the scan. Add an explicit exception only after review.

## Demo screenshots and GIFs
Record only the fake LINE app (`fake_line_app/`) with invented names. Never record real LINE.
Check the Dock, menu bar, window titles, and notifications. Strip metadata before commit
(for example `exiftool -all= file.png` or critical-chunk PNG stripping).
`docs/assets/*.gif` and `docs/assets/*.png` are the only binary files the scan allows.

## Scrubbing a leak
Rotate any secret first. History rewrite is not enough: old SHAs can stay fetchable on GitHub.
Create a fresh repo instead of patching the old one.

## Pre-publication checklist
- [ ] `python3 scripts/privacy_scan.py` passes with the denylist loaded.
- [ ] `git log --all -p` grep with the denylist finds nothing; one branch, no stray tags.
- [ ] Author identity uses a noreply email (`<id>+<user>@users.noreply.github.com`) and
      "Block command line pushes that expose my email" is on.
- [ ] If any secret or personal string ever entered git history, recreate a fresh repository
      rather than relying on force-push alone.
- [ ] Every screenshot comes from the fake app and is blurred and EXIF-stripped.
