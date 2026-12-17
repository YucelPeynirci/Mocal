# Packaging and release status

## Done and tested locally

- `scripts/package-app.sh` assembles `SimpleMacAI.app` (SwiftUI app, patched ZeroStack, patched Oxil server, bundled `libmlx`, `libjaccl`, `mlx.metallib`, license files, pinned model manifest), rewrites library paths so no Homebrew path remains (checked with `otool`), signs, verifies and zips it with a SHA-256 file. The app is 257 MB, the zip 96 MB. The bundled `oxil-server` starts from inside the bundle and the app launches (idle resident memory about 90 MB).
- `install.sh` runs as a normal user, needs only `curl`, `shasum`, `ditto`, `codesign`, `open` and `mv`, installs into `~/Applications`, verifies the checksum and the code signature before replacing anything, and is repeatable. Tested against a local `file://` release directory: install twice, then a corrupted checksum (exit 1, nothing installed).
- Model setup is inside the app and offers one fixed model, `mlx-community/Qwen4-35B-A3B-oQ3e-mtp` (Apache-2.0, 17 files, 28.7 GiB). If it is not installed the app shows the real size and free disk and asks once; after consent the download starts on any Mac, independent of RAM or headroom, with pause/resume, SHA-256 verification against `release/model-manifest.json` (reproducible with `scripts/make-model-manifest.py`, pinned revision) and discard of anything that does not match. When the verified files exist the app never asks again and starts the engine. Whether inference is safe is a separate, live check (`Readiness.inference`): too little usable memory now means an explanation and *Try Again*, never another model. No drafter or alternative quantization is shipped.
- The build with Oxil patch 0004 and the engine restart UI passed the Swift suite against local range and ACP fixtures. The rebuilt ad-hoc arm64 package passed deep signature and archive checksum verification. A real fresh 28.7 GiB transfer and interactive first-launch walkthrough remain open.

## Not done: needs something outside this repository

- **Developer ID signing and notarization.** The Mac used for development has only an Apple Development identity, and no notarization credentials. Release builds therefore are ad-hoc signed here and would be blocked by Gatekeeper when distributed. `SIGN_IDENTITY` is read by the script; notarization (`notarytool submit`, `stapler staple`) still has to be run with a Developer ID account.
- **Hosting.** `install.sh` defaults to a release URL that does not exist yet; publishing is out of scope for this local-only repository.
- **Clean-Mac gate.** The release gate (a fresh non-admin account on a clean Mac without Homebrew or developer tools) cannot be run on this machine without creating accounts with administrator rights, and this machine has Homebrew and Xcode installed. It needs a separate clean Mac or VM.
- **Rust crate license inventory** for the bundled binaries (`cargo license` at release time).

## Notes

- The installer relies on Apple's tools that ship with macOS only. `install_name_tool` and `codesign` are used at packaging time, not by end users.
- The first-run download is 28.7 GiB; the app checks free disk space first. A successful download is not a compatibility claim: inference on a given Mac is only claimed after it has been measured there.
