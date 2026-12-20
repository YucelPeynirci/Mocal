<img src="docs/images/icon.png" width="96" alt="Mocal app icon">

# Mocal

**A local AI agent for your Mac.** Open a folder and ask Mocal to explain code, make a change, or run tests. Mocal runs a 35B model on Apple Silicon and adjusts how much memory it uses as other apps make demands on your Mac.

## Install

```sh
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/YucelPeynirci/Mocal/main/install-latest.sh | /bin/sh
```

Open **Mocal** from your home Applications folder, or run `open ~/Applications/Mocal.app`. Close Mocal and rerun the install command to update.

The installer uses macOS tools, verifies the archive checksum and app signature, and installs in your home directory. The app bundles its runtime. You can install with a standard user account, with no sudo, Homebrew, developer tools, or account setup.

**Apple Silicon · macOS 14+ deployment target · about 29 GiB for the default model.** Current pre-releases use ad-hoc signing without Apple notarization. Runtime testing covers macOS 27.2.1. See the [releases](https://github.com/YucelPeynirci/Mocal/releases) and [verification notes](docs/RELEASE.md) for coverage.

## Open a folder and start chatting

- **First launch.** Approve the one-time download of [Qwen4-35B-A3B-oQ3e-mtp](https://huggingface.co/mlx-community/Qwen4-35B-A3B-oQ3e-mtp). Mocal resumes interrupted downloads, verifies the files, and starts the engine automatically. Inference works offline once the model is ready.
- **Work in tabs.** Each folder has its own local conversation history. The agent can read files in the folder and asks before writing files or running commands. Shell commands run in a macOS sandbox with network access denied.
- **See what the agent is doing.** Expand tool activity, choose a reasoning level per tab, and check the current chat’s context usage alongside the shared engine’s latest completed prefill and decode rates.
- **Explore Settings when you need it.** Open model, conversation, and cache folders in Finder. **Model Source** shows the default download URL and lets you try a compatible public Hugging Face MLX Qwen4 MoE model for the current launch.

## How Mocal keeps local work efficient

- **One engine for all tabs.** A single Oxil process on MLX serves independent ZeroStack sessions. The default 3-bit mixture-of-experts model activates roughly 3B parameters per token and uses multi-token prediction.
- **Memory adapts during inference.** Oxil uses live macOS memory pressure and available headroom. It keeps frequently used experts in memory, reads other weights from the SSD as needed, and releases caches and expert slots in bounded steps when pressure persists. It restores capacity on demand while keeping the same model and quantization.
- **Less repeated work in long sessions.** Oxil reuses cached prompt prefixes. ZeroStack detects repeated tool calls and can resume with a note about what it already examined. It summarizes older context when the window or sustained uncached prefill cost calls for it.

On a 32 GiB Mac mini M6 (macOS 27.2.1, AC power, Low Power Mode on), adaptive prefill brought time to first token for one cold 18.3K-token prompt down from **about 65 s to 40 s**, with 64 expert slots pinned, two decode slots configured, and a 12 GiB engine ceiling. No new swapouts were observed in those runs. [Method and concurrent-request trade-off](docs/OXIL.md#patch-0018-large-prefill-steps-unless-a-request-is-waiting)

In one 225K-line repository study, the updated agent completed the investigation in **3 of 3 runs**, after the baseline got stuck in **2 of 2**. The generated fixes still missed three upstream edge cases. [Workload, results, and limits](docs/RELEASE.md#v0011-pre-release-evidence-long-investigation-on-a-large-repository)

## Use the backend with another harness

Mocal’s native UI, agent, and inference engine communicate through two interfaces. Use the one that matches what your harness already does.

| Your harness needs | Connect to |
| --- | --- |
| A local model provider for its own agent loop and tools | **Oxil + MLX.** Set its OpenAI Chat Completions base URL to `http://127.0.0.1:18080/v1` while Mocal’s engine is ready. Query `GET /v1/models` for the model ID. |
| An agent with tools, permissions, and session persistence | **ZeroStack over ACP (stdio).** Launch the patched ZeroStack binary as an ACP subprocess and configure its provider to point at Oxil. The ACP client handles permission requests. |

For an engine independent of the app’s lifecycle, run the bundled server yourself. Use the verified model folder from **Settings**, and keep the app bundle intact so Oxil can load its bundled MLX libraries.

```sh
MODEL_DIR="/path/to/downloaded/model"
CACHE_DIR="$HOME/Library/Caches/mocal-standalone"
mkdir -p "$CACHE_DIR"
"$HOME/Applications/Mocal.app/Contents/Helpers/oxil-server" \
  --model-dir "$MODEL_DIR" --host 127.0.0.1 --port 18081 \
  --ssd-cache-dir "$CACHE_DIR" --vision off
```

Point the harness at `http://127.0.0.1:18081/v1`. If Mocal is already open, reusing its running engine avoids loading a second copy of the model. When you connect directly to Oxil, your harness owns tool execution, permissions, and conversation history.

[Oxil integration](docs/OXIL.md) · [ZeroStack integration](docs/ZEROSTACK.md) · [Source for shipped binaries](docs/SOURCE.md)

## Development

[Roadmap](TODO.md) · [Packaging and test evidence](docs/RELEASE.md) · [GPL-3.0-only](LICENSE) · [Third-party licenses](docs/THIRD_PARTY.md)
