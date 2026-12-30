#!/usr/bin/env python3
"""Writes the Qwen4-35B-A3B walkthrough scene and its captions (synthetic
data only): Settings > Agents > NanoAttention, the in-app weights download
with a pause and a resume, the server switch, and a chat on the model.

    python3 scenes/qwen4-walkthrough-gen.py   # from apps/nano

Filmed at 30 fps ("record": true), a frame per snap. Each snap's name is
its caption's key (qwen4-walkthrough-captions.json); a name ending in "-ff"
is a frame of the download played faster than real time, and the video
says so on that frame. Nothing is downloaded: the engine's replies are made
up, and the download's progress follows the engine's own rules
(crates/engine/src/model_download.rs): four files at a time, in the
manifest's order, the file last begun named while it downloads.
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
FPS = 30
# A download frame's simulated length: 0.15 s a frame at 30 fps is 4.5x, and
# the card's 2-second poll lands every POLL_FRAMES filmed frames.
FF_DT = 0.15

WEIGHTS = "/Users/demo/.harness/models/qwen4-35b-a3b-mlx-4bit"
GB = 1_000_000_000

CAPTIONS = {
    "c0": "Open Settings → Agents to find the NanoAttention card",
    "c1": "Qwen4-35B-A3B runs locally on Apple Silicon",
    "c2": "Download the weights and the DFlash2 draft in the app, about 33 GB",
    "c3": "Pause and resume: a download picks up where it stopped",
    "c4": "The download continues from where it paused",
    "c5": "Each file is checked, then the card shows the weights folder and the draft",
    "c6": "Turn on the local server",
    "c7": "Back in a chat, the model is nanoattention/qwen4-35b-a3b",
    "end": "Find it in Settings → Agents → NanoAttention",
}
# Shown beside the caption on every "-ff" frame.
FAST_TAG = "Sped up in this video"


def manifest_files():
    with open(os.path.join(REPO, "crates", "engine", "manifests", "qwen4.json")) as f:
        m = json.load(f)
    return [(f["path"], f["size"]) for p in m["parts"] for f in p["files"]]


FILES = manifest_files()
TOTAL = sum(size for _, size in FILES)


def current_file(done):
    """The file the engine names at `done` bytes: four files at once, each
    getting an equal share, in the manifest's order. A file that starts is
    named; when one ends, the first still downloading is."""
    active, nxt, have, cur = [], 0, 0, None
    while True:
        while len(active) < 4 and nxt < len(FILES):
            active.append([nxt, FILES[nxt][1]])
            cur = FILES[nxt][0]
            nxt += 1
        if not active:
            return cur
        step = min(left for _, left in active)
        if have + step * len(active) > done:
            return cur
        have += step * len(active)
        for a in active:
            a[1] -= step
        ended = [a for a in active if a[1] == 0]
        for a in ended:
            active.remove(a)
            if active:
                cur = FILES[active[0][0]][0]


def last_to_finish():
    return current_file(TOTAL - 1)


def flint_status(download, **kw):
    s = {
        "platformSupported": True, "ramSupported": True, "ramTier": "optimal", "totalRamGb": 128, "minRamGb": 32,
        "recommendedContext": 65536, "maxContext": 131072, "estimatedFootprintGb": 28,
        "modelKind": "flint", "modelId": "flint",
        "binaryAvailable": True, "flintBinaryAvailable": True, "nanoBinaryAvailable": True,
        "checkpointDir": "/Users/demo/models/flint-int4", "checkpointValid": False,
        "checkpointHint": "Checkpoint folder not found: /Users/demo/models/flint-int4",
        "flintCheckpointDir": "/Users/demo/models/flint-int4", "flintCheckpointValid": False,
        "flintCheckpointHint": "Checkpoint folder not found: /Users/demo/models/flint-int4",
        "inklingCheckpointDir": "/Users/demo/models/inkling-2-mini", "inklingCheckpointValid": False,
        "inklingCheckpointHint": "Checkpoint folder not found: /Users/demo/models/inkling-2-mini",
        "qwen4CheckpointDir": WEIGHTS, "qwen4CheckpointValid": False,
        "qwen4CheckpointHint": "Checkpoint folder not found: " + WEIGHTS,
        "qwen4DraftDetected": False,
        "state": "stopped", "context": 65536,
        "downloads": [download],
    }
    s.update(kw)
    return s


def dl(state, done=0, current=None):
    return {"model": "qwen4", "state": state, "bytesDone": done, "bytesTotal": TOTAL,
            "currentFile": current, "destination": WEIGHTS, "error": None, "retryable": False}


def downloading(gb):
    done = int(gb * GB)
    return flint_status(dl("downloading", done, current_file(done)))


# Where the download is at each 2-second poll; Pause is pressed after the
# last of BEFORE_PAUSE, and the engine stops at PAUSED_GB.
BEFORE_PAUSE = [1.7, 3.6, 5.5, 7.4, 9.3, 11.2]
PAUSED_GB = 12.6
AFTER_RESUME = [14.5, 16.4, 18.3, 19.9, 21.6, 23.4, 25.3, 27.2, 29.1, 31.0, 32.6]

READY = dict(qwen4CheckpointValid=True, qwen4CheckpointHint="", qwen4DraftDetected=True)
COMPLETE = flint_status(dl("complete", TOTAL), **READY)
RUNNING = flint_status(dl("complete", TOTAL), state="running", modelKind="qwen4", modelId="qwen4-35b-a3b",
                       checkpointDir=WEIGHTS, checkpointValid=True, checkpointHint="",
                       endpointUrl="http://127.0.0.1:8080/v1/chat/completions", **READY)

QWEN4 = "nanoattention/qwen4-35b-a3b"
MODELS = [
    {"id": QWEN4, "label": QWEN4, "description": "Local · NanoAttention", "billing": "local", "reasoningLevels": []},
]

PROMPT = "Write an LRU cache in Python with get and put, both O(1)."
REPLY = (
    "Here is one built on `OrderedDict`, which keeps keys in the order they were last used:\n\n"
    "```python\n"
    "from collections import OrderedDict\n\n"
    "class LRUCache:\n"
    "    def __init__(self, capacity):\n"
    "        self.capacity = capacity\n"
    "        self.items = OrderedDict()\n\n"
    "    def get(self, key):\n"
    "        if key not in self.items:\n"
    "            return -1\n"
    "        self.items.move_to_end(key)\n"
    "        return self.items[key]\n\n"
    "    def put(self, key, value):\n"
    "        self.items[key] = value\n"
    "        self.items.move_to_end(key)\n"
    "        if len(self.items) > self.capacity:\n"
    "            self.items.popitem(last=False)\n"
    "```"
)


# `--stills`: one frame per stretch of film, the same simulated time, to
# check the steps and measure points quickly.
STILLS = "--stills" in sys.argv


def frames_of(name, count, dt):
    if STILLS:
        return [{"wait": count * dt}, {"snap": name}] if count else []
    out = []
    for _ in range(count):
        out += [{"wait": dt}, {"snap": name}]
    return out


def film(name, seconds, dt=1 / FPS):
    """`seconds` of video: a frame every 1/FPS, each `dt` of simulated time."""
    return frames_of(name, round(seconds * FPS), dt)


# Filmed frames between two of the card's polls at FF_DT: 2 s is 13.3
# frames, one of which is the unfilmed frame that delivers the reply.
POLL_FRAMES = 12


def ff(name, polls, first):
    """The download played faster: `polls` of the card's 2-second polls,
    the first on filmed frame `first` (measured on this scene's frames),
    ending half way to the next."""
    frames = first + (polls - 1) * POLL_FRAMES + POLL_FRAMES // 2
    return [{"dt": FF_DT}] + frames_of(name + "-ff", frames, FF_DT) + [{"dt": 1 / FPS}]


# The filmed frame of each fast stretch on which its first poll lands.
FIRST_POLL_C2 = 11
FIRST_POLL_C4 = 6

# How far down the page the card is, in points, and in how many ticks.
SCROLL = 400
SCROLL_TICKS = 20
# Where the pointer rests before each click, in window points, measured on
# frames of this scene (`--stills`) once scrolled.
POINTS = {
    "qwen4": [694, 297], "download": [628, 470], "pause": [594, 471], "switch": [1077, 135], "back": [58, 66],
}
# How long the pointer rests on a control before its click: under the
# half second after which a tip shows (view_tooltip.zig).
HOVER = 0.35
# Where the pointer goes after a click, so no tip covers the card.
AWAY = [1240, 740]


def steps_of(pt):
    steps = []
    # Settings > Agents, the NanoAttention card further down, Flint INT4 chosen.
    steps += [{"expect": "NanoAttention"}, {"expect": "Flint INT4"}, {"expectNot": "Downloading"}]
    steps += film("c0", 2.0)
    # Down the page to the card, a wheel tick a frame.
    for _ in range(SCROLL_TICKS):
        steps += [{"scroll": [1100, 500, -SCROLL / SCROLL_TICKS]}] + film("c0", 1 / FPS)
    steps += film("c0", 0.6)
    # 1. Qwen4-35B-A3B in the Model control.
    steps += [{"hover": pt["qwen4"]}] + film("c1", HOVER) + [{"click": "Qwen4-35B-A3B"}, {"hover": AWAY}]
    steps += film("c1", 0.2) + [{"expect": "Weights needed"}, {"expect": "Download weights"},
                                 {"expect": "about 32 GB"}]
    steps += film("c1", 3.0)
    # 2. Download weights: its tip says what it fetches, then the click.
    steps += [{"hover": pt["download"]}] + film("c2", 2.6)
    steps += [{"expect": "about 33 GB"}]
    steps += [{"click": "Download weights"}, {"hover": AWAY}] + film("c2", 0.4)
    steps += [{"expect": "Downloading weights"}, {"expect": "of 32.9 GB"}, {"expect": "Pause"},
              {"expectNot": "Download weights"}]
    steps += ff("c2", len(BEFORE_PAUSE), FIRST_POLL_C2)
    steps += [{"expect": "Downloading model-0000"}, {"expect": "%s GB of 32.9 GB" % BEFORE_PAUSE[-1]}]
    # 3. Pause, then Resume. The pointer rests on the button first.
    steps += [{"hover": pt["pause"]}] + film("c3", HOVER) + [{"click": "Pause"}, {"hover": AWAY}]
    steps += film("c3", 0.2) + [{"expect": "Paused at %s GB of 32.9 GB" % PAUSED_GB}, {"expect": "Resume"},
                                 {"expectNot": "Downloading weights"}]
    steps += film("c3", 2.6)
    steps += [{"hover": pt["pause"]}] + film("c3", HOVER) + [{"click": "Resume"}, {"hover": AWAY}]
    steps += film("c3", 0.4) + [{"expect": "Downloading weights"}, {"expect": "%s GB of 32.9 GB" % PAUSED_GB}]
    steps += film("c3", 0.8)
    # The rest of the download, then the last file's check and the end.
    steps += ff("c4", len(AFTER_RESUME), FIRST_POLL_C4)
    steps += [{"expect": "%s GB of 32.9 GB" % AFTER_RESUME[-1]}]
    # The ff ends half way between polls, so the next (the last file's
    # check) lands about a second in, and the one after (complete) 2 s
    # later: each is on screen at the end of its window.
    steps += film("c5", 2.05) + [{"expect": "Verifying " + last_to_finish()}, {"expect": "Verifying weights"}]
    steps += film("c5", 2.05) + [{"expect": "DFlash2 draft detected"}, {"expect": "Off"},
                                  {"expectNot": "Download weights"}, {"expectNot": "Pause"},
                                  {"expectNot": "Verifying"}]
    steps += film("c5", 3.0)
    # 5. The server switch.
    steps += [{"hover": pt["switch"]}] + film("c6", HOVER) + [{"clickAt": pt["switch"]}, {"hover": AWAY}]
    steps += film("c6", 0.3) + [{"expect": "Running"}, {"expect": "Active in Graff as " + QWEN4}]
    steps += film("c6", 3.6)
    # 6. Back to the chats: the chat on the model.
    steps += [{"hover": pt["back"]}] + film("c7", HOVER) + [{"click": "Back"}, {"hover": AWAY}]
    steps += film("c7", 0.8)
    steps += [{"expect": "LRU cache in Python"}, {"expect": "popitem(last=False)"}, {"expect": QWEN4}]
    steps += film("c7", 1.2)
    # Up the transcript to the prompt, a wheel tick a frame.
    for _ in range(12):
        steps += [{"scroll": [1100, 400, 20]}] + film("c7", 1 / FPS)
    steps += [{"expect": "both O(1)"}]
    steps += film("c7", 4.2)
    return steps


def scene(pt):
    return {
        "comment": "Qwen4-35B-A3B walkthrough, written by qwen4-walkthrough-gen.py. Synthetic engine replies; nothing is downloaded.",
        "width": 1280, "height": 760, "dark": False, "scale": 2, "surface": "opaque", "record": True,
        "workspaceScope": "local", "openSettings": "harnesses",
        "transcriptCompactMode": True,
        "devices": [{"id": "dev-syn", "name": "Studio"}],
        "spaces": [{"id": "s", "deviceId": "dev-syn", "path": "/Users/demo/projects/fieldnotes", "gitDetected": True}],
        "chats": [
            {"id": "a", "deviceId": "dev-syn", "title": "LRU cache in Python", "archived": False, "spaceId": "s",
             "config": {"harness": "graff", "model": QWEN4}, "lastMessageAt": "2026-12-01T10:00:00Z"},
            {"id": "b", "deviceId": "dev-syn", "title": "Sketch the field notes schema", "archived": False, "spaceId": "s",
             "config": {"harness": "graff", "model": QWEN4}, "lastMessageAt": "2026-11-30T10:00:00Z"},
        ],
        "harnesses": [{"id": "graff", "name": "graff", "enabled": True}],
        "models": MODELS,
        "open": "a",
        "transcripts": {"a": [
            {"id": "u1", "role": "user", "parts": [{"id": "p", "kind": "text", "text": PROMPT}]},
            {"id": "a1", "role": "assistant", "status": "complete", "parts": [{"id": "p", "kind": "text", "text": REPLY}]},
        ]},
        "replies": {
            "FocusChat": {}, "WatchDocMessages": [], "ListProjectActions": {"actions": []},
            "ListHarnesses": [{"id": "graff", "name": "graff", "installed": True, "canInstall": False, "enabled": True,
                               "supportsSteering": True, "steeringMode": "step-boundary", "reasoningLevels": ["medium", "high"]}],
            "ListModels": MODELS,
            "GetKeepAwake": {"enabled": False, "supported": False},
            # The card's first status, then one per 2-second poll.
            "GetNativeFlintStatus": {"$seq":
                [flint_status(dl("not_downloaded"))]
                + [downloading(g) for g in BEFORE_PAUSE]
                + [downloading(g) for g in AFTER_RESUME]
                + [flint_status(dl("verifying", TOTAL, last_to_finish())), COMPLETE]},
            # Download weights, then Resume: the engine's word straight after
            # it starts, before any file has begun.
            "StartNativeModelDownload": {"$seq": [
                flint_status(dl("downloading", 0)),
                flint_status(dl("downloading", int(PAUSED_GB * GB))),
            ]},
            "PauseNativeModelDownload": flint_status(dl("paused", int(PAUSED_GB * GB))),
            "CancelNativeModelDownload": flint_status(dl("not_downloaded", int(PAUSED_GB * GB))),
            "StartNativeFlint": RUNNING,
        },
        "steps": steps_of(pt),
    }


def main():
    out = os.path.join(HERE, "qwen4-walkthrough.json")
    if STILLS:
        out = sys.argv[sys.argv.index("--stills") + 1]
    with open(out, "w") as f:
        json.dump(scene(POINTS), f, indent=1, ensure_ascii=False)
        f.write("\n")
    with open(os.path.join(HERE, "qwen4-walkthrough-captions.json"), "w") as f:
        json.dump({"fps": FPS, "fastTag": FAST_TAG, "captions": CAPTIONS}, f, indent=1, ensure_ascii=False)
        f.write("\n")


if __name__ == "__main__":
    main()
