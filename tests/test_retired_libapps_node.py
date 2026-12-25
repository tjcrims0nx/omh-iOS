"""Regression tests for the fork's retired libapps Node developer toolchain.

Run: python3 tests/test_retired_libapps_node.py
These tests never download or execute the upstream Node bundle.
"""

import ast
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "ish-arm64/deps/libapps/libdot/bin"
NODE = BIN / "node"
NOTICE = "vendored libapps Node tooling is retired"


def function_statements(path, name):
    # Inspect routing without executing unrelated, vendored Python modules.
    func = next(n for n in ast.parse(path.read_text(encoding="utf-8")).body
                if isinstance(n, ast.FunctionDef) and n.name == name)
    return [ast.dump(n) for n in func.body
            if not (isinstance(n, ast.Expr) and
                    isinstance(n.value, ast.Constant) and
                    isinstance(n.value.value, str))]


def code_statements(source):
    return [ast.dump(n) for n in ast.parse(source).body]


class RetiredToolchain(unittest.TestCase):
    def test_setup_and_npm_route_through_the_guard(self):
        self.assertEqual(function_statements(BIN / "libdot.py", "node_and_npm_setup"),
                         code_statements("node.modules_update()\nnode.update()"))
        self.assertEqual(function_statements(BIN / "npm", "run"),
                         code_statements("libdot.node.run(['npm'] + cmd, **kwargs)"))
        self.assertEqual(function_statements(BIN / "npm", "main"),
                         code_statements("libdot.setup_logging()\nlibdot.node_and_npm_setup()\nrun(argv)"))

    def test_all_direct_calls_fail_closed(self):
        exports = runpy.run_path(str(NODE), run_name="omh_retired_node")
        for name, args in (("modules_update", ()), ("update", ()),
                           ("run", (["rollup"],)), ("main", ([],))):
            with self.subTest(name=name):
                with self.assertRaisesRegex(SystemExit, NOTICE):
                    exports[name](*args)

    def _actual_cli(self, warm):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            wrapper = root / "libdot/bin/node"
            wrapper.parent.mkdir(parents=True)
            wrapper.write_bytes(NODE.read_bytes())
            modules = root / "node_modules"
            if warm:
                modules.mkdir()
                (modules / ".hash").write_text(
                    "2cd2dd365999ae139b6b0fb62a5a09e2a7fb5ab1c0926cf1968a1dec9b74fea5")
                # Non-executable cache sentinel; never create an executable tool bundle.
                (modules / "sentinel").write_bytes(b"preserve this cache")
            def snapshot():
                return {p.relative_to(root): p.read_bytes() if p.is_file() else None
                        for p in root.rglob("*")}
            before = snapshot()
            result = subprocess.run([sys.executable, "-I", "-B", str(wrapper), "--version"],
                                    cwd=root, env={"PATH": os.defpath}, text=True,
                                    capture_output=True, timeout=5, check=False)
            self.assertEqual(result.returncode, 1)
            self.assertIn(NOTICE, result.stderr)
            self.assertEqual(result.stdout, "")
            self.assertEqual(snapshot(), before)

    def test_cold_cli_refuses_without_creating_cache(self):
        self._actual_cli(warm=False)

    def test_warm_cli_refuses_without_using_or_deleting_cache(self):
        self._actual_cli(warm=True)


if __name__ == "__main__":
    unittest.main()
