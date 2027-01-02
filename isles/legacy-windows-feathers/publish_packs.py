#!/usr/bin/env python3
"""Publish a new version of the LegacyPlus packs (made by supersolarve) for the Legacy servers and the players' installer.

  python -X utf8 publish_packs.py --version r1 --from <folder with the .pak files>                                look only
  python -X utf8 publish_packs.py --version r1 --from <folder> go --write-production --target infra:r2        upload

Writes to the bucket primal-legacy-mods, the list last, so it never names a file that is not up:
  legacyplus/<name>-<sha256, 16 letters>.pak     never over another file
  legacyplus/<version>.json                      this version, kept for the way back
  legacyplus/latest.json                         what start-legacy.ps1 reads at every start of a server with a pack on
Server and player must have the same files: build the installer from the same version (primal-voice-launcher legacy-skins/).
The way back: `--version <old> --again go ...` puts an older <version>.json back as latest.json.
"""
import hashlib, json, pathlib, re, sys, time, urllib.error, urllib.parse, urllib.request

sys.path.insert(0, r"C:\CodingC\PrimalEverything\scripts")
import _guard  # noqa: E402  (takes its own words out of sys.argv, so "go" is ours)

PUB, BUCKET, DIR = "https://pub-fb6fdcc2ce914775ba41c9813f80dc10.r2.dev/", "primal-legacy-mods", "legacyplus/"
HERE = pathlib.Path(__file__).parent


def packs_of(text: str) -> dict[str, list[str]]:
    """{switch: [pak names]} as start-legacy.ps1 has them: a list with other names is refused there."""
    block = text[text.index("$DINO_PACKS = [ordered]@{"):text.index("function Mod-Files(")]
    found = {k: re.findall(r"'([^']+)'", names) for k, names in re.findall(r"'(\w+)' = @\{ paks = @\(([^)]*)\)", block)}
    if not found or not all(found.values()):
        sys.exit("REFUSED: no packs found in start-legacy.ps1")
    return found


def manifest_of(version: str, folder: pathlib.Path, packs: dict[str, list[str]]) -> tuple[dict, dict[str, bytes]]:
    files, out = {}, {}
    for key, names in packs.items():
        out[key] = []
        for n in names:
            data = (folder / f"{n}.pak").read_bytes(); sha = hashlib.sha256(data).hexdigest()
            if data.rfind(bytes.fromhex("e1126f5a")) < len(data) - 1024:
                sys.exit(f"REFUSED: {n}.pak does not end like a pak")
            obj = f"{DIR}{n}-{sha[:16]}.pak"; files[obj] = data
            out[key].append({"name": n, "url": PUB + obj, "sha256": sha, "size": len(data)})
    return {"version": version, "made_by": "supersolarve", "packs": out}, files


def get(key: str) -> tuple[int, bytes]:
    q = urllib.request.Request(f"{PUB}{key}?t={time.time():.0f}", headers={"user-agent": "primal-legacy-publish/1", "cache-control": "no-cache"})
    try:
        with urllib.request.urlopen(q, timeout=180) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, b""


def put(key: str, data: bytes, kind: str) -> None:
    url = f"https://api.cloudflare.com/client/v4/accounts/{_guard.safe('CLOUDFLARE_ACCOUNT_ID')}/r2/buckets/{BUCKET}/objects/{urllib.parse.quote(key, safe='')}"
    st, text = _guard.send("CLOUDFLARE_API_TOKEN", "PUT", url, body=data, headers={"content-type": kind}, timeout=300)
    back = get(key)
    if st not in (200, 201) or back != (200, data):
        sys.exit(f"FAILED: {key}: upload answered {st}, read back {back[0]} with {len(back[1])} bytes")
    print("up, read back the same:", key, len(data))


def main() -> None:
    a = sys.argv[1:]; arg = lambda n: a[a.index(n) + 1] if n in a else ""
    version, go = arg("--version"), "go" in a
    if not re.fullmatch(r"r\d+", version):
        sys.exit(__doc__)
    if "--again" in a:
        st, old = get(f"{DIR}{version}.json")
        if st != 200: sys.exit(f"REFUSED: {version} was never published ({st})")
        print(json.loads(old)["version"], "goes back to latest.json" if go else "could go back (look only)")
        if go: put(f"{DIR}latest.json", old, "application/json")
        return
    m, files = manifest_of(version, pathlib.Path(arg("--from")), packs_of((HERE / "start-legacy.ps1").read_text(encoding="utf-8")))
    text = (json.dumps(m, indent=1) + "\n").encode(); print(text.decode())
    if get(f"{DIR}{version}.json")[0] != 404: sys.exit(f"REFUSED: {version} is up already: raise the version")
    todo = {}
    for key, data in files.items():
        st, live = get(key)
        if st == 200 and live != data or st not in (200, 404): sys.exit(f"REFUSED: {key} answers {st} with other bytes")
        if st == 404: todo[key] = data
    print(len(todo), "of", len(files), "files to upload")
    if not go: print("look only, nothing uploaded"); return
    for key, data in todo.items(): put(key, data, "application/octet-stream")
    put(f"{DIR}{version}.json", text, "application/json"); put(f"{DIR}latest.json", text, "application/json")
    print(f"PUBLISHED {version}: servers with a pack on take it at their next start")


if __name__ == "__main__":
    main()
