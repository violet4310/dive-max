"""Compare native planner loops on one bounded, synthetic click-only workspace.

The parent owns rendering, online authorization, state transitions and scoring.
Only generated visible state and one user request cross the child protocol.
"""
from contextlib import contextmanager
from hashlib import sha256
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import selectors
import shutil
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
STAGE = ROOT / ".build" / "peers"
BIN = ROOT / ".build" / "debug" / "DiveMax"
MODEL = "ali/qwen4-max"
SSY = "router.shengsuanyun.com"


def encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def image_id(s):
    return sha256(s.encode("ascii")).hexdigest()


def simulated(body, turn):
    """A transport smoke check, never used for a scored trial."""
    message = {"role": "assistant"}
    content = body["messages"][-1]["content"]
    if "tools" in body and turn == 1:
        args = encode({"steps": [dict(action="click", x=500, y=656)]})
        command = dict(name="desktop", arguments=args)
        message["tool_calls"] = [dict(index=0, id="request1", type="function", function=command)]
    elif "tools" in body:
        message["content"] = "Finished"
    elif '"answers"' in body["messages"][0]["content"]:
        raw = content if isinstance(content,str) else next(x["text"] for x in content if x["type"]=="text")
        questions = json.loads(raw)["questions"]
        message["content"] = encode(dict(answers=[
            dict(name=q["name"], type=q["type"], score=0, probability=0.97 if q["name"]=="step_done" else 0.01)
            for q in questions]))
    else:
        message["content"] = ('click #2\n' if turn == 1 else '') + 'done "Finished"\n'
    stop = "tool_calls" if "tool_calls" in message else "stop"
    def event(value, why=None):
        return "data: " + encode({"choices":[dict(index=0,delta=value,finish_reason=why)]}) + "\n\n"
    return (event(message)+event({},stop)+"data: [DONE]\n\n").encode()


@contextmanager
def service(live):
    # Only the trusted parent holds the API key. Children receive a disposable
    # loopback session, restricted to one origin, model and synthetic images.
    key = runpy.run_path(str(ROOT/"Scripts"/"visual-trial.py"))["key"]() if live else None
    session = secrets.token_hex(24)
    gate = threading.Lock()
    frames, stats = set(), dict(requests=0, failed=0, refused=0)
    class Relay(BaseHTTPRequestHandler):
        def log_message(self,*args):
            pass

        def refuse(self, code):
            # A local validation failure never reached the provider.
            # Report it even when zero requests make it through the gate.
            with gate:
                stats["refused"] += 1
            return self.send_error(code)

        def do_POST(self):
            link = None
            try:
                if (self.path != "/v1/chat/completions" or
                        self.headers.get("Authorization") != "Bearer " + session):
                    return self.send_error(403)
                self.connection.settimeout(15)
                size = int(self.headers.get("Content-Length", "0"))
                if not 0 < size < 3_000_000:
                    return self.refuse(413)
                body = json.loads(self.rfile.read(size))
                if body.get("model") != MODEL or body.get("stream") is not True:
                    return self.refuse(400)
                payload = {k:body[k] for k in ("model","messages","tools","stream") if k in body}
                for message in payload["messages"]:
                    if isinstance(message.get("content"),list):
                        for part in message["content"]:
                            if part["type"] == "text":
                                continue
                            uri = part["image_url"]["url"]
                            if part["type"] != "image_url" or not uri.startswith("data:image/jpeg;base64,") or image_id(uri.split(",",1)[1]) not in frames:
                                return self.refuse(422)
                with gate:
                    if stats["requests"] >= 32:
                        stats["refused"] += 1
                        return self.send_error(429)
                    stats["requests"] += 1
                    turn = stats["requests"]
                payload.update(max_tokens=1050,temperature=0,enable_thinking=False)
                if live:
                    link = http.client.HTTPSConnection(SSY, timeout=11)
                    link.request("POST","/api/v1/chat/completions",encode(payload).encode(),{
                        "Content-Type":"application/json","Authorization":"Bearer "+key,
                        "x-stream-header-timeout":"8","x-stream-header-timeout-action":"abort"})
                    result = link.getresponse()
                    if result.status != 200:
                        stats["failed"] += 1
                        return self.send_error(result.status)
                self.send_response(200)
                self.send_header("Content-Type","text/event-stream")
                self.send_header("Cache-Control","no-store")
                self.end_headers()
                if live:
                    total = 0
                    while chunk := result.read1(65536):
                        total += len(chunk)
                        if total > 2_000_000:
                            break
                        self.wfile.write(chunk)
                        self.wfile.flush()
                else:
                    self.wfile.write(simulated(payload,turn))
            except (BrokenPipeError,ConnectionResetError):
                pass  # cancelling a stale stream is valid
            except Exception:
                stats["failed"] += 1
                self.close_connection = True
            finally:
                if link:
                    link.close()
    with ThreadingHTTPServer(("127.0.0.1",0),Relay) as server:
        port=server.server_port
        thread=threading.Thread(target=server.serve_forever,kwargs=dict(poll_interval=.05),daemon=True)
        thread.start()
        try:
            yield dict(model=MODEL,session=session,base=f"http://127.0.0.1:{port}/v1"), frames, stats, port
        finally:
            server.shutdown()
            thread.join()


def client(peer, port, home, diagnostic):
    if peer == "freefall":
        exe, flags, program = "python3.12", ["-IBS"], "peer_freefall.py"
    elif peer == "opensky":
        exe, flags, program = "node", [], "peer_opensky.cjs"
    else:
        raise ValueError("unknown adapter")
    binary = Path(shutil.which(exe)).resolve()
    adapter = ROOT/"Benchmarks"/program
    if peer == "opensky":
        # Give the host module its own package boundary. Node need not
        # read the surrounding workspace to infer module type.
        adapter = Path(shutil.copyfile(adapter, Path(home)/program))
        (Path(home)/"package.json").write_text('{"private":true,"type":"commonjs"}')
    allowed = [STAGE/peer, binary]
    if peer == "freefall":
        allowed += [STAGE/"packages",binary.parents[1]/"lib"]
    # Only a disposable home and the loopback relay are writable. A peer
    # cannot read the grading script, future screens or account storage.
    files = "\n".join(f'(allow file-read* file-map-executable (subpath {encode(str(p))}))' for p in allowed)
    profile=f"""(version 1)
        (deny default)
        (import "system.sb")
        (allow process-exec (literal {encode(str(binary))}))
        (allow process-info* (target self))
        (allow sysctl-read file-read-metadata)
        (allow file-read* (subpath "/System") (subpath "/usr") (subpath "/Library/Apple")
                          (subpath {encode(str(Path("/var/db/dyld").resolve()))}) (literal "/dev/null")
                          (literal "/dev/urandom") (literal "/dev/random") (literal "/dev/fd")
                          (literal "/etc/localtime") (literal {encode(str(adapter))}) (literal {encode(str(STAGE))}))
        (allow file-read* file-write* (subpath {encode(home)}))
        (allow network-outbound (remote ip "localhost:{port}"))
        {files}
    """
    return subprocess.Popen(["/usr/bin/sandbox-exec","-p",profile,str(binary),*flags,str(adapter)],
                            cwd=STAGE,stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True,encoding="utf8",
                            stderr=None if diagnostic else subprocess.DEVNULL,
                            env={"HOME":home,"TMPDIR":home,"PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8",
                                 "CU_EVAL_TASK":"isolated-peer"})


def take(proc, deadline):
    with selectors.DefaultSelector() as waiter:
        waiter.register(proc.stdout,selectors.EVENT_READ)
        if not waiter.select(max(0,deadline-time.monotonic())):
            raise TimeoutError
    line=proc.stdout.readline(1_000_000)
    if not line.endswith("\n"):
        raise EOFError
    return json.loads(line)


def give(proc, obj):
    proc.stdin.write(encode(obj)+"\n")
    proc.stdin.flush()


def resolve(view, event):
    rows=view["rows"]
    if "scroll" in event:
        return None
    if "row" in event:
        n=event["row"]
        if type(n)!=int or not 0 <= n < len(rows):
            return None
    else:
        x,y=event["x"],event["y"]
        def hit(box):
            left,top,w,h=box
            return left <= x < left+w and top <= y < top+h
        overlap=[i for i,row in enumerate(rows) if hit(row["box"])]
        if len(overlap)>1:
            # A list row, its toolbar and the icon inside can all contain
            # the same click. Accept a unique innermost control. Crossing
            # boxes, coincident siblings and empty hits remain ambiguous.
            def contains(outer, inner):
                left,top,w,h=outer
                x0,y0,width,height=inner
                return (left<=x0 and top<=y0 and x0+width<=left+w and y0+height<=top+h)
            overlap=[i for i in overlap if all(contains(rows[j]["box"],rows[i]["box"]) for j in overlap)]
        if len(overlap)!=1:
            return None
        n=overlap[0]
    return n if rows[n]["role"] in ["button","toggle"] else None


def peer_run(peer, page, live=False, diagnostic=False):
    with service(live) as (config, frames, stats, port), tempfile.TemporaryDirectory(dir=STAGE) as home:
        with subprocess.Popen([str(BIN),"--panel-check","--render-pages"],cwd=ROOT,text=True,
                              env={"CU_EVAL_TASK":"isolated-render","PATH":"/usr/bin:/bin","HOME":home},
                              stdin=subprocess.PIPE,stdout=subprocess.PIPE) as renderer, client(peer,port,home,diagnostic) as actor:
            start=None
            first=-1
            missed=0
            reason="limit"
            images=[]
            deadline=time.monotonic()+12

            def observe():
                give(renderer,page.visible())
                packet=take(renderer,deadline)
                stamp=image_id(packet["jpeg"])
                images.append(stamp)
                frames.add(stamp)
                frames.update(getattr(page, "admissible", ()))
                return packet

            try:
                view=observe()
                if take(actor,deadline) != {"ready":True}:
                    raise EOFError
                start=time.monotonic()
                deadline=start+110
                if hasattr(page,"begin"):
                    page.begin()
                give(actor,dict(**config,goal=page.goal,view=view))
                for _ in range(25):
                    directive=take(actor,deadline)
                    if "end" in directive:
                        status=directive["end"]
                        reason=status if status in ("done","answer","failed","timeout","unverified",
                                                   "max_turns","blocked","error","stopped","cancelled") else "ended"
                        break
                    if len(page.actions)>=18 or directive["revision"] != len(page.actions):
                        break
                    direction = directive["press"].get("scroll")
                    if getattr(page,"viewport",False) and direction in ("up","down"):
                        if first<0:
                            first=round(1000*(time.monotonic()-start))
                        page.respond(dict(op="scroll",direction=direction,revision=len(page.actions)))
                        view=observe()
                        give(actor,view)
                        continue
                    row=resolve(view,directive["press"])
                    if row is None:
                        missed+=1
                        give(actor,{"error":"No visible clickable control there. Inspect the screen again."})
                        continue
                    if first<0:
                        first=round(1000*(time.monotonic()-start))
                    page.respond(dict(op="click",row=row,revision=len(page.actions),text=""))
                    if getattr(page,"terminal",False):
                        reason="reward"
                        break
                    view=observe()
                    give(actor,view)
            except (EOFError, BrokenPipeError, ValueError, TimeoutError) as e:
                reason=type(e).__name__
            finally:
                elapsed=round(1000*(time.monotonic()-start)) if start else -1
                for proc in (actor, renderer):
                    if proc.poll() is None:
                        proc.terminate()
                        try:
                            proc.wait(2)
                        except subprocess.TimeoutExpired:
                            proc.kill()
        return dict(reason=reason,first=first,elapsed=elapsed,missed=missed,actions=page.actions,
                    frames=images,objective=page.objective(),**stats)
