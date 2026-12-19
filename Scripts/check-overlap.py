"""Replay a delayed endpoint on loopback, without a microphone or API key.

The timing fixture in check-live.py is pinned to published measurements.
This test has independent audio events and must not change that fixture.
"""

import base64
import json
import struct
import subprocess
import threading
from hashlib import sha1
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

finished = threading.Event()


class Correction(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):
        assert self.path.startswith("/revised?") and self.client_address[0] == "127.0.0.1"
        assert not self.headers.get("Authorization") and not self.headers.get("x-goog-api-key")
        self.close_connection = True
        self.connection.settimeout(10)
        key = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        self.send_response(101, "Switching Protocols")
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", base64.b64encode(sha1(key.encode()).digest()).decode())
        self.end_headers()
        hello = self.packet()
        assert hello["type"] == "session.create"
        self.send({"type": "session.created"})
        self.late_transcript()
        finished.set()

    def packet(self):
        data = bytearray()
        while True:
            header = self.rfile.read(2)
            if len(header) != 2 or header[0] & 15 == 8:
                raise EOFError
            length = header[1] & 127
            if length >= 126:
                length = int.from_bytes(self.rfile.read(2 if length == 126 else 8), "big")
            assert length <= 2_000_000 and header[1] & 128
            mask = self.rfile.read(4)
            data.extend(x ^ mask[i % 4] for i, x in enumerate(self.rfile.read(length)))
            if header[0] & 128:
                return json.loads(data)

    def send(self, value):
        body = json.dumps(value, ensure_ascii=False).encode()
        size = bytes([len(body)]) if len(body) < 126 else b"\x7e" + struct.pack("!H", len(body))
        self.wfile.write(b"\x81" + size + body)

    def late_transcript(self):
        # Wait until both bursts have reached the server. A stale endpoint
        # can now arrive while the microphone is quiet again.
        asr = "conversation.item.input_audio_transcription."
        sent = 0
        replacement = False
        stale = {"type": "response.output_audio.delta", "response_id": "oldAudio",
                 "delta": base64.b64encode(bytes([9]) * 640).decode()}
        while True:
            item = self.packet()
            if item["type"] == "session.close":
                break
            if item["type"] == "speech_text_buffer.replacement.append":
                assert item["text"] == "已收到新问题"
                replacement = True
            if item["type"] == "speech_text_buffer.replacement.commit":
                assert replacement
                self.send(stale)
                self.send(dict(stale, response_id=""))
                self.send(dict(stale, response_id="late"))
                self.send({"type": "response.output_audio.started", "response_id": "fresh"})
                self.send(dict(stale, response_id="fresh", delta=base64.b64encode(bytes([7]) * 640).decode()))
                self.send({"type": "response.output_audio.done", "response_id": "fresh"})
            if item["type"] != "input_audio_buffer.append":
                continue
            pcm = base64.b64decode(item["audio"])
            assert len(pcm) == 640
            sent += 1
            assert any(pcm) == (sent <= 12 or 37 <= sent <= 48)
            if sent == 8:
                self.send({"type": asr + "started", "item_id": "initial"})
                self.send({"type": asr + "delta", "item_id": "initial", "delta": "旧请求"})
            if sent == 69:
                self.send({"type": "response.output_audio.started", "response_id": "oldAudio"})
                self.send({"type": "response.output_text.delta", "response_id": "oldAudio", "delta": "过时的回答"})
                self.send(stale)
                self.send({"type": asr + "completed", "item_id": "initial", "transcript": "旧请求"})
                self.send({"type": asr + "started", "item_id": "revised"})
                self.send({"type": asr + "delta", "item_id": "revised", "delta": "现在是什么画面？"})
                self.send({"type": asr + "completed", "item_id": "revised", "transcript": "现在是什么画面？"})
                self.send({"type": "response.function_call_arguments.done",
                           "items": [{"call_id": "newSummary", "name": "task_status", "arguments": "{}"}]})
        assert sent == 78 and replacement


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Correction) as server:
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            exe = Path(__file__).resolve().parents[1] / ".build/debug/DiveMax"
            subprocess.run([exe, "--duplex-check", "--pending-correction", str(server.server_port)],
                           check=True, timeout=15)
            if not finished.wait(2):
                raise RuntimeError("Incomplete loopback conversation")
        finally:
            server.shutdown()
