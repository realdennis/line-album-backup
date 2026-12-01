"""Golden tests for the pure Swift parsing core (macOS only)."""
import json
import platform
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
FIX = ROOT / "tests" / "fixtures" / "ocr"
CORE = ROOT / "scripts" / "ParsingCore.swift"
BLOCK = re.compile(r"// BEGIN PARSING_CORE\n.*?// END PARSING_CORE\n", re.S)


def _block(path: Path) -> str:
    m = BLOCK.search(path.read_text())
    assert m, f"no PARSING_CORE block in {path}"
    return m.group(0)


@pytest.mark.parametrize("name", ["download_line_albums", "scan_line_albums"])
def test_scripts_embed_canonical_core(name):
    assert _block(ROOT / "scripts" / f"{name}.swift") == _block(CORE)


needs_swift = pytest.mark.skipif(
    platform.system() != "Darwin" or shutil.which("swiftc") is None,
    reason="requires macOS swiftc",
)


@pytest.fixture(scope="module")
def runner(tmp_path_factory):
    out = tmp_path_factory.mktemp("swift") / "selftest"
    # main.swift must be the entry file for top-level code.
    main = out.parent / "main.swift"
    main.write_text((ROOT / "tests" / "selftest_main.swift").read_text())
    subprocess.run(
        ["swiftc", "-O", str(main), str(CORE), "-o", str(out)], check=True
    )
    return out


CASES = sorted(p.name.removesuffix(".input.json") for p in FIX.glob("*.input.json"))


def test_fixtures_present():
    assert len(CASES) >= 10


@needs_swift
@pytest.mark.parametrize("case", CASES)
def test_golden(runner, case):
    res = subprocess.run(
        [str(runner), "--selftest", str(FIX / f"{case}.input.json")],
        capture_output=True, text=True, check=True,
    )
    expected = json.loads((FIX / f"{case}.expected.json").read_text())
    assert json.loads(res.stdout) == expected
