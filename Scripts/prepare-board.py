#!/usr/bin/env python3
"""Fetch exactly three pinned TodoMVC runtime files, with no package installation."""
import hashlib
from pathlib import Path
import urllib.request

revision = "ff43b02e59dfa604386bb382034b2cd07c2bcd8a"
source = f"https://raw.githubusercontent.com/tastejs/todomvc/{revision}/examples/javascript-es6/dist/"
expected = {
    "index.html": "3f5e2a1f370e7326c9523fdbaf07a3d98ab11e5fb0dd243ff83d276559f1d87a",
    "app.css": "399c4f5ba333eabe3cd3fa4ea6c7093dc0a9440aa32ed90d71d7df485069c6c1",
    "app.bundle.js": "01b56caf970328499b1ea12a405bd4c03e27bc4bad6d6e36d49884fe75159fac",
}
folder = Path(__file__).resolve().parents[1] / ".build/todo"
folder.mkdir(exist_ok=True, parents=True)
for name, digest in expected.items():
    path = folder / name
    if path.is_symlink():
        raise SystemExit("Unexpected symlink")
    if path.exists():
        data = path.read_bytes()
    else:
        with urllib.request.urlopen(source + name, timeout=18) as response:
            data = response.read(65536)
    if hashlib.sha256(data).hexdigest() != digest:
        raise SystemExit("Unexpected upstream file " + name)
    if not path.exists():
        path.write_bytes(data)
print("Verified TodoMVC", revision)
