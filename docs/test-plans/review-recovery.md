# Changes: recover local reviews after restart

`tests_ux_review_edges.zig` uses fresh offscreen apps, temporary data folders and a synthetic engine. Test names omit `ux next: `.

| Id | What the person does | Then | Layer | Test |
|---|---|---|---|---|
| RR-1 | Checks different files, saves a note and leaves a line comment unfinished in two chats sharing a checkout; quits in the second | On restart both the open and parked chat show only their own tick, note and editable draft on the right lines. Review text never went to the engine. A changed file loses its tick. | UI / state | `Changes restores local reviews by chat and host` |
| RR-2 | Reopens the same chat ID and folder on a different device | No review appears there; the other chat on its original device still has its review. | isolation | `Changes restores local reviews by chat and host` |
| RR-3 | After recovery, cancels the draft, deletes the note and unticks the file in one chat; deletes the other chat | Another restart restores neither review, even if the engine lists the deleted ID again. | UI / state | `Changes never revives a cleared or deleted review` |
| RR-4 | Moves one chat to another device and another chat to a different folder, each once open and once parked | Identical files at the new destinations show no earlier reviews, immediately and after restart. | UI / isolation | `Changes never relabels open or parked reviews when chats move` |

The breaker removed the recovery device check: RR-2 failed. RR-4 also exposed a live ownership change before shutdown. The corrected save path checks the original device and folder rather than stamping old drafts with the new chat row.

Recovery is local to the app data directory on normal shutdown, not crash recovery. The snapshot contains notes and drafts, file paths, tick signatures and hashed line anchors, not the reviewed source or patch. Bounds: 4 MiB total, 128 chats, 4,096 ticks and 512 notes per chat; oversized records are skipped.
