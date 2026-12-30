#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <fresh-pinned-tinyasr-checkout>" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$(cd "$1" && pwd)"
fixture_dir="${TINYASR_WEB_SMOKE_FIXTURE_DIR:-/private/tmp/flutter_tinyasr_native_smoke}"
chrome="${CHROME_BIN:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
example_dir="$repo_root/example"
output_dir="$example_dir/build/web/tinyasr-smoke"
port="${TINYASR_WEB_SMOKE_PORT:-8765}"
profile_dir="$(mktemp -d /tmp/flutter-tinyasr-chrome.XXXXXX)"
server_pid=""
cdn_pid=""
chrome_pid=""
custom_cdn_port="${TINYASR_WEB_SMOKE_CDN_PORT:-8766}"

cleanup() {
  if [[ -n "$chrome_pid" ]]; then
    kill "$chrome_pid" 2>/dev/null || true
    wait "$chrome_pid" 2>/dev/null || true
  fi
  if [[ -n "$server_pid" ]]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  if [[ -n "$cdn_pid" ]]; then
    kill "$cdn_pid" 2>/dev/null || true
    wait "$cdn_pid" 2>/dev/null || true
  fi
  for _ in $(seq 1 10); do
    python3 - "$profile_dir" <<'PY'
from pathlib import Path
import shutil
import sys

path = Path(sys.argv[1]).resolve()
if path.parent != Path('/tmp').resolve() or not path.name.startswith('flutter-tinyasr-chrome.'):
    raise SystemExit('Refusing to remove an unexpected Chrome profile path.')
shutil.rmtree(path, ignore_errors=True)
PY
    if [[ ! -e "$profile_dir" ]]; then break; fi
    sleep 0.1
  done
  if [[ -e "$profile_dir" ]]; then
    echo "Could not remove temporary Chrome profile: $profile_dir" >&2
    return 1
  fi
}
trap cleanup EXIT

for path in "$fixture_dir/recognizer.tzf" "$fixture_dir/silero_vad.onnx" \
  "$fixture_dir/tinylid.bin" \
  "$fixture_dir/tinypar.tpar" \
  "$fixture_dir/fleurs_en_test_3529855487992513201.wav" \
  "$fixture_dir/fleurs_fa_test.wav"; do
  if [[ ! -f "$path" ]]; then
    echo "Missing locally provisioned smoke input: $path" >&2
    exit 2
  fi
done
if [[ ! -x "$chrome" ]]; then
  echo "Google Chrome executable not found: $chrome" >&2
  exit 2
fi
node --check "$repo_root/web/workers/tinyasr_worker.js"
node --check "$repo_root/integration_test/web/fault_worker.js"
node --check "$repo_root/scripts/wait_for_web_smoke.mjs"

verify_sha() {
  local path="$1"
  local expected="$2"
  local actual
  actual="$(shasum -a 256 "$path" | cut -d ' ' -f1)"
  if [[ "$actual" != "$expected" ]]; then
    echo "Pinned smoke input checksum mismatch: $path" >&2
    exit 1
  fi
}

verify_sha "$fixture_dir/recognizer.tzf" "35464d05b0f542c898a1194fb7d5abcb99f2743760abcf4dc48934e08a0583c8"
verify_sha "$fixture_dir/silero_vad.onnx" "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31"
verify_sha "$fixture_dir/tinylid.bin" "fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc"
verify_sha "$fixture_dir/tinypar.tpar" "0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9"
verify_sha "$fixture_dir/fleurs_en_test_3529855487992513201.wav" "b15246f0a22a7de701f6a6abd331edc7817ddd8795f3911af5e1c1d51cc77784"
verify_sha "$fixture_dir/fleurs_fa_test.wav" "392a5bb8819cdc1c056ccd2e5d7edf19acdb6092fc6e2cd0a48b0843c21a619d"
verify_sha "$repo_root/test/fixtures/audio/fleurs_en_test.mp3" "81100cff9f26f0c2d76328e9117ce155cbf20a7d31a0298c9d1ba429bea77662"
verify_sha "$repo_root/test/fixtures/audio/fleurs_en_test.m4a" "acac86c14d02ae34265a4ef9023b632cb265d6d0435edf50f2ef35fac4912f46"
verify_sha "$repo_root/test/fixtures/audio/fleurs_en_test.opus.ogg" "45a52bd8e325c0cf046183afe0705d5b5a87693545872ec8b48b7186c7840acc"
verify_sha "$repo_root/test/fixtures/audio/fleurs_en_test.opus.webm" "fd8d4e7a1b3d4a53e6dd12692b437299cc92fbd09727fbbc450f436a598cff7f"
verify_sha "$repo_root/test/fixtures/audio/fleurs_en_test.flac" "ad1af3cd88d358801418d401ddbaac467f16c16b934daead7fcdc3ea2ab0584e"
verify_sha "$repo_root/test/fixtures/audio/reject_three_channel.flac" "614db47f2a911eb110cde2b8cda3d8dcba33cbcb6bc9110787afc3d9dffce3ad"
verify_sha "$repo_root/test/fixtures/audio/reject_4khz.flac" "90cf08c98e2c09ad7a9b0aff1cf46cfb3713537028192c685e7e927697090bcb"

bash "$repo_root/scripts/package_web_candidate.sh" "$source_dir"
fixture_pcm="$profile_dir/fleurs_en_f32le.pcm"
fixture_fa_pcm="$profile_dir/fleurs_fa_f32le.pcm"
ffmpeg -v error -y -i "$fixture_dir/fleurs_en_test_3529855487992513201.wav" \
  -f f32le -acodec pcm_f32le -ac 1 -ar 16000 \
  "$fixture_pcm"
ffmpeg -v error -y -i "$fixture_dir/fleurs_fa_test.wav" \
  -f f32le -acodec pcm_f32le -ac 1 -ar 16000 \
  "$fixture_fa_pcm"

run_browser_smoke() {
  local backend="$1"
  local wasm_flag="$2"
  local chrome_profile="$profile_dir/$backend"
  local custom_recognizer_url=""
  local custom_recognizer_sha256=""
  local custom_vad_url=""
  local custom_vad_sha256=""
  local custom_tinylid_url=""
  local custom_tinylid_sha256=""

  if [[ "${TINYASR_WEB_CUSTOM_URL_SMOKE:-false}" == "true" ]]; then
    custom_recognizer_url="https://127.0.0.1:$custom_cdn_port/recognizer.tzf"
    custom_recognizer_sha256="35464d05b0f542c898a1194fb7d5abcb99f2743760abcf4dc48934e08a0583c8"
    custom_vad_url="https://127.0.0.1:$custom_cdn_port/silero_vad.onnx"
    custom_vad_sha256="f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31"
    custom_tinylid_url="https://127.0.0.1:$custom_cdn_port/tinylid.bin"
    custom_tinylid_sha256="fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc"
  fi

  if [[ "$wasm_flag" == "wasm" ]]; then
    (cd "$example_dir" && flutter build web --no-pub --release --wasm \
      --target=../integration_test/web/runtime_smoke.dart \
      --dart-define="WEB_SMOKE_BACKEND=$backend" \
      --dart-define="WEB_SMOKE_CUSTOM_URL=${TINYASR_WEB_CUSTOM_URL_SMOKE:-false}" \
      --dart-define="WEB_SMOKE_CUSTOM_RECOGNIZER_URL=$custom_recognizer_url" \
      --dart-define="WEB_SMOKE_CUSTOM_RECOGNIZER_SHA256=$custom_recognizer_sha256" \
      --dart-define="WEB_SMOKE_CUSTOM_VAD_URL=$custom_vad_url" \
      --dart-define="WEB_SMOKE_CUSTOM_VAD_SHA256=$custom_vad_sha256" \
      --dart-define="WEB_SMOKE_CUSTOM_TINYLID_URL=$custom_tinylid_url" \
      --dart-define="WEB_SMOKE_CUSTOM_TINYLID_SHA256=$custom_tinylid_sha256" \
      --pwa-strategy=none)
  else
    (cd "$example_dir" && flutter build web --no-pub --release \
      --target=../integration_test/web/runtime_smoke.dart \
      --dart-define="WEB_SMOKE_BACKEND=$backend" \
      --dart-define="WEB_SMOKE_CUSTOM_URL=${TINYASR_WEB_CUSTOM_URL_SMOKE:-false}" \
      --dart-define="WEB_SMOKE_CUSTOM_RECOGNIZER_URL=$custom_recognizer_url" \
      --dart-define="WEB_SMOKE_CUSTOM_RECOGNIZER_SHA256=$custom_recognizer_sha256" \
      --dart-define="WEB_SMOKE_CUSTOM_VAD_URL=$custom_vad_url" \
      --dart-define="WEB_SMOKE_CUSTOM_VAD_SHA256=$custom_vad_sha256" \
      --dart-define="WEB_SMOKE_CUSTOM_TINYLID_URL=$custom_tinylid_url" \
      --dart-define="WEB_SMOKE_CUSTOM_TINYLID_SHA256=$custom_tinylid_sha256" \
      --pwa-strategy=none)
  fi

  mkdir -p "$output_dir"
  cp "$repo_root/web/workers/tinyasr_worker.js" "$output_dir/tinyasr_worker.js"
  cp "$repo_root/integration_test/web/fault_worker.js" "$output_dir/fault_worker.js"
  cp "$repo_root/native/artifacts/web/tinyasr.wasm" "$output_dir/tinyasr.wasm"
  cp "$fixture_dir/recognizer.tzf" "$output_dir/recognizer.tzf"
  cp "$fixture_dir/silero_vad.onnx" "$output_dir/silero_vad.onnx"
  cp "$fixture_dir/tinylid.bin" "$output_dir/tinylid.bin"
  cp "$fixture_dir/tinypar.tpar" "$output_dir/tinypar.tpar"
  cp "$fixture_pcm" "$output_dir/fleurs_en_f32le.pcm"
  cp "$fixture_dir/fleurs_fa_test.wav" "$output_dir/fleurs_fa_test.wav"
  cp "$fixture_fa_pcm" "$output_dir/fleurs_fa_f32le.pcm"
  cp "$repo_root/test/fixtures/audio/fleurs_en_test.mp3" "$output_dir/fleurs_en_test.mp3"
  cp "$repo_root/test/fixtures/audio/fleurs_en_test.m4a" "$output_dir/fleurs_en_test.m4a"
  cp "$repo_root/test/fixtures/audio/fleurs_en_test.opus.ogg" "$output_dir/fleurs_en_test.opus.ogg"
  cp "$repo_root/test/fixtures/audio/fleurs_en_test.opus.webm" "$output_dir/fleurs_en_test.opus.webm"
  cp "$repo_root/test/fixtures/audio/fleurs_en_test.flac" "$output_dir/fleurs_en_test.flac"
  cp "$repo_root/test/fixtures/audio/reject_three_channel.flac" "$output_dir/reject_three_channel.flac"
  cp "$repo_root/test/fixtures/audio/reject_4khz.flac" "$output_dir/reject_4khz.flac"

  if [[ "${TINYASR_WEB_CUSTOM_URL_SMOKE:-false}" == "true" && -z "$cdn_pid" ]]; then
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
      -keyout "$profile_dir/custom-cdn.key" \
      -out "$profile_dir/custom-cdn.crt" \
      -subj '/CN=127.0.0.1' -addext 'subjectAltName=IP:127.0.0.1' \
      >/dev/null 2>&1
    python3 - "$output_dir" "$profile_dir/custom-cdn.crt" \
      "$profile_dir/custom-cdn.key" "$custom_cdn_port" \
      >"$profile_dir/custom-cdn.log" 2>&1 <<'PY' &
import functools
import http.server
import ssl
import sys

directory, certificate, private_key, port = sys.argv[1:]

class Handler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header('Access-Control-Allow-Origin', '*')
        self.send_header('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS')
        super().end_headers()

    def do_OPTIONS(self):
        self.send_response(204)
        self.end_headers()

server = http.server.ThreadingHTTPServer(
    ('127.0.0.1', int(port)),
    functools.partial(Handler, directory=directory),
)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(certificate, private_key)
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
PY
    cdn_pid=$!
    for _ in $(seq 1 50); do
      if curl -kfsSI "https://127.0.0.1:$custom_cdn_port/recognizer.tzf" \
        >/dev/null 2>&1; then
        break
      fi
      sleep 0.1
    done
    if ! curl -kfsSI "https://127.0.0.1:$custom_cdn_port/recognizer.tzf" \
      >/dev/null 2>&1; then
      cat "$profile_dir/custom-cdn.log" >&2
      echo "The controlled HTTPS model CDN did not start." >&2
      return 1
    fi
  fi

  if [[ -z "$server_pid" ]]; then
    python3 -m http.server "$port" --bind 127.0.0.1 --directory "$example_dir/build/web" \
      >/tmp/flutter-tinyasr-web-smoke-http.log 2>&1 &
    server_pid=$!
    for _ in $(seq 1 50); do
      if curl -fsS "http://127.0.0.1:$port/" >/dev/null 2>&1; then break; fi
      sleep 0.1
    done
    if ! curl -fsS "http://127.0.0.1:$port/" >/dev/null 2>&1; then
      echo "Smoke HTTP server did not start on port $port." >&2
      exit 1
    fi
  fi

  echo "Browser: $("$chrome" --version)"
  echo "Dart execution backend: $backend"
  mkdir -p "$chrome_profile"
  "$chrome" --headless --disable-gpu --disable-dev-shm-usage \
    --disable-popup-blocking --ignore-certificate-errors \
    --remote-debugging-port=0 --remote-allow-origins=* \
    --user-data-dir="$chrome_profile" "http://127.0.0.1:$port/" \
    >"$chrome_profile/chrome.log" 2>&1 &
  chrome_pid=$!
  if ! node "$repo_root/scripts/wait_for_web_smoke.mjs" "$chrome_profile" "$backend"; then
    cat "$chrome_profile/chrome.log" >&2
    return 1
  fi
  if [[ -n "$chrome_pid" ]]; then
    kill "$chrome_pid" 2>/dev/null || true
    wait "$chrome_pid" 2>/dev/null || true
    chrome_pid=""
  fi
}

case "${TINYASR_WEB_SMOKE_BACKEND:-both}" in
  both)
    run_browser_smoke JavaScript js
    run_browser_smoke Dart-Wasm wasm
    ;;
  JavaScript)
    run_browser_smoke JavaScript js
    ;;
  Dart-Wasm)
    run_browser_smoke Dart-Wasm wasm
    ;;
  *)
    echo "TINYASR_WEB_SMOKE_BACKEND must be both, JavaScript, or Dart-Wasm." >&2
    exit 2
    ;;
esac
