#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <fresh-pinned-tinyasr-checkout>" >&2
  exit 2
fi

if [[ "$(uname -s)" != "Darwin" || "$(uname -m)" != "arm64" ]]; then
  echo "This candidate recipe has only been prepared for macOS arm64." >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$(cd "$1" && pwd)"
target="$(rustc -vV | sed -n 's/^host: //p')"
if [[ "$target" != "aarch64-apple-darwin" ]]; then
  echo "Rust host must be aarch64-apple-darwin; found $target" >&2
  exit 2
fi

python3 "$repo_root/scripts/apply_upstream_patches.py" --source-dir "$source_dir"
patches_applied=1
restore_patch() {
  if [[ "$patches_applied" == "1" ]]; then
    python3 "$repo_root/scripts/apply_upstream_patches.py" --source-dir "$source_dir" --reverse
    patches_applied=0
  fi
}
trap restore_patch EXIT
cargo fetch --manifest-path "$source_dir/Cargo.toml" --locked
cargo test --offline --manifest-path "$source_dir/Cargo.toml" \
  --locked --target "$target" --features c-api
cargo build --offline --manifest-path "$source_dir/Cargo.toml" \
  --locked --target "$target" --release --features c-api

artifact_dir="$repo_root/native/artifacts/macos-arm64"
mkdir -p "$artifact_dir"
artifact="$artifact_dir/libtinyasr.dylib"
static_library="$source_dir/target/$target/release/libtinyasr.a"
xcrun --sdk macosx clang -dynamiclib \
  "-Wl,-force_load,$static_library" \
  -Wl,-headerpad_max_install_names \
  -Wl,-install_name,@rpath/libtinyasr.dylib \
  -o "$artifact"
lipo -verify_arch arm64 "$artifact"

for symbol in tinyasr_version tinyasr_decode_audio tinyasr_load_file tinyasr_free tinyasr_file_new \
  tinyasr_file_push tinyasr_file_finish tinyasr_file_next tinyasr_file_free; do
  if ! nm -gU "$artifact" | awk '{print $NF}' | grep -Fqx "_$symbol"; then
    echo "Missing required exported symbol: $symbol" >&2
    exit 1
  fi
done

restore_patch
trap - EXIT
shasum -a 256 "$artifact" | cut -d ' ' -f1 > "$artifact.sha256"
python3 "$repo_root/scripts/package_tinyasr_corresponding_source.py" \
  --source-dir "$source_dir" \
  --artifact "$artifact" \
  --target macos-arm64 \
  --output "$artifact_dir/tinyasr-corresponding-source.zip"
echo "Built $artifact"
echo "SHA-256 $(cat "$artifact.sha256")"
