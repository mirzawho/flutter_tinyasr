#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <fresh-pinned-tinyasr-checkout>" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$(cd "$1" && pwd)"
readonly rust_version="1.98.1"
readonly xcode_version="27.3"
readonly sdk_version="27.3"

if [[ "$(uname -s):$(uname -m)" != "Darwin:arm64" ]]; then
  echo "The Apple candidate recipe requires a macOS arm64 build host." >&2
  exit 2
fi
if [[ "$(rustc --version | awk '{print $2}')" != "$rust_version" ||
  "$(cargo --version | awk '{print $2}')" != "$rust_version" ]]; then
  echo "Rust and Cargo $rust_version are required." >&2
  exit 2
fi
if [[ "$(xcodebuild -version | awk 'NR == 1 {print $2}')" != "$xcode_version" ]]; then
  echo "Xcode $xcode_version is required." >&2
  exit 2
fi

for sdk in iphoneos iphonesimulator macosx; do
  actual_version="$(xcrun --sdk "$sdk" --show-sdk-version)"
  if [[ "$actual_version" != "$sdk_version" ]]; then
    echo "Xcode $xcode_version $sdk SDK is required; found $actual_version." >&2
    exit 2
  fi
done

read_deployment_target() {
  local project_file="$1"
  local setting="$2"
  local values
  values="$(grep -F "$setting =" "$project_file" \
    | sed -E 's/.* = ([0-9]+\.[0-9]+);/\1/' | sort -u)"
  if [[ -z "$values" || "$values" == *$'\n'* ]]; then
    echo "Expected one $setting value in $project_file; found: ${values:-none}." >&2
    exit 2
  fi
  printf '%s' "$values"
}

ios_min="$(read_deployment_target \
  "$repo_root/example/ios/Runner.xcodeproj/project.pbxproj" \
  IPHONEOS_DEPLOYMENT_TARGET)"
macos_min="$(read_deployment_target \
  "$repo_root/example/macos/Runner.xcodeproj/project.pbxproj" \
  MACOSX_DEPLOYMENT_TARGET)"
if [[ "$ios_min" != 15.0 || "$macos_min" != 12.0 ]]; then
  echo "Expected iOS 15.0 and macOS 12.0 project targets; found iOS $ios_min and macOS $macos_min." >&2
  echo "Review the hook's deployment checks before changing these minima." >&2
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

host_target="$(rustc -vV | sed -n 's/^host: //p')"
cargo test --offline --manifest-path "$source_dir/Cargo.toml" \
  --target "$host_target" --features c-api

export_list="$repo_root/native/artifacts/apple-tinyasr-exports.txt"
required_symbols=(
  tinyasr_version
  tinyasr_load
  tinyasr_load_file
  tinyasr_set_para
  tinyasr_set_para_file
  tinyasr_free
  tinyasr_chunk_ms
  tinyasr_lang_count
  tinyasr_lang
  tinyasr_set_threads
  tinyasr_set_parallel_for
  tinyasr_session_new
  tinyasr_session_push
  tinyasr_session_finish
  tinyasr_session_lang
  tinyasr_session_set_context
  tinyasr_session_free
  tinyasr_file_new
  tinyasr_file_set_context
  tinyasr_file_push
  tinyasr_file_finish
  tinyasr_file_lang
  tinyasr_file_next
  tinyasr_file_progress
  tinyasr_file_position
  tinyasr_file_free
  tinylid_load
  tinylid_free
  tinylid_num_languages
  tinylid_language
  tinylid_predict
  tinylid_set_threads
  tinylid_set_parallel_for
  tinylid_predict_parallel
  tinylid_detect
  tinylid_restrict
  tinylid_set_vad
  tinylid_speech
  tinylid_log_mel
)
mkdir -p "$(dirname "$export_list")"
: > "$export_list"
for symbol in "${required_symbols[@]}"; do
  printf '_%s\n' "$symbol" >> "$export_list"
done

build_candidate() {
  local target="$1"
  local abi="$2"
  local sdk="$3"
  local clang_target="$4"
  local architecture="$5"
  local artifact="native/artifacts/$abi/libtinyasr.dylib"
  local output_dir="$repo_root/native/artifacts/$abi"
  local static_library="$source_dir/target/$target/release/libtinyasr.a"

  if ! rustup target list --installed | grep -Fqx "$target"; then
    echo "Rust target $target is not installed; run rustup target add $target." >&2
    return 2
  fi
  env "MACOSX_DEPLOYMENT_TARGET=$macos_min" \
    "IPHONEOS_DEPLOYMENT_TARGET=$ios_min" \
    cargo build --offline --manifest-path "$source_dir/Cargo.toml" \
      --target "$target" --release --features c-api
  if [[ ! -s "$static_library" ]]; then
    echo "Rust did not produce the expected archive: $static_library" >&2
    return 1
  fi

  mkdir -p "$output_dir"
  xcrun --sdk "$sdk" clang -dynamiclib -target "$clang_target" \
    -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" \
    -Wl,-force_load,"$static_library" \
    -Wl,-exported_symbols_list,"$export_list" \
    -Wl,-headerpad_max_install_names \
    -Wl,-install_name,@rpath/libtinyasr.dylib \
    -o "$repo_root/$artifact"

  lipo -verify_arch "$architecture" "$repo_root/$artifact"
  case "$sdk" in
    iphoneos) expected_platform="IOS"; expected_min="$ios_min" ;;
    iphonesimulator) expected_platform="IOSSIMULATOR"; expected_min="$ios_min" ;;
    macosx) expected_platform="MACOS"; expected_min="$macos_min" ;;
  esac
  build_info="$(xcrun vtool -show-build "$repo_root/$artifact")"
  if ! grep -Fqx " platform $expected_platform" <<<"$build_info" ||
    ! grep -Fqx "    minos $expected_min" <<<"$build_info" ||
    ! grep -Fqx "      sdk $sdk_version" <<<"$build_info"; then
    echo "Unexpected Apple platform or deployment metadata in $artifact:" >&2
    printf '%s\n' "$build_info" >&2
    return 1
  fi
  for symbol in "${required_symbols[@]}"; do
    if ! nm -gU "$repo_root/$artifact" \
      | awk '{print $NF}' | grep -Fqx "_$symbol"; then
      echo "Missing required exported symbol for $abi: $symbol" >&2
      return 1
    fi
  done

  if [[ "$(otool -D "$repo_root/$artifact" | sed -n '2p')" != \
    "@rpath/libtinyasr.dylib" ]]; then
    echo "Unexpected install name in $artifact." >&2
    return 1
  fi
  otool -L "$repo_root/$artifact" | sed '1d; s/^[[:space:]]*//' \
    | awk '{print $1}' | while IFS= read -r dependency; do
      case "$dependency" in
        @rpath/libtinyasr.dylib|/usr/lib/*|/System/Library/*) ;;
        *) echo "Unexpected Apple candidate dependency: $dependency" >&2; exit 1 ;;
      esac
    done

  shasum -a 256 "$repo_root/$artifact" \
    | cut -d ' ' -f1 > "$repo_root/$artifact.sha256"
  echo "Built $artifact ($target, SDK $sdk, minimum $expected_min)"
  cat "$repo_root/$artifact.sha256"
}

build_candidate aarch64-apple-darwin macos-arm64 macosx \
  "arm64-apple-macos$macos_min" arm64
build_candidate x86_64-apple-darwin macos-x86_64 macosx \
  "x86_64-apple-macos$macos_min" x86_64
build_candidate aarch64-apple-ios ios-arm64 iphoneos \
  "arm64-apple-ios$ios_min" arm64
build_candidate aarch64-apple-ios-sim ios-simulator-arm64 iphonesimulator \
  "arm64-apple-ios$ios_min-simulator" arm64
build_candidate x86_64-apple-ios ios-simulator-x86_64 iphonesimulator \
  "x86_64-apple-ios$ios_min-simulator" x86_64
