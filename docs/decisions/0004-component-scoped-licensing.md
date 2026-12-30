# ADR 0004: Component-scoped licensing and source delivery

- **Status:** accepted by the maintainer on 2026-12-29; distribution remains gated.
- **Decision:** apply MIT only to original project material for which the project has the necessary rights. Preserve GPL-3.0-or-later and applicable additional permissions for TinyASR-derived bindings, patches, native/Wasm artifacts, and TinyASR model artifacts. Preserve other third-party terms. The package or combined TinyASR-based work is not MIT-only.
- **Scope:** Issue #54, `LICENSE-001`, `BUILD-001`, `DOC-001`, and `RELEASE-001`.

The root MIT grant uses the project name `flutter_tinyasr contributors`; it does
not invent an individual legal name or claim rights in third-party material.
Generated bindings retain copied upstream header comments and are treated
conservatively as GPL. The Flutter example scaffolding retains Flutter's
BSD-3-Clause notice. The dependency inventory is tied to the current lockfile.

TinyASR added its App Store permission in commit
[`8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0`](https://github.com/dkaraush/tinyasr/commit/8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0),
whose parent is the engine revision pinned by the project. The same exact text
and GPL license are present at the pinned TelegramMessenger model-repository
revision. The permission is included unmodified and is not represented as a
standard SPDX exception or general proprietary-use permission.

The tracked Web runtime has a versioned source bundle containing the complete
TinyASR runtime and Web build source needed for that artifact, the local patch,
the lock, build recipe, and license notices. It excludes model weights,
training data and unrelated upstream tools. The package inventory binds its
hash to the Wasm hash. The macOS, Linux and Windows candidate recipes emit a
target-specific source ZIP beside each ignored local library. Native release
artifacts and consuming applications still require the exact target bundle and
complete matching source in release payloads under Issues #30 and #6. No
publication or release permission is implied.

The pinned model repository records checkpoint and artifact hashes. The exact
Silero VAD upstream source revision is not recorded, so that model's MIT
attribution is not treated as complete provenance. TinyLID/TinyPar checkpoint
and attribution details must remain tied to their exact model files and
available records. These are explicit release gates, not grounds for changing
the approved model/API/runtime architecture.
