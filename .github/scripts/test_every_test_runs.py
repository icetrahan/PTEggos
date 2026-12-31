#!/usr/bin/env python3
"""Every test in isles/ runs in verify-eggs.yml, or is listed here with the reason why it cannot (#4578).

    python .github/scripts/test_every_test_runs.py        (exit 0 = all accounted for)
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
CANNOT = {
    "isles/legacy-windows-feathers/test_mods.py": "compares with the panel's own file, which is in another repo",
    "isles/legacy-windows-feathers/render_test.py": "compares two start scripts and wants the older one by hand",
    "isles/legacy-windows-feathers/test_launch_e2e.ps1": "starts whole servers against each other for minutes; run by hand",
}

workflow = "\n".join(line for line in (ROOT / ".github/workflows/verify-eggs.yml").read_text(encoding="utf-8").splitlines()
                     if not line.lstrip().startswith("#"))
tests = sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "isles").rglob("*")
               if re.fullmatch(r"(test_.+|.+_test)\.(ps1|sh|py)", p.name))
bad = 0
for t in tests:
    stem = t[len("isles/"):].rsplit(".", 1)[0]
    runs = re.search(re.escape(stem) + r"\b", workflow) or ("/egg/" + pathlib.PurePosixPath(t).name) in workflow
    if bool(runs) == (t in CANNOT):
        bad += 1
        print("  [FAIL] %s %s" % (t, "runs now: take it off the list here" if runs else "runs in no job of verify-eggs.yml"))
for t in CANNOT:
    if t not in tests:
        bad += 1
        print("  [FAIL] %s is listed here and does not exist" % t)
print("egg tests: %d files, %d not run by GitHub (listed), %d wrong" % (len(tests), len(CANNOT), bad))
sys.exit(1 if bad or len(tests) < 25 else 0)
