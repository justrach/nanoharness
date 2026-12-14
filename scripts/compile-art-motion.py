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
    def require(condition, reason):
        if not condition:
            raise ValueError(f"{name}: {reason}")

    require((doc["fr"], doc["ip"], doc["op"]) == (30, 0, 36), "expected 36 frames at 30 fps")
    require(doc["w"] == (200 if name == "recovery" else 300) and doc["h"] == 200, "wrong artboard size")
    for layer in reversed(doc["layers"]):  # Lottie puts the frontmost layer first.
        require(layer["ty"] == 4 and layer["ip"] == 0 and layer["op"] == 36, "expected a full-length shape layer")
        require(not layer.get("hd") and "parent" not in layer, "layers must be visible and unparented")
        require(layer.get("st", 0) == 0 and layer.get("sr", 1) == 1, "shifted or stretched layer")
        path, fill = layer["shapes"]
        require(path["ty"] == "sh" and fill["ty"] == "fl" and fill["o"]["k"] == 100, "expected a solid fill")
        require(not path.get("hd") and not fill.get("hd"), "hidden shape or fill")
        outline = path["ks"]["k"]
        require(outline["c"] and 3 <= len(outline["v"]) <= 8, "expected a closed polygon with 3 to 8 points")
        require(all(p == [0, 0] for p in outline["i"] + outline["o"]), "curved edges")
        rgb = bytes(round(255 * n) for n in fill["c"]["k"][:3]).hex()
        tr = layer["ks"]
        require(tr["r"]["k"] == 0 and tr["a"]["k"] == [0, 0, 0], "rotated or offset layer")
        keys = []
        for pos, scale, alpha in zip(*(tr[k]["k"] for k in "pso"), strict=True):
            t = pos["t"]
            require(t == scale["t"] == alpha["t"] and 0 <= t < doc["op"], "unaligned keyframes")
            require(not keys or t > keys[-1][0], "keyframes out of order")
            for key in (pos, scale, alpha):
                require(not key.get("h") and "to" not in key and "ti" not in key, "held or curved motion")
                require(all(key[h]["x"] == key[h]["y"] for h in ("i", "o")), "nonlinear interpolation")
            x, y, _ = pos["s"]
            sx, sy, _ = scale["s"]
            require(sx == sy and sx >= 0 and 0 <= alpha["s"][0] <= 100, "invalid scale or opacity")
            keys.append((t, x, y, sx / 100, alpha["s"][0] / 100))
        require(keys and keys[0][-1] == keys[-1][-1] == 0, "layer must start and end transparent")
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
