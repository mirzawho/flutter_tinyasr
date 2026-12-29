#!/usr/bin/env python3
"""Build and execute a relocated Windows Flutter release consumer."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import pathlib
import shutil
import stat
import struct
import subprocess
import tempfile


ROOT = pathlib.Path(__file__).resolve().parents[1]
ARTIFACT = ROOT / "native/artifacts/windows-x64/tinyasr.dll"
CHECKSUM = ARTIFACT.with_suffix(ARTIFACT.suffix + ".sha256")
TARGET = ARTIFACT.with_suffix(ARTIFACT.suffix + ".target.json")


def _without_rust_tools(path: str) -> str:
    retained: list[str] = []
    for entry in path.split(os.pathsep):
        if not entry:
            continue
        directory = pathlib.Path(entry)
        if any(
            (directory / tool).is_file()
            for tool in ("cargo.exe", "rustc.exe", "rustup.exe")
        ):
            continue
        retained.append(entry)
    return os.pathsep.join(retained)


def _run_flutter(
    flutter: str,
    arguments: list[str],
    *,
    env: dict[str, str],
    cwd: pathlib.Path,
    capture_output: bool = False,
) -> subprocess.CompletedProcess[str]:
    command = subprocess.list2cmdline([flutter, *arguments])
    return subprocess.run(
        command,
        check=False,
        cwd=cwd,
        env=env,
        capture_output=capture_output,
        text=True,
        shell=True,
        timeout=600,
    )


def _expect_hook_failure(
    flutter: str,
    env: dict[str, str],
    consumer: pathlib.Path,
    expected_message: str,
) -> None:
    result = _run_flutter(
        flutter,
        ["build", "windows", "--release", "--verbose"],
        env=env,
        cwd=consumer,
        capture_output=True,
    )
    output = (result.stdout or "") + (result.stderr or "")
    if result.returncode == 0 or expected_message not in output:
        raise RuntimeError(
            "The Windows build hook did not reject an invalid candidate as "
            f"expected ({expected_message}).\n{output[-5000:]}"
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
            "candidate is missing at native/artifacts/windows-x64/tinyasr.dll",
        )

        ARTIFACT.write_bytes(artifact_bytes)
        corrupted = bytearray(artifact_bytes)
        corrupted[0] ^= 0x01
        ARTIFACT.write_bytes(corrupted)
        _expect_hook_failure(flutter, env, consumer, "failed its SHA-256 check")

        ARTIFACT.write_bytes(artifact_bytes)
        target_metadata = json.loads(target_bytes)
        pe_offset = struct.unpack_from("<I", artifact_bytes, 0x3C)[0]
        wrong_machine = bytearray(artifact_bytes)
        struct.pack_into("<H", wrong_machine, pe_offset + 4, 0x014C)
        ARTIFACT.write_bytes(wrong_machine)
        wrong_checksum = hashlib.sha256(wrong_machine).hexdigest()
        CHECKSUM.write_text(wrong_checksum + "\n", encoding="utf-8")
        target_metadata["sha256"] = wrong_checksum
        TARGET.write_text(json.dumps(target_metadata, indent=2) + "\n", encoding="utf-8")
        _expect_hook_failure(
            flutter,
            env,
            consumer,
            "not a 64-bit x86_64 PE DLL",
        )

        ARTIFACT.write_bytes(artifact_bytes)
        not_dll = bytearray(artifact_bytes)
        characteristics = struct.unpack_from("<H", not_dll, pe_offset + 22)[0]
        struct.pack_into("<H", not_dll, pe_offset + 22, characteristics & ~0x2000)
        ARTIFACT.write_bytes(not_dll)
        wrong_checksum = hashlib.sha256(not_dll).hexdigest()
        CHECKSUM.write_text(wrong_checksum + "\n", encoding="utf-8")
        target_metadata["sha256"] = wrong_checksum
        TARGET.write_text(json.dumps(target_metadata, indent=2) + "\n", encoding="utf-8")
        _expect_hook_failure(flutter, env, consumer, "is not a PE DLL")

        ARTIFACT.write_bytes(artifact_bytes)
        CHECKSUM.write_bytes(checksum_bytes)
        target_metadata = json.loads(target_bytes)
        target_metadata["target"] = "aarch64-pc-windows-msvc"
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


def _set_bundle_read_only(
    bundle: pathlib.Path,
    *,
    read_only: bool,
    denied_directories: list[pathlib.Path] | None = None,
    original_modes: dict[pathlib.Path, int] | None = None,
) -> tuple[list[pathlib.Path], dict[pathlib.Path, int]] | None:
    domain = os.environ.get("USERDOMAIN", "")
    account = f"{domain}\\{os.environ['USERNAME']}" if domain else os.environ["USERNAME"]
    if read_only:
        directories = [bundle, *(path for path in bundle.rglob("*") if path.is_dir())]
        denied: list[pathlib.Path] = []
        modes: dict[pathlib.Path, int] = {}
        try:
            for directory in directories:
                result = subprocess.run(
                    ["icacls", str(directory), "/deny", f"{account}:(W)"],
                    check=False,
                    capture_output=True,
                    text=True,
                )
                if result.returncode != 0:
                    raise RuntimeError(
                        "Could not deny writes to a release bundle directory.\n"
                        f"{directory}\n{result.stdout}\n{result.stderr}"
                    )
                denied.append(directory)
            for file in bundle.rglob("*"):
                if not file.is_file():
                    continue
                mode = stat.S_IMODE(file.stat().st_mode)
                modes[file] = mode
                file.chmod(mode & ~stat.S_IWUSR)
        except Exception:
            _set_bundle_read_only(
                bundle,
                read_only=False,
                denied_directories=denied,
                original_modes=modes,
            )
            raise
        return denied, modes

    for directory in reversed(denied_directories or []):
        result = subprocess.run(
            ["icacls", str(directory), "/remove:d", account],
            check=False,
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            raise RuntimeError(
                "Could not restore a release bundle directory ACL.\n"
                f"{directory}\n{result.stdout}\n{result.stderr}"
            )
    for file, mode in (original_modes or {}).items():
        try:
            file.chmod(mode)
        except FileNotFoundError:
            pass
    return None


def _assert_bundle_read_only(bundle: pathlib.Path) -> None:
    directories = [bundle, *(path for path in bundle.rglob("*") if path.is_dir())]
    for directory in directories:
        probe = directory / f".tinyasr-write-probe-{os.getpid()}"
        try:
            probe.write_bytes(b"the release bundle must remain read-only")
        except PermissionError:
            continue
        probe.unlink(missing_ok=True)
        raise RuntimeError(
            "The relocated Windows release bundle still accepts writes in "
            f"{directory.relative_to(bundle) or '.'}."
        )
    read_only_flag = getattr(stat, "FILE_ATTRIBUTE_READONLY", 0x1)
    writable_files = [
        str(file.relative_to(bundle))
        for file in bundle.rglob("*")
        if file.is_file() and not (file.stat().st_file_attributes & read_only_flag)
    ]
    if writable_files:
        raise RuntimeError(
            "Packaged Windows files are missing the read-only attribute: "
            + ", ".join(writable_files[:10])
        )


def _run_consumer(
    executable: pathlib.Path,
    *,
    env: dict[str, str],
    cwd: pathlib.Path,
    result_file: pathlib.Path,
    expect_missing_runtime: bool = False,
) -> None:
    result_file.unlink(missing_ok=True)
    run_env = env.copy()
    run_env["TINYASR_RESULT_FILE"] = str(result_file)
    if expect_missing_runtime:
        run_env["TINYASR_EXPECT_MISSING_RUNTIME"] = "1"
    else:
        run_env.pop("TINYASR_EXPECT_MISSING_RUNTIME", None)
    result = subprocess.run(
        [str(executable)],
        check=False,
        cwd=cwd,
        env=run_env,
        timeout=180,
    )
    content = result_file.read_text(encoding="utf-8").strip() if result_file.exists() else ""
    expected = "passed"
    if result.returncode != 0 or content != expected:
        raise RuntimeError(
            "The Windows release consumer failed "
            f"(exit {result.returncode}, result {content!r})."
        )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flutter", default="flutter")
    args = parser.parse_args()
    if os.name != "nt" or os.environ.get("PROCESSOR_ARCHITECTURE") != "AMD64":
        parser.error("The consumer proof requires native Windows x86_64.")
    flutter = shutil.which(args.flutter)
    if flutter is None:
        parser.error(f"Flutter executable not found: {args.flutter}")
    smoke_value = os.environ.get("TINYASR_SMOKE_DIR")
    if not smoke_value:
        parser.error("Set TINYASR_SMOKE_DIR to a provisioned native smoke fixture directory.")
    smoke_dir = pathlib.Path(smoke_value).resolve()
    fixtures = (
        "recognizer.tzf",
        "silero_vad.onnx",
        "fleurs_en_test_3529855487992513201.wav",
    )
    for fixture in fixtures:
        if not (smoke_dir / fixture).is_file():
            parser.error(f"Missing consumer smoke fixture: {smoke_dir / fixture}")
    if not ARTIFACT.is_file() or not CHECKSUM.is_file() or not TARGET.is_file():
        parser.error("Build and validate the Windows x86_64 candidate first.")
    expected = CHECKSUM.read_text(encoding="utf-8").strip()
    actual = hashlib.sha256(ARTIFACT.read_bytes()).hexdigest()
    if expected != actual:
        parser.error("The Windows candidate failed its SHA-256 check.")

    consumer_env = os.environ.copy()
    consumer_env["PATH"] = _without_rust_tools(consumer_env.get("PATH", ""))
    if shutil.which("cargo", path=consumer_env["PATH"]):
        parser.error("Cargo must be absent from the clean consumer PATH.")
    print("Consumer Cargo lookup: unavailable (not in PATH)", flush=True)

    with tempfile.TemporaryDirectory(prefix="flutter_tinyasr_windows_consumer_") as temp:
        temp_dir = pathlib.Path(temp)
        consumer_parent = temp_dir / "consumer project with spaces"
        consumer_parent.mkdir()
        consumer = consumer_parent / "consumer"
        staged_fixtures = temp_dir / "模型 files with spaces"
        staged_fixtures.mkdir(parents=True)
        asset_dir = consumer / "assets" / "smoke"
        asset_dir.mkdir(parents=True)
        for fixture in fixtures:
            shutil.copyfile(smoke_dir / fixture, staged_fixtures / fixture)
            if fixture in ("recognizer.tzf", "silero_vad.onnx"):
                shutil.copyfile(smoke_dir / fixture, asset_dir / fixture)

        result = _run_flutter(
            flutter,
            [
                "create",
                "--template=app",
                "--platforms=windows",
                "--no-pub",
                str(consumer),
            ],
            env=consumer_env,
            cwd=consumer_parent,
        )
        if result.returncode != 0:
            raise RuntimeError("Flutter could not create the clean Windows consumer.")

        pubspec = consumer / "pubspec.yaml"
        text = pubspec.read_text(encoding="utf-8")
        marker = "dependencies:\n  flutter:\n    sdk: flutter\n"
        replacement = (
            marker
            + "  flutter_tinyasr:\n"
            + f"    path: '{str(ROOT).replace(chr(92), '/')}'\n"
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
        (consumer / "lib/main.dart").write_text(
            (ROOT / "example/tool/windows_release_consumer.dart").read_text(
                encoding="utf-8"
            ),
            encoding="utf-8",
        )

        dependency_result = _run_flutter(
            flutter, ["pub", "get"], env=consumer_env, cwd=consumer
        )
        if dependency_result.returncode != 0:
            raise RuntimeError("The clean Windows consumer could not resolve dependencies.")
        build_result = _run_flutter(
            flutter,
            ["build", "windows", "--release"],
            env=consumer_env,
            cwd=consumer,
            capture_output=True,
        )
        if build_result.returncode != 0:
            output = (build_result.stdout or "") + (build_result.stderr or "")
            raise RuntimeError(
                "The clean Windows release consumer did not build.\n"
                + output[-5000:]
            )
        bundle = consumer / "build/windows/x64/runner/Release"
        executable = bundle / "consumer.exe"
        if not executable.is_file():
            raise RuntimeError("The clean Windows release consumer bundle was not produced.")
        bundled_artifacts = list(bundle.rglob("tinyasr.dll"))
        if len(bundled_artifacts) != 1:
            raise RuntimeError("The release bundle does not contain one TinyASR DLL.")
        if hashlib.sha256(bundled_artifacts[0].read_bytes()).hexdigest() != expected:
            raise RuntimeError("The release bundle contains a different TinyASR DLL.")

        moved_bundle = temp_dir / "移動した release app with spaces"
        shutil.move(str(bundle), str(moved_bundle))
        working_directory = temp_dir / "different working directory"
        working_directory.mkdir()
        run_env = consumer_env.copy()
        run_env["TINYASR_SMOKE_DIR"] = str(staged_fixtures)
        result_file = temp_dir / "consumer result.txt"

        _run_consumer(
            moved_bundle / "consumer.exe",
            env=run_env,
            cwd=working_directory,
            result_file=result_file,
        )
        print("Relocated Unicode and space path execution passed.", flush=True)

        read_only_state = _set_bundle_read_only(moved_bundle, read_only=True)
        try:
            _assert_bundle_read_only(moved_bundle)
            _run_consumer(
                moved_bundle / "consumer.exe",
                env=run_env,
                cwd=working_directory,
                result_file=result_file,
            )
        finally:
            _set_bundle_read_only(
                moved_bundle,
                read_only=False,
                denied_directories=(read_only_state or ([], {}))[0],
                original_modes=(read_only_state or ([], {}))[1],
            )

        bundled_library = moved_bundle / bundled_artifacts[0].relative_to(bundle)
        library_bytes = bundled_library.read_bytes()
        bundled_library.unlink()
        try:
            _run_consumer(
                moved_bundle / "consumer.exe",
                env=run_env,
                cwd=working_directory,
                result_file=result_file,
                expect_missing_runtime=True,
            )
        finally:
            bundled_library.write_bytes(library_bytes)
        print("Missing bundled library rejection passed.", flush=True)

        _check_candidate_rejections(flutter, consumer_env, consumer)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
