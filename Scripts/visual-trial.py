#!/usr/bin/env python3
"""One paired, text + image trial. No live model unless --cloud is supplied."""

import argparse
import base64
import hashlib
import http.client
import json
import os
import secrets
import shutil
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from board import GOAL as BOARD_GOAL
from board import Board
from geometry import overlap

ROOT = Path(__file__).resolve().parent.parent
BASE = ROOT / ".build"
UPSTREAM = BASE / "opensky"
CLI = BASE / "debug/DiveMax"
FRAME = BASE / "duel.jpg"
HOST = "router.shengsuanyun.com"
MODELS = {"gemini": "google/gemini-3.1-flash-lite", "qwen": "ali/qwen3.5-flash"}
GOAL = (
    "Display a label at the center of my screen. Set the label text to the uppercase English word "
    "immediately above the large Chinese title, between the horizontal bar and the slash. Copy that one word exactly."
)
CHART_GOAL = (
    "Highlight the single tallest bar in this chart with one tight bounding box. "
    "Cover the full height and width of that bar, excluding axis labels. No text or other actions."
)
MANIFEST = json.loads((ROOT / "Research/Opensky/adapter.json").read_text())


def checked(path, expected):
    b = path.read_bytes()
    digest = hashlib.sha1(f"blob {len(b)}\0".encode() + b).hexdigest()
    if digest != expected:
        raise SystemExit("Unexpected upstream file: " + path.name)


def key():
    value = os.getenv("SSY_API_KEY", "").strip()
    if not value or len(value) > 2048 or not value.isascii() or not value.isprintable() or " " in value:
        raise SystemExit("Missing or invalid service key")
    return value


def mock(name, target, both_stream=False):
    if name == "dive":
        if isinstance(target, dict):
            x, y, w, h = (target[k] for k in "xywh")
            msg = f"{x},{y},{x + w},{y + h}"
        else:
            msg = json.dumps({"op": "label", "value": target}) + "\n"
        chunk = json.dumps({"choices": [{"index": 0, "delta": {"content": msg}}]})
        return "text/event-stream", ("data: " + chunk + "\n\ndata: [DONE]\n\n").encode()
    act = (
        dict(action="box", **target)
        if isinstance(target, dict)
        else {"action": "label", "text": target, "x": 500, "y": 500}
    )
    args = json.dumps({"steps": [act]})
    if both_stream:
        # Force the unmodified streaming decoder to join two tool deltas.
        first = {
            "index": 0,
            "id": "mock",
            "type": "function",
            "function": {"name": "desktop", "arguments": args[:11]},
        }
        last = {"index": 0, "function": {"arguments": args[11:]}}

        def chunk(delta, reason=None):
            choice = {"index": 0, "delta": delta, "finish_reason": reason}
            return "data: " + json.dumps({"choices": [choice]}) + "\n\n"

        sse = chunk({"tool_calls": [first]}) + chunk({"tool_calls": [last]})
        return "text/event-stream", (sse + chunk({}, "tool_calls") + "data: [DONE]\n\n").encode()
    message = {
        "role": "assistant",
        "content": "",
        "tool_calls": [
            {"id": "mock", "type": "function", "function": {"name": "desktop", "arguments": args}}
        ],
    }
    return "application/json", json.dumps({"choices": [{"message": message}]}).encode()


def run(name, target, cloud, frame, model, board=None, *, both_stream=False):
    """A single-use, loopback-only relay keeps credentials out of both clients."""
    goal = BOARD_GOAL if board else CHART_GOAL if isinstance(target, dict) else GOAL
    token = secrets.token_hex(24)
    result = {"client": name, "calls": 0, "ok": False}

    class Gate(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            size = int(self.headers.get("Content-Length", "0"))
            if (
                self.path != "/v1/chat/completions"
                or result["calls"] >= (3 if board else 1)
                or size > 400000
                or size <= 0
                or self.headers.get("Authorization") != "Bearer " + token
            ):
                return self.send_error(403)
            payload = json.loads(self.rfile.read(size))
            context = payload["messages"]
            step = result["calls"]
            if (
                payload["model"] != model
                or token in json.dumps(payload)
                or bool(payload.get("stream")) != (name == "dive" or both_stream)
            ):
                return self.send_error(400)
            if board:
                if not board.valid(context, step):
                    result["error"] = "Unexpected visual evidence"
                    return self.send_error(400)
            else:
                text, image = context[1]["content"]
                data = "data:image/jpeg;base64," + base64.b64encode(frame).decode()
                if (
                    len(context) != 2
                    or goal not in text["text"]
                    or image["image_url"]["url"] != data
                    or (isinstance(target, str) and target in json.dumps([context[0], text]))
                ):
                    return self.send_error(400)
            result["calls"] += 1
            result["stream"] = bool(payload.get("stream"))
            # Same inference settings and a fresh TLS connection on both sides.
            payload.update(temperature=0, max_tokens=420)
            if model == MODELS["qwen"]:
                payload.update(enable_thinking=False)
            upstream = None
            try:
                if cloud:
                    upstream = http.client.HTTPSConnection(HOST, timeout=35)
                    request = json.dumps(payload, ensure_ascii=False).encode()
                    headers = {"Content-Type": "application/json", "Authorization": "Bearer " + key()}
                    start = time.monotonic()
                    upstream.request("POST", "/api/v1/chat/completions", body=request, headers=headers)
                    response = upstream.getresponse()
                    timing = round((time.monotonic() - start) * 1000)
                    if board:
                        result.setdefault("headersMS", []).append(timing)
                    else:
                        result["headersMS"] = timing
                    if response.status != 200:
                        result["error"] = "HTTP " + str(response.status)
                        return self.send_error(502)
                    content = response.getheader("Content-Type", "application/json")
                else:
                    content, body = board.mock(step) if board else mock(name, target, both_stream)
                if both_stream:
                    result["sse"] = content.partition(";")[0].strip().lower() == "text/event-stream"
                    if not result["sse"]:
                        result["error"] = "Expected SSE response"
                        return self.send_error(502)
                self.send_response(200)
                self.send_header("Content-Type", content)
                self.send_header("Connection", "close")
                self.end_headers()
                if cloud:
                    total = 0
                    while total < 524288:
                        chunk = response.read1(8192)
                        if not chunk:
                            break
                        if both_stream:
                            # Reads are transport chunks, never a token or event count.
                            if total == 0:
                                result["firstBodyMS"] = round((time.monotonic() - start) * 1000)
                            result["bodyReads"] = result.get("bodyReads", 0) + 1
                        total += len(chunk)
                        self.wfile.write(chunk)
                else:
                    self.wfile.write(body)
            except (ConnectionResetError, BrokenPipeError):
                pass
            except (OSError, http.client.HTTPException, ValueError) as e:
                result["error"] = type(e).__name__
            finally:
                if upstream:
                    upstream.close()

    env = {
        "PATH": os.defpath,
        "CU_EVAL_TASK": "dive-visual-trial",
        "DIVE_LOOPBACK_TOKEN": token,
        "DIVE_GOAL": goal,
        "DIVE_MODEL": model,
        "DIVE_BOTH_STREAM": "1" if both_stream else "0",
        "LANG": "en_US.UTF-8",
    }
    with HTTPServer(("127.0.0.1", 0), Gate) as server:
        env["DIVE_TRIAL_PORT"] = str(server.server_port)
        if board:
            worker = threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True)
            worker.start()
            try:
                board.execute(env, result)
            finally:
                server.shutdown()
                worker.join()
            return result
        server.timeout = 15
        worker = threading.Thread(target=server.handle_request, daemon=True)
        worker.start()
        if name == "dive":
            cmd = [CLI, "--visual-trial"]
        else:
            script = ROOT / "Scripts/opensky-trial.cjs"
            cmd = [
                shutil.which("node"),
                "--permission",
                "--allow-fs-read=" + str(UPSTREAM),
                "--allow-fs-read=" + str(script),
                "--allow-fs-read=" + str(FRAME),
                script,
            ]
        child = subprocess.run(cmd, check=False, env=env, capture_output=True, text=True, timeout=57)
        worker.join(1)
        if child.returncode == 0 and result["calls"] == 1:
            trial = json.loads(child.stdout)
            result.update(trial)
            if isinstance(target, dict):
                result["iou"] = overlap(trial, target)
                result["ok"] = result["iou"] >= 0.60
            else:
                result["ok"] = trial.get("text") == target and trial["x"] == 500 and trial["y"] == 500
        else:
            if not cloud:
                print(child.stdout[-220:], child.stderr[-550:])
            result.setdefault("error", "No single validated overlay")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("poster", type=int, choices=[1, 2, 3])
    parser.add_argument(
        "--web", action="store_true", help="WebKit layouts 1/2/3. Up to three requests per client"
    )
    parser.add_argument("--chart", action="store_true", help="Ask both clients to bound the tallest bar")
    parser.add_argument(
        "--cloud", action="store_true", help="Paid real model calls, one per frame per client"
    )
    parser.add_argument("--reverse", action="store_true", help="Run Opensky first")
    parser.add_argument(
        "--both-stream",
        action="store_true",
        help="Use the pinned Vercel streaming client with the common relay on still images",
    )
    parser.add_argument("--model", choices=list(MODELS), default="gemini")
    args = parser.parse_args()
    os.chdir(ROOT)
    if not CLI.is_file() or not (UPSTREAM / "app/vercel.js").is_file():
        raise SystemExit(
            "Build the debug CLI and prepare the pinned reference files first. See Research/Opensky."
        )
    for path, sha in MANIFEST["blobs"].items():
        checked(UPSTREAM / "app" / path, sha)
    if args.web and args.chart:
        parser.error("Choose either --web or --chart")
    if args.both_stream and args.web:
        parser.error("--both-stream is for still images")
    if args.web:
        target = frame = None
        layout = "ABC"[args.poster - 1]
        case = {
            "layout": layout,
            "goal": BOARD_GOAL,
            "adapter": hashlib.sha256((ROOT / "Scripts/opensky-web.cjs").read_bytes()).hexdigest(),
            "web": hashlib.sha256((ROOT / "同屏竞速.html").read_bytes()).hexdigest(),
        }
    else:
        render = subprocess.run(
            [CLI, "--render-trial", *(["--chart"] if args.chart else []), str(args.poster)],
            check=True,
            capture_output=True,
            env={"PATH": os.defpath, "CU_EVAL_TASK": "dive-visual-trial"},
        )
        frame = FRAME.read_bytes()
        if not frame.startswith(b"\xff\xd8") or not (8000 < len(frame) < 200000):
            raise SystemExit("Unexpected poster data")
        target = (
            json.loads(render.stdout) if args.chart else ["ALPINE", "TIDAL", "DUNES"][args.poster - 1]
        )
        case = {"chart": args.poster, "target": target} if args.chart else {"poster": args.poster}
        case["sha256"] = hashlib.sha256(frame).hexdigest()
        if args.both_stream:
            case["gateway"] = "Vercel"
            case["adapter"] = hashlib.sha256((ROOT / "Scripts/opensky-trial.cjs").read_bytes()).hexdigest()
            case["relay"] = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
    order = ["dive", "opensky"]
    if args.reverse:
        order.reverse()
    print(
        json.dumps(
            dict(
                **case,
                model=MODELS[args.model],
                live=args.cloud,
                opensky=MANIFEST["sha"],
                dive=hashlib.sha256(CLI.read_bytes()).hexdigest(),
            )
        ),
        flush=True,
    )
    passed = True
    source = None
    for name in order:
        board = Board(layout, name) if args.web else None
        result = run(name, target, args.cloud, frame, MODELS[args.model], board, both_stream=args.both_stream)
        if board:
            if source:
                for i in range(2):
                    for ext in ["json", "jpg"]:
                        path = f"{i}.{ext}"
                        if not (source.folder / path).is_file() or not (board.folder / path).is_file():
                            continue
                        if (source.folder / path).read_bytes() != (board.folder / path).read_bytes():
                            raise SystemExit("Not comparable: WebKit rendered different inputs")
            else:
                source = board
            result["capture"] = board.folder.name
        print(json.dumps(result, ensure_ascii=False), flush=True)
        passed &= result["ok"]
    raise SystemExit(0 if passed else 1)


if __name__ == "__main__":
    main()
