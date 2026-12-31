#!/bin/sh
# Makes the two archives of a release in dist/.
set -e
cd "$(dirname "$0")"
rm -rf dist && mkdir -p dist/w/garland dist/u/garland
cp windows/garland.cmd windows/garland.ps1 LICENSE dist/w/garland/
cp unix/garland unix/garland.py LICENSE dist/u/garland/
chmod +x dist/u/garland/garland
python3 - <<'PY'
import tarfile, zipfile
from pathlib import Path
with zipfile.ZipFile("dist/garland-windows.zip", "w", zipfile.ZIP_DEFLATED) as z:
    for f in sorted(Path("dist/w/garland").iterdir()):
        z.write(f, "garland/" + f.name)
def plain(t):
    t.uid = t.gid = 0
    t.uname = t.gname = ""
    return t
with tarfile.open("dist/garland-linux-macos.tar.gz", "w:gz") as t:
    t.add("dist/u/garland", "garland", filter=plain)
PY
rm -rf dist/w dist/u
ls -l dist
