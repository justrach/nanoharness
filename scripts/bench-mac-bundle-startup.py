#!/usr/bin/env python3
"""Offscreen, synthetic benchmark of the real macOS bundle seed entry.

The synchronous source is read from git, not reimplemented. The candidate's
only instrumentation signals after its detached worker has finished cleanup;
the timed seed entry, including spawn and detach, is otherwise unchanged.
"""

import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import platform
import random
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
BASE = "v0.2.245"
SOURCE = "apps/nano/src/mac_bundle.zig"
WRAPPER = r'''const std = @import("std");
const bundle = @import("mac_bundle.zig");

pub fn main(init: std.process.Init) !void {
    const before = std.Io.Clock.awake.now(init.io);
    bundle.seed(init.gpa, init.io, init.environ_map);
    const after = std.Io.Clock.awake.now(init.io);
    if (comptime @hasDecl(bundle, "benchmark_finished")) {
        // The detached worker signals only after staging and its defers finish.
        while (!bundle.benchmark_finished.load(.acquire)) {
            try std.Io.sleep(init.io, .fromMilliseconds(1), .awake);
        }
    }
    std.debug.print("elapsed_ns={d}\n", .{before.durationTo(after).nanoseconds});
}
'''


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            checksum.update(chunk)
    return checksum.hexdigest()


def prepare(root, label, source, chunk, size_mib, target):
    work = root / label
    work.mkdir()
    (work / "main.zig").write_text(WRAPPER)
    (work / "mac_bundle.zig").write_text(source)
    app = work / "Fixture.app" / "Contents"
    macos = app / "MacOS"
    bundled = app / "Resources" / "bin" / "graff"
    macos.mkdir(parents=True)
    bundled.parent.mkdir(parents=True)
    (macos / "harness").write_bytes(b"synthetic CLI\n")
    with bundled.open("wb") as f:
        for _ in range(size_mib):
            f.write(chunk)
    binary = macos / "seed-bench"
    # Each compiler gets its own heavy-build queue entry; building is off-clock.
    subprocess.run(
        [
            str(ROOT / "scripts/heavy-build.sh"),
            "zig", "build-exe", str(work / "main.zig"), "-O", "ReleaseSafe",
            "-target", target, "-femit-bin=" + str(binary),
            "--cache-dir", str(root / "zig-cache"),
            "--global-cache-dir", str(root / "zig-global-cache"),
        ],
        check=True,
        cwd=ROOT,
    )
    return binary, bundled


def sample(root, label, scenario, binary, bundled, expected_hash):
    home = root / "homes" / label / scenario
    shutil.rmtree(home, ignore_errors=True)
    (home / ".local" / "bin").mkdir(parents=True)
    managed = home / ".harness" / "bin" / "graff"
    sentinel = b"synthetic pre-existing managed Graff\n"
    if scenario == "managed":
        managed.parent.mkdir(parents=True)
        managed.write_bytes(sentinel)
        managed.chmod(0o755)
    else:
        assert not managed.exists()
    env = {"HOME": str(home), "PATH": "/usr/bin:/bin", "TMPDIR": str(root / "tmp")}
    try:
        # The child measures only seed(); run() waits for it, including the
        # candidate's off-clock worker-completion wait. A timeout kills/reaps it.
        proc = subprocess.run(
            [str(binary)], env=env, text=True, capture_output=True,
            timeout=120, check=True,
        )
        line = proc.stderr.strip()
        if not line.startswith("elapsed_ns="):
            raise RuntimeError("missing elapsed time from fixture child: " + line)
        elapsed = int(line.removeprefix("elapsed_ns="))
        if elapsed < 0:
            raise RuntimeError("monotonic clock ran backwards")
        shim = home / ".local" / "bin" / "harness"
        if not shim.is_symlink() or Path(os.readlink(shim)) != binary.parent / "harness":
            raise RuntimeError("CLI shim missing or points outside the fixture")
        if scenario == "missing":
            if digest(managed) != expected_hash or managed.stat().st_size != bundled.stat().st_size:
                raise RuntimeError("seed did not publish the complete synthetic Graff")
        elif managed.read_bytes() != sentinel:
            raise RuntimeError("seed replaced the existing synthetic Graff")
        return elapsed / 1_000_000
    finally:
        shutil.rmtree(home, ignore_errors=True)


@contextmanager
def measurement_lane():
    # Keep other default-lane builds out of the timed runs, not the compiler
    # calls above. A stdin-guard process releases the shared lock on exit.
    guard = subprocess.Popen(
        [str(ROOT / "scripts/heavy-build.sh"), sys.executable, "-c",
         "import sys; print('ready', flush=True); sys.stdin.buffer.read()"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE,
    )
    try:
        if guard.stdout.readline() != b"ready\n":
            raise RuntimeError("could not acquire the benchmark measurement lane")
        yield
    finally:
        guard.stdin.close()
        try:
            guard.wait(timeout=10)
        except subprocess.TimeoutExpired:
            guard.terminate()
            try:
                guard.wait(timeout=5)
            except subprocess.TimeoutExpired:
                guard.kill()
                guard.wait()
        guard.stdout.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=int, default=20)
    parser.add_argument("--warmups", type=int, default=2)
    parser.add_argument("--size-mib", type=int, default=64)
    parser.add_argument("--min-speedup", type=float, default=2.0,
                        help="minimum missing-state median speedup (0 disables)")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("this benchmark requires macOS")
    if args.samples < 1 or args.warmups < 0 or not 1 <= args.size_mib <= 256 or args.min_speedup < 0:
        parser.error("samples >= 1, warmups >= 0, size 1..256 MiB, speedup >= 0 required")
    architecture = {"arm64": "aarch64", "x86_64": "x86_64"}.get(platform.machine())
    if architecture is None:
        parser.error("unsupported macOS architecture")
    target = architecture + "-macos.12.0"

    baseline = subprocess.check_output(
        ["git", "show", f"{BASE}:{SOURCE}"], cwd=ROOT, text=True
    )
    candidate = (ROOT / SOURCE).read_text()
    anchor = "    fn run(job: GraffJob) void {\n"
    if candidate.count(anchor) != 1:
        raise RuntimeError("candidate worker instrumentation anchor changed")
    instrumented = candidate.replace(
        anchor, anchor + "        defer benchmark_finished.store(true, .release);\n"
    ) + "\npub var benchmark_finished = std.atomic.Value(bool).init(false);\n"
    chunk = random.Random(20261129).randbytes(1 << 20)
    results = {(scenario, label): [] for scenario in ("missing", "managed") for label in ("old", "new")}
    with tempfile.TemporaryDirectory(prefix="synthetic-mac-bundle-bench-") as tmp:
        root = Path(tmp).resolve()
        (root / "tmp").mkdir()
        old, old_bundle = prepare(root, "old", baseline, chunk, args.size_mib, target)
        new, new_bundle = prepare(root, "new", instrumented, chunk, args.size_mib, target)
        binaries = {"old": old, "new": new}
        bundles = {"old": old_bundle, "new": new_bundle}
        expected = digest(old_bundle)
        if digest(new_bundle) != expected:
            raise RuntimeError("synthetic bundles differ")
        with measurement_lane():
            for i in range(args.warmups + args.samples):
                # Alternate order and include both scenarios in every round.
                order = [("missing", "old"), ("missing", "new"), ("managed", "new"), ("managed", "old")]
                if i % 2:
                    order.reverse()
                for scenario, label in order:
                    value = sample(root, label, scenario, binaries[label], bundles[label], expected)
                    if i >= args.warmups:
                        results[scenario, label].append(value)
        report = {
            "base": BASE,
            "target": target,
            "zig_version": subprocess.check_output(["zig", "version"], text=True).strip(),
            "macos_version": platform.mac_ver()[0],
            "candidate_sha256": hashlib.sha256(candidate.encode()).hexdigest(),
            "synthetic_payload_sha256": expected,
            "size_mib": args.size_mib,
            "warmups_per_case": args.warmups,
            "samples_per_case": args.samples,
            "cases": {},
        }
        for (scenario, label), values in results.items():
            report["cases"][f"{scenario}_{label}"] = {
                "samples_ms": [round(x, 4) for x in values],
                "median_ms": round(statistics.median(values), 4),
                "min_ms": round(min(values), 4),
                "max_ms": round(max(values), 4),
            }
        ratio = statistics.median(results["missing", "old"]) / statistics.median(results["missing", "new"])
        report["missing_median_speedup"] = round(ratio, 2)
        print(json.dumps(report, indent=2))
        if ratio < args.min_speedup:
            raise SystemExit(f"missing-state speedup {ratio:.2f}x < required {args.min_speedup:.2f}x")


def interrupted(_signum, _frame):
    raise SystemExit("benchmark interrupted")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, interrupted)
    main()
