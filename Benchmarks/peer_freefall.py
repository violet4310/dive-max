"""Exercise the pinned Freefall Brain with an in-memory panel as its only client."""
import asyncio
from base64 import b64decode
import json
from pathlib import Path
import sys

sys.path[:0] = [str(Path.cwd() / d) for d in ("freefall/src", "packages")]

from freefall.act.events import HeldState
from freefall.act.executor import ExecResult
from freefall.brain import Brain, BrainConfig
from freefall.capture.ring import FrameRing
from freefall.clock import SessionClock
from freefall.decide.structured import StructuredDecider
from freefall.elements import ElementStore
from freefall.providers.openai_compatible import OpenAICompatibleProvider
from freefall.safety.gate import SafetyGate
from freefall.safety.killswitch import KillSwitch
from freefall.types import DisplayGeometry, Frame


def send(**message):
    print(json.dumps(message), flush=True)


class Surface:
    """Translate input into the grader protocol. Never import a desktop backend."""

    def __init__(self):
        self.held = HeldState()
        self.killswitch = KillSwitch()
        self.ring = FrameRing()
        self.clock = SessionClock()
        self.elements = ElementStore()
        self.last = None

    def display(self, view):
        w, h = view["width"], view["height"]
        image = b64decode(view["jpeg"], validate=True)
        changed = self.last != image
        self.last = image
        frame = self.ring.push(Frame(image, w, h, self.clock.now(),
                                     display=DisplayGeometry(1, 0, 0, w, h, 1),
                                     diff=1.0 if changed else 0.0, changed=changed))
        rows = []
        for row in view["rows"]:
            x, y, width, height = row["box"]
            role = {"button": "AXButton", "toggle": "AXCheckBox", "label": "AXStaticText"}[row["role"]]
            rows.append(dict(n=row["id"], role=role, title=row["title"], value=row["state"],
                             enabled=row["role"] != "label", x=x, y=y, w=width, h=height))
        self.elements.receive(dict(table=str(frame.seq), frame_seq=frame.seq, frame=[w, h], elements=rows))
        self.revision = view["revision"]
        self.rows = view["rows"]

    async def execute(self, cmd, frame):
        args = cmd.args
        if cmd.verb == "el_press":
            # Never retarget an accessibility id after a page switch.
            index = args["el"] - 1
            if not 0 <= index < len(self.rows) or args["element"].get("title") != self.rows[index]["title"]:
                return ExecResult(cmd, error="Target changed; observe again.")
            event = dict(row=index)
        elif cmd.verb == "click" and args.get("count", 1) == 1 and args.get("button", "left") == "left":
            event = dict(x=args["x"], y=args["y"])
        elif cmd.verb == "scroll" and args.get("dy") and args.get("dx")==0:
            event = dict(scroll="up" if args["dy"]<0 else "down")
        else:
            return ExecResult(cmd, error="Only single clicks on visible controls are available.")
        posted = self.clock.now()
        send(press=event, revision=self.revision)
        response = json.loads(input())
        if "error" in response:
            return ExecResult(cmd, error=response["error"])
        self.display(response)
        return ExecResult(cmd, injected=True, posted_t=posted)

    def release_all(self):
        return []


async def evaluate():
    send(ready=True)
    config = json.loads(input())
    display = Surface()
    display.display(config["view"])
    model = OpenAICompatibleProvider(config["model"], config["session"], config["base"])
    judge = StructuredDecider(OpenAICompatibleProvider(config["model"], config["session"], config["base"]))

    async def confirm(cmd, _):
        return cmd.verb in ("click", "el_press")

    brain = Brain(provider=model, decider=judge, clock=display.clock, elements=display.elements,
                  ring=display.ring, executor=display, killswitch=display.killswitch,
                  gate=SafetyGate(judge, confirm=confirm, live=True, platform="macos"),
                  config=BrainConfig(max_turns=18, max_seconds=110, max_tokens=1050, dry_run=False,
                                     platform="macos", show_events=False),
                  printer=lambda _: None)
    result = await brain.run(config["goal"])
    send(end=result.status)


if __name__ == "__main__":
    asyncio.run(evaluate())
