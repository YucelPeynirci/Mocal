# Installation

The prebuilt arm64 ZIP contains the app, ZeroStack, Oxil, both MLX libraries, the Metal library and the fixed model manifest. The installer uses only macOS tools and writes under `~/Applications`. The app keeps its model, chat data and cache under `~/Library/Application Support/Mocal`. Opening a project allows approved file changes in that project.

Given `install.sh`, a trusted HTTPS archive URL and its expected SHA-256 digest from a trusted source, install or update with one terminal command.

```sh
/bin/sh install.sh "$MOCAL_ZIP_HTTPS_URL" "$MOCAL_ZIP_SHA256"
```

**Permanent end-user one-liner (install or update).** Close Mocal before updating.

```sh
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/YucelPeynirci/Mocal/main/install-latest.sh | /bin/sh
```

The bootstrap queries public GitHub releases (including pre-releases), skips drafts and incomplete releases, and selects the newest publication with uploaded `Mocal.zip` and `install.sh` assets. It fetches that version-specific installer over HTTPS. Every release must contain the ZIP and its generated installer: run `scripts/make-release-installer.sh Mocal.zip <https URL of that release's Mocal.zip> install.sh` to pin its archive URL and SHA-256, then publish both assets. Do not change the permanent command when publishing. No GitHub CLI or account is needed. The archive hash, bundle verification, rollback, and minimum macOS checks remain in the version-specific installer. The bootstrap relies on the public GitHub API and the trusted repository; it fails without installing if the API or download fails.

The digest pins the expected bytes. The installer checks the archive, free space, bundle signature and macOS distribution policy before moving the installed app. It uses staging, a lock and two renames on the same volume. On ordinary failure or catchable interruption during replacement, it restores the previous app. After an abrupt termination during replacement, the prior app may be at `~/Applications/.Mocal.previous`. If the lock remains, check its PID with `readlink` and verify the installer has exited before removing the stale lock. Restore the backup if the app is missing. If both exist, verify the current app before removing the backup. Model and chat directories are independent of replacement.

## First use

1. Open Mocal and choose **Download Model** to consent to the fixed Qwen4 model transfer. The app shows the transfer size (28.7 GiB for a fresh setup) and current disk space. Pause and resume retain usable partial files. Dropped connections and server 5xx/429 responses resume automatically (up to 8 tries with backoff, reset whenever bytes arrive); other failures show a plain message with **Resume Download**. The Mac is kept from idle sleep during the transfer. The pinned manifest supplies per-file SHA-256 hashes.
2. After verification the app starts the engine automatically. If memory is temporarily limited, close competing apps and choose **Try Again**. The model choice stays fixed.
3. Open a project folder and start a chat. Review each requested write or terminal command and approve or decline it. Each folder has its own conversation, and tabs share one engine. After an engine failure, **Try Again** restarts the engine. Send a new prompt to continue the conversation.

## Local verification and open gates

- Local packages are ad-hoc signed. `/bin/sh install.sh --local-test /absolute/archive-directory` reads the ZIP and sidecar into a separate `~/Applications/Mocal Test` destination, checks the checksum and bundle integrity, and leaves launch to the tester. A local ad-hoc signature checks bundle integrity only. A download from the internet must pass macOS distribution policy. The project has no distributable archive or configured host.
- A fresh temporary HOME and stock PATH exercised install, replacement, reinstall, incomplete and bad archives, checksum and signature failures, disk shortfall and rejection of an HTTP URL. Failed updates preserved the working package. The installed app also opened a visible window with a fresh Foundation home and stock PATH. No model directory or engine process appeared before consent. The host still had Xcode and Homebrew installed. The untouched Apple Silicon Mac with a standard non-admin account remains a release gate.
- Recursive arm64 Mach-O, rpath and Metal asset checks passed for the local package. The MLX 0.32.5 Homebrew build, including JACCL, needs macOS 27.0. The package declares that minimum and was built on macOS 27.2.1. Supporting macOS 14 requires libraries built and tested for that target. `scripts/audit-app.py` checks the lower target explicitly.
- Loopback fixtures verify interrupted and cancelled downloads, checksum rejection, and progress and content when a server responds to a resume request with the full file. A full fresh transfer, setup click-through and first chat on a clean Mac remain open.
- Complete redistributable notices and source materials before distributing binaries. See [Third-party components](THIRD_PARTY.md).

- Pre-release builds used another name. On first launch Mocal renames that user-owned Application Support directory to `Mocal` (no copy, so the downloaded model stays in place) and copies recent and open folders from the old preferences domain into empty keys (`app/Sources/Mocal/LegacyMigration.swift`, unit-tested). An app installed under the old name is not removed; delete it by hand.

## Local test package (2026-12-17, not distributable)

Built from the pinned, patched ZeroStack and Oxil and MLX 0.32.5 (JACCL, Metal) with `scripts/package-app.sh`; ad-hoc signed. `audit-app.py --local` reports a package minimum of **macOS 27.0**: `libmlx` and `libjaccl` are built for 27.0, the Swift app for 14.0 and the Rust binaries for 11.0. All Mach-O files are arm64 and no Homebrew path remains. **Supported macOS is 27.0 or newer**; older systems need MLX rebuilt for their target.

Verified on a 32 GiB Mac with the real 28.7 GiB model (every file matched its manifest SHA-256): launching the packaged app with the model present started the bundled engine without a click; a real completion returned; a real ZeroStack ACP `write` call asked permission and wrote the file through the packaged agent; the engine was 2.1-2.3 GiB resident at idle and during that call, swap was unchanged and memory pressure normal. A clean-HOME, stock-PATH, non-admin install, reinstall, corrupt-archive rejection and tampered-bundle rejection all behaved. Killing the app with SIGTERM now stops the engine and agents; an engine orphaned by SIGKILL is stopped (only this bundle's exact binary) at the next start.

Not done: GUI click-through (no screen or input automation here), `syspolicy_check distribution` (fails: ad-hoc signature, no Developer ID or notarization; only an Apple Development identity exists on this Mac), Apache-2.0 NOTICE and per-crate notices in the bundle, Corresponding Source offer. No release was created.

## Distribution without notarization (decision and evidence)

Apple's Gatekeeper assesses files that carry `com.apple.quarantine`. Browsers and other quarantine-aware apps add it; `curl` does not (Apple DTS: Unix tools such as curl and scp do not quarantine what they download). Apple silicon still requires every executable to carry a valid signature, so the bundle is ad-hoc signed and verified with `codesign --verify --deep --strict`. The upstream project oMLX does the same: its build script ad-hoc signs the app and its Homebrew formula ad-hoc re-signs libraries; a paid Developer ID is not needed for a curl or Homebrew install. oMLX's updater also deletes the quarantine attribute; **Mocal does not do that** and never changes it.

Because `syspolicy_check distribution` can only pass for a Developer ID notarized build, the installer no longer requires it unconditionally. It requires it only when the archive or app does carry the quarantine attribute (a browser download), and then refuses, since the build cannot pass it. Evidence on macOS 27.2.1 with the real package: `spctl --assess` says `rejected` (not notarized) while the same bundle installed by the one-liner opened through LaunchServices (`open`) with no prompt and ran the real engine; a quarantined copy of the archive was refused by the installer. A quarantined launch was not tried, to avoid leaving a system dialog on the tester's screen; it follows Apple's documented behavior. Nothing is approved on the user's behalf.

## v0.0.1 test pre-release evidence

Asset `Mocal.zip` SHA-256 `960254268e01e496ba8726be53fe597c63d8779726fd5b11f3bb0d475122abf2`, pinned in the release `install.sh`. From the real GitHub download, with `env -i`, a clean temporary HOME and stock PATH, without sudo (the test account is in the macOS admin group, so a standard non-admin account on a separate device is still untested): install, reinstall, launcher, signature check, app opened through the launcher with a window, engine ready, real completion, real ZeroStack `write` call with permission through the installed agent (2.2 GiB engine RSS, swap unchanged), SIGTERM leaves no engine. Not covered: click-through of the window, a clean Mac, macOS below 27, sustained memory pressure.

## v0.0.5 pre-release evidence

Built with `scripts/package-app.sh` (ZeroStack patches 0001-0005, Oxil patches 0001-0006; both patch series re-applied to pristine pinned checkouts and compared byte-for-byte with the built trees). `audit-app.py --local` passes (macOS 27.0 minimum) and the bundle signature verifies. Swift tests (31, one skipped without a real agent) and the ZeroStack suite (1,044) pass; `tests/context_e2e.py` passes.

On the 32 GiB development Mac with the real model, from the app's own window: the bottom bar shows `Context: unknown` for a fresh or resumed chat, then `Context: 2,123 / 1,048,576 tokens` style figures after a reply, per tab (a second tab stays `unknown`; switching back restores the first tab's figure). Replies were English to an English request and followed a Turkish and a German request in those languages. The same run with a 13 GiB incompressible allocation (available memory 9-10 GiB, pressure Normal, swap unchanged at 0.4 GiB) behaved the same, with 13 s for the first reply after the allocation versus 7 s without. Real compaction was exercised only with a test-only small window (see ZeroStack integration); the product window (about 1M tokens) was not filled. Resumed chats now show the stored user messages again (they were dropped before).

Not tested: a physical 8 GB Mac (no such machine here; only equivalent live headroom of about 9 GiB on a 32 GiB Mac), sustained Warn/Hard memory pressure, a clean non-admin Mac, a click-through with real mouse input, macOS below 27.

## v0.0.6 pre-release evidence

ZeroStack patches 0001-0006 (0006 re-applied to the pristine pin and compared byte-for-byte with the build tree); Oxil unchanged (0001-0006). New `tests/context_e2e.py` cases against the stub: a large prompt with a warm prefix, a short slow prompt and a large prompt with a cached prefix but a slow first token never compact; a large uncached prompt with a slow first token on consecutive turns compacts once (`measured -> compacting -> estimated`) and then waits out the cooldown. Unit tests cover the slow-prefill and gain/cooldown rules. ZeroStack suite 1,046 passed, Swift tests 31 (one skipped without a real agent) with 0 failures. A real Qwen4 compaction with a test-only window recalled the first-message code word afterwards. Early compaction itself was exercised only against the stub (a real 24K+ uncached repeated prefill takes minutes per turn and was not reproduced); the real-engine prefill measurements are in the ZeroStack integration notes. Without a measured slowdown the v0.0.5 behaviour is unchanged. Still not tested: a physical 8 GB Mac, sustained Warn/Hard pressure, a clean non-admin Mac, a click-through with real mouse input, macOS below 27, filling the 1M window.

### v0.0.6 low-memory competition test (32 GiB Mac, not an 8 GB device)

Isolated engine and cache on the SSD2 test volume, real agent over ACP (1M window, compaction on), a fresh engine started *after* an incompressible, touched allocation sized to leave Mocal a given working area. A watchdog killed the allocation at pressure level 4, swap growth above 3 GiB or under 1 GiB available. Ten turns (code word, four-sentence answers, two pasted-text turns, recall; context grew to about 4K tokens):

| Working area left | Median / max turn | Engine GPU memory | Swap delta | Pressure | Compactions | Recall |
|---|---|---|---|---|---|---|
| none (about 25 GiB) | 2.6 s / 7.7 s | 16.5 GiB | 0 | 1 | 0 | correct |
| about 16 GiB (8 GiB held) | 3.9 s / 8.8 s | 16.0 GiB | 0 | 1 | 0 | correct |
| about 11 GiB (16 GiB held) | 8.5 s / 13.0 s | 7-8 GiB (engine shed) | 0 | up to 2 (warn) | 0 | correct |
| about 8 GiB (20 GiB held) | first turn 17.7 s | 4.4-4.9 GiB | +3.0 GiB | up to 2 | 0 | correct, but see below |

Direct decode speed was 20-35 tok/s with no competition and 8-10 tok/s at 11 GiB; KV mode was `tq4` throughout and no KV footprint figure beyond total GPU memory is reported. The 8 GiB run was cut short by the safety watchdog: starting the engine under a 20 GiB allocation pushed 3 GiB of other processes to swap, so the allocation was released after the first turn and the remaining nine turns ran unconstrained; they are not evidence for 8 GiB. Only the first turn (17.7 s, 8 tok/s, `soft` engine pressure, no failure) was measured at that level. No compaction fired in any run, as intended, since memory pressure alone does not compact. A 32 GiB Mac with a synthetic allocation does not reproduce an 8 GB device (different OS footprint, GPU wired limit and compressor behavior); no physical 8 GB device was tested. Sustained 8 GiB operation remains unverified.


## v0.0.7 pre-release evidence

Oxil patch 0007 (one constant; see docs/OXIL.md "Patch 0007") on top of 0001-0006, ZeroStack 0001-0006 unchanged. Oxil patch series re-applied to the pristine pin and compared with the build tree; the three expert-slot Metal unit tests pass; ZeroStack tests and the context policy, English UI and bottom bar are unchanged. Measured on the 32 GiB development Mac with the real model and pinned slot counts: 12-18% fewer expert misses and bytes read at 32-64 slots and 7-9% higher decode speed with a warm page cache; no change at 192 slots or with all experts resident; no speed change with a 15 GiB competing allocation. Outputs at small tiers differ in wording from the old policy as they already do between slot tiers. Not tested: a physical 8 GB Mac, physical SSD read counts, sustained Warn/Hard pressure, a clean non-admin Mac, macOS below 27.

## v0.0.8 pre-release evidence

Oxil patch 0008 (docs/OXIL.md "Patch 0008") on top of 0001-0007; ZeroStack, context policy and English UI unchanged. Measured on the 32 GiB development Mac, real model, pinned slots, warm cache: +8% decode at 32 and 64 slots (24.2 and 28.7 tok/s), 30-40% less miss stall, prefill of a 3.3K-token prompt 15-27% faster at 32/64 slots, no change at 192 slots or with all experts resident (38.8 tok/s mean). With a 15 GiB competing allocation: 10.6 tok/s (was ~10.2); physical reads dominate there. Process footprints with the app idle: Mocal UI 37 MB, ZeroStack 4.5 MB, engine 4.6 GiB (all GPU/unified); no unused memory proven, nothing removed. Prefill group outputs are not bit-identical at small tiers (bf16 rounding; max 0.0156 per element in 85 of 658 groups checked); no logits comparison. Not tested: a physical 8 GB Mac, physical SSD reads, sustained Warn/Hard pressure, a clean non-admin Mac, macOS below 27.

## v0.0.9 pre-release evidence: macOS 14.0 deployment target

**Cause of the macOS 27 minimum.** Homebrew's MLX 0.32.5 formula declares `depends_on macos: :sonoma` and MLX's CMake accepts any deployment target of 14.0 or newer. The 27.0 came from the bottle being built on macOS 27 with the host as the target: libmlx and the Metal library (`air64_v29-apple-macosx27.0.0`) and libjaccl all carried it. Swift (14.0) and Rust (11.0) were already lower.

**What changed.** `scripts/build-mlx.sh` builds the same pinned MLX 0.32.5 source (SHA-256 pinned archives: MLX, metal-cpp 26, gguflib, fmt 12.1.0, nlohmann json 3.11.3) with `CMAKE_OSX_DEPLOYMENT_TARGET=14.0`, on the Xcode 27 SDK and Metal Toolchain 27B47 (the toolchain had to be installed on the build machine with `xcodebuild -downloadComponent MetalToolchain`; end users need nothing). Upstream CMake then compiles the Metal library for `air64_v26-apple-macosx14.0.0` (Metal 3.1), omits the Neural Accelerator (NAX) kernels, and selects `no_jaccl.cpp`, so `libmlx` no longer links JACCL (RDMA over Thunderbolt, irrelevant to one-device inference) and `libjaccl` is not shipped in the base variant. No clang availability warning appeared in the MLX or Oxil builds; Oxil's own kernels are runtime-compiled by the system and use no Metal 4 or tensor APIs. The engine and ZeroStack are unchanged apart from the deployment target. `scripts/audit-app.py` now also reads the Metal library's target, rejects JACCL in the base variant, and enforces 14.0 for distribution builds (the v0.0.8 package fails that audit on libjaccl, as expected).

**Performance cost found and avoided.** On this Apple M6 Mac the 14.0 build lacks the NAX kernels: decode was unchanged (38.0 vs 38.1 tok/s mean), but prefill of a 5.5K-token prompt took 18.7 s instead of 11.5 s (+60%), and temperature-0 outputs changed wording (different kernels, same quality class: math and translation answers stayed correct). So the package ships two engines: `Helpers/oxil-server` + `Resources/mlx` (target 14.0) and `Helpers/oxil-server-nax` + `Resources/mlx-nax` (target 27.0, the v0.0.8 build, with NAX and JACCL). The app starts the second only on macOS 27 or newer (`Engine.bundledExecutable`, unit-tested); older systems use the first. The package minimum is 14.0; the zip grows from 88 MB to 140 MB. The 27.0 variant reproduced v0.0.8 exactly on the real model (identical output hashes, same tok/s and prefill time).

**Verified here (macOS 27.2.1, Apple M6, 32 GiB).** Every Mach-O in the bundle audited: arm64 only, base variant minos 14.0 (zerostack 11.0), no external or Homebrew paths, Metal library target 14.0; signature verifies; Info.plist `LSMinimumSystemVersion` 14.0. Real Qwen4 short inference through the 14.0 engine: full residency 38.0 tok/s, 64 pinned slots 28.4 tok/s (28.8 with the 27.0 engine, as in v0.0.8), the expert-slot Metal tests and the raw-bytes roundtrip test pass against the 14.0 MLX. Swift tests include the new engine-selection cases. Install, update and the permanent `install-latest` command are exercised on this macOS version.

**Not verified.** No Mac running macOS 14, 15 or 26 and no safe VM was available, so **the 14.0 deployment target is a build-time guarantee, not a runtime test on an older OS**: whether the engine launches and the Metal kernels run on macOS 14/15/26, whether the ZeroStack `sandbox-exec` profile behaves identically there, and the minimum is therefore *claimed from the build targets and upstream's stated support (Sonoma), not tested*. Also not tested: macOS 26.2–26.x with NAX (deliberately not used; the NAX variant is only selected on 27+), Intel Macs (unsupported), a physical 8 GB Mac, a clean non-admin Mac, sustained Warn/Hard pressure, and chips older than M6 (M1-M4 do not use NAX kernels, so they should behave like this base build, but it was not run there).
