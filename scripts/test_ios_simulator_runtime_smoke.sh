#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: $0 <provisioned-smoke-fixture-directory> <simulator-udid>" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
fixture_dir="$(cd "$1" && pwd)"
simulator="$2"
package="dev.tinyasr.flutterTinyasrExample"
device_relative="tmp/tinyasr smoke"
log_file="$(mktemp "${TMPDIR:-/tmp}/flutter-tinyasr-ios-smoke.XXXXXX")"
test_pid=""

for source in recognizer.tzf silero_vad.onnx \
  fleurs_en_test_3529855487992513201.wav; do
  if [[ ! -s "$fixture_dir/$source" ]]; then
    echo "Missing provisioned smoke fixture: $fixture_dir/$source" >&2
    exit 2
  fi
done

cleanup() {
  if [[ -n "$test_pid" ]] && kill -0 "$test_pid" 2>/dev/null; then
    kill "$test_pid" 2>/dev/null || true
    wait "$test_pid" 2>/dev/null || true
  fi
  rm -f "$log_file"
}
trap cleanup EXIT

device_line="$(xcrun simctl list devices available | grep -F "$simulator" || true)"
if [[ -z "$device_line" ]]; then
  echo "iOS simulator $simulator is not available." >&2
  exit 2
fi
if [[ "$device_line" != *'(Booted)'* ]]; then
  xcrun simctl boot "$simulator"
fi
xcrun simctl bootstatus "$simulator" -b

(
  cd "$repo_root/example"
  flutter test integration_test/native/ios_runtime_smoke.dart -d "$simulator"
) >"$log_file" 2>&1 &
test_pid=$!

for _ in $(seq 1 480); do
  app_container="$(xcrun simctl get_app_container "$simulator" "$package" data 2>/dev/null || true)"
  if [[ -n "$app_container" ]]; then
    smoke_dir="$app_container/$device_relative"
    if [[ ! -s "$smoke_dir/مجلد مع فراغات/recognizer.tzf" ||
      ! -s "$smoke_dir/مجلد مع فراغات/silero_vad.onnx" ||
      ! -s "$smoke_dir/fleurs_en_test_3529855487992513201.wav" ]]; then
      mkdir -p "$smoke_dir/مجلد مع فراغات"
      cp "$fixture_dir/recognizer.tzf" "$smoke_dir/مجلد مع فراغات/recognizer.tzf"
      cp "$fixture_dir/silero_vad.onnx" "$smoke_dir/مجلد مع فراغات/silero_vad.onnx"
      cp "$fixture_dir/fleurs_en_test_3529855487992513201.wav" \
        "$smoke_dir/fleurs_en_test_3529855487992513201.wav"
    fi
  fi
  if ! kill -0 "$test_pid" 2>/dev/null; then
    break
  fi
  sleep 0.25
done

if wait "$test_pid"; then
  test_pid=""
  cat "$log_file"
else
  result=$?
  test_pid=""
  cat "$log_file"
  exit "$result"
fi
