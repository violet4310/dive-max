#!/usr/bin/env python3
"""Fetch the pinned comparison client only, without installing Electron."""

import json
import subprocess
from hashlib import sha1
from pathlib import Path
from urllib.request import urlopen

root = Path(__file__).resolve().parents[1]
reference = root / "Research/Opensky"
manifest = json.loads((reference / "adapter.json").read_text())
base = root / ".build/opensky"
(base / "app").mkdir(parents=True, exist_ok=True)
(base / "LICENSE").write_bytes((reference / "LICENSE").read_bytes())

for filename, digest in manifest["blobs"].items():
    dest = base / "app" / filename
    if not dest.is_file():
        url = (
            "https://raw.githubusercontent.com/saadkamal/opensky/" + manifest["sha"] + "/app/" + filename
        )
        with urlopen(url, timeout=20) as response:
            content = response.read(250_000)
    else:
        content = dest.read_bytes()
    if sha1(f"blob {len(content)}\0".encode() + content).hexdigest() != digest:
        raise SystemExit("Unexpected contents of " + filename)
    if not dest.is_file():
        dest.write_bytes(content)

integrity = (
    "sha512-k8Zc7HsqpROHbKpQHKLrwhmxCjtQjinQaM0+9KTmMvwl+kKvLKS3DZWvJYcBVcc1bRX0lo9T0zgVwmmclQ9V7g=="
)
package = {"name": "dive-visual-comparison", "private": True, "dependencies": {"ws": "8.23.2"}}
lock = {
    "lockfileVersion": 3,
    "packages": {
        "": package,
        "node_modules/ws": {
            "version": "8.23.2",
            "resolved": "https://registry.npmjs.org/ws/-/ws-8.23.2.tgz",
            "integrity": integrity,
        },
    },
}
(base / "package.json").write_text(json.dumps(package))
(base / "package-lock.json").write_text(json.dumps(lock))
subprocess.run(
    ["npm", "ci", "--prefix", str(base), "--no-fund", "--no-audit", "--ignore-scripts"],
    cwd=base,
    check=True,
)
print("Ready · Opensky", manifest["sha"])
