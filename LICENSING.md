# Licensing

The project uses component-scoped licensing. The root [LICENSE](LICENSE) is
the standard MIT license for original `flutter_tinyasr` material only, to the
extent its contributors have the rights to grant it. It does not change any
third-party terms. The bundled TinyASR runtime, generated bindings that carry
upstream header material, TinyASR patches, and TinyASR model artifacts retain
their GPL-3.0-or-later terms and applicable additional permissions. See the
[third-party inventory](THIRD_PARTY_NOTICES.md) and the complete license texts
under [`LICENSES/`](LICENSES/).

## What the license means for users

- MIT applies to project-original files. The SDK package, when conveyed with
  the TinyASR runtime, is not an MIT-only package. Where the package and runtime
  form a covered combined work, distribution must satisfy the GPL obligations
  for that work. Payment does not remove those obligations.
- Private execution and internal use are different from conveying copies to
  another party. A transcript is not automatically GPL solely because a GPL
  runtime produced it; its own content and other applicable rights still
  matter. Each distributor is responsible for its own distribution.
- The project does not grant a proprietary-use exception for the bundled
  TinyASR runtime. FFI, a dynamic library, a worker, Wasm, or an isolate is not
  a blanket licensing exception.
- TinyASR's App Store permission is the unmodified permission published by its
  copyright holders under GPLv3 section 7. It addresses conflicting platform
  terms or technical measures only, while requiring GPL compliance in other
  respects and imposing no extra restrictions beyond those the platform
  requires. It is not a general linking permission or a proprietary-use grant.
- The exact TinyASR source pin, local patch, build recipe, license, and source
  bundle for the tracked Web runtime are included in the package's
  `web/runtime/` assets. The full pinned upstream source is in the adjacent
  `tinyasr-corresponding-source.zip`; matching files and instructions are also
  available in the project source archive for the exact project commit. See
  [`web/runtime/NOTICE.md`](web/runtime/NOTICE.md).
- The macOS, Linux and Windows candidate build recipes write a matching
  `tinyasr-corresponding-source.zip` next to each native library. Those
  ignored local candidate outputs are not release packages; Issues #30 and #6
  must carry each target bundle and the complete consuming-application source
  into any release payload.
- Catalog models are explicit downloads from the pinned model repository, not
  package-bundled weights. Their source and license metadata is in
  [`assets/model_catalog/v1.json`](assets/model_catalog/v1.json) and
  [`docs/model-catalog.md`](docs/model-catalog.md). A model downloaded by an
  application remains subject to its own recorded terms. A custom BYOM license
  stays unknown unless the person supplying it provides and verifies that
  information.

## Flutter apps and license pages

The package declares its complete MIT, GPL, App Store exception, Silero VAD
license, notices, and source references as Flutter assets. A Flutter consumer
can use `showLicensePage` or read `LicenseRegistry.licenses`; the SDK registers
the TinyASR and Silero entries when `FlutterASR` is constructed. In a Web
build, these files are available under
`assets/packages/flutter_tinyasr/`. The source archive is included alongside
the runtime asset and its SHA-256 is checked by the Web inventory validator.

This information records sources and grants found during the repository
audit. It is not a legal opinion or a guarantee that every future target,
model, dependency, application, or distribution channel is cleared.
