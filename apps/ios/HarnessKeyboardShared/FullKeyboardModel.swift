import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum KeyboardPage: Equatable, Sendable {
    case letters
    case numbers
    case symbols
}

enum KeyboardShiftState: Equatable, Sendable {
    case off
    case shifted
    case capsLock
}

struct FullKeyboardModel: Equatable, Sendable {
    static let doubleTapThresholdSeconds: TimeInterval = 0.35
    static let doubleSpaceThresholdSeconds: TimeInterval = 0.45

    private(set) var page: KeyboardPage = .letters
    private(set) var shift: KeyboardShiftState = .shifted
    private var lastShiftTapAt: TimeInterval?
    private var hasManualShift = false
    private var isHoldingShift = false
    private var lastSpaceTapAt: TimeInterval = 0
    private var typedOnNonLetterPage: Bool = false

    static let letterRows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"],
    ]

    static let numberRows: [[String]] = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
        [".", ",", "?", "!", "'"],
    ]

    static let symbolRows: [[String]] = [
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
        ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"],
        [".", ",", "?", "!", "'"],
    ]

    var rows: [[String]] {
        switch page {
        case .letters: Self.letterRows
        case .numbers: Self.numberRows
        case .symbols: Self.symbolRows
        }
    }

    var isUppercased: Bool {
        page == .letters && shift != .off
    }

    var visualKeyState: KeyboardVisualKeyState {
        KeyboardVisualKeyState(page: page, shift: shift)
    }

    func displayedLabel(for key: String) -> String {
        guard page == .letters else { return key }
        return shift == .off ? key.lowercased() : key.uppercased()
    }

    mutating func tapShift(now: TimeInterval) {
        guard page == .letters else { return }
        if shift == .capsLock {
            shift = .off
            hasManualShift = false
        } else if isDoubleShiftTap(now: now) {
            shift = .capsLock
            hasManualShift = false
        } else {
            shift = shift == .off ? .shifted : .off
            hasManualShift = true
        }
        lastShiftTapAt = now
    }

    mutating func beginShiftHold() {
        guard page == .letters else { return }
        if shift == .off {
            isHoldingShift = true
            shift = .shifted
        }
    }

    mutating func commitShiftTap(now: TimeInterval) {
        guard page == .letters else { return }
        isHoldingShift = false
        shift = isDoubleShiftTap(now: now) ? .capsLock : .shifted
        hasManualShift = shift != .capsLock
        lastShiftTapAt = now
    }

    private func isDoubleShiftTap(now: TimeInterval) -> Bool {
        guard let lastShiftTapAt else { return false }
        return now - lastShiftTapAt <= Self.doubleTapThresholdSeconds
    }

    mutating func setShift(_ next: KeyboardShiftState) {
        guard page == .letters else { return }
        if !isHoldingShift { hasManualShift = false }
        isHoldingShift = false
        shift = next
    }

    mutating func selectPage(_ next: KeyboardPage) {
        page = next
        typedOnNonLetterPage = false
    }

    mutating func toggleNumbersAndLetters() {
        typedOnNonLetterPage = false
        switch page {
        case .letters:
            page = .numbers
        case .numbers, .symbols:
            page = .letters
        }
    }

    mutating func toggleSymbolsAndNumbers() {
        typedOnNonLetterPage = false
        switch page {
        case .numbers:
            page = .symbols
        case .symbols, .letters:
            page = .numbers
        }
    }

    mutating func didInsertCharacter(_ text: String) {
        guard !text.isEmpty else { return }
        lastShiftTapAt = nil
        if page != .letters {
            typedOnNonLetterPage = true
        } else {
            hasManualShift = false
            if shift == .shifted && !isHoldingShift { shift = .off }
        }
    }

    private static let closingPunctuation = "\"'”’)]}»›"

    #if canImport(UIKit)
    mutating func handleSpace(
        beforeCursor: String?,
        now: TimeInterval,
        autocapitalizationType: UITextAutocapitalizationType? = nil
    ) -> SpaceAction {
        defer { lastSpaceTapAt = now }
        if page != .letters && typedOnNonLetterPage {
            page = .letters
            typedOnNonLetterPage = false
            return .insert(" ")
        }
        guard now - lastSpaceTapAt <= Self.doubleSpaceThresholdSeconds,
              let before = beforeCursor,
              before.hasSuffix(" ") else {
            return .insert(" ")
        }
        let ending = before.dropLast()
        guard let last = ending.reversed().drop(while: Self.closingPunctuation.contains).first,
              last.isLetter || last.isNumber else {
            return .insert(" ")
        }
        syncShiftToContext(
            beforeCursor: String(ending) + ". ",
            hasText: true,
            autocapitalizationType: autocapitalizationType
        )
        return .replaceTrailingSpaceWithPeriodAndSpace
    }
    #endif

    mutating func handleReturn() {
        if page != .letters {
            page = .letters
            typedOnNonLetterPage = false
        }
    }

    enum SpaceAction: Equatable, Sendable {
        case insert(String)
        case replaceTrailingSpaceWithPeriodAndSpace
    }

    #if canImport(UIKit)
    mutating func syncShiftToContext(
        beforeCursor: String?,
        hasText: Bool,
        autocapitalizationType: UITextAutocapitalizationType?
    ) {
        guard page == .letters, shift != .capsLock, !hasManualShift, !isHoldingShift else { return }
        shift = Self.shouldAutoCapitalize(beforeCursor, hasText: hasText, type: autocapitalizationType ?? .sentences)
            ? .shifted : .off
    }

    private static func shouldAutoCapitalize(
        _ beforeCursor: String?,
        hasText: Bool,
        type: UITextAutocapitalizationType
    ) -> Bool {
        switch type {
        case .none: return false
        case .allCharacters: return true
        default: break
        }
        guard let beforeCursor, !beforeCursor.isEmpty else { return !hasText }
        let reversed = beforeCursor.reversed()
        let trailingWhitespace = reversed.prefix(while: \.isWhitespace)
        guard !trailingWhitespace.isEmpty else { return false }
        if type == .words || trailingWhitespace.contains(where: \.isNewline) { return true }
        let preceding = reversed.dropFirst(trailingWhitespace.count)
        guard let last = preceding.drop(while: closingPunctuation.contains).first else { return preceding.isEmpty }
        return last == "." || last == "!" || last == "?"
    }

    static func returnKeyLabel(for type: UIReturnKeyType) -> String {
        switch type {
        case .go: "go"
        case .google: "google"
        case .join: "join"
        case .next: "next"
        case .route: "route"
        case .search: "search"
        case .send: "send"
        case .yahoo: "yahoo"
        case .done: "done"
        case .emergencyCall: "SOS"
        case .continue: "continue"
        default: "return"
        }
    }
    #endif
}
