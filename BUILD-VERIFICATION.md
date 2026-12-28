# v0.2.0 build verification (2026-12-27)
- Flutter 3.50.4 / Dart 3.14.4, JDK 21, Android SDK 36, NDK 28.2.13676358.
- UI widget tests: 7 passed. Discovery/pairing, Unicode text, touch/swipe/long press, 390×844 and 360×740 viewport, composing IME, RTI-submit dispatch and next-field reset, saved-device UI, theme switch, media toolbar and app icons/launch.
- Protocol JVM tests: 99 passed, 0 failed/errors/skipped; includes RTI newline and field-session revision tests, pairing, crypto and protocol vectors.
- Release build succeeded: flutter build apk --release --target-platform android-arm64 --no-pub.
- Deliverable APK: LAN-Remote-v0.2.0-arm64.apk (20,125,946 bytes), SHA-256 6ba3239580c01e1d79a435fc90ab8a7c8992cc5eba105a476056907e842825f9.
- APK verified: signature v2, ZIP integrity, 16K native library alignment, package cn.leo.lanremote, versionCode 2, versionName 0.2.0; min SDK 26, target SDK 36; only arm64-v8a native binaries. Non-arm64 datastore-only libraries removed from the built APK and package re-signed with the same test certificate; all retained non-signature APK entries byte-identical.
- Test certificate SHA-256: 8e91068255ce8c44e3c12a54d8f69a8b8e43bf9c419f65b55b57a82ab1cade8d. Retain the same private test signing keystore for future updates; not included in source.
- Real Apple TV testing: v0.1.0 passed household user trial. v0.2.0 changes still require household verification.
- Android emulator: prior software-emulator attempt could not confirm boot; cloud lacks KVM acceleration. UI tests simulate native events, not a fully running Android VM.

# v0.3.0 development checkpoint (2026-12-28, before release tag)
- Flutter 3.50.4 / Dart 3.14.4: 20 widget and unit tests passed (7 existing, 13 update checks and UI tests).
- Flutter analyze: no error/warning; 3 Material umbrella-import deprecation infos. Do not mix migration into this release.
- Workflow lint and shell syntax checks pass; 4 Python release-metadata tests pass.
- Main CI run [52209972319](https://github.com/Gitleonan/lan-remote/actions/runs/52209972319) succeeded: release metadata tests, Flutter analysis/tests, Kotlin protocol tests, ARM64 DEV APK build, archive/alignment/package/version/signature verification and artifact upload. This run used a temporary DEV signing identity; only the stable tag pipeline verifies the original signing certificate.
- Update endpoint validation is exercised against synthetic Release/manifest responses. No real Apple TV or install-over-existing-version test has been confirmed for this checkpoint.
- The approved Frost launcher artwork is an editable SVG. Android uses matching native vector foreground and background layers, with square and circular adaptive masks; no raster launcher assets. The latest icon commit requires its own successful CI run before tagging.
