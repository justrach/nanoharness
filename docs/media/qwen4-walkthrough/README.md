# Qwen4-35B-A3B local walkthrough

`qwen4-local-walkthrough.mp4`: downloading and running Qwen4-35B-A3B on an
Apple Silicon Mac from Settings → Agents → NanoAttention, then a chat on
`nanoattention/qwen4-35b-a3b`. 1920 × 1272, 30 fps, H.264, no audio,
Codegraff Light.

Every frame is the desktop client's own view code drawn offscreen by
`zig build snap` from a made-up scene (`apps/nano/scenes/qwen4-walkthrough.json`).
The engine's replies are synthetic: nothing is downloaded, and the chat's
prompt and reply are written into the scene. The download's two stretches
marked "Sped up in this video" run at 4.5× (0.15 s of the app's time per
frame), so the card's 2-second status poll lands every 12 frames.

## Regenerate

From `apps/nano` in the checkout, on a Mac (Pillow and ffmpeg installed):

```bash
python3 scenes/qwen4-walkthrough-gen.py   # writes qwen4-walkthrough.json and -captions.json
../../scripts/heavy-build.sh zig build snap -- scenes/qwen4-walkthrough.json /tmp/qwen4-frames
FFMPEG=/opt/homebrew/bin/ffmpeg python3 scenes/qwen4-walkthrough-video.py /tmp/qwen4-frames \
  ../../docs/media/qwen4-walkthrough/qwen4-local-walkthrough.mp4
```

Use an empty frames folder: the video script takes every `NNN-<caption>.png`
in it. The scene's `expect` steps fail the snap run if a beat doesn't draw
what its caption says.

If a change to the card moves its controls or the poll's timing, the run
fails on an `expect`; the numbers to adjust are at the top of
`scenes/qwen4-walkthrough-gen.py` (`POINTS`, `FIRST_POLL_C2`,
`FIRST_POLL_C4`). Rendering with `--stills <scene.json>` writes one frame
per stretch, which is quicker for measuring where controls are; its poll
timing differs from the filmed run, so check the timing on a full run.
