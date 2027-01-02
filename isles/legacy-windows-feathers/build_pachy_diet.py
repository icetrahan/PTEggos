#!/usr/bin/env python3
"""Builds TheIsle-WindowsServer_zPachyBoneBreak_DietHerbieGrouping.pak from the PachyBoneBreak pak of our library.

    python -I build_pachy_diet.py <mods dir> <UAssetGUI.exe> <UnrealPak.exe> <dir with pakread.py + adiff.py> <out dir>

The library's PachyBoneBreak was made for Universal grouping: it stores the group of the carnivores (Tyrannosaurus).
On a Diet or Herbivore server every other herbivore stores Therizino. This build changes that one value in the two
Pachycephalosaurus files and nothing else, then reads the finished pak back and refuses any other difference.
It also checks the claim the start script rests on for AnkyBonebreak: beside the Diet or Herbie pak that add-on
changes nothing but the group, so there it is left out.

UAssetGUI 1.1.0 and Unreal Engine 4.25's own UnrealPak; pakread.py and adiff.py are in primal-everything-meta,
docs/audits/2026-10-23_legacy-mods-teardown/tools.
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys

MODS, GUI, UNREALPAK, TOOLS, OUT = (os.path.abspath(a) for a in sys.argv[1:6])
sys.path.insert(0, TOOLS)
import adiff      # noqa: E402
import pakread    # noqa: E402

NAME = "TheIsle-WindowsServer_zPachyBoneBreak_DietHerbieGrouping"
DINOS = "TheIsle/Content/Blueprints/Characters/Dinosaurs"
SURV = DINOS + "/Survival"
CARNIVORE, HERBIVORE = "EDinosaurSpecies::Tyrannosaurus", "EDinosaurSpecies::Therizino"
WORK = os.path.join(OUT, "work")


def run(*a):
    p = subprocess.run(list(a), capture_output=True, text=True, errors="replace")
    if p.returncode:
        raise SystemExit("%s failed: %s" % (os.path.basename(a[0]), (p.stdout + p.stderr)[-400:]))


def files(pak):
    info, b = pakread.read(pak)
    mount = info["mount"].replace("../../../", "")
    return {(mount + f["name"]).replace("//", "/"): pakread.data(b, f, info["version"]) for f in info["files"]}


def library(folder, base):
    return files(os.path.join(MODS, folder, "TheIsle-WindowsServer_%s.pak" % base))


def tojson(tag, path, pak):
    """One Blueprint of a pak as JSON; returns the JSON's path."""
    d = os.path.join(WORK, tag)
    os.makedirs(d, exist_ok=True)
    base = os.path.join(d, os.path.basename(path))
    for e in (".uasset", ".uexp"):
        with open(base + e, "wb") as fh:
            fh.write(pak[path + e])
    run(GUI, "tojson", base + ".uasset", base + ".json", "VER_UE4_25")
    return base + ".json"


def only_group(lines, old, new):
    return len(lines) == 1 and ".Data[DinosaurSpecies].Value: %r -> %r" % (old, new) in lines[0]


def main():
    shutil.rmtree(WORK, ignore_errors=True)
    os.makedirs(WORK)
    pachy = library("PachyBoneBreak", "zPachyBoneBreak")
    stage, built = os.path.join(WORK, "stage"), {}
    os.makedirs(stage)
    for name in ("BP_Pachy_Adult_S", "BP_Pachy_Juvenile_S"):
        src = tojson("pachy", "%s/%s" % (SURV, name), pachy)
        with open(src, encoding="utf-8") as fh:
            j = json.load(fh)
        if json.dumps(j).count(CARNIVORE) != 2 or HERBIVORE in j["NameMap"]:   # the name table and the value
            raise SystemExit("%s: the group is not stored where this build expects it" % name)
        j["NameMap"][j["NameMap"].index(CARNIVORE)] = HERBIVORE
        cdo = next(e for e in j["Exports"] if e["ObjectName"] == "Default__%s_C" % name)
        next(p for p in cdo["Data"] if p["Name"] == "DinosaurSpecies")["Value"] = HERBIVORE
        edit = os.path.join(WORK, name + ".edit.json")
        with open(edit, "w", encoding="utf-8") as fh:
            json.dump(j, fh, indent=2)
        run(GUI, "fromjson", edit, os.path.join(stage, name + ".uasset"))
        built[name] = src
    flist = os.path.join(WORK, "filelist.txt")
    with open(flist, "w", encoding="ascii", newline="") as fh:
        fh.write('"%s\\*.*" "..\\..\\..\\%s\\*.*"\r\n' % (stage, SURV.replace("/", "\\")))
    pak = os.path.join(OUT, NAME + ".pak")
    run(UNREALPAK, pak, "-create=" + flist, "-compress")

    back, bad = files(pak), []
    want = sorted("%s/%s%s" % (SURV, n, e) for n in built for e in (".uasset", ".uexp"))
    if sorted(back) != want:
        bad.append("files in the pak: %s" % sorted(back))
    for name, src in built.items():
        lines = adiff.diff(src, tojson("back", "%s/%s" % (SURV, name), back))
        print("%s, library -> new: %s" % (name, lines))
        if not only_group(lines, CARNIVORE, HERBIVORE):
            bad.append("%s: more than the group changed" % name)
    anky = library("AnkyBonebreak", "zzAnkyBonebreak")
    for folder, base in (("DietGrouping", "zDietGrouping"), ("HerbieGrouping", "zHerbieGrouping")):
        group = library(folder, base)
        for name in ("BP_Anky", "BP_Anky_Juv"):
            p = "%s/%s" % (DINOS, name)
            lines = adiff.diff(tojson(base, p, group), tojson("anky", p, anky))
            print("%s, %s -> AnkyBonebreak: %s" % (name, base, lines))
            if not only_group(lines, HERBIVORE, CARNIVORE):
                bad.append("%s beside %s: AnkyBonebreak changes more than the group" % (name, base))
        for name in ("BP_Pachy_Adult_S", "BP_Pachy_Juvenile_S", "BP_Pachy_Hatchling_S"):
            j = json.load(open(tojson(base, "%s/%s" % (SURV, name), group), encoding="utf-8"))
            if HERBIVORE not in j["NameMap"]:
                bad.append("%s in %s is not in the herbivore group" % (name, base))
    with open(pak, "rb") as fh:
        b = fh.read()
    print("%s.pak %d bytes sha256 %s" % (NAME, len(b), hashlib.sha256(b).hexdigest()))
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "start-legacy.ps1"), encoding="utf-8") as fh:
        if "$pbSha = '%s'" % hashlib.sha256(b).hexdigest() not in fh.read():
            bad.append("start-legacy.ps1 names another sha256")
    for x in bad:
        print("REFUSED: " + x)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
