// Test-only. Run a pinned, unmodified gateway. Stop at the same
// boundary as Dive Max, after dispatch of one validated overlay to a mock screen.
"use strict";
const fs = require("node:fs");
const { CustomGateway, Vercel } = require("../.build/opensky/app/vercel");
const {DIVE_TRIAL_PORT, DIVE_LOOPBACK_TOKEN, DIVE_GOAL, DIVE_MODEL} = process.env;
const frame = "data:image/jpeg;base64," + fs.readFileSync(".build/duel.jpg").toString("base64");
let measured;
let start;
const bothStream = process.env.DIVE_BOTH_STREAM === "1";
const Gateway = bothStream ? Vercel : CustomGateway;
// Use the upstream request parameter. Only the destination changes.
// There is no Vercel service call, and no upstream API key in this process.
const transport = bothStream ? async (url, init) => {
  if (url !== Vercel.endpoint || init.method !== "POST") throw Error("Unexpected transport");
  return fetch("http://127.0.0.1:" + Number(DIVE_TRIAL_PORT) + "/v1/chat/completions", init);
} : undefined;
const client = new Gateway(DIVE_LOOPBACK_TOKEN, {
  model: DIVE_MODEL, baseUrl: "http://127.0.0.1:" + Number(DIVE_TRIAL_PORT) + "/v1",
  preferences: "", language: "en", frame: async () => frame,
  status() {}, arm() {}, cancel() {},
  act: async (steps) => {
    const ms = Math.round(performance.now() - start);
    if (steps.length===1 && steps[0].action==="label") {
      const { text, x, y } = steps[0];
      measured = { ms, text, x, y };
    } else if (steps.length===1 && steps[0].action==="box") {
      const { x, y, w, h } = steps[0];
      measured = { ms, x, y, w, h };
    }
    client.close();
  },
  error() {}, done() {},
}, transport);
start = performance.now();
client.ask(DIVE_GOAL).then(() => {
  client.close();
  if (measured) console.log(JSON.stringify(measured));
  else process.exitCode = 1;
});
