# Computer Use under backpressure and Stop

Run `../../scripts/heavy-build.sh zig build test -Dtest-filter="cua queue"` from `apps/nano`. No desktop apps, network, system permissions, or real captures are required. The socket tests use anonymous socket pairs and the native event loop. The send timeout only bounds regressions that would otherwise hang the test. The tests withhold reads until the sender returns.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CQ-1 | Stops while a read or action is queued, then resumes before execution | Each old call stays cancelled. A new call on the same connection is eligible. | Host and synthetic deferred backend | `cua queue Stop cancels admitted tools even across Resume` |
| CQ-2 | Stops after capture but before delivery, then resumes | The caller gets one error with its original ID. No captured data reaches the wire or activity log. | Reply and synthetic sink | `cua queue Stop withholds in-flight read results after Resume` |
| CQ-3 | Stops and resumes with an admitted macOS screenshot waiting | The job fails with a Stop error before even validating the synthetic invalid PID. | macOS worker | `cua queue macOS screenshot checks Stop before target resolution` |
| CQ-4 | One client stops reading mid-response, another asks for a reply, and the first resumes | Both stay connected. The other client receives its own reply immediately, and the first receives every byte and newline in order through writable callbacks. | Socket and event loop | `cua queue a stalled reader cannot block another client or lose partial replies` |
| CQ-5 | One client never reads many large responses | The server disconnects that client before buffering more than 32 MiB, releases its input claim, and keeps the other connection usable. | Socket and policy | `cua queue overflow disconnects only the stalled client` |
| CQ-6 | Connects a socket that can accept only part of a response | The server sets nonblocking mode on the descriptor before any write. On macOS the per-send flag alone still waited for each send timeout. | Socket flags | `cua queue adopted socket is nonblocking before the first partial write` |
| CQ-7 | Stops, resumes and grants the same connection input again | The macOS input gate allows the fresh click and still refuses the old one. | Input gate with synthetic replies | `cua queue Resume cannot revive old input from the same actor` |
| CQ-8 | Sends a turn handshake while an earlier response is waiting, followed by empty and Arabic replies | The client receives the complete first line, acknowledgement and later lines in order. It can still receive another reply. | Socket and event loop | `cua queue turn handshake stays between earlier and later replies` |

The changes affect transport and backend execution. Existing Stop UI and admission tests in `tests_ui_cua.zig` and `tests_cua.zig` complement these checks.

## Breaker results

Eight mutations tried, eight killed, zero surviving. Each change was applied alone and restored after the run. The last two survived the original six tests. Both failed with the added cases. The unmodified implementation passed all eight cases in 20 consecutive runs on macOS.

| Mutation | Caught by |
|---|---|
| Check Stop only for actions in the worker | CQ-3 |
| Leave the Stop generation unchanged | CQ-1, CQ-2, CQ-3 |
| Deliver completed results regardless of Stop | CQ-2 |
| Clear nonblocking mode during socket adoption | CQ-6 |
| Omit the first byte of each queued suffix | CQ-4 |
| Ignore pending bytes when checking the queue bound | CQ-5 (debug capacity assertion) |
| Remove the Stop check at the input gate | CQ-7 |
| Disconnect instead of queuing the turn acknowledgement | CQ-8 |

The extra sequences exercised a renewed input grant on the same connection and a handshake during a stalled write. Neither exposed a defect in the unmodified implementation. No input events were posted or screens captured.
