const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const { runInNewContext } = require("node:vm");
const { test } = require("node:test");
const assert = require("node:assert/strict");

const source = readFileSync(join(__dirname, "../tools/cookie-bridge/extension/service_worker.js"), "utf8");
function fixture() {
  let dispatch, receive;
  let reads = 0;
  const posts = [];
  const event = { addListener() {} };
  runInNewContext(source, {
    setTimeout, clearTimeout,
    chrome: {
      alarms: { create() {}, onAlarm: event },
      cookies: { async getAll() { reads++; return []; } },
      runtime: {
        onInstalled: event, onStartup: event,
        onMessage: { addListener(listener) { dispatch = listener; } },
        connectNative(name) {
          assert.equal(name, "com.youtube_audio_downloader.cookie_bridge");
          return {
            onMessage: { addListener(listener) { receive = listener; } },
            onDisconnect: event,
            postMessage(message) { posts.push(JSON.parse(JSON.stringify(message))); },
            disconnect() {}
          };
        }
      }
    }
  });
  return {
    posts, begin: () => new Promise(resolve => dispatch({ type: "export-now" }, null, resolve)),
    receive: message => receive(message), get reads() { return reads; }
  };
}

test("diagnostic acknowledges challenge without Cookie API calls", async () => {
  const f = fixture();
  const done = f.begin();
  const nonce = "ab".repeat(32);
  await f.receive({ type: "diagnostic_request", nonce });
  assert.deepEqual(f.posts, [
    { type: "hello", version: 1, diagnosticVersion: 1 },
    { type: "diagnostic_ack", nonce }
  ]);
  await f.receive({ type: "diagnostic_result", success: true });
  assert.equal((await done).ok, true);
  assert.equal(f.reads, 0);
});

test("diagnostic port rejects an unexpected export request", async () => {
  const f = fixture();
  const done = f.begin();
  await f.receive({ type: "diagnostic_request", nonce: "ab".repeat(32) });
  await f.receive({ type: "export_request", requestId: "fixture" });
  assert.equal((await done).ok, false);
  assert.equal(f.reads, 0);
});

test("legacy export request still invokes the fixed Cookie API scope", async () => {
  const f = fixture();
  const done = f.begin();
  await f.receive({ type: "export_request", requestId: "fixture" });
  await f.receive({ type: "result", success: true });
  assert.equal((await done).ok, true);
  assert.equal(f.reads, 3);
  assert.deepEqual(f.posts[1], { type: "cookie_export", requestId: "fixture", cookies: [] });
});
