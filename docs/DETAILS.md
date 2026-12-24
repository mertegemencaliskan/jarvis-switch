# Jarvis Switch: details

**Jarvis Switch** is a small, native macOS menu-bar app for people who run their own AI assistant on a Mac
with [OpenClaw](https://docs.openclaw.ai) and a local model. Click the icon and see, live:

- **Is it working?** Idle, working, resting, paused or offline; the jobs running now, the next one, and
  anything that failed.
- **How full is its head?** The active context window: tokens in use out of the window, whether it is
  reading the prompt or writing, and whether the conversation has been compacted.
- **How fast, and at what cost?** Live tokens per second, time to first token, and your Mac's memory split
  into the assistant, other apps and what is still free.
- **What exactly is loaded?** The model in use right now and its thinking effort (also with several
  models behind one router), its weight and KV-cache quantization, and an estimate of how much
  quality that quantization keeps compared with the full BF16 model.
- **Need the memory back?** Pause the assistant for a render or another big job, then resume it in one click.

Built for an assistant called Jarvis; the name is a setting.

## Install

### Ask your AI agent

Paste this to Claude Code, Codex or your own assistant:

```text
Install Jarvis Switch from https://github.com/mertegemencaliskan/jarvis-switch on this Mac.
Follow its AGENTS.md: install it with Homebrew, run `jarvis-switch --doctor` and fix what it reports
in ~/.config/jarvis-switch/config.json, set up the Pause commands for my model server, then start it
with `brew services start jarvis-switch` and show me `jarvis-switch --status`.
```

### Or yourself

```bash
brew install mertegemencaliskan/jarvis/jarvis-switch
brew services start jarvis-switch
```

Homebrew builds it from source on your Mac, so it needs the Xcode Command Line Tools
(`xcode-select --install`) and you get no "unidentified developer" warning. `brew services` starts it at
login. To update: `brew upgrade jarvis-switch && brew services restart jarvis-switch`. The panel tells you
when a new version is out.

## A closer look

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="panel-dark.png">
    <img src="panel-light.png" width="340" alt="The Jarvis Switch panel">
  </picture>
  &nbsp;&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="panel-details-dark.png">
    <img src="panel-details-light.png" width="340" alt="The panel with model details open">
  </picture>
</p>

- **Activity**: only what matters right now, such as a job running for 4 minutes or the next job in 20 minutes.
- **Context**: the conversation the assistant is working in, how much of its context window is used,
  reading or writing, and compacted or not. While nothing runs it shows your main chat.
- **Model**: live speed, first-token time, KV-cache size and bits, Mac memory, and the estimated quality
  kept. **Details** adds weight quantization, size on disk, KV format, peak memory, prompt-cache hits and
  speculative decoding.
- **Power & Efficiency**: battery level, macOS energy mode, live whole-Mac (`System` via AppleSMC `PSTR`), SoC (`PHPC`), GPU (`IOReport`), and adapter (`PDTR`) wattage with instant battery-assist detection, plus live token energy efficiency (`Wh / 1k tok`, `tok/W`, operating zone, and a 55–74 W long-haul cruise gauge).
- **Pause**: Light (free the model's memory) or Deep (stop the model server), then Resume.

Everything refreshes every second by default; you can slow it down in Settings.

### The icon tells you the state

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="states-dark.png">
    <img src="states-light.png" width="540" alt="Idle, Working, Resting, Paused and Offline">
  </picture>
</p>

Optionally the menu bar shows the word too (Settings → General → Menu bar shows).

### Settings

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="settings-dark.png">
    <img src="settings-light.png" width="560" alt="Settings window">
  </picture>
</p>

- **General**: the assistant's name, how often to refresh (every second up to every 15 minutes), icon only
  or icon and status in the menu bar, and the daily update check.
- **Connection**: the OpenClaw config, the `openclaw` command, and the gateway and model-server
  addresses. Leave a field empty to detect it; **Test connection** runs the same checks as `--doctor`.
- **Pause**: the commands behind Light, Deep and Resume.
- **About**: version, update check and links.

Settings are saved to `~/.config/jarvis-switch/config.json` (schema:
[`config.schema.json`](../config.schema.json)) and picked up live, so you, a script or an agent can edit
the file too.

## How it works

```mermaid
flowchart LR
    App["Jarvis Switch<br/>menu bar"]
    App -- "every second<br/>/healthz /startupz /readyz" --> GW["OpenClaw gateway"]
    App -- "every 30 s<br/>openclaw cron list --json" --> Jobs["Scheduled jobs"]
    App -- "every second, read-only<br/>session store" --> Ctx["Sessions<br/>context and compactions"]
    App -- "every second<br/>/status · /api/ps · /api/v0/models" --> Model["Model server<br/>Splash · Ollama · LM Studio"]
    App -- "every second" --> RAM["Mac memory"]
    App -- "only when you click" --> Pause["Your pause and resume commands"]
```

| Model server | What it reports |
|---|---|
| **Splash (MLX)** | Everything: live requests and context, live speed, KV format and memory, process memory, memory pressure, prompt-cache hits, speculative decoding; weight quantization from the model folder |
| **Ollama** | Model, quantization level, memory, context length; KV type from `OLLAMA_KV_CACHE_TYPE` (f16 by default) |
| **LM Studio** | Model, quantization, context; LM Studio does not report its KV cache |
| **Any OpenAI-compatible server** | Model names; bit width guessed from the name |

Cloud models show their name only. Nothing leaves your Mac except the optional daily update check to
`api.github.com`, and the app never reads or sends your OpenClaw token or API keys.

## For agents and scripts

```bash
jarvis-switch --status --json     # live status as JSON
jarvis-switch --doctor --json     # setup checks with fixes; exit code 1 if something is broken
```

<details>
<summary>Example <code>--status --json</code> (abridged)</summary>

```json
{
  "state": "working",
  "jobs": { "running": [{ "name": "Morning briefing", "runningSeconds": 252 }], "next": { "name": "Inbox triage", "at": "2026-11-19T18:30:00Z" } },
  "context": { "session": "Morning briefing", "tokens": 39032, "windowTokens": 262144, "percent": 14.9, "phase": "Writing · 612 tokens", "compacted": false },
  "model": { "id": "mlx-community/Qwen3.8-27B-4bit", "runtime": "Splash (MLX)", "liveTokensPerSecond": 47, "estimatedQualityPercent": 97.4,
             "weights": { "bits": 4, "label": "4-bit affine, group size 64" }, "kvCache": { "bits": 8, "label": "int8 (symmetric, f32 scales)" } },
  "memory": { "totalBytes": 51539607552, "usedBytes": 36400000000, "assistantBytes": 24200000000 }
}
```

</details>

[`AGENTS.md`](../AGENTS.md) has the full install and configuration guide for AI agents, and
[`llms.txt`](../llms.txt) is a short summary for language models.

## About the quality estimates

These numbers are **rough, literature-based estimates, not measurements of your model**. They follow the
typical size of the quality loss reported for modern 7B–70B models:

| Weights | Est. quality kept | | KV cache | Est. quality kept |
|---|---|---|---|---|
| 16-bit (BF16/FP16) | 100% | | 16-bit | 100% |
| 8-bit | ≈99.7% | | 8-bit | ≈99.9% |
| 6-bit | ≈99.2% | | 4-bit | ≈99.0% |
| 5-bit | ≈98.6% | | lower | ≈96% |
| 4-bit | ≈97.5% | | | |
| 3-bit | ≈93% | | | |
| 2-bit | ≈82% | | | |

The real loss depends on the task. 4-bit models often match BF16 on reasoning and coding benchmarks, but
can lose much more on OCR-style and exact-transcription work. An 8-bit KV cache is close to lossless; a
4-bit one costs a little more at very long contexts. Treat the figures as a guide, and test your own workload.

## M5 Pro Power & Efficiency Curve

Measured directly on an **Apple M5 Pro (48 GB unified, 20-core GPU, 94 W USB-C adapter)** running
`Qwen3.8-27B-OptiQ-4bit` on Splash 1.7.5 (DFlash2 + int8 KV cache) using zero-overhead AppleSMC `PSTR`
(whole-Mac system power), `PDTR` (DC-in adapter), and `PHPC` (SoC package) telemetry at 0.5 s cadence
([raw data](power-efficiency-curve.json)):

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="power-efficiency-curve-dark.png">
    <img src="power-efficiency-curve-light.png" width="100%" alt="Apple M5 Pro local LLM power vs throughput and Wh per 1,000 tokens efficiency curve">
  </picture>
</p>

| Operating Point | macOS Mode | Lanes | Duty | Mean System W | Peak W | Mean SoC W | Eff. tok/s | Active tok/s | Wh / 1k tok | tok / W |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **Idle** | Automatic | 0 | 0% | 14.4 W | 16.5 W | 7.0 W | 0.0 | 0.0 | — | — |
| **Low Power · 1L** | Low Power | 1 | 100% | 25.5 W | 48.3 W | 17.2 W | 14.5 | 14.7 | 0.487 | 0.57 |
| **Low Power · 2L** ★ Min Wh | Low Power | 2 | 100% | **25.7 W** | 54.4 W | 17.4 W | **25.6** | 25.9 | **0.279** | **1.00** |
| **Cruise 60W · 1L** | Automatic | 1 | 65% | 58.0 W | 86.7 W | 43.0 W | 23.8 | 37.0 | 0.679 | 0.41 |
| **Cruise 65W · 2L** ★ Long-Haul | Automatic | 2 | 65% | **60.6 W** | 90.8 W | 44.3 W | **42.6** | **66.4** | **0.395** | **0.70** |
| **Cruise 70W · 1L** | Automatic | 1 | 80% | 69.2 W | 89.8 W | 51.4 W | 30.8 | 39.0 | 0.625 | 0.44 |
| **Automatic · 1L** | Automatic | 1 | 100% | 77.8 W | 86.2 W | 60.5 W | 36.6 | 37.0 | 0.591 | 0.47 |
| **Automatic · 2L** | Automatic | 2 | 100% | 79.5 W | 90.6 W | 62.2 W | 65.0 | 65.8 | 0.340 | 0.82 |
| **High Power · 1L** (Burst) | High Power | 1 | 100% | 78.9 W | 90.8 W | 60.7 W | **39.3** | **39.7** | 0.558 | 0.50 |
| **High Power · 2L** | High Power | 2 | 100% | 80.1 W | 89.8 W | 62.2 W | 64.8 | 65.6 | 0.343 | 0.81 |

Key takeaways for long-haul local AI on Apple Silicon:
- **2-lane batching is the biggest efficiency win (+75–78% tok/W at nearly identical watts):** decode is memory-bandwidth bound, so serving 2 concurrent streams reads weights once per step (`Low 2L` adds only `+0.3 W` over `Low 1L` for `+76%` throughput; `Auto 2L` adds only `+1.6 W` over `Auto 1L` for `+78%` throughput).
- **Best ultra-low-energy mode (`Low Power · 2L`):** **`25.7 W`** mean, **`0.279 Wh / 1k tok`** (`1.00 tok/W`) — ideal for quiet overnight runs or battery operation.
- **Best 55–74 W long-haul cruise (`Cruise 65W · 2L`):** **`60.6 W`** mean via 2-lane Automatic + 65% inter-turn background duty pacing — delivers **`42.6 tok/s`** effective (`66.4 tok/s` active), **`0.395 Wh / 1k tok`**, and leaves ~24 W of adapter and thermal headroom below the ~84 W continuous AC ceiling.
- **Interactive High Power bursts pay off on 1 lane:** `High Power · 1L` boosts single-stream interactive chat by **`+7.3%`** (`36.6 → 39.3 tok/s`) and actually lowers energy per token (`0.591 → 0.558 Wh / 1k`) for only `+1.1 W`, while interactive turns bypass background pacing completely.

Jarvis Switch renders this live right inside the **Power** card on both macOS and mobile (`System W`, `SoC W`, `GPU W`, `Adapter W`, instant battery-assist indicator, live `Wh/1k` + `tok/W`, and the 55–74 W Cruise power-band gauge).

## Pause commands

Jarvis Switch does not decide how to unload your model; it runs commands you choose in **Settings →
Pause** (directly, without a shell; quote arguments that contain spaces). For example, a light pause for
Ollama is `ollama stop MODEL`, and for Splash it is `curl -X POST http://127.0.0.1:8000/v1/memory/release`.
[`AGENTS.md`](../AGENTS.md#pause-commands) has examples for each runtime, deep pauses and the optional JSON
replies. If your commands do not keep a "paused" marker file themselves, the app keeps one.

## Jarvis App

![Call, Chat, Switch and Operator (example)](app.png)

One phone page with a menu: **Chat** talks to your assistant, **Switch** shows what it is doing, **Operator** tells your Mac what to do. Add it to the home screen on iPhone or Android.

```bash
bash mobile/install.sh /path/to/openclaw.sqlite /path/to/openclaw-agent.sqlite
```

That gives you the Switch page on your Wi-Fi. Chat and Operator act on your Mac, so they need [Tailscale](https://tailscale.com):

1. Copy [`examples/app.example.json`](../examples/app.example.json) to `~/Library/Application Support/jarvis_switch_mobile/app.json` and set your `openclaw` command. Each effort may also name a `model`. Remove `operator` if you don't use [Jarvis Operator](https://github.com/mertegemencaliskan/jarvis-operator).
2. Next to it, write `tailnet.json`: `{"host": "your-mac.your-tailnet.ts.net", "port": 8769, "ports": [8444], "login": "you@example.com"}`.
3. Run `tailscale serve --bg --https=8444 http://127.0.0.1:8769`, run the install command again, and open `https://your-mac.your-tailnet.ts.net:8444`.

Never put it behind Tailscale Funnel: that is the public internet. Only the login in `tailnet.json` can chat or operate, only from this page itself, and the app never reads or stores your OpenClaw key; it uses the `openclaw` command. Each chat is an OpenClaw session of its own.

**While it works**, a message steers it (OpenClaw's `steer` queue mode). OpenClaw keeps the effort of a turn that has begun, so for a new effort the app lets the running step end, stops the turn and carries on with the new one. If other jobs are waiting, they may go first.

**Files** arrive in pieces and lie in `state/files/<chat>/in`; what your assistant copies into `out` appears under its answer. The app tells it that folder with each question. 20 GB of the disk always stay free. Set `"files": "/another/folder"` inside `chat` to keep them elsewhere (a background service may need permission for an external drive).

**Calls** are optional. `"voice": {"url": "http://127.0.0.1:8771/ws"}` names a voice server on your Mac; the app only passes the call through. It is a WebSocket: the phone sends 16 kHz 16-bit mono audio plus `{"type":"barge_in"}` and `{"type":"playback_done"}`; the server sends 24 kHz audio plus `status` (`state`: listening, transcribing, thinking, speaking), `transcript` and `reply_chunk` (`text`), `clear_audio` and `hangup`. After the phone's `{"type":"app"}` the server may send `{"type":"task","text":"…"}`: the app puts it into the chat and answers `{"type":"task_done","text":"…"}` when it is finished. `"brain": ["~/My Vault"]` draws that Obsidian vault: titles and links only, never a folder called `private`.

It installs a LaunchAgent bound to your LAN interface with a generated bearer key (and optional Tailnet listener), shares the menu bar's live model sample without extra polling, and can show a **Learning & Hygiene** card (24h clean-run rate, benchmark score, and cleanup receipts): pass your assistant's root folder (the one holding `logs/run_metrics.jsonl`) as the fifth argument, after the interface and port: `bash mobile/install.sh CRON_DB SESSION_DB en0 8768 /path/to/assistant`.

**Horizon** (Mac and phone) shows long tasks with a progress bar, the current step, open points and a finish time. Your assistant writes `state/horizon.json` in the same root folder; without the file there is no card:

```json
{"updatedAtMs": 1798039614333,
 "tasks": [{"title": "Photo archive", "percent": 64, "state": "running", "step": "Albums sorted 32 of 50",
            "toFix": 2, "etaMs": 1798045000000, "etaFor": "task"}],
 "measures": [{"title": "Runs without friction", "baseline": 71, "now": 95, "unit": "%", "higherIsBetter": true, "since": "2026-10-01"}]}
```

`state` is `running`, `waiting`, `open` or `done`; only `done` shows 100%. `etaFor` is `task` or `step`. `measures` appear under Learning & Hygiene as first week → last 7 days. Fill the file from counted results, not estimates.

The mobile **Power** card updates every second while you view the dashboard, including with the Mac panel closed. To update the companion after a release, rerun the install command with your existing arguments.

## Troubleshooting

- **Offline**: the OpenClaw gateway is not answering at the address in Settings → Connection. Start
  OpenClaw, or fix the address.
- **No jobs or context**: the `openclaw` command was not found, or it talks to a different OpenClaw
  setup. Point Settings → Connection at the command (or wrapper script) you use yourself.
- **No model details**: the model server is not running, or your default OpenClaw model is a cloud model.
- **Anything else**: run `jarvis-switch --doctor`; every problem comes with a hint.

## Development

```bash
scripts/build.sh                    # build/JarvisSwitch.app (Command Line Tools are enough)
scripts/screenshots.sh              # regenerate the images in docs/ with sample data
build/JarvisSwitch.app/Contents/MacOS/JarvisSwitch --status
```

Releases: add a `## X.Y.Z` section to [`CHANGELOG.md`](../CHANGELOG.md), then `scripts/release.sh X.Y.Z`. It
tags, publishes the GitHub release and updates the formula in
[`homebrew-jarvis`](https://github.com/mertegemencaliskan/homebrew-jarvis).

Not affiliated with OpenClaw, Splash, LM Studio or Ollama. [MIT licensed](../LICENSE).
