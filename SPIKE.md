# Step 1 spike — Blood on Windows + local servers (2026-12-29)

Verdict: **GO.** Blood 0.0.26 builds native Windows GUI apps (`pkg/ui`) and talks to the
running Basalt server over HTTP, including streaming. All three entry points in this
repo were built and run here: `pulserate.main` (UI), `pulserate.probe` (buffered
HTTP), `pulserate.streamprobe` (streaming HTTP via Reactor).

## Toolchain installed (was missing)

- Blood **0.0.26** (`#2be6ca2d`) from the official Windows zip, SHA-256 verified
  (`99ce7544…c1e6`), installed per-user to `%LOCALAPPDATA%\Programs\Blood` via the
  release `install.ps1`. No admin needed.
- Clang/lld-link were **not** present (VS 2026 BuildTools + Windows SDK 10.0.26100 +
  MSVC 14.52 were). Installed **LLVM 23.1.7 portable tarball**
  (`clang+llvm-23.1.7-x86_64-pc-windows-msvc.tar.zst`) extracted to
  `%LOCALAPPDATA%\Programs\LLVM\…\bin` and added to user PATH — avoids a machine-wide
  winget install/UAC. Note: the tarball's zstd frame window is so large that both
  bsdtar and python-zstandard reject it with default limits; extract via
  `zstandard.ZstdDecompressor(max_window_size=2**31)` streaming into tar.
- Pin Blood 0.0.26: pre-alpha, no backward compatibility before 1.0. `package.lock`
  locks deps to `v0.0.26`.

## Windows UI — PASS

`ui.app.run` + `ui.WindowHost` + `ui.kit.switch` rendered correctly (Direct3D/DirectWrite
backend), window title set, clean close → exit 0. Deps needed in `package.blood`:
`ui` (direct, `allow_ffi`, callback `blood_ui_live_relayout_cb`) **and** `ui.app`
(direct, `allow_ffi`) — not just `ui.app` alone, since `main` references `ui.WindowHost`.
Grants must be added *after* the Dep exists (validator rejects grants for non-existent
edges); `blood pkg add` is chicken-and-egg here, so deps were hand-written then locked.

## HTTP — PASS, with one mandatory config discovery

Both clients **fail closed on cleartext HTTP and private IPs by default**
(`RequestError.Insecure` / `PrivateAddress`). For localhost benchmarks the config must
explicitly set `allow_http: true, allow_private_ips: true`:

- Buffered: `http.ClientFetch(ClientFetchConfig { allow_http: true, allow_private_ips: true })`
  → `http.Client.execute(req)?.text()?`, JSON via `std.json.Cursor`.
- Streaming: `http.Client.Reactor(ClientReactorConfig { allow_http: true, allow_private_ips: true })`
  (needs `std.sys.Host, std.tasks.PoolTasks, http.DnsLookup`) → `http.Client.open(req)?`,
  `http.OpenedResponse.into_parts`, `defer http.Client.close_body_quiet(move handle)`,
  loop `http.Client.read_body(mut handle, n)?` until `chunk.done`.
  (`body`/`handle` must flow through the `defer … close_body_quiet` pattern — a plain
  close after the loop is rejected by the ownership checker.)

## Servers on this machine

Both default to **127.0.0.1:9931** — only one can run at a time; the app must take a
configurable base URL and auto-detect the kind.

### Basalt v0.11.0 — running now (verified)

- `C:\applications\basalt\bin\basalt.exe serve` + Python wrapper on 9931.
  Model `qwen4` = `Qwen4-35B-A3B-NVFP4.basalt`, KV int8, ctx 262144, grammar on.
- `GET /health` → `{"service":"basalt","loaded":true,"model":"qwen4",…}` — detection key.
- `GET /props` works; `build_info: "basalt 0.11.0"`. `GET /v1/models` works.
- **No `/completion` (404).** Use `POST /v1/chat/completions`.
- Non-stream responses carry **`timings`** (llama.cpp-shaped: `prompt_per_second`,
  `predicted_per_second`, `prompt_ms`, `predicted_ms`, `cache_n`, `draft_n`, …)
  **and `usage`** (`prompt_tokens`, `completion_tokens`, cached/reasoning detail).
- Streaming (`stream:true, stream_options.include_usage:true`): final content chunk
  carries `timings`; a following chunk carries `usage`; then `[DONE]`.
  The **first chunk is an empty role delta** — TTFT must be timed to the first
  *content* delta, not the first byte/chunk (first chunk ≈15 ms vs first content ≈0.5 s
  in probes).
- Short-run spot values (32–64 tok, noisy): predicted 76–131 tok/s, prompt 21–115 tok/s.
  Final app must use longer generations + multiple runs and report medians.

### llama-server (llama.cpp build 13800) — not running (GPU full)

- `C:\Users\covil\llamacpp-cuda\bin\llama-server.exe`, launch scripts default to
  **127.0.0.1:9931**, `-np 1`, CUDA, MTP spec decoding, KV q4_0, ctx 131072.
- Basalt currently holds 15.3/16 GB VRAM (725 MB free) — a second model cannot be
  loaded alongside it, so llama-side shapes are **not yet verified**:
  native `POST /completion` (incl. streaming `content`/`stop` chunks) is proven by the
  existing `llama-server-evaluation` Python benchmark, but whether llama's
  `/v1/chat/completions` also returns `timings` is still open. Verify both when Basalt
  is stopped and llama is up; the app should support *native* mode (llama only) and
  *chat* mode (both), auto-detected via `/health` + `/props`.

## Step 2 design consequences

1. Server-kind detection from `/health` (`service:"basalt"`) and `/props` (`build_info`).
2. Gold measurement = server `timings.predicted_per_second` (both servers, chat mode for
   Basalt); client-side per-content-chunk timestamps for TTFT and live tok/s.
3. Reactor streaming client with `allow_http`/`allow_private_ips`, SSE line parsing per
   read chunk; buffered ClientFetch only for `/health`/`/props`/`/v1/models` probes.
4. Benchmark core decoupled from UI (fake-clock/loopback testable), cross-checked
   against `benchmark_llama.py` numbers on the same server.

## Step 2 — headless benchmark core vs Basalt (2026-12-29)

`bench.blood` (`pulserate.bench.main`, builds to `bench.exe`): detects service/model
from `/health` + `/v1/models`, runs 1 discarded warm-up + N streamed chat runs
(defaults: `bench.exe [base] [runs] [max_tokens]` = 9931 / 5 / 256), and reports
per-run + median server `timings`, client TTFT (first *content* delta), and client
wall decode tok/s. Basalt timings are parsed from the finish chunk, usage from the
final chunk; per-run failures are caught and reported, unreachable server exits 1
with a readable message. `blood test` (median unit test), `check`, and `lint` all pass.

Critical detail: **identical repeat prompts hit Basalt's prefix cache**
(`cache_n` 33–37 of 38, TTFT collapsed 483 ms → 74 ms). Each run now embeds a
per-run nonce in the prompt, which keeps `cache_n=0` and TTFT/prompt numbers honest.

Reference numbers (Qwen4-35B-A3B NVFP4, 47-token prompt, 256 tok generations):
Blood median predicted **101.4 tok/s**, prompt 95.9 tok/s, TTFT 610 ms.
Independent Python streaming cross-check, same payload: predicted **99.4 tok/s**,
prompt 103.7 tok/s, TTFT 580 ms — agreement within run-to-run noise (±2% decode).
Client wall decode tok/s runs ~4% above server `predicted_per_second`
(first→last content-event window excludes the first token's decode slot).

## Step 3 — GUI wired to the bench core (2026-12-29)

`main.blood` (`pulserate.main` → `pulserate-ui.exe`): PulseRate window with server
URL / runs / max-tokens fields, Detect / Run / Cancel buttons, progress bar, live
run line (events, TTFT, live tok/s), per-run results, and a summary line.

Architecture (all HTTP off the UI thread):
- `main` provides `ui.WindowHost + std.sys.Host + PoolTasks + DnsLookup + Reactor`
  and forks `pulserate.bench.session` inside a `scope`. The session owns the
  Reactor client and loops on a `Control` channel (Detect/Start/Cancel),
  streaming `BenchEvent`s (Detected, Progress per chunk, RunDone, RunFailed,
  Summary, Cancelled) back over a second channel.
- Runner state must be `Discard`, so channels cannot live in `AppState`; the
  inline `on` closure captures the event receiver, control sink, and cancel
  flag (`Shared<Atomic<u64>>`, checked per chunk in `run_once_ex`) directly.
  UI polls events with `Cmds.after(50ms, Poll)` while busy.
- Ownership lessons: fork captures are by-view for shareable handles; a linear
  value created inside the fork (e.g. `flag.share()`) must be consumed by a
  `move` param released by `defer` in the worker.

Verified live via UI Automation + screenshots: initial render; Detect →
`service=basalt model=qwen4`; Run (5×256) with live progress observed mid-run →
Summary median_predicted=301.9 tok/s (server currently fast, cf. rename note);
Cancel mid-run → `Cancelled`; dead-URL Detect → `Detect failed`.
Shutdown: window close initially deadlocked (join waited on session `recv`
while main still held the last control sender) — fixed by releasing the
control sink before `join_ok`. Idle close now exits in ~42 ms, mid-run close
in ~102 ms, both code 0. `blood test`/`check`/`lint` clean (0 findings).

## Step 4 — run history, clipboard copy, JSON/Markdown export (2026-12-29)

Storage: append-only JSON Lines at `%LOCALAPPDATA%\PulseRate\history.jsonl`
(atomic rewrite per append). Each record captures: RFC3339 UTC timestamp + unix
time, base URL, server (`basalt`), server version/build from `/props`
`build_info` (`basalt 0.11.0`), model id, full model path, parsed quant
(`NVFP4` from the filename; generic Q/IQ/NVFP/FP segment fallback for GGUF
names later), prompt/completion token counts, runs requested/sampled,
cancelled flag, and median predicted/prompt tok/s, TTFT, decode-wall tok/s.
Partial (cancelled) batches with ≥1 completed run are saved too.

UI: History section (newest first, last 10, scrollable) with a Copy button per
row (Markdown text via Windows `clip.exe` spawned from the UI thread — the
worker thread cannot reach `std.sys.Process`, `Fs`, `Env`, or `Clock` extern
services, all verified by `worker_violation`; those stay on the main thread:
history load/append, exports, clipboard, timestamps) and Export JSON /
Export Markdown buttons writing timestamped files to
`%LOCALAPPDATA%\PulseRate\exports\`. Recommendation implemented: JSONL for
storage (crash-safe appends), pretty JSON array for machine exchange,
Markdown for humans/clipboard.

Verified end-to-end via UI Automation: fresh run appended the record above
(median_predicted 309.9 tok/s in that session); relaunch loaded
`History (1 runs)`; Copy put the exact Markdown block on the clipboard
(confirmed with `Get-Clipboard`); both exports wrote valid files (JSON parses
as a 1-entry array with all fields). `blood test` (quant + JSON roundtrip
tests added), `check`, `lint` clean.

## Step 5 — multi-window history table, EST dates, heart-monitor GUI (2026-12-29)

App migrated from single-window `ui.app.run` to `ui.app.Runner` (`Win { Main,
History }`): the shell declares windows per turn (History only when
`show_history`), a 100 ms `every` timer drives `Poll`, Main's `on_close`
delivers `QuitApp` → `Cmds.quit()`. Close semantics that matter: with History
open, closing Main quits the app; closing History alone returns to Main.
(`Process.MainWindowHandle` switches to the newest window — automation must
address windows by their UIA handles.)

History window: filter fields for model / server / date (case-insensitive
substring, `history_matches` in bench.blood), Clear filters, live
"n of m runs" count, Export JSON/Markdown, status line, and a table
(Date (ET), Server, Model, Quant, Runs, Prompt, Compl, Pred tok/s, TTFT,
per-row Copy), newest first in a scroll area. Dates render via
`format_est(unix, tz_offset)` as `29-DEC-26 09:42:18 AM EST` (DST-aware
offset captured from `Clock.zone_offset` at run start, stored per record;
loader tolerates pre-tz records with an EST default).

Main window heart monitor: a `ui.canvas` ECG (procedural P/QRS/T waveform,
beat rate and amplitude scale with live tok/s) on a dark grid panel with a
big `TOKEN RATE` numeral, a pulsing parametric heart (filled triangle fan),
and a cyan speed-history sparkline along the bottom (ring buffer in state,
pushed per Poll tick, decaying when idle). Canvas stroke budgets are real:
keep total strokes well under ~500/frame (trace step 3px, history decimated).

Verified via UI Automation + screenshots: Detect/Run/Cancel regression,
live ECG + heart during a run, history window open/filter (0-of-n + empty
message, Clear restores), per-row Copy (clipboard contains the ET line),
close-History → Main stays, close-Main (History open) → clean exit 0.
`blood test` (EST/EDT + filter tests added), `check`, `lint` clean.

## Step 6 — llama-server support (2026-12-29)

Verified against the user's running `llama-server.exe` (b13800,
Muse-Glimmer-1.5-30B UD-IQ2_XXS, alias Muse-Glimmer-IQ2_XXS, draft-dflash2)
on 9931. Detection is endpoint-based, so `llama-server`, `llama serve`, and
router mode all work: kind from `/health` `service` field (absent ⇒ llama),
version/quant from `/props` (`build_info` → `llama b13800-3234c400b`,
`model_ftype` first token → `IQ2_XXS`, falling back to filename parsing),
model id from `/v1/models` first entry. Basalt detection unchanged.

Modes: chat (both servers; llama chat returns `timings` too) and native
`POST /completion` with `ignore_eos` + `cache_prompt:false` (llama only;
payload also carries `model` for router compatibility). A "Native
/completion (llama)" switch on the main window selects it (default on;
Basalt always falls back to chat). Each history record stores `mode`;
the history table gained a Mode column. Native prompt is the raw counting
text (~21 tok) vs chat's templated prompt (~172 tok incl. reasoning
tokens for this model) — numbers are not cross-mode comparable, hence the
label.

Measured on llama (5×256): native median 54.4 tok/s predicted / 103.6
prompt / TTFT 211 ms; chat median 31.3 / 92.2 / 429 ms. History filters
verified across mixed data (14 records: server=llama → 2, server=basalt
→ 12, model/date filters compose, Clear restores). CLI bench remains
chat-mode. `blood test`/`check`/`lint` clean.

## Step 7 — responsive layout, window persistence, mechanical buttons, vitals UI (2026-12-29)

- History table rebuilt on `ui.grid` with `GridTrack.Fr` proportional
  columns, so it scales with the window; the ECG canvas width follows
  `View.width()` (minus padding) the same way.
- Window sizes persist to `%LOCALAPPDATA%\PulseRate\window-state.json`
  (capture via `Shell.on_change` WindowInfo, saved on quit/history-close;
  tolerant loader with defaults). Round-trip verified: resized to
  949x785 / 1239x685 client logical, relaunched at exactly those sizes,
  file unchanged after a second quit (no drift).
- Buttons are now mechanical push-buttons: dark bezel frame (asymmetric
  padding that "sinks" when pressed, drop shadow), glossy red gradient face
  (`ui.Gradient`, hover/pressed colors, pressed opacity when disabled).
  The Run button reads as physically held-in while a benchmark runs;
  Cancel is the pressed abort while busy.
- The plain status/results text block became a vitals panel: colored
  status dot + status, a mono CHART line (server/version/model/quant/URL),
  big tabular PREDICTED / PROMPT / TTFT / MODE readouts, per-run chips
  (latest highlighted in red), and an animated live ticker.
- Canvas stroke budget is finite (~500/frame): trace step 3px, history
  sparkline decimated ×3, heart drawn last as a parametric filled fan
  (bezier strokes didn't render reliably).

Note: `main.blood` was briefly truncated to 0 bytes by a cp1252 write in a
patch script (the ● glyph); it was rewritten cleanly from scratch with all
features, verified by full rebuild + E2E. `blood-lint.json` allows the
`swappable_str_params` advice for `stat_block`. Gates: test/check/lint clean.

## Step 8 — main-screen instrument redesign (2026-12-29)

- Header: red-gradient panel with a pulsing parametric heart (canvas),
  40pt PULSERATE wordmark, mono tagline, and a live Eastern clock
  (`format_est(now, tz)`, refreshed every 100 ms tick; initial values
  seeded in `main` so there is no epoch flash).
- Fields: SERVER URL / RUNS / MAX TOKENS are now labeled clusters with
  dark inset chrome and tabular-mono text. The old kit switch became a
  mechanical MODE toggle button (`MODE: NATIVE` sunk-in while selected).
- Buttons: labels centered (`text_align: .Center` on the shared face
  style, now also on history-window Copy buttons).
- View-history is now an instrument cluster: rotating-hand clock icon
  (canvas), red HISTORY push-button, and an LCD-style counter (dark inset,
  green tabular digits) showing the exact history count.
- Run display became a vitals panel: colored status dot + status, mono
  CHART line, big PREDICTED/PROMPT/TTFT/MODE readouts (live while running,
  last-run values when idle), per-run chips with the latest highlighted,
  and an animated live ticker. Old plain text lines removed.

Note: `main.blood` was lost to a cp1252 patch-script write (0-byte file)
and rewritten cleanly in full; rebuild + all E2E checks pass after.
`blood-lint.json` allows `swappable_str_params` for `stat_block`.

## Step 9 — llama.cpp router support + history header upgrade (2026-12-29)

User switched 9931 to the llama.cpp router (`llama.exe service`, b13800):
11 catalog models, gpt-oss-20b Q4_K_S loaded (later joined by
ISTA-DASLab Qwen3.8). Router specifics handled:
- Detection: `/props` `role: "router"` -> server label `llama-router`;
  loaded model = first `/v1/models` entry with `status.value == "loaded"`
  (standalone servers have no status -> first entry). Limitation: with
  several models loaded the choice is deterministic but arbitrary — a
  model picker is the top roadmap item below.
- Native `/completion` streaming through the router stalls badly in the
  Reactor client (TTFT ~9.6s, burst trickle, >120s for 5x256; a
  `stop:true` break helps termination but not delivery), while chat
  streaming through the router is fluid. Router therefore forces chat
  mode (recorded as such); standalone llama-server keeps native.
  Termination also breaks on native `stop:true` chunks now.
- Quant: props `model_ftype` no longer trusted over the model id;
  `quant_of` fallback now requires digit-after-prefix segments
  (fixes `Qwen3` false positive -> `unknown` for the ISTA GSQ/MTP build).

History header rebuilt as an instrument panel matching the main header:
gradient panel, canvas clock icon (rotating hand), RUN HISTORY wordmark,
live matched/total counter, labeled inset filter fields, mechanical
Clear/Export buttons, status line. Verified: router GUI run completes
in ~36s (chat-forced), entry recorded `llama-router`/chat/quant unknown
for ISTA; filters still compose across basalt + llama + llama-router
records (19 entries). Gates clean.

## Roadmap recommendations (prioritized, not yet implemented)

1. **Model picker for router mode** — list `/v1/models` (loaded ones
   flagged) as selectable chips in the main window; Start carries the
   chosen id. Resolves today's ambiguity when several models are loaded,
   and lets the user measure any catalog model (router loads it on
   demand). Small extension of existing Detect/Start plumbing.
2. **Compare two history entries** — checkboxes on rows, diff panel
   (tok/s delta %, TTFT delta) and/or overlaid predicted-speed sparkline.
   Data is already in the records; pure UI + fmt work.
3. **Re-run from history** — a "Re-run" button per row that loads the
   entry's base URL/mode/settings into the main form and starts a run.
   Trivial given records store base_url and mode.
4. **Delete/clear history** — per-row delete + clear-all (with the JSONL
   rewritten atomically). Currently append-only with no pruning path.
5. **Sortable columns** — click a table header to sort by date/predicted/
   TTFT. Draw-time sort of an index list; cheap.
6. **CSV export** — third format next to JSON/Markdown for spreadsheets;
   serializer is a one-liner over the same records.
7. **Prefill sweep benchmark** — vary prompt length (100/1k/4k tokens)
   as a run type, recording prompt_tokens per run. Reuses the streaming
   core; schema already fits. (From the original step-2 plan.)
8. **Trend sparkline in the history header** — predicted tok/s over the
   last N runs for the filtered model, drawn on the existing canvas
   machinery. Pure draw work from loaded records.
9. **Concurrency check (1/2/4)** — parallel runs to expose slot queueing
   on `-np 1` servers; needs parallel session runs, so medium effort.
10. **GPU snapshot at run time** — capture `nvidia-smi` name/VRAM/util
    into the record (UI thread process spawn, like the clipboard path).
    Useful context when speeds drift between sessions.

## Step 10 — CSV export, archive-by-date, sortable columns, prefill sweep (2026-12-29)

- CSV export (history window): RFC4180-style quoting, ET timestamp column,
  all record fields; writes `pulse-history-<stamp>.csv` under exports/.
- Archive: date field (default today, formats `29-DEC-26` or `2026-12-29`,
  ET midnight threshold via Hinnant civil math) + Archive button exports
  records on/after the date to `pulse-archive-<stamp>.csv` THEN rewrites
  history.jsonl without them (atomic write; in-memory list updated only
  on success). Verified end-to-end (25 runs archived, history emptied,
  archive CSV verified, backup restored afterwards).
- Sortable columns: Date / Pred tok/s / TTFT headers are clickable
  (arrow indicator, click toggles direction), ordering via
  `bench.sorted_indices` bubble sort over a display index list.
- Prefill sweep: SWEEP toggle runs 256/1k/4k-token prompts (filler +
  counting tail) with 64-token generations; one history entry per size
  (`kind: "prefill"`, shown as `pre·<mode>` in the table). Each run uses
  a fresh nonce-first prompt so prefix caching cannot shrink the
  measured prompt. Two bugs found while verifying: (1) the sweep prompt's
  literal newline inside JSON broke requests — prompt text is now
  JSON-escaped (backslash/CR/LF/quote), and bench/main sources normalized
  to LF (a CRLF inside a string literal had smuggled a raw CR into the
  payload); (2) native streaming through the llama router stalls in the
  Reactor client, so router mode forces chat (see step 9).
- Main screen: the HISTORY text button is gone — the clock icon + LCD
  counter cluster itself is the click target (on_click on the instrument
  column). The MODE toggle is a mechanical push-button and disables
  (dimmed + handler-guarded) when the detected server is Basalt; its hint
  text is dynamic (Basalt / Router-chat-forced / llama-server).

Verified: sweep lands per-size prefill entries (native standalone:
281 prompt tok, 1229 tok/s prompt, 66.7 tok/s predicted for 256);
sort by Pred puts the 530.5 tok/s Basalt run first; CSV/archive files
correct (26 lines incl. header for 25 records). Gates: test (8),
check, lint (0 findings) clean.

## Step 11 — main-screen instrument redesign + history polish (2026-12-29)

- Fields: SERVER URL / RUNS / MAX TOKENS now share one row (URL takes the
  remaining width, runs/tokens are compact fixed clusters), all with
  micro-labels and dark tabular-mono insets matching the vitals panel.
- Mode: the kit switch became a real toggle switch (canvas track + knob,
  CHAT/NATIVE labels either side, all three clickable). It disables
  (greyed, handler-guarded) when the detected server is Basalt, and the
  hint text is dynamic per server kind. Sweep is a matching mechanical
  toggle-button beside it.
- Buttons: labels centered everywhere (`text_align: .Center` on the
  shared push-button face and the history mechanical style).
- History button: text button removed; the clock-icon + LCD counter
  cluster IS the button (`on_click` on the instrument column), counter
  still live-updates from `history.len()`.
- History window: header is a full instrument panel (gradient, clock
  icon, RUN HISTORY wordmark, matched/total big numeral); status is a
  console bar (`> Idle █`, mono, blinking cursor driven by the tick);
  Clear filters aligns with the field row (row align End); archive
  date field is compact (190px) and right-aligned next to its button;
  row copy actions are icon-only buttons (canvas two-documents glyph
  over the red face, header cell blank).

Verified via UI Automation + screenshots: idle main (one-row fields,
toggle ON, instrument counter = file count), toggle flips via label
clicks, history opens from the instrument, copy-icon click puts the
newest entry's Markdown (with ET line) on the clipboard, close
sequences exit 0. Gates clean.

## Step 12 — power buttons, icon-only history instrument (2026-12-29)

- Main header and History header each gained a canvas power icon
  (arc + stem, red on dark bezel) in the top-right: main power quits
  the app (`QuitApp` + `Cmds.quit()`), history power closes only the
  history window (`CloseHistory`). Verified each path incl. clean exit 0
  with History open.
- History instrument on the main screen is now icon + LCD counter only
  (HISTORY text label removed); the whole cluster remains the
  `OpenHistory` click target.

Suggested next UI work (not yet implemented): (1) defibrillator-style
charge-up Run button with discharge flash into the ECG; (2) quant as a
blood-type badge ("patient card" styling in CHART line + table);
(3) Code Blue alarm state when token flow stalls mid-run (trace turns
blue, alarm banner, heart flashes until cancel/complete).

## Step 13 — defibrillator charge, blood-type quant badges, Code Blue (2026-12-29)

- Run is now a two-step defibrillator: click Run to charge (~1.25s,
  button label shows CHARGING %, charge arc sweeps on the button's right
  edge, heart rate rises with charge), click again/Cancel to abort;
  at 100% it discharges (white flash across the ECG, `flash` decay in
  the painter) and the benchmark starts via the shared `begin_run`.
- Quant is a blood-type badge: red pill tag in the CHART line and every
  history Quant cell (grey pill for `unknown`).
- Code Blue: if a run stalls (no Progress events for >3s after >20
  tokens), the trace turns blue, the heart strobes, and a flashing
  alarm banner (`CODE BLUE — TOKEN FLOW STALLED · press Cancel`)
  appears in the vitals panel. Logic verified by inspection; not
  live-triggered (no stall occurred during testing).
- ECG slowed and enlarged: beat freq clamp 0.7–2.4 Hz (scaled by live
  tok/s + charge), peak amplitude up to ~64px, wider QRS complex,
  4-second visible window. Canvas width already tracked the window via
  `View.width()`; trace now fills it at all sizes.

Verified: charge label/arc mid-charge screenshot, discharge into a
native run completing at 67.6 tok/s median, badges in CHART line and
table Quant column, history opens from the instrument counter.
Gates: test (8), check, lint clean.

## Step 14 — Code Blue false-trigger fix (2026-12-29)

The alarm flickered during normal runs: the stall threshold was 30 Poll
ticks (~1-1.5s at the combined 50ms/100ms Poll rate), shorter than
legitimate prefill gaps between runs, and the banner blinked at ~4Hz.
Fix: stall detection is now wall-clock based (perfNow, 5s silence after
>20 tokens of the current run), gated by an `awaiting_token` flag that
is set at run start, on warmup progress (run_idx 0), and on each
RunDone — so prefill/warmup/between-run gaps can never alarm. Entry is
latched for 3s (`code_blue_until_ns`) and the banner blinks at 1s
period. Verified: full native run (charge -> Done, 61.3 tok/s median)
with zero Code Blue assertions in 3s UIA polls; genuine stalls still
alarm after 5s of silence mid-generation.

## Step 15 — auto-detect on launch + bulb lamp Run control (2026-12-29)

- Startup now sends a Detect control request before the first frame
  (state starts `busy`/`Detecting...`), so CHART populates itself when
  a server is listening on the default URL; Detect button remains for
  re-detects after URL changes or server switches.
- The Run control is now `[Run] [bulb]`: a plain "Run" push-button
  (charge % removed from the label) beside an always-visible canvas
  bulb lamp. Bulb level: 0 dim when idle, follows charge 0->1 while
  charging (fill mixes dim->lit amber, rays appear past 45%), stays
  fully lit while a run is busy, dims again when inactive. Clicking
  the bulb itself also triggers Run/charge.
- Verified: launch auto-detects gpt-oss (badge + CHART populated with
  no click), mid-charge screenshot shows ~63% lamp, lit screenshot
  during run, dim again at Done. Gates clean.

## Step 16 — full-width ECG, slower/bigger peaks (2026-12-29)

The single monitor canvas was silently truncating its trace at ~50-75%
of the width: `ui.canvas.CTX_STROKES = 256` per canvas box, and at wide
window sizes the trace alone needed ~300 segments. The monitor is now
two half-width canvases side by side (the documented workaround), each
with its own stroke budget, phase-continuous via a global x offset, an
adaptive trace step (max(3px, half/165)) and decimated history graph —
full-width trace at any window size. Beat rate slowed (0.7-2.4Hz) and
peak amplitude raised with sqrt scaling (6 + sqrt(norm)*58 + charge*10)
so mid-range speeds show bold QRS spikes. Verified mid-run at restored
949px window: trace spans edge to edge, bulb lit, clean exit.

## Step 17 — literal BPM heartbeat mapping (2026-12-29)

Beat frequency is now literally tok/s / 60 (1 tok/s = 1 beat/min):
68 tok/s shows ~1.1 beats/sec with tall QRS spikes across the 4-second
window; idle (0 tok/s) is a true flatline. Charge adds up to +1.5Hz of
anticipatory racing (max 10Hz cap). The header heart syncs to the same
rate with a 0.5Hz resting minimum so it never looks frozen. Verified
by screenshots at idle (flatline, dim bulb) and mid-run (~68 BPM).

## Step 18 — slower ECG scroll, seam continuity (2026-12-29)

Visible window widened from 4s to 10s of trace (same literal BPM rate,
half the scroll speed, beats ~2.5x wider apart). The mid-monitor
flicker on the blue history line (and a faint break in the main trace)
was the seam between the two half-canvases: neither half drew the
segment crossing the boundary. The right half now starts its trace one
step before the seam, and the history graph carries its previous point
across, so both lines are continuous edge to edge. Verified by
screenshot mid-run at ~69 tok/s (~1.1 beats/sec, calm spacing, no
visible seam in either line).

## Step 19 — OSS polish: demo mode, model picker, share cards, beep, module split, repo pack (2026-12-29)

- Demo mode: synthetic forked session (fake BenchEvents, lifelike 165-255 tok/s wobble)
  records real history entries tagged server="demo". Verified E2E (summary + JSONL).
- Router model picker: detect_models() lists /v1/models (loaded flags); chips row
  (green=loaded, red=selected); selection overrides model_id for the run, quant re-derived.
  Verified against an alt-port router on 9941: clicked Qwen2.5-14B chip -> router loaded
  it -> entry recorded with that model + Q4_K_M. (Alt router stopped afterwards.)
- Share card: per-row share icon exports a styled HTML vitals card (ECG polyline, big
  tok/s, stat grid) to %LOCALAPPDATA%\PulseRate\exports\pulse-card-*.html. Verified by
  click + headless Edge render screenshot.
- Heartbeat beep: WinBeep extern service (MessageBeep via FFI grant) synced to live
  tok/s; SOUND toggle, default off. Spacebar = Run shortcut. Monitor dims after ~60s idle.
- Module split: painters (ECG/icons/buttons) -> painters.blood, history table ->
  history.blood (same namespace; priv->fn; bool_param_flag lint allowance added).
- Repo pack: README (hero GIF assembled with ffmpeg from real screenshots), MIT LICENSE,
  setup.ps1 (pinned Blood 0.0.26 via blood-lang.org/install.ps1 + portable LLVM 23.1.7),
  windows CI workflow (check/lint/test/build), .gitignore, spike probes removed,
  screenshots in docs/. blood check/lint/test clean; split build smoke-tested.

## Step 20 — server-lost detection, warmup during charge, worn buttons, history-load bug (2026-12-29)

- Idle health pings: Control.Ping -> session GET /health (2.5s timeout) -> PingResult.
  UI pings every ~3s when idle/detected; 2 consecutive failures -> red status
  "Server lost — connection failed (is it still running?)"; recovery auto re-detects.
  Verified against alt router on 9941: stop -> notice at ~10s; restart -> Detected.
- Warmup moved into charge: .Run now sends Control.Warmup (detect + one discarded
  32-token run) and charge holds at 85% ("Charging — warming up server...") until
  WarmupReady; ECG animates from warmup tokens during charge. Warmup failure aborts
  charge ("Server not responding — warmup failed, charge aborted", verified on dead
  port 9955). Standard-mode in-Start warmup removed (sweep keeps per-size warmups).
- Buttons weathered: bright reds (205,32,32 etc.) replaced by worn brick palette
  (138,44,40 base, muted gradient/borders, aged off-white text) across push_button,
  history mech cells, and the selected-model chip.
- BUG FOUND + fixed: history silently loaded only 22 of 42 entries. Root cause:
  str.split with an LF separator matched only CRLF line endings in the file, merging
  LF-only lines into blobs that decoded as their first entry. load_history now uses
  std.text.lines via new parse_history_text(); regression test with mixed CRLF/LF
  added (9 tests pass). Counter verified back to 42.

## Step 21 — Sweep toggle switch, Demo/Sound icon buttons, tooltips, date picker (2026-12-29)

- Sweep is now a CHAT/NATIVE-style toggle switch (green track, label click toggles too).
- Demo/Sound moved to the right end of the mode row as square icon-toggle buttons
  (bezel + weathered face + canvas glyph: play-in-circle for Demo, speaker for Sound;
  lit gold when ON, dim when OFF). paint_toggle_icon handles demo/sound/calendar glyphs.
- Tooltips everywhere icons live: custom overlay chip (tip()) gated by
  View.is_hovered/hover_within(scope_id().child(...)) — power (both windows), history
  instrument, charge lamp, mode switch, sweep switch, demo/sound (state-aware text),
  copy/share cells, calendar button. Verified by hover screenshots.
  Note: synthetic mouse_event clicks need hover dwell to register in this framework;
  InvokePattern and real-input paths verified for all controls.
- Archive date picker: calendar icon button opens an inline month panel
  (< MONTH YEAR >, weekday header, day grid; today green, selected red). Bench helpers
  civil_ymd/days_in_month/weekday_sun0/month_title/format_ymd_short + unit test
  (10 tests pass). Picking a day writes e.g. 15-DEC-26 into the archive field
  (verified E2E). Docs screenshots + hero GIF refreshed to the new layout.

## Step 22 — true overlay tooltips + calm heartbeat (2026-12-29)

- Tooltips reworked: chips now emit inside a stack wrapping their control
  (tip_below: spacer + chip overlaid below the control; wrap stacks have fixed
  heights + align Center so rows never grow/misalign). Verified: demo/sound/power
  chips sit below their buttons without moving siblings; copy chip overlays the
  next row in History. Edge labels shortened ("Quit", "Beep OFF", "Copy run").
  Root cause of push-aside: Style.overlay is a paint/input layer flag, not layout
  exclusion — only stack parents overlap children.
- Heartbeat remapped: beat_hz() = clamp(0.5 + tok/s/400, 0.5, 1.35) + charge*1.2,
  replacing literal tok/s/60 (up to 5-10 beats/sec). 65 tok/s ~ 0.66 Hz, demo
  ~190 tok/s ~ 1.0 Hz, capped calm at high speeds. Header heart + beep share it.
  Verified mid-demo-run screenshot (~8 beats across the 10s window).
  (Three demo entries from verification runs appended to local history.)

## Step 23 — tooltip layout shifts eliminated (2026-12-29)

User reported chips still moved neighbours (Demo/Mute buttons, Cancel via bulb,
Sweep via mode switch, archive field via calendar, banner via history close).
Root cause: wrap stacks sized Hug counted the non-overlay tip column, growing
when a chip appeared. Fix: all wrap stacks now Fixed-size (control dimensions,
align Center) and tip columns carry overlay style (excluded from sizing).
Verified programmatically: element rects measured before/during hover for
demo->sound, sound->demo, bulb->Cancel, mode->SWEEP label, sweep->NATIVE label,
power->title, cal->archive field, hpower->RUN HISTORY title — all zero pixel
movement. Edge chips ("Quit", "Beep OFF", "Close") render single-line below
their buttons, centered via stack alignment.

## Step 24 — tooltip chips maintain readable width (2026-12-29)

User: chips squeezed/unreadable; can they keep width so full words show? Are
tooltips usable in Blood at all? Yes — kit ships ui.kit.tooltip_with +
TooltipState (delay/cooldown state machine, TooltipConfig.max_width default
240pt), but it emits into a root stack and doesn't anchor to scattered icons,
so PulseRate keeps custom overlay chips with kit-like width discipline:
chip width = clamp(7.5pt/char + 28, 84, 160pt) — natural single-line width for
short labels, word-boundary wrapping (never mid-word) for long ones
(demo/mode/sweep tips wrap to 2 lines cleanly). Edge labels kept short
("Quit", "Beep OFF", "Close", "Share card") so centered chips fit the window
edge; verified by hover screenshots + zero-rect-movement checks still passing.

## Step 24b — measured chip widths, no dead space (2026-12-29)

User: chips had empty space on the right (per-char width estimate overshot),
pushing right-edge tooltips off-screen; history Close tooltip also wrong.
Fix: chip width now from v.measure_text(label, tip_font) + padding, clamped
[44, 200]pt — tight to the actual text, word-boundary wrap only past the cap.
Edge labels shortened to fit remaining window space ("Demo (synthetic)",
"Copy run", "Share", "Quit", "Close", "Beep ON/OFF"). Verified: sound/demo/
close/copy chips single-line, tight, fully on-screen; zero-rect-movement
checks still pass. Note re kit: ui.kit.tooltip_with exists (TooltipConfig
max_width 240 default) but emits root-stack-anchored; per-icon anchoring
still needs the stack-wrap pattern used here.

## Step 25 — icon vertical centering (2026-12-29)

Icon rows inside icon_toggle buttons (Demo/Sound/Calendar) now span the full
38pt stack height with align Center, so the 30pt glyph canvas centers
vertically instead of hugging the top. Verified with native-res crops of the
Demo/Sound buttons and the calendar button.

## Step 26 — smooth, realistic heartbeat + synced beep (2026-12-29)

User: during a run the heartbeat moved too fast; it should behave like a real
monitor at 1 beat/s per 10 tok/s, with a beep on each beat. Root cause of the
frantic motion: `phase_now = t_sec * freq`, so every noisy live-tok/s change
jumped the trace and heart by `t_sec * Δfreq` beats. Fix:
- `beat_hz(live, charge) = clamp(live/10, 0.5, 1.5) + min(max(charge,0),1)*0.4`
  (10 tok/s = 1 beat/s = 60 BPM; capped at 90 BPM base + bounded charge rise).
- Poll integrates `beat_phase += beat_rate * dt` using wall-clock `perf.now_ns`
  with an EMA-smoothed rate and clamped dt (0.25 s); painters extrapolate from
  the Poll anchor to frame time via `beat_phase_at(phase0, rate, anchor_ns, t)`
  so canvas animation stays smooth at frame rate but never jumps on rate changes.
- Beep is now an actual short tone (kernel32 `Beep` 900 Hz / 45 ms via WinBeep,
  FFI symbols `["Beep"]`, replacing long system `MessageBeep`) triggered when the
  shared phase crosses 0.5 (QRS peak reaches the right edge / heart peaks).
  Old beep advanced 0.075 per Poll tick (fixed ~1.5 Hz, unsigned to visuals).
- Verified clock domains match (temporary probe confirmed `ui.Time.ns` and
  `perf.now_ns()` agree within 1 s), demo run + sound ON stayed alive and
  visually showed 15 evenly spaced, smooth beats across the 10 s window with
  the heart synced; history restored after test. Gates: test 10, check, lint 0.

## Step 27 — taller ECG peaks + beep-synced leading-edge glow (2026-12-29)

User: double the ECG peak highs and lows and sync them with the beeps.
- Amplitude is now `min((6 + sqrt(norm)*58 + charge*10) * 2, 96)` (2x the
  previous QRS/T excursions; capped at 96pt so the R wave fits), with the trace
  baseline moved from y=88 to y=102 in the 150pt monitor for headroom. At
  32 tok/s the peaks are ~45pt (was ~22pt); the Q/S dips and T waves scale with
  them. Verified mid-run screenshot: bold tall complexes across the full width.
- Added a leading-edge glow dot riding the sweep head at the right edge
  (`draw_heart` half) that flares on phase 0.5 — the exact same phase that
  fires the 900 Hz beep and peaks the heart pulse — so each beep has a visible
  flash on the R peak. Uses 8 fan triangles (triangle budget, not strokes).
- History restored after E2E (one demo entry had completed and appended during
  the run; backup copied back). Gates: test 10, check, lint 0.

## Step 28 — beat mapping 20 tok/s per beat (2026-12-29)

User: double tokens per beat — 1 beat/s = 20 tok/s. `beat_hz()` now uses
`clamp(tok/s / 20, 0.5, 1.5) + charge*0.4` (10 tok/s = 30 BPM floor, 20 = 60 BPM,
30+ = 90 BPM cap). Docs updated; gates: test 10, check, lint 0.

## Step 29 — idle decay to zero + wider peak spacing (2026-12-29)

User: heartbeat should slow to zero when no run is active, and peaks need more
space so they line up more clearly with the beeps.
- `beat_hz(live, charge) = clamp(live/20, 0.25, 1.0) + charge*0.35`: ceiling
  lowered from 1.5 Hz to 1.0 Hz (60 BPM) — 10 peaks across the 10 s window
  instead of 15, much wider spacing. Floor lowered to 0.25 Hz for slow runs.
- Added `AppState.run_active` (set in begin_run, cleared on Summary/Cancelled/
  FailedAll) so heartbeat activity tracks actual runs (plus charging), not
  Detect/other busy states. When inactive the Poll target is 0: beat_rate
  decays (tau ~0.45 s) to zero, phase snaps to 0, waveform amplitude fades with
  rate (`beat_env`) into a flatline, heart pulse envelope fades to resting size,
  and the leading-edge glow hides below 0.05 Hz. Beeps stop with `active`.
- Verified idle -> demo run -> idle: peaks resume, decay smoothly to flatline
  after the run, no beep/glow while idle. History restored after E2E.
  Gates: test 10, check, lint 0.

## Step 30 — NSIS installer + git repo prep (2026-12-29)

- Repo initialized (`main`, origin `https://github.com/mcoville/pulserate.git`):
  removed stale root screenshots (`monitor-live.png`, `history-table.png`) and the
  built exe, expanded `.gitignore` (`*.exe`, build/deps, `dist/`, editor/OS noise).
- App branding: generated `installer/assets/pulserate.ico` (multi-size ECG/heart
  monitor icon), `welcome.bmp` + `header.bmp` MUI2 bitmaps; added `package.blood`
  `windows: Windows { icon, product, description, company, copyright }` so PE
  VERSIONINFO + icon embed in `pulserate-ui.exe` (verified via Get-Item VersionInfo).
- `installer/pulserate.nsi` (NSIS 3.x, Unicode, MUI2): per-user install to
  `%LOCALAPPDATA%\Programs\PulseRate`, no admin; Welcome/License/Components/
  Directory/InstFiles/Finish pages; installs exe, LICENSE, README, ico, uninstaller;
  Start Menu folder + optional desktop shortcut; HKCU App Paths + Add/Remove Programs
  entry (DisplayIcon/Version/Publisher/EstimatedSize/QuietUninstallString); uninstaller
  removes app/shortcuts/registry but preserves `%LOCALAPPDATA%\PulseRate` user data.
- `installer/build-installer.ps1`: reads version from package.blood, optionally runs
  `blood build`, locates `makensis` (PATH, Program Files, `-NsisDir`), writes
  `dist\PulseRate-Setup-<ver>.exe`. CI (`.github/workflows/build.yml`) installs NSIS
  via choco, builds the installer and uploads both exe artifacts.
- Built with portable NSIS 3.11 (not installed on dev machine): 1.63 MB installer.
  Verified silent install to temp dir (`/S /D=...`): files, version resource,
  registry keys, Start Menu + desktop shortcuts created; then silent uninstall removed
  all of them and the temp dir, registry key gone. README/AGENTS updated; NSIS path
  quirks + silent-test notes logged in AGENTS.
