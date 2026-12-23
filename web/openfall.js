// The page around the WebAssembly client: what src/host_web.odin,
// src/client/web/platform_web.odin and web/miniaudio ask of the browser.
//
// Settings come from the page's address, under the names the desktop build
// reads from the environment (?BOTS_PER_TEAM=6), and:
//
//   ?offline          play the bots in this page without looking for a server
//   ?server=wss://..  another live server's WebSocket gateway (src/ws_gateway)
//   ?SCALE=0.5        canvas pixels per CSS pixel; lower is faster
"use strict";
(async () => {
  const LIVE_SERVER = "wss://primord.io/openfall";
  const LIVE_WAIT_MS = 4000;       // how long the live server has to answer
  const PRACTICE_BOTS = "3";       // per team, when the match is only bots and you
  const MAX_QUEUED_PACKETS = 256;
  const MAX_UNSENT_BYTES = 4096;

  const params = new URLSearchParams(location.search);
  const canvas = document.getElementById("openfall");
  const noteEl = document.getElementById("note");
  const whereEl = document.getElementById("where");

  const note = (text) => { noteEl.textContent = text; noteEl.style.display = "flex"; };
  let whereTimer = 0;
  const say = (text) => {
    whereEl.textContent = text;
    whereEl.classList.add("on");
    clearTimeout(whereTimer);
    whereTimer = setTimeout(() => whereEl.classList.remove("on"), 7000);
  };

  if (!navigator.gpu) {
    note("Openfall needs WebGPU. Use a current version of Chrome, Edge, Safari or Firefox.");
    return;
  }
  if (!matchMedia("(any-pointer: fine)").matches) {
    note("Openfall needs a mouse and a keyboard.");
    return;
  }

  const memory = new WebAssembly.Memory({ initial: 1024, maximum: 32768 });
  const wmi = new odin.WasmMemoryInterface();
  wmi.setMemory(memory);
  const gpu = new odin.WebGPUInterface(wmi);
  let exports = null;

  const putString = (s, ptr, len) => {
    const bytes = new TextEncoder().encode(s).subarray(0, len);
    wmi.loadBytes(ptr, len).set(bytes);
    return bytes.length;
  };

  // ---- Network: datagrams to a live server or to one in a worker ----------

  let inbox = [];
  let wanted = false;    // the game has asked for a server and not used it yet
  let live = null;       // the WebSocket, while the live server is in use
  let worker = null;     // the practice server, once started
  let answered = false;  // the live server has sent something on this socket

  const receive = (bytes) => {
    if (inbox.length >= MAX_QUEUED_PACKETS) inbox.shift();
    inbox.push(bytes);
  };

  const practice = (why) => {
    if (worker) return;
    const env = Object.fromEntries(params);
    if (!env.BOTS_PER_TEAM) env.BOTS_PER_TEAM = PRACTICE_BOTS;
    worker = new Worker("server_worker.js");
    worker.onmessage = (e) => receive(e.data);
    worker.onerror = (e) => { console.error("openfall: practice server failed", e.message); note("The practice match could not start."); };
    worker.postMessage({ env });
    if (document.hidden) worker.postMessage({ paused: true });
    say(why + "Practice match: you and the bots, in this page.");
  };

  const connect = () => {
    const url = params.get("server") || LIVE_SERVER;
    let ws;
    try {
      ws = new WebSocket(url);
    } catch (e) {
      practice("");
      return;
    }
    ws.binaryType = "arraybuffer";
    live = ws;
    answered = false;
    const giveUp = () => {
      if (live !== ws) return;
      clearTimeout(timer);
      live = null;
      inbox = [];
      ws.close();
      // A socket that was in use and dropped gets another chance first.
      if (answered) setTimeout(connect, 1000);
      else practice("Could not join the live server. ");
    };
    const timer = setTimeout(() => { if (!answered) giveUp(); }, LIVE_WAIT_MS);
    ws.onmessage = (e) => {
      if (live !== ws || !(e.data instanceof ArrayBuffer)) return;
      if (!answered) { answered = true; say("Live match on " + new URL(url).host); }
      receive(new Uint8Array(e.data));
    };
    ws.onerror = giveUp;
    ws.onclose = giveUp;
  };

  const host = {
    env_get: (np, nl, bp, bl) => putString(params.get(wmi.loadString(np, nl)) || "", bp, bl),
    net_open: () => {
      if (params.has("offline")) practice("");
      else wanted = true;
      return true;
    },
    net_close: () => {
      wanted = false;
      if (live) { const ws = live; live = null; ws.close(); }
      if (worker) { worker.terminate(); worker = null; }
    },
    net_send: (ptr, len) => {
      const bytes = wmi.loadBytes(ptr, len).slice();
      if (worker) {
        worker.postMessage(bytes, [bytes.buffer]);
        return true;
      }
      // Connect on the first packet, not on load. A site may load the game in a
      // hidden frame until someone presses play (OpenGame does), and a browser
      // does not run a hidden frame's animation, so the hello would come long
      // after LIVE_WAIT_MS had given up on an answer to it.
      if (wanted) {
        wanted = false;
        connect();
      }
      // Inputs repeat the two before them, so on a stalled connection it is
      // better to skip one than to queue it behind old ones.
      if (!live || live.readyState !== WebSocket.OPEN || live.bufferedAmount > MAX_UNSENT_BYTES) return false;
      live.send(bytes);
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

  // ---- Page: pointer lock and mouse travel --------------------------------

  const look = [0, 0];
  const locked = () => document.pointerLockElement === canvas;
  document.addEventListener("mousemove", (e) => {
    if (!locked()) return;
    look[0] += e.movementX;
    look[1] += e.movementY;
  });
  // Ctrl+W, with Ctrl to slide and W to run, closes the tab. The page cannot
  // refuse that, but mid-match it can have the browser ask first.
  window.addEventListener("beforeunload", (e) => { if (locked()) e.preventDefault(); });
  window.addEventListener("pagehide", () => { if (exports) exports.client_leave(exports.default_context_ptr()); });
  // A hidden page draws no frames, so a practice match waits for it.
  document.addEventListener("visibilitychange", () => { if (worker) worker.postMessage({ paused: document.hidden }); });

  const page = {
    page_pointer_lock: (want) => {
      if (!want) {
        if (locked()) document.exitPointerLock();
        return;
      }
      if (locked()) return;
      canvas.focus();
      // Raw travel, as the desktop client reads it, where the browser has it.
      // Refused (no recent click, or too soon after Esc), the next click asks again.
      const plain = () => { const p = canvas.requestPointerLock(); if (p) p.catch(() => {}); };
      const raw = canvas.requestPointerLock({ unadjustedMovement: true });
      if (raw) raw.catch((e) => { if (e.name === "NotSupportedError") plain(); });
    },
    page_pointer_locked: locked,
    page_take_look: (ptr) => {
      wmi.storeF32(ptr, look[0]);
      wmi.storeF32(ptr + 4, look[1]);
      look[0] = look[1] = 0;
    },
    page_ready: () => { noteEl.style.display = "none"; },
    page_failed: (p, l) => note(wmi.loadString(p, l)),
  };

  // ---- Sound: Web Audio voices for web/miniaudio --------------------------

  let actx = null;
  let ear = null;   // { pos, forward, inner (cosine), gain }
  const voices = new Map();
  let nextVoice = 1;
  // Browsers start a page's sound only after a click or a key.
  const wake = () => { if (actx && actx.state === "suspended") actx.resume().catch(() => {}); };
  window.addEventListener("pointerdown", wake);
  window.addEventListener("keydown", wake);

  // miniaudio's listener cone, which Web Audio lacks: full gain ahead, fading
  // to ear.gain directly behind.
  const coneGain = (p) => {
    if (!ear) return 1;
    const d = [p[0] - ear.pos[0], p[1] - ear.pos[1], p[2] - ear.pos[2]];
    const len = Math.hypot(d[0], d[1], d[2]);
    if (len < 1e-4) return 1;
    const facing = (d[0] * ear.forward[0] + d[1] * ear.forward[1] + d[2] * ear.forward[2]) / len;
    if (facing >= ear.inner) return 1;
    return ear.gain + (1 - ear.gain) * (facing + 1) / (ear.inner + 1);
  };

  const audio = {
    audio_open: () => {
      try { actx = new AudioContext({ latencyHint: "interactive", sampleRate: 48000 }); } catch (e) { console.warn("openfall: no sound", e); return 0; }
      return actx.sampleRate;
    },
    audio_close: () => { if (actx) actx.close(); actx = null; voices.clear(); },
    audio_listener: (pp, fp, up, inner, gain) => {
      if (!actx) return;
      const v = (p) => Array.from(wmi.loadF32Array(p, 3));
      const pos = v(pp), f = v(fp), u = v(up), l = actx.listener;
      if (l.positionX) {
        [l.positionX.value, l.positionY.value, l.positionZ.value] = pos;
        [l.forwardX.value, l.forwardY.value, l.forwardZ.value] = f;
        [l.upX.value, l.upY.value, l.upZ.value] = u;
      } else {
        l.setPosition(...pos);
        l.setOrientation(...f, ...u);
      }
      ear = { pos, forward: f, inner: Math.cos(inner / 2), gain };
      for (const voice of voices.values()) if (voice.pos) voice.gain.gain.value = voice.volume * coneGain(voice.pos);
    },
    voice_start: (ptr, len, channels, rate, volume, placed, x, y, z, min, max, rolloff) => {
      if (!actx || actx.state !== "running") return 0;
      const frames = len / channels;
      const data = wmi.loadF32Array(ptr, len);
      const buffer = actx.createBuffer(channels, frames, rate);
      for (let c = 0; c < channels; c++) {
        const out = buffer.getChannelData(c);
        for (let i = 0; i < frames; i++) out[i] = data[i * channels + c];
      }
      const source = actx.createBufferSource();
      source.buffer = buffer;
      const gain = actx.createGain();
      source.connect(gain);
      const voice = { source, gain, volume, pos: null };
      if (placed) {
        voice.pos = [x, y, z];
        gain.gain.value = volume * coneGain(voice.pos);
        const panner = new PannerNode(actx, {
          panningModel: "equalpower", distanceModel: "inverse", refDistance: min, maxDistance: max, rolloffFactor: rolloff,
          positionX: x, positionY: y, positionZ: z,
        });
        gain.connect(panner).connect(actx.destination);
      } else {
        gain.gain.value = volume;
        gain.connect(actx.destination);
      }
      const id = nextVoice++;
      voices.set(id, voice);
      source.onended = () => voices.delete(id);
      source.start();
      return id;
    },
    voice_done: (id) => !voices.has(id),
    voice_stop: (id) => {
      const voice = voices.get(id);
      if (!voice) return;
      voices.delete(id);
      voice.source.stop();
    },
  };

  // -------------------------------------------------------------------------

  canvas.focus();
  try {
    const setExports = wmi.setExports.bind(wmi);
    wmi.setExports = (e) => { exports = e; setExports(e); };
    await odin.runWasm("openfall.wasm", null, {
      wgpu: gpu.getInterface(), openfall_host: host, openfall_page: page, openfall_audio: audio,
    }, wmi);
  } catch (e) {
    console.error(e);
    note("Openfall could not start. " + e);
  }
})();
