# Changelog

## 0.10.1

- Your own private web pages on the phone: put a built page in the folder `pages/<name>` beside the phone server and open `/pages/<name>/`. Only your own Tailscale sign-in can see it.

## 0.10.0

- Your to-do list on the phone: a drop-down in Horizon, read live from a Markdown file on your Mac. Finished points wait on top until you tap Seen; Undo brings one back.

## 0.9.1

- The phone chat opens again by itself when it was archived, and your question goes through.

## 0.9.0

- Mac and phone show the same sections in the same order. Pause, the screen button and optional switches come last.
- Pause and resume from the phone. It asks once before pausing.
- See the assistant's own screen on the phone, with Bring here and Send back, if your Operator offers it.

## 0.8.0

- Schedule keeps running, waiting and failed jobs and the next three in view. Open the count for the rest.
- Optional switches on the Mac and phone. Turning off asks once.
- Use newer run receipts, retire completed one-offs, date tracked drive totals and clear stale readings.
- Correct GGUF block sizes used for bits per weight.

## 0.7.7

- New line: the program that keeps the processor busiest, with its cores, so you know why the fans are on while the assistant rests.

## 0.7.6

- Drives show the hours behind today's number, for example `51 GB · 00:00–17:24`. The count starts again at midnight.

## 0.7.5

- New: Drives. What every drive, internal and external, has written today and in total, read from WriteBrake's own log.

## 0.7.4

- The phone app recovers by itself when a request hangs, and old answers can no longer overwrite new ones.
- Long chats stay smooth: only messages that changed are drawn again.
- A broken upload piece is refused at once instead of being sent forever.
- Less background work on the Mac: the power mode is read every 15 seconds, not every second.

## 0.7.3

- The phone app fills the whole iPhone screen when opened from the Home Screen. The empty strip under the message box is gone.
- The message text lines up with the buttons beside it, and the box sits close to the keyboard while you type.
- Long numbered lists stay inside the margin.

## 0.7.2

- The phone app has its own home: [Jarvis App](https://github.com/mertegemencaliskan/jarvis-app). It installs from there with the Homebrew version of Jarvis Switch.

## 0.7.1

- Ask for something in a call and it moves to the chat: the task runs there, files land there, and your assistant tells you when it is done.

## 0.7.0

- Call your assistant from the chat: voice to voice, with its brain on the screen. The notes of your Obsidian vault move with both voices, and the ones it talks about light up.
- Steer while it works: send another message, another effort, or both. A message arrives at the next step; a new effort takes over as soon as the running step ends.
- Files both ways, any type, as large as the free space allows. A broken connection carries on where it stopped. Nothing downloads until you tap it.
- Operator is live: say it or type it, see every step as it happens, and hear the answer. One question allows a whole list of steps.

## 0.6.1

- Jarvis App: pure black with white text, in the familiar Switch colours. Sharper to read, and black pixels cost an OLED phone no power.

## 0.6.0

- The phone page is now the Jarvis App, with three pages: Chat, Switch and Operator. It installs to the home screen of an iPhone or an Android phone.
- Chat: talk to your OpenClaw assistant, choose the effort, and watch every step live (thinking, tools with input and output, plan, time, tokens). Stop at any time.
- Operator: tell your Mac what to do through [Jarvis Operator](https://github.com/mertegemencaliskan/jarvis-operator).
- Chat and Operator answer only the owner's Tailscale login. On plain Wi-Fi the page still only shows.

## 0.5.15

- Optional button “See …’s screen” on the Mac: runs `screenCommand` from the config, for assistants that work on a display of their own.
- The live sample for the phone is written only while a phone has the panel open, not twice a second all day (spares the SSD).

## 0.5.14

- Phone: small checks that run all day are folded into one line, so the list shows the day's real tasks.
- Mac and phone draw the same panel from one description (`Sources/PanelModel.swift`), so a change can no longer reach only one of them; `mobile/test_panel.py` checks it at every install and build. The Mac gains the Schedule list, the phone every detail of the Mac. An open phone page reloads itself after an update.
- Phone: the power bar fills and moves with the measured watts. It stayed empty before, because the Cruise marker was stretched in its place.
- Only one menu-bar icon: a second copy leaves at once, and `jarvis-switch status` without the dashes prints the help instead of opening the app again.

## 0.5.13

- Battery power comes from the battery's own sensor. The old value (adapter minus system) showed 12 to 26 W of battery use while the battery really gave about 3 W.
- CPU power is an average over 12 seconds. macOS reports CPU energy in lumps about every 5 seconds, which read as spikes of 40 W and gaps.
- `scripts/update_both.sh` updates the menu-bar app and the phone companion together and checks that they match.

## 0.5.12

- New Horizon card on Mac and phone: long tasks with a progress bar, the current step, open points and a finish time that follows the measured speed. 100% appears only when a task is really finished.
- Learning & Hygiene compares the first recorded week with the last 7 days, including measures that got worse.
- Both read an optional `state/horizon.json` in the assistant's root folder; without it nothing changes.

## 0.5.11

- Show the running session's own thinking level from its first run. Until OpenClaw had recorded the session's model, the panel showed the default level (often "Thinking off") instead.

## 0.5.10

- Show measured GGUF bits per weight and mixed tensor shares on Mac and mobile. Hide shares that round to zero.
- Read scheduled jobs even when the CLI prints diagnostics around its JSON output.

## 0.5.9

- The private companion recognizes its current Tailscale name alongside the configured name and checks the viewer identity on every request.
- The installer preserves the service registration on code-only upgrades.

## 0.5.8

- Scheduled jobs waiting for the scheduler now appear as waiting.
- The Mac and phone exclude tutoring and evaluation sessions from daily run totals.
- Both views keep the last complete, unreverted evaluation visible even after many quick checks or a partial log write.

## 0.5.7 (2026-12-06)

- **Non-blocking 1 Hz telemetry:** decoupled fast 1 Hz model/context/tokens/memory/SQLite-activity polling (`fastQueue`) from slow background checks (`openclaw` CLI, readiness, learning, GitHub updates on `slowQueue`) so live tokens writing, tok/s, context window, and power metrics never freeze during 30 s job refreshes.
- **Immediate live tok/s & prefill telemetry:** reads Splash's authoritative `metrics.decode_tokens_per_second`, `metrics.current_decode_batch.tokens_per_second` (instant speed on second #1 of decode), and `metrics.current_prefill_batch.tokens_per_second` (shown live in both macOS popover and iOS companion), plus multi-lane write counts.
- **1 Hz macOS power mode polling & instant popover resume:** polls `pmset` power mode at 1 Hz alongside AppleSMC watts without wiping the power card on popover close.

## 0.5.6 (2026-12-06)
- **Eliminated post-burst stale discharge readings:** cleared 15–30 s lagging negative `AppleSmartBattery` `BatteryPower` values whenever live AppleSMC confirms the Mac has dropped below the adapter ceiling and DC-in (`PDTR`) covers whole-Mac draw (`PSTR`), preventing false `Burst (Battery assist)` readouts at idle/cruise wattages.

## 0.5.5 (2026-12-06)
- **Fixed AppleSMC power telemetry on Apple Silicon:** corrected the `SMCKeyData_t` `keyInfo.dataSize` struct offset (`26 → 28`) in `Power.swift`, unlocking 1-second live `PSTR` (whole-Mac System W), `PDTR` (DC-in Adapter W), `PHPC` (SoC Package W), and `PTHS` (Thermal W) readings in a single SMC open per tick instead of falling back to 15–30 s stale `AppleSmartBattery` averages.
- **Instantaneous battery-assist detection:** computes live `PDTR − PSTR` net battery draw near the adapter ceiling (`≥ 80%` rated adapter watts) so sudden discharge bursts appear immediately in orange (`−X W batt`) without USB-C PD low-watt step-ramp false positives.
- **Live Power & Efficiency display (macOS + mobile + CLI):** replaced the blank `CPU` tile on hosts whose unprivileged CPU energy counter stays zero with live `System` (whole-Mac watts + `SoC W` subtitle), added live `Wh / 1k tok` and `tok / W` efficiency telemetry (computed only during active decode, never dividing idle watts by historical speed), a live operating-zone pill (`Idle` / `Eco` / `Cruise` / `Auto` / `Burst`), optional power-governor preset readout, and a power-band gauge highlighting the 55–74 W long-haul cruise window.
- **Published M5 Pro Power & Efficiency Curve:** added real 10-point direct AppleSMC measurements (`docs/power-efficiency-curve.json`), dark/light vector + 2× PNG charts, and `scripts/plot_power_curve.py` to the README.

## 0.5.4 (2026-12-05)
- Added live Power readings below Model on macOS and the mobile dashboard. Power shows battery level, charging state, power mode, and CPU, GPU, and adapter watts where the Mac reports them.
- The mobile companion samples Power once a second while the dashboard is active, including when the menu-bar panel is closed.

## 0.5.3 (2026-12-02)
- Mixed-precision MLX models (for example OptiQ quants, which store some layers at 8-bit and the rest at 4-bit) are shown as mixed: the panel, `--status` and `--doctor` say e.g. "mixed 4/8-bit · 32% of weights at 8-bit, ≈5.3 bits per weight", counted from the safetensors headers. The quality estimate uses that average instead of the 4-bit default.
- `--doctor` names the weight format the same way as the panel (4/8-bit mixed, BF16, GGUF formats).

## 0.5.2 (2026-12-02)
- While the assistant is paused, the panel, `--status` and `--doctor` now say the model is offloaded on purpose (with the pause mode and reason) instead of reporting the model server as unreachable. `--doctor` shows it as a note, not a failure.
- Mobile companion: a hanging `ipconfig getifaddr` (for example while Wi-Fi changes networks) no longer crashes the server; it waits and retries.
- `mobile/install.sh` takes an optional fifth argument, the assistant root folder, to turn on the Learning & Hygiene card.

## 0.5.1 (2026-11-22)
- Added the native **Learning & Hygiene** section directly to the macOS menu-bar panel (and `--status` / `--status --json`), matching the iOS/mobile companion: shows 24h clean-run rate, friction/failure counts, offline RSI benchmark pass rate, tracked projects, and latest auto-cleanup quarantine receipt.
- Auto-detects `logs/run_metrics.jsonl` inside the configured `openclawConfig` directory (with an optional `metricsDir` override in `~/.config/jarvis-switch/config.json`) and stays hidden automatically on standard OpenClaw setups.
- Refreshed light/dark and hero screenshots to include the Learning & Hygiene card.

## 0.5.0 (2026-11-22)
- Read-only **Mobile companion** (`mobile/` + `--companion-stream`): view live status, context, model metrics, and full schedule from your phone on your local LAN or Tailnet, protected by a per-install viewer key / HttpOnly cookie or Tailscale identity header (`mobile/install.sh`).
- Shared menu-bar model sample (`CompanionModelSample`) so the mobile companion reuses the menu bar's live reading without double-probing your model server.
- Optional **Learning & Hygiene** card (`--metrics-dir`, `GET /api/learning`): displays 24h clean-run rate, offline benchmark score, and auto-cleanup receipts when configured; stays hidden automatically otherwise.
- Quiet client-disconnect handling in `mobile/server.py` (suppresses harmless `ConnectionResetError`, `BrokenPipeError`, and `TimeoutError` tracebacks when mobile browsers drop keep-alive sockets).
- Refreshed light/dark screenshots and improved model/probe reporting.

## 0.4.0 (2026-11-19)
- Shows the model actually in use and its thinking effort (Thinking off, Low, Medium, High, XHigh).
  Both come from the running OpenClaw session (its provider, model alias and thinking level), so setups
  with several local models behind one router, such as a dense model plus a Flash model, show the right one.
- A model that loads on demand says so instead of looking broken.
- `--status --json` adds `model.requestedAs`, `model.effort` and `model.activeFromSession`.

## 0.3.0 (2026-11-19)
- Live by default: the status refreshes every second (adjustable from 1 second to 15 minutes).
- New Context section: tokens in use out of the context window for the conversation the assistant is
  working in (or the main chat), reading or writing, and whether it has been compacted.
- Live tokens per second while the model writes, next to the typical speed and time to first token.
- Mac memory bar: the assistant, other apps and free memory, out of total RAM.
- "Offload" is now "Pause" / "Resume". Without a marker file of your own, the app keeps one.
- For agents and scripts: `--status --json`, `--doctor [--json]` (with a hint for every problem),
  `config.schema.json`, `AGENTS.md` and `llms.txt`. Settings edited outside the app apply live.
- Settings → Connection → Test connection runs the same checks as `--doctor`.
- New README with a hero image, light and dark screenshots, a states picture and a how-it-works diagram.
- Fixed: the looping "working" animation kept the open panel redrawing (about a quarter of a CPU core);
  it is now a single bounce when the state changes. The app idles at under 1% CPU, even refreshing every second.
- Probes share one network session instead of opening one per request.

## 0.2.0 (2026-11-19)
- New panel: a native, minimal popover in place of the plain menu. Status header with a coloured pill,
  Activity card, Model card with memory / KV cache / speed tiles and a quality-kept bar, collapsible
  details, Offload buttons, and Settings / Quit.
- Real Settings window (General, Connection, Offload, About): assistant name, how often the status
  refreshes (2 s to 15 min), icon or icon and status in the menu bar, update check, connection paths
  with Test connection, and the offload commands. No more editing JSON by hand.
- A job that is being re-run is no longer also listed as failed.
- Shorter KV-cache description and compact uptime.
- `--render` produces screenshots (with `--demo` sample data) for docs and design checks.
- Builds with the Command Line Tools alone (no @State macro).

## 0.1.0 (2026-11-19)
- First public release.
- Live status: OpenClaw gateway (version, uptime, readiness, failing channels), running/next/failed scheduled jobs, model generating or idle.
- Model details for Splash (MLX), LM Studio, Ollama and any OpenAI-compatible server: model id, runtime, weight quantization, size on disk, KV-cache format and memory, context window, memory use and pressure, speed, prompt-cache hit rate, speculative decoding.
- Rough quality-retained estimates versus BF16 for weights, KV cache and combined.
- Optional offload / restore buttons that run your own commands.
- `--status` prints the same information in a terminal; daily update check against GitHub releases.
