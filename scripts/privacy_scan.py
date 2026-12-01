#!/usr/bin/env python3
"""Privacy scan: tracked files + staged diff vs generic patterns and a local denylist.

Usage: scripts/privacy_scan.py [--staged] [--generic-only]
  --staged        scan only staged blobs (pre-commit)
  --generic-only  ignore the local denylist (CI)
Denylist: file path in env LINE_BACKUP_PRIVACY_DENYLIST (default .privacy/denylist.txt),
one term per line, gitignored. Build it with: scripts/privacy_scan.py --build-denylist INVENTORY.json
Exit 1 on any hit. Hits print file:line and a masked excerpt.
"""
import json, os, re, subprocess, sys

ALLOW_BINARY = {".png.allow-none"}  # no binaries allowed by default
TEXT_ALLOW_FILES = {"scripts/privacy_scan.py", "docs/PRIVACY.md", ".github/workflows/privacy.yml"}
BIN_EXT = {".png", ".jpg", ".jpeg", ".heic", ".gif", ".webp", ".mov", ".mp4", ".sqlite",
           ".sqlite3", ".db", ".sqlite-wal", ".sqlite-shm", ".zip", ".pdf"}
PATTERNS = [
    ("home-path", re.compile(r"/Users/(?!<|\$|you|name|user|example|Shared)[A-Za-z0-9._-]+")),
    ("home-path", re.compile(r"/home/(?!<|\$|you|name|user|runner|example)[A-Za-z0-9._-]+")),
    ("private-ip", re.compile(r"\b(?:192\.168|10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}\b")),
    ("email", re.compile(r"[A-Za-z0-9._%+-]+@(?!users\.noreply\.github\.com|example\.(?:com|org))[A-Za-z0-9.-]+\.[A-Za-z]{2,}")),
    ("token", re.compile(r"gh[pousr]_[A-Za-z0-9]{30,}|AKIA[0-9A-Z]{16}|sk-[A-Za-z0-9]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY-----")),
    ("secret-assign", re.compile(r"(?i)(password|passwd|secret|api[_-]?key|token)\s*[:=]\s*['\"][^'\"\s]{8,}['\"]")),
]
CJK = re.compile(r"[\u4e00-\u9fff]")

def sh(*a, raw=False):
    r = subprocess.run(a, capture_output=True, check=True)
    return r.stdout if raw else r.stdout.decode("utf-8", "replace")

def mask(s):
    return s if len(s) <= 4 else s[:2] + "*" * (len(s) - 3) + s[-1]

def load_denylist():
    p = os.environ.get("LINE_BACKUP_PRIVACY_DENYLIST", ".privacy/denylist.txt")
    if not os.path.isfile(p):
        return []
    return [l.strip() for l in open(p, encoding="utf-8") if l.strip() and not l.startswith("#")]

def build(inv):
    d = json.load(open(inv, encoding="utf-8"))
    terms = set()
    for a in d.get("albums", []):
        p = a.get("parsed", {})
        for k in ("chat_name", "title"):
            if p.get(k):
                terms.add(p[k])
                t = re.sub(r"^\d{4}/\d{1,2}/\d{1,2}\s*", "", p[k]).strip()
                if len(t) >= 2:
                    terms.add(t)
    home = os.path.expanduser("~")
    if home and home != "~":
        terms.add(home)
    os.makedirs(".privacy", exist_ok=True)
    open(".privacy/denylist.txt", "w", encoding="utf-8").write("\n".join(sorted(terms)) + "\n")
    print(f"wrote .privacy/denylist.txt ({len(terms)} terms)")

def main():
    if "--build-denylist" in sys.argv:
        return build(sys.argv[sys.argv.index("--build-denylist") + 1])
    staged = "--staged" in sys.argv
    deny = [] if "--generic-only" in sys.argv else load_denylist()
    if staged:
        files = [f for f in sh("git", "diff", "--cached", "--name-only", "--diff-filter=ACM", "-z").split("\0") if f]
    else:
        files = [f for f in sh("git", "ls-files", "-z").split("\0") if f]
    hits = 0
    def hit(f, n, kind, ex):
        nonlocal hits
        hits += 1
        print(f"{f}:{n}: {kind}: {mask(ex)}")
    for f in files:
        ext = os.path.splitext(f)[1].lower()
        if re.fullmatch(r"docs/assets/[A-Za-z0-9._-]+\.(gif|png)", f):
            continue  # demo media: must come from the fake app, metadata-stripped (docs/PRIVACY.md)
        if ext in BIN_EXT:
            hit(f, 0, "binary/media/db file not allowed", f); continue
        if f.startswith(".privacy/") :
            hit(f, 0, "denylist must not be tracked", f); continue
        try:
            data = sh("git", "show", f":{f}", raw=True) if staged else open(f, "rb").read()
        except Exception:
            continue
        if b"\0" in data[:4096]:
            hit(f, 0, "binary content", f); continue
        if f in TEXT_ALLOW_FILES or f == "uv.lock":
            continue
        for n, line in enumerate(data.decode("utf-8", "replace").splitlines(), 1):
            for kind, rx in PATTERNS:
                m = rx.search(line)
                if m: hit(f, n, kind, m.group(0))
            for t in deny:
                if t in line: hit(f, n, "denylist", t)
            if f.startswith(("tests/fixtures", "fake_line_app")) is False and False:
                pass
    print("privacy scan:", "FAIL" if hits else "OK", f"({hits} hits, {len(files)} files)")
    return 1 if hits else 0

if __name__ == "__main__":
    sys.exit(main())
