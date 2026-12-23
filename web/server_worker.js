// A dedicated server in a Web Worker, for a practice match in the page: the
// server's own code compiled to WebAssembly (src/server/main_server_web.odin),
// with the page as its only client. A worker has its own memory, which it
// needs: client and server each keep one world in globals.
"use strict";
self.window = self;   // odin.js hangs its interface on window
importScripts("odin.js");

const STEP_MS = 4;    // four looks at the clock per 60 Hz tick
let inbox = [];
let started = false;

// Time stops while the page is hidden, so nobody is timed out and the match
// is where it was left.
let pausedAt = 0, pausedFor = 0;
const now = () => (pausedAt || performance.now()) - pausedFor;

self.onmessage = (e) => {
  if (e.data instanceof Uint8Array) {
    if (inbox.length < 256) inbox.push(e.data);
  } else if (e.data.env) {
    if (!started) { started = true; start(e.data.env); }
  } else if (e.data.paused && !pausedAt) {
    pausedAt = performance.now();
  } else if (!e.data.paused && pausedAt) {
    pausedFor += performance.now() - pausedAt;
    pausedAt = 0;
  }
};

async function start(env) {
  const memory = new WebAssembly.Memory({ initial: 1024, maximum: 32768 });
  const wmi = new odin.WasmMemoryInterface();
  wmi.setMemory(memory);
  wmi.setIntSize(4);
  const imports = odin.setupDefaultImports(wmi, null, memory);
  imports.odin_env.tick_now = now;
  imports.openfall_host = {
    env_get: (np, nl, bp, bl) => {
      const bytes = new TextEncoder().encode(env[wmi.loadString(np, nl)] || "").subarray(0, bl);
      wmi.loadBytes(bp, bl).set(bytes);
      return bytes.length;
    },
    net_open: () => true,
    net_close: () => {},
    net_send: (ptr, len) => {
      const bytes = wmi.loadBytes(ptr, len).slice();
      self.postMessage(bytes, [bytes.buffer]);
      return true;
    },
    net_recv: (bp, bl, from) => {
      const bytes = inbox.shift();
      if (!bytes) return -1;                 // nothing waiting
      if (bytes.length > bl) return 0;       // this one is no use; the next may be
      wmi.loadBytes(bp, bl).set(bytes);
      wmi.storeI32(from, 0);
      return bytes.length;
    },
  };
  const file = await (await fetch("server.wasm")).arrayBuffer();
  const { exports } = (await WebAssembly.instantiate(file, imports)).instance;
  wmi.setExports(exports);
  exports._start();
  const ctx = exports.default_context_ptr();
  setInterval(() => { if (!pausedAt) exports.server_step(ctx); }, STEP_MS);
}
