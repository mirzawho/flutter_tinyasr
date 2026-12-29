#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: $0 <fresh-pinned-tinyasr-checkout> <provisioned-smoke-fixture-directory>" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
upstream_dir="$(cd "$1" && pwd)"
fixture_dir="$(cd "$2" && pwd)"
candidate_dir="$repo_root/native/artifacts/macos-x86_64"
candidate="$candidate_dir/libtinyasr.dylib"
binary_dir="$(mktemp -d "${TMPDIR:-/tmp}/tinyasr-macos-x86-smoke.XXXXXX")"
trap 'rm -rf "$binary_dir"' EXIT

if [[ ! -s "$candidate" || ! -s "$candidate.sha256" ]]; then
  echo "Missing macOS x86_64 candidate or checksum; run scripts/build_apple_candidate.sh first." >&2
  exit 2
fi
for source in recognizer.tzf silero_vad.onnx fleurs_en_test_3529855487992513201.wav; do
  if [[ ! -s "$fixture_dir/$source" ]]; then
    echo "Missing provisioned smoke fixture: $fixture_dir/$source" >&2
    exit 2
  fi
done

expected="$(awk '{print $1}' "$candidate.sha256")"
actual="$(shasum -a 256 "$candidate" | awk '{print $1}')"
if [[ "$expected" != "$actual" ]]; then
  echo "macOS x86_64 candidate checksum mismatch." >&2
  exit 1
fi
lipo -verify_arch x86_64 "$candidate"
model_dir="$binary_dir/model path"
mkdir -p "$model_dir"
cp "$fixture_dir/recognizer.tzf" "$model_dir/recognizer.tzf"
cp "$fixture_dir/silero_vad.onnx" "$model_dir/silero_vad.onnx"
cp "$fixture_dir/fleurs_en_test_3529855487992513201.wav" \
  "$binary_dir/fleurs_en_test_3529855487992513201.wav"
clang -arch x86_64 -O2 -Wall -Wextra -Werror \
  -I "$upstream_dir/include" "$repo_root/scripts/apple_native_runtime_smoke.c" \
  -L "$candidate_dir" -Wl,-rpath,"$candidate_dir" -ltinyasr \
  -o "$binary_dir/tinyasr_x86_64_smoke"
file "$binary_dir/tinyasr_x86_64_smoke"
arch -x86_64 "$binary_dir/tinyasr_x86_64_smoke" \
  "$model_dir/recognizer.tzf" "$model_dir/silero_vad.onnx" \
  "$binary_dir/fleurs_en_test_3529855487992513201.wav"
