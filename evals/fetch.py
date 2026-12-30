"""Fetch pinned inputs and original programs. Never execute downloads here."""
import hashlib
import json
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
CACHE = ROOT / "cache"
PINS = json.loads((ROOT / "pins.json").read_text())


def verified(name):
    path = CACHE / name
    if hashlib.sha256(path.read_bytes()).hexdigest() != PINS[name][0]:
        raise ValueError("wrong SHA-256 for " + name)
    return path


def corpus():
    with zipfile.ZipFile(verified("silesia.zip")) as archive:
        for name in sorted(archive.namelist()):
            assert Path(name).name == name
            path = CACHE / name
            path.write_bytes(archive.read(name))
            yield path


if __name__ == "__main__":
    for name, (digest, url) in PINS.items():
        path = CACHE / name
        if not path.exists():
            print("fetching", name, flush=True)
            path.parent.mkdir(parents=True, exist_ok=True)
            with urllib.request.urlopen(url, timeout=120) as response:
                data = response.read()
            if hashlib.sha256(data).hexdigest() != digest:
                raise SystemExit("wrong SHA-256 for " + name)
            path.write_bytes(data)
        verified(name)
    print(len(PINS), "files verified. Inspect sources in", CACHE, "before running.")
