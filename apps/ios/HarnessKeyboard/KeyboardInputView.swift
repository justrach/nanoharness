// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Root input view of the keyboard extension. `UIDevice.current.playInputClick()` only plays
/// Apple's keyboard click sound while the root `UIInputView` itself conforms to
/// `UIInputViewAudioFeedback` and returns `true` for `enableInputClicksWhenVisible`.
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
