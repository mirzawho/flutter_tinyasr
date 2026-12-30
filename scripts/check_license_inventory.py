#!/usr/bin/env python3
"""Check the component-license texts and resolved Dart package inventory."""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import shutil
import sys


ROOT = pathlib.Path(__file__).resolve().parents[1]
EXPECTED_EXCEPTION_SHA256 = "3018cba111b1bd70c66dfa469e304a77dc62b56abc81ec27ad9ef0f64eeb4d19"
ALLOWED_LICENSE_IDS = {"Apache-2.0", "BSD-3-Clause", "MIT"}
REQUIRED_ASSETS = {
    "LICENSE",
    "LICENSING.md",
    "THIRD_PARTY_NOTICES.md",
    "LICENSES/GPL-3.0-or-later.txt",
    "LICENSES/TinyASR-App-Store-Exception.md",
    "LICENSES/SILERO-VAD-MIT.txt",
    "LICENSES/FLUTTER-BSD-3-CLAUSE.txt",
    "native/upstream/NOTICE.md",
    "docs/licensing/pub-dependencies.json",
}


def sha256(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def _hosted_license_path(cache: pathlib.Path, name: str, version: str, license_file: str) -> pathlib.Path:
    return cache / "hosted/pub.dev" / f"{name}-{version}" / license_file


def verify_inventory(root: pathlib.Path, pub_deps: dict[str, object]) -> int:
    lock = json.loads((root / "native/upstream/tinyasr.lock.json").read_text(encoding="utf-8"))
    dependency_path = root / "docs/licensing/pub-dependencies.json"
    snapshot = json.loads(dependency_path.read_text(encoding="utf-8"))
    license_text = (root / "LICENSE").read_text(encoding="utf-8")
    require("MIT License" in license_text, "root LICENSE is not the MIT license")
    for marker in (
        "This MIT grant applies only to original flutter_tinyasr material",
        "Copyright (c) 2026 flutter_tinyasr contributors",
        "Permission is hereby granted, free of charge",
        "THE SOFTWARE IS PROVIDED \"AS IS\"",
    ):
        require(marker in license_text, f"root LICENSE is missing the MIT scope or text marker: {marker}")

    license_record = next(item for item in lock["sourceFiles"] if item["path"] == "LICENSE")
    for relative in ("LICENSES/GPL-3.0-or-later.txt", "web/runtime/TINYASR-LICENSE.txt"):
        path = root / relative
        require(path.is_file() and sha256(path) == license_record["sha256"], f"pinned TinyASR GPL text mismatch: {relative}")
    exception_path = root / "LICENSES/TinyASR-App-Store-Exception.md"
    require(sha256(exception_path) == EXPECTED_EXCEPTION_SHA256, "TinyASR App Store permission text differs from the audited upstream text")
    for relative in REQUIRED_ASSETS:
        require((root / relative).is_file(), f"required license/package asset is missing: {relative}")

    pubspec = (root / "pubspec.yaml").read_text(encoding="utf-8")
    for relative in REQUIRED_ASSETS:
        require(re.search(rf"^\s*-\s*{re.escape(relative)}\s*$", pubspec, re.MULTILINE) is not None, f"pubspec.yaml omits license asset: {relative}")
    registry = (root / "lib/src/licensing/license_registry.dart").read_text(encoding="utf-8")
    for relative in (
        "packages/flutter_tinyasr/LICENSES/GPL-3.0-or-later.txt",
        "packages/flutter_tinyasr/LICENSES/TinyASR-App-Store-Exception.md",
        "packages/flutter_tinyasr/LICENSES/SILERO-VAD-MIT.txt",
    ):
        require(relative in registry, f"Flutter LicenseRegistry omits third-party text: {relative}")
    require("registerFlutterTinyAsrLicenses();" in (root / "lib/src/flutter_asr.dart").read_text(encoding="utf-8"), "FlutterASR does not register bundled third-party license texts")

    package_records = snapshot["packages"]
    require(len({item["name"] for item in package_records}) == len(package_records), "dependency license snapshot contains duplicate package names")
    for item in package_records:
        require(item["licenseId"] in ALLOWED_LICENSE_IDS, f"dependency has an unreviewed license identifier: {item['name']} ({item['licenseId']})")
        require(re.fullmatch(r"[0-9a-f]{64}", item["licenseSha256"]) is not None, f"dependency license checksum is invalid: {item['name']}")
        require(item["licenseFile"] and item["version"], f"dependency license record is incomplete: {item['name']}")
    resolved = {
        (item["name"], item["version"])
        for item in pub_deps["packages"]
        if item["source"] != "root"
    }
    inventoried = {(item["name"], item["version"]) for item in package_records}
    require(resolved == inventoried, f"dependency license snapshot differs from dart pub deps: missing={sorted(resolved - inventoried)}, stale={sorted(inventoried - resolved)}")

    cache = pathlib.Path(__import__("os").environ.get("PUB_CACHE", pathlib.Path.home() / ".pub-cache"))
    flutter_root_value = __import__("os").environ.get("FLUTTER_ROOT")
    flutter = pathlib.Path(flutter_root_value).resolve() if flutter_root_value else None
    if flutter is None:
        executable = shutil.which("flutter")
        if executable:
            flutter = pathlib.Path(executable).resolve().parents[1]
    checked_archives = 0
    for item in package_records:
        if item["source"] == "pub.dev":
            path = _hosted_license_path(cache, item["name"], item["version"], item["licenseFile"])
        elif item["source"].startswith("Flutter SDK "):
            require(flutter is not None, "cannot locate Flutter SDK to verify its license snapshot")
            path = flutter / item["licenseFile"]
        else:
            raise ValueError(f"unsupported dependency source in license snapshot: {item['name']} ({item['source']})")
        require(path.is_file(), f"dependency license file is unavailable: {item['name']} at {path}")
        require(sha256(path) == item["licenseSha256"], f"dependency license checksum changed: {item['name']} {item['version']}")
        checked_archives += 1

    catalog = json.loads((root / "assets/model_catalog/v1.json").read_text(encoding="utf-8"))
    vad = catalog["artifacts"]["vad"]
    require(vad["licenseStatus"] == "upstream-attributed; exact upstream artifact revision unresolved", "VAD provenance uncertainty was changed without new evidence")
    require("not recorded" in vad["license"], "VAD metadata overstates exact source provenance")
    return checked_archives


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pub-deps-json", type=pathlib.Path, required=True)
    args = parser.parse_args()
    try:
        pub_deps = json.loads(args.pub_deps_json.read_text(encoding="utf-8"))
        count = verify_inventory(ROOT, pub_deps)
    except (OSError, KeyError, TypeError, ValueError, StopIteration, json.JSONDecodeError) as error:
        print(f"License inventory validation failed: {error}", file=sys.stderr)
        return 1
    print(f"License texts, package assets, {count} dependency license files and unresolved VAD provenance passed inventory checks.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
