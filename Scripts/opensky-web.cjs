// Pipe to an isolated local WKWebView. No system or browser input APIs.
"use strict";
const {createInterface} = require("node:readline");
const {CustomGateway} = require("../.build/opensky/app/vercel");
const { DIVE_TRIAL_PORT, DIVE_LOOPBACK_TOKEN, DIVE_GOAL, DIVE_MODEL } = process.env;
const input = createInterface({ input: process.stdin });
const lines = input[Symbol.asyncIterator]();
async function send(value) {
  process.stdout.write(JSON.stringify(value) + "\n");
  const next = await lines.next();
  if (next.done) throw Error("Board closed");
  return JSON.parse(next.value);
}
let hint, cursor={x:500,y:500};
const note = (kind) => process.stderr.write(JSON.stringify(kind) + "\n");
const client = new CustomGateway(DIVE_LOOPBACK_TOKEN, {
  model: DIVE_MODEL, baseUrl: "http://127.0.0.1:" + Number(DIVE_TRIAL_PORT) + "/v1",
  preferences: "", language:"en",
  status() {}, arm() {}, cancel() {}, done() {note(["answer"]);},
  error(message) {
    // Keep categories only. No free-form server text, prompts or task data.
    const cases = new Map([
      ["Invalid position", "invalid_position"],
      ["Invalid region", "invalid_region"],
      ["Unsupported tool request.", "tool_envelope"],
      ["Unsupported action", "unsupported_action"],
      ["Expected 1–8 actions", "step_count"],
      ["The model sent an invalid response.", "invalid_reply"],
      ["Invalid tool arguments from Custom gateway.", "malformed_arguments"],
      ["No answer from this model.", "no_answer"],
      ["Unsupported by isolated test page", "fixture_restriction"]
    ]);
    note(["gateway_error", cases.get(message) || "unclassified"]);
  },
  async frame() {
    const result = await send({frame:true});
    hint=result.hint;
    return "data:image/jpeg;base64,"+result.image;
  },
  observe() { return hint; },
  async act(steps) {
    note(steps.map(s=>s.action));
    for (const step of steps) {
      if (step.action === "wait") {
        await new Promise(resolve => setTimeout(resolve,450));
        continue;
      }
      if (!["move","click"].includes(step.action)) throw Error("Unsupported by isolated test page");
      if (Number.isFinite(step.x) && Number.isFinite(step.y)) cursor={x:step.x,y:step.y};
      if (step.action === "move") continue;
      const reply=await send({action:"click",...cursor});
      if (reply.done) {
        client.close();
        break;
      }
    }
    return "Executed";
  }
});
client.ask(DIVE_GOAL).finally(()=>{
  client.close();
  input.close();
  process.stdin.destroy();
});
