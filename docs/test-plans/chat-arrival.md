# Desktop reply arrival

Use synthetic transcript frames and the injected NanoUI clock. For text, measure the foreground alpha at a word's byte offset multiplied by the opacity of its node and every ancestor. The panel alone misses a second fade on the glyphs.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CA-1 | Receive the same two words as a stream or a complete answer, with motion enabled or reduced | Both words start at least 65% opaque. Each brightens monotonically, the first leads the second, and both finish by 120 ms. Reduced motion gives full opacity immediately. The final update never restarts the fade. | UI tree | `short reply motion keeps streamed and complete words readable from the first frame` |
| CA-2 | Receive a complete answer, then count updates | The prompt stays opaque. The answer brightens once without moving. Copy answer starts hidden, eases in and finishes by 150 ms. | UI tree | `short reply motion reveals a complete answer once without reflow` |
| CA-3 | Tab through actions during arrival, with and without reduced motion | Copy answer is focusable only when visible. The answer retains its position. | UI tree | `answer copy: short reply motion keeps invisible actions out of the tab order` |
| CA-4 | Load history, reject an invalid append and reset mid-fade | History and the rolled-back answer stay opaque. Reset ends an active fade. | UI tree, failure | `short reply motion skips history and stops on reset` |
| CA-5 | Fill an empty row with Arabic text and an emoji, repeat the update, then remove a later prompt | The first text appears at readable opacity and the earlier reply never animates again. | UI tree | `short reply motion reveals the first text in an empty row once` |
| CA-6 | Switch reduced motion off between answers | The first answer appears fully opaque and the second animates. | UI tree | `short reply motion respects reduced motion on arrival` |
| CA-7 | Deliver one, two or 24 words together | The cubic easing advances seven eighths by its midpoint. The stagger stays bounded and the last word settles by 120 ms. | Rule | `short reply motion eases from readable ink and finishes the word wave by 120ms` |
| CA-8 | Deliver accented text and an emoji | The reveal runs left to right across intact words and retains no completed fades. | Rule | `short reply motion staggers intact words and finishes the last by 120ms` |
| CA-9 | Append a burst during the first word's fade | The existing word keeps its brightness and the new words finish by 120 ms after the append. | Rule | `live streaming reply matches short-answer timing without resetting visible words` |
| CA-10 | Sample the last word at 120 Hz | It never dims as earlier words settle. | Rule | `live streaming reply never dims a word as earlier words finish fading` |
| CA-11 | Append a word after the first three have settled | The first three start readable, brighten in sequence and stay opaque on the later append. | Rule | `ElemVeil staggers multi-word bursts left-to-right and settles once` |
| CA-12 | Open the synthetic greeting and receive a live reply | The greeting is legible on arrival and stays in place through the intermediate and settled captures. | Snap | `apps/nano/scenes/short-reply-motion.json` |
| CA-13 | Quadruple a styled reply from 384 to 1,536 words while only its suffix fades | Median frame work takes less than eight times as long. Untouched gaps and styles survive, and the fade splits the last word at a UTF-8 boundary while scaling the ink and background. | Performance, rule | `applyVeil scales with styled words when only the suffix fades` |
| CA-14 | Append a burst of each length from one to 16 words | At exactly 120 ms the last word has finished fading and no further frame is needed, even when the stagger has fractional steps. | Rule | `live streaming reply releases every burst size at the 120ms deadline` |
| CA-15 | Supply overlapping styles and fades out of byte order | Earlier entries in each input take precedence. Gaps between cuts retain the expected font and alpha. | Rule | `applyVeil keeps the first matching style and fade when both start out of order` |

The isolated Zig checks caught seven of seven mutations. Lowering the
opacity floor, extending the stagger, dropping its final clamp and moving
either range boundary failed immediately. Assuming that styles or fades
always arrive in order survived until CA-15. A separate comparison with
the original implementation matched every output span in 20,000 seeded
cases covering gaps, overlaps, empty ranges and out-of-order runs.
