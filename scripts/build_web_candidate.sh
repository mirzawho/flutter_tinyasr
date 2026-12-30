#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <fresh-pinned-tinyasr-checkout>" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$(cd "$1" && pwd)"
target="wasm32-unknown-unknown"
expected_rust_version="1.98.1"
expected_rustc_commit="48a229ceaefd4985c50990b14116b6d856af0985"

for tool in rustc cargo; do
  version="$("$tool" --version | awk '{print $2}')"
  if [[ "$version" != "$expected_rust_version" ]]; then
    echo "Expected $tool $expected_rust_version, found $version." >&2
    exit 2
  fi
done

rustc_commit="$(rustc -Vv | awk -F': ' '$1 == "commit-hash" { print $2 }')"
if [[ "$rustc_commit" != "$expected_rustc_commit" ]]; then
  echo "Expected rustc commit $expected_rustc_commit, found $rustc_commit." >&2
  exit 2
fi

if ! rustup target list --installed | grep -Fqx "$target"; then
  echo "Install the target for Rust $expected_rust_version first: rustup target add $target" >&2
  exit 2
fi

python3 "$repo_root/scripts/apply_upstream_patches.py" --source-dir "$source_dir"
patches_applied=1
cleanup() {
  if [[ "$patches_applied" == "1" ]]; then
    python3 "$repo_root/scripts/apply_upstream_patches.py" --source-dir "$source_dir" --reverse
    patches_applied=0
  fi
}
trap cleanup EXIT

cargo fetch --locked --manifest-path "$source_dir/Cargo.toml"
cargo fetch --locked --manifest-path "$source_dir/web/wasm/Cargo.toml"

(
  cd "$source_dir"
  cargo test --offline --locked --lib --features c-api
  cargo test --offline --locked --doc --features c-api
)

(
  cd "$source_dir/web/wasm"
  export RUSTFLAGS="-C target-feature=+simd128 --remap-path-prefix=$source_dir=/tinyasr"
  cargo build --offline --locked --release --target "$target"
)

artifact_dir="$repo_root/native/artifacts/web"
mkdir -p "$artifact_dir"
artifact="$artifact_dir/tinyasr.wasm"
cp "$source_dir/web/wasm/target/$target/release/tinyasr_web.wasm" "$artifact"

if [[ ! -s "$artifact" ]] || [[ "$(od -An -tx1 -N8 "$artifact" | tr -d ' \n')" != "0061736d01000000" ]]; then
  echo "The candidate is not a non-empty WebAssembly 1.0 module." >&2
  exit 1
fi

shasum -a 256 "$artifact" | cut -d ' ' -f1 > "$artifact.sha256"
echo "Built single-thread SIMD128 TinyASR candidate: $artifact"
echo "SHA-256 $(cat "$artifact.sha256")"
