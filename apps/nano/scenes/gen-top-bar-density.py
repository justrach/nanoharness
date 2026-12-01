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


FPS = 60
SLOW = 4


def film(frames, name="f"):
    """`frames` stills a 60th of a second apart, nothing settled in between."""
    out = []
    for _ in range(frames):
        out += [{"wait": 1 / FPS}, {"snap": name}]
    return out


def slow(seconds):
    """`seconds` of motion filmed SLOW times as often: played at 60 fps it
    runs SLOW times slower. The frames are named "slow" for the caption."""
    out = [{"dt": 1 / (FPS * SLOW)}]
    for _ in range(round(seconds * FPS * SLOW)):
        out += [{"wait": 1 / (FPS * SLOW)}, {"snap": "slow"}]
    return out + [{"dt": 1 / FPS}]


def motion(dark):
    """The motion walkthrough at 60 fps, a frame per snap: Cmd+D to 2 then 4
    panes (the first one also 4x slower), focus moving across them (one move
    also 4x slower), a hover, the window narrowing through the shed
    thresholds, tabs overflowing into "+N", a refused split, and the last
    splits closing back to one tab."""
    s = base(dark, 1440, 900)
    s["scale"] = 1
    s["record"] = True
    steps = film(30)
    steps += [{"press": "cmd+d"}] + slow(0.45) + film(15) + [{"click": TITLES[2]}] + film(25)
    for title in TITLES[4:6]:
        steps += [{"press": "cmd+d"}] + film(20) + [{"click": title}] + film(20)
    steps += film(20)
    for _ in range(2):
        steps += [{"press": "cmd+alt+left"}] + film(25)
    steps += [{"press": "cmd+alt+left"}] + slow(0.4) + film(20)
    steps += [{"press": "cmd+alt+right"}] + film(10) + [{"press": "cmd+alt+right"}] + film(30)
    steps += [{"hover": [1100, 58]}] + film(25) + [{"hover": [900, 600]}] + film(25)
    for w in range(1440, 940, -10):
        steps += [{"resize": [w, 900]}, {"snap": "f"}]
    steps += film(30)
    for w in range(940, 1440, 25):
        steps += [{"resize": [w, 900]}, {"snap": "f"}]
    steps += [{"resize": [1440, 900]}] + film(30)
    for _ in range(9):
        steps += [{"press": "cmd+t"}] + film(14)
    steps += film(20)
    for _ in range(5):
        steps += [{"press": "cmd+d"}] + film(24)
    steps += film(90)
    for _ in range(4):
        steps += [{"press": "cmd+w"}] + film(24)
    steps += film(40)
    s["steps"] = steps
    return s


def write_motion():
    for dark in (True, False):
        sfx = "" if dark else "-light"
        with open(os.path.join(HERE, "top-bar-density-motion%s.json" % sfx), "w") as f:
            json.dump(motion(dark), f, indent=1)
            f.write("\n")


# The walkthrough: the top bar across work in progress. Synthetic chats on
# two computers and three projects, with transcripts and every session state.
WALK = [
    ("a", "Release notes", "local", "s"), ("b", "Flaky sync test", "local", "s"),
    ("c", "Port parser to Zig", "remote", "x"), ("d", "Profile cold start", "local", "r"),
    ("e", "Triage crash reports", "local", "r"), ("f", "Scroll physics", "local", "r"),
    ("g", "Queue retry logic", "local", "s"), ("h", "Migration guide", "local", "s"),
    ("i", "Roadmap review", "local", "r"), ("j", "Pricing page copy", "local", "s"),
    ("k", "Audit icon sizes", "remote", "x"), ("l", "Onboarding flow", "local", "s"),
    ("m", "Billing webhooks", "remote", "x"), ("n", "Docs search", "local", "r"),
    ("o", "Theme tokens", "local", "s"), ("p", "Crash symbols", "remote", "x"),
]

CAPTIONS = {
    "s01": "⌘D splits the pane. The tab keeps its name; its badge counts the panes.",
    "s02": "Focus moves with ⌘[, ⌘] and a click: one highlight slides. A computer shows only where it differs.",
    "s03": "Hover: a pane's controls fade in. Each state mark names the chat, its state and its chord.",
    "s04": "A background run asks a question, another finishes: the pane, the tab and \"+N\" follow.",
    "s05": "Tabs overflow into \"+N\", which carries the loudest state it hides. Type to find a tab.",
    "s06": "A pane's own tabs overflow into the pane's \"+N\".",
    "s07": "Narrowing the window: chips leave in order and come back, without flicker.",
    "s08": "A split that would leave a pane under 200 pt is refused, and says why.",
    "s09": "⌘W closes panes; the last one turns back into the tab.",
    "s10": "Fullscreen follows the same rules.",
    "s11": "4× slower: a focus move, then ⌘D.",
    "c01": "Seven tabs; the active one is split, then ⌘W closes back to one pane.",
    "c02": "⌘W: the tabs, \"+N\" and \"+\" stay put; only the active tab turns back.",
    "c03": "⌘D from one pane: again only the active tab changes.",
    "c04": "4× slower: ⌘W, then ⌘D.",
}


def transcript(title, live=False):
    out = [
        {"id": "u1", "role": "user", "parts": [{"id": "p", "kind": "text", "text": "Can you take a look at " + title.lower() + "?"}]},
        {"id": "a1", "role": "assistant", "status": "complete", "parts": [{"id": "p", "kind": "text", "text":
            "I read through the code around " + title.lower() + ". Two things stand out: the retry path keeps a stale handle, "
            "and the tests only cover the happy path. I'll fix the first and add a case for the second."}]},
        {"id": "u2", "role": "user", "parts": [{"id": "p", "kind": "text", "text": "Sounds good, go ahead."}]},
    ]
    last = {"id": "a2", "role": "assistant", "status": "streaming" if live else "complete", "parts": [{"id": "p", "kind": "text", "text":
        "Done with the handle: it is now released when the request ends. Writing the failing test next, then the fix."
        if not live else "Running the suite again with the new case added. So far the parser tests pass and"}]}
    return out + [last]


def walk_base(dark):
    chats = []
    for cid, title, dev, space in WALK:
        chats.append({"id": cid, "deviceId": dev, "title": title, "archived": False, "spaceId": space,
                      "config": {"harness": "graff", "model": "synthetic-model"},
                      "lastMessageAt": "2026-10-30T00:00:00Z"})
    future = "2099-01-01T00:00:00Z"
    return {
        "width": 1440, "height": 900, "dark": dark, "scale": 1, "surface": "opaque", "record": True,
        "transcriptCompactMode": True,
        # A connected engine that answers the transcript watch with nothing
        # new (the scene's transcripts stand), so no "Waiting for the engine".
        "replies": {"FocusChat": {}, "WatchDocMessages": [],
                    "ListProjectActions": {"actions": [{"id": "test", "name": "Run tests", "command": "make test", "icon": "play"}]}},
        "devices": [{"id": "local", "name": "Studio"}, {"id": "remote", "name": "Build box"}],
        "spaces": [
            {"id": "s", "deviceId": "local", "path": "/synthetic/fieldnotes", "gitDetected": True},
            {"id": "r", "deviceId": "local", "path": "/synthetic/atlas", "gitDetected": True},
            {"id": "x", "deviceId": "remote", "path": "/synthetic/remote-lab", "gitDetected": True},
        ],
        "chats": chats,
        "sessionsBefore": [[
            {"chatId": "d", "status": "working", "lastCompletedTurn": "d1", "updatedAt": future},
        ]],
        "sessions": [
            {"chatId": "b", "status": "working", "updatedAt": future},
            {"chatId": "c", "status": "awaitingInput", "updatedAt": future},
            {"chatId": "d", "status": "idle", "lastCompletedTurn": "d2", "updatedAt": "2026-10-30T00:00:00Z"},
            {"chatId": "e", "status": "errored", "updatedAt": "2026-10-30T00:00:00Z"},
            {"chatId": "g", "status": "working", "updatedAt": "2026-10-01T00:00:00Z"},
            {"chatId": "m", "status": "working", "updatedAt": future},
        ],
        "open": "a",
        "queue": [{"id": "q1", "text": "Then tidy the changelog headings"}, {"id": "q2", "text": "And bump the version"}],
        "transcripts": {cid: transcript(title, live=cid in ("b", "m")) for cid, title, _, _ in WALK},
    }


def seg(name, frames):
    return film(round(frames * 1.35), name)


def segment(n):
    """The steps of walkthrough segment `n` (1-11), each frame named sNN."""
    s = "s%02d" % n
    # Each pane's state mark at 1440 wide with the sidebar open, measured on a
    # filmed frame: 4 panes, 303 pt apart.
    pane = lambda i: 226 + i * 303
    if n == 1:
        steps = seg(s, 50)
        for title in ("Flaky sync test", "Port parser to Zig", "Profile cold start"):
            steps += [{"press": "cmd+d"}] + seg(s, 24) + [{"click": title}] + seg(s, 36)
        return steps
    if n == 2:
        steps = []
        for combo in ("cmd+[", "cmd+[", "cmd+]"):
            steps += [{"press": combo}] + seg(s, 36)
        # A click on the first pane's title line (above its computer chip).
        return steps + [{"clickAt": [pane(0) + 80, 50]}] + seg(s, 45)
    if n == 3:
        steps = []
        for i in (1, 2, 3):
            steps += [{"hover": [pane(i) + 14, 58]}] + seg(s, 50)
        return steps + [{"hover": [pane(2) + 200, 58]}] + seg(s, 40) + [{"hover": [700, 600]}] + seg(s, 30)
    if n == 4:
        future = "2099-01-01T00:00:00Z"
        return seg(s, 20) + [{"sessionsNow": [
            {"chatId": "b", "status": "awaitingInput", "updatedAt": future},
            {"chatId": "c", "status": "idle", "lastCompletedTurn": "c2", "updatedAt": "2026-10-30T00:00:00Z"},
            {"chatId": "d", "status": "idle", "lastCompletedTurn": "d2", "updatedAt": "2026-10-30T00:00:00Z"},
            {"chatId": "e", "status": "errored", "updatedAt": "2026-10-30T00:00:00Z"},
            {"chatId": "g", "status": "working", "updatedAt": "2026-10-01T00:00:00Z"},
            {"chatId": "m", "status": "working", "updatedAt": future},
        ]}] + seg(s, 80)
    if n == 5:
        steps = []
        for cid in "efghijklm":
            steps += [{"newTabChat": cid}] + seg(s, 14)
        return steps + seg(s, 30) + [{"clickPrefix": "+"}] + seg(s, 40) + [{"type": "mig"}] + seg(s, 45) + \
            [{"press": "enter"}] + seg(s, 40)
    if n == 6:
        steps = [{"press": "ctrl+1"}] + seg(s, 30)
        for cid in "nop":
            steps += [{"paneTab": cid}] + seg(s, 24)
        return steps + seg(s, 40)
    if n == 7:
        steps = []
        for w in range(1440, 896, -6):
            steps += [{"resize": [w, 900]}, {"snap": s}]
        steps += seg(s, 30)
        for w in range(900, 1441, 10):
            steps += [{"resize": [w, 900]}, {"snap": s}]
        return steps + [{"resize": [1440, 900]}] + seg(s, 30)
    if n == 8:
        return [{"press": "cmd+d"}] + seg(s, 30) + [{"press": "cmd+d"}] + seg(s, 90)
    if n == 9:
        # The new pane, the pane tabs segment 6 opened, then panes down to one.
        steps = []
        for _ in range(7):
            steps += [{"press": "cmd+w"}] + seg(s, 24)
        return steps + seg(s, 30)
    if n == 10:
        steps = [{"press": "cmd+d"}] + seg(s, 20) + [{"press": "cmd+d"}] + seg(s, 20) + [{"press": "ctrl+cmd+f"}] + seg(s, 45)
        for combo in ("cmd+[", "cmd+["):
            steps += [{"press": combo}] + seg(s, 36)
        return steps + [{"press": "ctrl+cmd+f"}] + seg(s, 40)
    if n == 11:
        steps = [{"dt": 1 / (FPS * SLOW)}, {"press": "cmd+]"}]
        steps += [x for _ in range(round(0.4 * FPS * SLOW)) for x in ({"wait": 1 / (FPS * SLOW)}, {"snap": s})]
        steps += [{"press": "cmd+d"}]
        steps += [x for _ in range(round(0.45 * FPS * SLOW)) for x in ({"wait": 1 / (FPS * SLOW)}, {"snap": s})]
        return steps + [{"dt": 1 / FPS}] + seg(s, 30)
    raise ValueError(n)


def write_walkthrough():
    plans = {"": (True, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]), "-light": (False, [1, 2, 7, 5])}
    for sfx, (dark, segs) in plans.items():
        scene = walk_base(dark)
        steps = []
        for n in segs:
            steps += segment(n)
        scene["steps"] = steps
        with open(os.path.join(HERE, "top-bar-walkthrough%s.json" % sfx), "w") as f:
            json.dump(scene, f, indent=1, ensure_ascii=False)
            f.write("\n")
    with open(os.path.join(HERE, "top-bar-walkthrough-captions.json"), "w") as f:
        json.dump(CAPTIONS, f, indent=1, ensure_ascii=False)
        f.write("\n")


def write_split_close():
    """The last split closing and the first one opening, among seven tabs, at
    60 fps, then both again 4x slower."""
    scene = walk_base(True)
    steps = []
    for cid in "efghij":
        steps += [{"newTabChat": cid}]
    steps += film(40, "c01") + [{"press": "cmd+d"}] + film(30, "c01") + [{"click": "Flaky sync test"}] + film(40, "c01")
    steps += [{"press": "cmd+w"}] + film(60, "c02")
    steps += [{"press": "cmd+d"}] + film(60, "c03") + [{"click": "Flaky sync test"}] + film(30, "c03")
    slow_frames = round(0.45 * FPS * SLOW)
    steps += [{"dt": 1 / (FPS * SLOW)}, {"press": "cmd+w"}]
    steps += [x for _ in range(slow_frames) for x in ({"wait": 1 / (FPS * SLOW)}, {"snap": "c04"})]
    steps += [{"press": "cmd+d"}]
    steps += [x for _ in range(slow_frames) for x in ({"wait": 1 / (FPS * SLOW)}, {"snap": "c04"})]
    steps += [{"dt": 1 / FPS}] + film(30, "c04")
    scene["steps"] = steps
    with open(os.path.join(HERE, "top-bar-split-close.json"), "w") as f:
        json.dump(scene, f, indent=1, ensure_ascii=False)
        f.write("\n")


if __name__ == "__main__":
    main()
    write_motion()
    write_walkthrough()
    write_split_close()
