# Browser build

`./build_web.sh` writes `bin/web`: the client as WebAssembly, drawn with WebGPU, and the page around it. Serve the folder over HTTP to play it (`npx http-server bin/web`, then open `http://localhost:8080`). It needs a browser with WebGPU, a mouse and a keyboard.

Building needs, besides Odin and glslang, `naga` to turn SPIR-V into WGSL: `cargo install naga-cli --version 29.0.3`. On Linux, Odin also needs `wasm-ld` (`apt install lld`). On Windows, run the script from Git Bash.

## What is different in a browser

| Desktop | Browser |
|---|---|
| `src/host_native.odin`: environment, UDP | `src/host_web.odin`: the page's address, datagrams through the page |
| `src/client/vk`: SDL3, Vulkan | `src/client/web`: canvas, WebGPU |
| `vendor:miniaudio` | `web/miniaudio`: the same generators in Odin, played by Web Audio |
| `src/server/main_server.odin` | `src/server/main_server_web.odin`, in a Web Worker |

Everything else is the same source, including the shaders: `shaders/web/compile.sh` compiles the Vulkan GLSL with `WEB` defined and translates it.

`web/openfall.js` is the page's side of all this.

- The browser keeps the Esc that releases the mouse to itself, so losing the mouse counts as pressing Esc.
- **Q crouches as well as Ctrl.** Ctrl+W closes a tab and a page cannot refuse it; while the mouse is captured the browser asks first.
- A hidden tab draws no frames. A practice match pauses; a live server drops the player after six seconds, as it does any client that goes quiet.

## Which server it plays on

The page first tries the live server at `wss://primord.io/openfall`. If nothing answers within four seconds, the server speaks another protocol version, or this visitor already has four connections, it starts a practice match: the real server in a worker of the page, with three bots per team.

The page's address takes the settings the desktop build reads from the environment, and three of its own:

| Address | Effect |
|---|---|
| `?offline` | Practice match, without looking for a server |
| `?server=wss://host/path` | Another live server |
| `?SCALE=0.5` | Canvas pixels per CSS pixel (default: at most 1). Lower is faster |
| `?BOTS_PER_TEAM=6` | Bots in a practice match |

## Live play: the gateway

A page cannot send UDP. `src/ws_gateway` is a small process that runs beside the game server and turns each WebSocket into one UDP endpoint on that machine. The game server does not change, and browser and desktop players share its matches.

```
odin build src/ws_gateway -out:bin/nexus_gateway -o:speed
```

It listens on `127.0.0.1:27016` only (`GATEWAY_PORT`) and sends to `NEXUS_PORT`. An HTTPS page may only open `wss://`, so the web server that holds the certificate passes the path on. nginx:

```nginx
location = /openfall {
    proxy_pass http://127.0.0.1:27016;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_buffering off;
}
```

Caddy: `reverse_proxy /openfall 127.0.0.1:27016`. It sends `X-Forwarded-For` by itself.

The game server gives one address at most four seats, but it sees every web player as this machine and cannot count them. The gateway does that instead: four connections per visitor, by the last address in `X-Forwarded-For`, with an IPv6 /64 counted as one. It believes the header only from this machine, and without it there is no limit. If the web server is itself behind another proxy or a CDN, have it pass on the visitor's address and not that proxy's, or all web players will share four places.

WebSockets run over TCP, so a lost packet delays the ones behind it where UDP would skip it. Both ends drop packets rather than let a queue build.

The live server has to run the same `PROTOCOL_VERSION` as the published page. Deploy the server when a change to it reaches main, or web players get practice matches until you do.

## Publishing

**GitHub Pages.** `.github/workflows/pages.yml` builds on every pull request and push to main, and publishes main when the repository variable `DEPLOY_PAGES` is `true` and Pages is set to deploy from GitHub Actions.

**OpenGame.** `opengame.json` points at `bin/web`. After a build, `opengame check .` looks for problems without uploading, `opengame dev .` plays it under OpenGame's headers, and `opengame deploy .` uploads it. Once the game is published, every deploy goes live by itself after review.
