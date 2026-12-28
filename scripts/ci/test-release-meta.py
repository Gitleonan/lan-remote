#!/usr/bin/env python3
"""Local, dependency-free regression checks for release metadata generation."""
import importlib.util
import json
import pathlib
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("release_meta", pathlib.Path(__file__).with_name("release-meta.py"))
meta = importlib.util.module_from_spec(spec)
spec.loader.exec_module(meta)


class ReleaseMetaTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.directory = pathlib.Path(self.tmp.name)
        self.pubspec = self.directory / "pubspec.yaml"

    def test_version_and_tag(self):
        self.pubspec.write_text("name: lan_remote\nversion: 0.3.0+3\n")
        self.assertEqual(meta.read_pubspec(self.pubspec), ("0.3.0", 3))
        meta.check_tag("v0.3.0", "0.3.0")
        for tag in ("v0.3.1", "v0.3.0-rc.1", "0.3.0"):
            with self.assertRaises(ValueError):
                meta.check_tag(tag, "0.3.0")

    def test_bad_pubspec(self):
        for value in ("01.2.3+4", "0.2.3+0", "1.2.3+2100000001", "1.2.3", "1.2.3-rc.1+1"):
            self.pubspec.write_text(f"version: {value}\n")
            with self.assertRaises(ValueError):
                meta.read_pubspec(self.pubspec)

    def test_manifest(self):
        apk = self.directory / "LAN-Remote-v0.3.0-arm64.apk"
        apk.write_bytes(b"apk-fixture")
        meta.create_manifest("0.3.0", 3, "v0.3.0", "Gitleonan/lan-remote", apk, self.directory)
        data = json.loads((self.directory / "update.json").read_text())
        self.assertEqual(data["schemaVersion"], 1)
        self.assertEqual(data["versionCode"], 3)
        self.assertEqual(data["tag"], "v0.3.0")
        asset = data["assets"]["arm64"]
        self.assertEqual(asset["name"], apk.name)
        self.assertEqual(asset["sha256"], meta.sha256_file(apk))
        self.assertEqual(asset["size"], 11)
        self.assertEqual(asset["url"], "https://github.com/Gitleonan/lan-remote/releases/download/v0.3.0/LAN-Remote-v0.3.0-arm64.apk")
        self.assertEqual((self.directory / "SHA256SUMS.txt").read_text(), f"{asset['sha256']}  {asset['name']}\n")

    def test_release_monotonicity(self):
        previous = [[{"tag_name": "v0.2.0", "draft": False, "prerelease": False, "assets": [{"name": "update.json"}]}, {"tag_name": "v9.0.0", "draft": True}]]
        self.assertEqual(meta.inspect_previous(previous, "0.3.0", 3), "v0.2.0")
        self.assertIsNone(meta.inspect_previous([[]], "0.3.0", 3))
        with self.assertRaises(ValueError):
            meta.inspect_previous(previous, "0.2.0", 3)
        with self.assertRaises(ValueError):
            meta.inspect_previous(previous, "0.3.0", 2, {"schemaVersion": 1, "tag": "v0.2.0", "versionCode": 2})
        self.assertEqual(meta.inspect_previous(previous, "0.3.0", 3, {"schemaVersion": 1, "tag": "v0.2.0", "versionCode": 2}), "v0.2.0")
        with self.assertRaises(ValueError):
            meta.inspect_previous([[{"tag_name": "v0.2.0", "assets": []}]], "0.3.0", 3)


if __name__ == "__main__":
    unittest.main()
