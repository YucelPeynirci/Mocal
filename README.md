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

Open a folder, chat, and the agent reads and edits your files and runs commands for you. No cloud, no account, no API key, no settings. Made for people who have never run a local AI model.

## Install in one line

Paste this into Terminal. No admin password, no Homebrew, no developer tools.

```sh
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/YucelPeynirci/Mocal/main/install-latest.sh | /bin/sh
```

Then run `open ~/Applications/Mocal.app`. Run the same line again to update. Details, requirements and the "not notarized" note are in [Installation](#installation).

## What using it feels like

| | |
| --- | --- |
| 📁 **Pick a folder** | Choose a folder and start chatting. No projects to create or register. Each folder is a browser-style tab with its own conversation history. |
| ⬇️ **One consent, then ready** | On first launch Mocal asks once before downloading the 28.7 GiB model, shows progress, and resumes if interrupted. After that it sets itself up. |
| 💬 **A real agent, not just chat** | It reads files, edits them and runs commands in your folder. Each run of actions folds into one line such as "Completed 6 actions"; open it to see every step. |
| 🧠 **One reasoning dial** | Off, Low, High or Extra high, per tab. Nothing else to configure. |
| 📊 **Honest context meter** | The bottom bar shows how much of the context window is used, and Mocal compacts it for you before it runs out. |
| 🔒 **Stays on your Mac** | Local-only engine, no telemetry. The agent is confined to your project folder by the macOS sandbox. |
| ⏻ **Quits completely** | Close the window and the engine and agents stop. Nothing runs in the background. |

## Why it is light on memory

- ⚡ **Fixed, tuned model.** Qwen4-35B-A3B (a mixture-of-experts model: only about 3B parameters work per token) at 3-bit quantization with multi-token prediction. Nothing to choose or misconfigure.
- 🧩 **Experts load on demand.** Only the currently useful experts stay in RAM and the rest are read from SSD, so the working set can be far smaller than the model file.
- 🌡️ **It follows live memory pressure, not installed RAM.** When you open other apps Mocal gives memory back step by step, and takes it again when there is room. It does not fight your other apps and avoids swap and needless SSD writes.
- 🔗 **One shared engine.** All tabs use a single model process.

Measured on one Apple M6 Mac with 32 GiB (short tests, not a benchmark suite): about **37 tokens/s** with the model fully resident (16.5 GiB) and about **29 tokens/s** when limited to a 7 GiB footprint. Results on other Macs, including 8 GB machines, are not verified yet; [docs/RELEASE.md](docs/RELEASE.md) lists exactly what is and is not tested.

**Status:** Early development. The [published pre-releases](https://github.com/YucelPeynirci/Mocal/releases) are for friends and testers.

## Installation

Requires an Apple Silicon Mac on **macOS 14 (Sonoma) or newer** and a normal user account. (Built for that target; runtime tested on macOS 27 only; see `docs/RELEASE.md` for what is and is not verified.) Paste one line into Terminal:

```sh
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/YucelPeynirci/Mocal/main/install-latest.sh | /bin/sh
```

No `git clone`, GitHub CLI, administrator password, `sudo`, Homebrew, Xcode or Command Line Tools, Rust or Python, and no URL or hash to type. This permanent command selects the newest complete published release, including pre-releases. It fetches that release's installer, which has the version-specific archive URL and SHA-256 built in. Reuse the same command to update; close Mocal before updating. macOS's own `curl` downloads over HTTPS; the installer checks the hash, the code signature and the package's minimum macOS version, then installs `~/Applications/Mocal.app` and a `~/.local/bin/mocal` launcher. It does not start the app: run `open ~/Applications/Mocal.app` (or `~/.local/bin/mocal`) when you are ready. On first launch Mocal asks before downloading the 28.7 GiB AI model.

**Not notarized.** Mocal is open source and signed ad hoc, not with a paid Apple Developer ID, so Apple has not reviewed it. A file fetched with `curl` carries no quarantine mark, so macOS opens it without the browser-download prompt; Mocal never adds or removes that mark and does not touch Gatekeeper, XProtect or any other system check. If you download `Mocal.zip` with a browser instead, macOS will warn you and the installer refuses it. If macOS ever shows a warning, read it and decide yourself; approval is in System Settings > Privacy & Security. Read `install.sh` first if you prefer: it is short. Source for every shipped binary: [docs/SOURCE.md](docs/SOURCE.md). Details: [docs/RELEASE.md](docs/RELEASE.md).

## Core principle

Maximize useful local inference throughput within the memory currently available to the application, without sustained system memory pressure or unnecessary swap and SSD writes.

A Mac with little physical memory and a larger Mac with most of its memory occupied by other applications present the same resource-management problem when their usable headroom is equivalent. Optimize for changing headroom, not installed RAM tiers. Use macOS memory pressure and reclaimable memory rather than raw free memory or a fixed RAM utilization percentage. Total physical memory is a compatibility bound, not a runtime allocation target.

Keep useful model data resident when resources permit; progressively release reclaimable model resources while pressure persists and restore them on demand when headroom returns. Do not compete aggressively with other applications or promise acceptable inference when the minimum working set cannot fit.

## Components

| Component | Choice |
| --- | --- |
| Interface | Swift / SwiftUI |
| Agent | [ZeroStack](https://github.com/gi-dellav/zerostack), GPL-3.0-only |
| UI-to-agent transport | ACP over stdio |
| Model | [Qwen4-35B-A3B-oQ3e-mtp](https://huggingface.co/mlx-community/Qwen4-35B-A3B-oQ3e-mtp), the single fixed default checkpoint |
| Inference | [Oxil](https://github.com/zach0028/oxil) is the first benchmark candidate; select one backend based on results |
| Resource control | Existing inference-backend mechanisms, with minimal Rust changes only where needed |

## User experience

On first launch, if the fixed Qwen4 35B Q3 model is missing, show a plain-language download confirmation with the required disk space and download size. On consent, immediately start the resumable verified download regardless of installed RAM or current memory pressure, provided disk space and network are available. Show progress, cancel and retry. Do not make the user choose a model, quantization, provider, port, runtime or technical setting. Do not download before consent. If already downloaded and verified, do not ask or download again.

After download, automatically initialize the bundled inference engine and make the app ready for chat without further setup. Adapt residency and offload to current usable memory, including on low-headroom Macs. Do not silently switch to another model or reject the download because of RAM. If the minimum working set cannot safely run, keep the downloaded model, clearly explain the temporary or hardware limitation and allow retry. Universal safe inference on all Apple Silicon hardware is a development target, not a verified claim.

Closing the window (or quitting with ⌘Q) asks for confirmation and then quits Mocal completely, stopping the model engine and agents; nothing keeps running in the background. Shutdown and log-out are never held up by the question. One native window with browser-style folder tabs. The user simply picks a folder and starts chatting. No project creation, registration, naming, registry or project management screen. A lightweight recent paths list and local conversation history associated with each canonical folder path are sufficient. Opening a recent path may restore or start a conversation; closing a tab must not delete its files or chats. Keep this state outside user project folders and the source repository. Reuse ZeroStack's tools, permissions, context and session storage; all tabs share one model and inference engine.

Each run of consecutive tool calls and thinking in an assistant turn is one collapsed line ("Completed 6 actions", with failures shown in red; the running action while it works). Opening it shows every action's name, status and selectable output; very long output is bounded with "Show all". The chat follows new content only while it is scrolled to the end.

Assistant replies are rendered as Markdown (headings, emphasis, lists, tables, links, code blocks with a copy button). Raw HTML is shown as text and images are never loaded.

The message box has a reasoning choice: Off, Low, High or Extra high, the levels the shipped Qwen4 engine distinguishes. It is sent to the model as `reasoning_effort` with every request of that tab and is not a prompt label. There is no finer or "auto" setting; "Off" is the default. The choice is per tab and per session (not stored), and applies to the next message; changing it restarts only that tab's agent process and reloads its saved conversation. It is unavailable while a reply is running.

Use a local-only inference endpoint and start only necessary processes. No separate gateway, resource-control daemon, supervisor, custom session database, mandatory cloud service or telemetry service. Prefer upstream dependencies without forks.

## Installation requirement

A supported Apple Silicon Mac must be able to install and launch Mocal with one documented terminal command, using only standard macOS utilities and a normal user account. No administrator privileges, sudo, Homebrew, Xcode, Command Line Tools, Git, Rust, Python or other separately installed runtime or build tools may be required by end users.

Use the prebuilt arm64 app with bundled runtime dependencies and automatic model setup. Install into user-owned locations and verify the expected archive SHA-256 and macOS distribution policy before replacing an existing app. See the install command, local test instructions and current release gates in [Installation](docs/RELEASE.md).

## Development

See [TODO.md](TODO.md) for status. Developer notes: [upstream verification](docs/UPSTREAM.md), [ZeroStack](docs/ZEROSTACK.md), [Oxil](docs/OXIL.md), [packaging](docs/RELEASE.md). `scripts/` builds the pinned, patched upstreams and the app bundle; `install.sh` is the end-user installer once a release exists. Published distribution archives are available on [GitHub Releases](https://github.com/YucelPeynirci/Mocal/releases).

## Privacy and licensing

Mocal is licensed under [GPL-3.0-only](LICENSE). Third-party code and model weights retain their own licenses. Preserve required notices and provide corresponding source for covered components when distributing binaries.

Never commit personal paths, credentials, machine-specific configuration, conversations, model weights or generated artifacts.
