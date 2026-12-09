#!/usr/bin/env python3
"""Turns the frames `zig build snap` drew for qwen4-walkthrough.json into
the walkthrough video: each frame scaled to 1920 wide, a caption bar under
it set in the app's own interface font (Nanosans, from assets/fonts), an
end card, and H.264 at 30 fps with no audio.

    python3 scenes/qwen4-walkthrough-video.py <frames-dir> <out.mp4>   # from apps/nano

Captions come from qwen4-walkthrough-captions.json, keyed by each frame's
snap name ("NNN-c2.png" is caption c2; "NNN-c2-ff.png" also carries the
fast-forward note). Needs Pillow and ffmpeg (FFMPEG, else on PATH).
"""
import json
import os
import re
import subprocess
import sys

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
FONTS = os.path.join(HERE, "..", "assets", "fonts")
WIDTH = 1920
BAR = 132
END_SECONDS = 3.0
# Codegraff Light, sampled from the frames: the window's frame, so the bar
# reads as the window's own bottom edge, and the ink.
PAGE = (234, 229, 220)
INK = (34, 32, 29)
MUTED = (110, 104, 96)


def font(name, size):
    return ImageFont.truetype(os.path.join(FONTS, name), size)


def frames(folder):
    out = []
    for name in os.listdir(folder):
        m = re.match(r"^(\d+)-(.+)\.png$", name)
        if m:
            out.append((int(m.group(1)), m.group(2), os.path.join(folder, name)))
    return sorted(out)


def bar(text, fast, fast_tag):
    img = Image.new("RGB", (WIDTH, BAR), PAGE)
    d = ImageDraw.Draw(img)
    f = font("Nanosans-Medium.ttf", 40)
    x0, y0, x1, y1 = d.textbbox((0, 0), text, font=f)
    d.text((72, (BAR - (y1 - y0)) / 2 - y0), text, font=f, fill=INK)
    if fast:
        t = font("Nanosans-Medium.ttf", 28)
        bx0, by0, bx1, by1 = d.textbbox((0, 0), fast_tag, font=t)
        w, h = bx1 - bx0, by1 - by0
        px, py = 22, 14
        right = WIDTH - 72
        box = (right - w - 2 * px, (BAR - h) / 2 - py, right, (BAR + h) / 2 + py)
        d.rounded_rectangle(box, radius=(box[3] - box[1]) / 2, outline=MUTED, width=2)
        d.text((box[0] + px - bx0, (BAR - h) / 2 - by0), fast_tag, font=t, fill=MUTED)
    return img


def end_card(text, height):
    img = Image.new("RGB", (WIDTH, height), PAGE)
    d = ImageDraw.Draw(img)
    f = font("Nanosans-Medium.ttf", 64)
    x0, y0, x1, y1 = d.textbbox((0, 0), text, font=f)
    d.text(((WIDTH - (x1 - x0)) / 2 - x0, (height - (y1 - y0)) / 2 - y0), text, font=f, fill=INK)
    return img


def main():
    folder, out = sys.argv[1], sys.argv[2]
    with open(os.path.join(HERE, "qwen4-walkthrough-captions.json")) as f:
        spec = json.load(f)
    fps, captions, fast_tag = spec["fps"], spec["captions"], spec["fastTag"]
    shots = frames(folder)
    if not shots:
        sys.exit("no frames in " + folder)
    first = Image.open(shots[0][2])
    pic_h = round(first.height * WIDTH / first.width / 2) * 2
    height = pic_h + BAR
    ffmpeg = os.environ.get("FFMPEG", "ffmpeg")
    enc = subprocess.Popen([
        ffmpeg, "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24",
        "-s", "%dx%d" % (WIDTH, height), "-r", str(fps), "-i", "-",
        "-an", "-c:v", "libx264", "-preset", "slow", "-crf", "20", "-tune", "stillimage",
        "-pix_fmt", "yuv420p", "-movflags", "+faststart", out,
    ], stdin=subprocess.PIPE)
    bars = {}
    for _, name, path in shots:
        fast = name.endswith("-ff")
        key = name[:-3] if fast else name
        if key not in captions:
            sys.exit("no caption for frame " + path)
        if (key, fast) not in bars:
            bars[(key, fast)] = bar(captions[key], fast, fast_tag)
        frame = Image.new("RGB", (WIDTH, height), PAGE)
        pic = Image.open(path).convert("RGB").resize((WIDTH, pic_h), Image.LANCZOS)
        frame.paste(pic, (0, 0))
        frame.paste(bars[(key, fast)], (0, pic_h))
        enc.stdin.write(frame.tobytes())
    card = end_card(captions["end"], height).tobytes()
    for _ in range(round(END_SECONDS * fps)):
        enc.stdin.write(card)
    enc.stdin.close()
    if enc.wait() != 0:
        sys.exit("ffmpeg failed")
    print(out)


if __name__ == "__main__":
    main()
