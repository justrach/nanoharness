import XCTest
@testable import Harness

final class KeyboardLatencyTests: XCTestCase {
    func testRecordCharacterDoesNotRereadStatsFileOnEveryTap() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeyboardLatency-hot-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let primed = KeyboardStatsStore(fileURL: url)
        for _ in 0..<8 {
            primed.recordCharacter(debounced: false)
        }
        primed.flush()

        let store = KeyboardStatsStore(fileURL: url)
        XCTAssertEqual(store.testingDiskLoadCount, 0)
        for _ in 0..<50 {
            store.recordCharacter(debounced: true)
        }
        XCTAssertEqual(
            store.testingDiskLoadCount,
            0,
            "recordCharacter used to Data(contentsOf:) + JSONDecoder on every tap; this fails on main"
        )
        XCTAssertEqual(store.snapshot().totals.charactersTyped, 58)
    }

    func testRecordCharacterHotPathIsMuchFasterThanReloadingDisk() throws {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeyboardLatency-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let seedURL = temp.appendingPathComponent("seed.json")
        let seed = KeyboardStatsStore(fileURL: seedURL)
        let calendar = Calendar(identifier: .gregorian)
        let today = Date()
        for dayOffset in 0..<KeyboardStatsSnapshot.maxDailyDays {
            let day = calendar.date(byAdding: .day, value: -dayOffset, to: today)!
            seed.recordTypedWord(at: day)
            seed.recordCharacter(at: day, debounced: false)
        }
        seed.flush()
        var seedJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: seedURL)) as! [String: Any]
        seedJSON["padding"] = String(repeating: "keyboard-stats-padding", count: 40_000)
        let seedData = try JSONSerialization.data(withJSONObject: seedJSON)

        let slowURL = temp.appendingPathComponent("slow.json")
        let fastURL = temp.appendingPathComponent("fast.json")
        try seedData.write(to: slowURL)
        try seedData.write(to: fastURL)

        let iterations = 300
        let slow = KeyboardStatsStore(fileURL: slowURL)
        slow.testingForceReloadEveryMutation = true
        let fast = KeyboardStatsStore(fileURL: fastURL)
        fast.testingForceReloadEveryMutation = false

        func timeStore(_ store: KeyboardStatsStore) -> Double {
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<iterations {
                store.recordCharacter(debounced: true)
            }
            return CFAbsoluteTimeGetCurrent() - start
        }

        _ = timeStore(slow)
        _ = timeStore(fast)
        let slowSeconds = timeStore(slow)
        let fastSeconds = timeStore(fast)

        XCTAssertGreaterThan(slow.testingDiskLoadCount, 0)
        XCTAssertEqual(fast.testingDiskLoadCount, 0)
        XCTAssertGreaterThan(
            slowSeconds / max(fastSeconds, 0.000_001),
            5,
            "forced disk reload \(slowSeconds)s vs hot path \(fastSeconds)s"
        )
    }

    func testStatsStoreReloadsWhenDiskIsNewerAndLocalStateIsClean() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeyboardLatency-reload-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let store = KeyboardStatsStore(fileURL: url)
        store.recordCharacter(at: Date(), debounced: false)

        let other = KeyboardStatsStore(fileURL: url)
        other.recordTypedWord(at: Date())
        other.flush()
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(2)],
            ofItemAtPath: url.path
        )

        let loads = store.testingDiskLoadCount
        store.recordCharacter(at: Date(), debounced: false)
        XCTAssertEqual(store.testingDiskLoadCount, loads + 1)
        XCTAssertEqual(store.snapshot().totals.wordsTyped, 1)
        XCTAssertEqual(store.snapshot().totals.charactersTyped, 2)
    }

    func testSpaceTapDoesNotChangeVisualKeyState() {
        var first = FullKeyboardModel()
        first.setShift(.off)
        var second = first
        XCTAssertEqual(first.handleSpace(beforeCursor: "hello", now: 1), .insert(" "))
        XCTAssertEqual(second.handleSpace(beforeCursor: "hello", now: 2), .insert(" "))
        XCTAssertEqual(first.visualKeyState, second.visualKeyState)
        XCTAssertNotEqual(first, second, "double-space timestamps must not be part of visual identity")

        XCTAssertTrue(KeyboardStatsPersistence.shouldReloadFromDisk(
            hasUnflushedLocalMutation: false,
            diskModificationDate: Date().addingTimeInterval(1),
            lastLoadedModificationDate: Date()
        ))
        XCTAssertFalse(KeyboardStatsPersistence.shouldReloadFromDisk(
            hasUnflushedLocalMutation: true,
            diskModificationDate: Date().addingTimeInterval(1),
            lastLoadedModificationDate: Date()
        ))
        XCTAssertFalse(KeyboardStatsPersistence.shouldReloadFromDisk(
            hasUnflushedLocalMutation: false,
            diskModificationDate: Date(),
            lastLoadedModificationDate: Date()
        ))
    }

    func testTouchDownFeedbackIsScheduledBeforeTextProxyRead() {
        XCTAssertTrue(KeyboardTouchDownSchedule.playsFeedbackBeforeTextProxyRead)
        XCTAssertTrue(KeyboardTouchDownSchedule.usesCachedDocumentPrefixForTargeting)
    }

    func testSpellCheckerCachesRepeatedLookups() {
        let checker = UIKitSpellChecker()
        XCTAssertTrue(checker.isWordValid("hello"))
        let afterFirst = checker.uncachedLookups
        XCTAssertEqual(afterFirst, 1)
        for _ in 0..<80 {
            XCTAssertTrue(checker.isWordValid("hello"))
        }
        XCTAssertEqual(checker.uncachedLookups, afterFirst)

        let guesses = checker.guesses(for: "helo")
        let afterGuess = checker.uncachedLookups
        XCTAssertEqual(checker.guesses(for: "helo"), guesses)
        XCTAssertEqual(checker.uncachedLookups, afterGuess)
    }

    @MainActor
    func testKeyTickDriverReusesPreparedFallbackGenerator() {
        let driver = CoreHapticsKeyTickDriver(supportsHaptics: false)
        driver.prepare()
        XCTAssertTrue(driver.hasPreparedFallback)
        XCTAssertEqual(driver.testingFallbackCreateCount, 1)
        driver.tick(strength: .light)
        driver.tick(strength: .medium)
        XCTAssertEqual(driver.testingFallbackCreateCount, 1)
        XCTAssertEqual(driver.testingFallbackTickCount, 2)
        driver.tearDown()
        XCTAssertFalse(driver.hasPreparedFallback)
    }

    func testKeyboardLatencyReportsAvailableMemory() {
        let bytes = KeyboardLatency.availableMemoryBytes()
        XCTAssertLessThanOrEqual(bytes, UInt64.max)
        let span = KeyboardLatency.begin(.launch)
        KeyboardLatency.end(.launch, span)
    }
}
