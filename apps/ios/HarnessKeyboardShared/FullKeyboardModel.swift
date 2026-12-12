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
    private var lastShiftTapAt: TimeInterval = 0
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

    func displayedLabel(for key: String) -> String {
        guard page == .letters else { return key }
        return shift == .off ? key.lowercased() : key.uppercased()
    }

    mutating func tapShift(now: TimeInterval) {
        guard page == .letters else { return }
        switch shift {
        case .off:
            if now - lastShiftTapAt <= Self.doubleTapThresholdSeconds {
                shift = .capsLock
            } else {
                shift = .shifted
            }
        case .shifted:
            if now - lastShiftTapAt <= Self.doubleTapThresholdSeconds {
                shift = .capsLock
            } else {
                shift = .off
            }
        case .capsLock:
            shift = .off
        }
        lastShiftTapAt = now
    }

    mutating func beginShiftHold() {
        guard page == .letters else { return }
        if shift == .off {
            shift = .shifted
        }
    }

    mutating func commitShiftTap(now: TimeInterval) {
        guard page == .letters else { return }
        if now - lastShiftTapAt <= Self.doubleTapThresholdSeconds {
            shift = .capsLock
        } else {
            shift = .shifted
        }
        lastShiftTapAt = now
    }

    mutating func setShift(_ next: KeyboardShiftState) {
        guard page == .letters else { return }
        shift = next
    }

    mutating func selectPage(_ next: KeyboardPage) {
        page = next
        typedOnNonLetterPage = false
        if next != .letters {
            shift = .off
        }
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

    mutating func didInsertCharacter(_ text: String = "") {
        if page != .letters {
            typedOnNonLetterPage = true
        } else if shift == .shifted {
            shift = .off
        }
        if let last = text.last, (last == "." || last == "!" || last == "?") {
            // Leave auto-caps ready after sentence punctuation when explicitly triggered.
        }
    }

    mutating func handleSpace(beforeCursor: String?, now: TimeInterval) -> SpaceAction {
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
        let trimmed = before.dropLast()
        guard let prev = trimmed.last, prev.isLetter || prev.isNumber || prev == ")" || prev == "\"" else {
            return .insert(" ")
        }
        if page == .letters && shift == .off {
            shift = .shifted
        }
        return .replaceTrailingSpaceWithPeriodAndSpace
    }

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

    mutating func syncShiftToContext(beforeCursor: String?) {
        guard page == .letters, shift != .capsLock else { return }
        guard let before = beforeCursor, !before.isEmpty else {
            shift = .shifted
            return
        }
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") || before.hasSuffix("\n") {
            shift = .shifted
        } else if shift == .shifted && before.last?.isWhitespace == false {
            shift = .off
        }
    }

    #if canImport(UIKit)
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
