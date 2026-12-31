#!/usr/bin/env python3
"""What an egg says about its settings is what the setting does (#5375, #4742, #4744).

  1. A text that names the default ("X = ... (default)", "Default X") names the egg's own default value.
  2. The Legacy game has no server password and no clock settings where the start script writes them: those four
     settings say that they do nothing, and send nobody to the panel to set them.
  3. The Evrima README names the comm-ban setting's real default.

    python .github/scripts/test_egg_texts.py        (exit 0 = agree)
"""
import json
import pathlib
import re
import sys

ISLES = pathlib.Path(__file__).resolve().parents[2] / "isles"
DEAD_ON_LEGACY = ("SERVER_PASSWORD", "STARTING_TIME", "DYNAMIC_TIME", "DAY_LENGTH")
EMPTY = ("empty", "blank")
checked = fails = 0


def check(ok, what):
    global checked, fails
    checked += 1
    fails += not ok
    if not ok:
        print("  [FAIL] %s" % what)


def named_defaults(text):
    """Every value a text calls the default, as a list of alternatives ('Empty/0' = ['', '0'])."""
    for sentence in re.split(r"\.\s+", text):
        m = re.match(r"([\w/]{1,20}) = ", sentence)
        if m and "(default)" in sentence:
            yield ["" if a.lower() in EMPTY else a for a in m.group(1).split("/")]
        for m in re.finditer(r"\bdefault (\d[\w.]*)", sentence, re.I):
            yield [m.group(1).rstrip(".")]


eggs = sorted(ISLES.glob("*/egg*.json"))
default = {}
for path in eggs:
    for v in json.loads(path.read_text(encoding="utf-8"))["variables"]:
        env, text = v["env_variable"], v["description"]
        default[path.parent.name, env] = v["default_value"]
        for says in named_defaults(text):
            check(v["default_value"] in says, "%s %s: the text calls %s the default, it is %r" % (path.name, env, says, v["default_value"]))
        if path.parent.name.startswith("legacy") and env in DEAD_ON_LEGACY:
            check(text.startswith("Does nothing"), "%s %s does not say that it does nothing: %s" % (path.name, env, text[:90]))
            check("source of truth" not in text, "%s %s sends the owner to the panel for it" % (path.name, env))

readme = (ISLES / "evrima-windows-feathers" / "README.md").read_text(encoding="utf-8")
m = re.search(r"## Comm-ban DLL lane.*?default \*\*(.+?)\*\*", readme, re.S)
value = default["evrima-windows-feathers", "PRIMAL_COMMBAN"]
check(m and m.group(1).startswith("`%s` = " % value if value else "empty = "), "README: the comm-ban default reads %r, it is %r" % (m and m.group(1), value))

print("egg texts: %d eggs, %d checks, %d wrong" % (len(eggs), checked, fails))
sys.exit(1 if fails or len(eggs) < 5 or checked < 12 else 0)
