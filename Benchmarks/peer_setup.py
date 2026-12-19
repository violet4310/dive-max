"""Prepare only the two pinned open-source planner adapters. No app or weights."""
from hashlib import sha256
import http.client
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import quote

BASE = Path(__file__).resolve().parent
STAGE = BASE.parent / ".build" / "peers"
SPEC = json.loads((BASE / "peers.json").read_text())


def matches(path, digest):
    return path.is_file() and not path.is_symlink() and sha256(path.read_bytes()).hexdigest()==digest


def check():
    for name, cfg in SPEC.items():
        folder = STAGE / name if name != "ws" else STAGE / "opensky/node_modules/ws"
        for path, digest in (cfg if name=="ws" else cfg["files"]).items():
            target = folder/path
            if not matches(target, digest) or target.resolve()!=target:
                raise SystemExit("Missing or changed source: "+name+"/"+path)
    for file in ["httpx/__init__.py","PIL/__init__.py"]:
        if not (STAGE / "packages" / file).is_file():
            raise SystemExit("Install the pinned HTTP and image codecs first.")


def prepare():
    STAGE.mkdir(parents=True,exist_ok=True)
    for name, repository in [("freefall","walidboulanouar/freefall"),("opensky","saadkamal/opensky")]:
        cfg = SPEC[name]
        if cfg["repository"]!=repository or not re.fullmatch("[a-f0-9]{40}",cfg["commit"]):
            raise ValueError("Invalid repository pin")
        connection = http.client.HTTPSConnection("raw.githubusercontent.com",timeout=15)
        try:
            for path,digest in cfg["files"].items():
                out=STAGE/name/path
                if not re.fullmatch("[a-zA-Z0-9_./-]+", path) or not out.resolve().is_relative_to((STAGE/name).resolve()):
                    raise ValueError("Invalid source path")
                if matches(out,digest):
                    continue
                connection.request("GET", f"/{repository}/{cfg['commit']}/{quote(path)}")
                result = connection.getresponse()
                content = result.read(3_000_000)
                if result.status!=200 or sha256(content).hexdigest()!=digest:
                    raise ValueError("Source verification failed for "+path)
                out.parent.mkdir(parents=True,exist_ok=True)
                with out.open("xb") as dest:
                    dest.write(content)
        finally:
            connection.close()
    socket_module = STAGE/"opensky/node_modules/ws"
    if not socket_module.exists():
        with tempfile.TemporaryDirectory(dir=STAGE) as temp:
            subprocess.run(["npm","install","--prefix",temp,"--no-fund","--no-audit","--ignore-scripts",
                            "--omit=optional","ws@8.23.2"],check=True)
            socket_module.parent.mkdir(parents=True,exist_ok=True)
            shutil.copytree(Path(temp)/"node_modules/ws",socket_module)
    if not (STAGE/"packages").exists():
        subprocess.run(["python3.12","-I","-m","pip","--isolated","install","--only-binary=:all:",
                        "--target",str(STAGE/"packages"),"httpx==0.29.0","pillow==13.0.0"],check=True)


if __name__ == "__main__":
    if sys.argv[1:]==["--prepare"]:
        prepare()
    elif sys.argv[1:]:
        raise SystemExit("Use --prepare to download adapters, or no arguments to verify only.")
    check()
    print("OK · two pinned adapters")
