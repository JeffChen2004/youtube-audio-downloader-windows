const HOST_NAME = "com.youtube_audio_downloader.cookie_bridge";
const POLL_ALARM = "cookie-bridge-poll";
const COOKIE_URLS = [
  "https://www.youtube.com/",
  "https://music.youtube.com/",
  "https://accounts.google.com/"
];

let activeExport = null;

function allowedCookieDomain(domain) {
  const normalized = String(domain || "").toLowerCase();
  return normalized === ".youtube.com" ||
    normalized === "youtube.com" ||
    normalized === "www.youtube.com" ||
    normalized === "music.youtube.com" ||
    normalized === ".google.com" ||
    normalized === "google.com" ||
    normalized === "accounts.google.com";
}

async function collectAllowedCookies() {
  const cookieGroups = await Promise.all(
    COOKIE_URLS.map((url) => chrome.cookies.getAll({ url }))
  );
  const unique = new Map();
  for (const cookie of cookieGroups.flat()) {
    if (!allowedCookieDomain(cookie.domain)) continue;
    if (cookie.partitionKey) continue;
    const key = [cookie.storeId, cookie.domain, cookie.path, cookie.name].join("\n");
    unique.set(key, {
      domain: cookie.domain,
      path: cookie.path,
      secure: cookie.secure,
      httpOnly: cookie.httpOnly,
      expirationDate: cookie.expirationDate,
      name: cookie.name,
      value: cookie.value
    });
  }
  return [...unique.values()];
}

// The notification port never handles authentication messages. A short
// exchange on a different port still needs the Host's one-time claim.
let watcher = null;

function watchForRequest() {
  if (watcher) return;
  let port;
  try { port = chrome.runtime.connectNative(HOST_NAME); } catch (_) { return; }
  watcher = port;
  let ready = false;
  const close = () => {
    if (watcher !== port) return;
    watcher = null;
    clearTimeout(timer);
    try { port.disconnect(); } catch (_) { }
  };
  const timer = setTimeout(close, 16 * 60 * 1000);
  port.onDisconnect.addListener(() => { void chrome.runtime.lastError; close(); });
  port.onMessage.addListener(message => {
    if (watcher !== port) return;
    if (!ready && message?.type === "watching") { ready = true; return; }
    const wake = ready && message?.type === "wake";
    close();
    // A concurrent Alarm might have observed no request just before publication.
    if (wake) void Promise.resolve(activeExport).then(() => pollNativeHost());
  });
  try { port.postMessage({ type: "watch", version: 1 }); } catch (_) { close(); }
}

async function pollNativeHost() {
  if (activeExport) return activeExport;
  activeExport = new Promise((resolve) => {
    let finished = false;
    let port;
    let exchange = null;
    const finish = (result) => {
      if (finished) return;
      finished = true;
      clearTimeout(timeout);
      try { port?.disconnect(); } catch (_) { }
      resolve(result);
    };
    const timeout = setTimeout(() => finish({ ok: false, status: "native host timeout" }), 20000);

    try {
      port = chrome.runtime.connectNative(HOST_NAME);
      port.onMessage.addListener(async (message) => {
        if (finished) return;
        if (message?.type === "diagnostic_request") {
          if (exchange || !/^[a-f0-9]{64}$/.test(message.nonce || "")) {
            finish({ ok: false, status: "diagnostic request rejected" });
            return;
          }
          exchange = "diagnostic";
          port.postMessage({ type: "diagnostic_ack", nonce: message.nonce });
          return;
        }
        if (message?.type === "diagnostic_result") {
          finish({ ok: exchange === "diagnostic" && message.success === true, status: "bridge diagnostic finished" });
          return;
        }
        if (message?.type === "no_request") {
          if (!exchange && message.notifyVersion === 1) watchForRequest();
          finish({ ok: true, status: "no export requested" });
          return;
        }
        if (message?.type === "export_request") {
          if (exchange) {
            finish({ ok: false, status: "unexpected export request" });
            return;
          }
          exchange = "export";
          try {
            const cookies = await collectAllowedCookies();
            port.postMessage({
              type: "cookie_export",
              requestId: message.requestId,
              cookies
            });
          } catch (_) {
            finish({ ok: false, status: "cookie collection failed" });
          }
          return;
        }
        if (message?.type === "result") {
          if (exchange === "export" && message.success && message.notifyVersion === 1) watchForRequest();
          finish({ ok: Boolean(message.success), status: message.success ? "export complete" : "native host rejected export" });
        }
      });
      port.onDisconnect.addListener(() => {
        void chrome.runtime.lastError;
        if (!finished) finish({ ok: false, status: "native host disconnected" });
      });
      // Legacy hosts ignore the additional capability and keep their export flow.
      port.postMessage({ type: "hello", version: 1, diagnosticVersion: 1, notifyVersion: 1 });
    } catch (_) {
      finish({ ok: false, status: "native host unavailable" });
    }
  }).finally(() => { activeExport = null; });
  return activeExport;
}

function ensurePollingAlarm() {
  chrome.alarms.create(POLL_ALARM, {
    delayInMinutes: 0.5,
    periodInMinutes: 0.5
  });
}

chrome.runtime.onInstalled.addListener(() => {
  ensurePollingAlarm();
  void pollNativeHost();
});

chrome.runtime.onStartup.addListener(() => {
  ensurePollingAlarm();
  void pollNativeHost();
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === POLL_ALARM) void pollNativeHost();
});

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.type !== "export-now") return false;
  pollNativeHost().then(sendResponse);
  return true;
});

ensurePollingAlarm();
