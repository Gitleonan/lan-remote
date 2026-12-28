#!/usr/bin/env bash
# Validate the packaged APK before uploading a CI artifact or GitHub Release.
set -euo pipefail
[[ $# -eq 3 || $# -eq 4 ]] || { echo "Usage: $0 APK VERSION VERSION_CODE [EXPECTED_CERT_SHA256]"; exit 2; }
apk="$1"
version="$2"
version_code="$3"
expected_cert="${4:-}"
test -s "$apk"

unzip -tq "$apk"
zipalign -c -P 16 4 "$apk"
signature="$(apksigner verify --verbose --print-certs "$apk")"
printf '%s\n' "$signature"
actual_cert="$(printf '%s\n' "$signature" | sed -n 's/^Signer #1 certificate SHA-256 digest: //p' | tr '[:upper:]' '[:lower:]')"
[[ "$actual_cert" =~ ^[0-9a-f]{64}$ ]]
[[ "$(printf '%s\n' "$signature" | grep -cE '^Signer #[0-9]+ certificate SHA-256 digest: ')" -eq 1 ]]
if [[ -n "$expected_cert" ]]; then
  expected_cert="$(printf '%s' "$expected_cert" | tr -d ':[:space:]' | tr '[:upper:]' '[:lower:]')"
  [[ "$expected_cert" =~ ^[0-9a-f]{64}$ ]] || { echo "::error::Invalid ANDROID_SIGNING_CERT_SHA256"; exit 1; }
  [[ "$actual_cert" == "$expected_cert" ]] || { echo "::error::APK signing certificate does not match the configured release certificate"; exit 1; }
fi

# Inspect the final built manifest, not just the version declared by pubspec.yaml.
badging="$(aapt2 dump badging "$apk")"
printf '%s\n' "$badging" | grep -E '^(package:|sdkVersion:|targetSdkVersion:|native-code:)'
package_line="$(printf '%s\n' "$badging" | grep -m1 '^package:')"
[[ "$package_line" == *"name='cn.leo.lanremote'"* ]]
[[ "$package_line" == *"versionCode='$version_code'"* ]]
[[ "$package_line" == *"versionName='$version'"* ]]
python3 - "$apk" <<'PY'
import sys
import zipfile
with zipfile.ZipFile(sys.argv[1]) as apk:
    native_files = {name for name in apk.namelist() if name.startswith("lib/") and not name.endswith("/")}
required = {"lib/arm64-v8a/libapp.so", "lib/arm64-v8a/libflutter.so"}
if not required <= native_files or any(not name.startswith("lib/arm64-v8a/") for name in native_files):
    raise SystemExit(f"APK is not a complete ARM64-only build; found {sorted(native_files)}")
print("Verified ARM64 package, Dart AOT library and Flutter runtime")
PY
