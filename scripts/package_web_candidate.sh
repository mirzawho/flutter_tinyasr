#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <fresh-pinned-tinyasr-checkout>" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$(cd "$1" && pwd)"
runtime_dir="$repo_root/web/runtime"

bash "$repo_root/scripts/build_web_candidate.sh" "$source_dir"
mkdir -p "$runtime_dir"
install -m 0644 "$repo_root/native/artifacts/web/tinyasr.wasm" \
  "$runtime_dir/tinyasr.wasm"
install -m 0644 "$source_dir/LICENSE" "$runtime_dir/TINYASR-LICENSE.txt"
python3 "$repo_root/scripts/generate_web_asset_manifest.py" "$source_dir"
python3 "$repo_root/scripts/check_web_assets.py"
