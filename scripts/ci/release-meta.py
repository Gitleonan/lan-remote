#!/usr/bin/env python3
"""Validate pubspec/tag versions and generate deterministic Release metadata."""

import argparse
import hashlib
import json
import pathlib
import re
import sys

STABLE_VERSION = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
MAX_ANDROID_VERSION_CODE = 2_100_000_000


def semver(value):
    if not isinstance(value, str) or not STABLE_VERSION.fullmatch(value):
        raise ValueError("Expected a stable SemVer version (X.Y.Z)")
    return tuple(map(int, value.split(".")))


def read_pubspec(path):
    # Only accept the root-level canonical Flutter version: X.Y.Z+N.
    values = re.findall(r"^version:\s*['\"]?([^\s'\"]+)['\"]?\s*(?:#.*)?$", path.read_text(encoding="utf-8"), re.MULTILINE)
    if len(values) != 1:
        raise ValueError("pubspec.yaml must have exactly one root version: X.Y.Z+N")
    match = re.fullmatch(r"([0-9]+\.[0-9]+\.[0-9]+)\+([1-9][0-9]*)", values[0])
    if not match:
        raise ValueError("pubspec version must be stable X.Y.Z+N (positive Android build number)")
    version, number = match.groups()
    semver(version)
    number = int(number)
    if number > MAX_ANDROID_VERSION_CODE:
        raise ValueError("Android versionCode is too large")
    return version, number


def check_tag(tag, version):
    if tag != f"v{version}":
        raise ValueError(f"Tag {tag!r} must exactly match pubspec version v{version}")


def inspect_previous(release_data, version, code, earlier_manifest=None):
    # gh api --paginate --slurp produces one nested array per page.
    if not isinstance(release_data, list):
        raise ValueError("Invalid GitHub releases response")
    pages = release_data if all(isinstance(item, list) for item in release_data) else [release_data]
    stable = []
    for page in pages:
        for release in page:
            if not isinstance(release, dict):
                raise ValueError("Invalid release entry")
            if release.get("draft") or release.get("prerelease"):
                continue
            tag = release.get("tag_name")
            if isinstance(tag, str) and tag.startswith("v") and STABLE_VERSION.fullmatch(tag[1:]):
                stable.append((semver(tag[1:]), tag, release))
    if not stable:
        return None
    highest_version, highest_tag, highest_release = max(stable, key=lambda item: item[0])
    if semver(version) <= highest_version:
        raise ValueError(f"Release version must be newer than existing stable tag {highest_tag}")
    if earlier_manifest is not None:
        if earlier_manifest.get("schemaVersion") != 1 or earlier_manifest.get("tag") != highest_tag:
            raise ValueError("Earlier Release update.json tag/schema mismatch")
        previous_code = earlier_manifest.get("versionCode")
        if type(previous_code) is not int or previous_code < 1 or previous_code > MAX_ANDROID_VERSION_CODE:
            raise ValueError("Earlier Release update.json has invalid versionCode")
        if code <= previous_code:
            raise ValueError(f"Android versionCode must be greater than earlier release ({previous_code})")
    assets = highest_release.get("assets") or []
    if not any(isinstance(asset, dict) and asset.get("name") == "update.json" for asset in assets):
        raise ValueError(f"Existing stable release {highest_tag} has no update.json; verify previous Android versionCode manually before using automated release")
    return highest_tag


def sha256_file(path):
    h = hashlib.sha256()
    with path.open("rb") as handle:
        while block := handle.read(1024 * 1024):
            h.update(block)
    return h.hexdigest()


def create_manifest(version, code, tag, repo, apk, output):
    if not re.fullmatch(r"[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+", repo):
        raise ValueError("Invalid GitHub owner/repository")
    expected = f"LAN-Remote-v{version}-arm64.apk"
    if apk.name != expected or not apk.is_file() or apk.stat().st_size <= 0:
        raise ValueError(f"Missing expected APK: {expected}")
    if not output.is_dir():
        raise ValueError("Output directory missing")
    digest = sha256_file(apk)
    asset = {
        "name": expected,
        "sha256": digest,
        "size": apk.stat().st_size,
        "url": f"https://github.com/{repo}/releases/download/{tag}/{expected}",
    }
    data = {
        "schemaVersion": 1,
        "version": version,
        "versionCode": code,
        "tag": tag,
        "assets": {"arm64": asset},
    }
    (output / "update.json").write_text(json.dumps(data, ensure_ascii=True, indent=2) + "\n", encoding="utf-8")
    (output / "SHA256SUMS.txt").write_text(f"{digest}  {expected}\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--pubspec", type=pathlib.Path, default=pathlib.Path("pubspec.yaml"))
    sub = parser.add_subparsers(dest="command", required=True)
    validate = sub.add_parser("validate")
    validate.add_argument("--tag")
    validate.add_argument("--github-output", type=pathlib.Path)
    previous = sub.add_parser("previous")
    previous.add_argument("--tag", required=True)
    previous.add_argument("--releases", type=pathlib.Path, required=True)
    previous.add_argument("--earlier-manifest", type=pathlib.Path)
    generate = sub.add_parser("generate")
    generate.add_argument("--tag", required=True)
    generate.add_argument("--repo", required=True)
    generate.add_argument("--apk", type=pathlib.Path, required=True)
    generate.add_argument("--output", type=pathlib.Path, required=True)
    args = parser.parse_args()
    version, code = read_pubspec(args.pubspec)
    if args.tag:
        check_tag(args.tag, version)
    if args.command == "validate":
        print(f"version={version}\nversion_code={code}")
        if args.github_output:
            with args.github_output.open("a", encoding="utf-8") as handle:
                handle.write(f"version={version}\nversion_code={code}\n")
    elif args.command == "previous":
        earlier = json.loads(args.earlier_manifest.read_text()) if args.earlier_manifest else None
        result = inspect_previous(json.loads(args.releases.read_text()), version, code, earlier)
        if result:
            print(result)
    else:
        create_manifest(version, code, args.tag, args.repo, args.apk, args.output)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, TypeError, AttributeError) as error:
        print(f"Release metadata error: {error}", file=sys.stderr)
        sys.exit(1)
