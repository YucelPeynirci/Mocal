#!/bin/sh
# Builds the pinned MLX release from source for a chosen macOS deployment target (default 14.0), applying
# patches/mlx so the Neural Accelerator (NAX) kernels land in a separate mlx_nax.metallib (macOS 26.2+, loaded
# only when the OS and GPU support them) while libmlx and mlx.metallib stay at the old target.
# usage: build-mlx.sh <work-dir> <install-prefix> [deployment-target, default 14.0]
# Needs Xcode (clang, Metal toolchain) and cmake on the BUILD machine only.
# Every source archive is pinned by SHA-256 (the same MLX/metal-cpp/gguflib pins as Homebrew's
# mlx 0.32.5 formula). With a target below 26.2 upstream CMake compiles without JACCL (RDMA over
# Thunderbolt), which one-device inference does not use.
set -eu
WORK=${1:?work dir}; PREFIX=${2:?install prefix}; TARGET=${3:-14.0}
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$WORK"; cd "$WORK"
fetch() { # name url sha256 file
  [ -f "$4" ] || curl -fsSL --proto '=https' --tlsv1.2 -o "$4" "$2"
  [ "$(shasum -a 256 "$4" | cut -d' ' -f1)" = "$3" ] || { echo "checksum mismatch: $4" >&2; rm -f "$4"; exit 1; }
}
fetch mlx https://github.com/ml-explore/mlx/archive/refs/tags/v0.32.5.tar.gz b318f8763a31c9eb66b38e378ae2655e6c9874a51d1ef03aa7c4de4ab977c5af mlx.tgz
fetch metal-cpp https://developer.apple.com/metal/cpp/files/metal-cpp_26.zip 4df3c078b9aadcb516212e9cb03004cbc5ce9a3e9c068fa3144d021db585a3a4 metal-cpp.zip
fetch gguf https://github.com/antirez/gguf-tools/archive/8fa6eb65236618e28fd7710a0fba565f7faa1848.tar.gz 9e30bc1eb82cc2231150d39ce37dcdd6f844d6994fba18da83fc537a487ba86f gguf.tgz
fetch fmt https://github.com/fmtlib/fmt/archive/refs/tags/12.1.0.tar.gz ea7de4299689e12b6dddd392f9896f08fb0777ac7168897a244a6d6085043fea fmt.tgz
fetch json https://github.com/nlohmann/json/releases/download/v3.11.3/json.tar.xz d6c65aca6b1ed68e7a182f4757257b107ae403032760ed6ef121c9d55e81757d json.tar.xz
rm -rf src; mkdir -p src/mlx src/gguf src/fmt src/json
tar xzf mlx.tgz -C src/mlx --strip-components=1
tar xzf gguf.tgz -C src/gguf --strip-components=1
tar xzf fmt.tgz -C src/fmt --strip-components=1
tar xf json.tar.xz -C src/json --strip-components=1
unzip -q -o metal-cpp.zip -d src
for p in "$HERE"/../patches/mlx/*.patch; do patch -s -p1 -d src/mlx < "$p"; done
rm -rf "build-$TARGET"
cmake -S src/mlx -B "build-$TARGET" -G "Unix Makefiles" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$TARGET" -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DBUILD_SHARED_LIBS=ON -DMLX_BUILD_TESTS=OFF -DMLX_BUILD_EXAMPLES=OFF -DMLX_BUILD_BENCHMARKS=OFF \
  -DMLX_BUILD_PYTHON_BINDINGS=OFF -DMLX_VERSION=0.32.5 -DMLX_USE_CCACHE=OFF \
  -DFETCHCONTENT_FULLY_DISCONNECTED=ON \
  -DFETCHCONTENT_SOURCE_DIR_GGUFLIB="$PWD/src/gguf" -DFETCHCONTENT_SOURCE_DIR_METAL_CPP="$PWD/src/metal-cpp" \
  -DFETCHCONTENT_SOURCE_DIR_FMT="$PWD/src/fmt" -DFETCHCONTENT_SOURCE_DIR_JSON="$PWD/src/json" \
  -DMOCAL_RELOCATABLE_METAL_PATH="${MOCAL_RELOCATABLE_METAL_PATH:-OFF}" \
  -DCMAKE_INSTALL_RPATH=@loader_path
cmake --build "build-$TARGET" --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-$(sysctl -n hw.ncpu)}"
cmake --install "build-$TARGET"
cp src/mlx/LICENSE "$PREFIX/LICENSE"
# Below macOS 26.2 upstream selects no_jaccl.cpp (and omits the Neural Accelerator kernels), so the
# standalone JACCL library the top-level CMake still builds is unused: do not ship it. A target of
# 26.2 or newer links JACCL into libmlx, which then needs libjaccl.dylib next to it.
if otool -L "$PREFIX/lib/libmlx.dylib" | grep -q jaccl; then
  echo "libmlx links JACCL: keep libjaccl.dylib beside it"
else
  rm -f "$PREFIX/lib/libjaccl.dylib"; rm -rf "$PREFIX/include/jaccl"
fi
