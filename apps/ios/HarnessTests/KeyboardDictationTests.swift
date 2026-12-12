import UIKit
import XCTest
@testable import Harness

final class KeyboardDictationTests: XCTestCase {
    func testFullKeyboardModelPagesShiftAndDoubleSpace() {
        var model = FullKeyboardModel()
        XCTAssertEqual(model.page, .letters)
        XCTAssertEqual(model.shift, .shifted)
        XCTAssertEqual(model.displayedLabel(for: "a"), "A")

        // Typing inserts and auto-releases single shift.
        model.didInsertCharacter("A")
        XCTAssertEqual(model.shift, .off)
        XCTAssertEqual(model.displayedLabel(for: "a"), "a")

        // Double tap toggles Caps Lock.
        model.tapShift(now: 10.0)
        XCTAssertEqual(model.shift, .shifted)
        model.tapShift(now: 10.2)
        XCTAssertEqual(model.shift, .capsLock)
        model.didInsertCharacter("B")
        XCTAssertEqual(model.shift, .capsLock)
        model.tapShift(now: 11.0)
        XCTAssertEqual(model.shift, .off)

        // Numbers and Symbols switching.
        model.toggleNumbersAndLetters()
        XCTAssertEqual(model.page, .numbers)
        XCTAssertEqual(model.displayedLabel(for: "1"), "1")
        model.toggleSymbolsAndNumbers()
        XCTAssertEqual(model.page, .symbols)
        XCTAssertEqual(model.displayedLabel(for: "#"), "#")
        model.toggleNumbersAndLetters()
        XCTAssertEqual(model.page, .letters)

        // Double-space replaces trailing space with ". ".
        XCTAssertEqual(model.handleSpace(beforeCursor: "Hello", now: 20.0), .insert(" "))
        XCTAssertEqual(
            model.handleSpace(beforeCursor: "Hello ", now: 20.2),
            .replaceTrailingSpaceWithPeriodAndSpace
        )
        XCTAssertEqual(model.shift, .shifted)
    }

    @MainActor
    func testDocumentProxyForwardsAutocapitalizationAndHasText() {
        let proxy = SyntheticTextDocumentProxy()
        let target = DocumentProxyTextTarget(proxy: proxy)
        let cases: [(UITextAutocapitalizationType, Bool, KeyboardShiftState)] = [
            (.none, false, .off),
            (.sentences, true, .off),
            (.sentences, false, .shifted),
        ]
        withExtendedLifetime(proxy) {
            var model = FullKeyboardModel()
            for (trait, hasText, expectedShift) in cases {
                proxy.autocapitalizationType = trait
                proxy.hasText = hasText
                XCTAssertEqual(target.autocapitalizationType, trait)
                XCTAssertEqual(target.hasText, hasText)
                model.syncShiftToContext(
                    beforeCursor: target.documentContextBeforeInput,
                    hasText: target.hasText,
                    autocapitalizationType: target.autocapitalizationType
                )
                XCTAssertEqual(model.shift, expectedShift, "\(trait), hasText=\(hasText)")
            }
        }
    }

    func testHostAutocapitalizationUsesFieldTrait() {
        var model = FullKeyboardModel()
        let cases: [(UITextAutocapitalizationType, String?, Bool, KeyboardShiftState)] = [
            (.none, nil, false, .off),
            (.none, "Hello. ", true, .off),
            (.words, nil, false, .shifted),
            (.words, "Hello", true, .off),
            (.words, "Hello,", true, .off),
            (.words, "Hello ", true, .shifted),
            (.words, "Hello w", true, .off),
            (.allCharacters, "Hello w", true, .shifted),
        ]
        for (trait, beforeCursor, hasText, expected) in cases {
            model.syncShiftToContext(beforeCursor: beforeCursor, hasText: hasText, autocapitalizationType: trait)
            XCTAssertEqual(model.shift, expected, "\(trait): \(String(reflecting: beforeCursor))")
        }

        model.didInsertCharacter("W")
        model.syncShiftToContext(beforeCursor: "Hello wW", hasText: true, autocapitalizationType: .allCharacters)
        XCTAssertEqual(model.displayedLabel(for: "a"), "A")
        model.syncShiftToContext(beforeCursor: "Hello wW", hasText: true, autocapitalizationType: .some(.none))
        XCTAssertEqual(model.shift, .off)
    }

    func testSentenceAutocapitalizationUsesContextBoundaries() {
        let cases: [(String?, Bool, KeyboardShiftState)] = [
            (nil, false, .shifted),
            ("", false, .shifted),
            (nil, true, .off),
            ("", true, .off),
            ("Hello", true, .off),
            ("Hello ", true, .off),
            ("Hello.", true, .off),
            ("Hello. ", true, .shifted),
            ("Hello!\t", true, .shifted),
            ("Really? ", true, .shifted),
            ("“Hello!”", true, .off),
            ("“Hello!” ", true, .shifted),
            ("‘Really?’ ", true, .shifted),
            ("[Done.] ", true, .shifted),
            ("(“Done.”) ", true, .shifted),
            ("(Done) ", true, .off),
            ("Hello\n", true, .shifted),
            ("Hello\n  ", true, .shifted),
            ("Hello\n\t", true, .shifted),
        ]
        let traits: [UITextAutocapitalizationType?] = [.sentences, nil]
        for trait in traits {
            for (beforeCursor, hasText, expected) in cases {
                for startsShifted in [true, false] {
                    var model = FullKeyboardModel()
                    if !startsShifted { model.didInsertCharacter("A") }
                    model.syncShiftToContext(beforeCursor: beforeCursor, hasText: hasText, autocapitalizationType: trait)
                    XCTAssertEqual(
                        model.shift, expected,
                        "\(String(reflecting: trait)): \(String(reflecting: beforeCursor)), hasText=\(hasText), startsShifted=\(startsShifted)"
                    )
                }
            }
        }
    }

    func testManualShiftAndCapsLockSurviveContextRefresh() {
        var model = FullKeyboardModel()
        model.didInsertCharacter("A")
        model.tapShift(now: 10.0)
        XCTAssertEqual(model.shift, .shifted)
        for context in ["Al", "Alp"] {
            model.syncShiftToContext(beforeCursor: context, hasText: true, autocapitalizationType: .some(.none))
            XCTAssertEqual(model.shift, .shifted)
        }
        model.didInsertCharacter("H")
        model.syncShiftToContext(beforeCursor: "AlpH", hasText: true, autocapitalizationType: .some(.none))
        XCTAssertEqual(model.shift, .off)

        model.tapShift(now: 20.0)
        model.tapShift(now: 20.2)
        for context in ["AlpH", "AlpHB"] {
            model.syncShiftToContext(beforeCursor: context, hasText: true, autocapitalizationType: .some(.none))
            XCTAssertEqual(model.shift, .capsLock)
            model.didInsertCharacter("B")
        }
        model.tapShift(now: 21.0)
        model.syncShiftToContext(beforeCursor: "AlpHBB", hasText: true, autocapitalizationType: .some(.none))
        XCTAssertEqual(model.shift, .off)
    }

    func testTypingBetweenRapidShiftTapsDoesNotEnableCapsLock() {
        var model = FullKeyboardModel()
        model.setShift(.off)
        model.beginShiftHold()
        model.commitShiftTap(now: 10.0)
        XCTAssertEqual(model.shift, .shifted)
        model.didInsertCharacter(model.displayedLabel(for: "a"))
        XCTAssertEqual(model.shift, .off)

        model.beginShiftHold()
        model.commitShiftTap(now: 10.2)
        XCTAssertEqual(model.shift, .shifted)
        // An uninterrupted double tap should still enable Caps Lock.
        model.tapShift(now: 10.3)
        XCTAssertEqual(model.shift, .capsLock)
    }

    func testDoubleSpaceHandlesClosingPunctuation() {
        let cases: [(String, FullKeyboardModel.SpaceAction)] = [
            ("“Hello”", .replaceTrailingSpaceWithPeriodAndSpace),
            ("‘Hello’", .replaceTrailingSpaceWithPeriodAndSpace),
            ("James’", .replaceTrailingSpaceWithPeriodAndSpace),
            ("James'", .replaceTrailingSpaceWithPeriodAndSpace),
            ("[aside]", .replaceTrailingSpaceWithPeriodAndSpace),
            ("(aside)", .replaceTrailingSpaceWithPeriodAndSpace),
            ("“Hello.”", .insert(" ")),
            ("‘Really?’", .insert(" ")),
            ("\"Hello!\"", .insert(" ")),
            ("[Done.]", .insert(" ")),
        ]
        for (context, expected) in cases {
            var model = FullKeyboardModel()
            XCTAssertEqual(model.handleSpace(beforeCursor: context, now: 20.0), .insert(" "))
            XCTAssertEqual(model.handleSpace(beforeCursor: context + " ", now: 20.2), expected, context)
        }
    }

    func testDictationTextFormatterTidyReplacementsAndSpacing() {
        XCTAssertEqual(DictationTextFormatter.tidy(" [BLANK_AUDIO]  "), "")
        XCTAssertEqual(DictationTextFormatter.tidy("(music) Hello,\n  world! *sighs* "), "Hello, world!")
        XCTAssertEqual(DictationTextFormatter.tidy(" . ? "), "")

        let settings = KeyboardDictationSettings(
            translateEnabled: false,
            translateTargetCode: "es",
            replacements: "nano ui => nanoui; um => ",
            stripFinalPeriod: false,
            lowercase: false
        )
        let first = DictationTextFormatter.formatForInsertion(
            raw: " [MUSIC] I use Nano UI, um, daily. ",
            settings: settings,
            beforeCursor: nil
        )
        XCTAssertEqual(first, "I use nanoui, daily.")

        let smartSpaced = DictationTextFormatter.formatForInsertion(
            raw: "Next sentence.",
            settings: settings,
            beforeCursor: "Hello."
        )
        XCTAssertEqual(smartSpaced, " Next sentence.")

        let noSpaceBeforeComma = DictationTextFormatter.formatForInsertion(
            raw: ", though",
            settings: settings,
            beforeCursor: "Hello"
        )
        XCTAssertEqual(noSpaceBeforeComma, ", though")

        var stripSettings = settings
        stripSettings.stripFinalPeriod = true
        stripSettings.lowercase = true
        XCTAssertEqual(
            DictationTextFormatter.formatForInsertion(raw: "Meet At Five.", settings: stripSettings, beforeCursor: nil),
            "meet at five"
        )
        XCTAssertEqual(DictationTextFormatter.withoutFinalPeriod("Well..."), "Well...")
        XCTAssertEqual(DictationTextFormatter.withoutFinalPeriod("Really?"), "Really?")
    }

    func testDictationTranslationCatalogAndSameLanguageShortCircuit() async {
        XCTAssertEqual(TranslationTarget.find(code: "ja").badge, "-> JA")
        XCTAssertEqual(TranslationTarget.find(code: "ZH-HANS").shortCode, "ZH")
        XCTAssertTrue(DictationTranslation.isSameBaseLanguage("en-US", "en"))
        XCTAssertFalse(DictationTranslation.isSameBaseLanguage("en", "es"))

        let detected = DictationTranslation.detectSourceLanguage(for: "Hello, how are you doing today?")
        XCTAssertTrue(DictationTranslation.isSameBaseLanguage(detected, "en"))

        let result = await DictationTranslation.translateIfInstalled(
            "Hello world",
            explicitSource: "en",
            targetCode: "en"
        )
        XCTAssertEqual(result, .unchanged("Hello world"))
    }

    func testKeyboardBridgePersistencePendingConsumeAndHistoryCap() {
        let suiteName = "KeyboardDictationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bridge = KeyboardBridge(defaults: defaults)
        bridge.updateSettings {
            $0.translateEnabled = true
            $0.translateTargetCode = "fr"
            $0.replacements = "foo => bar"
            $0.stripFinalPeriod = true
            $0.swipeTypingEnabled = false
            $0.hapticStrength = .strong
            $0.keyClicksEnabled = false
        }
        let reloaded = KeyboardBridge(defaults: defaults)
        XCTAssertTrue(reloaded.settings.translateEnabled)
        XCTAssertEqual(reloaded.settings.translateTargetCode, "fr")
        XCTAssertEqual(reloaded.settings.replacements, "foo => bar")
        XCTAssertTrue(reloaded.settings.stripFinalPeriod)
        XCTAssertFalse(reloaded.settings.swipeTypingEnabled)
        XCTAssertEqual(reloaded.settings.hapticStrength, .strong)
        XCTAssertFalse(reloaded.settings.keyClicksEnabled)

        let now = Date().timeIntervalSince1970
        bridge.warmHeartbeat = now
        XCTAssertTrue(reloaded.isWarmActive(now: now + 30))
        XCTAssertFalse(reloaded.isWarmActive(now: now + KeyboardBridge.warmLifetimeSeconds + 5))

        reloaded.publishPendingTranscript(KeyboardPendingTranscript(
            id: "t1",
            text: "Bonjour",
            rawText: "Hello",
            createdAt: now,
            translatedTarget: "fr"
        ))
        let consumed = bridge.consumePendingTranscript()
        XCTAssertEqual(consumed?.text, "Bonjour")
        XCTAssertNil(bridge.consumePendingTranscript())

        for i in 0..<(KeyboardBridge.maxHistoryCount + 12) {
            bridge.appendHistory(KeyboardDictationHistoryItem(
                id: "\(i)",
                text: "entry \(i)",
                rawText: "entry \(i)",
                createdAt: now + Double(i),
                model: "Cohere",
                translatedTarget: nil
            ))
        }
        XCTAssertEqual(bridge.history.count, KeyboardBridge.maxHistoryCount)
        XCTAssertEqual(bridge.history.first?.id, "\(KeyboardBridge.maxHistoryCount + 11)")
    }

    @MainActor
    func testAppModelDeepLinksRouteKeyboardWithoutBreakingChat() {
        let model = AppModel()
        XCTAssertFalse(model.showKeyboardSetup)
        model.openDeepLink(URL(string: "harness://keyboard")!)
        XCTAssertTrue(model.showKeyboardSetup)

        model.openDeepLink(URL(string: "harness://chat/session-42")!)
        XCTAssertEqual(model.launchRoute, .chat("session-42"))
    }

    func testSwipeDecoderCommonWordsDoubleLettersAndTapRejection() {
        let layout = KeyboardPlaneLayout.build(
            size: CGSize(width: 393, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false
        )
        XCTAssertEqual(layout.letterCenters.count, 26)
        XCTAssertGreaterThan(SwipeLexicon.shared.count, 1000)

        func makePath(_ letters: String, dwellAtIndex: Int? = nil) -> [SwipeDecoder.Sample] {
            let chars = Array(letters)
            var out: [SwipeDecoder.Sample] = []
            var t: TimeInterval = 1.0
            for (idx, ch) in chars.enumerated() {
                guard let center = layout.letterCenters[ch] else { continue }
                if let prev = out.last {
                    let mid = CGPoint(x: (prev.point.x + center.x) * 0.5, y: (prev.point.y + center.y) * 0.5)
                    t += 0.035
                    out.append(SwipeDecoder.Sample(point: mid, time: t))
                }
                t += 0.035
                out.append(SwipeDecoder.Sample(point: center, time: t))
                if idx == dwellAtIndex {
                    for step in 1...4 {
                        t += 0.035
                        out.append(SwipeDecoder.Sample(
                            point: CGPoint(x: center.x + CGFloat(step % 2 == 0 ? 1.5 : -1.5), y: center.y),
                            time: t
                        ))
                    }
                }
            }
            return out
        }

        for word in ["hello", "world", "quick", "thanks", "swipe"] {
            let results = SwipeDecoder.decode(
                samples: makePath(word),
                keyCenters: layout.letterCenters,
                pitch: layout.keyPitch,
                maxResults: 3
            )
            XCTAssertEqual(results.first?.word, word, "Expected \(word) as top match, got \(results.map(\.word))")
        }

        // Fast sweep t -> o picks "to"; dwelling deliberately on "o" prefers "too".
        let fastTo = SwipeDecoder.decode(
            samples: makePath("to"),
            keyCenters: layout.letterCenters,
            pitch: layout.keyPitch,
            maxResults: 3
        )
        XCTAssertEqual(fastTo.first?.word, "to")

        let dwellToo = SwipeDecoder.decode(
            samples: makePath("to", dwellAtIndex: 1),
            keyCenters: layout.letterCenters,
            pitch: layout.keyPitch,
            maxResults: 3
        )
        XCTAssertEqual(dwellToo.first?.word, "too")

        // Micro-roll on one key (< 0.6 pitches) returns empty so tap-typing stays crisp.
        if let centerA = layout.letterCenters["a"] {
            let micro = [
                SwipeDecoder.Sample(point: centerA, time: 0.0),
                SwipeDecoder.Sample(point: CGPoint(x: centerA.x + 6, y: centerA.y + 4), time: 0.04),
            ]
            XCTAssertTrue(SwipeDecoder.decode(
                samples: micro,
                keyCenters: layout.letterCenters,
                pitch: layout.keyPitch
            ).isEmpty)
        }
    }

    @MainActor
    func testDeleteWordSwipeBoundariesAndRestore() {
        XCTAssertEqual(DeleteWordSwipe.wordLength(before: "Hello, world. "), 7)
        XCTAssertEqual(DeleteWordSwipe.wordLength(before: "don't "), 6)
        XCTAssertNil(DeleteWordSwipe.wordLength(before: ""))

        let target = MockKeyboardTextTarget(before: "Alpha beta gamma ")
        let swiper = DeleteWordSwipe(target: target, touchID: 1, startX: 350, keyWidth: 36)
        XCTAssertTrue(swiper.move(to: 310))
        XCTAssertEqual(target.before, "Alpha beta ")
        XCTAssertEqual(swiper.deletedWordCount, 1)

        XCTAssertTrue(swiper.move(to: 270))
        XCTAssertEqual(target.before, "Alpha ")
        XCTAssertEqual(swiper.deletedWordCount, 2)

        // Sliding back right restores the deleted word before lifting.
        XCTAssertTrue(swiper.move(to: 310))
        XCTAssertEqual(target.before, "Alpha beta ")
        XCTAssertEqual(swiper.deletedWordCount, 1)
        swiper.finish()
        XCTAssertEqual(target.before, "Alpha beta ")
    }

    @MainActor
    func testTrackpadCursorVelocityAndWallDetection() {
        let controller = TrackpadCursorController()
        controller.begin(at: CGPoint(x: 150, y: 20), time: 1.0)

        let wallLeft = controller.advance(
            to: CGPoint(x: 120, y: 20),
            time: 1.05,
            beforeCursor: "",
            afterCursor: "abc"
        )
        XCTAssertEqual(wallLeft.characterDelta, 0)
        XCTAssertTrue(wallLeft.hitWall)

        let moveRight = controller.advance(
            to: CGPoint(x: 138, y: 20),
            time: 1.15,
            beforeCursor: "Hello",
            afterCursor: " world today"
        )
        XCTAssertGreaterThan(moveRight.characterDelta, 0)
        XCTAssertFalse(moveRight.hitWall)
        controller.end()
    }

    func testAccentCatalogAndDictationUndoSafety() {
        let lowerE = AccentCatalog.options(for: "e", uppercase: false)
        XCTAssertEqual(lowerE?.options.first, "e")
        XCTAssertTrue(lowerE?.options.contains("é") == true)
        XCTAssertEqual(AccentCatalog.upper("ß"), "ẞ")
        XCTAssertEqual(AccentCatalog.upper("ı"), "İ")

        let undo = DictationUndo(text: " hello world", before: "Hi.", after: " Bye.")
        let atEnd = undo.plan(before: "Hi. hello world", after: " Bye.", selected: nil)
        XCTAssertEqual(atEnd, DictationUndo.Plan(toEnd: 0, deleteCount: 12, back: 0))

        let inside = undo.plan(before: "Hi. hello", after: " world Bye.", selected: nil)
        XCTAssertEqual(inside, DictationUndo.Plan(toEnd: 6, deleteCount: 12, back: 0))

        // Refuses when selection is non-empty or context around dictation changed.
        XCTAssertNil(undo.plan(before: "Hi. hello world", after: " Bye.", selected: "world"))
        XCTAssertNil(undo.plan(before: "Edited. hello world", after: " Bye.", selected: nil))
    }

    @MainActor
    func testCoreHapticsProfileLegacySettingsAndStreamingWavWriter() throws {
        XCTAssertNil(CoreHapticsKeyTickDriver.profile(for: .off))
        XCTAssertEqual(CoreHapticsKeyTickDriver.profile(for: .light)?.intensity, 0.45)
        XCTAssertEqual(CoreHapticsKeyTickDriver.profile(for: .medium)?.intensity, 0.75)
        XCTAssertEqual(CoreHapticsKeyTickDriver.profile(for: .strong)?.intensity, 1.0)

        // Legacy settings JSON without new keyboard feel keys decodes cleanly with defaults.
        let legacyJSON = #"{"translateEnabled":true,"translateTargetCode":"ja","replacements":"","stripFinalPeriod":false,"lowercase":false,"preferCohereWhenWarm":true,"keepWarmSession":true}"#
        let decoded = try JSONDecoder().decode(KeyboardDictationSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.translateEnabled)
        XCTAssertEqual(decoded.translateTargetCode, "ja")
        XCTAssertTrue(decoded.swipeTypingEnabled)
        XCTAssertEqual(decoded.hapticStrength, .medium)
        XCTAssertTrue(decoded.keyClicksEnabled)
        XCTAssertTrue(decoded.autoCorrectEnabled)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = try StreamingWavFileWriter(url: url, sampleRate: 16_000)
        let samples = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06])
        try writer.append(pcm16Data: samples, peak: 0.42)
        let writtenPCM = try writer.finalize()
        XCTAssertEqual(writtenPCM, 6)
        XCTAssertEqual(writer.maxPeak, 0.42, accuracy: 0.001)

        let fileData = try Data(contentsOf: url)
        XCTAssertEqual(fileData.count, 44 + 6)
        XCTAssertEqual(String(decoding: fileData[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: fileData[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(Data(fileData[44..<50]), samples)
    }

    func testLocalCaptureWritesTailPCMUntilWriterCloses() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try StreamingWavFileWriter(url: directory.appendingPathComponent("take.wav"), sampleRate: 16_000)
        let initial = Data([0x01, 0x02, 0x03, 0x04])
        let tail = Data([0x05, 0x06])
        let late = Data([0x07, 0x08])

        let armed = KeyboardCapturePhase.armed
        let recording = KeyboardCapturePhase.recording(viaWarmHost: false)
        let transcribing = KeyboardCapturePhase.transcribing
        XCTAssertTrue(armed.appendLocalSamples(to: writer, pcm16Data: initial.prefix(2), peak: 0.2))
        XCTAssertTrue(recording.appendLocalSamples(to: writer, pcm16Data: initial.dropFirst(2), peak: 0.2))

        let rejectedPhases: [KeyboardCapturePhase] = [.idle, .starting, .recording(viaWarmHost: true), .translating]
        for phase in rejectedPhases {
            XCTAssertFalse(phase.appendLocalSamples(to: writer, pcm16Data: late, peak: 1), "\(phase)")
            XCTAssertEqual(writer.pcmByteCount, initial.count, "\(phase)")
            XCTAssertEqual(writer.maxPeak, 0.2, accuracy: 0.001, "\(phase)")
        }

        // The UI is transcribing while WebKit drains the pending samples, before .stopped.
        XCTAssertFalse(transcribing.appendLocalSamples(to: writer, pcm16Data: tail, peak: 0.5))
        XCTAssertEqual(try writer.finalize(), initial.count + tail.count)
        XCTAssertEqual(writer.maxPeak, 0.5, accuracy: 0.001)
        let finalized = try Data(contentsOf: writer.url)
        XCTAssertEqual(Data(finalized.dropFirst(40).prefix(4)), Data([6, 0, 0, 0]))
        XCTAssertEqual(Data(finalized.dropFirst(StreamingWavFileWriter.headerByteCount)), initial + tail)

        // Even a stale reference to the closed writer must not allow further writes.
        _ = recording.appendLocalSamples(to: writer, pcm16Data: late, peak: 1)
        XCTAssertEqual(try Data(contentsOf: writer.url), finalized)
        XCTAssertEqual(try writer.finalize(), initial.count + tail.count)
        XCTAssertEqual(writer.maxPeak, 0.5, accuracy: 0.001)

        let cancelled = try StreamingWavFileWriter(url: directory.appendingPathComponent("cancelled.wav"), sampleRate: 16_000)
        XCTAssertTrue(armed.appendLocalSamples(to: cancelled, pcm16Data: initial, peak: 0.2))
        cancelled.abortAndDelete()
        _ = recording.appendLocalSamples(to: cancelled, pcm16Data: late, peak: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.url.path))
        XCTAssertEqual(cancelled.pcmByteCount, initial.count)
        XCTAssertEqual(cancelled.maxPeak, 0.2, accuracy: 0.001)
    }

    @MainActor
    func testAutocorrectContractionsSpatialRankingGuardsAndRevert() {
        let suiteName = "KeyboardAutocorrectTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let learned = LearnedWordsStore(defaults: defaults)
        let checker = MockSpellChecker(validWords: ["hello", "world", "tree", "bat", "bar", "bam", "the", "quick"])
        let engine = AutocorrectEngine(checker: checker, lexicon: .shared, learnedWords: learned)

        // Unambiguous contractions & high-frequency typos
        XCTAssertEqual(engine.autoReplacement(for: "dont", in: "dont"), "don't")
        XCTAssertEqual(engine.autoReplacement(for: "im", in: "im"), "I'm")
        XCTAssertEqual(engine.autoReplacement(for: "teh", in: "teh"), "the")

        // Ambiguous contractions are suggest-only (never auto-replaced)
        XCTAssertNil(engine.autoReplacement(for: "well", in: "well"))
        let wellSuggestions = engine.suggestions(beforeInput: "well")
        XCTAssertTrue(
            wellSuggestions.contains { $0.replacement == "we'll" && !$0.willAutoReplace },
            "Expected suggest-only 'we\\'ll' candidate, got \(wellSuggestions)"
        )

        // Weighted QWERTY edit-distance costs
        XCTAssertEqual(AutocorrectEngine.singleEditKeyboardCost(from: "teh", to: "the") ?? -1, 0.60, accuracy: 0.001)
        XCTAssertEqual(AutocorrectEngine.singleEditKeyboardCost(from: "bat", to: "bar") ?? -1, 0.65, accuracy: 0.001)
        XCTAssertEqual(AutocorrectEngine.singleEditKeyboardCost(from: "bat", to: "bam") ?? -1, 1.15, accuracy: 0.001)
        XCTAssertEqual(AutocorrectEngine.singleEditKeyboardCost(from: "thge", to: "the") ?? -1, 0.70, accuracy: 0.001)
        XCTAssertEqual(AutocorrectEngine.singleEditKeyboardCost(from: "qthe", to: "the") ?? -1, 0.90, accuracy: 0.001)

        // Code/path/handle/camelCase/acronym guards
        XCTAssertNil(engine.autoReplacement(for: "teh", in: "src/teh"))
        XCTAssertNil(engine.autoReplacement(for: "dont", in: "@dont"))
        XCTAssertNil(engine.autoReplacement(for: "SwiftUI", in: "Use SwiftUI"))
        XCTAssertNil(engine.autoReplacement(for: "API", in: "The API"))

        // UILexicon shortcuts & custom terms
        engine.updateLexicon(terms: ["nanoharness"], shortcuts: ["omw": "On my way!"])
        XCTAssertEqual(engine.autoReplacement(for: "omw", in: "omw"), "On my way!")
        XCTAssertNil(engine.autoReplacement(for: "nanoharness", in: "nanoharness"))

        // Keep-literal persistence stops repeated corrections
        engine.suppressAndKeep("fubar")
        XCTAssertTrue(learned.containsKept("fubar"))
        XCTAssertTrue(LearnedWordsStore(defaults: defaults).containsKept("fubar"))
        XCTAssertNil(engine.autoReplacement(for: "fubar", in: "fubar"))

        // Backspace revert lifecycle preserves anchor across delimiter and rejects on revert
        engine.recordAppliedCorrection(
            original: "dont",
            corrected: "don't",
            textBeforeAfterReplacement: "I don't"
        )
        engine.clearAppliedCorrectionIfMoved(beforeInput: "I don't ")
        XCTAssertNotNil(engine.appliedCorrection)
        engine.clearAppliedCorrectionIfMoved(beforeInput: "I don't.")
        XCTAssertNotNil(engine.appliedCorrection)

        engine.clearAppliedCorrectionIfMoved(beforeInput: "I don't")
        let revertSuggestions = engine.suggestions(beforeInput: "I don't")
        XCTAssertEqual(revertSuggestions.first?.kind, .revert)
        XCTAssertEqual(revertSuggestions.first?.replacement, "dont")

        let reverted = engine.consumeRevert()
        XCTAssertEqual(reverted?.original, "dont")
        XCTAssertTrue(learned.isRejected("dont"))
        XCTAssertNil(engine.autoReplacement(for: "dont", in: "I dont"))
    }

    func testVoiceKeyGestureAndDictationStyleChoice() {
        var gesture = VoiceKeyGesture()

        gesture.touchDown(at: CGPoint(x: 10, y: 10))
        XCTAssertEqual(gesture.state, .pressing)
        XCTAssertEqual(gesture.touchUp(), .tap)
        XCTAssertEqual(gesture.state, .idle)

        gesture.touchDown(at: CGPoint(x: 10, y: 10))
        XCTAssertEqual(gesture.holdElapsed(), .hold)
        XCTAssertEqual(gesture.state, .fired)
        XCTAssertEqual(gesture.touchUp(), .release)
        XCTAssertEqual(gesture.state, .idle)

        gesture.touchDown(at: CGPoint(x: 10, y: 10))
        XCTAssertEqual(gesture.touchMoved(to: CGPoint(x: 13, y: 12)), .ignored)
        XCTAssertEqual(gesture.touchMoved(to: CGPoint(x: 24, y: 10)), .openMenu)
        XCTAssertEqual(gesture.state, .menu)
        XCTAssertEqual(gesture.touchMoved(to: CGPoint(x: 28, y: -16)), .dragMenu)
        XCTAssertEqual(gesture.touchUp(), .releaseMenu)
        XCTAssertEqual(gesture.state, .idle)

        gesture.touchDown(at: .zero)
        XCTAssertEqual(gesture.cancel(), .abandon)
        XCTAssertEqual(gesture.state, .idle)

        for choice in DictationStyleChoice.allCases {
            var settings = KeyboardDictationSettings()
            choice.apply(to: &settings)
            XCTAssertEqual(DictationStyleChoice.from(settings: settings), choice)
        }
    }

    func testKeyboardPresenceAndCrossProcessMicBridge() {
        XCTAssertFalse(KeyboardPresence.isShown(shownAt: nil, hiddenAt: nil, heartbeat: nil, now: 100))
        XCTAssertTrue(KeyboardPresence.isShown(shownAt: 100, hiddenAt: nil, heartbeat: 104, now: 109))
        XCTAssertFalse(KeyboardPresence.isShown(shownAt: 100, hiddenAt: nil, heartbeat: 104, now: 112))
        XCTAssertFalse(KeyboardPresence.isShown(shownAt: 100, hiddenAt: 100, heartbeat: 104, now: 105))

        let suiteName = "KeyboardPresenceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bridge = KeyboardBridge(defaults: defaults)
        bridge.recordKeyboardShown(hasFullAccess: false, now: 1_000)
        XCTAssertTrue(bridge.isKeyboardCurrentlyShown(now: 1_002))
        XCTAssertFalse(bridge.lastObservedFullAccess)

        bridge.heartbeatKeyboardPresence(hasFullAccess: true, now: 1_005)
        XCTAssertTrue(bridge.isKeyboardCurrentlyShown(now: 1_009))
        XCTAssertTrue(bridge.lastObservedFullAccess)

        bridge.recordKeyboardHidden(now: 1_010)
        XCTAssertFalse(bridge.isKeyboardCurrentlyShown(now: 1_011))

        bridge.appMicrophoneAllowed = true
        bridge.successfulDictationCount = 3
        bridge.lastEmptyDictationAt = 999

        let reloaded = KeyboardBridge(defaults: defaults)
        XCTAssertTrue(reloaded.appMicrophoneAllowed)
        XCTAssertEqual(reloaded.successfulDictationCount, 3)
        XCTAssertEqual(reloaded.lastEmptyDictationAt, 999)
    }

    @MainActor
    func testKeyboardStatsStoreAndFolderBackup() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeyboardStatsTests-\(UUID().uuidString)", isDirectory: true)
        let backupDir = tempDir.appendingPathComponent("Backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "KeyboardStatsBackupTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let statsURL = tempDir.appendingPathComponent("KeyboardStats.json")
        let store = KeyboardStatsStore(fileURL: statsURL)

        let today = Date()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!

        store.recordCharacter(at: yesterday, debounced: false)
        store.recordTypedWord(at: yesterday)
        store.recordSwipedWord(at: yesterday)

        store.recordTypedWord(at: today)
        store.recordSwipedWord(at: today)
        store.recordAutocorrectionApplied(at: today)
        store.recordAutocorrectionApplied(at: today)
        store.recordAutocorrectionReverted(at: today)
        store.recordDictation(words: 14, durationSeconds: 6.0, translated: true, at: today)
        store.flush()

        let snap = store.snapshot(reloadFromDisk: true)
        XCTAssertEqual(snap.totalWords, 18)
        XCTAssertEqual(snap.totals.wordsTyped, 2)
        XCTAssertEqual(snap.totals.wordsSwiped, 2)
        XCTAssertEqual(snap.totals.wordsDictated, 14)
        XCTAssertEqual(snap.totals.translationsCount, 1)
        XCTAssertEqual(snap.currentStreakDays(referenceDate: today), 2)
        XCTAssertGreaterThan(snap.estimatedMinutesSaved, 0)
        XCTAssertEqual(snap.autocorrectAcceptRate ?? -1, 0.5, accuracy: 0.001)

        let exportedJSON = try store.exportJSONData(reloadFromDisk: true)
        let csv = store.exportCSVString(reloadFromDisk: false)
        let markdown = store.exportMarkdownSummary(reloadFromDisk: false)
        XCTAssertTrue(csv.contains("date,total_words"))
        XCTAssertTrue(markdown.contains("Total words:"))

        // Restore/merge into another store & reject unsupported schemas
        let otherStore = KeyboardStatsStore(fileURL: tempDir.appendingPathComponent("OtherStats.json"))
        otherStore.recordTypedWord(at: today)
        let merged = try otherStore.importJSONData(exportedJSON, merge: true)
        XCTAssertEqual(merged.totalWords, 18)

        var badSnap = snap
        badSnap.schemaVersion = 99
        let badSchemaJSON = try JSONEncoder().encode(badSnap)
        XCTAssertThrowsError(try otherStore.importJSONData(badSchemaJSON, merge: false))

        // Folder backup & auto-backup lifecycle
        let backup = KeyboardStatsBackup(defaults: defaults, statsStore: store)
        XCTAssertFalse(backup.isFolderLinked)
        try backup.linkFolder(url: backupDir)
        XCTAssertTrue(backup.isFolderLinked)

        let jsonBackupURL = backupDir.appendingPathComponent(KeyboardStatsBackup.jsonFilename)
        let csvBackupURL = backupDir.appendingPathComponent(KeyboardStatsBackup.csvFilename)
        XCTAssertTrue(FileManager.default.fileExists(atPath: jsonBackupURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: csvBackupURL.path))

        XCTAssertFalse(backup.autoBackupIfNeeded())

        store.recordSwipedWord(at: today)
        XCTAssertTrue(backup.autoBackupIfNeeded())

        backup.unlinkFolder()
        XCTAssertFalse(backup.isFolderLinked)
        XCTAssertNil(backup.linkedFolderName)
    }

    func testSwipeLexiconNextLetterMass() throws {
        let startMass = try XCTUnwrap(SwipeLexicon.shared.nextLetterMass(after: ""))
        XCTAssertEqual(startMass.count, 26)
        XCTAssertGreaterThan(startMass.reduce(0, +), 0)

        let thMass = try XCTUnwrap(SwipeLexicon.shared.nextLetterMass(after: "th"))
        let eIndex = Int(Character("e").asciiValue! - 97)
        let dIndex = Int(Character("d").asciiValue! - 97)
        let qIndex = Int(Character("q").asciiValue! - 97)
        XCTAssertGreaterThan(thMass[eIndex], thMass[dIndex] * 10)
        XCTAssertGreaterThan(thMass[eIndex], thMass[qIndex] * 10)
        XCTAssertNil(SwipeLexicon.shared.nextLetterMass(after: "http://"))
    }

    func testDynamicKeyTargetingNextLetterExpansion() throws {
        let layout = KeyboardPlaneLayout.build(
            size: CGSize(width: 390, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false
        )
        let dKey = try XCTUnwrap(layout.key(for: .character("d")))
        let eKey = try XCTUnwrap(layout.key(for: .character("e")))
        let overlapMinX = max(dKey.hitFrame.minX, eKey.hitFrame.minX)
        let overlapMaxX = min(dKey.hitFrame.maxX, eKey.hitFrame.maxX)
        let seamPoint = CGPoint(x: (overlapMinX + overlapMaxX) * 0.5, y: dKey.hitFrame.minY + 1.5)
        XCTAssertEqual(layout.key(at: seamPoint)?.character, "d")

        let expanded = DynamicKeyTargeting.resolveKey(
            at: seamPoint,
            layout: layout,
            beforeInput: "th",
            dynamicEnabled: true,
            isCapsLock: false,
            personalOffsets: [:]
        )
        XCTAssertEqual(expanded?.key.character, "e")
        XCTAssertEqual(expanded?.stockKey.character, "d")
        XCTAssertEqual(expanded?.claimedByNextLetter, true)

        let centerPoint = CGPoint(x: dKey.frame.midX, y: dKey.frame.midY)
        let centerResolved = DynamicKeyTargeting.resolveKey(
            at: centerPoint,
            layout: layout,
            beforeInput: "th",
            dynamicEnabled: true,
            isCapsLock: false,
            personalOffsets: [:]
        )
        XCTAssertEqual(centerResolved?.key.character, "d")
        XCTAssertEqual(centerResolved?.claimedByNextLetter, false)

        let pathResolved = DynamicKeyTargeting.resolveKey(
            at: seamPoint,
            layout: layout,
            beforeInput: "src/th",
            dynamicEnabled: true,
            isCapsLock: false,
            personalOffsets: [:]
        )
        XCTAssertEqual(pathResolved?.key.character, "d")
        XCTAssertEqual(pathResolved?.claimedByNextLetter, false)

        let capsResolved = DynamicKeyTargeting.resolveKey(
            at: seamPoint,
            layout: layout,
            beforeInput: "th",
            dynamicEnabled: true,
            isCapsLock: true,
            personalOffsets: [:]
        )
        XCTAssertEqual(capsResolved?.key.character, "d")
    }

    func testAdaptiveTouchModelSeparationInvariants() throws {
        let layout = KeyboardPlaneLayout.build(
            size: CGSize(width: 390, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false
        )
        let geom = try XCTUnwrap(AdaptiveTouchGeometry(layout: layout))
        let maxX = AdaptiveTouchModel.quantized(AdaptiveTouchModel.boundX, bound: AdaptiveTouchModel.boundX)
        let maxY = AdaptiveTouchModel.quantized(AdaptiveTouchModel.boundY, bound: AdaptiveTouchModel.boundY)
        var x = geom.letters.indices.map { idx in (idx % 2 == 0) ? maxX : -maxX }
        var y = geom.letters.indices.map { idx in (geom.rows[idx] % 2 == 0) ? maxY : -maxY }

        AdaptiveTouchModel.separate(x: &x, y: &y, geometry: geom)

        let minDx = -Int((-AdaptiveTouchModel.minNeighborDeltaX * AdaptiveTouchModel.snapScale).rounded(.down))
        let minDy = -Int((-AdaptiveTouchModel.minStackedDeltaY * AdaptiveTouchModel.snapScale).rounded(.down))
        for i in geom.letters.indices {
            XCTAssertGreaterThanOrEqual(x[i], -maxX)
            XCTAssertLessThanOrEqual(x[i], maxX)
            XCTAssertGreaterThanOrEqual(y[i], -maxY)
            XCTAssertLessThanOrEqual(y[i], maxY)
        }
        for pair in geom.adjacentPairs {
            XCTAssertGreaterThanOrEqual(x[pair.right] - x[pair.left], minDx)
        }
        for pair in geom.stackedPairs {
            XCTAssertGreaterThanOrEqual(y[pair.lower] - y[pair.upper], minDy)
        }
    }

    @MainActor
    func testAdaptiveTouchControllerLearnsShiftsGuardsAndBimodal() throws {
        let layout = KeyboardPlaneLayout.build(
            size: CGSize(width: 390, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false
        )
        var now: TimeInterval = 1_000
        let controller = AdaptiveTouchController(storage: .memory, resetAtProvider: { 0 }, summaryReporter: { _, _ in })
        controller.clock = { now }
        controller.wordValidator = { _ in true }
        controller.sync(layout: layout)

        let dx = layout.keyPitch.width * 0.24
        let dy = layout.keyPitch.height * 0.16

        func typeWord(_ word: String, runningText: inout String, dxOffset: CGFloat, dyOffset: CGFloat, usable: Bool = true, corrected: String? = nil) {
            for ch in word {
                now += 0.05
                if let center = layout.letterCenters[ch] {
                    controller.recordTap(letter: ch, point: CGPoint(x: center.x + dxOffset, y: center.y + dyOffset), usable: usable, layout: layout)
                }
            }
            runningText += word
            controller.finishWord(token: word, corrected: corrected, before: runningText)
            runningText += " "
            now += 0.1
        }

        // Baseline session + second session with consistent offset activates personal centers.
        var transcript = ""
        controller.beginSession()
        for _ in 0..<20 {
            typeWord("hello", runningText: &transcript, dxOffset: dx, dyOffset: dy)
            typeWord("world", runningText: &transcript, dxOffset: dx, dyOffset: dy)
        }
        controller.beginSession()
        for _ in 0..<18 {
            typeWord("hello", runningText: &transcript, dxOffset: dx, dyOffset: dy)
            typeWord("world", runningText: &transcript, dxOffset: dx, dyOffset: dy)
        }
        typeWord("done", runningText: &transcript, dxOffset: dx, dyOffset: dy)

        XCTAssertTrue(controller.isActive)
        let offsets = controller.offsets(for: layout)
        XCTAssertGreaterThan(offsets["h"]?.dx ?? 0, 0)

        // Personal touch offsets expand neighbor borders without moving stock key centers.
        let hKey = try XCTUnwrap(layout.key(for: .character("h")))
        let jKey = try XCTUnwrap(layout.key(for: .character("j")))
        let borderInsideJ = CGPoint(x: jKey.hitFrame.minX + 1.5, y: jKey.frame.midY)
        XCTAssertEqual(layout.key(at: borderInsideJ)?.character, "j")
        XCTAssertEqual(
            DynamicKeyTargeting.personalKey(at: borderInsideJ, stock: jKey, layout: layout, offsets: offsets)?.character,
            "h"
        )
        XCTAssertNil(
            DynamicKeyTargeting.personalKey(
                at: CGPoint(x: jKey.frame.midX, y: jKey.frame.midY),
                stock: jKey,
                layout: layout,
                offsets: offsets
            )
        )

        // Flush `done` and `hello` into accepted before testing hygiene guards.
        typeWord("hello", runningText: &transcript, dxOffset: dx, dyOffset: dy)
        typeWord("hello", runningText: &transcript, dxOffset: dx, dyOffset: dy, usable: false)
        let acceptedBeforeIgnored = controller.totalAcceptedTaps

        // Claimed taps and autocorrected words never enter model stats.
        typeWord("world", runningText: &transcript, dxOffset: dx, dyOffset: dy, corrected: "would")
        typeWord("hello", runningText: &transcript, dxOffset: dx, dyOffset: dy, usable: false)
        typeWord("i", runningText: &transcript, dxOffset: dx, dyOffset: dy, usable: false)
        XCTAssertEqual(controller.totalAcceptedTaps, acceptedBeforeIgnored)

        // Sudden large opposite-side spread triggers bimodal safety disengagement.
        for i in 0..<26 {
            let flip: CGFloat = (i % 2 == 0) ? -layout.keyPitch.width * 0.42 : layout.keyPitch.width * 0.42
            let flipY: CGFloat = (i % 2 == 0) ? -layout.keyPitch.height * 0.42 : layout.keyPitch.height * 0.42
            typeWord("hello", runningText: &transcript, dxOffset: flip, dyOffset: flipY)
        }
        typeWord("world", runningText: &transcript, dxOffset: 0, dyOffset: 0)
        XCTAssertFalse(controller.isActive)

        // Reset wipes learned state completely.
        controller.reset()
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(controller.totalAcceptedTaps, 0)
        XCTAssertTrue(controller.offsets(for: layout).isEmpty)
    }

    @MainActor
    func testTypingLearningStoreFixesBigramsAndRejections() throws {
        let suiteName = "KeyboardDictationTests.Learning.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let learned = LearnedWordsStore(defaults: defaults)
        let typingLearning = TypingLearningStore(storageURL: nil, resetAtProvider: { 0 }, summaryReporter: nil)
        let engine = AutocorrectEngine(
            checker: MockSpellChecker(validWords: ["help", "monday", "friday", "good", "evening", "the"]),
            lexicon: SwipeLexicon(words: ["the", "help", "monday", "friday", "good", "evening"]),
            learnedWords: learned,
            typingLearning: typingLearning
        )

        // Plausible recurring typo derives fix; unrelated change-of-mind does not.
        typingLearning.recordCorrection(kind: .retyped, typed: "hlep", final: "help", now: 100)
        typingLearning.recordCorrection(kind: .retyped, typed: "hlep", final: "help", now: 101)
        XCTAssertEqual(engine.autoReplacement(for: "hlep", in: "hlep"), "help")

        typingLearning.recordCorrection(kind: .retyped, typed: "monday", final: "friday", now: 102)
        typingLearning.recordCorrection(kind: .retyped, typed: "monday", final: "friday", now: 103)
        XCTAssertNil(typingLearning.learnedFix(for: "monday"))

        // Rejecting a correction suppresses it.
        engine.recordAppliedCorrection(original: "hlep", corrected: "help", textBeforeAfterReplacement: "help")
        _ = engine.consumeRevert()
        XCTAssertNil(engine.autoReplacement(for: "hlep", in: "hlep"))

        // Personal next-word bigram surfaces first in predictions.
        typingLearning.recordCommittedWord("evening", previousWord: "good")
        typingLearning.recordCommittedWord("evening", previousWord: "good")
        let nextSuggestions = engine.suggestions(beforeInput: "good ")
        XCTAssertEqual(nextSuggestions.first?.replacement, "evening")
        XCTAssertEqual(nextSuggestions.first?.kind, .nextWord)
    }

    @MainActor
    func testAutocorrectSpatialTapsAndMissedSpaceSplit() throws {
        let layout = KeyboardPlaneLayout.build(
            size: CGSize(width: 390, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false
        )
        let tCenter = try XCTUnwrap(layout.letterCenters["t"])
        let hCenter = try XCTUnwrap(layout.letterCenters["h"])
        let eCenter = try XCTUnwrap(layout.letterCenters["e"])

        let engine = AutocorrectEngine(
            checker: MockSpellChecker(validWords: ["the", "tie", "toe", "of", "in"]),
            lexicon: SwipeLexicon(words: ["the", "of", "in", "tie", "toe"]),
            learnedWords: LearnedWordsStore(defaults: UserDefaults(suiteName: "KeyboardDictationTests.Spatial.\(UUID().uuidString)")!),
            typingLearning: TypingLearningStore(storageURL: nil, resetAtProvider: { 0 }, summaryReporter: nil)
        )

        // Tap between g and h with word "tge" should rank "the" using spatial tap coordinates.
        let nearH = CGPoint(x: hCenter.x - 4, y: hCenter.y)
        let fix = engine.autoReplacement(
            for: "tge",
            in: "tge",
            tokenTaps: [tCenter, nearH, eCenter],
            layout: layout,
            personalOffsets: [:]
        )
        XCTAssertEqual(fix, "the")

        // Missed space splits common words while sparing code paths.
        XCTAssertEqual(engine.autoReplacement(for: "ofthe", in: "ofthe"), "of the")
        XCTAssertEqual(engine.autoReplacement(for: "inthe", in: "inthe"), "in the")
        XCTAssertNil(engine.autoReplacement(for: "ofthe", in: "src/ofthe"))
    }

    func testKeyboardDictationSettingsBackwardCompatibility() throws {
        let legacyJSON = #"{"swipeTypingEnabled":true,"autoCorrectEnabled":true}"#
        let decoded = try JSONDecoder().decode(KeyboardDictationSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.dynamicKeyTargetsEnabled)
        XCTAssertTrue(decoded.adaptiveTypingEnabled)
        XCTAssertFalse(decoded.numberRowEnabled)
        XCTAssertFalse(decoded.commaPeriodKeysEnabled)
        XCTAssertFalse(decoded.quickAccentsEnabled)
        XCTAssertEqual(decoded.keyColorTheme, .automatic)
        XCTAssertTrue(decoded.twoThumbSelectionEnabled)

        var updated = decoded
        updated.dynamicKeyTargetsEnabled = false
        updated.adaptiveTypingEnabled = false
        updated.numberRowEnabled = true
        updated.commaPeriodKeysEnabled = true
        updated.quickAccentsEnabled = true
        updated.keyColorTheme = .navy
        updated.twoThumbSelectionEnabled = false
        let roundTripped = try JSONDecoder().decode(KeyboardDictationSettings.self, from: JSONEncoder().encode(updated))
        XCTAssertFalse(roundTripped.dynamicKeyTargetsEnabled)
        XCTAssertFalse(roundTripped.adaptiveTypingEnabled)
        XCTAssertTrue(roundTripped.numberRowEnabled)
        XCTAssertTrue(roundTripped.commaPeriodKeysEnabled)
        XCTAssertTrue(roundTripped.quickAccentsEnabled)
        XCTAssertEqual(roundTripped.keyColorTheme, .navy)
        XCTAssertFalse(roundTripped.twoThumbSelectionEnabled)
    }

    func testNumberRowAndCommaPeriodLayout() throws {
        let baseLayout = KeyboardPlaneLayout.build(
            size: CGSize(width: 390, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false
        )
        XCTAssertTrue(baseLayout.keys.filter(\.isNumberRow).isEmpty)

        let layout = KeyboardPlaneLayout.build(
            size: CGSize(width: 390, height: 306),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false,
            showsNumberRow: true,
            showsCommaPeriodKeys: true
        )

        let digits = layout.keys.filter(\.isNumberRow)
        XCTAssertEqual(digits.map(\.label), ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"])
        let qKey = try XCTUnwrap(layout.key(for: .character("q")))
        for digit in digits {
            XCTAssertEqual(digit.row, -1)
            XCTAssertLessThan(digit.frame.maxY, qKey.frame.minY)
            XCTAssertNil(DynamicKeyTargeting.asciiLetter(of: digit))
        }

        let commaKey = try XCTUnwrap(layout.key(for: .character(",")))
        let spaceKey = try XCTUnwrap(layout.key(for: .space))
        let periodKey = try XCTUnwrap(layout.key(for: .character(".")))
        XCTAssertLessThan(commaKey.frame.maxX, spaceKey.frame.minX)
        XCTAssertLessThan(spaceKey.frame.maxX, periodKey.frame.minX)
        XCTAssertGreaterThanOrEqual(spaceKey.frame.width, 76)
        XCTAssertGreaterThan(layout.letterCenters.count, 20)
    }

    func testQuickAccentsAndKeyColorThemes() throws {
        let standardE = try XCTUnwrap(AccentCatalog.options(for: "e", uppercase: false, preferPrimaryAccent: false))
        XCTAssertEqual(standardE.defaultIndex, 0)
        XCTAssertEqual(standardE.options.first, "e")

        let quickE = try XCTUnwrap(AccentCatalog.options(for: "e", uppercase: false, preferPrimaryAccent: true))
        XCTAssertEqual(quickE.defaultIndex, 1)
        XCTAssertEqual(quickE.options[quickE.defaultIndex], "é")

        let quickUpperE = try XCTUnwrap(AccentCatalog.options(for: "e", uppercase: true, preferPrimaryAccent: true))
        XCTAssertEqual(quickUpperE.options[quickUpperE.defaultIndex], "É")

        let navyDark = FullKeyboardPalette(isDark: true, theme: .navy)
        XCTAssertEqual(navyDark.keyText, .white)
        XCTAssertEqual(navyDark.accentSelectText, .white)
        XCTAssertEqual(navyDark.keyFill, KeyboardColorTheme.navy.colors?.keyFill)

        let whiteTheme = FullKeyboardPalette(isDark: true, theme: .white)
        XCTAssertEqual(whiteTheme.keyText, .black)
        XCTAssertEqual(whiteTheme.accentSelectText, .black)
        XCTAssertEqual(whiteTheme.keyFill, KeyboardColorTheme.white.colors?.keyFill)
    }

    @MainActor
    func testTrackpadSelectionSessionCopyCutDeleteAndSafety() throws {
        let target = MockKeyboardTextTarget(before: "Hello ")
        target.after = "swift world"

        // Cursor starts at index 6 ("Hello |swift world"); thumbs cross to test normalization.
        let session = TrackpadSelectionSession(
            beforeCursor: target.before,
            afterCursor: target.after,
            primaryTouchID: 1,
            primaryPoint: CGPoint(x: 150, y: 200),
            secondaryTouchID: 2,
            secondaryPoint: CGPoint(x: 240, y: 200),
            time: 10.0
        )

        // Slow sweep (speed <= 40 pt/s, 1.0x gain) moves exact 5 characters ("swift").
        XCTAssertTrue(session.move(touchID: 2, to: CGPoint(x: 240 + 10.5 * 5.2, y: 200), time: 12.0))
        XCTAssertEqual(session.presentation.selected, "swift")

        // Moving left thumb further right than right thumb keeps range normalized.
        let crossSession = TrackpadSelectionSession(
            beforeCursor: "abc",
            afterCursor: "def",
            primaryTouchID: 1,
            primaryPoint: CGPoint(x: 100, y: 200),
            secondaryTouchID: 2,
            secondaryPoint: CGPoint(x: 200, y: 200),
            time: 10.0
        )
        XCTAssertTrue(crossSession.move(touchID: 1, to: CGPoint(x: 100 + 10.5 * 2.1, y: 200), time: 12.0))
        XCTAssertEqual(crossSession.presentation.selected, "de")

        var copiedText = ""
        XCTAssertTrue(session.apply(.copy, to: target, pasteboardWriter: { copiedText = $0 }))
        XCTAssertEqual(copiedText, "swift")
        XCTAssertEqual(target.before + target.after, "Hello swift world")

        // Cut removes only the selected span and preserves surrounding text.
        copiedText = ""
        XCTAssertTrue(session.apply(.cut, to: target, pasteboardWriter: { copiedText = $0 }))
        XCTAssertEqual(copiedText, "swift")
        XCTAssertEqual(target.before, "Hello ")
        XCTAssertEqual(target.after, " world")

        // Mismatched host context refuses deletion rather than corrupting modified text.
        let target2 = MockKeyboardTextTarget(before: "Alpha ")
        target2.after = "beta"
        let staleSession = TrackpadSelectionSession(
            beforeCursor: target2.before,
            afterCursor: target2.after,
            primaryTouchID: 1,
            primaryPoint: CGPoint(x: 100, y: 200),
            secondaryTouchID: 2,
            secondaryPoint: CGPoint(x: 200, y: 200),
            time: 20.0
        )
        XCTAssertTrue(staleSession.move(touchID: 2, to: CGPoint(x: 200 + 10.5 * 4.2, y: 200), time: 20.2))
        target2.before = "Changed externally "
        XCTAssertFalse(staleSession.apply(.delete, to: target2))
        XCTAssertEqual(target2.before + target2.after, "Changed externally beta")
    }

    @MainActor
    func testTypingInsightsFixesRemovalAndOffCenterLabels() throws {
        let store = TypingLearningStore(storageURL: nil, resetAtProvider: { 0 }, summaryReporter: nil)
        store.recordCorrection(kind: .retyped, typed: "hlep", final: "help", now: 100)
        store.recordCorrection(kind: .retyped, typed: "hlep", final: "help", now: 101)
        store.recordCommittedWord("morning", previousWord: "good")
        store.recordCommittedWord("morning", previousWord: "good")

        XCTAssertEqual(store.topTypingFixes().first?.typed, "hlep")
        XCTAssertEqual(store.topTypingFixes().first?.final, "help")
        XCTAssertEqual(store.topTypingFixes().first?.count, 2)
        XCTAssertEqual(store.topBigrams().first?.pair, "good morning")

        store.removeTypingFix(typed: "hlep", final: "help")
        XCTAssertTrue(store.topTypingFixes().isEmpty)
        XCTAssertNil(store.learnedFix(for: "hlep"))

        let layout = KeyboardPlaneLayout.build(
            size: CGSize(width: 390, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false
        )
        var reportedInsights: [KeyboardOffCenterInsight] = []
        let controller = AdaptiveTouchController(
            storage: .memory,
            resetAtProvider: { 0 },
            summaryReporter: { _, _ in },
            insightsReporter: { reportedInsights = $0 }
        )
        controller.sync(layout: layout)
        let eCenter = try XCTUnwrap(layout.letterCenters["e"])
        let eSlot = try XCTUnwrap(controller.geometry?.slot(for: "e", near: eCenter))
        for _ in 0..<6 {
            controller.admit(
                slot: eSlot,
                point: CGPoint(x: eCenter.x + layout.keyPitch.width * 0.25, y: eCenter.y),
                quality: AdaptiveTouchController.weakQuality
            )
        }
        controller.save()

        XCTAssertEqual(reportedInsights.first?.key, "e")
        XCTAssertEqual(reportedInsights.first?.direction, "Slightly right")
    }

    func testProModelOneHandedContextLayoutAndDomainAccents() throws {
        // Auto-return from numbers/symbols after Space when typed, and on Return.
        var model = FullKeyboardModel()
        model.didInsertCharacter("A") // shift -> .off
        model.toggleNumbersAndLetters()
        XCTAssertEqual(model.page, .numbers)
        // Space right away without typing a digit stays on numbers.
        XCTAssertEqual(model.handleSpace(beforeCursor: "Hello", now: 10), .insert(" "))
        XCTAssertEqual(model.page, .numbers)
        // Typing a digit then Space returns to .letters.
        model.didInsertCharacter("4")
        XCTAssertEqual(model.handleSpace(beforeCursor: "Hello 4", now: 11), .insert(" "))
        XCTAssertEqual(model.page, .letters)

        model.toggleNumbersAndLetters()
        model.toggleSymbolsAndNumbers()
        XCTAssertEqual(model.page, .symbols)
        model.handleReturn()
        XCTAssertEqual(model.page, .letters)

        // Chorded Shift hold + tap + double-tap CapsLock.
        model.setShift(.off)
        model.beginShiftHold()
        XCTAssertEqual(model.shift, .shifted)
        model.commitShiftTap(now: 30.0)
        XCTAssertEqual(model.shift, .shifted)
        model.tapShift(now: 30.2)
        XCTAssertEqual(model.shift, .capsLock)
        model.setShift(.off)
        XCTAssertEqual(model.shift, .off)

        // Context-aware URL & Email bottom rows + domain TLDs.
        let urlLayout = KeyboardPlaneLayout.build(
            size: CGSize(width: 393, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .go,
            isCompactHeight: false,
            keyboardType: .URL
        )
        XCTAssertNotNil(urlLayout.key(for: .character("/")))
        XCTAssertNotNil(urlLayout.key(for: .character(".")))
        XCTAssertNil(urlLayout.oneHandedGutterFrame)
        XCTAssertEqual(urlLayout.handedness, .standard)

        let emailLayout = KeyboardPlaneLayout.build(
            size: CGSize(width: 393, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false,
            keyboardType: .emailAddress
        )
        XCTAssertNotNil(emailLayout.key(for: .character("@")))
        XCTAssertNotNil(emailLayout.key(for: .character(".")))

        let urlDots = try XCTUnwrap(AccentCatalog.options(for: ".", uppercase: false, preferPrimaryAccent: true, keyboardType: .URL))
        XCTAssertEqual(urlDots.options, [".", ".com", ".org", ".net", ".io", ".dev", ".ai"])
        XCTAssertEqual(urlDots.options[urlDots.defaultIndex], ".com")
        let defaultDots = try XCTUnwrap(AccentCatalog.options(for: ".", uppercase: false, preferPrimaryAccent: false, keyboardType: .default))
        XCTAssertEqual(defaultDots.options, [".", "…", "!", "?"])

        // One-handed right & left docking keeps strip full-width and exposes clean gutter.
        let rightLayout = KeyboardPlaneLayout.build(
            size: CGSize(width: 393, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false,
            keyboardType: .URL,
            handedness: .right
        )
        XCTAssertEqual(rightLayout.handedness, .right)
        let rGutter = try XCTUnwrap(rightLayout.oneHandedGutterFrame)
        XCTAssertEqual(rGutter.minX, 0)
        XCTAssertGreaterThan(rGutter.width, 70)
        XCTAssertNil(rightLayout.key(at: CGPoint(x: rGutter.midX, y: rGutter.midY)))
        XCTAssertEqual(rightLayout.stripFrame.width, 393)

        let leftLayout = KeyboardPlaneLayout.build(
            size: CGSize(width: 393, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false,
            handedness: .left
        )
        XCTAssertEqual(leftLayout.handedness, .left)
        let lGutter = try XCTUnwrap(leftLayout.oneHandedGutterFrame)
        XCTAssertEqual(lGutter.maxX, 393)
        XCTAssertNil(leftLayout.key(at: CGPoint(x: lGutter.midX, y: lGutter.midY)))
    }

    @MainActor
    func testProAutocorrectSwipePersonalizationPaletteAndHandednessDecode() throws {
        // Palette contrast for .white theme in dark mode + Handedness persistence.
        let whiteDark = FullKeyboardPalette(isDark: true, theme: .white)
        XCTAssertNotEqual(whiteDark.shiftActiveFill, whiteDark.shiftActiveText)
        XCTAssertEqual(whiteDark.shiftActiveFill, whiteDark.actionFill)
        XCTAssertEqual(whiteDark.shiftActiveText, .white)
        XCTAssertTrue(whiteDark.keyShadow.cgColor.alpha > 0)

        let legacyJSON = #"{"translateEnabled":false,"translateTargetCode":"es","replacements":"","stripFinalPeriod":false,"lowercase":false}"#
        let decodedLegacy = try JSONDecoder().decode(KeyboardDictationSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.handedness, .standard)

        let suiteName = "KeyboardProTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let bridge = KeyboardBridge(defaults: defaults)
        bridge.updateSettings { $0.handedness = .right }
        XCTAssertEqual(KeyboardBridge(defaults: defaults).settings.handedness, .right)

        // Bounded Damerau-Levenshtein & edit-distance-2 fallback.
        XCTAssertEqual(AutocorrectEngine.boundedDamerauLevenshtein(from: "definitely", to: "definitly", maxDistance: 2), 1)
        XCTAssertEqual(AutocorrectEngine.boundedDamerauLevenshtein(from: "separate", to: "sepratee", maxDistance: 2), 2)
        XCTAssertNil(AutocorrectEngine.boundedDamerauLevenshtein(from: "cat", to: "keyboard", maxDistance: 2))

        let checker = MockSpellChecker(
            validWords: ["hello", "separate", "keyboard"],
            mockGuesses: ["saparate": ["separate"]]
        )
        let lexicon = SwipeLexicon(words: ["separate", "sounds", "good", "great", "morning", "tomorrow", "zoology", "zoologic"])
        let store = TypingLearningStore(storageURL: nil, resetAtProvider: { 0 }, summaryReporter: nil)
        let engine = AutocorrectEngine(checker: checker, lexicon: lexicon, typingLearning: store)

        XCTAssertEqual(engine.autoReplacement(for: "shouldve", in: "you shouldve"), "should've")
        XCTAssertEqual(engine.autoReplacement(for: "definitly", in: "definitly"), "definitely")
        XCTAssertEqual(engine.autoReplacement(for: "saparate", in: "keep it saparate"), "separate")
        // Guards remain intact.
        XCTAssertNil(engine.autoReplacement(for: "shouldve", in: "src/shouldve"))
        XCTAssertNil(engine.autoReplacement(for: "SwiftUI", in: "using SwiftUI"))
        XCTAssertFalse(AutocorrectEngine.fallbackBigrams(after: "sounds").isEmpty)

        // Swipe personalization + bigram & preferred word boost.
        let layout = KeyboardPlaneLayout.build(
            size: CGSize(width: 390, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false
        )
        let centerG = try XCTUnwrap(layout.letterCenters["g"])
        let centerO = try XCTUnwrap(layout.letterCenters["o"])
        let centerD = try XCTUnwrap(layout.letterCenters["d"])
        let samples = [
            SwipeDecoder.Sample(point: centerG, time: 0.0),
            SwipeDecoder.Sample(point: centerO, time: 0.08),
            SwipeDecoder.Sample(point: centerD, time: 0.16),
        ]
        let boosted = SwipeDecoder.decode(
            samples: samples,
            keyCenters: layout.letterCenters,
            pitch: layout.keyPitch,
            lexicon: lexicon,
            maxResults: 3,
            personalOffsets: ["g": CGVector(dx: 2, dy: 0)],
            preferredWords: ["good"],
            bigramFollowers: ["good", "great"]
        )
        XCTAssertEqual(boosted.first?.word, "good")

        store.recordCommittedWord("customterm", previousWord: nil)
        store.recordCommittedWord("customterm", previousWord: nil)
        XCTAssertTrue(store.topPersonalWords(minCount: 2, limit: 10).contains("customterm"))
    }

    @MainActor
    func testLiveWordsTakeoverOverlayScrollingTapGuardsAndStripRevealMask() throws {
        // LiveWordsTranscript joining across English spaces, punctuation, and Japanese/CJK scripts.
        XCTAssertEqual(LiveWordsTranscript(settled: "Hello", tentative: "world").text, "Hello world")
        XCTAssertEqual(LiveWordsTranscript(settled: "Hello", tentative: ", world").text, "Hello, world")
        XCTAssertEqual(LiveWordsTranscript(settled: "東京", tentative: "駅").text, "東京駅")
        XCTAssertTrue(LiveWordsTranscript(settled: "  ", tentative: "").isEmpty)

        // Scrolling LiveWordsTextView scrolls by whole lineHeight multiples when overflowing.
        let textView = LiveWordsTextView(frame: CGRect(x: 0, y: 0, width: 220, height: 84))
        textView.layoutIfNeeded()
        textView.show(
            text: "This is a live spoken dictation test spanning several lines so scrolling advances cleanly by whole lines.",
            settled: 60
        )
        textView.layoutIfNeeded()
        XCTAssertGreaterThan(textView.drawnHeight, textView.lineHeight * 2)
        XCTAssertGreaterThan(textView.scrollOffset, 0)
        XCTAssertEqual(textView.scrollOffset.truncatingRemainder(dividingBy: textView.lineHeight), 0, accuracy: 0.5)

        // LiveDictationOverlayView rejects early settle taps, drags, and long holds, and finishes on settled tap.
        let overlay = LiveDictationOverlayView(frame: CGRect(x: 0, y: 0, width: 390, height: 224))
        overlay.shownAt = 100.0
        var finishedCount = 0
        overlay.onFinish = { finishedCount += 1 }

        // Too soon after appear (< settleDelay)
        overlay.touchDown(at: CGPoint(x: 120, y: 80), time: 100.1)
        overlay.touchUp(at: CGPoint(x: 120, y: 80), time: 100.2)
        XCTAssertEqual(finishedCount, 0)

        // Dragged past tapSlop
        overlay.touchDown(at: CGPoint(x: 120, y: 80), time: 101.0)
        overlay.touchMoved(to: CGPoint(x: 160, y: 80))
        overlay.touchUp(at: CGPoint(x: 160, y: 80), time: 101.1)
        XCTAssertEqual(finishedCount, 0)

        // Held too long (>= maxTapDuration)
        overlay.touchDown(at: CGPoint(x: 120, y: 80), time: 102.0)
        overlay.touchUp(at: CGPoint(x: 120, y: 80), time: 102.6)
        XCTAssertEqual(finishedCount, 0)

        // Clean settled tap -> fires once
        overlay.touchDown(at: CGPoint(x: 120, y: 80), time: 103.0)
        overlay.touchUp(at: CGPoint(x: 120, y: 82), time: 103.1)
        XCTAssertEqual(finishedCount, 1)

        // Repeated tap after already finished stays idempotent
        overlay.touchDown(at: CGPoint(x: 120, y: 80), time: 104.0)
        overlay.touchUp(at: CGPoint(x: 120, y: 80), time: 104.1)
        XCTAssertEqual(finishedCount, 1)

        // Bridge live preview persistence & setting default.
        let legacyJSON = #"{"translateEnabled":false,"translateTargetCode":"es","replacements":"","stripFinalPeriod":false,"lowercase":false}"#
        let decoded = try JSONDecoder().decode(KeyboardDictationSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.liveWordsOverlayEnabled)

        let suite = "KeyboardLiveOverlayTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bridge = KeyboardBridge(defaults: defaults)
        bridge.liveSettledText = "hello there"
        bridge.liveVolatileText = "world"
        XCTAssertEqual(bridge.liveSettledText, "hello there")
        XCTAssertEqual(bridge.liveVolatileText, "world")
        bridge.clearLivePreviewText()
        XCTAssertEqual(bridge.liveSettledText, "")
        XCTAssertEqual(bridge.liveVolatileText, "")

        // Recording strip wide DotMeter + reveal mask + inline toggle.
        let recStrip = KeyboardRecordingStripView(frame: CGRect(x: 0, y: 0, width: 393, height: 44))
        recStrip.showsInlinePreview = false
        recStrip.layoutIfNeeded()
        let wideWellWidth = recStrip.wellFrame.width
        recStrip.showsInlinePreview = true
        recStrip.layoutIfNeeded()
        XCTAssertGreaterThan(wideWellWidth, recStrip.wellFrame.width * 2)

        recStrip.setControls(shown: false)
        recStrip.setControls(shown: true)
        let mask = StripRevealMask(opaqueAfter: true)
        mask.place(bandStart: 100)
        XCTAssertTrue(mask.opaqueAfter)
    }

    @MainActor
    func testSmartAutocorrectContextualRankingMultiEditCanonicalAndProfanityGuard() throws {
        let suiteName = "KeyboardSmartAutocorrectTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let learned = LearnedWordsStore(defaults: defaults)
        let learning = TypingLearningStore(storageURL: nil, resetAtProvider: { 0 }, summaryReporter: nil)
        let checker = MockSpellChecker(validWords: [
            "the", "and", "stuff", "staff", "thank", "you", "good", "morning",
            "hello", "for", "work", "works", "time", "really", "this",
            "when", "release", "probably", "definitely", "know", "wait", "of", "course",
            "want", "to", "may", "march", "august", "fuck", "duck",
        ])
        let engine = AutocorrectEngine(
            checker: checker,
            lexicon: .shared,
            learnedWords: learned,
            typingLearning: learning
        )

        // Contextual bigram tie-breaking ("and strff" -> "stuff", NOT "staff").
        XCTAssertEqual(engine.autoReplacement(for: "strff", in: "and strff"), "stuff")
        XCTAssertEqual(engine.autoReplacement(for: "yoi", in: "thank yoi"), "you")
        XCTAssertEqual(engine.autoReplacement(for: "moring", in: "good moring"), "morning")
        XCTAssertEqual(engine.autoReplacement(for: "rge", in: "on rge"), "the")

        // First-two-letter transposition & leading-slip recovery.
        XCTAssertEqual(engine.autoReplacement(for: "ehllo", in: "ehllo"), "hello")
        XCTAssertEqual(engine.autoReplacement(for: "ofr", in: "ofr"), "for")
        XCTAssertEqual(engine.autoReplacement(for: "owrk", in: "owrk"), "work")
        XCTAssertEqual(engine.autoReplacement(for: "itme", in: "itme"), "time")

        // Repeated-letter collapse while keeping expressive slang intact.
        XCTAssertEqual(engine.autoReplacement(for: "helllo", in: "helllo"), "hello")
        XCTAssertEqual(engine.autoReplacement(for: "reallyyy", in: "reallyyy"), "really")
        XCTAssertEqual(engine.autoReplacement(for: "thiss", in: "thiss"), "this")
        for expressive in ["hahaha", "hmm", "oof", "lmao", "bruh"] {
            XCTAssertNil(engine.autoReplacement(for: expressive, in: expressive), "Expected \(expressive) untouched")
        }

        // 2-adjacent-key & edit-distance-2 recovery + typo-contractions.
        XCTAssertEqual(engine.autoReplacement(for: "rge", in: "rge"), "the")
        XCTAssertEqual(engine.autoReplacement(for: "wjem", in: "wjem"), "when")
        XCTAssertEqual(engine.autoReplacement(for: "reelase", in: "reelase"), "release")
        XCTAssertEqual(engine.autoReplacement(for: "probalby", in: "probalby"), "probably")
        XCTAssertEqual(engine.autoReplacement(for: "aowrks", in: "aowrks"), "works")
        XCTAssertEqual(engine.autoReplacement(for: "didint", in: "didint"), "didn't")
        XCTAssertEqual(engine.autoReplacement(for: "woudlnt", in: "woudlnt"), "wouldn't")
        XCTAssertEqual(engine.autoReplacement(for: "hes", in: "hes"), "he's")
        XCTAssertEqual(engine.autoReplacement(for: "shes", in: "shes"), "she's")

        // Canonical mixed-case spellings while sparing ambiguous months, paths, hosts, and reverted words.
        XCTAssertEqual(engine.autoReplacement(for: "github", in: "use github"), "GitHub")
        XCTAssertEqual(engine.autoReplacement(for: "iphone", in: "my iphone"), "iPhone")
        XCTAssertEqual(engine.autoReplacement(for: "ios", in: "on ios"), "iOS")
        XCTAssertEqual(engine.autoReplacement(for: "codegraff", in: "with codegraff"), "CodeGraff")
        XCTAssertEqual(engine.autoReplacement(for: "monday", in: "see monday"), "Monday")
        XCTAssertEqual(engine.autoReplacement(for: "i'm", in: "i'm"), "I'm")
        XCTAssertNil(engine.autoReplacement(for: "may", in: "it may"))
        XCTAssertNil(engine.autoReplacement(for: "march", in: "we march"))
        XCTAssertNil(engine.autoReplacement(for: "august", in: "in august"))
        XCTAssertNil(engine.autoReplacement(for: "ios", in: "src/ios"))
        XCTAssertNil(engine.autoReplacement(for: "github", in: "foo.github"))
        XCTAssertNil(engine.autoReplacement(for: "github", in: "src/github"))

        engine.recordAppliedCorrection(original: "github", corrected: "GitHub", textBeforeAfterReplacement: "use GitHub")
        _ = engine.consumeRevert()
        XCTAssertNil(engine.autoReplacement(for: "github", in: "use github"))

        // Profanity safety guard: never suggest profanity for typos, and leave intentional words verbatim.
        for typo in ["fick", "shiy", "ducj"] {
            if let fix = engine.autoReplacement(for: typo, in: typo) {
                XCTAssertFalse(AutocorrectContextRules.neverAutoSuggest.contains(fix.lowercased()), "Unexpected profanity suggestion \(fix) for \(typo)")
            }
        }
        XCTAssertNil(engine.autoReplacement(for: "fuck", in: "fuck"))

        // Smarter missed-space splits including contractions & common pairs.
        XCTAssertEqual(engine.autoReplacement(for: "dontknow", in: "i dontknow"), "don't know")
        XCTAssertEqual(engine.autoReplacement(for: "cantwait", in: "cantwait"), "can't wait")
        XCTAssertEqual(engine.autoReplacement(for: "thankyou", in: "thankyou"), "thank you")
        XCTAssertEqual(engine.autoReplacement(for: "ofcourse", in: "ofcourse"), "of course")
        XCTAssertEqual(engine.autoReplacement(for: "wantto", in: "i wantto"), "want to")

        // Immediate post-space revert pill alongside next-word predictions + post-backspace exact revert.
        engine.recordAppliedCorrection(original: "dont", corrected: "don't", textBeforeAfterReplacement: "I don't")
        let afterSpace = engine.suggestions(beforeInput: "I don't ")
        XCTAssertEqual(afterSpace.first?.kind, .revert)
        XCTAssertEqual(afterSpace.first?.replacement, "dont")
        XCTAssertGreaterThanOrEqual(afterSpace.count, 2)
        XCTAssertEqual(afterSpace[1].kind, .nextWord)

        let afterBackspace = engine.suggestions(beforeInput: "I don't")
        XCTAssertEqual(afterBackspace.first?.kind, .revert)
        XCTAssertEqual(afterBackspace.first?.replacement, "dont")
    }

    @MainActor
    func testRetroactiveWordRepairContextContractionsSpatialSafetyAndUndo() throws {
        // Positive contextual contractions.
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "ill", previous: nil, next: "be", startsSentence: true), "I'll")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "id", previous: nil, next: "love", startsSentence: true), "I'd")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "were", previous: nil, next: "going", startsSentence: true), "we're")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "Well", previous: nil, next: "see", startsSentence: true), "We'll")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "its", previous: nil, next: "not", startsSentence: true), "it's")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "its", previous: "think", next: "been", startsSentence: false), "it's")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "wed", previous: nil, next: "rather", startsSentence: true), "we'd")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "hell", previous: nil, next: "be", startsSentence: true), "he'll")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "shell", previous: nil, next: "check", startsSentence: true), "she'll")

        // Negative contraction guards.
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "ill", previous: "feel", next: "be", startsSentence: false))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "id", previous: "user", next: "love", startsSentence: false))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "were", previous: "we", next: "going", startsSentence: false))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "were", previous: "they", next: "working", startsSentence: false))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "Were", previous: nil, next: "you", startsSentence: true))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "Well", previous: nil, next: "done", startsSentence: true))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "Well", previous: nil, next: "actually", startsSentence: true))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "its", previous: "in", next: "place", startsSentence: false))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "its", previous: nil, next: "own", startsSentence: true))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "hell", previous: "in", next: "be", startsSentence: false))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "shell", previous: "sea", next: "check", startsSentence: false))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "wed", previous: "to", next: "have", startsSentence: false))

        // Homophone & transposition context repairs + guards.
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "form", previous: nil, next: "the", startsSentence: true), "from")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "form", previous: "back", next: "home", startsSentence: false), "from")
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "form", previous: "the", next: "today", startsSentence: false))
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "form", previous: nil, next: "a", startsSentence: true))

        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "your", previous: nil, next: "welcome", startsSentence: true), "you're")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "your", previous: nil, next: "going", startsSentence: true), "you're")
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "your", previous: nil, next: "good", startsSentence: true))

        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "then", previous: "faster", next: "before", startsSentence: false), "than")
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "then", previous: "and", next: "we", startsSentence: false))

        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "to", previous: "way", next: "much", startsSentence: false), "too")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "to", previous: "is", next: "late", startsSentence: false), "too")
        XCTAssertNil(AutocorrectContextRules.retroactiveContextFix(word: "to", previous: "want", next: "work", startsSentence: false))

        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "their", previous: nil, next: "is", startsSentence: true), "there")
        XCTAssertEqual(AutocorrectContextRules.retroactiveContextFix(word: "there", previous: nil, next: "going", startsSentence: true), "they're")

        // Spatial runner-up snapshot + repair ("hood" near g/h -> "good morning", "fir" near o -> "for the").
        let layout = KeyboardPlaneLayout.build(
            size: CGSize(width: 390, height: 268),
            page: .letters,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: false
        )
        let typingLearning = TypingLearningStore(storageURL: nil, resetAtProvider: { 0 }, summaryReporter: nil)

        let hCenter = try XCTUnwrap(layout.letterCenters["h"])
        let gCenter = try XCTUnwrap(layout.letterCenters["g"])
        let oCenter = try XCTUnwrap(layout.letterCenters["o"])
        let dCenter = try XCTUnwrap(layout.letterCenters["d"])
        let seamGH = CGPoint(x: (hCenter.x + gCenter.x) * 0.5, y: hCenter.y)
        let hoodCandidates = RetroactiveWordRepair.snapshotCandidates(
            typed: "hood",
            taps: [seamGH, oCenter, oCenter, dCenter],
            layout: layout,
            personalOffsets: [:]
        )
        XCTAssertEqual(
            RetroactiveWordRepair.chooseSpatialCandidate(
                from: hoodCandidates,
                literal: "hood",
                previous: nil,
                next: "morning",
                typingLearning: typingLearning
            ),
            "good"
        )

        let fCenter = try XCTUnwrap(layout.letterCenters["f"])
        let iCenter = try XCTUnwrap(layout.letterCenters["i"])
        let rCenter = try XCTUnwrap(layout.letterCenters["r"])
        let seamIO = CGPoint(x: (iCenter.x + oCenter.x) * 0.5, y: iCenter.y)
        let firCandidates = RetroactiveWordRepair.snapshotCandidates(
            typed: "fir",
            taps: [fCenter, seamIO, rCenter],
            layout: layout,
            personalOffsets: [:]
        )
        XCTAssertEqual(
            RetroactiveWordRepair.chooseSpatialCandidate(
                from: firCandidates,
                literal: "fir",
                previous: nil,
                next: "the",
                typingLearning: typingLearning
            ),
            "for"
        )

        // 7-point safety gate validation.
        let cleanFinished = RetroactiveWordRepair.FinishedWord(
            text: "well",
            typed: "well",
            before: "well ",
            rawBefore: "well ",
            rawWord: "well",
            previous: nil,
            startsSentence: true,
            after: nil,
            selectionEpoch: 1,
            at: 100,
            candidates: []
        )
        XCTAssertNotNil(
            RetroactiveWordRepair.canRewrite(
                finished: cleanFinished,
                plainToken: "see",
                ending: " ",
                rawBefore: "well see",
                after: nil,
                selectedText: nil,
                isProseField: true,
                currentEpoch: 1,
                now: 101.0,
                isProtected: false
            )
        )
        // Rejects non-prose, .com TLD, active selection, changed after, expired > 5s, mismatched epoch, @/path/backtick.
        XCTAssertNil(RetroactiveWordRepair.canRewrite(finished: cleanFinished, plainToken: "see", ending: " ", rawBefore: "well see", after: nil, selectedText: nil, isProseField: false, currentEpoch: 1, now: 101.0, isProtected: false))
        XCTAssertNil(RetroactiveWordRepair.canRewrite(finished: cleanFinished, plainToken: "com", ending: ".", rawBefore: "well com", after: nil, selectedText: nil, isProseField: true, currentEpoch: 1, now: 101.0, isProtected: false))
        XCTAssertNil(RetroactiveWordRepair.canRewrite(finished: cleanFinished, plainToken: "see", ending: " ", rawBefore: "well see", after: nil, selectedText: "x", isProseField: true, currentEpoch: 1, now: 101.0, isProtected: false))
        XCTAssertNil(RetroactiveWordRepair.canRewrite(finished: cleanFinished, plainToken: "see", ending: " ", rawBefore: "well see", after: "tail", selectedText: nil, isProseField: true, currentEpoch: 1, now: 101.0, isProtected: false))
        XCTAssertNil(RetroactiveWordRepair.canRewrite(finished: cleanFinished, plainToken: "see", ending: " ", rawBefore: "well see", after: nil, selectedText: nil, isProseField: true, currentEpoch: 1, now: 106.0, isProtected: false))
        XCTAssertNil(RetroactiveWordRepair.canRewrite(finished: cleanFinished, plainToken: "see", ending: " ", rawBefore: "well see", after: nil, selectedText: nil, isProseField: true, currentEpoch: 2, now: 101.0, isProtected: false))

        let backtickFinished = RetroactiveWordRepair.FinishedWord(
            text: "well",
            typed: "well",
            before: "`well ",
            rawBefore: "`well ",
            rawWord: "well",
            previous: nil,
            startsSentence: false,
            after: nil,
            selectionEpoch: 1,
            at: 100,
            candidates: []
        )
        XCTAssertNil(RetroactiveWordRepair.canRewrite(finished: backtickFinished, plainToken: "see", ending: " ", rawBefore: "`well see", after: nil, selectedText: nil, isProseField: true, currentEpoch: 1, now: 101.0, isProtected: false))

        let mentionFinished = RetroactiveWordRepair.FinishedWord(
            text: "well",
            typed: "well",
            before: "@well ",
            rawBefore: "@well ",
            rawWord: "well",
            previous: nil,
            startsSentence: false,
            after: nil,
            selectionEpoch: 1,
            at: 100,
            candidates: []
        )
        XCTAssertNil(RetroactiveWordRepair.canRewrite(finished: mentionFinished, plainToken: "see", ending: " ", rawBefore: "@well see", after: nil, selectedText: nil, isProseField: true, currentEpoch: 1, now: 101.0, isProtected: false))

        // Session suppression & apostropheLean bias stop repeated flips.
        var repairState = RetroactiveWordRepair.State()
        repairState.suppress(wrong: "ill", right: "I'll")
        XCTAssertTrue(repairState.isSuppressed(wrong: "ill", right: "I'll"))
        repairState.unsuppress(wrong: "ill", right: "I'll")
        XCTAssertFalse(repairState.isSuppressed(wrong: "ill", right: "I'll"))

        typingLearning.recordCorrection(kind: .undone, typed: "I'll", final: "ill", now: 100)
        XCTAssertEqual(typingLearning.apostropheLean(from: "ill", to: "I'll"), -1.0, accuracy: 0.001)
        XCTAssertNil(
            AutocorrectContextRules.retroactiveContextFix(
                word: "ill",
                previous: nil,
                next: "be",
                startsSentence: true,
                apostropheLean: typingLearning.apostropheLean(from: "ill", to: "I'll")
            )
        )

        // End-to-end minimal span repair + 1-tap undo + reapply simulation via shared primitives.
        let target = MockKeyboardTextTarget(before: "well see")
        let shared = RetroactiveWordRepair.sharedASCIIPrefixLength("well see", "we\u{2019}ll see", limit: 4)
        XCTAssertEqual(shared, 2)
        for _ in 0..<("well see".count - shared) { target.deleteBackward() }
        target.insertText(String("we\u{2019}ll see".dropFirst(shared)) + " ")
        XCTAssertEqual(target.before, "we\u{2019}ll see ")

        let undoShared = RetroactiveWordRepair.sharedASCIIPrefixLength("we\u{2019}ll see ", "well see ", limit: 4)
        for _ in 0..<("we\u{2019}ll see ".count - undoShared) { target.deleteBackward() }
        target.insertText(String("well see ".dropFirst(undoShared)))
        XCTAssertEqual(target.before, "well see ")

        let strip = KeyboardStripView(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
        strip.configure(
            suggestions: [
                KeyboardSuggestion(displayText: "“well”", replacement: "well", kind: .revert),
                KeyboardSuggestion(displayText: "fire", replacement: "fire", kind: .keepLiteral),
                KeyboardSuggestion(displayText: "🔥", replacement: "🔥", kind: .emoji),
            ],
            showsUndo: false,
            bannerMessage: nil,
            bannerActionable: false,
            isWarmReady: true,
            translateEnabled: false,
            translateTargetCode: "es"
        )
        strip.layoutIfNeeded()
    }

    @MainActor
    func testSmartPunctuationEmojiSuggestionsAndSettingsCompat() throws {
        // SmartPunctuation quotes & plain normalization preserve UTF-16 length.
        XCTAssertEqual(SmartPunctuation.curled("\"hi\"", after: nil), "\u{201C}hi\u{201D}")
        XCTAssertEqual(SmartPunctuation.curled("don't", after: nil), "don\u{2019}t")
        XCTAssertEqual(SmartPunctuation.curled("'", after: nil), "\u{2018}")
        XCTAssertEqual(SmartPunctuation.curled("'", after: "s"), "\u{2019}")
        let plainRoundTrip = SmartPunctuation.plain("\u{201C}don\u{2019}t\u{201D}")
        XCTAssertEqual(plainRoundTrip, "\"don't\"")
        XCTAssertEqual(plainRoundTrip.utf16.count, 7)
        XCTAssertTrue(SmartPunctuation.isInsideInlineCode("run `git status"))
        XCTAssertFalse(SmartPunctuation.isInsideInlineCode("run `git status` ok"))

        // EmojiSuggester + AutocorrectEngine slot 3 behavior.
        XCTAssertEqual(EmojiSuggester.emoji(for: "Fire"), "🔥")
        XCTAssertNil(EmojiSuggester.emoji(for: "fir"))

        let checker = MockSpellChecker(validWords: ["fire", "the"])
        let engine = AutocorrectEngine(checker: checker, lexicon: .shared)
        let fireSuggestions = engine.suggestions(beforeInput: "fire")
        XCTAssertEqual(fireSuggestions.count, 3)
        XCTAssertEqual(fireSuggestions[2].kind, .emoji)
        XCTAssertEqual(fireSuggestions[2].replacement, "🔥")
        XCTAssertFalse(fireSuggestions[2].willAutoReplace)

        let typoSuggestions = engine.suggestions(beforeInput: "teh")
        XCTAssertEqual(typoSuggestions.contains(where: { $0.kind == .emoji }), false)
        XCTAssertTrue(typoSuggestions.contains(where: { $0.willAutoReplace && $0.replacement == "the" }))

        engine.emojiSuggestionsEnabled = false
        let disabledEmoji = engine.suggestions(beforeInput: "fire")
        XCTAssertFalse(disabledEmoji.contains(where: { $0.kind == .emoji }))

        // Settings backward compatibility & round-trip.
        let legacyJSON = #"{"translateEnabled":false,"translateTargetCode":"es","replacements":"","stripFinalPeriod":false,"lowercase":false}"#
        let decoded = try JSONDecoder().decode(KeyboardDictationSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.smartPunctuationEnabled)
        XCTAssertTrue(decoded.emojiSuggestionsEnabled)

        var updated = decoded
        updated.smartPunctuationEnabled = false
        updated.emojiSuggestionsEnabled = false
        let roundTripped = try JSONDecoder().decode(KeyboardDictationSettings.self, from: JSONEncoder().encode(updated))
        XCTAssertFalse(roundTripped.smartPunctuationEnabled)
        XCTAssertFalse(roundTripped.emojiSuggestionsEnabled)
    }
}

@MainActor
private final class SyntheticTextDocumentProxy: NSObject, UITextDocumentProxy {
    var autocapitalizationType: UITextAutocapitalizationType = .sentences
    var hasText = false
    // The document may contain text even when the host withholds context.
    var documentContextBeforeInput: String? { nil }
    var documentContextAfterInput: String? { nil }
    var selectedText: String? { nil }
    var documentInputMode: UITextInputMode? { nil }
    let documentIdentifier = UUID()

    func insertText(_ text: String) {}
    func deleteBackward() {}
    func adjustTextPosition(byCharacterOffset offset: Int) {}
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
}

@MainActor
private final class MockKeyboardTextTarget: KeyboardTextEditingTarget {
    var before: String
    var after: String = ""
    var selected: String? = nil

    init(before: String) {
        self.before = before
    }

    var documentContextBeforeInput: String? { before.isEmpty ? nil : before }
    var documentContextAfterInput: String? { after.isEmpty ? nil : after }
    var selectedText: String? { selected }

    func insertText(_ text: String) {
        before.append(contentsOf: text)
    }

    func deleteBackward() {
        if !before.isEmpty {
            before.removeLast()
        }
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        if offset < 0 {
            let n = min(before.count, -offset)
            let moved = String(before.suffix(n))
            before.removeLast(n)
            after = moved + after
        } else if offset > 0 {
            let n = min(after.count, offset)
            let moved = String(after.prefix(n))
            after.removeFirst(n)
            before.append(contentsOf: moved)
        }
    }
}

private final class MockSpellChecker: KeyboardSpellChecking {
    private let validWords: Set<String>
    private let mockGuesses: [String: [String]]

    init(validWords: Set<String>, mockGuesses: [String: [String]] = [:]) {
        self.validWords = Set(validWords.map { $0.lowercased() })
        self.mockGuesses = mockGuesses
    }

    func isWordValid(_ word: String) -> Bool {
        validWords.contains(word.lowercased())
    }

    func guesses(for word: String) -> [String] {
        mockGuesses[word.lowercased()] ?? []
    }

    func completions(for prefix: String) -> [String] {
        []
    }
}
