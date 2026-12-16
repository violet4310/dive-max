"""Install the optional Apple Silicon text selector in this project only."""

import argparse
import hashlib
import json
import platform
import subprocess
import sys
import venv
from pathlib import Path

HERE = Path(__file__).resolve().parent
LOCAL = HERE.parent.parent / ".local"
PYTHON = LOCAL / "venv" / "bin" / "python"


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            sha.update(block)
    return sha.hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--verify", action="store_true", help="local integrity check only")
    check = parser.parse_args().verify
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise SystemExit("本机模型仅支持 Apple Silicon Mac")
    if not check:
        if sys.version_info[:2] != (3, 12):
            raise SystemExit("请使用 Python 3.12 运行，以匹配锁定的依赖。")
        if not PYTHON.is_file():
            venv.create(LOCAL / "venv", with_pip=True)
        subprocess.run(
            [
                str(PYTHON),
                "-I",
                "-m",
                "pip",
                "install",
                "--only-binary=:all:",
                "--disable-pip-version-check",
                "-r",
                str(HERE / "requirements.txt"),
            ],
            check=True,
        )
    for item in ("model", "encoder"):
        verify_files(item, check)
    subprocess.run(
        [str(PYTHON), "-B", "-I", "-c", "import mlx.core as mx, mlx_lm; print(mx.default_device())"],
        check=True,
    )


def verify_files(item, check):
    folder = LOCAL / item
    if not check:
        folder.mkdir(exist_ok=True)
    manifest = json.loads((HERE / (item + ".json")).read_text())
    for name, expected in manifest["files"].items():
        if Path(name).name != name:
            raise SystemExit("Invalid file name")
        path = folder / name
        if path.is_file() and digest(path) == expected:
            continue
        if check:
            raise SystemExit("缺失或损坏 " + name)
        temp = path.with_suffix(path.suffix + ".part")
        url = "https://huggingface.co/{model}/resolve/{revision}/".format(**manifest) + name
        subprocess.run(
            [
                "/usr/bin/curl",
                "--fail",
                "--proto",
                "=https",
                "--proto-redir",
                "=https",
                "--location",
                "--retry",
                "2",
                "--connect-timeout",
                "15",
                "--max-time",
                "1500",
                "-o",
                str(temp),
                url,
            ],
            check=True,
        )
        if digest(temp) != expected:
            raise SystemExit("校验失败 " + name)
        temp.replace(path)
    print("OK", manifest["model"], len(manifest["files"]), "SHA-256")


if __name__ == "__main__":
    main()
