#!/usr/bin/env python3
"""Build and execute a relocated read-only Linux release consumer."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import pathlib
import shutil
import struct
import subprocess
import tempfile


ROOT = pathlib.Path(__file__).resolve().parents[1]
ARTIFACT = ROOT / "native/artifacts/linux-x86_64/libtinyasr.so"
CHECKSUM = ARTIFACT.with_suffix(ARTIFACT.suffix + ".sha256")
TARGET = ARTIFACT.with_suffix(ARTIFACT.suffix + ".target.json")


def _without_rust_tools(path: str) -> str:
    retained: list[str] = []
    for entry in path.split(os.pathsep):
        if not entry:
            continue
        directory = pathlib.Path(entry)
        if any((directory / tool).is_file() for tool in ("cargo", "rustc", "rustup")):
            continue
        retained.append(entry)
    return os.pathsep.join(retained)


def _make_read_only(root: pathlib.Path) -> None:
    for path in sorted(root.rglob("*"), reverse=True):
        mode = path.stat().st_mode
        if path.is_dir():
            path.chmod(mode & ~0o222 | 0o555)
        else:
            path.chmod(mode & ~0o222)
    root.chmod(root.stat().st_mode & ~0o222 | 0o555)


def _expect_hook_failure(
    flutter: str,
    env: dict[str, str],
    consumer: pathlib.Path,
    expected_message: str,
) -> None:
    result = subprocess.run(
        [flutter, "build", "linux", "--release", "--verbose"],
        check=False,
        capture_output=True,
        text=True,
        env=env,
        cwd=consumer,
        timeout=300,
    )
    output = result.stdout + result.stderr
    if result.returncode == 0 or expected_message not in output:
        raise RuntimeError(
            "The Linux build hook did not reject an invalid candidate as "
            f"expected ({expected_message}).\n{output[-3000:]}"
        )
    print(f"Candidate rejection passed: {expected_message}", flush=True)


def _check_candidate_rejections(
    flutter: str,
    env: dict[str, str],
    consumer: pathlib.Path,
) -> None:
    artifact_bytes = ARTIFACT.read_bytes()
    checksum_bytes = CHECKSUM.read_bytes()
    target_bytes = TARGET.read_bytes()
    try:
        ARTIFACT.unlink()
        _expect_hook_failure(
            flutter,
            env,
            consumer,
            "candidate is missing at native/artifacts/linux-x86_64/libtinyasr.so",
        )

        ARTIFACT.write_bytes(artifact_bytes)
        corrupted = bytearray(artifact_bytes)
        corrupted[0] ^= 0x01
        ARTIFACT.write_bytes(corrupted)
        _expect_hook_failure(flutter, env, consumer, "failed its SHA-256 check")

        wrong_machine = bytearray(artifact_bytes)
        wrong_machine[18:20] = struct.pack("<H", 183)
        ARTIFACT.write_bytes(wrong_machine)
        wrong_checksum = hashlib.sha256(wrong_machine).hexdigest()
        CHECKSUM.write_text(wrong_checksum + "\n", encoding="utf-8")
        target_metadata = json.loads(target_bytes)
        target_metadata["sha256"] = wrong_checksum
        TARGET.write_text(json.dumps(target_metadata, indent=2) + "\n", encoding="utf-8")
        _expect_hook_failure(
            flutter,
            env,
            consumer,
            "not a little-endian ELF64 x86_64 library",
        )

        ARTIFACT.write_bytes(artifact_bytes)
        CHECKSUM.write_bytes(checksum_bytes)
        target_metadata = json.loads(target_bytes)
        target_metadata["target"] = "aarch64-unknown-linux-gnu"
        TARGET.write_text(json.dumps(target_metadata, indent=2) + "\n", encoding="utf-8")
        _expect_hook_failure(
            flutter,
            env,
            consumer,
            "target identity does not match",
        )
    finally:
        ARTIFACT.write_bytes(artifact_bytes)
        CHECKSUM.write_bytes(checksum_bytes)
        TARGET.write_bytes(target_bytes)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--flutter", default="flutter")
    args = parser.parse_args()
    flutter = shutil.which(args.flutter)
    if flutter is None:
        parser.error(f"Flutter executable not found: {args.flutter}")
    smoke_value = os.environ.get("TINYASR_SMOKE_DIR")
    if not smoke_value:
        parser.error("Set TINYASR_SMOKE_DIR to a provisioned native smoke fixture directory.")
    smoke_dir = pathlib.Path(smoke_value).resolve()
    for fixture in (
        "recognizer.tzf",
        "silero_vad.onnx",
        "fleurs_en_test_3529855487992513201.wav",
    ):
        if not (smoke_dir / fixture).is_file():
            parser.error(f"Missing consumer smoke fixture: {smoke_dir / fixture}")
    if not ARTIFACT.is_file() or not CHECKSUM.is_file() or not TARGET.is_file():
        parser.error("Build and validate the Linux x86_64 candidate first.")
    expected = CHECKSUM.read_text(encoding="utf-8").strip()
    actual = hashlib.sha256(ARTIFACT.read_bytes()).hexdigest()
    if expected != actual:
        parser.error("The Linux candidate failed its SHA-256 check.")
    if shutil.which("xvfb-run") is None:
        parser.error("xvfb-run is required to execute the Linux consumer headlessly.")

    consumer_env = os.environ.copy()
    consumer_env["PATH"] = _without_rust_tools(consumer_env.get("PATH", ""))
    if shutil.which("cargo", path=consumer_env["PATH"]):
        parser.error("Cargo must be absent from the clean consumer PATH.")
    print("Consumer Cargo lookup: unavailable (not in PATH)", flush=True)

    with tempfile.TemporaryDirectory(prefix="flutter_tinyasr_linux_consumer_") as temp:
        temp_dir = pathlib.Path(temp)
        consumer = temp_dir / "consumer"
        staged_fixtures = temp_dir / "模型 files with spaces"
        staged_fixtures.mkdir(parents=True)
        asset_dir = consumer / "assets" / "smoke"
        asset_dir.mkdir(parents=True)
        for fixture in (
            "recognizer.tzf",
            "silero_vad.onnx",
            "fleurs_en_test_3529855487992513201.wav",
        ):
            shutil.copyfile(smoke_dir / fixture, staged_fixtures / fixture)
            if fixture in ("recognizer.tzf", "silero_vad.onnx"):
                shutil.copyfile(smoke_dir / fixture, asset_dir / fixture)

        subprocess.run(
            [
                flutter,
                "create",
                "--template=app",
                "--platforms=linux",
                "--no-pub",
                str(consumer),
            ],
            check=True,
            env=consumer_env,
        )
        pubspec = consumer / "pubspec.yaml"
        text = pubspec.read_text(encoding="utf-8")
        marker = "dependencies:\n  flutter:\n    sdk: flutter\n"
        replacement = (
            marker
            + "  flutter_tinyasr:\n"
            + f"    path: {str(ROOT)!r}\n"
            + "  cross_file: ^0.4.1\n"
            + "  cross_file_io: ^1.0.0\n"
        )
        if marker not in text:
            raise RuntimeError("Could not add the SDK path dependency to the consumer.")
        text = text.replace(marker, replacement, 1)
        pubspec_lines = text.splitlines(keepends=True)
        flutter_root_index = next(
            (
                index
                for index, line in enumerate(pubspec_lines)
                if line.rstrip("\r\n") == "flutter:"
            ),
            None,
        )
        if flutter_root_index is None:
            raise RuntimeError("Could not add smoke fixture assets to the consumer.")
        if not any(
            line.rstrip("\r\n") == "  assets:"
            for line in pubspec_lines[flutter_root_index + 1 :]
        ):
            pubspec_lines[flutter_root_index + 1 : flutter_root_index + 1] = [
                "  assets:\n",
                "    - assets/smoke/recognizer.tzf\n",
                "    - assets/smoke/silero_vad.onnx\n",
            ]
        pubspec.write_text("".join(pubspec_lines), encoding="utf-8")
        consumer_main = consumer / "lib/main.dart"
        consumer_main.write_text(
            (ROOT / "example/tool/linux_release_consumer.dart").read_text(
                encoding="utf-8"
            ),
            encoding="utf-8",
        )

        subprocess.run([flutter, "pub", "get"], check=True, env=consumer_env, cwd=consumer)
        subprocess.run(
            [flutter, "build", "linux", "--release"],
            check=True,
            env=consumer_env,
            cwd=consumer,
        )
        bundle = consumer / "build/linux/x64/release/bundle"
        executable = bundle / "consumer"
        if not executable.is_file():
            raise RuntimeError("The clean Linux release consumer bundle was not produced.")
        bundled_artifacts = list((bundle / "lib").rglob("libtinyasr.so"))
        if len(bundled_artifacts) != 1:
            raise RuntimeError("The release bundle does not contain one TinyASR library.")
        bundled_hash = hashlib.sha256(bundled_artifacts[0].read_bytes()).hexdigest()
        if bundled_hash != expected:
            raise RuntimeError("The release bundle contains a different TinyASR artifact.")

        moved_bundle = temp_dir / "移動した app bundle with spaces"
        shutil.move(str(bundle), str(moved_bundle))
        _make_read_only(moved_bundle)
        working_directory = temp_dir / "different working directory"
        working_directory.mkdir()
        app_home = temp_dir / "consumer home"
        xdg_data = app_home / "data"
        xdg_config = app_home / "config"
        xdg_cache = app_home / "cache"
        for path in (xdg_data, xdg_config, xdg_cache):
            path.mkdir(parents=True)

        run_env = consumer_env.copy()
        run_env["HOME"] = str(app_home)
        run_env["XDG_DATA_HOME"] = str(xdg_data)
        run_env["XDG_CONFIG_HOME"] = str(xdg_config)
        run_env["XDG_CACHE_HOME"] = str(xdg_cache)
        run_env["TINYASR_SMOKE_DIR"] = str(staged_fixtures)
        run_env.pop("LD_LIBRARY_PATH", None)
        subprocess.run(
            ["timeout", "180s", "xvfb-run", "-a", str(moved_bundle / "consumer")],
            check=True,
            cwd=working_directory,
            env=run_env,
            timeout=190,
        )

        bundled_library = moved_bundle / bundled_artifacts[0].relative_to(bundle)
        bundled_library_bytes = bundled_library.read_bytes()
        bundled_library_mode = bundled_library.stat().st_mode
        bundled_library_parent = bundled_library.parent
        bundled_library_parent_mode = bundled_library_parent.stat().st_mode
        try:
            bundled_library_parent.chmod(bundled_library_parent_mode | 0o300)
            bundled_library.chmod(bundled_library_mode | 0o200)
            bundled_library.unlink()
            missing_library_run = subprocess.run(
                ["timeout", "180s", "xvfb-run", "-a", str(moved_bundle / "consumer")],
                check=False,
                capture_output=True,
                text=True,
                cwd=working_directory,
                env=run_env,
                timeout=190,
            )
            missing_library_diagnostic = (
                missing_library_run.stdout + "\n" + missing_library_run.stderr
            )
            if (
                missing_library_run.returncode == 0
                or "failed (runtimeUnavailable)" not in missing_library_diagnostic
            ):
                raise RuntimeError(
                    "The moved consumer did not report a clear runtimeUnavailable "
                    "failure when its bundled Linux library was absent.\n"
                    + missing_library_diagnostic[-3000:]
                )
            print("Missing bundled library rejection passed.", flush=True)
        finally:
            bundled_library.write_bytes(bundled_library_bytes)
            bundled_library.chmod(bundled_library_mode)
            bundled_library_parent.chmod(bundled_library_parent_mode)

        _check_candidate_rejections(flutter, consumer_env, consumer)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
