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
    { type: "hello", version: 1, diagnosticVersion: 1, notifyVersion: 1 },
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

function notificationFixture() {
  const ports = [];
  const timers = new Map();
  const ignore = { addListener() {} };
  let alarm, reads = 0;
  runInNewContext(source, {
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
    chrome: {
      cookies: { async getAll() { reads++; return []; } },
      alarms: {
        create(name, options) { assert.equal(options.periodInMinutes, 0.5); },
        onAlarm: { addListener(fn) { alarm = () => fn({ name: "cookie-bridge-poll" }); } }
      },
      runtime: {
        onMessage: ignore, onStartup: ignore, onInstalled: ignore,
        connectNative() {
          const p = {
            posts: [],
            onMessage: { addListener(fn) { p.receive = fn; } },
            onDisconnect: { addListener(fn) { p.drop = fn; } },
            disconnect() { p.closed = true; },
            postMessage(m) { p.posts.push(m.type); }
          };
          ports.push(p);
          return p;
        }
      }
    }
  });
  return { ports, alarm, timers, get reads() { return reads; } };
}
const tick = () => new Promise(resolve => setImmediate(resolve));

test("interest is not export permission; one wake opens a separate exchange", async () => {
  const f = notificationFixture();
  f.alarm();
  await f.ports[0].receive({ type: "no_request", notifyVersion: 1 });
  await tick();
  const w = f.ports[1];
  assert.deepEqual(w.posts, ["watch"]);
  assert.equal(f.reads, 0);
  w.receive({ type: "watching" });
  w.receive({ type: "wake" });
  w.receive({ type: "wake" });
  await tick();
  assert.equal(f.ports.length, 3);
  assert.equal(f.reads, 0);
  const p = f.ports[2];
  await p.receive({ type: "export_request", requestId: "fixture" });
  await p.receive({ type: "result", success: true, notifyVersion: 1 });
  await p.receive({ type: "export_request", requestId: "late" });
  assert.equal(f.reads, 3);
  assert.deepEqual(f.ports[3].posts, ["watch"]);
  f.ports[3].drop();
  await tick();
  assert.equal(f.timers.size, 0);
});

test("watch cannot collect; disconnect or deadline leaves ordinary Alarm usable", async () => {
  for (const fault of ["disconnect", "timeout", "export_request", "wake"]) {
    const f = notificationFixture();
    f.alarm();
    await f.ports[0].receive({ type: "no_request", notifyVersion: 1 });
    await tick();
    const w = f.ports[1];
    if (fault === "disconnect") w.drop();
    else if (fault === "timeout") [...f.timers.keys()][0]();
    else w.receive({ type: fault });
    await tick();
    assert.equal(f.reads, 0);
    assert.equal(f.ports.length, 2);
    assert.ok(w.closed);
    f.alarm();
    await f.ports[2].receive({ type: "no_request" });
    assert.equal(f.ports.length, 3);
  }
});

test("wake racing an in-flight idle poll is not lost", async () => {
  const f = notificationFixture();
  f.alarm();
  await f.ports[0].receive({ type: "no_request", notifyVersion: 1 });
  await tick();
  f.alarm();
  f.ports[1].receive({ type: "watching" });
  f.ports[1].receive({ type: "wake" });
  await f.ports[2].receive({ type: "no_request" });
  await tick();
  assert.deepEqual(f.ports[3].posts, ["hello"]);
  assert.equal(f.reads, 0);
});
