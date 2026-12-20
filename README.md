<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Mocal app icon">
</p>

<h1 align="center">Mocal</h1>

<p align="center">
  <b>A private AI agent that lives on your Mac and stays out of its way.</b><br>
  Qwen4 35B, running locally on Apple Silicon, tuned so it does not hog your RAM.
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-arm64-blue">
  <img alt="License GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-green">
  <img alt="Status early development" src="https://img.shields.io/badge/status-early%20development-orange">
</p>

**Open a folder and talk to it.** The agent reads your code, edits files and runs commands, all on your Mac. No cloud, no account, no API key, no settings. Built for people who have never run a local AI model.

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#what-it-feels-like">Experience</a> ·
  <a href="#why-it-is-light-on-memory">Memory</a> ·
  <a href="#built-for-long-work-on-real-projects">Long work</a> ·
  <a href="#privacy-and-safety">Privacy</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="#development">Development</a>
</p>

## Install

Paste one line into Terminal. No admin password, no Homebrew, no developer tools.

```sh
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/YucelPeynirci/Mocal/main/install-latest.sh | /bin/sh
```

Then start it with `open ~/Applications/Mocal.app` (or `~/.local/bin/mocal`). Run the same line again to update; close Mocal first.

**Requires** an Apple Silicon Mac on macOS 14 (Sonoma) or newer and a normal user account, plus about 29 GiB of free disk space for the model.

**What the installer does:** it downloads over HTTPS with macOS's own `curl`, checks the archive's SHA-256, the code signature and the minimum macOS version, then installs `~/Applications/Mocal.app` and the `~/.local/bin/mocal` launcher. It never starts the app, uses no `sudo`, and changes nothing system-wide. The command picks the newest complete release, pre-releases included. It is short; read [`install.sh`](install.sh) first if you like.

**Not notarized.** Mocal is open source and signed ad hoc, not with a paid Apple Developer ID. A file fetched with `curl` carries no quarantine mark, so macOS opens it without the browser-download prompt. Mocal never adds or removes that mark and never touches Gatekeeper or XProtect. A `Mocal.zip` downloaded in a browser is refused by the installer. If macOS shows a warning, read it and decide yourself in System Settings > Privacy & Security.

## What it feels like

| | |
| --- | --- |
| 📁 **Pick a folder** | Choose a folder and chat. No projects to create or register. Each folder is a browser-style tab with its own conversation, restored the next time you open it. |
| ⬇️ **One consent, then ready** | The first launch asks once before downloading the 28.7 GiB model. It shows a progress bar for the whole transfer, resumes after interruptions, verifies every file and then starts itself. |
| 💬 **A real agent, not just chat** | It reads files, edits them and runs commands in your folder, and asks before changes. A run of actions folds into one line such as "Completed 6 actions"; open it to see every step. Replies render as Markdown with copyable code blocks. |
| 🧠 **One reasoning dial** | Off, Low, High or Extra high, per tab. Nothing else to configure. |
| 📊 **Honest context meter** | The bottom bar shows how much of the context window is used. Mocal summarizes older messages for you before it runs out. |
| 🔒 **Stays on your Mac** | Local inference. Performance measurements stay on your Mac. Commands run inside the macOS sandbox, confined to your project folder. |
| ⏻ **Quits completely** | Close the window and the engine and agents stop. Nothing runs in the background. |

## Why it is light on memory

- ⚡ **A tuned default model.** Qwen4-35B-A3B is a mixture-of-experts model: only about 3B parameters work per token. It ships at 3-bit quantization with multi-token prediction.
- 🧩 **Experts load on demand.** Only the currently useful experts stay in RAM; the rest are read from the SSD. The working set can be far smaller than the model file.
- 🌡️ **It follows live memory pressure, not installed RAM.** When you open other apps, Mocal gives memory back step by step and takes it again when there is room. It avoids swap and needless SSD writes.
- 🔗 **One shared engine.** All tabs use a single model process.
- 🍎 **One package for every supported macOS.** A single engine and a single MLX library built for macOS 14. The Neural Accelerator kernels sit in a separate library that loads only on macOS 26.2 or newer with a supporting GPU. The download is about 90 MB, plus the model.

Measured on one Apple M6 Mac with 32 GiB (short tests, not a benchmark suite): about **44 tokens/s** decoding with the model fully resident (roughly 19–20 GiB footprint with a long context), and about **29 tokens/s** when limited to a 7 GiB footprint. Other Macs, including 8 GB machines, are not verified yet. [docs/RELEASE.md](docs/RELEASE.md) lists exactly what is and is not tested.

**Benchmark conditions.** The project owner confirmed that the historical in-house benchmarks reported here ran with macOS Low Power Mode enabled.

## Built for long work on real projects

Mocal is meant for long sessions on large codebases: explore, remember what it found, make a small targeted change, run the tests, review the diff.

- 🔁 **It does not get stuck repeating itself.** If the agent repeats the same tool call, Mocal stops that attempt and continues with a short list of what was already examined, instead of discarding the whole turn. Upstream's repeated-read blocking is on.
- 🗂️ **It leaves your project clean.** Shell temp files go to a private temp folder, not into your repository.
- 📈 **Measured, with limits.** On a real 225K-line Python repository, a long investigation followed by a real bug fix and recall questions finished in 3 of 3 runs (8–16 minutes), where the previous version failed 2 of 2. The generated fix missed three edge cases that the upstream tests check, so treat its changes as a draft to review. Method and caveats: [docs/RELEASE.md](docs/RELEASE.md).

## Settings and performance

The bottom bar shows the selected chat’s context and the shared engine’s latest completed prefill and decode rates. Settings shows model, conversation and cache paths with Finder shortcuts.

Open **Model Source** during setup or in Settings to see the default URL or check a public Hugging Face URL for an experimental MLX Qwen4 MoE model. Mocal shows the download size before you confirm, verifies the files, and uses the selected model for the current launch. Downloaded files can be reused on future launches.

## Privacy and safety

- Inference and performance measurements stay on your Mac. No account or API key is required.
- Analysis is read-only. The agent asks before it writes files or runs commands, and terminal commands run in a macOS sandbox with the network denied.
- Conversations live in `~/Library/Application Support/Mocal`. Recent folder paths live in Mocal’s macOS preferences.
- No helper files are written into your project.

## FAQ

**Do I need to choose a model or tweak settings?** No. There is exactly one model and no engine settings.

**How much RAM do I need?** The goal is to run on whatever headroom is available right now, adapting when other apps compete. This is a development target: it has been measured on a 32 GiB Mac, not yet on an 8 GB one.

**Can I use it offline?** Yes, after the one-time model download.

**Which macOS versions work?** The package targets macOS 14 or newer. It has been run on macOS 27 only so far.

**Is it production ready?** No. It is early development; the [pre-releases](https://github.com/YucelPeynirci/Mocal/releases) are for testers.

## How it is built

| Component | Choice |
| --- | --- |
| Interface | Swift / SwiftUI |
| Agent | [ZeroStack](https://github.com/gi-dellav/zerostack), GPL-3.0-only, with small patches |
| UI-to-agent transport | ACP over stdio |
| Model | [Qwen4-35B-A3B-oQ3e-mtp](https://huggingface.co/mlx-community/Qwen4-35B-A3B-oQ3e-mtp), the pinned default checkpoint |
| Inference | [Oxil](https://github.com/zach0028/oxil) on MLX, one shared engine, with small patches for live memory pressure and expert offload |

Mocal reuses upstream tools, permissions, context and session storage. It adds no gateway, resource daemon, supervisor, custom session database or cloud service.

## Development

Status and open gates: [TODO.md](TODO.md). Notes: [upstream verification](docs/UPSTREAM.md), [ZeroStack](docs/ZEROSTACK.md), [Oxil](docs/OXIL.md), [releases and evidence](docs/RELEASE.md), [source for every shipped binary](docs/SOURCE.md), [third-party notices](docs/THIRD_PARTY.md). `scripts/` builds the pinned, patched upstreams and the app bundle. Published archives are on [GitHub Releases](https://github.com/YucelPeynirci/Mocal/releases).

Design principle: maximize useful local inference throughput within the memory currently available, without sustained system memory pressure or unnecessary swap and SSD writes. Optimize for changing headroom, not installed RAM tiers; free memory and a fixed percentage are not the signal, macOS memory pressure and reclaimable memory are.

## Licensing

Mocal is licensed under [GPL-3.0-only](LICENSE). Third-party code and model weights keep their own licenses. Never commit personal paths, credentials, conversations, model weights or generated artifacts.
