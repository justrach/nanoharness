"""Exercise the checked Fire ABI directly, independent of the Rust fallback."""
import ctypes as ct
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
DRIVER = os.environ.get("HARNESS_FIREC")


class Buffer(ct.Structure):
    _fields_ = [("ptr", ct.c_void_p), ("length", ct.c_size_t)]


class Result(ct.Structure):
    _fields_ = [("value", ct.c_uint64), ("ok", ct.c_uint64)]


@unittest.skipUnless(DRIVER, "native Fire driver not configured")
class FireDiffStat(unittest.TestCase):
    def test_line_ids(self):
        source = ROOT / "crates/doc/src/diff_stat.fire"
        self.assertTrue(source.is_file(), "native line-distance kernel is missing")
        with tempfile.TemporaryDirectory() as folder:
            obj = Path(folder) / "diff.o"
            lib = obj.with_suffix(".dylib")
            subprocess.run([ROOT / "scripts/heavy-build.sh", DRIVER, "build", source,
                            "--lib", "nanoharness_diff_stat", "-o", obj], check=True)
            subprocess.run(["cc", "-dynamiclib", obj, "-o", lib], check=True)
            kernel = ct.CDLL(str(lib)).nanoharness_diff_stat
            kernel.argtypes = [ct.POINTER(Buffer)] * 3
            kernel.restype = Result
            for old, new, expected in [
                ([], [], 0),
                ([0, 1, 0], [], 3),
                ([0, 1, 0], [1, 0, 1], 2),
                ([1, 0x80000001], [1, 1], 2),
                ([0xFFFFFFFF, 0], [0, 0xFFFFFFFF], 2),
                ([0, 3], [1, 2, 3], 3),
            ]:
                with self.subTest(old=old, new=new):
                    a = (ct.c_uint32 * len(old))(*old)
                    b = (ct.c_uint32 * len(new))(*new)
                    size = 2 * (len(old) + len(new)) + 3
                    mem = (ct.c_uint32 * (size + 2))()
                    mem[0] = mem[-1] = 0xBADF00D
                    result = kernel(Buffer(ct.addressof(mem) + 4, 4 * size),
                                    Buffer(ct.addressof(a), ct.sizeof(a)),
                                    Buffer(ct.addressof(b), ct.sizeof(b)))
                    self.assertEqual((result.ok, result.value), (1, expected))
                    self.assertEqual((mem[0], mem[-1]), (0xBADF00D, 0xBADF00D))

            # Even an exact match must reject malformed byte lengths before
            # entering the search. A checked call can return the error sentinel.
            invalid = (1 << 64) - 1
            for scratch, left, right, expected in [
                (12, 8, 8, 0),
                (8, 8, 8, invalid),
                (11, 8, 8, invalid),
                (12, 7, 8, invalid),
                (12, 8, 7, invalid),
            ]:
                with self.subTest(scratch=scratch, left=left, right=right):
                    a = (ct.c_uint32 * 2)(0xFFFFFFFF, 0)
                    b = (ct.c_uint32 * 2)(0xFFFFFFFF, 0)
                    mem = (ct.c_uint32 * 5)(*([0xBADF00D] * 5))
                    result = kernel(Buffer(ct.addressof(mem) + 4, scratch),
                                    Buffer(ct.addressof(a), left),
                                    Buffer(ct.addressof(b), right))
                    self.assertEqual((result.ok, result.value), (1, expected))
                    self.assertEqual(list(mem), [0xBADF00D] * 5)


if __name__ == "__main__":
    unittest.main()
