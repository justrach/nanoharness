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
