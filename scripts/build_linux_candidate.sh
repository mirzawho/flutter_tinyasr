#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <fresh-pinned-tinyasr-checkout>" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$(cd "$1" && pwd)"
readonly rust_version="1.98.1"
readonly target="x86_64-unknown-linux-gnu"
readonly minimum_glibc="2.35"
readonly tinyasr_commit="39021c5372df3d311c9968583c60331e03ab097b"
readonly gcc_version="11.4.0"
readonly binutils_version="2.38"

if [[ "$(uname -s):$(uname -m)" != "Linux:x86_64" ]]; then
  echo "The Linux candidate recipe requires a native Linux x86_64 host." >&2
  exit 2
fi
if [[ "$(. /etc/os-release && printf '%s' "$VERSION_ID")" != "22.04" ]]; then
  echo "The verified build baseline is Ubuntu 22.04 (glibc $minimum_glibc)." >&2
  exit 2
fi
if [[ "$(getconf GNU_LIBC_VERSION)" != "glibc $minimum_glibc" ]]; then
  echo "Expected glibc $minimum_glibc; found $(getconf GNU_LIBC_VERSION)." >&2
  exit 2
fi
if [[ "$(rustc --version | awk '{print $2}')" != "$rust_version" ||
  "$(cargo --version | awk '{print $2}')" != "$rust_version" ]]; then
  echo "Rust and Cargo $rust_version are required." >&2
  exit 2
fi
if [[ "$(gcc-11 -dumpfullversion)" != "$gcc_version" ]]; then
  echo "GCC $gcc_version is required; found $(gcc-11 -dumpfullversion)." >&2
  exit 2
fi
if [[ "$(ld.bfd -v | awk '{print $NF}')" != "$binutils_version" ]]; then
  echo "GNU binutils $binutils_version is required; found $(ld.bfd -v)." >&2
  exit 2
fi
if ! rustup target list --installed | grep -Fqx "$target"; then
  echo "Rust target $target is not installed." >&2
  exit 2
fi

python3 "$repo_root/scripts/check_upstream_lock.py" --source-dir "$source_dir"
python3 "$repo_root/scripts/apply_upstream_patches.py" --source-dir "$source_dir"
patches_applied=1
restore_patch() {
  if [[ "$patches_applied" == "1" ]]; then
    python3 "$repo_root/scripts/apply_upstream_patches.py" --source-dir "$source_dir" --reverse
    patches_applied=0
  else
    return 1
  fi
}
trap restore_patch EXIT

cargo fetch --manifest-path "$source_dir/Cargo.toml" --locked

# Keep the emitted machine code at the x86-64 baseline instead of enabling
# features from whichever processor happens to run the build.
export RUSTFLAGS="-C target-cpu=x86-64"
cargo test --offline --manifest-path "$source_dir/Cargo.toml" \
  --locked --target "$target" --features c-api
cargo build --offline --manifest-path "$source_dir/Cargo.toml" \
  --locked --target "$target" --release --features c-api

artifact_dir="$repo_root/native/artifacts/linux-x86_64"
mkdir -p "$artifact_dir"
artifact="$artifact_dir/libtinyasr.so"
static_library="$source_dir/target/$target/release/libtinyasr.a"
exports_file="$artifact_dir/tinyasr.exports"
version_script="$artifact_dir/tinyasr.map"
required_symbols=(
  tinyasr_version
  tinyasr_decode_audio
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
printf '%s\n' "${required_symbols[@]}" > "$exports_file"
{
  echo '{ global:'
  while IFS= read -r symbol; do
    printf '  %s;\n' "$symbol"
  done < "$exports_file"
  echo '  local: *; };'
} > "$version_script"

if [[ ! -s "$static_library" ]]; then
  echo "Rust did not produce the expected archive: $static_library" >&2
  exit 1
fi
gcc-11 -shared -Wl,--no-undefined -Wl,--whole-archive "$static_library" \
  -Wl,--no-whole-archive -Wl,--version-script,"$version_script" \
  -Wl,-soname,libtinyasr.so -Wl,-z,relro -Wl,-z,now \
  -o "$artifact" -ldl -lpthread -lm

if [[ "$(readelf -h "$artifact" | sed -n 's/^ *Machine: *//p')" != \
  "Advanced Micro Devices X86-64" ]]; then
  echo "The candidate is not an x86_64 ELF shared library." >&2
  exit 1
fi
if readelf -d "$artifact" | grep -Eq '\((RPATH|RUNPATH)\)'; then
  echo "The candidate must not depend on an embedded RPATH or RUNPATH." >&2
  exit 1
fi
dependency_report="$(ldd -r "$artifact")"
printf 'Resolved ELF dependencies:\n%s\n' "$dependency_report"
if grep -Fq 'not found' <<<"$dependency_report"; then
  echo "The candidate has unresolved shared-library dependencies." >&2
  exit 1
fi
maximum_glibc="$(objdump -T "$artifact" | grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' \
  | sort -Vu | tail -n 1 || true)"
if [[ -z "$maximum_glibc" ]]; then
  echo "Could not determine the candidate's maximum GLIBC symbol version." >&2
  exit 1
fi
printf 'Maximum required GLIBC symbol version: %s\n' "$maximum_glibc"
if ! python3 - "$maximum_glibc" <<'PY'
import sys

version = tuple(int(part) for part in sys.argv[1].removeprefix("GLIBC_").split("."))
sys.exit(0 if version <= (2, 35) else 1)
PY
then
  echo "The candidate requires a glibc version newer than $minimum_glibc." >&2
  exit 1
fi
for symbol in "${required_symbols[@]}"; do
  if ! nm -D --defined-only "$artifact" | awk '{print $NF}' | grep -Fqx "$symbol"; then
    echo "Missing required exported symbol: $symbol" >&2
    exit 1
  fi
done
printf 'Verified C API exports (%d):\n' "${#required_symbols[@]}"
printf '  %s\n' "${required_symbols[@]}"

sha256="$(sha256sum "$artifact" | awk '{print $1}')"
printf '%s\n' "$sha256" > "$artifact.sha256"
python3 - "$artifact.target.json" "$sha256" <<PY
import json
import sys

path, checksum = sys.argv[1:]
metadata = {
    "schemaVersion": 1,
    "target": "$target",
    "distribution": "Ubuntu 22.04 x86_64",
    "minimumLibc": "glibc $minimum_glibc",
    "tinyasrCommit": "$tinyasr_commit",
    "cApiVersion": 10,
    "rustVersion": "$rust_version",
    "gccVersion": "$gcc_version",
    "binutilsVersion": "$binutils_version",
    "profile": "release",
    "features": ["c-api"],
    "sha256": checksum,
}
with open(path, "w", encoding="utf-8") as output:
    json.dump(metadata, output, indent=2)
    output.write("\n")
PY
restore_patch
trap - EXIT
python3 "$repo_root/scripts/package_tinyasr_corresponding_source.py" \
  --source-dir "$source_dir" \
  --artifact "$artifact" \
  --target linux-x86_64 \
  --output "$artifact_dir/tinyasr-corresponding-source.zip"

echo "Built $artifact ($target, Ubuntu 22.04, glibc $minimum_glibc)"
echo "TinyASR API 10, SHA-256 $sha256"
