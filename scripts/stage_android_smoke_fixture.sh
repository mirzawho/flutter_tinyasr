#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: $0 <provisioned-smoke-fixture-directory> [adb-serial]" >&2
  exit 2
fi

fixture_dir="$(cd "$1" && pwd)"
adb_args=(adb)
if [[ $# -eq 2 ]]; then
  adb_args+=(-s "$2")
fi

package="dev.tinyasr.flutter_tinyasr_example"
device_tmp="/data/local/tmp"
device_base="files/tinyasr smoke"
device_fixture="$device_base/مجلد مع فراغات"

for source in recognizer.tzf silero_vad.onnx \
  fleurs_en_test_3529855487992513201.wav; do
  if [[ ! -s "$fixture_dir/$source" ]]; then
    echo "Missing provisioned smoke fixture: $fixture_dir/$source" >&2
    exit 2
  fi
done

"${adb_args[@]}" shell run-as "$package" id >/dev/null
"${adb_args[@]}" shell "run-as $package sh -c 'mkdir -p \"$device_fixture\"'"

copy_to_app_files() {
  local source="$1"
  local staged_name="$2"
  local destination_directory="$3"
  local destination="$4"
  "${adb_args[@]}" push "$fixture_dir/$source" "$device_tmp/$staged_name" >/dev/null
  "${adb_args[@]}" shell \
    "run-as $package sh -c 'cp $device_tmp/$staged_name \"$destination_directory/$destination\"'"
  "${adb_args[@]}" shell "rm -f $device_tmp/$staged_name"
}

copy_to_app_files recognizer.tzf flutter-tinyasr-smoke-recognizer.tzf \
  "$device_fixture" recognizer.tzf
copy_to_app_files silero_vad.onnx flutter-tinyasr-smoke-vad.onnx \
  "$device_fixture" silero_vad.onnx
copy_to_app_files fleurs_en_test_3529855487992513201.wav \
  flutter-tinyasr-smoke-audio.wav "$device_base" \
  fleurs_en_test_3529855487992513201.wav

echo "Staged Android smoke fixtures under the example app's private files directory."
