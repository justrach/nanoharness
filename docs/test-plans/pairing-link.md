# Pairing from a phone

An invitation opens a review of a computer already in the current workspace.
It identifies a host and an invitation. It carries no account credentials,
public key, comparison code, relay address or permission. Sending an offer
and confirming it on the computer remain separate user actions.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| PL-1 | Generates a link for the current host and invitation | Both IDs use 1–64 ASCII letters, digits, underscores or hyphens. Invalid IDs and short output buffers produce no link. | Zig and shared vectors | `direct control pairing links match the phone's shared vectors` |
| PL-2 | Opens the link on iOS | The phone reads the same two IDs and rejects malformed or ambiguous links. | Swift and shared vectors | `ParityTests.testPairingLinks` |
| PL-3 | Opens a link with other computers or phones in the workspace | Only the exact host ID of a computer in that workspace matches. | Swift | `ParityTests.testPairingLinkResolvesOnlyTheNamedWorkspaceHost` |
| PL-4 | Starts an invitation and chooses Copy pairing link | Scan instructions and manual pairing are available. Copy writes just the host and invitation, and neither confirms nor grants control. | Desktop UI, both window sizes | `direct control pairing copies only a live invitation (light)` and `(dark)` |
| PL-5 | Scans the displayed code | The rendered QR decodes to `harness://pair?host=fixture&invite=fixture-invitation`. No confirmation is offered yet. | Snap + independent QR reader | `scenes/settings-pairing.json` |
| PL-6 | Follows the link on a phone, then taps Send | Review shows the selected computer. Only Send reveals the comparison code. The phone has no Confirm button. | iOS UI | `DirectControlPairingUITests.testPairingLinkOpensHostReviewAndWaitsForSend` |
| PL-7 | Sends after the computer replaced the invitation, then retries with the current link | A mismatch stops before key access. A matching challenge results in one signed offer on the selected relay. | Swift fake relay | `RelayCallerTests.testPairingLinkBindsTheFreshChallengeBeforeReadingTheKey` |
| PL-8 | Leaves the invitation open as an offer arrives, then sees the invitation end | The comparison appears at least five times faster than the one-second comparison refresh. The shortcut disappears at comparison and stays gone after expiry. | Desktop UI, simulated time | `direct control pairing detects offers at least five times faster than the comparison refresh` |
| PL-9 | Opens the phone’s Pair a device list | A paste option sits alongside manual host selection without presenting Send. | iOS UI | `DirectControlPairingUITests.testPairingOffersPasteAlongsideManualHostSelection` |
| PL-10 | Uses a 64-byte host ID and a 64-byte invitation ID together | The entire 156-byte link round-trips at the inclusive upper bound. | Shared vectors | `direct control pairing links match the phone's shared vectors` and `ParityTests.testPairingLinks` |

Keep the existing pairing tests for manual selection, idle polling, cancellation,
replacement during a press, status failure, code mismatch, revocation and
separate action consent. The scene and phone demo use only synthetic devices.
The demo never contacts a relay. The fake relay exercises actual RPC frames.
