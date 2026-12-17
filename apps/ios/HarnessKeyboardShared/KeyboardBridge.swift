import Foundation

enum KeyboardAppGroup {
    static let suiteName = "group.harness.codegraff.ios"

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName)
    }

    static var tempAudioDirectory: URL {
        let base = containerURL ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("KeyboardAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var statsFileURL: URL {
        let base = containerURL ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("KeyboardStats.json")
    }

    static var adaptiveTouchFileURL: URL {
        let base = containerURL ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("adaptive-touch-v1.json")
    }

    static var typingLearningFileURL: URL {
        let base = containerURL ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("typing-learning-v1.json")
    }
}

enum KeyboardDarwinNotification {
    static let startDictation = "group.harness.codegraff.ios.keyboard.start"
    static let stopDictation = "group.harness.codegraff.ios.keyboard.stop"
    static let cancelDictation = "group.harness.codegraff.ios.keyboard.cancel"
    static let resultUpdated = "group.harness.codegraff.ios.keyboard.result"
    static let fullAccessChanged = "group.harness.codegraff.ios.keyboard.fullAccess"

    private final class HandlerBox: @unchecked Sendable {
        let lock = NSLock()
        var handlers: [String: [UUID: @Sendable () -> Void]] = [:]

        func add(name: String, handler: @escaping @Sendable () -> Void) -> UUID {
            let id = UUID()
            lock.lock()
            let needsRegistration = handlers[name] == nil
            handlers[name, default: [:]][id] = handler
            lock.unlock()

            if needsRegistration {
                let center = CFNotificationCenterGetDarwinNotifyCenter()
                CFNotificationCenterAddObserver(
                    center,
                    Unmanaged.passUnretained(self).toOpaque(),
                    { _, observer, nameRef, _, _ in
                        guard let observer, let nameRef else { return }
                        let box = Unmanaged<HandlerBox>.fromOpaque(observer).takeUnretainedValue()
                        let key = nameRef.rawValue as String
                        box.fire(name: key)
                    },
                    name as CFString,
                    nil,
                    .deliverImmediately
                )
            }
            return id
        }

        func remove(name: String, token: UUID) {
            lock.lock()
            handlers[name]?.removeValue(forKey: token)
            lock.unlock()
        }

        func fire(name: String) {
            lock.lock()
            let callbacks = Array((handlers[name] ?? [:]).values)
            lock.unlock()
            for cb in callbacks {
                cb()
            }
        }
    }

    private static let box = HandlerBox()

    static func post(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    @discardableResult
    static func observe(_ name: String, handler: @escaping @Sendable () -> Void) -> UUID {
        box.add(name: name, handler: handler)
    }

    static func removeObserver(name: String, token: UUID) {
        box.remove(name: name, token: token)
    }
}

enum KeyboardDictationState: Equatable, Codable, Sendable {
    case idle
    case warmReady
    case recording
    case transcribing
    case error(String)
}

struct KeyboardPendingTranscript: Equatable, Codable, Sendable {
    var id: String
    var text: String
    var rawText: String
    var createdAt: TimeInterval
    var translatedTarget: String?
}

enum KeyHapticStrength: String, Codable, CaseIterable, Equatable, Sendable {
    case off
    case light
    case medium
    case strong

    var title: String {
        switch self {
        case .off: "Off"
        case .light: "Light"
        case .medium: "Medium"
        case .strong: "Strong"
        }
    }
}

nonisolated enum KeyboardHandedness: String, Codable, CaseIterable, Equatable, Sendable {
    case standard
    case left
    case right

    var title: String {
        switch self {
        case .standard: "Standard"
        case .left: "Left-Handed"
        case .right: "Right-Handed"
        }
    }
}

enum DictationStyleChoice: String, Codable, CaseIterable, Equatable, Sendable {
    case polished
    case clean
    case lowercase

    var title: String {
        switch self {
        case .polished: "Polished"
        case .clean: "Clean (no period)"
        case .lowercase: "Lowercase"
        }
    }

    static func from(settings: KeyboardDictationSettings) -> DictationStyleChoice {
        if settings.lowercase { return .lowercase }
        if settings.stripFinalPeriod { return .clean }
        return .polished
    }

    func apply(to settings: inout KeyboardDictationSettings) {
        switch self {
        case .polished:
            settings.stripFinalPeriod = false
            settings.lowercase = false
        case .clean:
            settings.stripFinalPeriod = true
            settings.lowercase = false
        case .lowercase:
            settings.stripFinalPeriod = true
            settings.lowercase = true
        }
    }
}

nonisolated enum KeyboardPresence {
    static let heartbeatWindow: TimeInterval = 7

    static func isShown(
        shownAt: TimeInterval?,
        hiddenAt: TimeInterval?,
        heartbeat: TimeInterval?,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        guard let shownAt, shownAt > 0 else { return false }
        if let hiddenAt, hiddenAt >= shownAt { return false }
        return now - max(shownAt, heartbeat ?? 0) < heartbeatWindow
    }
}

nonisolated struct KeyboardOffCenterInsight: Codable, Equatable, Identifiable, Sendable {
    var id: String { key }
    let key: String
    let dxPitch: Float
    let dyPitch: Float
    let direction: String
}

struct KeyboardDictationSettings: Equatable, Codable, Sendable {
    var translateEnabled: Bool = false
    var translateTargetCode: String = "es"
    var replacements: String = ""
    var stripFinalPeriod: Bool = false
    var lowercase: Bool = false
    var preferCohereWhenWarm: Bool = true
    var keepWarmSession: Bool = true
    var swipeTypingEnabled: Bool = true
    var hapticStrength: KeyHapticStrength = .medium
    var keyClicksEnabled: Bool = true
    var autoCorrectEnabled: Bool = true
    var dynamicKeyTargetsEnabled: Bool = true
    var adaptiveTypingEnabled: Bool = true
    var numberRowEnabled: Bool = false
    var commaPeriodKeysEnabled: Bool = false
    var quickAccentsEnabled: Bool = false
    var keyColorTheme: KeyboardColorTheme = .automatic
    var twoThumbSelectionEnabled: Bool = true
    var handedness: KeyboardHandedness = .standard
    var liveWordsOverlayEnabled: Bool = true
    var smartPunctuationEnabled: Bool = true
    var emojiSuggestionsEnabled: Bool = true

    init(
        translateEnabled: Bool = false,
        translateTargetCode: String = "es",
        replacements: String = "",
        stripFinalPeriod: Bool = false,
        lowercase: Bool = false,
        preferCohereWhenWarm: Bool = true,
        keepWarmSession: Bool = true,
        swipeTypingEnabled: Bool = true,
        hapticStrength: KeyHapticStrength = .medium,
        keyClicksEnabled: Bool = true,
        autoCorrectEnabled: Bool = true,
        dynamicKeyTargetsEnabled: Bool = true,
        adaptiveTypingEnabled: Bool = true,
        numberRowEnabled: Bool = false,
        commaPeriodKeysEnabled: Bool = false,
        quickAccentsEnabled: Bool = false,
        keyColorTheme: KeyboardColorTheme = .automatic,
        twoThumbSelectionEnabled: Bool = true,
        handedness: KeyboardHandedness = .standard,
        liveWordsOverlayEnabled: Bool = true,
        smartPunctuationEnabled: Bool = true,
        emojiSuggestionsEnabled: Bool = true
    ) {
        self.translateEnabled = translateEnabled
        self.translateTargetCode = translateTargetCode
        self.replacements = replacements
        self.stripFinalPeriod = stripFinalPeriod
        self.lowercase = lowercase
        self.preferCohereWhenWarm = preferCohereWhenWarm
        self.keepWarmSession = keepWarmSession
        self.swipeTypingEnabled = swipeTypingEnabled
        self.hapticStrength = hapticStrength
        self.keyClicksEnabled = keyClicksEnabled
        self.autoCorrectEnabled = autoCorrectEnabled
        self.dynamicKeyTargetsEnabled = dynamicKeyTargetsEnabled
        self.adaptiveTypingEnabled = adaptiveTypingEnabled
        self.numberRowEnabled = numberRowEnabled
        self.commaPeriodKeysEnabled = commaPeriodKeysEnabled
        self.quickAccentsEnabled = quickAccentsEnabled
        self.keyColorTheme = keyColorTheme
        self.twoThumbSelectionEnabled = twoThumbSelectionEnabled
        self.handedness = handedness
        self.liveWordsOverlayEnabled = liveWordsOverlayEnabled
        self.smartPunctuationEnabled = smartPunctuationEnabled
        self.emojiSuggestionsEnabled = emojiSuggestionsEnabled
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        translateEnabled = try container.decodeIfPresent(Bool.self, forKey: .translateEnabled) ?? false
        translateTargetCode = try container.decodeIfPresent(String.self, forKey: .translateTargetCode) ?? "es"
        replacements = try container.decodeIfPresent(String.self, forKey: .replacements) ?? ""
        stripFinalPeriod = try container.decodeIfPresent(Bool.self, forKey: .stripFinalPeriod) ?? false
        lowercase = try container.decodeIfPresent(Bool.self, forKey: .lowercase) ?? false
        preferCohereWhenWarm = try container.decodeIfPresent(Bool.self, forKey: .preferCohereWhenWarm) ?? true
        keepWarmSession = try container.decodeIfPresent(Bool.self, forKey: .keepWarmSession) ?? true
        swipeTypingEnabled = try container.decodeIfPresent(Bool.self, forKey: .swipeTypingEnabled) ?? true
        hapticStrength = try container.decodeIfPresent(KeyHapticStrength.self, forKey: .hapticStrength) ?? .medium
        keyClicksEnabled = try container.decodeIfPresent(Bool.self, forKey: .keyClicksEnabled) ?? true
        autoCorrectEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoCorrectEnabled) ?? true
        dynamicKeyTargetsEnabled = try container.decodeIfPresent(Bool.self, forKey: .dynamicKeyTargetsEnabled) ?? true
        adaptiveTypingEnabled = try container.decodeIfPresent(Bool.self, forKey: .adaptiveTypingEnabled) ?? true
        numberRowEnabled = try container.decodeIfPresent(Bool.self, forKey: .numberRowEnabled) ?? false
        commaPeriodKeysEnabled = try container.decodeIfPresent(Bool.self, forKey: .commaPeriodKeysEnabled) ?? false
        quickAccentsEnabled = try container.decodeIfPresent(Bool.self, forKey: .quickAccentsEnabled) ?? false
        keyColorTheme = try container.decodeIfPresent(KeyboardColorTheme.self, forKey: .keyColorTheme) ?? .automatic
        twoThumbSelectionEnabled = try container.decodeIfPresent(Bool.self, forKey: .twoThumbSelectionEnabled) ?? true
        handedness = try container.decodeIfPresent(KeyboardHandedness.self, forKey: .handedness) ?? .standard
        liveWordsOverlayEnabled = try container.decodeIfPresent(Bool.self, forKey: .liveWordsOverlayEnabled) ?? true
        smartPunctuationEnabled = try container.decodeIfPresent(Bool.self, forKey: .smartPunctuationEnabled) ?? true
        emojiSuggestionsEnabled = try container.decodeIfPresent(Bool.self, forKey: .emojiSuggestionsEnabled) ?? true
    }
}

struct KeyboardDictationHistoryItem: Equatable, Codable, Identifiable, Sendable {
    var id: String
    var text: String
    var rawText: String
    var createdAt: TimeInterval
    var model: String
    var translatedTarget: String?
}

final class KeyboardBridge: @unchecked Sendable {
    static let shared = KeyboardBridge()

    static let warmLifetimeSeconds: TimeInterval = 180
    static let maxHistoryCount = 50

    private enum Keys {
        static let state = "kb.dictation.state.v1"
        static let warmHeartbeat = "kb.dictation.warmHeartbeat.v1"
        static let pendingTranscript = "kb.dictation.pendingTranscript.v1"
        static let settings = "kb.dictation.settings.v1"
        static let history = "kb.dictation.history.v1"
        static let fullAccess = "kb.dictation.fullAccess.v1"
        static let keyboardSeenAt = "kb.dictation.keyboardSeenAt.v1"
        static let liveLevel = "kb.dictation.liveLevel.v1"
        static let liveSettledText = "kb.dictation.liveSettledText.v1"
        static let liveVolatileText = "kb.dictation.liveVolatileText.v1"
        static let appMicAllowed = "kb.app.micAllowed.v1"
        static let lastEmptyAt = "kb.dictation.lastEmptyAt.v1"
        static let successCount = "kb.dictation.successCount.v1"
        static let shownAt = "kb.presence.shownAt.v1"
        static let hiddenAt = "kb.presence.hiddenAt.v1"
        static let presenceHeartbeat = "kb.presence.heartbeat.v1"
        static let adaptiveTouchResetAt = "kb.adaptiveTouch.resetAt.v1"
        static let adaptiveTouchSummaryTaps = "kb.adaptiveTouch.summaryTaps.v1"
        static let adaptiveTouchSummaryActive = "kb.adaptiveTouch.summaryActive.v1"
        static let adaptiveTouchOffCenterInsights = "kb.adaptiveTouch.offCenterInsights.v1"
        static let typingLearningResetAt = "kb.typingLearning.resetAt.v1"
        static let typingLearningFixesCount = "kb.typingLearning.fixesCount.v1"
        static let typingLearningWordsCount = "kb.typingLearning.wordsCount.v1"
        static let typingLearningBigramsCount = "kb.typingLearning.bigramsCount.v1"
    }

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: KeyboardAppGroup.suiteName) ?? .standard
    }

    var state: KeyboardDictationState {
        get { decode(KeyboardDictationState.self, forKey: Keys.state) ?? .idle }
        set { encode(newValue, forKey: Keys.state) }
    }

    var warmHeartbeat: TimeInterval {
        get { defaults.double(forKey: Keys.warmHeartbeat) }
        set { defaults.set(newValue, forKey: Keys.warmHeartbeat) }
    }

    func isWarmActive(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        let hb = warmHeartbeat
        guard hb > 0 else { return false }
        return (now - hb) <= Self.warmLifetimeSeconds
    }

    func canStartWarmCapture(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        // The three-minute session lifetime is not a liveness check. The host
        // renews every five seconds; tolerate one missed beat plus scheduling jitter.
        let beat = warmHeartbeat
        guard beat > 0, (0...12).contains(now - beat), state == .warmReady else { return false }
        let options = settings
        return options.keepWarmSession && options.preferCohereWhenWarm
    }

    var lastObservedFullAccess: Bool {
        get { defaults.bool(forKey: Keys.fullAccess) }
        set { defaults.set(newValue, forKey: Keys.fullAccess) }
    }

    var lastKeyboardSeenAt: TimeInterval {
        get { defaults.double(forKey: Keys.keyboardSeenAt) }
        set { defaults.set(newValue, forKey: Keys.keyboardSeenAt) }
    }

    var appMicrophoneAllowed: Bool {
        get { defaults.bool(forKey: Keys.appMicAllowed) }
        set { defaults.set(newValue, forKey: Keys.appMicAllowed) }
    }

    var lastEmptyDictationAt: TimeInterval {
        get { defaults.double(forKey: Keys.lastEmptyAt) }
        set { defaults.set(newValue, forKey: Keys.lastEmptyAt) }
    }

    var successfulDictationCount: Int {
        get { defaults.integer(forKey: Keys.successCount) }
        set { defaults.set(newValue, forKey: Keys.successCount) }
    }

    var keyboardShownAt: TimeInterval? {
        defaults.object(forKey: Keys.shownAt) as? TimeInterval
    }

    var keyboardHiddenAt: TimeInterval? {
        defaults.object(forKey: Keys.hiddenAt) as? TimeInterval
    }

    var keyboardPresenceHeartbeat: TimeInterval? {
        defaults.object(forKey: Keys.presenceHeartbeat) as? TimeInterval
    }

    func recordKeyboardShown(hasFullAccess: Bool, now: TimeInterval = Date().timeIntervalSince1970) {
        defaults.set(now, forKey: Keys.shownAt)
        defaults.set(now, forKey: Keys.presenceHeartbeat)
        lastKeyboardSeenAt = now
        reportFullAccess(hasFullAccess)
    }

    func heartbeatKeyboardPresence(hasFullAccess: Bool, now: TimeInterval = Date().timeIntervalSince1970) {
        defaults.set(now, forKey: Keys.presenceHeartbeat)
        lastKeyboardSeenAt = now
        if lastObservedFullAccess != hasFullAccess {
            reportFullAccess(hasFullAccess)
        }
    }

    func recordKeyboardHidden(now: TimeInterval = Date().timeIntervalSince1970) {
        defaults.set(now, forKey: Keys.hiddenAt)
    }

    func isKeyboardCurrentlyShown(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        KeyboardPresence.isShown(
            shownAt: keyboardShownAt,
            hiddenAt: keyboardHiddenAt,
            heartbeat: keyboardPresenceHeartbeat,
            now: now
        )
    }

    func reportFullAccess(_ granted: Bool) {
        lastObservedFullAccess = granted
        KeyboardDarwinNotification.post(KeyboardDarwinNotification.fullAccessChanged)
    }

    var liveLevel: Double {
        get { defaults.double(forKey: Keys.liveLevel) }
        set { defaults.set(newValue, forKey: Keys.liveLevel) }
    }

    var liveSettledText: String {
        get { defaults.string(forKey: Keys.liveSettledText) ?? "" }
        set { defaults.set(newValue, forKey: Keys.liveSettledText) }
    }

    var liveVolatileText: String {
        get { defaults.string(forKey: Keys.liveVolatileText) ?? "" }
        set { defaults.set(newValue, forKey: Keys.liveVolatileText) }
    }

    func clearLivePreviewText() {
        defaults.set("", forKey: Keys.liveSettledText)
        defaults.set("", forKey: Keys.liveVolatileText)
    }

    var settings: KeyboardDictationSettings {
        get { decode(KeyboardDictationSettings.self, forKey: Keys.settings) ?? KeyboardDictationSettings() }
        set { encode(newValue, forKey: Keys.settings) }
    }

    func updateSettings(_ transform: (inout KeyboardDictationSettings) -> Void) {
        var current = settings
        transform(&current)
        settings = current
    }

    func publishPendingTranscript(_ transcript: KeyboardPendingTranscript) {
        encode(transcript, forKey: Keys.pendingTranscript)
        KeyboardDarwinNotification.post(KeyboardDarwinNotification.resultUpdated)
    }

    func peekPendingTranscript() -> KeyboardPendingTranscript? {
        decode(KeyboardPendingTranscript.self, forKey: Keys.pendingTranscript)
    }

    func takePendingTranscript(id: String, keyboardVisible: Bool) -> KeyboardPendingTranscript? {
        guard keyboardVisible, let item = peekPendingTranscript(), item.id == id else { return nil }
        defaults.removeObject(forKey: Keys.pendingTranscript)
        return item
    }

    @discardableResult
    func consumePendingTranscript() -> KeyboardPendingTranscript? {
        guard let item = peekPendingTranscript() else { return nil }
        defaults.removeObject(forKey: Keys.pendingTranscript)
        return item
    }

    var history: [KeyboardDictationHistoryItem] {
        get { decode([KeyboardDictationHistoryItem].self, forKey: Keys.history) ?? [] }
        set {
            let trimmed = Array(newValue.prefix(Self.maxHistoryCount))
            encode(trimmed, forKey: Keys.history)
        }
    }

    func appendHistory(_ item: KeyboardDictationHistoryItem) {
        var list = history
        list.insert(item, at: 0)
        history = list
    }

    func clearHistory() {
        defaults.removeObject(forKey: Keys.history)
    }

    var adaptiveTouchResetAt: TimeInterval {
        get { defaults.double(forKey: Keys.adaptiveTouchResetAt) }
        set { defaults.set(newValue, forKey: Keys.adaptiveTouchResetAt) }
    }

    var adaptiveTouchSummary: (taps: Int, active: Bool) {
        get {
            (
                defaults.integer(forKey: Keys.adaptiveTouchSummaryTaps),
                defaults.bool(forKey: Keys.adaptiveTouchSummaryActive)
            )
        }
        set {
            defaults.set(newValue.taps, forKey: Keys.adaptiveTouchSummaryTaps)
            defaults.set(newValue.active, forKey: Keys.adaptiveTouchSummaryActive)
        }
    }

    var adaptiveTouchOffCenterInsights: [KeyboardOffCenterInsight] {
        get { decode([KeyboardOffCenterInsight].self, forKey: Keys.adaptiveTouchOffCenterInsights) ?? [] }
        set { encode(newValue, forKey: Keys.adaptiveTouchOffCenterInsights) }
    }

    var typingLearningResetAt: TimeInterval {
        get { defaults.double(forKey: Keys.typingLearningResetAt) }
        set { defaults.set(newValue, forKey: Keys.typingLearningResetAt) }
    }

    var typingLearningSummary: (fixes: Int, words: Int, bigrams: Int) {
        get {
            (
                defaults.integer(forKey: Keys.typingLearningFixesCount),
                defaults.integer(forKey: Keys.typingLearningWordsCount),
                defaults.integer(forKey: Keys.typingLearningBigramsCount)
            )
        }
        set {
            defaults.set(newValue.fixes, forKey: Keys.typingLearningFixesCount)
            defaults.set(newValue.words, forKey: Keys.typingLearningWordsCount)
            defaults.set(newValue.bigrams, forKey: Keys.typingLearningBigramsCount)
        }
    }

    func resetTypingLearning(now: TimeInterval = Date().timeIntervalSince1970) {
        let nextAdaptiveReset = max(now, adaptiveTouchResetAt + 0.001)
        let nextTypingReset = max(now, typingLearningResetAt + 0.001)
        adaptiveTouchResetAt = nextAdaptiveReset
        typingLearningResetAt = nextTypingReset
        adaptiveTouchSummary = (0, false)
        adaptiveTouchOffCenterInsights = []
        typingLearningSummary = (0, 0, 0)
        try? FileManager.default.removeItem(at: KeyboardAppGroup.adaptiveTouchFileURL)
        try? FileManager.default.removeItem(at: KeyboardAppGroup.typingLearningFileURL)
        LearnedWordsStore.shared.reset()
        TypingLearningStore.shared.reset(now: nextTypingReset)
    }

    private func encode<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? encoder.encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private func decode<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? decoder.decode(type, from: data)
    }
}
