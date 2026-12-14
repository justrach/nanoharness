"""Compile the three local Lottie overlays into native constant tables.

Supports only the vocabulary these illustrations use: a solid polygon per
layer with synchronized linear position, uniform scale and opacity keys.
Refuse unsupported edits instead of silently diverging from the artwork.
"""
import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MOTION = ROOT / "apps/parity/motion"
NAMES = ("flight", "welcome", "recovery")


def layers(name):
    doc = json.loads((MOTION / (name + ".json")).read_text())
    assert (doc["fr"], doc["ip"], doc["op"]) == (30, 0, 36)
    assert doc["w"] == (200 if name == "recovery" else 300) and doc["h"] == 200
    for layer in reversed(doc["layers"]):  # Lottie puts the frontmost layer first.
        assert layer["ty"] == 4 and layer["ip"] == 0 and layer["op"] == 36
        path, fill = layer["shapes"]
        assert path["ty"] == "sh" and fill["ty"] == "fl" and fill["o"]["k"] == 100
        outline = path["ks"]["k"]
        assert outline["c"] and 3 <= len(outline["v"]) <= 8
        assert all(p == [0, 0] for p in outline["i"] + outline["o"])
        rgb = bytes(round(255 * n) for n in fill["c"]["k"][:3]).hex()
        tr = layer["ks"]
        assert tr["r"]["k"] == 0 and tr["a"]["k"] == [0, 0, 0]
        keys = []
        for pos, scale, alpha in zip(*(tr[k]["k"] for k in "pso"), strict=True):
            t = pos["t"]
            assert t == scale["t"] == alpha["t"] and 0 <= t < doc["op"]
            assert not keys or t > keys[-1][0]
            for key in (pos, scale, alpha):
                assert all(key[h]["x"] == key[h]["y"] for h in ("i", "o"))
            x, y, _ = pos["s"]
            sx, sy, _ = scale["s"]
            assert sx == sy and sx >= 0 and 0 <= alpha["s"][0] <= 100
            keys.append((t, x, y, sx / 100, alpha["s"][0] / 100))
        assert keys[0][-1] == keys[-1][-1] == 0
        yield rgb, outline["v"], keys


def native(swift):
    yield "// Generated from apps/parity/motion by scripts/compile-art-motion.py."
    if swift:
        yield "extension ArtMotion {"
    else:
        yield "// zig fmt: off"
        yield "pub const Track = struct { rgb: u24, vertices: []const [2]f32, keys: []const [5]f32 };"
    for name in NAMES:
        if swift:
            yield f"    static let {name}: [Track] = ["
        else:
            yield f"pub const {name} = [_]Track{{"
        def array(items):
            left, right = ("[", "]") if swift else (".{ ", " }")
            return ", ".join(left + ", ".join(f"{x or 0:g}" for x in row) + right for row in items)
        for rgb, vertices, keys in layers(name):
            if swift:
                yield f"        Track(rgb: 0x{rgb}, vertices: [{array(vertices)}],"
                yield f"              keys: [{array(keys)}]),"
            else:
                yield f"    .{{ .rgb = 0x{rgb}, .vertices = &.{{ {array(vertices)} }},"
                yield f"       .keys = &.{{ {array(keys)} }} }},"
        yield "    ]" if swift else "};"
    if swift:
        yield "}"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    check = parser.parse_args().check
    for swift, file in [(False, "apps/nano/src/art/tracks.zig"),
                        (True, "apps/ios/Harness/Models/ArtTracks.swift")]:
        content = "\n".join(native(swift)) + "\n"
        if check:
            if (ROOT / file).read_text() != content:
                raise SystemExit(f"Run scripts/compile-art-motion.py to regenerate {file}")
        else:
            (ROOT / file).write_text(content)
