#!/usr/bin/env bash

set -e

ARCH="$(uname -m)"

function readlink() {
  echo "$(cd "$(dirname "$1")"; pwd -P)"
}
root_dir="$(dirname "$(dirname "$(readlink "$0")")")"

translate_kit_url='https://github.com/duckduckgo/translate-kit'
translate_kit_commit='afa99dbb8e60c0788121c8ea8f068274edf3bb7b'

build_dir="${TRANSLATOR_BUILD_DIR:-$root_dir/dist-translator}"
out_dir="${TRANSLATOR_OUT_DIR:-$root_dir/apps/multiplatform/common/src/commonMain/cpp/desktop/libs/linux-${ARCH}}"
src_dir="$build_dir/translate-kit"

mkdir -p "$build_dir"
if [ "$(cat "$build_dir/source" 2>/dev/null)" != "$translate_kit_commit" ]; then
  rm -rf "$src_dir" "$build_dir/cmake"
  git init -q "$src_dir"
  git -C "$src_dir" fetch -q --depth 1 "$translate_kit_url" "$translate_kit_commit"
  git -C "$src_dir" checkout -q FETCH_HEAD
  git -C "$src_dir" submodule update --init --checkout --depth 1 third_party/cld2 third_party/zstd third_party/translations
  git -C "$src_dir/third_party/translations" submodule update --init --checkout --recursive --depth 1 inference
  "$src_dir/scripts/apply-engine-patches.sh"
  echo "$translate_kit_commit" > "$build_dir/source"
fi
cmake -S "$root_dir/apps/multiplatform/translator" -B "$build_dir/cmake" -DCMAKE_BUILD_TYPE=Release -DTRANSLATE_KIT_DIR="$src_dir"
cmake --build "$build_dir/cmake" --target simplex-translator -j "$(nproc)"

mkdir -p "$out_dir"
cp "$build_dir/cmake/simplex-translator" "$out_dir/simplex-translator"
chmod 755 "$out_dir/simplex-translator"
