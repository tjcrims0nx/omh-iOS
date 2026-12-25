"""Policy checks for the optional vendored libapps JavaScript dependencies.

Run with: python3 tests/test_libapps_dependency_manifests.py
No npm install, network, or vendored tool execution.
"""

import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "ish-arm64" / "deps" / "libapps"
SCOPES = ("dependencies", "devDependencies", "optionalDependencies", "peerDependencies")


def check_manifests(root, nassh):
    pins = []
    for name, manifest, expected_scope in (
        ("libapps", root, "dependencies"),
        ("nassh", nassh, "devDependencies"),
    ):
        for scope in SCOPES:
            deps = manifest.get(scope, {})
            if "firebase-tools" in deps:
                raise ValueError(f"{name}: obsolete Firebase CLI in {scope}")
            if scope != expected_scope and "rollup" in deps:
                raise ValueError(f"{name}: unexpected Rollup in {scope}")
        pin = manifest.get(expected_scope, {}).get("rollup")
        if not isinstance(pin, str) or not re.fullmatch(
            r"2\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", pin
        ):
            raise ValueError(f"{name}: expected an exact stable Rollup 2.x pin")
        if tuple(map(int, pin.split("."))) < (2, 80, 0):
            raise ValueError(f"{name}: vulnerable Rollup version")
        pins.append(pin)
    if pins[0] != pins[1]:
        raise ValueError("root and Nassh Rollup pins differ")


class ManifestTests(unittest.TestCase):
    def setUp(self):
        self.root = json.loads((ROOT / "package.json").read_text(encoding="utf-8"))
        self.nassh = json.loads((ROOT / "nassh/package.json").read_text(encoding="utf-8"))

    def test_committed_manifests(self):
        check_manifests(self.root, self.nassh)

    def test_reject_old_or_open_range(self):
        for pin in ("2.16.1", "2.79.2", ">=1.16", "^2.80.0", "2.80.0-beta.1"):
            with self.subTest(pin=pin), self.assertRaises(ValueError):
                self.root["dependencies"]["rollup"] = pin
                self.nassh["devDependencies"]["rollup"] = pin
                check_manifests(self.root, self.nassh)

    def test_reject_mismatched_pins(self):
        self.nassh["devDependencies"]["rollup"] = "2.81.0"
        self.root["dependencies"]["rollup"] = "2.80.0"
        with self.assertRaisesRegex(ValueError, "pins differ"):
            check_manifests(self.root, self.nassh)

    def test_reject_reintroduced_firebase(self):
        for manifest in (self.root, self.nassh):
            for scope in SCOPES:
                with self.subTest(scope=scope), self.assertRaises(ValueError):
                    manifest.setdefault(scope, {})["firebase-tools"] = "8.4.2"
                    check_manifests(self.root, self.nassh)
                del manifest[scope]["firebase-tools"]


if __name__ == "__main__":
    unittest.main()
