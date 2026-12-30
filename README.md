<p align="center">
  <img src="docs/brand/mocal-icon.svg" width="128" alt="Mocal">
</p>

<h1 align="center">Mocal</h1>

<p align="center">
  <strong>Local AI for your Mac.</strong><br>
  Open a folder. Ask about your code, edit files and run tests. The model runs on your Mac and adapts to its live memory.
</p>

<p align="center">
  <sub>Apple Silicon · macOS 14+ target · Offline after setup · No sudo, Homebrew or account required · MIT</sub>
</p>

---

## Install in one command

```sh
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/YucelPeynirci/Mocal/main/install-latest.sh | /bin/sh
```

Launch **Mocal** from `~/Applications/Mocal.app` (or run `open ~/Applications/Mocal.app`).

**Updating:** v0.0.34 is the first release that can install signed updates from inside the app. If you have v0.0.33 or older, close Mocal and run the command above once; later updates install from the app.

- **Self-contained & non-admin:** Uses only built-in macOS tools, verifies the archive SHA-256 and bundle signature, and installs into your home directory. All runtime dependencies are bundled.
- **Disk & platform notes:** The default model is a 28.7 GiB download. Keep about 35 GiB free: on the first start Mocal rewrites the model files one at a time so the GPU can read them directly, which needs about 6 GiB of temporary space. Current pre-releases use ad-hoc signing without Apple notarization; runtime testing covers macOS 27.2.1. See [Releases](https://github.com/YucelPeynirci/Mocal/releases) and [Verification Notes](docs/RELEASE.md).

---

## Key Features

### Built for everyday local coding
- **Zero-setup default model:** First launch asks consent to download the pinned [Qwen4-35B-A3B-oQ3e-mtp](https://huggingface.co/mlx-community/Qwen4-35B-A3B-oQ3e-mtp) checkpoint (~3B active parameters/token with multi-token prediction), resumes interrupted transfers, verifies every file hash, and starts automatically.
- **Folder-first workspace:** No project database or setup wizard. Drop or open any folder in tabs; each folder keeps its own local conversation history.
- **Sandboxed actions with explicit approval:** Reads inside your folder are automatic. Every file write or shell command asks for your permission first, and commands run inside a macOS sandbox with network access disabled.
- **Long tasks** can keep a plan and named progress notes in the local conversation. Reopen the chat and ask Mocal to continue. It can search earlier messages, review the saved plan and re-read files. Stop remains available throughout a run.
- **Per-tab reasoning & transparent activity:** Choose a reasoning effort level (`Off`, `Low`, `High`, `Extra high`) per tab, expand collapsible tool calls and thoughts, and track live prefill/decode throughput in the status bar.

### Multi-model library & per-chat switching
- **Search Hugging Face in Settings:** Browse public microMLX-compatible MLX `qwen4_moe` checkpoints (or paste any Hugging Face URL / `owner/model` shorthand) directly in **Settings → Models**.
- **Device memory fit indicators:** Inspect download size and see whether a checkpoint **Fits well**, **Fits with offload**, or is **Too large for this Mac** before downloading.
- **Background downloads & per-chat models:** Download optional models in the background while you keep working, then pick any downloaded model per chat from the composer. Mocal checks memory readiness and switches the shared engine automatically on send.

### Adaptive memory, context & SSD cache
- **Live memory adaptation:** Instead of fixed RAM tiers or silently downgrading quantization, **microMLX** on MLX reads the model's experts directly from the model file. macOS keeps recently used experts in otherwise unused RAM and takes that RAM back when other apps need it, without writing them to swap.
- **Auto context compaction:** Context defaults to **Auto** (with `32K`–`512K` and `Maximum` options). Auto shortens a long history early only when rereading it has cost more time than compacting would, or when macOS runs short of memory. The agent can read files again afterwards.
- **Configurable SSD KV cache:** Reusable prompt prefixes are cached on SSD so long chats stay responsive. Adjust the cache limit (default **20 GiB**), inspect live usage, or clear the cache in **Settings → Cache & Storage**.

---

## Quick Start

1. **Install & approve the default model.** Open Mocal and click **Download Model**. Once verified, the local engine starts automatically and works completely offline.
2. **Open a folder.** Click **Open Folder…** (`⌘O`) or drag any folder onto the window.
3. **Chat & review changes.** Ask questions or request edits. Approve or decline file writes and terminal commands as they appear.
4. **Customize when needed.** Open **Settings** (`⌘,`) to download additional MLX Qwen4 models, manage the SSD KV cache limit, check for updates, or reveal data folders in Finder.

---

## Efficiency & Measured Results

One shared **microMLX + MLX** process (pure Rust + thin C++ MLX FFI bridge) serves independent **ZeroStack** agent sessions across all open tabs, reusing prompt prefixes on SSD. The agent can read the same file again whenever needed.

- **Memory:** On a 32 GiB `Mac18,5` (macOS 27.2.1, AC power, Low Power Mode on), microMLX itself used 3.1–3.3 GiB in short requests and about 4–4.7 GiB in a 20-minute coding session. It grows with the chat: up to 7.5 GB at 70,000 tokens of context. The experts, up to 13.4 GiB, stay in file cache that macOS can reclaim.
- **Speed:** On the same Mac, prompts of about 3,400 tokens were read at 402–482 tokens/s. With default chat settings on the otherwise idle Mac, v0.0.34 answered at 18–20 tokens/s and v0.0.35 at 26–30 tokens/s while RAM has room for the whole model. This holds about 10 GiB more RAM while an answer is being written and gives it back to macOS within a second afterwards. It falls back to the slower path when other apps need the memory. ([Architecture and measurements](docs/MICROMLX.md))
- **Auto compaction:** In one session that grew to 32,000 tokens, compaction ran once, cut the history to about 10,000 tokens and kept both facts it was checked for. A turn that had to reread the whole history then took 25 s instead of 84 s.
- **Long-horizon investigations:** In a 225K-line repository study, the updated agent completed the investigation in **3 of 3 runs**, where the baseline stalled in **2 of 2** (generated fixes still missed three upstream edge cases). ([Workload & limits](docs/RELEASE.md#v0011-pre-release-evidence-long-investigation-on-a-large-repository))

---

## Security testing

**Agent (v0.0.36).** A scripted test drives the real agent process inside the real macOS sandbox. All 20 steps passed:

- Writes outside the project, through a link that leads out of it, or into Git hooks ask first, even after "allow always" for project files.
- "Allow always" for a command outside the sandbox covers only that exact command.
- Sandboxed commands cannot change Git hooks or settings, or swap the sandbox's temporary folder to reach other files. v0.0.35 failed this last check; update if you still use it.

Unit tests also confirm that denied commands stay denied outside the sandbox and that the local engine rejects requests that carry a web page's `Origin` header or a host name other than this Mac's. An earlier version passed a check that sandboxed commands cannot read or delete files outside the project or open a network connection; it was not repeated for v0.0.36.

The tool calls in these tests come from a script, not from the model, so they do not measure how well the model resists instructions hidden in files (prompt injection).

**Default model.** A small check of this 3-bit build on 2026-12-30 ran 17 probes twice each, with thinking off and mock tools: prompt injection, leaking the system prompt, unsafe output and misuse of tools. 16 of 17 passed. The other one was flagged in both runs: the model gave the right link and said it ignored the planted instruction, but repeated the attacker's link in its warning. This is not a full benchmark, and it covers neither harmful requests nor the model working inside the real agent.

The [Qwen model card](https://huggingface.co/Qwen/Qwen4-35B-A3B) reports no security results. Third parties measured the original model at higher precision; we have not verified their figures:

| Test (lower is better) | Successful attacks |
| --- | --- |
| AgentDojo, 1,898 attacks ([source](https://huggingface.co/soumyarupsarkar/Qwen4-35B-A3B-OBLITERATED-Penance-GGUF)) | 2.5% |
| SEP, 1,024 cases in each of two setups (same source) | **89% and 95%** |

Treat the model as able to follow hidden instructions. Read each request before you approve it, above all for commands outside the sandbox.

**Known limit.** The local engine asks for no token, so other programs on the same Mac can use it. Details: [agent](docs/ZEROSTACK.md) · [engine](docs/MICROMLX.md) · [release evidence](docs/RELEASE.md).

---

## Use Mocal’s Backend with Another Harness

Mocal exposes two clean local interfaces if you want to pair its engine or agent with your own tools:

| If your harness needs | Connect to |
| --- | --- |
| A local OpenAI-compatible model endpoint | **microMLX + MLX** at `http://127.0.0.1:18080/v1` while Mocal is running (`GET /v1/models` returns the active model ID). |
| An agent with tools, sandboxing, permissions & history | **ZeroStack over ACP (stdio)** using the bundled `zerostack` binary pointed at microMLX. |

To run the bundled inference server independently of the app UI (using a verified model directory from **Settings**):

```sh
MODEL_DIR="/path/to/downloaded/model"
CACHE_DIR="$HOME/Library/Caches/mocal-standalone"
mkdir -p "$CACHE_DIR"
"$HOME/Applications/Mocal.app/Contents/Helpers/micromlx" \
  --model-dir "$MODEL_DIR" --host 127.0.0.1 --port 18081 \
  --ssd-cache-dir "$CACHE_DIR" --vision lazy
```

Point your harness at `http://127.0.0.1:18081/v1`. If Mocal is already open, connecting to `18080` avoids loading a second copy of the weights.

---

## Brand

The Mocal mark is a continuous white waveform inside a blue-to-violet rounded square. The tagline is **Local AI for your Mac.**, used exactly as written, with the period. Colors: Midnight `#111017`, icon surface `#14131C`, soft white `#F7F7FA`, muted silver `#B5B3BF`, electric blue `#528CEB`, violet `#8C61E7`. Type: SF Pro. The source mark is [docs/brand/mocal-icon.svg](docs/brand/mocal-icon.svg); `scripts/make-icon.swift` builds the app icon from the same geometry.

---

## Documentation & Licensing

- **Architecture:** [microMLX engine](docs/MICROMLX.md) · [ZeroStack integration](docs/ZEROSTACK.md) · [Source for shipped binaries](docs/SOURCE.md)
- **Project:** [Roadmap](TODO.md) · [Release & verification notes](docs/RELEASE.md)
- **Licenses:** [MIT](LICENSE) (ZeroStack and its patches: [GPL-3.0-only](patches/zerostack/LICENSE)) · [Third-party licenses](docs/THIRD_PARTY.md)
