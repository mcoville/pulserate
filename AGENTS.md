# AGENTS.md — maintaining PulseRate

PulseRate is a Windows desktop LLM token-speed benchmark written in **Blood** (`pulserate`
package), styled as a medical monitor. This file is the operating manual for humans and AI
agents working on the code. User-facing features are documented in `README.md`; the
chronological build log with rationale is `SPIKE.md` (Steps 1–30).

## Toolchain (pinned — do not drift)

- **Blood 0.0.26**, **portable LLVM 23.1.7** (`clang+llvm-23.1.7-x86_64-pc-windows-msvc`),
  Windows x64. Versions are pinned in `package.lock` / `setup.ps1`.
- Dev machine layout:
  - Blood: `%LOCALAPPDATA%\Programs\Blood\bin\blood.exe`
  - LLVM: `%LOCALAPPDATA%\Programs\LLVM\clang+llvm-23.1.7-x86_64-pc-windows-msvc\bin`
- Every shell command must prepend both bin dirs to PATH, e.g. (bash tool):
  `export PATH="/c/Users/covil/AppData/Local/Programs/Blood/bin:/c/Users/covil/AppData/Local/Programs/LLVM/clang+llvm-23.1.7-x86_64-pc-windows-msvc/bin:$PATH"`

## Build / test / verify

```powershell
blood build pulserate.main -o pulserate-ui.exe   # GUI app (the product)
blood build pulserate.bench.main -o bench.exe    # headless CLI bench (same bench.blood)
blood test                                        # 10 unit tests, inline in bench.blood
blood check
blood lint                                        # allowances in blood-lint.json — keep 0 findings
powershell -ExecutionPolicy Bypass -File .\installer\build-installer.ps1  # NSIS installer -> dist\
```

- First-time setup: `powershell -ExecutionPolicy Bypass -File .\setup.ps1`
  (installs pinned Blood via blood-lang.org/install.ps1 + portable LLVM, builds).
- A running `pulserate-ui.exe` locks the exe — kill any instance before relinking.
- Verify every change with build + test + check + lint, then an E2E launch if GUI code changed.

## File map

| File | Contents |
|---|---|
| `main.blood` | `AppState`, `Msg`, shell, `draw_main`, charge/warmup/Code-Blue logic, `apply_msg`, calendar arms, `main()` (provides + forked session + auto-detect on launch) |
| `painters.blood` | Canvas painters (ECG monitor, heart, bulb, switches, power/copy/share/demo/sound/calendar icons), `push_button`, `icon_toggle`, `tip`/`tip_below` tooltip chips, `beat_hz()` |
| `history.blood` | History window: filters, sortable grid table, copy/share cells, archive row + calendar panel |
| `bench.blood` | Detection, HTTP streaming measurement, demo session, history load/parse/append/rewrite, CSV/MD/JSON exports, share-card HTML, EST/calendar helpers, window-size persistence, unit tests |
| `package.blood` / `package.lock` | Package `pulserate`, entry `pulserate.main`, deps (`ui`, `ui.app`, `http`), FFI grant for `Beep` (heartbeat tone) |
| `blood-lint.json` | Lint allowances (`swappable_str_params`, `bool_param_flag`) — keep `blood lint` at 0 findings |
| `setup.ps1` | One-shot Windows setup: pinned Blood 0.0.26 + portable LLVM 23.1.7, then builds |
| `installer/pulserate.nsi` | NSIS per-user installer script (MUI2 pages, Start Menu/desktop shortcuts, HKCU uninstall entry, uninstaller) |
| `installer/build-installer.ps1` | Builds the app (unless `-SkipAppBuild`) + installer; reads version from `package.blood`, writes `dist\PulseRate-Setup-<ver>.exe`; finds `makensis` or takes `-NsisDir` |
| `installer/assets/` | `pulserate.ico` (app + setup + shortcuts icon), `welcome.bmp`, `header.bmp` NSIS branding |
| `.github/workflows/build.yml` | CI: check, lint, test, build, NSIS installer build, artifact upload on windows-latest |
| `SPIKE.md` | Chronological log (Steps 1–30) — read relevant steps before changing measurement/GUI behaviour |
| `README.md` / `LICENSE` | User-facing docs + MIT license |
| `docs/` | README screenshots + `hero.gif` |

## Architecture invariants (break these and things get weird)

- **Two threads, strict service split.** `ui.app.Runner` owns 2 windows (Main/History) sharing
  one `AppState`. All HTTP runs in a forked `pulserate.bench.session` thread. The session may
  only use `http.Client` + `std.tasks.Tasks` — worker threads cannot reach non-shareable extern
  services (`Fs`, `Env`, `Clock`, `Process`). The UI thread owns history/exports/clipboard
  (`clip.exe`), timestamps, window-size saves, and the `WinBeep` extern service. Message types:
  `pulserate.bench.Control` (UI→session) / `BenchEvent` (session→UI), plus a shared atomic
  cancel flag.
- **Polling:** `shell.every` fires `.Poll` every 100 ms; while busy, `apply_msg` re-arms a
  50 ms poll. Idle health pings ride the same tick (every ~3 s when a server was detected).
- **Run flow:** Run → charging (bulb brightens, charge ramps) → session `Warmup` (detect +
  one discarded 32-token run; charge holds at 85% until `WarmupReady`) → discharge flash →
  `Start` → streamed `Progress`/`RunDone` → `Summary` (UI appends history). Warmup failure
  aborts the charge with a notice. Standard mode has no in-Start warmup anymore (charge-phase
  warmup replaced it); **sweep keeps per-size warmups** — don't remove those.
- **ECG canvas budget:** 256 strokes per canvas → monitor is two half-canvases. Keep the seam
  continuous (right half starts one step before the seam; history sparkline carries its
  previous point across). Visible window is 10 s of trace.
- **Beat rate:** `beat_hz()` in painters.blood is the single mapping
  (`clamp(tok/s / 20, 0.25, 1.0) + charge*0.35`, i.e. 20 tok/s = 1 beat/s, capped 60 BPM;
  when no run is active the Poll target is 0 and the rate bleeds to zero/flatline).
  Phase is integrated by wall-clock `dt` in Poll into `beat_phase`/`beat_rate`/
  `beat_anchor_ns`; painters extrapolate to frame time with `beat_phase_at()` — never
  go back to `t_sec * freq` (freq changes at high uptime teleported the trace/heart).
  `WinBeep.tone` (kernel32 `Beep`, 900 Hz / 45 ms) beeps at phase 0.5 (QRS peak) on the
  same phase; the leading-edge glow, header heart, and monitor heart also peak at 0.5.
  Amplitude = `min((6 + sqrt(norm)*58 + charge*10) * 2, 96)` with trace baseline y=102
  (2x QRS highs/lows, lowered for headroom). When no run is active (`run_active` false
  and not charging) the Poll target rate is 0, `beat_rate` decays to zero, amplitude and
  heart pulse fade out via rate envelopes, and the ECG settles to a flatline.
  Do not revert to literal tok/s ÷ 60 (fibrillation at 300+ tok/s).
- **Tooltips:** chips are emitted inside a stack wrapping their control, with the tip column
  overlay-styled and wrap stacks **fixed-size** (control dimensions). Inline tips in rows/cols
  push siblings (`Style.overlay` is a paint/input flag, NOT layout exclusion). Chip width is
  measured from real text (`measure_text`, clamp 44–200pt); keep labels short at window edges
  (space-to-edge: demo ≈124pt, sound ≈66pt, power ≈56pt, share ≈60pt).
- **Icon buttons:** single `button_box` handler; the canvas glyph overlay is click-transparent.
  Do NOT also put `on_click` on the overlay row — double-fire toggles cancel out.
- **History parsing:** use `std.text.lines()` via `parse_history_text`. NEVER `split("\n")` —
  it silently matched only CRLF endings and dropped LF-only lines (Step 20 bug; regression
  test exists). Mixed CRLF/LF files must parse fully.
- **History storage:** append-only JSONL at `%LOCALAPPDATA%\PulseRate\history.jsonl`
  (append = read-all + atomic rewrite). This is **live user data** — never wipe/truncate it;
  back up before destructive tests. Exports go to `%LOCALAPPDATA%\PulseRate\exports\`.
  Dates are EST-formatted (`29-DEC-26 09:42:18 AM EST`) via `format_est`/`civil_ymd`.
- **Detection:** Basalt via `/health` `service="basalt"`; llama via `/props` (no Basalt
  marker); router via `/props` `role="router"` (forces chat; native streaming through the
  router stalls). Router loaded model = first `/v1/models` entry with `status.value=="loaded"`;
  the model picker override re-derives quant. Quant order: known tokens in model id →
  `/props model_ftype` → filename parsing.
- **Measurement honesty:** server `timings` authoritative where present; TTFT = first token;
  per-run nonce cache-bust; warmup discarded. Demo mode (`server="demo"`) records real
  history entries tagged synthetic — keep the tag.

## Testing pitfalls (learned the hard way)

- **Servers on port 9931 change constantly** (Basalt / standalone llama / router / user models).
  Always probe live `/health` + `/props` before assuming. Never kill the user's 9931 server;
  for router tests use an alt port (e.g. `llama.exe service start --port 9941`) and stop it after.
- **GUI automation (UIA/PowerShell):** re-find windows/elements fresh every step (stale elements
  silently no-op); address windows by `NativeWindowHandle`/`ProcessId` (`MainWindowHandle`
  switches after History opens); synthetic `mouse_event` clicks need a hover dwell (~1–2 s,
  tooltip must be visible) before they register — fast clicks get eaten. `InvokePattern` is the
  reliable activation path. Screenshot via inline `CopyFromScreen` code.
- `blood test` runs inline `test "..." {}` blocks in `bench.blood` (services in tests are
  limited — `provide` inside tests is unsupported; keep tests pure or refactor helpers to be
  service-free, e.g. `parse_history_text`).
- **NSIS installer:** NSIS resolves `File`/`!include`/icon paths relative to the **script**
  directory (`installer/`), so the script uses `..\pulserate-ui.exe` and `assets\...`; run
  `installer/build-installer.ps1` from the repo root (it handles paths + version from
  `package.blood`). `makensis` is not preinstalled on this machine — portable NSIS 3.11 was
  used via `-NsisDir`; `winget install NSIS.NSIS` or CI's `choco install nsis` also works.
  Test the installer silently with `Start-Process` (not git-bash args — MSYS mangles `/S`,
  `/D=`): `/S /D=<tempdir>`, verify files/registry/shortcuts, then run `uninstall.exe /S`.
  Installer/uninstaller leave `%LOCALAPPDATA%\PulseRate` user data intact.
- Keep `blood lint` at **0 findings** (`blood-lint.json` allowances: `swappable_str_params`,
  `bool_param_flag` — add new allowances only with a comment-worthy reason).

## Release

1. `blood build pulserate.main -o pulserate-ui.exe` (+ test/check/lint green).
2. Build the installer: `powershell -ExecutionPolicy Bypass -File .\installer\build-installer.ps1 -SkipAppBuild`
   → `dist\PulseRate-Setup-<version>.exe` (version from `package.blood`).
3. Attach `pulserate-ui.exe` and `PulseRate-Setup-<version>.exe` to the GitHub Release
   (repo `.gitignore`s `*.exe` and `dist/`).
4. Refresh `docs/` screenshots + `hero.gif` (ffmpeg) if the UI changed (current docs
   predate the Step 26–29 heartbeat/ECG changes).
5. Commit with a clean tree — build artifacts (`*.exe`, `dist/`) are gitignored.

License: MIT, © 2026 Mike Coville (see `LICENSE`).
