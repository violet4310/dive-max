// Run the upstream streaming ChatCompletions loop with a simulated panel.
// The process never loads Electron or the native desktop input backend.
const readline = require("node:readline");
const path = require("node:path");
const ChatCompletions = require(path.resolve("opensky/app/chat-completions.js"));

class Streaming extends ChatCompletions {
  static label = "Bench";
  static stream = true;
  static rate = 16000;
}

const lines = readline.createInterface({ input: process.stdin, terminal: false });
const input = lines[Symbol.asyncIterator]();
const send = (data) => process.stdout.write(JSON.stringify(data) + "\n");
async function receive() {
  const row = await input.next();
  if (row.done) throw Error("Panel closed");
  return JSON.parse(row.value);
}

async function test() {
  send({ ready: true });
  const config = await receive();
  let view = config.view;
  let point = null;
  const agent = new Streaming(config.session, {
    model: config.model,
    endpoint: config.base + "/chat/completions",
    preferences: "",
    arm() {},
    status() {},
    cancel() {},
    done() { send({ end: "answer" }); },
    fail() { send({ end: "failed" }); },
    frame() { return "data:image/jpeg;base64," + view.jpeg; },
    observe() {
      const rows = view.rows.map(({ title, role, state, box: [x, y, w, h] }) => [
        title, role, state,
        Math.round(1000 * (x + w / 2) / view.width),
        Math.round(1000 * (y + h / 2) / view.height),
      ]);
      return "Visible controls [name, role, state, center x, center y] on your 0-1000 grid\n" + JSON.stringify(rows);
    },
    async act(steps) {
      for (const step of steps) {
        if (step.action === "wait") {
          await new Promise((resolve) => setTimeout(resolve, 300));
          continue;
        }
        if (step.action === "scroll" && Number.isInteger(step.dy) && step.dy !== 0) {
          send({ press: { scroll: step.dy < 0 ? "up" : "down" }, revision: view.revision });
          const next = await receive();
          if (next.error) return next.error;
          view = next;
          continue;
        }
        if (!["move", "click"].includes(step.action)) return "Only visible buttons and checkboxes support input.";
        if (step.x != null) point = { x: step.x * view.width / 1000, y: step.y * view.height / 1000 };
        if (step.action === "move") continue;
        if (!point) return "Specify a visible target.";
        send({ press: point, revision: view.revision });
        const next = await receive();
        if (next.error) return next.error;
        view = next;
      }
      return "Executed";
    },
  });
  await agent.ask(config.goal);
}

test().then(() => lines.close(), () => { send({ end: "failed" }); lines.close(); });
