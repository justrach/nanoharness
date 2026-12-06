#!/usr/bin/env python3
"""Snapshot-only black-and-orange bird palettes for nano snaps. Not in the picker."""

from __future__ import annotations

import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BIRDS_JSON = ROOT / "apps/nano/scenes/brand-rehue-birds.json"
RICH = ROOT / "apps/nano/scenes/brand-rehue-oled-rich.json"
SCENES = ROOT / "apps/nano/scenes"


def srgb(c: float) -> float:
    c = c / 255.0
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def lum(hex_s: str) -> float:
    h = hex_s.lstrip("#")
    r, g, b = int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
    return 0.2126 * srgb(r) + 0.7152 * srgb(g) + 0.0722 * srgb(b)


def contrast(a: str, b: str) -> float:
    la, lb = lum(a), lum(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)


def rgb(hex_s: str) -> tuple[int, int, int]:
    h = hex_s.lstrip("#")
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)


def hex_of(r: int, g: int, b: int) -> str:
    return f"#{max(0, min(255, r)):02x}{max(0, min(255, g)):02x}{max(0, min(255, b)):02x}"


def mix(a: str, b: str, t: float) -> str:
    ar, ag, ab = rgb(a)
    br, bg, bb = rgb(b)
    return hex_of(
        round(ar + (br - ar) * t),
        round(ag + (bg - ag) * t),
        round(ab + (bb - ab) * t),
    )


def over(fg: str, fa: int, bg: str) -> str:
    a = fa / 255.0
    fr, fg_, fb = rgb(fg)
    br, bg_, bb = rgb(bg)
    return hex_of(round(fr * a + br * (1 - a)), round(fg_ * a + bg_ * (1 - a)), round(fb * a + bb * (1 - a)))


def lift_until(color: str, ground: str, floor: float, toward: str = "#ffffff") -> str:
    c = color
    for _ in range(28):
        if contrast(c, ground) >= floor:
            return c
        c = mix(c, toward, 0.05)
    return c


EMBER_SYNTAX = {
    "attribute": "#f8fdff",
    "boolean": "#f8fdff",
    "comment": "#b3b4bb",
    "constant": "#f8fdff",
    "constructor": "#edf2ff",
    "embedded": "#babbc4",
    "escape": "#f8fdff",
    "function": "#b5cce4",
    "functionBuiltin": "#b5cce4",
    "invalid": "#b98086",
    "keyword": "#ede1fd",
    "label": "#b5cce4",
    "macro": "#ede1fd",
    "number": "#f8fdff",
    "operator": "#ede1fd",
    "parameter": "#faf8f3",
    "property": "#faf8f3",
    "punctuation": "#babbc4",
    "string": "#bbe0e0",
    "stringSpecial": "#f8fdff",
    "tag": "#b98086",
    "type": "#edf2ff",
    "typeBuiltin": "#edf2ff",
    "variable": "#faf8f3",
    "variableSpecial": "#ede1fd",
}

BIRDS = [
    dict(n=1, slug="baltimore-oriole", name="Baltimore oriole", raised="#141513", text="#FAF8F3", send="#D08A02", focus="#E1AC03", pale="#F5EABF", pale_on="#12140D", deep="#754602"),
    dict(n=2, slug="bullocks-oriole", name="Bullock's oriole", raised="#151512", text="#FAF8F3", send="#E8AE01", focus="#F4C603", pale="#F5EBBF", pale_on="#14160B", deep="#986302"),
    dict(n=3, slug="hooded-oriole", name="Hooded oriole", raised="#161515", text="#F6F3EB", send="#E27E06", focus="#F19F0A", pale="#F5E5BF", pale_on="#181411", deep="#8A4B10"),
    dict(n=4, slug="american-redstart", name="American redstart", raised="#191417", text="#FAF8F3", send="#E1800C", focus="#D7913C", pale="#F5DEC3", pale_on="#1F1216", deep="#7E4A12"),
    dict(n=5, slug="blackburnian-warbler", name="Blackburnian warbler", raised="#1A1619", text="#FAF8F3", send="#EBC428", focus="#F7DA40", pale="#F5EDC2", pale_on="#201719", deep="#CA9C21"),
    dict(n=6, slug="black-headed-grosbeak", name="Black-headed grosbeak", raised="#141215", text="#F1F1F5", send="#E47E3C", focus="#E47E3C", pale="#F5E6BF", pale_on="#120F10", deep="#844821"),
    dict(n=7, slug="spotted-towhee", name="Spotted towhee", raised="#19191E", text="#F2F0F0", send="#E07E4B", focus="#E07E4B", pale="#F5D7C7", pale_on="#1D1D20", deep="#683A1A"),
    dict(n=8, slug="varied-thrush", name="Varied thrush", raised="#1A191A", text="#F4F0EB", send="#F8A643", focus="#F5AB51", pale="#F5E0C7", pale_on="#201E1B", deep="#956B22"),
    dict(n=9, slug="flame-robin", name="Flame robin", raised="#1A1816", text="#FAF8F3", send="#ED8723", focus="#F78B2C", pale="#F5D8BF", pale_on="#201C13", deep="#BC6017"),
    dict(n=10, slug="guianan-cock-of-the-rock", name="Guianan cock-of-the-rock", raised="#191718", text="#FAF8F3", send="#FF7700", focus="#FF7700", pale="#F5D8BF", pale_on="#1D1918", deep="#B24009"),
]

MUTED = "#B4A99F"
BG = "#000000"
CHIP_TINT = 31


def build(bird: dict, chip_style: str) -> dict:
    raised = bird["raised"]
    send = bird["send"]
    focus = bird["focus"]
    text = bird["text"]
    deep = bird["deep"]
    pale = bird["pale"]
    pale_on = bird["pale_on"]
    shell = mix(raised, BG, 0.38)
    active = mix(mix(raised, "#ffffff", 0.06), send, 0.14)
    hover = active
    border = mix("#4d4a54", deep, 0.20)
    border = lift_until(border, BG, 2.42)
    border_strong = mix(border, "#ffffff", 0.18)
    # Selection: keep text ≥9:1 on the composited wash.
    sel_a = 0x47
    sel_comp = over(send, sel_a, BG)
    while contrast(text, sel_comp) < 9.0 and sel_a > 0x18:
        sel_a -= 4
        sel_comp = over(send, sel_a, BG)
    wash = f"{send}{sel_a:02x}"
    glyph0 = mix(pale, focus, 0.35)
    glyph0 = lift_until(glyph0, BG, 9.0)
    glyph1 = send
    glyph2 = deep
    wash_ember = over(raised, CHIP_TINT, send)  # over(raised, accent@31)
    # over() in Python used (fg, fa, bg); Zig is over(base, top.alpha).
    wash_ember = over(send, CHIP_TINT, raised)
    wash_deep = over(deep, 48, raised)
    chip_ember = pale
    if contrast(chip_ember, wash_ember) < 9.0:
        chip_ember = lift_until(pale, wash_ember, 9.0)
    if contrast(chip_ember, wash_deep) < 9.0:
        pass
    if chip_style == "loud":
        chip = pale_on
        chip_wash_hex = pale
        chip_mode = "loud-fill"
    else:
        # Ember: pale/light-orange text on a dark warm wash from the send accent.
        chip = chip_ember
        chip_wash_hex = wash_ember
        chip_mode = "ember-wash"
    on_send_black = contrast("#000000", send)
    on_send_white = contrast("#fbfbfb", send)
    on_send = "#000000" if on_send_black >= on_send_white else "#fbfbfb"
    if max(on_send_black, on_send_white) < 4.5:
        on_send = "#000000" if on_send_black >= on_send_white else "#ffffff"
    cursor = text + "66"
    overlay = {
        "id": "codegraff-dark",
        "familyId": "codegraff",
        "name": "Codegraff Dark",
        "appearance": "dark",
        "recommendedSurfaceTreatment": "frosted",
        "colors": {
            "background": BG,
            "shell": shell,
            "raised": raised,
            "card": raised,
            "dialog": raised,
            "overlay": raised,
            "hover": hover,
            "active": active,
            "border": border,
            "borderStrong": border_strong,
            "text": text,
            "textMuted": MUTED,
            "textFaint": MUTED,
            "solid": text,
            "onSolid": "#000000",
            "danger": "#b98086",
            "dangerMuted": "#c7969b",
            "warning": "#c5b59b",
            "warningMuted": "#b0a38c",
            "success": "#8ec3c5",
            "successMuted": "#a7ccce",
            "input": raised,
            "cursor": cursor,
            "diffAdd": "#8ec3c5",
            "diffDelete": "#b98086",
            "diffHunk": f"{send}14",
        },
        "accent": {
            "primary": send,
            "strong": send,
            "chip": chip,
            "wash": wash,
            "on": on_send,
            "selection": wash,
            "caret": focus,
            "activity": send,
            "glyph": [glyph0, glyph1, glyph2],
        },
        "syntax": dict(EMBER_SYNTAX),
        "terminal": {
            "background": BG,
            "foreground": text,
            "selection": wash,
            "ansi": [
                BG,
                "#b98086",
                "#8ec3c5",
                "#c5b59b",
                send,
                "#ede1fd",
                "#bbe0e0",
                text,
                MUTED,
                "#c7969b",
                "#a7ccce",
                "#b0a38c",
                glyph0,
                "#edf2ff",
                "#b5cce4",
                text,
            ],
        },
        "snapFocusRing": 2,
        "snapPolish": "polished",
    }
    if chip_style == "loud":
        overlay["accent"]["chipWash"] = chip_wash_hex
    checks = {
        "text": round(contrast(text, BG), 2),
        "muted": round(contrast(MUTED, BG), 2),
        "chip": round(contrast(chip, chip_wash_hex), 2),
        "chip_wash": chip_wash_hex,
        "chip_ink": chip,
        "chip_mode": chip_mode,
        "sel": round(contrast(text, sel_comp), 2),
        "sel_comp": sel_comp,
        "sel_a": sel_a,
        "ring_vs_raised": round(contrast(focus, raised), 2),
        "border_vs_bg": round(contrast(border, BG), 2),
        "shell": shell,
        "active": active,
        "border": border,
        "on_send": on_send,
        "on_send_black": round(on_send_black, 2),
        "on_send_white": round(on_send_white, 2),
        "glyph0": glyph0,
        "glyph0_c": round(contrast(glyph0, BG), 2),
        "comment_vs_raised": round(contrast(EMBER_SYNTAX["comment"], raised), 2),
        "number_vs_raised": round(contrast(EMBER_SYNTAX["number"], raised), 2),
        "loud_chip": round(contrast(pale_on, pale), 2),
        "ember_chip": round(contrast(chip_ember, wash_ember), 2),
        "ember_wash": wash_ember,
        "deep_chip": round(contrast(chip_ember, wash_deep), 2),
        "deep_wash": wash_deep,
    }
    gates = {
        "body": checks["text"] >= 15,
        "muted": checks["muted"] >= 9,
        "chip": checks["chip"] >= 9,
        "sel": checks["sel"] >= 9,
        "syntax": checks["comment_vs_raised"] >= 7,
        "focus": checks["ring_vs_raised"] >= 3,
        "border": checks["border_vs_bg"] >= 2.4,
    }
    checks["gates"] = gates
    checks["pass"] = all(gates.values())
    suffix = "" if chip_style == "ember" else f"-{chip_style}"
    return {"key": f"bird-{bird['n']}-{bird['slug']}{suffix}", "overlay": overlay, "checks": checks, "bird": bird}


def report(built: list[dict]) -> None:
    print(f"{'#':<3} {'name':<28} {'text':>6} {'mut':>6} {'chip':>6} {'sel':>6} {'ring':>6} {'brd':>6} {'on':>8} {'mode':<12} ok")
    for b in built:
        c = b["checks"]
        g = "PASS" if c["pass"] else "FAIL " + ",".join(k for k, v in c["gates"].items() if not v)
        print(
            f"{b['bird']['n']:<3} {b['bird']['name']:<28} {c['text']:6.2f} {c['muted']:6.2f} {c['chip']:6.2f} {c['sel']:6.2f} {c['ring_vs_raised']:6.2f} {c['border_vs_bg']:6.2f} {c['on_send']:>8} {c['chip_mode']:<12} {g}"
        )


def write_candidates(built: list[dict]) -> None:
    data = {"_comment": "Snap-only black-and-orange bird palettes. Not in the picker."}
    for b in built:
        data[b["key"]] = b["overlay"]
    BIRDS_JSON.write_text(json.dumps(data, indent=2) + "\n")
    print("wrote", BIRDS_JSON)


def write_scenes(built: list[dict]) -> None:
    rich = json.loads(RICH.read_text())
    for b in built:
        scene = dict(rich)
        scene["themeOverrideFile"] = "scenes/brand-rehue-birds.json"
        scene["themeOverride"] = b["key"]
        path = SCENES / f"brand-rehue-{b['key']}.json"
        path.write_text(json.dumps(scene, indent=2) + "\n")
        print("scene", path.name)


def main() -> None:
    ember = [build(b, "ember") for b in BIRDS]
    loud1 = build(BIRDS[0], "loud")
    print("=== Ember wash (pale ink on dark warm wash) ===")
    report(ember)
    print("\n=== Loud fill (Baltimore oriole only) ===")
    report([loud1])
    print("\nmuted vs #000", round(contrast(MUTED, BG), 2))
    write_candidates(ember + [loud1])
    write_scenes(ember + [loud1])
    out = ROOT / "artifacts/birds-report/contrast.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    payload = {b["key"]: {"checks": b["checks"], "name": b["bird"]["name"]} for b in ember}
    payload[loud1["key"] + "-loud"] = {"checks": loud1["checks"], "name": loud1["bird"]["name"] + " loud"}
    out.write_text(json.dumps(payload, indent=2) + "\n")
    print("wrote", out)


if __name__ == "__main__":
    main()
