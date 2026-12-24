# Third-party components

| Component | License | Source |
| --- | --- | --- |
| Mocal (app, scripts, docs) | MIT | this repository |
| microMLX (Rust inference engine) | MIT | https://github.com/YucelPeynirci/microMLX at the commit pinned in `scripts/build-micromlx.sh` |
| ZeroStack with local patches | GPL-3.0-only | https://github.com/gi-dellav/zerostack at the commit pinned in `scripts/build-zerostack.sh` |
| MLX 0.33.0 including its Metal kernels (the in-tree JACCL library is not shipped) | MIT | https://github.com/ml-explore/mlx/tree/v0.33.0 |
| metal-cpp 26 (MLX build input) | Apache-2.0 | https://developer.apple.com/metal/cpp/files/metal-cpp_26.zip |
| Qwen4-35B-A3B-oQ3e-mtp (separate download) | Apache-2.0 per the model card | pinned model revision in `release/model-manifest.json` |

[The crate license inventory](dependency-licenses.tsv) records Cargo-declared license expressions and origins reachable through normal and build edges of the locked arm64 macOS microMLX and ACP/MCP ZeroStack dependency graphs. It is a source/build inventory and can include platform, codegen and feature branches whose code does not reach a shipped executable. No reachable crate lacked a declared expression. The inventory includes `option-ext` under MPL-2.0 and certificate data under CDLA-Permissive-2.0; preserve their applicable terms and notices. Review the exact linked code and collect each required text and notice before binary distribution. MLX incorporates C/C++ build inputs; the Rust inventory does not cover these. Preserve the MLX MIT and metal-cpp Apache license texts and verify notices for native inputs such as fmt, nlohmann/json and gguflib. [Pinned MLX build configuration](https://github.com/ml-explore/mlx/blob/v0.33.0/CMakeLists.txt)

For distribution, supply the GPL Corresponding Source for patched ZeroStack, including the exact upstream sources, dependency source and scripts needed to build and install the corresponding binaries. Preserve copyright and license notices, and include applicable GPL installation information, Apache license/NOTICE and modification notices. `SOURCE.md` maps each shipped binary to its source and lists the notice files bundled in the app. [MIT text](../LICENSE) · [GPL-3.0 text](../patches/zerostack/LICENSE)

The repository and named history were checked for model weights, private key/archive formats, local database and log artifacts, environment files and hardcoded personal paths. Keep benchmark logs, real conversations, downloaded model weights and credentials in user-owned paths outside the repo.
