#!/usr/bin/env python3
"""Build readlog.koplugin.zip and the ZenPM repository index.

Usage: python3 scripts/build.py --repo OWNER/REPO [--out dist]

Writes into --out:
  readlog.koplugin.zip                              release asset
  manifest.json                                     ZenPM repository index
  packages/koreader/readlog.koplugin/versions.json  release history

Run by .github/workflows/release.yml on every v* tag; also fine to run by hand.
"""
import argparse
import datetime
import json
import pathlib
import re
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
PLUGIN_DIR = ROOT / "readlog.koplugin"
PKG_REL = "packages/koreader/readlog.koplugin"
ASSET = "readlog.koplugin.zip"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", required=True, help="GitHub OWNER/REPO")
    ap.add_argument("--out", default=str(ROOT / "dist"))
    args = ap.parse_args()

    if not re.fullmatch(r"[\w.-]+/[\w.-]+", args.repo):
        sys.exit("--repo must look like OWNER/REPO")
    owner = args.repo.split("/")[0]

    version = (ROOT / "VERSION").read_text().strip()
    meta = (PLUGIN_DIR / "_meta.lua").read_text()
    m = re.search(r'version\s*=\s*"([^"]+)"', meta)
    if not m or m.group(1) != version:
        sys.exit(f"VERSION ({version}) and readlog.koplugin/_meta.lua ({m and m.group(1)}) must match")

    out = pathlib.Path(args.out)
    (out / PKG_REL).mkdir(parents=True, exist_ok=True)

    # Zip with a top-level readlog.koplugin/ folder, the layout KOReader needs.
    zpath = out / ASSET
    with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
        for f in sorted(PLUGIN_DIR.rglob("*")):
            if f.is_file():
                zi = zipfile.ZipInfo(f"readlog.koplugin/{f.relative_to(PLUGIN_DIR).as_posix()}",
                                     date_time=(2026, 1, 1, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = 0o644 << 16
                z.writestr(zi, f.read_bytes())
    size = zpath.stat().st_size

    tag = f"v{version}"
    url = f"https://github.com/{args.repo}/releases/download/{tag}/{ASSET}"
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    # versions.json: keep history from earlier releases, replace this tag if rebuilt.
    releases = []
    prev = ROOT / PKG_REL / "versions.json"
    if prev.exists():
        releases = [r for r in json.loads(prev.read_text()).get("releases", []) if r.get("tag_name") != tag]
        for r in releases:  # ZenPM wants numeric sizes in versions.json
            for a in r.get("assets", []):
                if "size" in a:
                    a["size"] = int(a["size"])
    releases.insert(0, {
        "tag_name": tag,
        "name": f"Read log {version}",
        "prerelease": False,
        "assets": [{"name": ASSET, "url": url, "size": size}],  # number, not string
    })
    (out / PKG_REL / "versions.json").write_text(json.dumps({"releases": releases}, indent=2) + "\n")

    manifest = {
        "schema_version": "1",
        "repo": {
            "id": "readlog-repo",
            "name": "Read log",
            "url": f"https://raw.githubusercontent.com/{args.repo}/main/",
        },
        "packages": [{
            "id": "readlog",
            "name": "Read log",
            "version": version,
            "description": "Logs start and finish dates for each book and keeps a history of rereads.",
            "author": owner,
            "category": "utility",
            "platforms": ["koreader"],
            "dependencies": [],
            "conflicts": [],
            "source": f"https://github.com/{args.repo}",
            "source_type": "release",
            "source_asset": ASSET,
            "plugin_module": "readlog",
            "assets": [{"arch": "any", "asset": ASSET, "url": url, "size": str(size)}],
            "size": str(size),
            "published_at": now,
            "updated_at": now,
            "readme_url": f"{PKG_REL}/README.md",
            "versions_url": f"{PKG_REL}/versions.json",
        }],
    }
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"built {zpath} ({size} bytes) for {tag}")


if __name__ == "__main__":
    main()
