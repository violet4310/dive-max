"""WebSocket fixtures on loopback. Synthetic audio + poster, no credentials."""

import base64
import json
import struct
import sys
import subprocess
import threading
import time
from hashlib import sha1, sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

passed = set()
follow_tickets = []
# The optional timing mode moves the same final transcript through one
# polling period. Measure from its release, never include the test delay.
phase = None
measure = {}
if sys.argv[1:2] == ["--duplex-timing"]:
    if len(sys.argv) != 4 or sys.argv[2] not in ("debug","baseline"):
        raise SystemExit("Usage: --duplex-timing debug|baseline 0..514")
    phase = int(sys.argv[3])
    if not 0 <= phase < 515:
        raise SystemExit("Use a phase within the 515 ms sampling period")


class Live(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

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

    def call(self, ticket, call_id, op, value):
        args = {"ticket": ticket, "op": op, "value": value}
        if self.seed:
            self.send(
                {
                    "type": "response.function_call_arguments.done",
                    "items": [{"call_id": call_id, "name": "propose", "arguments": json.dumps(args)}],
                }
            )
        elif self.openai:
            self.send(
                {
                    "type": "response.function_call_arguments.done",
                    "call_id": call_id,
                    "name": "propose",
                    "arguments": json.dumps(args),
                }
            )
        else:
            self.send(
                {"toolCall": {"functionCalls": [{"id": call_id, "name": "propose", "args": args}]}}
            )

    def complete(self):
        if self.openai:
            self.send({"type": "response.done", "response": {"status": "completed"}})
        else:
            self.send({"serverContent": {"turnComplete": True}})

    def duplex(self, intro):
        # The mock emits a reply before transcription is final, then replays
        # stale events during a second turn. No real microphone or API key.
        assert intro["type"] == "session.create"
        assert [t["name"] for t in intro["session"]["tools"]] == ["task_status"]
        assert intro["extension"]["video"] == {"frame_format": "JPEG", "frame_rate": 2}
        self.send({"event":"open","payload":{}})
        self.send({"type":"session.created"})
        heard = quiet = ends = feedback = 0
        speaking = cancelled = replacement = False
        frames = []
        audio = base64.b64encode(bytes([1,0]) * 4608).decode()
        asr = "conversation.item.input_audio_transcription."
        while True:
            item = self.packet()
            kind = item["type"]
            if kind == "session.close":
                break
            if kind == "response.cancel":
                cancelled = True
                self.send({"type":"response.canceled","response_id":"first"})
            if kind == "input_image_buffer.append":
                frame = base64.b64decode(item["image"])
                assert len(frame) < 100000 and frame.startswith(bytes([255,216]))
                if phase is not None:
                    measure["changed" if frames else "initial"] = time.monotonic_ns()
                frames.append(sha256(frame).hexdigest())
            if kind == "conversation.item.create":
                if phase is not None:
                    measure["feedback"] = time.monotonic_ns()
                feedback += 1
                assert item["items"][0]["call_id"] == "feedback"
                assert "沙丘" in json.loads(item["items"][0]["content"][0]["text"])["播报文本"]
            if kind == "speech_text_buffer.replacement.append":
                assert "沙丘" in item["text"] and "错误" not in item["text"]
                replacement = True
            if kind == "speech_text_buffer.replacement.commit":
                assert replacement and feedback == 1
                self.send({"type":"response.output_audio.started","response_id":"second"})
                self.send({"type":"response.output_audio.delta","response_id":"second","delta":audio})
                self.send({"type":"response.output_text.done","response_id":"second","text":"海岸"})
                self.send({"type":"response.output_audio.done","response_id":"second"})
                continue
            if kind != "input_audio_buffer.append":
                continue
            pcm = base64.b64decode(item["audio"])
            assert 0 < len(pcm) <= 640 and len(pcm)%2 == 0
            heard += len(pcm)
            # Five additional loud blocks remained in the microphone
            # queue when editing ended. Their bytes are still private.
            if heard <= 640 * 15:
                assert not any(pcm), "microphone speech leaked during keyboard edit"
                if heard == 5 * 640:
                    self.send({"type":asr+"started","item_id":"retired"})
                    self.send({"type":asr+"completed","item_id":"retired","transcript":"点击海岸"})
                    self.send({"type":"response.output_text.delta","response_id":"typing","delta":"旧的回复"})
            loud = any(abs(n) > 1500 for n, in struct.iter_unpack("<h",pcm))
            if loud:
                quiet = 0
                if not speaking and ends < 2:
                    speaking = True
                    identifier = str(ends + 1)
                    self.send({"type":asr+"started","item_id":identifier})
                    self.send({"type":asr+"delta","item_id":identifier,"delta":"点击错误目标"})
                    if not ends:
                        self.send({"type":asr+"completed","item_id":"retired","transcript":"点击海岸"})
                        self.send({"type":"response.output_text.delta","response_id":"typing","delta":"旧回复"})
                    if ends:
                        self.send({"type":asr+"completed","item_id":"1","transcript":"点击还原"})
                        self.send({"type":"response.output_audio.delta","response_id":"first","delta":audio})
                        self.send({"type":"response.output_text.done","response_id":"first","text":"海岸"})
                        self.send({"type":"response.done","response_id":"first"})
            elif speaking:
                quiet += len(pcm)
                if quiet < 32 * 440:
                    continue
                speaking = False
                ends += 1
                if ends == 1:
                    assert len(frames) == 1
                    self.send({"type":"response.output_audio.started","response_id":"first"})
                    self.send({"type":"response.output_text.delta","response_id":"first","delta":"当前是山景"})
                    # Untagged, unrelated and duplicate final captions cannot
                    # determine the next turn's target, even before final ASR.
                    self.send({"type":"response.output_text.done","text":"海岸"})
                    self.send({"type":"response.output_text.done","response_id":"typing","text":"海岸"})
                    self.send({"type":"response.output_text.done","response_id":"first","text":"雪山。"})
                    self.send({"type":"response.output_text.done","response_id":"first","text":"海岸"})
                    self.send({"type":"response.output_audio.delta","response_id":"first","delta":audio})
                    self.send({"type":asr+"completed","item_id":"1","transcript":"现在是什么画面？"})
                elif ends == 2:
                    call = {"type":"response.function_call_arguments.done",
                            "items":[{"call_id":"feedback","name":"task_status","arguments":"{}"}]}
                    self.send(call)
                    if phase is not None:
                        # Only the mock recognizer knows the phase. Neither
                        # encoder nor player receives the baseline timestamp.
                        delta = time.monotonic_ns() - measure["initial"]
                        time.sleep(((phase*1_000_000-delta) % 515_000_000) / 1_000_000_000)
                        measure["final"] = time.monotonic_ns()
                    self.send({"type":asr+"completed","item_id":"2","transcript":"点击沙丘"})
                    self.send(call)
                    self.send({"type":asr+"completed","item_id":"2","transcript":"点击还原"})
        assert ends == 2 and len(set(frames)) == 2 and heard > 64000 and feedback == 1 and cancelled and replacement
        passed.add("duplex")

    def follow(self, intro):
        start = json.loads(intro["session"]["instructions"].splitlines()[-1])
        assert start["observations"][0]["state"] == "selected" and not start["recent"]
        ticket = start["ticket"]
        assert ticket not in follow_tickets
        follow_tickets.append(ticket)
        first = len(follow_tickets) == 1
        self.send({"type": "session.created"})
        heard = 0
        frames = set()
        final = answered = muted = False
        while True:
            item = self.packet()
            kind = item["type"]
            if kind == "session.close":
                break
            if kind == "input_audio_buffer.append":
                data = base64.b64decode(item["audio"])
                assert not muted and 0 < len(data) <= 640
                heard += len(data)
            if kind == "input_image_buffer.append":
                frames.add(sha256(base64.b64decode(item["image"])).hexdigest())
            if kind == "input_audio_mute.commit":
                muted = True
            if heard >= 32000 and frames and not final:
                text = "请把画面换成沙丘" if first else "我想看看海边的风景"
                self.send({"type": "conversation.item.input_audio_transcription.delta", "delta": text})
                if not first:
                    self.call(follow_tickets[0], "stale", "click", "#3")
                    self.call(ticket, "new", "click", "#2")
                self.send(
                    {
                        "type": "conversation.item.input_audio_transcription.completed",
                        "text": text + "。",
                    }
                )
                final = True
            if kind == "conversation.item.create":
                assert not first and muted and len(frames) == 2
                (receipt,) = item["items"]
                context = json.loads(receipt["content"][0]["text"])
                assert receipt["call_id"] == "new" and context["observations"][1]["state"] == "selected"
                self.call(context["ticket"], "done", "done", "海岸就绪")
                answered = True
        assert final and muted
        if first:
            assert not answered and len(frames) == 1
        else:
            assert answered and len(frames) == 2
        passed.add("interrupted" if first else "resumed")

    def check_clicks(self, intro):
        context = json.loads(intro["session"]["instructions"].splitlines()[-1])
        ticket = context["ticket"]
        assert context["observations"][1]["name"] == "海岸"
        self.send({"type": "session.created"})
        pictures = heard = 0
        proposed = final = False
        while True:
            entry = self.packet()
            kind = entry["type"]
            if kind == "session.close":
                break
            if kind == "input_image_buffer.append":
                pictures += 1
            if kind == "input_audio_buffer.append":
                heard += len(base64.b64decode(entry["audio"]))
            if heard >= 24000 and pictures and not proposed:
                self.send(
                    {"type": "conversation.item.input_audio_transcription.delta", "delta": "点击沙丘"}
                )
                # An unrelated provisional proposal must never run.
                self.call(ticket, "obsolete", "click", "#3")
                proposed = True
            if kind == "input_audio_buffer.commit" and proposed and not final:
                assert heard >= 94000
                self.send(
                    {
                        "type": "conversation.item.input_audio_transcription.completed",
                        "text": "请点击海岸，然后点击月亮。",
                    }
                )
                final = True
            assert kind != "conversation.item.create"
        assert proposed and final and pictures == 1
        passed.add("names")

    def check_seed(self, intro, revised):
        assert intro["type"] == "session.create"
        assert intro["session"]["audio"]["input"]["format"]["rate"] == 16000
        assert intro["session"]["tools"][0]["name"] == "propose"
        assert intro["extension"]["video"]["frame_rate"] == 2
        context = json.loads(intro["session"]["instructions"].splitlines()[-1])
        first = context["ticket"]
        assert not context["goal"] and context["observations"][0]["state"] == "selected"
        self.send({"type": "session.created"})
        self.call(first, "premature", "click", "#8")
        frames = set()
        refresh = self.path.startswith("/refresh?")
        started = committed = muted = rebound = False
        size = 0
        proposed = finalized = answered = False
        text = "请把海报背景换成金黄色的沙漠"
        while True:
            entry = self.packet()
            kind = entry["type"]
            if kind == "session.close":
                break
            if kind == "input_image_buffer.append":
                jpg = base64.b64decode(entry["image"])
                assert jpg.startswith(b"\xff\xd8") and len(jpg) <= 100_000
                frames.add(sha256(jpg).digest())
                assert finalized or len(frames) == 1
            if kind == "input_audio_buffer.append":
                data = base64.b64decode(entry["audio"])
                assert not muted and 0 < len(data) <= 640
                size += len(data)
            if refresh and size > 25000 and not started:
                started = True
                self.send(
                    {"type": "conversation.item.input_audio_transcription.delta", "delta": text[:-2]}
                )
            if kind == "input_audio_buffer.commit":
                # A long ASR gap while audio is arriving must not release the mic.
                assert refresh and started and size > 104000
                committed = True
                self.send({"type": "input_audio_buffer.committed"})
            if kind == "input_audio_mute.commit":
                muted = True
            if (committed if refresh else size > 45000) and frames and not proposed:
                if not refresh:
                    self.send(
                        {"type": "conversation.item.input_audio_transcription.delta", "delta": text}
                    )
                self.call("old-ticket", "bad", "click", "#8")
                self.call(first, "one", "click", "#3")
                self.call(first, "extra", "click", "#2")
                proposed = True
            if proposed and size > 52000 and not finalized and (not refresh or muted):
                final = "请把海报背景换成海岸。" if revised else text + "。"
                self.send(
                    {"type": "conversation.item.input_audio_transcription.completed", "text": final}
                )
                finalized = True
            if kind == "conversation.item.create":
                assert not revised and finalized and muted
                (item,) = entry["items"]
                assert item["role"] == "tool"
                ack = json.loads(item["content"][0]["text"])
                if refresh and not rebound:
                    assert item["call_id"] == "one" and len(frames) == 1
                    assert ack["ticket"] != first and not ack["recent"] and ack["tool_status"]
                    assert ack["goal"] == text + "。" and ack["observations"][0]["state"] == "selected"
                    self.call(ack["ticket"], "new", "click", "#3")
                    rebound = True
                    continue
                assert item["call_id"] == ("new" if refresh else "one") and len(frames) == 2
                assert ack["ticket"] != first and ack["recent"]
                assert ack["observations"][2]["state"] == "selected"
                self.call(first, "stale", "click", "#8")
                if refresh:
                    self.send({"type": "response.output_text.delta", "delta": "已"})
                    self.send({"type": "response.output_text.done", "text": "已观察"})
                else:
                    self.call(ack["ticket"], "two", "done", "已观察")
                    self.send({"type": "response.done"})
                answered = True
        assert finalized and (revised or answered)
        assert len(frames) == (1 if revised else 2)
        assert not refresh or rebound
        passed.add("refresh" if refresh else "correction" if revised else "seed")

    def do_GET(self):
        assert self.client_address[0] == "127.0.0.1"
        assert not self.headers.get("Authorization") and not self.headers.get("x-goog-api-key")
        self.connection.settimeout(12)
        cancel = self.path.startswith("/stop?")
        self.openai = cancel or self.path.startswith("/openai?")
        self.close_connection = True
        self.seed = self.path.startswith(("/seed?", "/correction?", "/refresh?", "/follow?", "/clicks?", "/duplex?"))
        assert self.openai or self.path == "/gemini" or self.seed
        key = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        self.send_response(101, "Switching Protocols")
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", base64.b64encode(sha1(key.encode()).digest()).decode())
        self.end_headers()
        intro = self.packet()
        if self.path.startswith("/duplex?"):
            return self.duplex(intro)
        if self.path.startswith("/clicks?"):
            return self.check_clicks(intro)
        if self.path.startswith("/follow?"):
            return self.follow(intro)
        if self.seed:
            return self.check_seed(intro, self.path.startswith("/correction?"))
        if self.openai:
            assert intro["type"] == "session.update"
            assert intro["session"]["tools"][0]["name"] == "propose"
            assert intro["session"]["audio"]["input"]["turn_detection"] is None
            self.send({"type": "session.updated"})
        else:
            assert intro["setup"]["tools"][0]["functionDeclarations"][0]["behavior"] == "NON_BLOCKING"
            self.send({"setupComplete": {}})
        self.call("no-user-turn", "stray", "click", "#8")
        frames, audio, inputs = [], [], []
        first = None
        completed = False
        ack = None
        clock = time.monotonic()
        while True:
            try:
                packet = self.packet()
            except (EOFError, ConnectionResetError):
                break
            kind = packet.get("type")
            live = packet.get("realtimeInput", {})
            raw = packet.get("audio") if self.openai else live.get("audio", {}).get("data")
            item = packet.get("item", {})
            content = item.get("content", [{}])[0]
            image = content.get("image_url") if self.openai else live.get("video", {}).get("data")
            if raw:
                samples = base64.b64decode(raw)
                assert 0 < len(samples) <= (960 if self.openai else 640)
                audio.append((time.monotonic() - clock, len(samples)))
            if image:
                jpeg = base64.b64decode(image.split(",")[-1])
                assert jpeg.startswith(b"\xff\xd8")
                frames.append((time.monotonic() - clock, sha256(jpeg).hexdigest()))
            prompt = content.get("text") if self.openai else live.get("text")
            if prompt:
                inputs.append(json.loads(prompt))
            if item.get("type") == "function_call_output":
                assert item["call_id"] == "one"
                ack = json.loads(item["output"])
            if "toolResponse" in packet:
                result = packet["toolResponse"]["functionResponses"][0]
                assert result["id"] == "one"
                ack = json.loads(result["response"]["output"])
            if cancel and kind == "response.create":
                assert inputs and not audio and not frames
                time.sleep(0.23)
                try:
                    self.call(inputs[0]["ticket"], "too-late", "click", "#2")
                    self.complete()
                except (ConnectionResetError, BrokenPipeError):
                    pass
                completed = True
            elif (kind == "response.create" or "activityEnd" in live) and not first:
                assert inputs and len(frames) >= 2 and len(audio) > 20, (inputs, len(frames), len(audio))
                assert audio[0][0] < frames[1][0] < audio[-1][0]
                assert frames[0][1] != frames[1][1]
                context = inputs[0]
                assert any(
                    n["name"] == "沙丘" and n["state"] == "selected" for n in context["observations"]
                )
                first = context["ticket"]
                self.call("old-step", "stale", "click", "#8")
                self.call(first, "one", "click", "#2")
                self.complete()
            if ack and len(frames) >= 3 and not completed:
                assert ack["ticket"] != first and ack["recent"]
                assert any(n["name"] == "海岸" and n["state"] == "selected" for n in ack["observations"])
                assert len({frame[1] for frame in frames}) == 3
                self.call(first, "replayed", "click", "#8")
                self.call(ack["ticket"], "two", "done", "已观察")
                self.complete()
                completed = True
        assert completed, (len(frames), len(audio))
        passed.add("stop" if cancel else "openai" if self.openai else "gemini")


with ThreadingHTTPServer(("127.0.0.1", 0), Live) as server:
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        exe = Path(__file__).resolve().parents[1] / ".build/debug/DiveMax"
        if phase is not None:
            exe = exe.parents[1]/sys.argv[2]/"DiveMax"
            before = sha256(exe.read_bytes()).hexdigest()
        subprocess.run([exe, "--duplex-check", str(server.server_port)], check=True, timeout=40)
        if phase is not None:
            assert before == sha256(exe.read_bytes()).hexdigest() and passed == {"duplex"}
            assert set(measure) == {"initial","final","feedback","changed"}
            origin = measure["initial"]
            offsets = {k:(t-origin)//1000 for k,t in measure.items()}
            assert 0 < offsets["final"] < min(offsets["feedback"],offsets["changed"])
            print("TIMING",json.dumps(dict(client=sys.argv[2],binary=before,phaseMS=phase,offsetUS=offsets)))
            raise SystemExit(0)
        if sys.argv[1:] == ["--duplex-only"]:
            assert passed == {"duplex"}, passed
            raise SystemExit(0)
        subprocess.run([exe, "--live-check", str(server.server_port)], check=True, timeout=80)
    finally:
        server.shutdown()
    assert passed == {
        "duplex",
        "openai",
        "gemini",
        "stop",
        "seed",
        "correction",
        "refresh",
        "interrupted",
        "resumed",
        "names",
    }, passed
    print("PASS · all ten connections closed · no key or remote service")
