# Keyboard typing latency: test plan

Synthetic stats files, spell-check words, and keyboard models only. No host-app documents, no microphone, no personal CodeGraff data.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| KL-1 | Types 50 letters while `KeyboardStats.json` already exists | The store does not reread the JSON file on each character | rule | `testRecordCharacterDoesNotRereadStatsFileOnEveryTap` |
| KL-2 | Records 200 characters against a 90-day stats file, once with a forced disk reload each time and once with the hot path | The hot path is at least 5× faster | performance | `testRecordCharacterHotPathIsMuchFasterThanReloadingDisk` |
| KL-3 | A host process writes a newer stats file while the keyboard has no unflushed mutation | The next record reloads that file | rule | `testStatsStoreReloadsWhenDiskIsNewerAndLocalStateIsClean` |
| KL-4 | Types a letter, then Space, without changing page or Shift | Visual key-plane identity is unchanged; full Equatable is not | rule | `testSpaceTapDoesNotChangeVisualKeyState` |
| KL-5 | Asks whether key-down haptic/click may wait on `documentContextBeforeInput` | Feedback is scheduled before any text-proxy read, and targeting uses the cached prefix | rule | `testTouchDownFeedbackIsScheduledBeforeTextProxyRead` |
| KL-6 | Asks `UITextChecker` whether "hello" is valid 80 times | The checker hits the system dictionary once and returns the same answer after that | rule | `testSpellCheckerCachesRepeatedLookups` |
| KL-7 | Prepares the key-tick driver without Core Haptics, then ticks twice | One fallback generator is created and reused | rule | `testKeyTickDriverReusesPreparedFallbackGenerator` |
| KL-8 | Asks how much memory the process still has | `KeyboardLatency.availableMemoryBytes` reports the Darwin headroom value | rule | `testKeyboardLatencyReportsAvailableMemory` |

The keyboard extension target is not imported by `HarnessTests`. Live touch-down ordering, dirty-rect drawing, and launch time still need an on-device Instruments pass; the tests pin the extracted rules and the stats/spell-check hot paths that those traces blamed.
