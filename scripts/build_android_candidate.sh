#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <fresh-pinned-tinyasr-checkout>" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$(cd "$1" && pwd)"
readonly rust_version="1.98.1"
readonly ndk_version="28.2.13676358"
readonly min_android_api="24"

if [[ "$(rustc --version | awk '{print $2}')" != "$rust_version" ]]; then
  echo "Rust $rust_version is required; found $(rustc --version)." >&2
  exit 2
fi
if [[ "$(cargo --version | awk '{print $2}')" != "$rust_version" ]]; then
  echo "Cargo $rust_version is required; found $(cargo --version)." >&2
  exit 2
fi

sdk_root="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
ndk_home="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
if [[ -z "$ndk_home" && -n "$sdk_root" ]]; then
  ndk_home="$sdk_root/ndk/$ndk_version"
fi
if [[ -z "$ndk_home" || ! -f "$ndk_home/source.properties" ]]; then
  echo "Set ANDROID_NDK_HOME to Android NDK $ndk_version." >&2
  exit 2
fi
if ! grep -Fqx "Pkg.Revision = $ndk_version" "$ndk_home/source.properties"; then
  echo "Android NDK $ndk_version is required at $ndk_home." >&2
  exit 2
fi

case "$(uname -s):$(uname -m)" in
  # The Android NDK r28c macOS package contains its host tools as x86_64.
  # Apple Silicon runs these tools through the installed Rosetta runtime.
  Darwin:arm64) host_tag="darwin-x86_64" ;;
  Darwin:x86_64) host_tag="darwin-x86_64" ;;
  Linux:x86_64) host_tag="linux-x86_64" ;;
  *)
    echo "NDK host is unsupported: $(uname -s) $(uname -m)." >&2
    exit 2
    ;;
esac

toolchain="$ndk_home/toolchains/llvm/prebuilt/$host_tag"
if [[ ! -x "$toolchain/bin/llvm-readelf" || ! -x "$toolchain/bin/llvm-nm" ]]; then
  echo "The NDK r$ndk_version LLVM tools are missing from $toolchain." >&2
  exit 2
fi

python3 "$repo_root/scripts/check_upstream_lock.py" --source-dir "$source_dir"
python3 "$repo_root/scripts/apply_upstream_patches.py" --source-dir "$source_dir"
patch="$repo_root/native/upstream/patches/0001-mmla-output-offset-debug-underflow.patch"
restore_patch() {
  if git -C "$source_dir" apply --reverse --check "$patch"; then
    git -C "$source_dir" apply --reverse "$patch"
  else
    echo "Could not restore the local upstream patch in $source_dir." >&2
    return 1
  fi
}
trap restore_patch EXIT

cargo test --offline --locked --manifest-path "$source_dir/Cargo.toml" --features c-api

rust_targets=(aarch64-linux-android x86_64-linux-android)
for target in "${rust_targets[@]}"; do
  if ! rustup target list --installed | grep -Fqx "$target"; then
    echo "Rust target $target is not installed; run rustup target add $target." >&2
    exit 2
  fi
done

for target in "${rust_targets[@]}"; do
  linker="$toolchain/bin/${target}${min_android_api}-clang"
  if [[ ! -x "$linker" ]]; then
    echo "NDK linker for $target API $min_android_api is missing: $linker" >&2
    exit 2
  fi
  target_env="CARGO_TARGET_$(printf '%s' "$target" | tr '[:lower:]-' '[:upper:]_')_LINKER"
  env "$target_env=$linker" cargo build --offline \
    --locked --manifest-path "$source_dir/Cargo.toml" \
    --target "$target" --release --features c-api

  case "$target" in
    aarch64-linux-android) abi="arm64-v8a" ;;
    x86_64-linux-android) abi="x86_64" ;;
  esac

  artifact_dir="$repo_root/native/artifacts/android-$abi"
  mkdir -p "$artifact_dir"
  artifact="$artifact_dir/libtinyasr.so"
  version_script="$artifact_dir/tinyasr-exports.map"
  cat > "$version_script" <<'EOF'
{
  global: tinyasr_*;
  local: *;
};
EOF

  "$linker" -shared \
    -Wl,--no-undefined \
    -Wl,-z,max-page-size=16384 \
    -Wl,-z,common-page-size=16384 \
    -Wl,-soname,libtinyasr.so \
    "-Wl,--version-script=$version_script" \
    -Wl,--whole-archive "$source_dir/target/$target/release/libtinyasr.a" \
    -Wl,--no-whole-archive \
    -ldl -llog -lm \
    -o "$artifact"
  "$toolchain/bin/llvm-strip" --strip-unneeded "$artifact"

  for symbol in tinyasr_version tinyasr_load_file tinyasr_free tinyasr_file_new \
    tinyasr_file_push tinyasr_file_finish tinyasr_file_next tinyasr_file_free; do
    if ! "$toolchain/bin/llvm-nm" -D --defined-only "$artifact" \
      | awk '{print $NF}' | rg -Fqx "$symbol"; then
      echo "Missing required exported Android symbol for $abi: $symbol" >&2
      exit 1
    fi
  done

  "$toolchain/bin/llvm-readelf" -h -d "$artifact" >/dev/null
  "$toolchain/bin/llvm-readelf" -lW "$artifact" \
    | python3 -c '
import sys
loads = [line.split()[-1] for line in sys.stdin if line.split()[:1] == ["LOAD"]]
if not loads:
    raise SystemExit("ELF has no LOAD segments")
alignments = [int(value, 0) for value in loads]
print("ELF LOAD segment alignments:", ", ".join(hex(value) for value in alignments))
if min(alignments) < 16384:
    raise SystemExit("ELF LOAD segments must be aligned to at least 16 KiB")
'

  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$artifact" | cut -d ' ' -f1 > "$artifact.sha256"
  else
    sha256sum "$artifact" | cut -d ' ' -f1 > "$artifact.sha256"
  fi
  echo "Built $artifact for Android API $min_android_api with Rust $rust_version and NDK $ndk_version"
  cat "$artifact.sha256"
done
