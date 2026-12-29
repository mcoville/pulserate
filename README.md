# PulseRate

![PulseRate demo](docs/hero.gif)

**A defibrillator for your LLM.** PulseRate is a Windows desktop instrument that measures local
token-generation speed — styled as a medical monitor. Charge the paddles, press Run, and watch
the patient's heartbeat follow the token rate (20 tok/s per beat, peaking at 60 BPM) while the
monitor streams live tok/s, TTFT, and per-run vitals. When no run is active the trace settles to
a flatline. Written in [Blood](https://blood-lang.org) — no GC, zero unsafe, one 3.7 MB exe,
zero runtime dependencies.

No server? Flip on **DEMO mode** (play-icon button, top right) and the full instrument runs
against a synthetic patient — charge-up, discharge flash, ECG, chips, summary, history. Handy
for trying the UI in 30 seconds, or for screenshots. The speaker-icon button next to it enables
the heartbeat beep (900 Hz, one per QRS peak, synced with the trace glow and heart pulse).

## What it measures, honestly

- **Server timings are authoritative.** Where llama.cpp/Basalt report `timings`, PulseRate uses
  them for prompt/predict rates. The live ECG number is client-side wall-clock decode rate.
- **TTFT = time to first *token*** (not first byte), measured on the streamed response.
- **Cache-busting:** every measured run carries a fresh nonce, and a warmup run is discarded —
  so you're measuring generation, not prompt-cache hits. The warmup happens during the
  defibrillator charge (watch the ECG come alive while the paddles charge), and if the server
  doesn't answer, the charge aborts with a notice instead of a mysterious hang.
- **Server-lost notice:** while idle, PulseRate health-pings the server every few seconds. Stop
  your server and a red "Server lost" notice appears within ~10 s; start it again and the app
  re-detects automatically.
- **Chat vs Native:** llama.cpp's native `/completion` and OpenAI `/v1/chat/completions` are
  different code paths, switched by the CHAT/NATIVE toggle; PulseRate labels every run with its
  mode (the llama router is forced to chat — native streaming through the router stalls). The
  SWEEP toggle beside it runs a prefill sweep: prompt-only throughput at 256 / 1024 / 4096 tokens.
- **Calm heartbeat:** 20 tok/s maps to 1 beat/s (60 BPM), with 1 Hz as the ceiling so fast
  runs keep generous space between peaks (floor 0.25 Hz; charging adds a bounded rise).
  The rate is smoothed/fixed to wall time so speed fluctuation never makes the trace jump;
  it ramps up for a run and bleeds to zero (flatline) when no run is active. The ECG sweep
  (bold 2x QRS peaks with a beep-synced leading-edge glow), header heart and beep
  (900 Hz pulse at each QRS peak) share one integrated phase. If no token arrives
  for 5 s mid-run, the monitor goes **Code Blue** (blinking alarm).

## Supported servers (auto-detected on launch)

| Server | Detection | Modes |
|---|---|---|
| Basalt | `/health` service marker | chat |
| llama-server (standalone) | `/props`, no Basalt marker | chat + native |
| llama.cpp router | `/props` role=router | chat, with model picker |

Point it at `http://127.0.0.1:9931`, hit **Detect** (or just launch — it auto-detects), pick a
model in router mode, and press **Run** (or the spacebar, or click the charge lamp). Hover any
icon — power, copy, share, demo, sound, switches — for a tooltip. The monitor dims itself when
idle, and window sizes are remembered between launches.

![Model picker](docs/model-picker.png)

## History

Every run is recorded (dated EST like `29-DEC-26 09:42:18 AM EST`, model, quant, server + build,
tokens, medians) to `%LOCALAPPDATA%\PulseRate\history.jsonl`. The History window is a sortable,
filterable table (model / server / date; click Date/Pred/TTFT headers to sort) with:

- per-row **copy** (markdown to clipboard) and **share** (styled HTML vitals card)
- **Export** to JSON, Markdown, or CSV (files land in `%LOCALAPPDATA%\PulseRate\exports\`)
- **Archive on/after** a date (calendar picker built in, or type `29-DEC-26`) → CSV export,
  then removal from history

![History](docs/history.png)
![Archive date picker](docs/calendar.png)
![Shared vitals card](docs/share-card.png)

## Build

Pinned toolchain: **Blood 0.0.26** + portable **LLVM 23.1.7**, Windows x64.

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1
```

…or by hand: install Blood (`https://blood-lang.org/install.ps1 -Version 0.0.26`), put a recent
Clang/LLVM on PATH, then:

```powershell
blood build pulserate.main -o pulserate-ui.exe
blood test   # 10 unit tests (quant detection, EST/calendar helpers, medians, export formats, history parsing)
blood check; blood lint
```

To build the Windows installer (NSIS 3.x required — `winget install NSIS.NSIS`):

```powershell
powershell -ExecutionPolicy Bypass -File .\installer\build-installer.ps1
```

This builds `pulserate-ui.exe` (if needed) and `dist\PulseRate-Setup-<version>.exe`. The installer
is per-user (no admin prompt): it installs to `%LOCALAPPDATA%\Programs\PulseRate`, adds Start
Menu shortcuts + an optional desktop shortcut, registers Add/Remove Programs, and ships an
uninstaller that leaves your run history/exports in `%LOCALAPPDATA%\PulseRate` untouched.
The app icon and PE version info (`0.1.0`) are embedded in `pulserate-ui.exe` via
`package.blood`'s `windows` block.

A prebuilt `pulserate-ui.exe` and `PulseRate-Setup-<version>.exe` are attached to each GitHub
Release — no toolchain needed to try it. Build outputs (`*.exe`, `dist/`) are gitignored and not
committed; CI runs the same check/lint/test/build steps and uploads both artifacts on Windows
(`.github/workflows/build.yml`).

## How it's built (in Blood)

- **Architecture:** retained-mode `ui.app.Runner` with two windows (monitor + history) sharing
  one `AppState`. All HTTP runs in a forked session thread (`pulserate.bench.session`); the UI
  thread polls events every 50 ms while busy and owns files, clipboard, and timestamps —
  because Blood worker threads can't reach non-shareable extern services. The session also
  handles idle health pings (server-lost detection) and the charge-phase warmup.
- **Files:** `main.blood` (shell, charge/Code-Blue logic, message handling, calendar state),
  `painters.blood` (canvas ECG/icons/buttons, tooltip chips, beat-rate mapping),
  `history.blood` (table window + date picker), `bench.blood` (detection, streaming
  measurement, demo session, history store, exports, calendar helpers), `installer/` (NSIS
  script, branding assets, `build-installer.ps1`).
- **ECG:** two half-canvases (256-stroke canvas budget), 10 s trace window, clamped
  beat-rate mapping (see above).
- **Safety net:** Blood's compile-time ownership + capability system — the session thread gets
  `http.Client` only; the UI thread gets `Fs`/`Env`/`Clock`. Nothing is `unsafe`.

`SPIKE.md` is the chronological build log, including the simulator showdowns (Basalt, standalone
llama-server, llama router) and the measurement caveats above. Maintainers/agents: see
`AGENTS.md` for build commands, invariants, and testing pitfalls.

## License

MIT — see `LICENSE`.
