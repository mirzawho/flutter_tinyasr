#!/usr/bin/env python3
"""Build and optionally run a clean Flutter Web consumer of this package."""

from __future__ import annotations

import argparse
import hashlib
import http.server
import io
import json
import math
import os
import platform
import pathlib
import shutil
import socketserver
import struct
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import zipfile


ROOT = pathlib.Path(__file__).resolve().parents[1]
SMOKE = ROOT / "integration_test/web/runtime_smoke.dart"
BENCHMARK = ROOT / "integration_test/web/benchmark_smoke.dart"
FAULT_WORKER = ROOT / "integration_test/web/fault_worker.js"
CONSUMER_LOCK = ROOT / "scripts/fixtures/web_consumer/pubspec.lock"
EXPECTED_FIXTURES = {
    "recognizer.tzf": "35464d05b0f542c898a1194fb7d5abcb99f2743760abcf4dc48934e08a0583c8",
    "silero_vad.onnx": "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",
    "tinypar.tpar": "0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9",
    "fleurs_en_test_3529855487992513201.wav": "b15246f0a22a7de701f6a6abd331edc7817ddd8795f3911af5e1c1d51cc77784",
    "fleurs_fa_test.wav": "392a5bb8819cdc1c056ccd2e5d7edf19acdb6092fc6e2cd0a48b0843c21a619d",
}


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


def host_cpu_model() -> str | None:
    if sys.platform == "darwin":
        try:
            value = subprocess.check_output(
                ["sysctl", "-n", "machdep.cpu.brand_string"],
                text=True,
                timeout=5,
            ).strip()
            return value or None
        except (OSError, subprocess.SubprocessError):
            return None
    return platform.processor() or None


def run(
    command: list[str],
    cwd: pathlib.Path | None = None,
    env: dict[str, str] | None = None,
) -> None:
    print("$ " + " ".join(command), flush=True)
    subprocess.run(command, cwd=cwd, env=env, check=True)


def remove_temporary_tree(path: pathlib.Path) -> None:
    for attempt in range(20):
        try:
            shutil.rmtree(path)
            return
        except FileNotFoundError:
            return
        except OSError:
            if attempt == 19:
                raise
            time.sleep(0.1)


def export_candidate_package(target: pathlib.Path) -> None:
    # Export exactly the Git index. Dependency resolution may generate local
    # files, but those must not change the package under test.
    tree = subprocess.check_output(["git", "write-tree"], cwd=ROOT, text=True).strip()
    archive = subprocess.run(
        ["git", "archive", "--format=tar", tree],
        cwd=ROOT,
        check=True,
        stdout=subprocess.PIPE,
    )
    with tarfile.open(fileobj=io.BytesIO(archive.stdout), mode="r:") as bundle:
        root = target.resolve()
        members = bundle.getmembers()
        for member in members:
            path = pathlib.PurePosixPath(member.name)
            destination = (root / pathlib.Path(*path.parts)).resolve()
            if (
                path.is_absolute()
                or ".." in path.parts
                or member.issym()
                or member.islnk()
                or (destination != root and root not in destination.parents)
            ):
                raise RuntimeError(f"unsafe file in candidate package archive: {member.name}")
        bundle.extractall(root, members=members)
    run(["python3", "scripts/check_web_assets.py"], cwd=target)


def prepare_consumer(
    consumer: pathlib.Path,
    package: pathlib.Path,
    *,
    flutter: str,
    env: dict[str, str],
    entry_point: pathlib.Path = SMOKE,
) -> None:
    run(
        [
            flutter,
            "create",
            "--template=app",
            "--platforms=web",
            "--no-pub",
            str(consumer),
        ],
        env=env,
    )
    pubspec = consumer / "pubspec.yaml"
    text = pubspec.read_text(encoding="utf-8")
    marker = "dependencies:\n  flutter:\n    sdk: flutter\n"
    replacement = (
        marker
        + "  cross_file: 0.4.1\n"
        + "  flutter_tinyasr:\n"
        + f"    path: {package}\n"
    )
    if marker not in text:
        raise RuntimeError("could not add the SDK path dependency to the clean consumer")
    pubspec.write_text(text.replace(marker, replacement, 1), encoding="utf-8")
    lock_text = CONSUMER_LOCK.read_text(encoding="utf-8")
    if "path: ../package\n      relative: true" not in lock_text:
        raise RuntimeError("pinned Web consumer lock does not bind the sibling package path")
    shutil.copyfile(CONSUMER_LOCK, consumer / "pubspec.lock")
    (consumer / "lib/main.dart").write_bytes(entry_point.read_bytes())
    smoke_assets = consumer / "web/tinyasr-smoke"
    smoke_assets.mkdir(parents=True)
    (smoke_assets / "fault_worker.js").write_bytes(FAULT_WORKER.read_bytes())


def wav_to_pcm_f32le(path: pathlib.Path) -> bytes:
    """Convert pinned mono 16 kHz PCM16/float32 WAV fixtures to raw float32."""
    contents = path.read_bytes()
    if len(contents) < 12 or contents[:4] != b"RIFF" or contents[8:12] != b"WAVE":
        raise ValueError("smoke WAV fixture must be a RIFF/WAVE file")
    riff_end = struct.unpack_from("<I", contents, 4)[0] + 8
    if riff_end != len(contents):
        raise ValueError("smoke WAV fixture has an invalid RIFF size")

    format_fields: tuple[int, int, int, int, int, int] | None = None
    audio: bytes | None = None
    offset = 12
    while offset + 8 <= riff_end:
        chunk_id = contents[offset : offset + 4]
        chunk_size = struct.unpack_from("<I", contents, offset + 4)[0]
        chunk_start = offset + 8
        chunk_end = chunk_start + chunk_size
        if chunk_end > riff_end:
            raise ValueError("smoke WAV fixture contains a truncated chunk")
        if chunk_id == b"fmt ":
            if format_fields is not None or chunk_size < 16:
                raise ValueError("smoke WAV fixture has an invalid format chunk")
            format_fields = struct.unpack_from("<HHIIHH", contents, chunk_start)
        elif chunk_id == b"data":
            if audio is not None:
                raise ValueError("smoke WAV fixture has multiple audio chunks")
            audio = contents[chunk_start:chunk_end]
        offset = chunk_end + (chunk_size & 1)
    if offset != riff_end or format_fields is None or audio is None:
        raise ValueError("smoke WAV fixture is missing a complete format or audio chunk")

    audio_format, channels, sample_rate, byte_rate, block_align, bits = format_fields
    if channels != 1 or sample_rate != 16000:
        raise ValueError("smoke WAV fixture must be mono 16 kHz audio")
    if block_align != channels * bits // 8 or byte_rate != sample_rate * block_align:
        raise ValueError("smoke WAV fixture has inconsistent frame metadata")
    if audio_format == 1 and bits == 16:
        if len(audio) % 2:
            raise ValueError("PCM16 smoke WAV fixture has a partial sample")
        samples = struct.unpack(f"<{len(audio) // 2}h", audio)
        return struct.pack(f"<{len(samples)}f", *(sample / 32768.0 for sample in samples))
    if audio_format == 3 and bits == 32:
        if len(audio) % 4:
            raise ValueError("float32 smoke WAV fixture has a partial sample")
        if any(not math.isfinite(sample[0]) for sample in struct.iter_unpack("<f", audio)):
            raise ValueError("float32 smoke WAV fixture contains a non-finite sample")
        return audio
    raise ValueError("smoke WAV fixture must use PCM16 or IEEE float32 samples")


def provision_fixtures(
    consumer: pathlib.Path,
    fixture_dir: pathlib.Path,
) -> None:
    for name, expected in EXPECTED_FIXTURES.items():
        source = fixture_dir / name
        if not source.is_file():
            raise RuntimeError(f"missing locally provisioned smoke input: {source}")
        if hashlib.sha256(source.read_bytes()).hexdigest() != expected:
            raise RuntimeError(f"smoke input checksum mismatch: {source}")
        shutil.copyfile(source, consumer / "web/tinyasr-smoke" / name)

    audio_root = ROOT / "test/fixtures/audio"
    audio_manifest = json.loads(
        (audio_root / "manifest.json").read_text(encoding="utf-8")
    )
    for fixture in audio_manifest["fixtures"] + audio_manifest["rejectionFixtures"]:
        source = audio_root / fixture["file"]
        if not source.is_file():
            raise RuntimeError(f"missing checked-in browser audio fixture: {source}")
        data = source.read_bytes()
        if (
            len(data) != fixture["bytes"]
            or hashlib.sha256(data).hexdigest() != fixture["sha256"]
        ):
            raise RuntimeError(f"browser audio fixture differs from its manifest: {source}")
        shutil.copyfile(source, consumer / "web/tinyasr-smoke" / source.name)

    pubspec = consumer / "pubspec.yaml"
    text = pubspec.read_text(encoding="utf-8")
    marker = "  uses-material-design: true\n"
    replacement = (
        marker
        + "  assets:\n"
        + "    - web/tinyasr-smoke/recognizer.tzf\n"
        + "    - web/tinyasr-smoke/silero_vad.onnx\n"
    )
    if marker not in text:
        raise RuntimeError("could not package explicit local model fixtures in the clean consumer")
    pubspec.write_text(text.replace(marker, replacement, 1), encoding="utf-8")

    for wav_name, pcm_name in (
        ("fleurs_en_test_3529855487992513201.wav", "fleurs_en_f32le.pcm"),
        ("fleurs_fa_test.wav", "fleurs_fa_f32le.pcm"),
    ):
        wav_path = consumer / "web/tinyasr-smoke" / wav_name
        pcm_bytes = wav_to_pcm_f32le(wav_path)
        (consumer / "web/tinyasr-smoke" / pcm_name).write_bytes(pcm_bytes)


def verify_served_fixtures(served: pathlib.Path, base: str) -> None:
    audio_root = ROOT / "test/fixtures/audio"
    audio_manifest = json.loads(
        (audio_root / "manifest.json").read_text(encoding="utf-8")
    )
    expected_names = set(EXPECTED_FIXTURES)
    expected_names.add("fault_worker.js")
    expected_names.update(
        fixture["file"]
        for fixture in audio_manifest["fixtures"] + audio_manifest["rejectionFixtures"]
    )
    expected_names.update(("fleurs_en_f32le.pcm", "fleurs_fa_f32le.pcm"))
    root = served if base == "/" else served / base.strip("/")
    fixture_root = root / "tinyasr-smoke"
    missing = sorted(name for name in expected_names if not (fixture_root / name).is_file())
    if missing:
        raise RuntimeError(
            "clean-consumer build omitted provisioned browser fixture(s): "
            + ", ".join(missing)
        )


def build_and_check(
    consumer: pathlib.Path,
    served: pathlib.Path,
    base: str,
    backend: str,
    wasm: bool,
    *,
    flutter: str,
    env: dict[str, str],
    sdk_commit: str,
    flutter_info: dict[str, object],
) -> None:
    command = [
        flutter,
        "build",
        "web",
        "--release",
        "--base-href",
        base,
        "--no-web-resources-cdn",
    ]
    if wasm:
        command.append("--wasm")
    command.extend(
        [
            "--target=lib/main.dart",
            f"--dart-define=WEB_SMOKE_BACKEND={backend}",
            f"--dart-define=WEB_BENCHMARK_SDK_COMMIT={sdk_commit}",
            f"--dart-define=WEB_BENCHMARK_FLUTTER_VERSION={flutter_info.get('frameworkVersion', 'unknown')}",
            f"--dart-define=WEB_BENCHMARK_DART_VERSION={flutter_info.get('dartSdkVersion', 'unknown')}",
            f"--dart-define=WEB_BENCHMARK_FLUTTER_REVISION={flutter_info.get('frameworkRevision', 'unknown')}",
            "--pwa-strategy=none",
        ]
    )
    run(command, cwd=consumer, env=env)
    output = consumer / "build/web"
    package_root = output / "assets/packages/flutter_tinyasr"
    package_assets = package_root / "web"
    for relative in (
        "runtime/assets.json",
        "runtime/tinyasr.wasm",
        "runtime/TINYASR-LICENSE.txt",
        "runtime/NOTICE.md",
        "runtime/tinyasr-corresponding-source.zip",
        "workers/tinyasr_worker.js",
    ):
        if not (package_assets / relative).is_file():
            raise RuntimeError(f"clean consumer build omitted package asset: {relative}")
    package_notices = (
        "LICENSE",
        "LICENSING.md",
        "THIRD_PARTY_NOTICES.md",
        "LICENSES/GPL-3.0-or-later.txt",
        "LICENSES/MPL-2.0.txt",
        "LICENSES/TinyASR-App-Store-Exception.md",
        "LICENSES/SILERO-VAD-MIT.txt",
        "LICENSES/FLUTTER-BSD-3-CLAUSE.txt",
        "docs/licensing/pub-dependencies.json",
        "native/upstream/README.md",
        "native/upstream/NOTICE.md",
        "native/upstream/tinyasr.lock.json",
        "native/upstream/rust-dependencies.json",
        "native/upstream/patches/0001-mmla-output-offset-debug-underflow.patch",
        "native/upstream/patches/0002-compressed-audio-decoder.patch",
        "scripts/apply_upstream_patches.py",
        "scripts/check_upstream_lock.py",
        "scripts/build_web_candidate.sh",
        "scripts/package_tinyasr_corresponding_source.py",
    )
    for relative in package_notices:
        if not (package_root / relative).is_file():
            raise RuntimeError(f"clean consumer build omitted license/source notice: {relative}")
    manifest = json.loads((package_assets / "runtime/assets.json").read_text(encoding="utf-8"))
    source_bundle = package_assets / "runtime/tinyasr-corresponding-source.zip"
    if hashlib.sha256(source_bundle.read_bytes()).hexdigest() != manifest["correspondingSource"]["sha256"]:
        raise RuntimeError("clean consumer source bundle SHA-256 differs from its package manifest")
    with zipfile.ZipFile(source_bundle) as bundle:
        source_manifest = json.loads(bundle.read("source-manifest.json"))
    if source_manifest["artifact"]["sha256"] != manifest["wasm"]["sha256"]:
        raise RuntimeError("clean consumer source bundle is not bound to its Web runtime")
    if not (output / "canvaskit").is_dir():
        raise RuntimeError("clean consumer build omitted its local Flutter renderer assets")
    # Keep one served copy at a time. The package includes large model fixtures
    # and corresponding source, so retaining every backend/base build can
    # exhaust a developer or hosted runner's temporary volume.
    if served.exists():
        remove_temporary_tree(served)
    target = served if base == "/" else served / base.strip("/")
    target.mkdir(parents=True, exist_ok=True)
    shutil.copytree(output, target, dirs_exist_ok=True)


class WebHandler(http.server.SimpleHTTPRequestHandler):
    requests: list[str] = []
    not_found: list[str] = []
    asset_base = "/"

    def copyfile(self, source, outputfile) -> None:
        try:
            super().copyfile(source, outputfile)
        except (BrokenPipeError, ConnectionResetError):
            # Browsers may cancel a large asset request after the smoke page
            # closes after recording its result. That is not a test failure.
            pass

    def guess_type(self, path: str) -> str:
        if self.path.split("?", 1)[0].endswith("wrong-mime.wasm"):
            return "text/html"
        if path.endswith(".wasm"):
            return "application/wasm"
        return super().guess_type(path)

    def translate_path(self, path: str) -> str:
        if path.split("?", 1)[0].endswith("wrong-mime.wasm"):
            path = (
                self.asset_base
                + "assets/packages/flutter_tinyasr/web/runtime/tinyasr.wasm"
            )
        return super().translate_path(path)

    def end_headers(self) -> None:
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; "
            "worker-src 'self'; connect-src 'self' blob:; object-src 'none'; base-uri 'self'",
        )
        super().end_headers()

    def send_error(self, code: int, message: str | None = None, explain: str | None = None) -> None:
        if code == 404:
            self.not_found.append(self.path.split("?", 1)[0])
        super().send_error(code, message, explain)

    def log_message(self, format: str, *args: object) -> None:
        self.requests.append(self.path.split("?", 1)[0])


def run_browser_smoke(
    served: pathlib.Path,
    backend: str,
    base: str,
    port: int,
    *,
    env: dict[str, str],
    node: str,
) -> dict[str, object]:
    chrome = os.environ.get("CHROME_BIN") or shutil.which(
        "google-chrome", path=env.get("PATH")
    )
    if chrome is None:
        mac_chrome = pathlib.Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        if mac_chrome.is_file():
            chrome = str(mac_chrome)
    if chrome is None:
        raise RuntimeError("Google Chrome not found; set CHROME_BIN to its executable")
    handler = lambda *args, **kwargs: WebHandler(*args, directory=str(served), **kwargs)
    WebHandler.asset_base = base
    with socketserver.ThreadingTCPServer(("127.0.0.1", port), handler) as server:
        server.daemon_threads = True
        server_thread = threading.Thread(target=server.serve_forever, daemon=True)
        server_thread.start()
        profile = pathlib.Path(tempfile.mkdtemp(prefix="tinyasr-chrome-"))
        chrome_log = profile / "chrome.log"
        process: subprocess.Popen[bytes] | None = None
        try:
            page = f"http://127.0.0.1:{port}{base}"
            chrome_version = subprocess.check_output(
                [chrome, "--version"], text=True, env=env
            ).strip()
            print(f"Browser: {chrome_version}")
            print(
                f"Dart backend={backend}; base={base}; CSP=self plus blob object URLs",
                flush=True,
            )
            with chrome_log.open("wb") as log:
                process = subprocess.Popen(
                    [
                        chrome,
                        "--headless",
                        "--no-sandbox",
                        "--disable-gpu",
                        "--disable-dev-shm-usage",
                        "--disable-popup-blocking",
                        "--remote-debugging-port=0",
                        "--remote-allow-origins=*",
                        f"--user-data-dir={profile}",
                        page,
                    ],
                    stdout=log,
                    stderr=subprocess.STDOUT,
                    env=env,
                )
                try:
                    result = subprocess.run(
                        [node, str(ROOT / "scripts/wait_for_web_smoke.mjs"), str(profile), backend],
                        env=env,
                        check=True,
                        text=True,
                        stdout=subprocess.PIPE,
                        stderr=subprocess.STDOUT,
                    )
                    evidence = json.loads(result.stdout)
                    evidence["http404Requests"] = sorted(set(WebHandler.not_found))
                    print(json.dumps(evidence, indent=2), flush=True)
                except subprocess.CalledProcessError as error:
                    if isinstance(error.stdout, str):
                        print(error.stdout, end="", flush=True)
                    if chrome_log.is_file():
                        print(chrome_log.read_text(encoding="utf-8", errors="replace"), flush=True)
                    raise
                except subprocess.TimeoutExpired:
                    if chrome_log.is_file():
                        print(chrome_log.read_text(encoding="utf-8", errors="replace"), flush=True)
                    raise
        finally:
            try:
                if process is not None and process.poll() is None:
                    try:
                        process.terminate()
                    except ProcessLookupError:
                        pass
                try:
                    if process is not None:
                        process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    try:
                        process.kill()
                    except ProcessLookupError:
                        pass
                    process.wait(timeout=10)
            finally:
                remove_temporary_tree(profile)
                server.shutdown()
                server_thread.join(timeout=5)

    expected_worker = f"{base}assets/packages/flutter_tinyasr/web/workers/tinyasr_worker.js"
    expected_wasm = f"{base}assets/packages/flutter_tinyasr/web/runtime/tinyasr.wasm"
    if expected_worker not in WebHandler.requests or expected_wasm not in WebHandler.requests:
        raise RuntimeError("browser did not load both packaged runtime assets under the application base")
    expected_negative_404s = {
        f"{base}tinyasr-smoke/missing_worker.js",
        f"{base}tinyasr-smoke/missing.wasm",
    }
    unexpected_fixture_404s = [
        path
        for path in WebHandler.not_found
        if (
            path.startswith(f"{base}tinyasr-smoke/")
            and path not in expected_negative_404s
        )
        or path.startswith(f"{base}assets/packages/flutter_tinyasr/")
    ]
    if unexpected_fixture_404s:
        raise RuntimeError(
            "browser requested missing provisioned smoke fixture(s): "
            + ", ".join(sorted(set(unexpected_fixture_404s)))
        )
    return evidence


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true", help="build all consumer/backend/base combinations without browser fixtures")
    parser.add_argument("--fixture-dir", default=os.environ.get("TINYASR_WEB_SMOKE_FIXTURE_DIR", "/private/tmp/flutter_tinyasr_native_smoke"))
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument(
        "--benchmark-output",
        type=pathlib.Path,
        help="run release-mode JavaScript and Dart-Wasm inference benchmarks and save raw results",
    )
    parser.add_argument(
        "--benchmark-build-only",
        action="store_true",
        help="compile the browser benchmark entry point for JavaScript and Dart-Wasm without running fixtures",
    )
    args = parser.parse_args()
    if args.benchmark_output is not None and args.build_only:
        parser.error("--benchmark-output cannot be combined with --build-only")
    if args.benchmark_output is not None and args.benchmark_build_only:
        parser.error("--benchmark-output cannot be combined with --benchmark-build-only")
    benchmark_mode = args.benchmark_output is not None or args.benchmark_build_only

    flutter = shutil.which("flutter")
    if flutter is None:
        parser.error("Flutter executable not found")
    node = shutil.which("node")
    if node is None:
        parser.error("Node.js is required for the browser DevTools observer")
    consumer_env = os.environ.copy()
    consumer_env["PATH"] = _without_rust_tools(consumer_env.get("PATH", ""))
    if shutil.which("cargo", path=consumer_env["PATH"]):
        parser.error("Cargo must be absent from the clean Web consumer PATH")
    print("Web consumer Cargo lookup: unavailable (not in PATH)", flush=True)

    sdk_commit = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True
    ).strip()
    flutter_info = json.loads(
        subprocess.check_output([flutter, "--version", "--machine"], text=True, env=consumer_env)
    )
    if args.benchmark_output is not None:
        dirty = subprocess.check_output(
            ["git", "status", "--porcelain"], cwd=ROOT, text=True
        ).strip()
        if dirty:
            parser.error("browser benchmark reports require a clean checkout at the recorded SDK commit")

    with tempfile.TemporaryDirectory(prefix="flutter_tinyasr_web_consumer_") as temporary:
        temp = pathlib.Path(temporary)
        package = temp / "package"
        consumer = temp / "consumer"
        served = temp / "served"
        package.mkdir()
        export_candidate_package(package)
        prepare_consumer(
            consumer,
            package,
            flutter=flutter,
            env=consumer_env,
            entry_point=BENCHMARK if benchmark_mode else SMOKE,
        )
        if not args.build_only and not args.benchmark_build_only:
            provision_fixtures(consumer, pathlib.Path(args.fixture_dir))
        run(
            [flutter, "pub", "get", "--enforce-lockfile"],
            cwd=consumer,
            env=consumer_env,
        )

        combinations = [
            ("JavaScript", False, "/"),
            ("Dart-Wasm", True, "/"),
            ("JavaScript", False, "/nested/"),
            ("Dart-Wasm", True, "/nested/"),
        ]
        if benchmark_mode:
            combinations = [
                ("JavaScript", False, "/"),
                ("Dart-Wasm", True, "/"),
            ]
        benchmark_results: list[dict[str, object]] = []
        for index, (backend, wasm, base) in enumerate(combinations):
            build_and_check(
                consumer,
                served,
                base,
                backend,
                wasm,
                flutter=flutter,
                env=consumer_env,
                sdk_commit=sdk_commit,
                flutter_info=flutter_info,
            )
            if not args.build_only and not args.benchmark_build_only:
                WebHandler.requests = []
                WebHandler.not_found = []
                verify_served_fixtures(served, base)
                evidence = run_browser_smoke(
                    served,
                    backend,
                    base,
                    args.port + index,
                    env=consumer_env,
                    node=node,
                )
                if args.benchmark_output is not None:
                    report = evidence.get("benchmark")
                    if not isinstance(report, dict):
                        raise RuntimeError(f"{backend} browser run did not return benchmark data")
                    report["harness"] = {
                        "http404Requests": evidence.get("http404Requests", [])
                    }
                    benchmark_results.append(report)
    if args.benchmark_output is not None:
        output = args.benchmark_output.resolve()
        if output.exists():
            raise FileExistsError(f"refusing to overwrite browser benchmark report: {output}")
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "sdkCommit": sdk_commit,
                    "host": {
                        "platform": platform.platform(),
                        "architecture": platform.machine(),
                        "cpuModel": host_cpu_model(),
                    },
                    "runs": benchmark_results,
                },
                indent=2,
                sort_keys=True,
            )
            + "\n",
            encoding="utf-8",
        )
        print(f"Browser benchmark results saved to {output}")
    print("Clean Web consumer package asset validation passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
