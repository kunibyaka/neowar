#!/usr/bin/env bash
# Build `wc3` (the one binary: server + CLI) from source, natively.
#
# Why: the GitHub release binaries are x86-64; on aarch64 (in
# particular 16K-page Linux) they abort in jemalloc before main.
# Building needs the sibling WarRaft crates (parser-rs, jass-rs, ...)
# cloned next to wc3-rs -- they are path dependencies, by design.
#
# Usage: build-server.sh [BUILD_DIR]
#   BUILD_DIR holds wc3-rs/ and its siblings (default:
#   <plugin>/../wc3-build-src). Existing clones are updated.
#   Results are linked/copied to <plugin>/bin/wc3.
# Needs: git, cargo, a C compiler, cmake (for libjpeg-turbo).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLUGIN_ROOT="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="${1:-$PLUGIN_ROOT/../wc3-build-src}"
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

need() { command -v "$1" >/dev/null 2>&1 || { echo "missing: $1" >&2; exit 1; }; }
need git; need cargo; need cc
if ! command -v cmake >/dev/null 2>&1; then
  echo "missing: cmake (needed to build libjpeg-turbo for BLP encoding)" >&2
  echo "  install it (your package manager), then re-run" >&2
  exit 1
fi

clone() { # name
  if [ -d "$1/.git" ]; then
    git -C "$1" pull --ff-only -q || true
  else
    echo "cloning $1 ..."
    git clone --depth 1 -q "https://github.com/WarRaft/$1" "$1"
  fi
}

for r in wc3-rs mdx-rs parser-rs jass-rs zinc-rs lua-rs as-rs as-cpp \
         bni-rs slk-rs wts-rs w3abdhqtu-rs w3c-rs w3e-rs w3i-rs w3r-rs \
         w3s-rs wai-rs wct-rs wpm-rs imp-rs mmp-rs w3g-rs shd-rs doo-rs \
         wtg-rs w3o-rs txt2-rs fdf-rs storm-rs casc-rs wc3-build blp-rs \
         wc3-mcp rmbg-rs jass-vm jass-state wc3-run; do
  clone "$r"
done

echo "building wc3 (cli: server + build/test/settings + editor + mcp) ..."
cargo build --release --manifest-path wc3-rs/cli/Cargo.toml
cargo build --release --manifest-path wc3-rs/server/Cargo.toml

mkdir -p "$PLUGIN_ROOT/bin"
cp wc3-rs/cli/target/release/wc3 "$PLUGIN_ROOT/bin/wc3"
cp wc3-rs/server/target/release/wc3-server "$PLUGIN_ROOT/bin/wc3-server" 2>/dev/null || true
chmod +x "$PLUGIN_ROOT/bin/wc3" "$PLUGIN_ROOT/bin/wc3-server" 2>/dev/null || true
echo "installed: $PLUGIN_ROOT/bin/wc3"

# UjAPI (for [test] ujapi=1 / AngelScript maps) is looked up beside bin/
# as in the VS Code extension: copy it from WC3_UJAPI or ~/.wc3/ujapi.
if [ ! -f "$PLUGIN_ROOT/ujapi/UjAPI.dll" ]; then
  for src in "${WC3_UJAPI:-}" "${HOME:-}/.wc3/ujapi"; do
    if [ -n "$src" ] && [ -f "$src/UjAPI.dll" ]; then
      cp -R "$src" "$PLUGIN_ROOT/ujapi"
      echo "copied ujapi from $src"
      break
    fi
  done
fi
"$PLUGIN_ROOT/bin/wc3" version || true
