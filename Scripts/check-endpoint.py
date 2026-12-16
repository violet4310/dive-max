"""Loopback contract. No key, public connection, or user window is used."""

import json
import subprocess
import threading
import time
from base64 import b64decode
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

stages = []
runs = {"batch": [], "plain": [], "stale": [], "cancel": []}
first_recheck = threading.Event()
stream_ended = threading.Event()


class Planner(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def respond(self, action):
        body = json.dumps({"choices": [{"message": {"content": json.dumps(action)}}]}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)

    def event(self, value, finish=False):
        choice = {"index": 0, "delta": {"content": value}, "finish_reason": "stop" if finish else None}
        content = json.dumps({"choices": [choice]}, ensure_ascii=False).encode()
        for fragment in (b"data: ", content[:18], content[18:], b"\r\n\r\n"):
            self.wfile.write(fragment)
        self.wfile.flush()

    def process(self):
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/unexpected")
            self.end_headers()
            stages.append("redirect")
            return
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert request["model"] == "local-test" and not self.headers.get("Authorization")
        parts = request["messages"][1]["content"]
        if self.path == "/v1/chat/completions":
            payload, image = parts
            context = json.loads(payload["text"])
            assert b64decode(image["image_url"]["url"].split(",")[1]).startswith(b"\xff\xd8")
            selected = next(n["name"] for n in context["observations"] if n["state"] == "selected")
            stages.append(selected)
            self.respond(
                {"op": "click", "value": "#2"}
                if len(stages) == 1
                else {"op": "done", "value": "以状态为准"}
            )
            return
        mode = self.path[1:]
        assert request["stream"] == (mode != "plain")
        nodes = json.loads(parts)["observations"]
        state = {item["name"]: item["state"] for item in nodes}
        runs[mode].append((state["海岸"], state["月亮"]))
        if state["海岸"] == "selected":
            if mode == "batch":
                assert not stream_ended.is_set(), "the client waited for [DONE]"
                first_recheck.set()
            if mode == "plain" and state["月亮"] == "on":
                self.respond({"op": "click", "value": "#5"})
                return
            self.respond({"op": "done", "value": "已观察"})
            return
        time.sleep(0.025)
        if mode == "plain":
            time.sleep(0.750)
            self.respond({"op": "click", "value": "#2"})
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.end_headers()
        self.wfile.write(b": heartbeat\r\n\r\n")
        self.event('{"op":"cl')
        if mode == "cancel":
            time.sleep(0.350)
        self.event('ick","value":"#2"}\n')
        time.sleep(0.012)
        # #2's state just changed. An old suggestion referencing it must expire.
        self.event(json.dumps({"op": "click", "value": "#2" if mode == "stale" else "#5"}) + "\n")
        if mode == "batch":
            first_recheck.wait(timeout=0.750)
            stream_ended.set()
        self.event("", finish=True)
        self.wfile.write(b"data: [DONE]\n\n")

    def do_POST(self):
        try:
            self.process()
        except (BrokenPipeError, ConnectionResetError):
            pass


with ThreadingHTTPServer(("127.0.0.1", 0), Planner) as server:
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        exe = Path(__file__).resolve().parents[1] / ".build/debug/DiveMax"
        subprocess.run([exe, "--endpoint-check", str(server.server_port)], check=True, timeout=40)
        assert stages == ["雪山", "海岸", "redirect"], stages
        assert first_recheck.is_set()
        assert runs["batch"] == [("", "on"), ("selected", "off")], runs
        assert runs["plain"] == [("", "on"), ("selected", "on"), ("selected", "off")], runs
        assert runs["stale"] == [("", "on"), ("selected", "on")], runs
        assert len(runs["cancel"]) == 1, runs
        print("PASS · two verified actions and re-observation before first SSE response closes")
    finally:
        server.shutdown()
