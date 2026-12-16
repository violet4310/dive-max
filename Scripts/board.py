"""Host a single paired, off-screen WebKit task. No access to existing windows."""

import json
import shutil
import subprocess
from base64 import b64encode
from hashlib import sha256
from pathlib import Path
from uuid import uuid4

GOAL = (
    "First click 起跑. Once the buttons appear, click the option for travel by bicycle. Do nothing else."
)
ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / ".build"


class Board:
    def __init__(self, layout, client):
        self.client = client
        self.layout = layout
        self.id = str(uuid4())
        self.folder = BASE / ("board-" + self.id)
        self.folder.mkdir(mode=0o700)
        self.sent = []

    def valid(self, messages, step):
        # Check both the exact current JPEG and all supplied button data.
        step = int((self.folder / "1.jpg").is_file())
        img = self.folder / f"{step}.jpg"
        hint = self.folder / f"{step}.json"
        if not img.is_file() or not hint.is_file() or step not in (0, 1):
            return False
        raw = img.read_bytes()
        if not raw.startswith(b"\xff\xd8") or not 5000 < len(raw) < 200000:
            return False
        if messages[-1]["role"] != "user" or GOAL not in json.dumps(messages, ensure_ascii=False):
            return False
        parts = messages[-1]["content"]
        observations = json.loads(hint.read_text())["observations"]
        payload = json.loads(parts[-2]["text"])
        if not observations or payload.get("observations") != observations:
            return False
        url = "data:image/jpeg;base64," + b64encode(raw).decode()
        if parts[-1]["image_url"]["url"] != url or json.dumps(messages).count("data:image/jpeg;") != 1:
            return False
        self.sent.append(sha256(raw).hexdigest())
        return True

    def mock(self, step):
        controls = json.loads((self.folder / f"{step}.json").read_text())["observations"]
        chosen = next(c for c in controls if c["name"] == ("起跑" if step == 0 else "骑行"))
        if self.client == "dive":
            msg = json.dumps({"op": "click", "value": chosen["id"]}) + "\n"
            row = json.dumps({"choices": [{"index": 0, "delta": {"content": msg}}]})
            return "text/event-stream", ("data: " + row + "\n\ndata: [DONE]\n\n").encode()
        x, y = chosen["pos"]
        actions = [{"action": "move", "x": x, "y": y}, {"action": "click"}]
        if step == 0:
            actions.append({"action": "wait"})
        args = json.dumps({"steps": actions})
        tool = {
            "id": f"test-{step}",
            "type": "function",
            "function": {"name": "desktop", "arguments": args},
        }
        message = {"role": "assistant", "content": "", "tool_calls": [tool]}
        return "application/json", json.dumps({"choices": [{"message": message}]}).encode()

    def execute(self, env, result):
        env.update(DIVE_LAYOUT=self.layout, DIVE_RUN=self.id, DIVE_CLIENT=self.client)
        cmd = [BASE / "debug/DiveMax", "--board-trial"]
        if self.client == "dive":
            subprocess.run(cmd, env=env, check=True, timeout=65)
        else:
            script = ROOT / "Scripts/opensky-web.cjs"
            args = [
                shutil.which("node"),
                "--permission",
                "--allow-fs-read=" + str(BASE / "opensky"),
                "--allow-fs-read=" + str(script),
                script,
            ]
            with subprocess.Popen(cmd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as app:
                try:
                    with subprocess.Popen(
                        args, env=env, stdin=app.stdout, stdout=app.stdin, stderr=subprocess.PIPE
                    ) as node:
                        app.stdout.close()
                        app.stdin.close()
                        try:
                            node.wait(timeout=65)
                            traces = []
                            for line in node.stderr.read().decode().splitlines():
                                if line.startswith("["):
                                    row = json.loads(line)
                                    if isinstance(row, list) and all(
                                        isinstance(tag, str)
                                        and tag.replace("_", "").isalpha()
                                        and len(tag) < 32
                                        for tag in row
                                    ):
                                        traces.append(row)
                            result["trace"] = traces
                        finally:
                            if node.poll() is None:
                                node.kill()
                    code = app.wait(timeout=8)
                    if code:
                        raise RuntimeError(f"WebKit exited {code}")
                finally:
                    if app.poll() is None:
                        app.kill()
        receipt = json.loads((self.folder / "receipt.json").read_text())
        if receipt["client"] != self.client or not receipt["foreground"]:
            raise SystemExit("Mismatched window or client")
        if not all(f in receipt["frames"] for f in self.sent):
            raise SystemExit("Frame mismatch")
        result.update(receipt)
        result["seen"] = [receipt["frames"].index(digest) for digest in self.sent]
        result["ok"] = (
            len(self.sent) >= 1
            and len(receipt["clicks"]) == 2
            and receipt["score"].get("outcome") == "ok"
            and receipt["score"]["id"] == 2
        )
