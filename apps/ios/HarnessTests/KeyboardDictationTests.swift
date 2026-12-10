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
        }
        let reloaded = KeyboardBridge(defaults: defaults)
        XCTAssertTrue(reloaded.settings.translateEnabled)
        XCTAssertEqual(reloaded.settings.translateTargetCode, "fr")
        XCTAssertEqual(reloaded.settings.replacements, "foo => bar")
        XCTAssertTrue(reloaded.settings.stripFinalPeriod)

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
}
