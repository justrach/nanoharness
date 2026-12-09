# Test plan: the phone says only what the host said

A review of the iOS app (`apps/ios/Harness`) against the desktop found places
where the phone shows something the host did not say. Each claim was checked
against the code first.

| # | Claim | Held? | Evidence |
|---|---|---|---|
| 1 | An answer to an agent's question reads "Answered" on the phone whatever the host did with it | Yes | `QuestionPanel.advance()` (`Composer/ComposerView.swift`) sets `submittedSummary` the moment it sends, and `answeredSummaryCard` draws a check and "Answered" from then on. Nothing on the phone reads the host's status for the command: the host writes `status` and `resolution` into the doc's `commands` ledger (`crates/doc` `set_command_status`), but `SessionStore` reads that ledger only for runs and steers (`undeliverable`, `reissueDeadSends`). A rejected, expired, superseded or cancelled answer keeps "Answered" until the question closes; the settled transcript chip (`InputChipView`) shows the question's header whoever answered, or nobody. The desktop waits, keeps or gives the answer back on the same statuses (`apps/nano/src/question_outcome.zig` `decide`), pinned in `protocol/desktop/question-outcomes.json`; nothing under `apps/parity/` covered the phone. |
| 2 | An agent's MCP server proposal can be answered from the phone | Phone: yes. Host: no, it already refuses | Phone: `UserInputQuestion` drops `mcpProposal` and `requiresHumanUi`, so `QuestionPanel` offers Add and Don't add, and the Approve quick action (`QuickActions.approval`, `Views/DuoLaptop.swift`) answers the first option, Add. Host: `DocHost::answer_mcp_proposal` (`crates/engine/src/doc_host.rs`) refuses any answer or dismissal that didn't arrive from this computer's app (`Arrival::LocalApp` and the host's own device id) with `answerRefusals.remote`, routed by the request id's `mcp-proposal-` prefix. Covered on `main` by `another_device_cannot_approve_a_proposal`, `another_device_cannot_approve_a_proposal_through_a_relayed_queue_command` and `a_relayed_dismissal_of_a_proposal_is_refused_and_leaves_it_open` (`crates/engine/tests/mcp_propose.rs`). So no host-side failing test is added; the defect is the phone offering an answer the host will refuse, and then saying "Answered". |
| 3 | Tool summaries and outcome chips disagree with the shared vectors | Yes | The vectors are `protocol/desktop/rules.json` (`toolChip`, `toolGroupSummary`, `toolOutcome`); the Rust and Zig runners run them, the phone ran none of them. The phone keeps no tool output (`SessionStore.partFrom` stores only its byte count), so it can't tell Blocked or No match from Failed: every error is drawn "Failed" in the danger colour (`ToolChipRow`). Its own summary (`toolGroupSummary`, `Transcript/TranscriptRows.swift`) and chip words (`RenderToolCall.chipLabel/chipDetail`) differ; the failing cases are listed under TR-1..TR-3 below. |
| 4 | Codegraff Light on the phone drifted from the desktop | Yes | The shared source is `protocol/desktop/theme.json`, which the Zig runner checks against `apps/nano/themes.json`. The phone's copy, `apps/ios/Harness/Theme/themes.json`, still has the earlier Light palette (its header says it is generated from `crates/theme`, which no longer exists). Codegraff Dark matches. The tokens that differ are listed under TH-1. |

## Rules

Shared rules are data both runners read, and pure functions both sides call:

- `apps/parity/vectors/question-outcomes.json` (new): the phone's card for its
  own answer or Cancel question from the host's ledger status, how the ledger
  is read, and what the settled chip says. Swift:
  `QuestionOutcomes.outcome(for:questionOpen:host:now:)`, `.commands(in:)`,
  `.latest(for:deviceId:in:)`, `.chipStatus(...)`, `.card(...)`. Zig: the
  desktop's `question_outcome.decide` and `parseStatus` must give the same
  wait, applied or reopen for each status (`parity_host_outcomes.zig`).
- `apps/parity/vectors/mcp-proposal-phone.json` (new): which question is a
  proposal card (shared: the desktop's `transcript.zig` parse of
  `mcpProposal`), which the phone may answer (phone only), the phone card's
  words, how the propose tool's result is found and read. Swift:
  `McpProposalPhone`. Outcome texts are read from
  `protocol/desktop/mcp-propose.json` `replies`, so a desktop rewording fails
  the phone's runner.
- `protocol/desktop/rules.json` (extended: `toolStatusWords`,
  `toolStatusTones`): the phone now runs `toolChip`, `toolGroupSummary` and
  `toolOutcome` too. Swift: `ToolOutcomeKind`, `RenderToolCall.chipLabel`,
  `chipDetail`, `toolGroupSummary`. Zig: `activity_card.statusWord` and
  `statusTone` against the new keys (`parity.zig`).
- `protocol/desktop/theme.json`: the phone's Codegraff variants against it,
  and against `apps/nano/themes.json` for the roles the vector doesn't list.

## Plan

Layers: rule (pure function or vector), decode (stored or relayed doc data),
view model (the card a chat shows, from transcript and ledger), UI (demo app,
`HarnessUITests`, `-phoneSplit off`). Swift tests named `testHostOutcomes…`
are in `apps/ios/HarnessTests/ParityTests+HostOutcomes.swift` (an extension
of `ParityTests`, so `parity.yml` runs them); the rest of the Swift unit tests
are in `HostOutcomesTests.swift`; UI tests in `HostOutcomesUITests.swift`.

### Question outcomes

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| QO-1 | The phone's answer is pending, has no status, or has a status this app doesn't know (`accepted`, `""`, `APPLIED`, a number) | "Waiting for MacBook Pro" / "MacBook Pro hasn't confirmed your answer yet."; never done. The desktop waits on the same statuses | rule, vector | `testHostOutcomesAnAnswerReadsAsTheHostSaid`, `testHostOutcomesNoUnconfirmedOrUnknownStatusReadsAsDone`; Zig `host outcomes vector: the desktop waits, keeps or gives back an answer as the phone does` |
| QO-2 | The host applies it, before or after the question closes | "Answered" / "MacBook Pro took your answer." | rule, vector | `testHostOutcomesAnAnswerReadsAsTheHostSaid` |
| QO-3 | The host rejects (with or without a reason, blank reason), expires, supersedes or cancels it while the question is open | The answer comes back to send again, with the host's words ("MacBook Pro didn't take your answer: synthetic reason. It's still here to send again."); the reason is trimmed of spaces and a closing period | rule, vector | same |
| QO-4 | Any of those after the question closed (two devices answered, the turn ended) | "Question closed" / "The question closed on MacBook Pro before your answer was used."; nothing offered again | rule, vector | same; `testTwoDevicesAnswerAndThisOneLoses` |
| QO-5 | Sent offline; still pending locally past its `expiresAt` (inclusive) | Reads as expired: given back while open, closed once the host moved on | rule, vector | same; `testAnAnswerSentOfflineThatExpiredWhileTheQuestionIsOpenIsGivenBack`, `testAnAnswerSentOfflineAfterTheHostMovedOnReadsAsClosed` |
| QO-6 | The same for Cancel question | "Question cancelled", "Not cancelled" with the desktop's remedies; unknown status waits | rule, vector | same |
| QO-7 | The host's name is unknown, or padded | "your computer" / "Your computer…"; trimmed | rule, vector | same |
| QO-8 | The ledger holds runs, steers, rows without an id or request id, legacy rows with the kind only in the payload, a newer host's extra fields | Only answers and dismissals are read, in ledger order, each with its labels, status and resolution as written | decode, vector | `testHostOutcomesTheLedgerReadsAnswersAndDismissalsOnly` |
| QO-9 | Several commands for one request | This device's newest by `issuedAt` decides, not list order; other devices' and other requests' don't | rule | same; `testTheNewestAnswerFromThisDeviceDecides`, `testAnotherRequestsCommandsDontDecide` |
| QO-10 | The host's outcome arrives before the transcript shows the answer (applied, question part still open) | Answered, not reopened | view model | `testTheHostsOutcomeArrivingBeforeTheTranscriptCatchesUpReadsAsAnswered` |
| QO-11 | The question part closes before the host's status for this answer arrives | Still waiting, not done | view model | `testTheQuestionClosingBeforeTheHostsStatusArrivesIsNotSuccess` |
| QO-12 | A turn ends with the question unanswered | No answer card; the chip says "Closed" | view model | `testATurnThatEndsWithTheQuestionUnansweredHasNoAnswerCardAndAClosedChip` |
| QO-13 | The settled chip, whoever answered | "Answered" (here), "Answered on MacBook Pro", "Answered on another device", "Cancelled", or "Closed" (no applied command, an unknown status, another request's); open stays "Awaiting your answer…" | rule, vector | `testHostOutcomesTheQuestionChipSaysWhoAnswered` |
| QO-14 | The app restarts with a rejected answer in the doc | The same card, read from the synced ledger (a Loro snapshot round trip) | state | `testAnAnswerCardSurvivesARestartBecauseItIsReadFromTheDoc` |
| QO-15 | VoiceOver on the card | One element: "{title}. {detail}" | rule | `testTheCardReadsAsOneSentenceToVoiceOver` |
| QO-16 | A proposal the phone once answered | No answer card (the proposal card shows; nothing offers to send Add again) | view model | `testAProposalNeverGetsAnAnswerCard` |

### MCP server proposals

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| MP-1 | A question carries `mcpProposal` as an object | It is the proposal card on both apps; the phone reads its servers, scope, saved-to path and reason | rule, vector | `testHostOutcomesAProposalIsNeverAnsweredFromThePhone`; Zig `host outcomes vector: the desktop draws the proposal card on exactly the questions the phone reads as one` |
| MP-2 | A request id starting `mcp-proposal-` (case as the engine matches), with or without a readable card field; or a card under another id | The phone never answers it | rule, vector | same |
| MP-3 | An ordinary question, even headed "Add an MCP server?" | Answered as before | rule, vector | same; `testAStoredQuestionWithoutTheNewFieldsDecodesAndIsAnsweredAsBefore` |
| MP-4 | Approve on the Duo's quick actions with a proposal open | Nothing to approve (it would answer Add) | rule | `testQuickApproveNeverAnswersAProposal` |
| MP-5 | Which tool call is the agent's propose call | `mcp` with tool `propose_mcp_server` on any server, or `unknown` named `propose_mcp_server` or `mcp__…__propose_mcp_server`; nothing else | rule, vector | `testHostOutcomesTheProposeToolIsFoundByItsName` |
| MP-6 | The host's outcome, from the propose tool's result once the question closed | added, declined, timed out, withdrawn (stopped or turn ended), failed; open is waiting whatever the result says; no result, unknown words, an "added" text marked as an error, or added words not at the start are unknown, never added | rule, vector | `testHostOutcomesAProposalShowsTheHostsOutcome` |
| MP-7 | The card's words | Exactly the vector's, host named, no em dash; its title is the desktop's header | rule, vector | `testHostOutcomesTheProposalCardsWordsNameTheHost` |
| MP-8 | An open proposal | Read-only card: servers, "Waiting for an answer on MacBook Pro", "Only MacBook Pro can add this server, because adding it runs a program on that computer. Answer it there."; VoiceOver reads it as one sentence | view model | `testAnOpenProposalIsAReadOnlyCardNamingTheHost` |
| MP-9 | The host decides while the phone's card is open | The card changes to the outcome; the host-only line goes | view model | `testAProposalDecidedOnTheHostWhileTheCardIsOpenShowsTheOutcome` |
| MP-10 | Closed with no result | "Closed on MacBook Pro. Check there whether it was added." | view model | `testAProposalClosedWithNoResultSaysSoAndNeverAdded` |
| MP-11 | The result sits before or after the question in its entry; another turn's call | Found in the same entry either side; never from another entry | view model | `testTheProposeResultIsFoundBeforeOrAfterTheQuestion` |
| MP-12 | An older host's proposal without the card field | Still the read-only card, with no summary | view model | `testAProposalWithoutItsCardFieldIsStillReadOnly` |
| MP-13 | Stored or relayed data | An old question decodes as before; a proposal with a newer host's extra fields decodes with its card | decode | `testAStoredQuestionWithoutTheNewFieldsDecodesAndIsAnsweredAsBefore`, `testARelayedProposalDecodesWithItsCard` |
| MP-14 | Another device answers or dismisses a proposal, in the doc or through the relay | The host refuses it in the other-device words and nothing is added (already on `main`) | host | `crates/engine/tests/mcp_propose.rs`: `another_device_cannot_approve_a_proposal`, `another_device_cannot_approve_a_proposal_through_a_relayed_queue_command`, `a_relayed_dismissal_of_a_proposal_is_refused_and_leaves_it_open` |
| MP-15 | An ordinary chat | No proposal card | view model | `testAnOrdinaryQuestionHasNoProposalCard` |

### Tool rows

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| TR-1 | Each `toolChip` case | The phone's label and detail match. Failing today: an exec command's whitespace (`cargo test --workspace`), applyPatch ("workspace", or its path; the phone says "0 files"), a search with a path ("TODO in src"), `Agent: …`, `Agent`, `Jev: …`, `Compact context`, `Load tools`, `mcp__seatmap__list_seats` | rule, vector | `testHostOutcomesToolChipsReadAsTheDesktopVectorSays` |
| TR-2 | Each `toolGroupSummary` case | Failing today: "Edited 3 files" (distinct paths; phone 4), "Searched 3 times · fetched 1 page" (phone "4 searches"), "Updated todos", "Called 2 tools", and "Ran 3 commands · 1 blocked · 1 no match · 1 failed" | rule, vector | `testHostOutcomesToolGroupSummariesReadAsTheDesktopVectorSays` |
| TR-3 | Each `toolOutcome` case, decoded from the doc with its output | ok, blocked, noMatch, failed as the desktop says. Failing today: every blocked and no-match case (the phone keeps no output) | rule, decode, vector | `testHostOutcomesAToolCallsOutcomeIsClassifiedAsTheDesktopVectorSays`, `testARelayedToolOutputIsKeptForItsOutcome` |
| TR-4 | A row's status word and tone | "Running", "", "Blocked", "No match", "Failed"; only Failed in danger. The desktop's activity card agrees | rule, vector | `testHostOutcomesAToolRowsStatusWordAndToneMatchTheDesktop`; Zig `rules: host outcomes, a tool row's status word and tone, which the phone shares` |
| TR-5 | A stored tool error without output | Failed (as the desktop's "grep with no output kept") | decode | `testAStoredToolErrorWithoutItsOutputIsAFailureNotABlock` |

`rules.json`'s `timeAgo`, `displayStatus` and `sortActive` are still not run
on the phone; they are outside this change.

### Codegraff palette

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| TH-1 | Codegraff Light and Dark on the phone against `theme.json` | Every role, accent and ANSI colour matches. Failing today, Light only: `shell`, `raised`, `card`, `text`, `textMuted`, `textFaint`, `hover`, `border`, `borderStrong`, `dangerMuted`, `warning`, `success`, `solid`, `diffAdd`, accent `primary`, `wash` and `glyph`, ANSI 0, 2, 3, 6, 7, 8, 10, 11, 14 and 15 | rule, vector | `testHostOutcomesCodegraffRolesMatchTheDesktopThemeVector` |
| TH-2 | The same variants against the desktop's whole catalog entry | Also `dialog`, `overlay`, `input`, `active`, `cursor`, `diffHunk`, `warningMuted`, `successMuted`, accent `strong`, `selection`, `caret`, `activity`, five syntax roles and the terminal foreground | rule | `testHostOutcomesCodegraffVariantsMatchTheDesktopCatalog` |

### On screen (demo, `-phoneSplit off`, chat "Model picker catalog sync", computer "MacBook Pro")

| Id | The user | Then | Test |
|---|---|---|---|
| UI-1 | Taps "Local device" on the open question | A `question-outcome` card reads "Waiting for MacBook Pro"; "Answered" appears nowhere (the demo has no host to take it) | `testAnAnswerWaitsForTheHostInsteadOfReadingAnswered` |
| UI-2 | Opens the chat with its answer rejected in the ledger (`-demo-question-ledger rejected`) | The card says "MacBook Pro didn't take your answer: synthetic checkout could not be created."; the options are back | `testARejectedAnswerComesBackWithTheHostsReason` |
| UI-3 | Opens it with the answer applied (`-demo-question-ledger applied`) | "Answered", and the options aren't offered | `testAnAppliedAnswerReadsAnsweredAfterARelaunch` |
| UI-4 | Opens a proposal (`-demo-mcp-proposal open`), Light then Dark | `mcp-proposal-card` names notes-mcp and "Only MacBook Pro can add this server"; no Add, Don't add or answer field | `testAProposalIsReadOnlyOnThePhoneAndNamesTheHost` |
| UI-5 | Opens a declined proposal at the largest accessibility text size | "Not added: declined on MacBook Pro", no host-only line, fits the width | `testADecidedProposalShowsTheHostsOutcomeAtTheLargestTextSize` |

### Breaker (agent three)

Rows the mutation and attack passes added. Unit tests are in
`apps/ios/HarnessTests/HostOutcomesBreakerTests.swift`; HB-19 is in
`HostOutcomesUITests.swift`. "Kills" names the mutant (see "Mutation pass"
below) the row's test was written for; "Defect" rows failed on the
implementer's commit and pass with the fix.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| HB-1 | Two of this device's commands share an `issuedAt` | The later in the ledger decides, for the card and the chip (kills M12) | rule | `testOnATieTheLaterCommandInTheLedgerDecides` |
| HB-2 | An answer to two questions | Every question's labels are kept, in order (kills M15) | decode | `testAnAnswerToSeveralQuestionsKeepsEveryLabel` |
| HB-3 | The ledger shows the panel's send, in the same millisecond, refused | The host's refusal shows, never a lasting "Waiting" (kills M41, M42) | rule | `testTheLedgersWordReplacesThePanelsOwnRecordOfASend` |
| HB-4 | The panel sent again after an older refusal | Waiting for the new send | rule | `testASendTheLedgerDoesntShowYetWaitsOverAnOlderOutcome` |
| HB-5 | The panel's record is for another question | It never decides this one | rule | `testAPanelSendForAnotherQuestionDoesntDecide` |
| HB-6 | **Defect:** a send never reaches the ledger (its write failed) | It used to read "Waiting" with the options hidden for the panel's life; it now expires as its ledger row would and is given back | rule | `testASendThatNeverReachesTheLedgerIsGivenBackAtItsExpiry` |
| HB-7 | An answer is given back | Its options come back picked, anything else as typed text; a dismissal or nothing puts nothing back | rule | `testAGivenBackAnswerRefillsThePanelAsSent` |
| HB-8 | `SessionStore.respondInput` for a proposal | Nothing is written; an ordinary question still is (kills M37) | state | `testTheStoreNeverWritesAnAnswerToAProposal` |
| HB-9 | Cancel question on a proposal | Nothing is written and no relay is opened (kills M38) | state | `testCancelQuestionNeverDismissesAProposal` |
| HB-10 | The phone sends an answer | `SessionStore.questionCommands` shows it at once, pending, as this phone (kills M39) | state | `testASentAnswerIsInTheStoresLedgerAtOnce` |
| HB-11 | A propose call has text but hasn't finished | Never added (kills M27) | view model | `testAProposeCallsOutputCountsOnlyOnceTheCallFinished` |
| HB-12 | Two propose calls in one turn | The one next to the question is its result (kills M28) | view model | `testTheProposeCallNearestTheQuestionIsItsResult` |
| HB-13 | A tool named `mcp____propose_mcp_server` | Not the propose tool (kills M29) | rule | `testAnEmptyServerNameIsNotTheProposeTool` |
| HB-14 | A 4000-character output | Kept as 1024 scalars, marked cut (kills M35) | decode | `testALongOutputIsKeptShortAndMarkedCut` |
| HB-15 | A cut output whose kept start reads `[exit code 1]` | Failed, never No match (kills M32) | decode | `testACutOutputIsNeverNoMatch` |
| HB-16 | **Defect (#423):** Cancel question | One `dismissInput` in the ledger as this phone, through `SessionStore`'s write; no direct `QueueCommand`. Before: the ledger write plus an unattributed relay call whose refusal was dropped, or, where admitted, a second dismissal | state | `testCancelQuestionGoesOnceThroughTheLedgerAndNeverAsADirectCall` |
| HB-17 | **Defect:** a Duo tool strip with one blocked, one no-match and one failed command | Chips "1 blocked", "1 no match", "1 failed", only the last in danger, as its VoiceOver summary says. Before: "3 failed" in danger | view model | `testTheDuoToolStripCountsBlockedAndNoMatchApartFromFailures` |
| HB-18 | **Defect:** the same commands in the Duo's Inspect terminal | "blocked", "no match", and "failed" only for the failure. Before: all three "failed" in danger | view model | `testTheDuoInspectTerminalNamesEachOutcome` |
| HB-19 | Opens the chat with its answer rejected | "Local device" comes back selected (VoiceOver reads it so; the option rows now carry the selected trait) and Submit is enabled (kills M44) | UI | `testARejectedAnswerComesBackPicked` |

## Mutation pass (breaker)

Each mutant was compiled in behind a run-time switch (mutant schemata, never
committed), so one build served all of them: the unit-level ones ran in one
process against `HostOutcomesTests`, the `testHostOutcomes…` cases of
`ParityTests`, `DuoChatTests`, `DuoInspectTests` and
`ComposerMentionsAndQuestionsTests`; M43 and M44 ran `HostOutcomesUITests`.
M01 to M05 were also run one build each as a cross-check, with the same
verdicts. **Of 44 mutants of the implementation (M01 to M44), the first
tests killed 31 and 13 survived. Each survivor now has a test, and all 44 are
killed.** M46 to M48 mutate the breaker's own fixes; each is killed by the
test that showed its defect.

| Mutant | Change | First tests | Now killed by |
|---|---|---|---|
| M01 | No status reads applied | killed (parity) | |
| M02 | An unknown status reads Answered | killed (parity) | |
| M03 | Expiry at exactly `now` still pending | killed (parity) | |
| M04 | Expiry ignored | killed | |
| M05 | Applied answer and applied Cancel swap words | killed | |
| M06 | A refusal after the question closed is given back | killed | |
| M07 | A rejected answer reads Answered | killed | |
| M08 | The host's reason keeps its full stop | killed (parity) | |
| M09 | Withdrawn reads "Another answer came first" | killed (parity) | |
| M10 | Another device's command decides | killed (parity) | |
| M11 | Another request's command decides | killed | |
| M12 | On an `issuedAt` tie the earlier row wins | **survived** | HB-1 |
| M13 | The oldest command wins | killed | |
| M14 | A legacy row (kind only in the payload) is dropped | killed (parity) | |
| M15 | Only the last answer's labels are kept | **survived** | HB-2 |
| M16 | An open question's chip says who answered | killed (parity) | |
| M17 | Any status counts as applied for the chip | killed | |
| M18 | An applied Cancel reads Answered on the chip | killed (parity) | |
| M19 | The chip always says Answered (here) | killed | |
| M20 | The `mcp-proposal-` prefix no longer blocks an answer | killed | |
| M21 | A proposal card under another id no longer blocks it | killed (parity) | |
| M22 | "Added" marked as an error reads added | killed (parity) | |
| M23 | An open proposal reads its result | killed | |
| M24 | Declined reads added | killed | |
| M25 | Unknown words read declined | killed (parity) | |
| M26 | "The person added" anywhere reads added | killed (parity) | |
| M27 | An unfinished propose call's text counts | **survived** | HB-11 |
| M28 | The farthest propose call is the result | **survived** | HB-12 |
| M29 | `mcp____propose_mcp_server` is the propose tool | **survived** | HB-13 |
| M30 | "Only MacBook Pro can add…" stays once decided | killed | |
| M31 | Blocked and No match drawn in danger | killed (parity) | |
| M32 | A cut output can read No match | **survived** | HB-15 |
| M33 | `tool denied (` no longer reads Blocked | killed (parity) | |
| M34 | The host's name isn't trimmed | killed (parity) | |
| M35 | A cut output loses its cut mark | **survived** | HB-14, HB-15 |
| M36 | Duo Approve answers a proposal | killed | |
| M37 | `SessionStore.respondInput` sends to a proposal | **survived** | HB-8 |
| M38 | `AppModel.dismissInput` dismisses a proposal | **survived** | HB-9 (the store now guards too; the demo path still tells them apart) |
| M39 | No ledger re-read after the phone's own write | **survived** | HB-10, HB-16 |
| M40 | A proposal gets an answer card | killed | |
| M41 | The panel's record wins a same-millisecond tie with the ledger | **survived** | HB-3 |
| M42 | The panel's record wins over the ledger (an optimistic state survives a refusal) | **survived** | HB-3 |
| M43 | The options show under an applied answer | killed (UI-3) | |
| M44 | A given-back answer isn't refilled | **survived** | HB-19 |
| M46 | The panel's record never expires (HB-6's fix undone) | **survived** | HB-6 |
| M47 | The Duo strip counts every error as failed (HB-17's fix undone) | **survived** | HB-17 |
| M48 | The Duo terminal marks every error failed (HB-18's fix undone) | **survived** | HB-18 |

M41, M42 and M44 lived in the panel view, where no unit test reaches; the
breaker pulled the panel's rule into `QuestionOutcomes.shown` and
`QuestionOutcomes.refill` (no behaviour change) so a test can call them.

## Stubs and fixtures added

- `apps/ios/Harness/Models/HostOutcomes.swift`: `QuestionCommandKind`,
  `QuestionOutcomePhase`, `QuestionOutcome` (with `accessibilityLabel`),
  `LedgerQuestionCommand`, `QuestionOutcomes`, `McpProposalSummary`,
  `McpProposalOutcome`, `McpProposalCardState`, `McpProposalPhone`,
  `ToolOutcomeKind`. Each body returns what the phone does today ("Answered"
  at once, every error Failed, any question answerable) or nothing.
- `apps/ios/Harness/App/DemoHostOutcomes.swift` and one call from
  `DemoDataset.sessionStore`: the `-demo-question-ledger <status>` and
  `-demo-mcp-proposal <open|declined|added>` rigs. They only seed the demo
  transcript and ledger, through `SessionStore.partFrom` and the doc.
- `protocol/desktop/rules.json`: `toolStatusWords`, `toolStatusTones`.

The implementer adds: `mcpProposal` (and `requiresHumanUi`) to
`UserInputQuestion`; a tool part's output to the decoded call (the tests read
it through `SessionStore.partFrom`; if the output moves out of
`RenderToolCall`, change only the `toolItem` helper in
`ParityTests+HostOutcomes.swift`); the answer card in `QuestionPanel`
(`question-outcome`), the proposal card (`mcp-proposal-card`) in place of the
panel, the gate on every path that answers (`QuestionPanel`, the Duo's
Approve, `SessionView`'s three `respondInput` calls), the chip's words in
`InputChipView`, and the Light palette in the phone's `themes.json`. The rows
in `apps/parity/README.md` and `protocol/desktop/README.md` are already added.

## Open questions, and the conservative answer pinned

- **Q1. Where does the phone learn the outcome?** From the doc's `commands`
  ledger, which every device already syncs, not from `WatchQueue` (a
  desktop-to-local-engine stream). Pinned: read the ledger; it also survives
  a restart (QO-14).
- **Q2. What does an unknown status mean?** Waiting, open or closed. Never
  done (QO-1, design rule 8). The desktop does the same: its parser skips the
  entry, so the command reads as not listed and it waits.
- **Q3. Pending past its expiry.** The host will never run it, so it reads as
  expired (the same rule `SessionStore.undeliverable` uses for sends). Pinned
  inclusive: `expiresAt <= now`.
- **Q4. A closed question with this phone's answer refused.** "Question
  closed …before your answer was used." The phone can't always tell whether
  another device answered or the turn ended, so the card doesn't guess; the
  chip names who answered when the ledger shows an applied answer.
- **Q5. Where does a proposal's outcome come from?** The engine records only
  `resolved` on the question; the outcome reaches the transcript as the
  propose tool's result, whose words `mcp-propose.json` pins. Pinned: classify
  that text by the start of each known reply, unknown otherwise. A structured
  outcome on the question part would be better; that is a host change for
  another issue.
- **Q6. The phone's surface treatment.** iOS Codegraff Light is `opaque`, the
  desktop `frosted`. Left to the phone; excluded from TH-2.
- **Q7. Which proposals can't the phone answer?** Wider than the card: any
  request id with the engine's prefix (MP-2), so an older host's proposal
  without a card is still read-only.
- **Q8. What the phone card shows.** Server names and the agent's reason, not
  the command line or saved-to path; the full preview is on the host, where
  the decision is made.
- **Q9. The open chip's words.** Unchanged ("Awaiting your answer…").

## What every control and surface owes the user (DESIGN.md)

New or changed: the answer card (`question-outcome`), the proposal card
(`mcp-proposal-card`), the settled question chip, the tool row's status word,
and the Light palette.

1. **It works.** The answer card offers only what can still happen: a
   reopened answer is sendable, a closed or applied one isn't (UI-2, UI-3,
   QO-4). The proposal card has no controls at all, so none can promise an add
   the host will refuse (UI-4, MP-2, MP-4).
2. **It says what is true.** Every word comes from the host's status, the
   ledger or the propose result, and changes when they do (QO-10, QO-11,
   MP-9).
3. **One action, one control.** The answer card replaces the "Answered"
   summary; the proposal card replaces the panel rather than sitting beside
   it. Approve is removed for proposals, not duplicated.
4. **Errors help.** A refusal names the host and its reason and offers resend
   only while the question is open (QO-3, QO-4); a proposal says where to
   answer it.
5. **State stays put.** Outcomes are read from the synced doc, so they survive
   switching chats and a restart (QO-14, UI-3).
6. **Text behaves natively.** Not changed: the cards are static text.
7. **Markdown and math render.** Not applicable: the cards show plain text;
   the proposal's Markdown `question` is not drawn on the phone.
8. **Status is honest.** Unknown, pending and expired never read as done or
   added (QO-1, QO-5, MP-6).
9. **A window and fullscreen are one design.** On the phone: portrait and the
   largest text size (UI-5); light and dark (UI-4).
10. **Evidence is synthetic and reproducible.** Demo data and the named rigs;
    each UI test attaches its screenshot.

## Commands

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
# from apps/ios
../../scripts/heavy-build.sh xcodebuild -project Harness.xcodeproj -scheme Harness \
  -destination "platform=iOS Simulator,id=<udid>" \
  -only-testing:HarnessTests/ParityTests -only-testing:HarnessTests/HostOutcomesTests test
../../scripts/heavy-build.sh xcodebuild -project Harness.xcodeproj -scheme Harness \
  -destination "platform=iOS Simulator,id=<udid>" \
  -only-testing:HarnessUITests/HostOutcomesUITests test
# from apps/nano
../../scripts/heavy-build.sh zig build test -Dtest-filter="host outcomes"
# from the repository root (MP-14)
scripts/heavy-build.sh cargo test -p harness-engine --test mcp_propose another_device
```

## Results on the test author's commit

Run on an iPhone 17 Pro simulator (iOS 27.2) and `zig build test-build
-Dtest-filter="host outcomes"`.

**Failing now, each for the missing behaviour (none for a compile error):**

- `ParityTests`, 14 of 14 new: `testHostOutcomesAnAnswerReadsAsTheHostSaid`
  (every case but the four applied ones reads "Answered"),
  `…NoUnconfirmedOrUnknownStatusReadsAsDone`, `…TheLedgerReadsAnswersAndDismissalsOnly`
  (reads nothing), `…TheQuestionChipSaysWhoAnswered` ("Answered" for every
  settled chip), `…AProposalIsNeverAnsweredFromThePhone`, `…TheProposeToolIsFoundByItsName`,
  `…AProposalShowsTheHostsOutcome`, `…TheProposalCardsWordsNameTheHost`,
  `…ToolChipsReadAsTheDesktopVectorSays` (the TR-1 cases),
  `…ToolGroupSummariesReadAsTheDesktopVectorSays` (the TR-2 cases),
  `…AToolCallsOutcomeIsClassifiedAsTheDesktopVectorSays` (8 blocked and 4
  no-match cases read "failed"), `…AToolRowsStatusWordAndToneMatchTheDesktop`,
  `…CodegraffRolesMatchTheDesktopThemeVector` and
  `…CodegraffVariantsMatchTheDesktopCatalog` (the TH-1 and TH-2 tokens). The
  existing `ParityTests` all still pass.
- `HostOutcomesTests`, 18 of 23.
- `HostOutcomesUITests`, 5 of 5: each waits for `question-outcome` or
  `mcp-proposal-card`, which don't exist. The UI hierarchies show the rigs
  work: UI-1 shows "Answered, Catalog source, Local device" after the tap,
  and UI-4 shows the buttons "Add, 1" and "Don't add, 2".

**Passing now, by design:**

- Guards the stubs already satisfy, which an implementation must keep:
  `testAProposalNeverGetsAnAnswerCard`, `testAnotherRequestsCommandsDontDecide`,
  `testAnOrdinaryQuestionHasNoProposalCard`,
  `testAStoredQuestionWithoutTheNewFieldsDecodesAndIsAnsweredAsBefore`,
  `testAStoredToolErrorWithoutItsOutputIsAFailureNotABlock`.
- The three Zig runners: the desktop is the reference for these rules (20
  runs, all passing).
- MP-14 is already on `main` and was not re-run here (a cold
  `harness-engine` build didn't fit the disk this machine had free).

`origin/main` at this branch's base doesn't compile its Zig tests:
`apps/nano/src/tests_ui_reauth.zig` declares `fn runRequests` twice (from
#416). The Zig runs above removed the second copy in the working tree only;
it is not part of this branch.
