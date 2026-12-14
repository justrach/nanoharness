"""Validate the local illustration compositions without needing a renderer."""

import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


MOTION = Path(__file__).resolve().parents[1] / "apps/parity/motion"


def animations(node):
    """Find changing keyframes, including those within nested shape groups."""
    if isinstance(node, list):
        for item in node:
            yield from animations(item)
    elif isinstance(node, dict):
        if node.get("a") == 1 and isinstance(node.get("k"), list):
            keys = node["k"]
            starts = [key["s"] for key in keys if "s" in key]
            if starts and any(value != starts[0] for value in starts):
                yield keys
        for child in node.values():
            yield from animations(child)


class IllustrationMotionTests(unittest.TestCase):
    def test_native_tracks_match_lottie_sources(self):
        subprocess.run([sys.executable, Path(__file__).with_name("compile-art-motion.py"), "--check"], check=True)

    def test_compiler_rejects_unsupported_lottie_motion(self):
        spec = importlib.util.spec_from_file_location("compiler", Path(__file__).with_name("compile-art-motion.py"))
        compiler = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(compiler)
        source = (MOTION / "flight.json").read_text()
        with tempfile.TemporaryDirectory() as scratch:
            compiler.MOTION = Path(scratch)
            for field, value in (("hd", True), ("st", 10), ("sr", 2), ("parent", 2), ("h", 1)):
                with self.subTest(field=field):
                    doc = json.loads(source)
                    layer = doc["layers"][0]
                    # A held keyframe jumps at the next key instead of interpolating.
                    target = layer["ks"]["p"]["k"][2] if field == "h" else layer
                    target[field] = value
                    (compiler.MOTION / "flight.json").write_text(json.dumps(doc))
                    with self.assertRaises((AssertionError, ValueError)):
                        list(compiler.layers("flight"))

    def test_local_vector_compositions(self):
        seen = set()
        for name in ("flight", "welcome", "recovery"):
            with self.subTest(name=name):
                path = MOTION / f"{name}.json"
                self.assertTrue(path.is_file(), f"Missing local animation {path.name}")
                doc = json.loads(path.read_text())
                self.assertEqual((doc["fr"], doc["ip"], doc["op"]), (30, 0, 36))
                self.assertGreater(min(doc["w"], doc["h"]), 0)
                shapes = [layer for layer in doc["layers"] if layer["ty"] == 4 and layer["shapes"]]
                curves = list(animations(shapes))
                self.assertTrue(curves, "No animated shape layers")
                signature = json.dumps(curves, sort_keys=True)
                self.assertNotIn(signature, seen, "Reused motion from another illustration")
                seen.add(signature)


if __name__ == "__main__":
    unittest.main()
