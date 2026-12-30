#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: $0 <provisioned-smoke-fixture-directory> [adb-serial]" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
fixture_dir="$(cd "$1" && pwd)"
serial="${2:-emulator-5554}"
package="dev.tinyasr.flutter_tinyasr_example"
device_dir="/data/user/0/$package/files/tinyasr smoke"
log_file="$(mktemp "${TMPDIR:-/tmp}/flutter-tinyasr-android-smoke.XXXXXX")"
test_pid=""

cleanup() {
  if [[ -n "$test_pid" ]] && kill -0 "$test_pid" 2>/dev/null; then
    kill "$test_pid" 2>/dev/null || true
    wait "$test_pid" 2>/dev/null || true
  fi
  rm -f "$log_file"
}
trap cleanup EXIT

adb -s "$serial" wait-for-device
if [[ "$(adb -s "$serial" shell getprop sys.boot_completed | tr -d '\r')" != 1 ]]; then
  echo "Android device $serial has not finished booting." >&2
  exit 1
fi
adb -s "$serial" shell am force-stop "$package" >/dev/null 2>&1 || true

(
  cd "$repo_root/example"
  flutter test integration_test/native/android_runtime_smoke.dart \
    -d "$serial" \
    --dart-define="TINYASR_ANDROID_SMOKE_DIR=$device_dir"
) >"$log_file" 2>&1 &
test_pid=$!

app_started=0
for _ in $(seq 1 480); do
  app_pid="$(adb -s "$serial" shell pidof "$package" 2>/dev/null || true)"
  if [[ "$app_pid" =~ [0-9] ]]; then
    app_started=1
    break
  fi
  if ! kill -0 "$test_pid" 2>/dev/null; then
    wait "$test_pid" || true
    cat "$log_file"
    exit 1
  fi
  sleep 0.25
done

if [[ "$app_started" -ne 1 ]]; then
  echo "The integration app did not start on $serial." >&2
  cat "$log_file"
  exit 1
fi

bash "$repo_root/scripts/stage_android_smoke_fixture.sh" "$fixture_dir" "$serial"
if wait "$test_pid"; then
  test_pid=""
  cat "$log_file"
else
  result=$?
  test_pid=""
  cat "$log_file"
  exit "$result"
fi
