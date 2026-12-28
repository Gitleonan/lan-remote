#!/usr/bin/env bash
# Use the same toolchain in CI as the known-good v0.2.0 build.
set -euo pipefail

: "${RUNNER_TEMP:?This script is intended for a GitHub Actions runner}"
: "${GITHUB_PATH:?GitHub Actions PATH output is required}"
: "${GITHUB_ENV:?GitHub Actions environment output is required}"

flutter_version=3.50.4
flutter_revision=fd84ba6db81a704a5cc59ea539c3ecc244c930b3
flutter_root="$RUNNER_TEMP/flutter-$flutter_version"
android_sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
test -n "$android_sdk" || { echo "::error::Android SDK is not installed on this runner"; exit 1; }

# Pin the official stable Flutter source revision and download only Android engine artifacts.
git clone --quiet --depth 1 --branch "$flutter_version" https://github.com/flutter/flutter.git "$flutter_root"
test "$(git -C "$flutter_root" rev-parse HEAD)" = "$flutter_revision"
export PATH="$flutter_root/bin:$PATH"
export ANDROID_HOME="$android_sdk"
export ANDROID_SDK_ROOT="$android_sdk"
export FLUTTER_ROOT="$flutter_root"
flutter --disable-analytics
flutter --version

sdkmanager="$(command -v sdkmanager || true)"
if [[ -z "$sdkmanager" ]]; then
  sdkmanager="$android_sdk/cmdline-tools/latest/bin/sdkmanager"
fi
test -x "$sdkmanager" || { echo "::error::sdkmanager not found"; exit 1; }
# yes may exit with SIGPIPE once sdkmanager has accepted all licenses.
(set +o pipefail; yes | "$sdkmanager" --licenses >/dev/null)
"$sdkmanager" "platforms;android-36" "build-tools;36.0.0" "ndk;28.2.13676358"
flutter precache --android

printf '%s\n' "$flutter_root/bin" "$android_sdk/build-tools/36.0.0" >> "$GITHUB_PATH"
printf 'FLUTTER_ROOT=%s\nANDROID_HOME=%s\nANDROID_SDK_ROOT=%s\n' "$flutter_root" "$android_sdk" "$android_sdk" >> "$GITHUB_ENV"
# Direct Gradle protocol tests need Flutter's local.properties before the first APK build.
printf 'flutter.sdk=%s\nsdk.dir=%s\n' "$flutter_root" "$android_sdk" > android/local.properties
