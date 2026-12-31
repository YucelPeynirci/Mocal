# Installation

**Benchmark conditions.** The project owner confirmed that the historical in-house benchmarks reported here ran with macOS Low Power Mode enabled.

The prebuilt arm64 ZIP contains the app, ZeroStack, microMLX, `libmlx.dylib`, the Metal libraries and the fixed model manifest. The installer uses only macOS tools and writes under `~/Applications`. The app keeps its model, chat data and cache under `~/Library/Application Support/Mocal`. Opening a project allows approved file changes in that project.

### In-app updates

Packaging bundles `release/update.pub`, the release signer's raw 32-byte Ed25519 **public** key (`MOCAL_UPDATE_PUBLIC_KEY` overrides the path). After packaging, run `swift scripts/sign-update.swift sign <private-key> release/update.pub Mocal.zip` to write `Mocal.zip.sig`. Keep the private key out of Git, with an offline backup: losing it ends in-app updates for installed builds. Sign the 64 lowercase ASCII hexadecimal characters of the final ZIP SHA-256, without whitespace or a newline. Publish the raw 64-byte detached signature as `Mocal.zip.sig` alongside `Mocal.zip`. Preserve the trusted public key across builds. Bootstrap the first trusted build through an independently verified installation. Builds without a bundled key and releases without a valid signature cannot perform in-app replacement. Never obtain a replacement key from the release feed.

The updater uses the installer's lock and recovery paths. It checks the bundle identity, version and minimum OS before an atomic exchange on the installation volume. It keeps the old app until Launch Services reports success and swaps it back on failure.

### Command-line installation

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

Isolated engine and cache on a separate test volume, real agent over ACP (1M window, compaction on), a fresh engine started *after* an incompressible, touched allocation sized to leave Mocal a given working area. A watchdog killed the allocation at pressure level 4, swap growth above 3 GiB or under 1 GiB available. Ten turns (code word, four-sentence answers, two pasted-text turns, recall; context grew to about 4K tokens):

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

## v0.0.10 pre-release evidence: one engine, NAX kernels in a separate Metal library

v0.0.9 shipped two engines and two MLX copies (zip 88 MB to 140 MB) to keep the Neural Accelerator (NAX) prefill speed. v0.0.10 replaces that with one engine and one `libmlx` at target 14.0.

**Why one binary can work.** Upstream MLX decides NAX at run time (`is_nax_available()`: `__builtin_available(macOS 26.2)` plus a GPU generation check) and loads every Metal kernel from a library by name. Only the build gate was tied to the deployment target, because the NAX kernels need Metal 4 and `air64_v28-apple-macosx26.2.0`, which a macOS 14 library cannot contain. `patches/mlx/0001-separate-nax-metallib.patch` (CMake plus the 11 NAX kernel lookups in `nojit_kernels.cpp`) builds the NAX kernels at 26.2 into `mlx_nax.metallib` and makes them load from it. `libmlx` and `mlx.metallib` stay at 14.0 and are byte-identical in kernels to the v0.0.9 base build; `mlx_nax.metallib` is opened only on macOS 26.2+ with an NAX-capable GPU, so older systems never load it. JACCL needs a 26.2 target, is not linked and is not shipped. No runtime compilation, service, polling or download was added.

**Measured on this Apple M6 Mac (macOS 27.2.1, 32 GiB), same prompts and slot budgets.** Zip 140 MB to 90.5 MB (v0.0.8: 88 MB); installed 452 MB to 269 MB. Full residency (auto slots): output hashes identical to v0.0.8 on all 8 requests (one earlier run under background load differed in 3 round-1 outputs, a repeat was identical), 37.0 tok/s mean, footprint 16.5 GiB. 5.5K-token prefill 16.2 s first and 11.4 s warm, the v0.0.8 values (16.5/11.5 s, same output hashes); the 14.0 build without NAX needed 23.0/18.7 s. 64 pinned slots 28.9 tok/s, footprint 7.05 GiB (v0.0.8: 28.8). The three expert-slot Metal tests pass against this MLX. The package audit checks both Metal libraries' targets (base must be 14.0, NAX at most 26.2), rejects JACCL, and requires every Mach-O to be 14.0; the signature verifies.

**Not verified.** As in v0.0.9, no Mac with macOS 14, 15 or 26 was available. The path where NAX is off (macOS below 26.2, or M1-M4 on newer macOS) is the upstream non-NAX code, which was exercised only through the v0.0.9 base build (same kernels), not on those systems. macOS 26.2-26.x with NAX is untested. The NAX library now also loads on macOS 26.2+, not only 27+.

## v0.0.11 pre-release evidence: long investigation on a large repository

**Benchmark.** Packaged ZeroStack (ACP, guarded, required macOS sandbox, window 1,048,576) with the packaged Oxil and the real Qwen4 model, as the app configures them, on an isolated clean checkout on a separate test volume of SQLFluff at commit `5e6c6e8` (6,941 files, about 225K lines of Python; 2026 code, a repository and task the model cannot have memorised). Three prompts in one session: (1) read-only exploration with file:line evidence of how a rule is registered and run, how the BigQuery dialect parses routine parameters and `FOR ... IN`, how RF02 decides "unqualified", and how yaml rule tests run; (2) a real bug fix from the repository's own history (PR 9524: RF02 reports BigQuery function/procedure parameters and loop variables as unqualified columns), with tests and diff review; (3) recall questions answered without tools. Acceptance, applied after the run and never shown to the agent: the upstream test file from the fix PR run against the agent's change, the existing RF/AL rule suites (1,382 tests), files changed and stray files.

**Baseline (v0.0.10), 2 runs.** Prompt 1 failed both times: the model repeated the same three reads (179 times each; run 1) or cycled through a few files (run 2) until the 200-turn limit (532 and 133 identical repeats, 613 and 233 calls, 20 and 10 minutes). Hitting the limit rolls the whole turn back, so the exploration and its report were lost, and the later recall question was answered "I did not read any files". The system prompt tells the model repeated reads are blocked, but upstream's `deny_repeated_reads` is off by default, so nothing ever was. Prompt 2 ran to the limit in one of two runs. Tool output limits, prefix reuse and the 1M window were not the problem: 99% of prompt tokens were cached (uncached prefill 240-290K tokens in 31-35M processed), decode stayed about 44 tok/s and the footprint 20 GiB.

**What did not work (removed).** `deny_repeated_reads` alone: 1 of 2 runs still looped (on `grep`). Refusing identical `grep`/`find_files`/`list_dir` calls too: 1 of 2 still ended at the turn limit, wandering over small windows of the same files. Adding wider minimum reads and a 400-turn limit: 1 of 2 looped, the model ignoring 386 "blocked" results in a row. A progress-note prompt moved the model to `bash` and a `bash` loop. All reverted. A 30,000-token test window (stress for compaction) also still ended prompt 1 at the turn limit after two loop restarts; with that window the in-turn behaviour is not claimed to work.

**What shipped.** ZeroStack patch 0007 (loop breaker, below), patch 0008 (shell temp files outside the project) and `deny_repeated_reads = true` in the generated config. With them, 3 of 3 runs completed prompt 1 (286 s, 767 s with one restart, 566 s with one restart) and prompt 2 (210, 202, 298 s) and answered the recall questions from the session history (RF02.py:14, procedure_parameter_list at dialect_bigquery.py:3412, the yaml test loader, the changed files; some line numbers inside RF02.py for the old exemptions were off by up to 15 lines). Per run, baseline versus shipped: 659 / 435 versus 127 / 311 / 258 tool calls; identical repeated calls 533 / 265 versus 2 / 17 / 6; total 1,452 / 1,613 s versus 509 / 981 / 876 s for all three prompts; prompt tokens processed 31 M / 35 M versus 2.0 M / 15.4 M / 9.8 M; uncached prefill 290K / 240K versus 72K / 148K / 140K tokens; output tokens 41K / 51K versus 16K / 30K / 26K; decode 43-45 tok/s throughout; peak engine footprint 18.8-20.2 GiB (all experts resident on a 32 GiB Mac). No stray `xcrun_db` file remained in the repository in any run after patch 0008 (it appeared in every earlier run).

**Quality of the fix, honestly.** All runs, baseline and shipped, produced a working change for the stated bug (the agent's own tests pass, except in the one baseline run that never ran them; 22-35 added source lines, 59-78 test lines, two files) but none passed the three upstream edge cases that the task text did not spell out: a parameter of one function must not exempt the same name in another function, a struct field of a parameter, and a loop variable outside its loop. The agent crawls the whole file for parameters instead of the enclosing routine. That is model accuracy, not something these changes address; no gain is claimed. The RF/AL regression suites otherwise pass (1,379 of 1,382).

**Not tested.** A real mid-turn compaction on a large repository with the full window (the 1M window was never filled; compaction runs after a turn, and the session keeps each turn's final answer, not its raw tool output), repositories other than this one, reasoning levels other than Off, a physical 8 GB Mac, macOS below 27, sustained Warn/Hard pressure. Three runs per arm is a small sample.

## v0.0.12: download progress stays visible

The setup screen showed "Checking the download…" without progress during the model transfer. After the first file's checksum check the state stayed `verifying` and later byte updates were ignored. `verifying` now carries the progress, the bar and Pause stay on screen, and new bytes always return to `downloading` (`Store.Setup.afterBytes`, unit-tested). Build and Swift tests pass (32, 7 skipped without env); a full real 28.7 GiB click-through was not repeated.

## v0.0.13 pre-release build

Use `APP_VERSION=0.0.13 APP_BUILD=13` for packaging. Build the locked Rust components with
`RUSTFLAGS` remapping the release source, Cargo registry, and Rust toolchain directories
with `--remap-path-prefix`. Build MLX with `MOCAL_RELOCATABLE_METAL_PATH=ON` so it keeps
the bundle lookup without recording the build directory. The packager removes Mach-O
debug records before signing. Audit the packaged binaries
for machine-specific paths before publishing. Publish the version-specific installer,
ZIP, checksum and corresponding-source archives together.

## v0.0.27 pre-release evidence

First release with the microMLX engine (pin in `scripts/build-micromlx.sh`) in place of Oxil, MLX 0.33.0, and ZeroStack patches 0001-0005. microMLX tests (23) and Swift tests (62, 8 skipped) passed; the ZeroStack suite (1,131) passed on the same patch set. `audit-app.py` strict passes (14.0) and no build-machine path was found in the bundled binaries. On a 32 GiB Apple Silicon Mac (macOS 27.2.1, AC power, Low Power Mode on) the packaged engine loaded the pinned Qwen4 model and the packaged ZeroStack answered a chat and ran three shell calls with one permission prompt. `install.sh --local-test` installed the archive. Not tested: a click-through of the window, a clean non-admin Mac, macOS 14/15/26, sustained memory pressure, an offline Mac.

## v0.0.28 pre-release evidence

microMLX pinned to `914bf13` (24/24 unit tests), ZeroStack patches `0001-0007` (42/42 ACP unit tests, `acp_live_context.py`, and `context_e2e.py` pass), Swift tests (62/62, 8 skipped, 0 failures), and `audit-app.py` strict passes (14.0, no build-machine paths).

- **Machine & conditions:** Apple Silicon Mac (`32 GiB` RAM, `macOS 27.2.1`, AC power, Low Power Mode **on** via `pmset -g custom`, competing background `micromlx-server` + desktop processes; ~4.8 GiB static historical swap).
- **microMLX (`914bf13`):**
  - Low-pressure RAM utilization: removed static-swap growth lock and 25% held-memory haircut; starts at up to 128 zero-init slots and promotes to full 256-slot residency under Normal pressure (`kp=1`), dropping Turn 1 cold 2.2K-token prefill from `263.7s` to `22.3s` and 12K-token prefill from `214.0s` to `67.8s`.
  - Idle relief matches active inference: stays warm at `256` slots (`19.81 GiB` footprint) when idle under `kp=1`; under live incompressible RAM pressure (`kp=2`), steps through the exact same `ReliefLadder` (`CacheFlush` `1.08 -> 0.00 GiB` -> `EvictRamPrefixCache` `18.74 -> 16.83 GiB` -> `HalveExperts` `256 -> 128` / `12.31 GiB`, stopping immediately once `kp` returned to `1` and answering follow-up requests cleanly).
  - Reduced RAM/disk churn: zero-copy `mmap` expert slot fills, superseded RAM prefix deduplication, and skipping SSD `.kv` writes for one-shot (<3 message) summarizer prompts and turns under 6K new tokens (cut 6-turn SSD writes from >2 GB to 2 files / 850 MB).
- **ZeroStack (`0006-0007`) & Mocal app:**
  - `0006`: recovers invalid/unknown tool calls via `AgentHook::on_invalid_tool_call` (3-retry cap) and avoids empty-reply prompt echo loops; single-window `Window("Mocal", id: "main")` with `public.folder` open handler and singular/plural `"Working · 1 action"` fix.
  - `0007`: disables thinking and bounds `max_tokens` (`1536`) in `run_summarizer`, adds proportional reserve/keep_recent caps and forward-turn cut fallback for limited windows, starts fresh sessions ready for first Auto compaction, enables `mid_turn_compact_threshold = 0.80`, and preserves active plans/IDs/file findings in compaction handoffs.
  - **6-turn Mocal codebase inspection (`32K` limited window, `reasoning=low`):** all 6 turns completed (`0` tool failures), compacted cleanly on Turn 3 (`29,974 -> 7,994` tokens), sped up Turn 5 from `54.5s` (`16.1 tok/s`) to `31.9s` (`22.9 tok/s`), and scored **5/5 recall** without tools (`PLAN-M28`, port `18080`, pin `600c665`, retry cap `3`, macOS `14.0`).
- **Not tested:** clean non-admin Mac, physical 8 GiB Mac, macOS 14/15/26 runtime, notarization.

## v0.0.29 pre-release evidence

microMLX pinned to `5a411ab` (24/24 unit tests), ZeroStack patches `0001-0007` (42/42 ACP unit tests, `acp_live_context.py`, and `context_e2e.py` pass), Swift tests (62/62, 8 skipped, 0 failures), `audit-app.py` strict passes (`14.0`, no build-machine paths), `Mocal.zip` SHA-256 `2600424457f057cb96441d0f7241b7aa949fe5bbeca3d7d98bee3207ed142213`.

- **Machine & conditions:** `Mac mini` (`Mac18,5`, Apple M6, `32 GiB` RAM), `macOS 27.2.1` (`26B131`), AC power, Low Power Mode **on** (`pmset -g custom` `lowpowermode 1`), `Qwen4-35B-A3B-oQ3e-mtp-95e250a4`, `reasoning=low`.
- **microMLX (`5a411ab`):**
  - Preserves the active chat's latest RAM KV prefix under `Soft` pressure (`PrefixCache::trim_ram_to_latest()`); full `evict_ram()` runs only on `Hard` pressure or idle unload, eliminating multi-minute cold re-prefills.
  - Raised `GROW_RESERVE_BYTES` (`4 GiB`) and added `SOFT_HALVE_SETTLE_MS = 4000` so macOS VM telemetry settles after one expert-slot halving instead of double-dropping `256 -> 128 -> 64`.
  - Replaced per-sample swap delta with cumulative `swap_base_bytes` tracking (`>= 64 MiB` growth above `SWAP_TRIGGER_BYTES`) to catch gradual multi-step swap creep while ignoring flat historical swap.
  - Scales partial-residency `prefill_chunk` (`1024`/`2048`/`4096`) and enforces a `reasoning_effort`-scaled thinking token budget (`low: <=1024`, `medium: <=3072`, `high: <=6144`) that gracefully injects `</think>` to prevent empty `finish_reason=length` loops.
- **ZeroStack (`0007`):**
  - Unified `ACP_RECAP_HEADER` between mid-turn (`compaction.rs`) and end-of-turn (`mod.rs`) compaction so mid-turn compaction no longer invalidates the next turn's KV prefix cache.
  - Fixed Compaction #2+ in `maybe_compact_acp` to skip the prior recap message instead of sending it twice, seeded `LiveCompaction` with the existing summary, and added explicit carry-forward instructions for active plans/IDs/constants.
- **Extended multi-turn benchmarks (Mocal codebase inspection + recall):**
  - **High-memory 12-turn (`32K` limited, `hog=0 GiB`):** total wall time **`1025.3s`** vs `1931.2s` baseline (**1.88x faster**), steady **`256` expert slots** across all 12 turns (`0` oscillations vs `256 -> 64 -> 186 -> 109 -> 218 -> 256`), decode **`20.8–25.1 tok/s`**, Turn 11 `17.5s` (`0` re-read tool calls), SSD `.kv` `2 files (938 MB)` vs `3 files (1289 MB)`, recall **`4/4`** mid-chat and **`9/9`** final.
  - **Low-memory 8-turn (`20K` limited, `16 GiB` incompressible competing RAM hog):** **`8/8` turns `stop=end_turn`** (`0` refusals), Turn 1 prefill `235.1s` (vs `357.9s` baseline), Turn 4 `27.2s` (`17.9 tok/s`), `0` re-read tool calls, recall **`4/4`** mid-chat and **`8/8`** final, **`0` SSD `.kv` writes**, peak swap delta reduced by `4.9 GiB` (`+16.8 GiB -> +11.9 GiB`), footprint bounded `6.85–9.17 GiB` under pressure.
- **Not tested:** clean non-admin Mac, physical 8 GiB Mac, macOS 14/15/26 runtime, notarization.

## v0.0.30 pre-release evidence

microMLX pinned to `43e58e2` (25/25 unit tests), ZeroStack patches `0001-0007` (42/42 ACP unit tests, `acp_live_context.py`, `context_e2e.py`, and live ACP invalid-tool recovery stub test pass), Swift tests (62/62, 8 skipped, 0 failures), `audit-app.py` strict passes (`14.0`, `0` build-machine paths), `codesign --verify --deep --strict` passes, `Mocal.zip` SHA-256 `2c2535e722d39f1dcdf04a69299f229d5ddae23324fd2e460cfd3b64dfff2d0d`.

- **ZeroStack (`0006`):**
  - Enabled `.max_invalid_tool_call_retries(5)` on `agent.prompt(p).history(h)` in `src/agent/runner.rs` (`rig-agent` defaults to `0`, which previously rejected `InvalidToolRecovery`'s retry action on the very first unknown tool call with `error: model attempted to call unknown or disallowed tool ...` before any permission prompt).
  - Raised `InvalidToolRecovery` retry budget from `3` to `5` and added case-insensitive direct repair (`Read` -> `read`, `Bash` -> `bash`) in `0` extra LLM turns.
- **microMLX (`43e58e2`):**
  - Added periodic repetition-loop detection (`detect_repetition_loop`) inside `<think>` (auto-injects `</think>` and blocks `<think>` re-entry) and outside `<think>` (cleanly stops degenerate loops) so runaway thinking or unclosed tool calls cannot stall turns.
  - Cleared partial multi-byte UTF-8 buffer at `<think>` / `</think>` transitions and added markdown code-fence stripping in `parse_json_tool_call`.
- **Mocal app:**
  - Clicking Stop while a permission prompt is open now immediately cancels and dismisses the pending permission request before sending `session/cancel`.
- **Not tested:** clean non-admin Mac, physical 8 GiB Mac, macOS 14/15/26 runtime, notarization.

## v0.0.31 pre-release evidence

microMLX pinned to `3fb5ada` (26/26 unit tests), ZeroStack patches `0001-0007` (43/43 ACP unit tests, `acp_live_context.py`, `context_e2e.py`, and live ACP error-recovery continuation stub test pass), Swift tests (62/62, 8 skipped, 0 failures), `audit-app.py` strict passes (`14.0`, `0` build-machine paths), `codesign --verify --deep --strict` passes, `Mocal.zip` SHA-256 `94a2fdea4d6c32857df2c3f7d2c7e8297096b8e9c23c1dda486907f7569f7584`.

- **Machine & conditions (new-session TTFT benchmark):** `Mac mini` (`Mac18,5`, Apple M6, `32 GiB` RAM), `macOS 27.2.1` (`26B131`), AC power, Low Power Mode **on** (`pmset -g custom` `lowpowermode 1`), `Qwen4-35B-A3B-oQ3e-mtp-95e250a4`, `256` expert slots.
- **microMLX (`3fb5ada`):**
  - Removed the artificial thinking token budget completely (retaining only degenerate periodic repetition-loop breaking) and raised default `max_new` from `4096` to `32,768` (clamped by `max_position_embeddings - prompt_len`) for long analysis turns.
  - Added dedicated `system_prefix` KV cache snapshotting at the first `<|im_end|>` boundary (shared system prompt + tool definitions) in RAM and SSD under `Normal` pressure, preserved across conversation deduplication and `trim_ram_to_latest`.
  - **New-session TTFT benchmark:** Session 1 cold `ttft_ms=69099` (`recomputed=1588`, includes one-time `resize_experts(128->256)`); Session 2 brand-new chat warm RAM **`ttft_ms=930`** (`prefill_ms=659`, `recomputed=24`, **74x faster**); Session 3 brand-new chat after engine restart warm SSD `recomputed=16` (`prefill_ms=8250`, SSD cache hit).
- **ZeroStack (`0006`):**
  - Reset `empty_response_count = 0` whenever a stream iteration executes tool calls (`made_tool_progress`) and raised `MAX_EMPTY_RESPONSES` from `3` to `5`, preventing premature `Agent returned empty response too many times, aborting` during long tool-heavy analyses.
  - Preserved the user's prompt and any partial response + error marker in ACP session history on `AgentEvent::Error` instead of rolling back the turn, so follow-up `"continue"` / `"devam et"` retains full prior context.
- **Not tested:** clean non-admin Mac, physical 8 GiB Mac, macOS 14/15/26 runtime, notarization.

## v0.0.32 pre-release evidence

microMLX pinned to `f6faf31` (27/27 unit tests), ZeroStack patches `0001-0007` (unchanged from `v0.0.31`), Swift tests (62/62, 8 skipped, 0 failures), `audit-app.py` strict passes (`14.0`, `0` build-machine paths), `codesign --verify --deep --strict` passes, `Mocal.zip` SHA-256 `16279cc9352e9bbee1e4d04768a28136210efd3d39197317669e817a11c5a543`.

- **Machine & conditions (startup & new-session TTFT benchmark):** `Mac mini` (`Mac18,5`, Apple M6, `32 GiB` RAM), `macOS 27.2.1` (`26B131`), AC power, Low Power Mode **on** (`pmset -g custom` `lowpowermode 1`), competing load (~10 GiB local model running concurrently), `Qwen4-35B-A3B-oQ3e-mtp-95e250a4`, adaptive `32 -> 64 -> 128` expert slots.
- **microMLX (`f6faf31`):**
  - Temporarily hints `MADV_SEQUENTIAL + MADV_WILLNEED` for large full-tensor SafeTensors loads (`>= 256 KiB`), then restores `MADV_RANDOM + MADV_DONTNEED` so full expert loads avoid synchronous per-page faults and file page-cache double-bloat.
  - Starts directly at full residency (`256` slots) when `available_bytes >= 18 GiB` and `kernel_pressure < 2` (eliminating redundant zero-init + Turn-1 `resize_experts(128 -> 256)` stalls).
  - Runs a post-`/health` 1-token Metal shader warmup while idle, promotes expert slots while idle when headroom recovers under `Normal` pressure, and promotes SSD-loaded `system_prefix` hits back into RAM.
  - **Benchmark under real ~10 GiB competing load:** `STARTUP_1` `6.29s` (`64` slots), `STARTUP_2` `1.77s` (`32` slots); `SESSION_1_COLD` `97.6s` (`recomputed=1725`, `128` slots) -> `SESSION_2_WARM_RAM` **`4.90s`** (`recomputed=17`, **20x faster**); after restart `SESSION_3_WARM_SSD` `15.2s` (`recomputed=16`, `64` slots) -> `SESSION_4_PROMOTED_RAM` **`7.66s`** (`recomputed=18`, `128` slots).
- **Not tested:** clean non-admin Mac, physical 8 GiB Mac, macOS 14/15/26 runtime, notarization.

## v0.0.33 pre-release evidence

microMLX pinned to `555783d` (38/38 unit tests), ZeroStack pinned to `fe51d38` with patches `0001-0007`, Swift tests (`MocalTests` 64/64, 8 skipped, 0 failures), `audit-app.py` strict passes (`14.0`, `0` build-machine paths), `codesign --verify --deep --strict` passes, `Mocal.zip` SHA-256 `0047eddcb6ac0027b7330d18d7583f342d5f0efb46f7ec86888557c6e19de9d1`.

- **Machine & conditions (packaged live check):** Apple Silicon Mac (`32 GiB` RAM, `macOS 27.2.1`), AC power, Low Power Mode **on** (`pmset -g custom` `lowpowermode 1`), `Qwen4-35B-A3B-oQ3e-mtp`, `256` expert slots, `MLX 0.33.0`.
- **microMLX (`555783d`):**
  - Continuous multi-session batching, general MLX architecture support (`GenericModel` + `Tokenizer`, `mistral3`/`ministral3` in Model Source), native Qwen4/Qwen3.5 XML tool call formatting with hybrid recovery, lazy-loaded 27-layer Qwen4 vision/video tower (`--vision lazy`), 1-layer MTP speculative decoding, `generation_config.json` sampling defaults, `top_k`, GPU-top-K `presence_penalty`, `stop` sequences, and `response_format`.
  - Adaptive swap-onset headroom learning from kernel `vm_statistics64.swapouts` (no hardcoded `swap_used` floor; disabled idle expert-slot growth).
  - Non-consecutive n-gram repetition loop breaker with widened thresholds (`32` tokens / `6x` in `1024` for output, `24` tokens / `4x` in `512` for thinking) so repeated file paths inside `<tool_call>` commands never truncate mid-tag.
- **Packaged live verification:** Bundled `Mocal.app/Contents/Helpers/micromlx` reached `/health` in `11.52s` (`256` expert slots, `mlx=0.33.0`) and completed a 6x repeated-path prompt in `6.18s` (`finish_reason=stop`, `6/6` path occurrences, `LIVE_OK`).
- **Not tested:** clean non-admin Mac, physical 8 GiB Mac, macOS 14/15/26 runtime, notarization.

## v0.0.34 pre-release evidence

microMLX pinned to `555783d` with patches `0001-0003` (40/40 unit tests), ZeroStack pinned to `fe51d38` with patches `0001-0013` (scripted ACP tests `context_e2e.py`, `acp_live_context.py`, `acp_work.py`, `acp_keepalive.py` pass), Swift tests (76 run, 9 skipped, 0 failures), `audit-app.py` strict passes (`14.0`), no build-machine path in the binaries, `codesign --verify --deep --strict` passes, `Mocal.zip` SHA-256 `4ad2887d53c399a6c9fa547915a08c13fb89bbfc5d32cab5fed7834deb4c3f54`. The detached update signature verifies with the bundled key. Install and reinstall pass in an empty home folder with the stock PATH.

- **Machine & conditions:** `Mac18,5` (Apple M6, 32 GiB), macOS 27.2.1, AC power, Low Power Mode **on**, live desktop session, `Qwen4-35B-A3B-oQ3e-mtp`, model on the internal SSD. Expert slots no longer exist.
- **Engine:** experts are read in place from the model file and kept by the macOS file cache. The first start rewrites the model files once. Measurements are in [microMLX](MICROMLX.md).
- **Long coding session:** not finished at release time. The six-stage session with the packaged binaries was still in stage 1 when this version was published. An earlier attempt with the same sources passed the stage 1 checks after about 20 minutes, with a footprint of about 4–4.7 GiB, no swap growth and normal memory pressure, and was stopped by hand in stage 2. The later run was also stopped by hand, still in stage 1, to fix the speed problem below.
- **Known behavior:** reasoning levels are guidance, not token limits. In one long-test turn at Low the model thought for more than six minutes about a small script before acting. The text was varied, so the repetition breaker did not apply. Removing ZeroStack's "think step-by-step" line from the system prompt did not help: with a 2,500-token test limit, 1 of 7 replies reached the limit with the line and 1 of 7 without it, so the line stays.
- **First signed release:** v0.0.33 and older have no update key, so they need the install command once.
- **After going back to an older version,** that version downloads the model again, because the rewritten files differ from its manifest.
- **Not tested:** clean non-admin Mac, Macs with less than 32 GiB, macOS 14/15/26 runtime, notarization, an in-app update from one signed release to the next.

## v0.0.35 pre-release evidence

Fixes slow generation in v0.0.34. On a Mac with an M5 Pro and 48 GB, a user saw generation fall from about 50 to about 20 tokens/s with free RAM, no disk reads and about 125% CPU. v0.0.34 made the CPU wait for the GPU in every layer even when all experts were in RAM. Patch `0004` removes that wait while RAM has room for them.

It also fixes the findings of a security and UI review:

- A lasting "allow" for a file no longer reaches files outside the project or inside `.git`, also through links. Each button names what it allows.
- Approving one command outside the sandbox no longer takes later commands outside it. A lasting answer covers that exact command only.
- The sandbox now also protects the Git settings of submodules and worktrees (`0014` in [ZeroStack](ZEROSTACK.md)).
- The permission prompt for a file change shows the proposed text.
- A lock left by an interrupted update no longer blocks later updates.
- The engine refuses requests from web pages (`0005`) and waits longer before it reads the whole model again after repeated memory pressure (`0006`).
- After compaction the engine drops the snapshot of the chat from before it, about 0.7 GB each time (`0007`). Summaries aim for a length that fits the window, so they take less time and leave more room (`0015` in [ZeroStack](ZEROSTACK.md)).

microMLX pinned to `555783d` with patches `0001-0007` (42/42 unit tests). ZeroStack pinned to `fe51d38` with patches `0001-0015` (1,175 unit tests pass, 4 ignored; the scripted ACP tests, including the new `acp_permissions.py` in the real macOS sandbox, pass). MLX is the same build as in v0.0.34. Swift tests with the real agent: 77 run, 3 skipped, 0 failures. `audit-app.py` strict passes (`14.0`), `codesign --verify --deep --strict` passes, the update signature verifies with the bundled key, and install and reinstall pass in an empty home folder. `Mocal.zip` SHA-256 `8f0176ca0fcddd5f85eb8b74e66a46fcd9aaa87c750eb77f3d4d3d6c78b74fa0`.

- **Machine & conditions:** `Mac18,5` (Apple M6, 32 GiB), macOS 27.2.1, AC power, Low Power Mode **on**, live desktop session, model on the internal SSD. Expert slots do not apply.
- **Speed and memory pressure:** 18-20 to 26-30 tokens/s with default chat settings on the otherwise idle Mac, and 22-26 to 34-39 tokens/s at temperature 0, where the engine also drafts tokens. Details are in [microMLX](MICROMLX.md).
- **Long coding session:** passed with the packaged app in 83 minutes: six stages, a Stop and continue, a final review turn and five compactions at 26,000-28,000 tokens of context. The checks after every stage found no error, no tool call was lost and the saved plan and note were kept. Median decode speed was 26 tokens/s (24.6-26.8). The engine footprint was mostly 4-5.5 GB, with short peaks of 7-7.8 GB around some compactions, and did not grow over the session. Memory pressure stayed normal and nothing was swapped out. An earlier build passed the same six stages but ran out of its 90 minutes in a longer final turn; it showed the growing summaries and stale snapshots that `0015` and `0007` fix.
- **Known limits:** the engine listens on loopback without a token, so another program running on the same Mac can use it. Some MLX evaluation errors are not reported to the caller.
- **Not tested:** the fix on the M5 Pro where the problem was seen, and everything listed as not tested for v0.0.34.

## v0.0.36 pre-release evidence

Closes a way out of the command sandbox and improves Auto compaction.

- **Sandbox:** a command could replace its private temporary folder with a link. The next command's sandbox followed it and could write outside the project without a question. Confirmed on the v0.0.35 agent, blocked now. Deny rules also hold for commands that ask to leave the sandbox (`0016` in [ZeroStack](ZEROSTACK.md)).
- **Model folder names:** entries of the saved model list whose folder name contains `/` are ignored.
- **When Auto compacts:** also when macOS reports memory pressure and the context has at least 24,576 tokens. The expected summary length and cost follow the context instead of the model's 1M window (`0018`).
- **Summaries:** less repetition, and one large file read no longer uses up the room a compaction makes (`0017`).

microMLX is the same binary as in v0.0.35 (`555783d`, patches `0001-0007`). ZeroStack pinned to `fe51d38` with patches `0001-0018` (1,177 unit tests pass, 4 ignored; the scripted ACP tests, including the new `acp_memory_pressure.py`, and the 13 checks of `context_e2e.py` pass). MLX is unchanged. Swift tests with the real agent: 77 run, 3 skipped, 0 failures. `audit-app.py` strict passes (`14.0`), `codesign --verify --deep --strict` passes, the update signature verifies with the bundled key, and install and reinstall pass in an empty home folder. `Mocal.zip` SHA-256 `4860fc3125dfb0fe162806dca2f6b0c68a8fc21281eb3ff830ee8ae5b888f45c`.

- **Machine & conditions:** `Mac18,5` (Apple M6, 32 GiB), macOS 27.2.1, AC power, Low Power Mode **on**, live desktop session, model on the internal SSD. Expert slots do not apply. All runs below use the app's defaults: Auto and Low. One run each.
- **Repeated rereads (this package):** at 32,000 tokens and two engine restarts with an empty cache, Auto compacted once, to about 10,000 tokens. The next full reread took 25.0 s instead of 84.2 s, and both early facts were recalled without tools.
- **Long coding session (this package):** passed in 39 minutes: six stages, a Stop and continue and a final review turn. The first stage needed a second attempt after a failed check. To see Auto compact in real work, the agent was told of memory pressure from stage 4 until two compactions were done; the Mac itself was not under pressure. They took the context from 25,909 to 14,118 tokens in 95 s and from 32,011 to 15,125 in 136 s, against 130-200 s in the v0.0.35 session. No tool call was lost. Median decode speed was 25.6 tokens/s (25.1-26.9), the engine footprint 3.5-7.4 GB, and nothing was swapped out.
- **Long coding session without reported pressure:** the same task with the agent before `0018` passed in 40 minutes without a compaction. The context reached 71,530 tokens, decode speed stayed at 25.8 tokens/s and the footprint reached 7.5 GB. The model once thought for 14,600 tokens (about 10 minutes) before it went on. The v0.0.35 session, with a fixed 32K window, took 83 minutes with five compactions; the amount of text the model writes also differs between runs.
- **Dropped:** drafting with normal sampling in the engine. A long run with it had three answers that only thought until the output limit, and slower decoding (see [microMLX](MICROMLX.md)).
- **Known limits:** reasoning levels guide the model but set no token limit, so long thinking can still happen. The engine listens on loopback without a token, so another program running on the same Mac can use it. Some MLX evaluation errors are not reported to the caller.
- **Not tested:** Auto under real memory pressure, contexts above 72,000 tokens in a coding session, an in-app update between two signed releases, a clean non-admin Mac, Macs with less than 32 GiB, macOS 14/15/26, and the speed fix of v0.0.35 on the M5 Pro.

## v0.0.37 pre-release evidence

Less work on the main thread while a reply is written and while a model downloads. Only the Swift app changed.

- **Download progress:** the screen is updated about ten times a second instead of once per received chunk. Main-thread load with simulated updates: 63-74% before (1,000-3,000 chunks/s), 4-5% after (600-3,000 chunks/s). A real transfer delivered 592 chunks/s at 22 MB/s.
- **Replies being written:** earlier versions of an unfinished reply are no longer kept, and only the changed paragraphs are laid out again. Over 200 refreshes at about 8,000 / 32,000 characters: median 9.0 to 6.3 ms / 32 to 22 ms per refresh, memory growth 54 to 1 MB / 205 to 3 MB.
- **Long runs of tool calls and thoughts:** grouping 2,048 consecutive entries takes 0.02 ms instead of 14.6 ms.
- **Starting a download:** model files are checked once per attempt instead of twice.

These are isolated measurements of the optimized app code, not of a whole session. microMLX, ZeroStack, MLX and the model manifest in the package are byte-identical to v0.0.36. Swift tests with the packaged agent: 80 run, 1 skipped, 0 failures; the skipped real-model test passes separately with the packaged engine (two starts, replies and stops). `audit-app.py` strict passes (`14.0`), `codesign --verify --deep --strict` passes, the update signature verifies with the bundled key, install and reinstall pass in an empty home folder, and the packaged app stays open when started with an empty home folder. `Mocal.zip` SHA-256 `0c80bde256a01ebac575ff442d22384b850f8a0346406c61ec2430c641e1fcca`.

- **Machine & conditions:** `Mac18,5` (Apple M6, 32 GiB), macOS 27.2.1, AC power, Low Power Mode **on**, live desktop session, load average 2-3.5, another local model server running (its activity unknown). Expert slots do not apply.
- **Not tested:** a long chat or a full model download in the packaged app, an in-app update between two signed releases, a clean non-admin Mac, Macs with less than 32 GiB and macOS 14/15/26.

## v0.0.38 pre-release evidence

Two engine changes: Qwen4 is told its thinking level (patch 0009), and the disk cache keeps reused chats and writes less (patch 0008). Swift app code, ZeroStack, MLX and the model manifest are unchanged from v0.0.37.

- **Thinking level:** until v0.0.37 the engine only switched thinking on or off, so Low thought about as long as the other levels. Thinking before the first action on two coding tasks, stopped at 2,500 tokens by the test: v0.0.37 at Low 3 of 3 runs stopped; the packaged v0.0.38 engine at Low median 619 tokens (8 runs, 11-1,393), at High median 1,447 (8 runs, 2 stopped).
- **Tool calls:** all 80 short requests at Low and High gave valid calls. A first build also sent a level for Off and returned 11 empty replies in 50; the released build does not send it and returned 0 in 50, as v0.0.37.
- **Disk cache:** a 10,600-token chat repeated after an engine restart: 23.1 s cold, 1.6 s with 10,608 tokens from disk. The eviction simulation and its conditions are in [microMLX](MICROMLX.md).

microMLX `555783d` with patches `0001-0009` (49/49 unit tests). Swift tests with the packaged agent and engine: 80 run, 0 skipped, 0 failures. `audit-app.py` strict passes (`14.0`), `codesign --verify --deep --strict` passes, no build-machine path in the app and engine binaries, the update signature verifies with the bundled key, install and reinstall pass in an empty home folder. `Mocal.zip` SHA-256 `c4441dae8d7dc17674924d9bbb44fbe3c787779de6b544de0b465a6dec5bb5e1`.

- **Machine & conditions:** `Mac18,5` (Apple M6, 32 GiB), macOS 27.2.1, AC power, Low Power Mode **on**, live desktop session, load average about 2, another local model server running (its activity unknown). Expert residency was not recorded.
- **Known limits:** levels guide the model but set no token limit, so a long thought can still happen, also at Low. A chat closed within about 5 seconds of its last reply is not written to disk.
- **Not tested:** whole coding tasks from start to end, answer quality per level, Extra high, a full 20 GB cache with the real model, an in-app update between two signed releases, a clean non-admin Mac, Macs with less than 32 GiB and macOS 14/15/26.

## v0.0.39 pre-release evidence

Two fixes: images open without `ffmpeg` (microMLX patch 0010), and an in-app update removes its download folder. ZeroStack, MLX and the model manifest are byte-identical to v0.0.38.

- **Images:** reported from another Mac as "failed to run ffprobe". Reproduced with the packaged v0.0.38 engine, the real model and agent, and `ffmpeg`/`ffprobe` blocked: reading a PNG failed and the next message in that chat failed the same way. With v0.0.39 a PNG and a GIF were read correctly, and after a damaged PNG the chat went on. With a JPEG the model first said it saw no image, then read it correctly in the next reply (one run; not explained). Decoded pixels differ from `ffmpeg` by 0.2 to 1.2 of 255 on average (PNG, GIF, JPEG); a rotated JPEG and a WebP file also decode.
- **Update folder:** every in-app update left a folder of about 97 MB next to the app. In a real update to v0.0.38 started from a v0.0.37 build with the fix (the click was automated), nothing was left and an old leftover folder was removed. An update started from v0.0.38 or older still leaves its folder; v0.0.39 or newer removes it at a start at least a day later.

microMLX `555783d` with patches `0001-0010` (51/51 unit tests). Swift tests with the packaged agent: 81 run, 1 skipped, 0 failures; the skipped real-model test passes separately with the packaged engine. `audit-app.py` strict passes (`14.0`), `codesign --verify --deep --strict` passes, no build-machine path in the app and engine binaries, the update signature verifies with the bundled key, install and reinstall pass in an empty home folder. `Mocal.zip` SHA-256 `0fc4e435b787db04b35fdd4e31970274513d49968fde35ea557fda476208a930`.

- **Machine & conditions:** `Mac18,5` (Apple M6, 32 GiB), macOS 27.2.1, AC power, Low Power Mode **on**, live desktop session. A long coding session with the v0.0.38 engine and another local model server (its activity unknown) ran during the image test; memory pressure reached 2 and swap grew by about 0.9 GB. Expert residency was not recorded.
- **Not tested:** a physical Mac without `ffmpeg`, an in-app update from v0.0.38 to this version before publication, a clean non-admin Mac, Macs with less than 32 GiB and macOS 14/15/26.
