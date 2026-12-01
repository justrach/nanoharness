#!/usr/bin/env python3
"""Writes the top-bar density scenes (synthetic data only), dark and light.

    python3 scenes/gen-top-bar-density.py   # from apps/nano
"""
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
TITLES = [
    "Release notes", "Onboarding flow", "Flaky sync test", "Profile cold start",
    "Pricing page copy", "Audit icon sizes", "Port parser to Zig", "Queue retry logic",
    "Migration guide", "Scroll physics", "Triage crash reports", "Roadmap review",
]
IDS = "abcdefghijkl"


def base(dark, w, h):
    chats = []
    for i, (cid, title) in enumerate(zip(IDS, TITLES)):
        chats.append({
            "id": cid, "deviceId": "local", "title": title, "archived": False,
            "spaceId": "s" if i % 3 else "r", "lastMessageAt": "2026-10-%02dT00:00:00Z" % (20 - i),
        })
    # One chat runs on another computer: its pane keeps a computer chip.
    chats[5]["deviceId"] = "remote"
    chats[5]["spaceId"] = "x"
    return {
        "width": w, "height": h, "dark": dark, "scale": 2, "surface": "opaque",
        "devices": [{"id": "local", "name": "Studio"}, {"id": "remote", "name": "Build box"}],
        "spaces": [
            {"id": "s", "deviceId": "local", "path": "/synthetic/fieldnotes", "gitDetected": True},
            {"id": "r", "deviceId": "local", "path": "/synthetic/atlas", "gitDetected": True},
            {"id": "x", "deviceId": "remote", "path": "/synthetic/remote-lab", "gitDetected": True},
        ],
        "chats": chats,
        "sessions": [
            {"chatId": "c", "status": "awaitingInput"},
            {"chatId": "g", "status": "awaitingInput"},
            {"chatId": "k", "status": "errored", "updatedAt": "2026-10-30T00:00:00Z"},
        ],
        "open": "a",
    }


def fullscreen(name):
    return [{"press": "ctrl+cmd+f"}, {"wait": 0.4}, {"snap": name}, {"press": "ctrl+cmd+f"}, {"wait": 0.4}]


def main():
    for dark in (True, False):
        sfx = "" if dark else "-light"
        panes = base(dark, 1920, 1080)
        # Each Cmd+D opens a new chat in a new pane; a sidebar click fills it.
        steps = [
            {"press": "cmd+d"}, {"click": TITLES[2]},
            {"wait": 0.4}, {"snap": "2-panes"},
        ] + fullscreen("2-panes-fullscreen")
        steps += [
            {"press": "cmd+d"}, {"click": TITLES[4]},
            {"press": "cmd+d"}, {"click": TITLES[5]},
            {"wait": 0.4}, {"snap": "4-panes"},
        ] + fullscreen("4-panes-fullscreen")
        for title in TITLES[6:10]:
            steps += [{"press": "cmd+d"}, {"click": title}]
        steps += [{"wait": 0.4}, {"snap": "8-panes"}] + fullscreen("8-panes-fullscreen")
        panes["steps"] = steps
        with open(os.path.join(HERE, "top-bar-density%s.json" % sfx), "w") as f:
            json.dump(panes, f, indent=1)
            f.write("\n")
        tabs = base(dark, 1440, 900)
        # Twelve top-level tabs: a new tab, then a chat from the sidebar, each.
        steps = []
        for title in TITLES[1:]:
            steps += [{"press": "cmd+t"}, {"click": title}]
        tabs["steps"] = steps + [{"wait": 0.4}, {"snap": "12-tabs"}] + fullscreen("12-tabs-fullscreen")
        with open(os.path.join(HERE, "top-bar-density-tabs%s.json" % sfx), "w") as f:
            json.dump(tabs, f, indent=1)
            f.write("\n")


FPS = 30


def film(frames, name="f"):
    """`frames` stills a 30th of a second apart, nothing settled in between."""
    out = []
    for _ in range(frames):
        out += [{"wait": 1 / FPS}, {"snap": name}]
    return out


def motion(dark):
    """The motion walkthrough, a frame per snap: Cmd+D to 2 then 4 panes,
    focus moving across them, a hover, the window narrowing through the shed
    thresholds, tabs overflowing into "+N", and a refused split."""
    s = base(dark, 1440, 900)
    s["scale"] = 1
    s["record"] = True
    steps = film(15)
    steps += [{"press": "cmd+d"}] + film(10) + [{"click": TITLES[2]}] + film(12)
    for title in TITLES[4:6]:
        steps += [{"press": "cmd+d"}] + film(8) + [{"click": title}] + film(10)
    steps += film(10)
    for _ in range(3):
        steps += [{"press": "cmd+alt+left"}] + film(12)
    steps += [{"hover": [1100, 58]}] + film(12) + [{"hover": [900, 600]}] + film(12)
    for w in range(1440, 940, -20):
        steps += [{"resize": [w, 900]}, {"snap": "f"}]
    steps += film(15)
    for _ in range(6):
        steps += [{"press": "cmd+t"}] + film(8)
    steps += film(10)
    for _ in range(3):
        steps += [{"press": "cmd+d"}] + film(12)
    steps += film(50)
    s["steps"] = steps
    return s


def write_motion():
    for dark in (True, False):
        sfx = "" if dark else "-light"
        with open(os.path.join(HERE, "top-bar-density-motion%s.json" % sfx), "w") as f:
            json.dump(motion(dark), f, indent=1)
            f.write("\n")


if __name__ == "__main__":
    main()
    write_motion()
