// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

nonisolated struct KeyboardTapEvent: Equatable, Sendable {
    let text: String
    let rawKey: String
    let point: CGPoint
    let claimed: Bool
    let slid: Bool
}

@MainActor
protocol KeyboardKeyPlaneDelegate: AnyObject {
    var currentModel: FullKeyboardModel { get }
    var currentReturnKeyType: UIReturnKeyType { get }
    var currentKeyboardType: UIKeyboardType { get }
    var isReturnEnabled: Bool { get }
    var isSwipeEnabled: Bool { get }
    var isQuickAccentsEnabled: Bool { get }
    var isTwoThumbSelectionEnabled: Bool { get }
    var spaceBarSubtitle: String { get }
    var textTarget: any KeyboardTextEditingTarget { get }

    func keyPlaneResolveKey(at point: CGPoint) -> DynamicKeyTargeting.Resolution?
    func keyPlaneSwipeContext() -> (personalOffsets: [Character: CGVector], preferredWords: Set<String>, bigramFollowers: [String])
    func keyPlaneDidPressKeyDown(_ kind: KeyboardKeyKind)
    func keyPlaneDidTriggerSelectionHaptic()
    func keyPlaneDidTriggerTrackpadHaptic(_ kind: TrackpadHapticKind)
    func keyPlaneDidTapCharacter(_ event: KeyboardTapEvent)
    func keyPlaneDidTapShift()
    func keyPlaneBeginShiftHold()
    func keyPlaneCommitShiftTap()
    func keyPlaneRestoreShift(_ shift: KeyboardShiftState)
    func keyPlaneDidTogglePage()
    func keyPlaneDidToggleSymbols()
    func keyPlaneBeginModifierPage(_ page: KeyboardPage)
    func keyPlaneRestoreModifierPage(_ page: KeyboardPage)
    func keyPlaneDidTapSpace()
    func keyPlaneDidTapReturn()
    func keyPlaneDidDeleteBackward(fromHoldRepeat: Bool)
    func keyPlaneDidDeleteWordSwipeChanged()
    func keyPlaneDidUpdateSwipePreview(_ word: String?)
    func keyPlaneDidCompleteSwipe(_ candidates: [SwipeDecoder.Candidate], fallbackStartChar: String)
    func keyPlaneDidUpdateSelection(_ presentation: TrackpadSelectionPresentation?)
}

/// CoreGraphics keycaps with multi-touch, touch-down response, key pop-ups, long-press
/// accents, SHARK2 swipe-typing, spacebar cursor trackpad, two-thumb selection, chorded modifiers, and word delete.
@MainActor
final class KeyboardKeyPlaneView: UIView {
    private enum TouchMode {
        case tap
        case modifierSlide(returnPage: KeyboardPage?, returnShift: KeyboardShiftState?, activeCharKey: KeyboardKeyItem?, chordedOtherTouch: Bool)
        case accentMenu
        case swipe(samples: [SwipeDecoder.Sample])
        case trackpad
        case selection
        case deleteRepeat
        case deleteWordSwipe(DeleteWordSwipe)
    }

    private struct TrackedTouch {
        let id: Int
        var key: KeyboardKeyItem
        let startPoint: CGPoint
        let startTime: TimeInterval
        var mode: TouchMode
        var claimed: Bool
        var slid: Bool
        var committed: Bool
        var holdWork: DispatchWorkItem?
    }

    static let functionLingerDuration: TimeInterval = 0.06
    static let balloonLingerDuration: TimeInterval = 0.045
    static let accentHoldDelay: TimeInterval = 0.40
    static let trackpadHoldDelay: TimeInterval = 0.32
    static let deleteHoldDelay: TimeInterval = 0.34
    static let trackpadFadeDuration: TimeInterval = 0.24
    static let trackpadKeycapAlpha: CGFloat = 0.6

    weak var delegate: (any KeyboardKeyPlaneDelegate)?

    var palette = FullKeyboardPalette(isDark: false) {
        didSet {
            guard palette != oldValue else { return }
            swipeTrailView.palette = palette
            calloutView.palette = palette
            accentCalloutView.palette = palette
            setNeedsDisplay()
        }
    }

    var layout: KeyboardPlaneLayout = KeyboardPlaneLayout.build(
        size: .zero,
        page: .letters,
        needsInputModeSwitchKey: true,
        returnKeyType: .default,
        isCompactHeight: false
    ) {
        didSet {
            if layout != oldValue {
                setNeedsDisplay()
            }
        }
    }

    let swipeTrailView = SwipeTrailView()
    let calloutView = KeyCalloutView()
    let accentCalloutView = AccentCalloutView()

    private var touchesByObjectID: [ObjectIdentifier: TrackedTouch] = [:]
    private var nextTouchID = 1
    private var pressedKinds: Set<KeyboardKeyKind> = []
    private var lingeringKinds: Set<KeyboardKeyKind> = []
    private var lingerWorkByKind: [KeyboardKeyKind: DispatchWorkItem] = [:]
    private var balloonDismissWork: DispatchWorkItem?

    private var deleteRepeatTimer: Timer?
    private var deleteRepeatStartedAt: TimeInterval = 0

    private let trackpadCursor = TrackpadCursorController()
    private var lastTrackpadPoint: CGPoint = .zero
    private var selectionSession: TrackpadSelectionSession?
    private var isTrackpadVisualActive = false
    private var glyphAlpha: CGFloat = 1.0
    private var glyphFadeAnim: (from: CGFloat, to: CGFloat, start: CFTimeInterval)?
    private var glyphFadeLink: CADisplayLink?

    private var lastLiveSwipeDecodeAt: TimeInterval = 0
    private var lastKeyTouchAt: TimeInterval?
    private var symbolImageCache: [String: UIImage] = [:]
    private var dirtyKeyKinds: Set<KeyboardKeyKind> = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        contentMode = .redraw
        isAccessibilityElement = false

        swipeTrailView.frame = bounds
        swipeTrailView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(swipeTrailView)

        calloutView.isHidden = true
        addSubview(calloutView)

        accentCalloutView.isHidden = true
        addSubview(accentCalloutView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        swipeTrailView.frame = bounds
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let inKeys = layout.keysFrame.contains(point)
        var inRim = false
        if !inKeys && point.y >= layout.keysFrame.minY - 6 && point.y < layout.keysFrame.minY && point.x >= layout.keysFrame.minX && point.x <= layout.keysFrame.maxX {
            if !touchesByObjectID.isEmpty {
                inRim = true
            } else if let last = lastKeyTouchAt, CACurrentMediaTime() - last < 0.35 {
                inRim = true
            }
        }
        guard inKeys || inRim else { return false }
        // Defer globe hit area to UIKit's real globe button overlay so native switcher works.
        if let globeKey = layout.key(for: .globe), globeKey.contains(point) {
            return false
        }
        return true
    }

    private func pointOnKeys(_ point: CGPoint) -> CGPoint {
        let top = layout.keysFrame.minY
        return point.y < top ? CGPoint(x: point.x, y: top + 0.5) : point
    }

    private func commitHeldRolloverTouches() {
        guard let delegate else { return }
        for oid in Array(touchesByObjectID.keys) {
            guard var tracked = touchesByObjectID[oid],
                  case .tap = tracked.mode,
                  !tracked.committed else {
                continue
            }
            switch tracked.key.kind {
            case .character(let raw):
                tracked.holdWork?.cancel()
                tracked.holdWork = nil
                let label = delegate.currentModel.displayedLabel(for: raw)
                delegate.keyPlaneDidTapCharacter(KeyboardTapEvent(
                    text: label,
                    rawKey: raw,
                    point: tracked.startPoint,
                    claimed: tracked.claimed,
                    slid: tracked.slid
                ))
                tracked.committed = true
                pressedKinds.remove(tracked.key.kind)
                touchesByObjectID[oid] = tracked
            case .space:
                tracked.holdWork?.cancel()
                tracked.holdWork = nil
                delegate.keyPlaneDidTapSpace()
                tracked.committed = true
                pressedKinds.remove(tracked.key.kind)
                touchesByObjectID[oid] = tracked
            default:
                break
            }
        }
    }

    func refreshKeys() {
        setNeedsDisplay()
    }

    private enum KeycapFont {
        static let letter = UIFont.systemFont(ofSize: 22, weight: .regular)
        static let letterWide = UIFont.systemFont(ofSize: 18, weight: .regular)
        static let numberRow = UIFont.systemFont(ofSize: 17.5, weight: .regular)
        static let space = UIFont.systemFont(ofSize: 13.5, weight: .regular)
        static let page = UIFont.systemFont(ofSize: 15.5, weight: .medium)
        static let symbols = UIFont.systemFont(ofSize: 14.5, weight: .medium)
        static let returnRegular = UIFont.systemFont(ofSize: 15.5, weight: .regular)
        static let returnAction = UIFont.systemFont(ofSize: 15.5, weight: .semibold)
    }

    private func cachedSymbol(name: String, size: CGFloat) -> UIImage? {
        let key = "\(name)|\(size)"
        if let cached = symbolImageCache[key] { return cached }
        let image = UIImage(
            systemName: name,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium)
        )
        if let image {
            symbolImageCache[key] = image
        }
        return image
    }

    private func invalidateKeys(_ kinds: Set<KeyboardKeyKind>) {
        dirtyKeyKinds.formUnion(kinds)
        var dirty = CGRect.null
        for item in layout.keys where dirtyKeyKinds.contains(item.kind) {
            dirty = dirty.union(item.frame.insetBy(dx: -4, dy: -6))
        }
        if dirty.isNull {
            setNeedsDisplay()
        } else {
            setNeedsDisplay(in: dirty)
        }
    }

    func cancelAllTouches() {
        for (_, tracked) in touchesByObjectID {
            tracked.holdWork?.cancel()
            if case .deleteWordSwipe(let swipe) = tracked.mode {
                swipe.finish()
            }
        }
        touchesByObjectID.removeAll()
        pressedKinds.removeAll()
        stopDeleteTimer()
        selectionSession = nil
        delegate?.keyPlaneDidUpdateSelection(nil)
        if isTrackpadVisualActive {
            endTrackpadVisuals()
        }
        trackpadCursor.end()
        swipeTrailView.clear()
        calloutView.dismiss()
        accentCalloutView.dismiss()
        delegate?.keyPlaneDidUpdateSwipePreview(nil)
        setNeedsDisplay()
    }

    func applySelectionAction(_ action: TrackpadSelectionAction) {
        guard let session = selectionSession, let delegate else {
            dismissSelection()
            return
        }
        _ = session.apply(action, to: delegate.textTarget)
        delegate.keyPlaneDidTriggerSelectionHaptic()
        dismissSelection()
    }

    func dismissSelection() {
        selectionSession = nil
        for (oid, var tracked) in touchesByObjectID {
            if case .selection = tracked.mode {
                tracked.mode = .tap
                tracked.committed = true
                touchesByObjectID[oid] = tracked
            }
        }
        trackpadCursor.end()
        if isTrackpadVisualActive {
            endTrackpadVisuals()
        }
        delegate?.keyPlaneDidUpdateSelection(nil)
        setNeedsDisplay()
    }

    // MARK: - Touch Handling

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let delegate else { return }
        if selectionSession?.phase == .actions {
            dismissSelection()
            return
        }
        if selectionSession?.phase == .selecting {
            return
        }

        for touch in touches {
            let point = pointOnKeys(touch.location(in: self))

            if delegate.isTwoThumbSelectionEnabled,
               let trackpadEntry = touchesByObjectID.first(where: {
                   if case .trackpad = $0.value.mode { return true }
                   return false
               }) {
                let oid = ObjectIdentifier(touch)
                let tid = nextTouchID
                nextTouchID += 1

                var primaryTracked = trackpadEntry.value
                primaryTracked.holdWork?.cancel()
                primaryTracked.holdWork = nil
                primaryTracked.mode = .selection
                touchesByObjectID[trackpadEntry.key] = primaryTracked

                let secondaryTracked = TrackedTouch(
                    id: tid,
                    key: primaryTracked.key,
                    startPoint: point,
                    startTime: touch.timestamp,
                    mode: .selection,
                    claimed: false,
                    slid: true,
                    committed: true,
                    holdWork: nil
                )
                touchesByObjectID[oid] = secondaryTracked

                let proxy = delegate.textTarget
                let session = TrackpadSelectionSession(
                    beforeCursor: proxy.documentContextBeforeInput ?? "",
                    afterCursor: proxy.documentContextAfterInput ?? "",
                    primaryTouchID: primaryTracked.id,
                    primaryPoint: lastTrackpadPoint,
                    secondaryTouchID: tid,
                    secondaryPoint: point,
                    time: touch.timestamp
                )
                selectionSession = session
                trackpadCursor.end()
                calloutView.dismiss()
                delegate.keyPlaneDidTriggerTrackpadHaptic(.latch)
                delegate.keyPlaneDidUpdateSelection(session.presentation)
                setNeedsDisplay()
                return
            }

            guard let stockKey = layout.key(at: point) else { continue }
            lastKeyTouchAt = CACurrentMediaTime()
            let previouslyPressed = pressedKinds
            // Click and haptic first: dynamic targeting may read the host text proxy.
            delegate.keyPlaneDidPressKeyDown(stockKey.kind)
            commitHeldRolloverTouches()

            let resolved = delegate.keyPlaneResolveKey(at: point)
            let key = resolved?.key ?? stockKey
            if key.kind.isCharacter {
                for (modOID, var modTracked) in touchesByObjectID {
                    if case .modifierSlide(let retPage, let retShift, let activeChar, false) = modTracked.mode {
                        modTracked.mode = .modifierSlide(
                            returnPage: retPage,
                            returnShift: retShift,
                            activeCharKey: activeChar,
                            chordedOtherTouch: true
                        )
                        touchesByObjectID[modOID] = modTracked
                    }
                }
            }
            let claimed = resolved?.wasClaimed ?? false
            let oid = ObjectIdentifier(touch)
            let tid = nextTouchID
            nextTouchID += 1

            var tracked = TrackedTouch(
                id: tid,
                key: key,
                startPoint: point,
                startTime: touch.timestamp,
                mode: .tap,
                claimed: claimed,
                slid: false,
                committed: false,
                holdWork: nil
            )
            pressedKinds.insert(key.kind)
            balloonDismissWork?.cancel()
            balloonDismissWork = nil

            switch key.kind {
            case .character(let raw):
                let label = delegate.currentModel.displayedLabel(for: raw)
                showBalloon(for: key, label: label)
                let work = DispatchWorkItem { [weak self] in
                    self?.activateAccentMenuIfStillPressed(objectID: oid)
                }
                tracked.holdWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.accentHoldDelay, execute: work)

            case .space:
                calloutView.dismiss()
                let work = DispatchWorkItem { [weak self] in
                    self?.activateTrackpadIfStillPressed(objectID: oid)
                }
                tracked.holdWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.trackpadHoldDelay, execute: work)

            case .delete:
                calloutView.dismiss()
                delegate.keyPlaneDidDeleteBackward(fromHoldRepeat: false)
                let work = DispatchWorkItem { [weak self] in
                    self?.startDeleteRepeatIfStillPressed(objectID: oid)
                }
                tracked.holdWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.deleteHoldDelay, execute: work)

            case .pageToggle:
                calloutView.dismiss()
                if delegate.currentModel.page == .letters {
                    delegate.keyPlaneBeginModifierPage(.numbers)
                    tracked.mode = .modifierSlide(returnPage: .letters, returnShift: nil, activeCharKey: nil, chordedOtherTouch: false)
                }

            case .symbolsToggle:
                calloutView.dismiss()
                if delegate.currentModel.page == .numbers {
                    delegate.keyPlaneBeginModifierPage(.symbols)
                    tracked.mode = .modifierSlide(returnPage: .numbers, returnShift: nil, activeCharKey: nil, chordedOtherTouch: false)
                }

            case .shift:
                calloutView.dismiss()
                if delegate.currentModel.page == .letters && delegate.currentModel.shift == .off {
                    delegate.keyPlaneBeginShiftHold()
                    tracked.mode = .modifierSlide(returnPage: nil, returnShift: .off, activeCharKey: nil, chordedOtherTouch: false)
                }

            default:
                calloutView.dismiss()
            }

            touchesByObjectID[oid] = tracked
            invalidateKeys(previouslyPressed.union(pressedKinds).union([stockKey.kind, key.kind]))
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let delegate else { return }
        for touch in touches {
            let oid = ObjectIdentifier(touch)
            guard var tracked = touchesByObjectID[oid] else { continue }
            let point = touch.location(in: self)

            switch tracked.mode {
            case .modifierSlide(let returnPage, let returnShift, let activeCharKey, let chordedOtherTouch):
                let hitKey = layout.key(at: point)
                if let hitKey, hitKey.kind.isCharacter {
                    if hitKey != activeCharKey {
                        if let oldKind = activeCharKey?.kind {
                            pressedKinds.remove(oldKind)
                        }
                        pressedKinds.insert(hitKey.kind)
                        if let raw = hitKey.character {
                            let label = delegate.currentModel.displayedLabel(for: raw)
                            showBalloon(for: hitKey, label: label)
                        }
                        delegate.keyPlaneDidTriggerSelectionHaptic()
                        tracked.mode = .modifierSlide(
                            returnPage: returnPage,
                            returnShift: returnShift,
                            activeCharKey: hitKey,
                            chordedOtherTouch: chordedOtherTouch
                        )
                        touchesByObjectID[oid] = tracked
                        setNeedsDisplay()
                    }
                } else if let activeCharKey {
                    pressedKinds.remove(activeCharKey.kind)
                    calloutView.dismiss()
                    tracked.mode = .modifierSlide(
                        returnPage: returnPage,
                        returnShift: returnShift,
                        activeCharKey: nil,
                        chordedOtherTouch: chordedOtherTouch
                    )
                    touchesByObjectID[oid] = tracked
                    setNeedsDisplay()
                }

            case .accentMenu:
                if accentCalloutView.track(pointInContainer: point) {
                    delegate.keyPlaneDidTriggerSelectionHaptic()
                }
                touchesByObjectID[oid] = tracked

            case .swipe(var samples):
                samples.append(SwipeDecoder.Sample(point: point, time: touch.timestamp))
                swipeTrailView.append(point)
                tracked.mode = .swipe(samples: samples)
                touchesByObjectID[oid] = tracked

                if touch.timestamp - lastLiveSwipeDecodeAt >= 0.055 {
                    lastLiveSwipeDecodeAt = touch.timestamp
                    let swipeCtx = delegate.keyPlaneSwipeContext()
                    let preview = SwipeDecoder.decode(
                        samples: samples,
                        keyCenters: layout.letterCenters,
                        pitch: layout.keyPitch,
                        maxResults: 1,
                        personalOffsets: swipeCtx.personalOffsets,
                        preferredWords: swipeCtx.preferredWords,
                        bigramFollowers: swipeCtx.bigramFollowers
                    ).first?.word
                    if let preview {
                        let styled = applyCaseToSwipedWord(preview, shift: delegate.currentModel.shift)
                        delegate.keyPlaneDidUpdateSwipePreview(styled)
                    }
                }

            case .trackpad:
                lastTrackpadPoint = point
                let proxy = delegate.textTarget
                let result = trackpadCursor.advance(
                    to: point,
                    time: touch.timestamp,
                    beforeCursor: proxy.documentContextBeforeInput,
                    afterCursor: proxy.documentContextAfterInput
                )
                if result.characterDelta != 0 {
                    proxy.adjustTextPosition(byCharacterOffset: result.characterDelta)
                    delegate.keyPlaneDidTriggerTrackpadHaptic(.characterStep)
                } else if result.hitWall {
                    delegate.keyPlaneDidTriggerTrackpadHaptic(.wallStop)
                }
                touchesByObjectID[oid] = tracked

            case .selection:
                if let session = selectionSession, session.move(touchID: tracked.id, to: point, time: touch.timestamp) {
                    delegate.keyPlaneDidTriggerTrackpadHaptic(.characterStep)
                    delegate.keyPlaneDidUpdateSelection(session.presentation)
                }
                touchesByObjectID[oid] = tracked

            case .deleteRepeat:
                if point.x < tracked.startPoint.x - max(18, layout.letterWidth * 0.65) {
                    stopDeleteTimer()
                    let swipe = DeleteWordSwipe(
                        target: delegate.textTarget,
                        touchID: tracked.id,
                        startX: tracked.startPoint.x,
                        keyWidth: layout.letterWidth
                    )
                    swipe.onStepHaptic = { [weak delegate] in
                        delegate?.keyPlaneDidTriggerSelectionHaptic()
                    }
                    swipe.move(to: point.x)
                    delegate.keyPlaneDidDeleteWordSwipeChanged()
                    tracked.mode = .deleteWordSwipe(swipe)
                    touchesByObjectID[oid] = tracked
                }

            case .deleteWordSwipe(let swipe):
                if swipe.move(to: point.x) {
                    delegate.keyPlaneDidDeleteWordSwipeChanged()
                }
                touchesByObjectID[oid] = tracked

            case .tap:
                if tracked.committed { break }

                if tracked.key.kind == .delete {
                    let triggerDist = max(18, layout.letterWidth * 0.65)
                    if point.x < tracked.startPoint.x - triggerDist {
                        tracked.holdWork?.cancel()
                        tracked.holdWork = nil
                        stopDeleteTimer()
                        let swipe = DeleteWordSwipe(
                            target: delegate.textTarget,
                            touchID: tracked.id,
                            startX: tracked.startPoint.x,
                            keyWidth: layout.letterWidth
                        )
                        swipe.onStepHaptic = { [weak delegate] in
                            delegate?.keyPlaneDidTriggerSelectionHaptic()
                        }
                        swipe.move(to: point.x)
                        delegate.keyPlaneDidDeleteWordSwipeChanged()
                        tracked.mode = .deleteWordSwipe(swipe)
                        touchesByObjectID[oid] = tracked
                        break
                    }
                }

                // Bottom-row downward slip onto the spacebar rescues missed spaces while typing.
                if tracked.key.kind.isCharacter,
                   tracked.key.row == 2,
                   tracked.startPoint.y >= tracked.key.frame.midY,
                   point.y - tracked.startPoint.y >= 12,
                   point.y - tracked.startPoint.y > abs(point.x - tracked.startPoint.x),
                   let spaceKey = layout.key(at: point),
                   spaceKey.kind == .space {
                    tracked.holdWork?.cancel()
                    tracked.holdWork = nil
                    calloutView.dismiss()
                    pressedKinds.remove(tracked.key.kind)
                    tracked.key = spaceKey
                    tracked.claimed = false
                    tracked.slid = true
                    pressedKinds.insert(.space)
                    touchesByObjectID[oid] = tracked
                    setNeedsDisplay()
                    break
                }

                if case .character(let ch) = tracked.key.kind,
                   !tracked.key.isNumberRow,
                   delegate.isSwipeEnabled,
                   delegate.currentModel.page == .letters,
                   let first = ch.lowercased().first, first >= "a" && first <= "z" {
                    let travel = hypot(point.x - tracked.startPoint.x, point.y - tracked.startPoint.y)
                    let activation = min(max(16, layout.letterWidth * 0.68), 26)
                    if travel >= activation {
                        tracked.holdWork?.cancel()
                        tracked.holdWork = nil
                        calloutView.dismiss()
                        pressedKinds.remove(tracked.key.kind)
                        let initialSamples = [
                            SwipeDecoder.Sample(point: tracked.startPoint, time: tracked.startTime),
                            SwipeDecoder.Sample(point: point, time: touch.timestamp),
                        ]
                        lastLiveSwipeDecodeAt = touch.timestamp
                        swipeTrailView.begin(at: tracked.startPoint)
                        swipeTrailView.append(point)
                        tracked.mode = .swipe(samples: initialSamples)
                        touchesByObjectID[oid] = tracked
                        setNeedsDisplay()
                        break
                    }
                }

                // For non-swiping drags across character keys, smoothly follow key under finger.
                if tracked.key.kind.isCharacter,
                   let movedKey = layout.key(at: point),
                   movedKey.kind.isCharacter,
                   movedKey != tracked.key {
                    tracked.holdWork?.cancel()
                    tracked.holdWork = nil
                    pressedKinds.remove(tracked.key.kind)
                    tracked.key = movedKey
                    tracked.slid = true
                    tracked.claimed = false
                    pressedKinds.insert(movedKey.kind)
                    if let raw = movedKey.character {
                        let label = delegate.currentModel.displayedLabel(for: raw)
                        showBalloon(for: movedKey, label: label)
                    }
                    touchesByObjectID[oid] = tracked
                    setNeedsDisplay()
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let delegate else { return }
        for touch in touches {
            let oid = ObjectIdentifier(touch)
            guard let tracked = touchesByObjectID.removeValue(forKey: oid) else { continue }
            tracked.holdWork?.cancel()
            pressedKinds.remove(tracked.key.kind)

            switch tracked.mode {
            case .modifierSlide(let returnPage, let returnShift, let activeCharKey, let chordedOtherTouch):
                if let charKey = activeCharKey, let raw = charKey.character {
                    pressedKinds.remove(charKey.kind)
                    let label = delegate.currentModel.displayedLabel(for: raw)
                    delegate.keyPlaneDidTapCharacter(KeyboardTapEvent(
                        text: label,
                        rawKey: raw,
                        point: tracked.startPoint,
                        claimed: false,
                        slid: true
                    ))
                    scheduleBalloonDismiss(after: Self.balloonLingerDuration)
                    if let returnPage {
                        delegate.keyPlaneRestoreModifierPage(returnPage)
                    } else if let returnShift {
                        delegate.keyPlaneRestoreShift(returnShift)
                    }
                } else if chordedOtherTouch {
                    if let returnPage {
                        delegate.keyPlaneRestoreModifierPage(returnPage)
                    } else if let returnShift {
                        delegate.keyPlaneRestoreShift(returnShift)
                    }
                } else if returnShift != nil {
                    delegate.keyPlaneCommitShiftTap()
                    lingerFunctionKey(.shift)
                } else {
                    lingerFunctionKey(tracked.key.kind)
                }

            case .accentMenu:
                let picked = accentCalloutView.currentSelection
                accentCalloutView.dismiss()
                calloutView.dismiss()
                if let picked {
                    delegate.keyPlaneDidTapCharacter(KeyboardTapEvent(
                        text: picked,
                        rawKey: picked,
                        point: tracked.startPoint,
                        claimed: false,
                        slid: true
                    ))
                }

            case .swipe(let samples):
                swipeTrailView.end()
                delegate.keyPlaneDidUpdateSwipePreview(nil)
                var finalSamples = samples
                let liftPoint = touch.location(in: self)
                finalSamples.append(SwipeDecoder.Sample(point: liftPoint, time: touch.timestamp))
                let rawStart = tracked.key.character ?? ""
                let fallbackLabel = delegate.currentModel.displayedLabel(for: rawStart)
                let swipeCtx = delegate.keyPlaneSwipeContext()
                let decoded = SwipeDecoder.decode(
                    samples: finalSamples,
                    keyCenters: layout.letterCenters,
                    pitch: layout.keyPitch,
                    maxResults: 3,
                    personalOffsets: swipeCtx.personalOffsets,
                    preferredWords: swipeCtx.preferredWords,
                    bigramFollowers: swipeCtx.bigramFollowers
                )
                delegate.keyPlaneDidCompleteSwipe(decoded, fallbackStartChar: fallbackLabel)

            case .trackpad:
                trackpadCursor.end()
                endTrackpadVisuals()
                lingerFunctionKey(tracked.key.kind)

            case .selection:
                if let session = selectionSession {
                    if session.lift(touchID: tracked.id) {
                        delegate.keyPlaneDidUpdateSelection(session.presentation)
                    } else {
                        dismissSelection()
                    }
                } else {
                    endTrackpadVisuals()
                }
                lingerFunctionKey(.space)

            case .deleteRepeat:
                stopDeleteTimer()
                lingerFunctionKey(.delete)

            case .deleteWordSwipe(let swipe):
                swipe.finish()
                lingerFunctionKey(.delete)

            case .tap:
                lastKeyTouchAt = CACurrentMediaTime()
                switch tracked.key.kind {
                case .character(let raw):
                    if !tracked.committed {
                        let label = delegate.currentModel.displayedLabel(for: raw)
                        delegate.keyPlaneDidTapCharacter(KeyboardTapEvent(
                            text: label,
                            rawKey: raw,
                            point: tracked.startPoint,
                            claimed: tracked.claimed,
                            slid: tracked.slid
                        ))
                    }
                    scheduleBalloonDismiss(after: Self.balloonLingerDuration)
                case .shift:
                    delegate.keyPlaneDidTapShift()
                    lingerFunctionKey(.shift)
                case .symbolsToggle:
                    delegate.keyPlaneDidToggleSymbols()
                    lingerFunctionKey(.symbolsToggle)
                case .pageToggle:
                    delegate.keyPlaneDidTogglePage()
                    lingerFunctionKey(.pageToggle)
                case .space:
                    if !tracked.committed {
                        delegate.keyPlaneDidTapSpace()
                    }
                    lingerFunctionKey(.space)
                case .return:
                    delegate.keyPlaneDidTapReturn()
                    lingerFunctionKey(.return)
                case .delete:
                    lingerFunctionKey(.delete)
                case .globe:
                    break
                }
            }
        }
        setNeedsDisplay()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let oid = ObjectIdentifier(touch)
            guard let tracked = touchesByObjectID.removeValue(forKey: oid) else { continue }
            tracked.holdWork?.cancel()
            pressedKinds.remove(tracked.key.kind)
            switch tracked.mode {
            case .modifierSlide(let returnPage, let returnShift, let activeCharKey, _):
                if let activeCharKey {
                    pressedKinds.remove(activeCharKey.kind)
                }
                if let returnPage {
                    delegate?.keyPlaneRestoreModifierPage(returnPage)
                } else if let returnShift {
                    delegate?.keyPlaneRestoreShift(returnShift)
                }
            case .accentMenu:
                accentCalloutView.dismiss()
            case .swipe:
                swipeTrailView.clear()
                delegate?.keyPlaneDidUpdateSwipePreview(nil)
            case .trackpad:
                trackpadCursor.end()
                endTrackpadVisuals()
            case .selection:
                dismissSelection()
            case .deleteRepeat:
                stopDeleteTimer()
            case .deleteWordSwipe(let swipe):
                swipe.finish()
            case .tap:
                break
            }
        }
        calloutView.dismiss()
        setNeedsDisplay()
    }

    // MARK: - Hold Actions

    private func activateAccentMenuIfStillPressed(objectID: ObjectIdentifier) {
        guard var tracked = touchesByObjectID[objectID],
              case .tap = tracked.mode,
              let rawChar = tracked.key.character,
              let model = delegate?.currentModel else { return }

        let uppercase = model.page == .letters && model.shift != .off
        let quickAccents = delegate?.isQuickAccentsEnabled ?? false
        let keyboardType = delegate?.currentKeyboardType ?? .default
        guard let optSet = AccentCatalog.options(
            for: rawChar,
            uppercase: uppercase,
            preferPrimaryAccent: quickAccents,
            keyboardType: keyboardType
        ) else { return }

        calloutView.dismiss()
        tracked.mode = .accentMenu
        touchesByObjectID[objectID] = tracked
        accentCalloutView.show(
            options: optSet.options,
            defaultIndex: optSet.defaultIndex,
            above: tracked.key.frame,
            containerSize: bounds.size
        )
        delegate?.keyPlaneDidTriggerSelectionHaptic()
        setNeedsDisplay()
    }

    private func activateTrackpadIfStillPressed(objectID: ObjectIdentifier) {
        guard var tracked = touchesByObjectID[objectID],
              case .tap = tracked.mode,
              tracked.key.kind == .space else { return }

        tracked.mode = .trackpad
        touchesByObjectID[objectID] = tracked
        lastTrackpadPoint = tracked.startPoint
        trackpadCursor.begin(at: tracked.startPoint, time: CACurrentMediaTime())
        beginTrackpadVisuals()
        delegate?.keyPlaneDidTriggerTrackpadHaptic(.latch)
    }

    private func startDeleteRepeatIfStillPressed(objectID: ObjectIdentifier) {
        guard var tracked = touchesByObjectID[objectID],
              case .tap = tracked.mode,
              tracked.key.kind == .delete else { return }

        tracked.mode = .deleteRepeat
        touchesByObjectID[objectID] = tracked
        deleteRepeatStartedAt = CACurrentMediaTime()
        stopDeleteTimer()
        deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let elapsed = CACurrentMediaTime() - self.deleteRepeatStartedAt
                guard let delegate = self.delegate else { return }
                if elapsed >= 1.5 {
                    let swipeTemp = DeleteWordSwipe(
                        target: delegate.textTarget,
                        touchID: 0,
                        startX: 0,
                        keyWidth: 40
                    )
                    swipeTemp.move(to: -42)
                    swipeTemp.finish()
                    delegate.keyPlaneDidTriggerSelectionHaptic()
                    delegate.keyPlaneDidDeleteWordSwipeChanged()
                } else {
                    delegate.keyPlaneDidDeleteBackward(fromHoldRepeat: true)
                }
            }
        }
    }

    private func stopDeleteTimer() {
        deleteRepeatTimer?.invalidate()
        deleteRepeatTimer = nil
    }

    private func showBalloon(for key: KeyboardKeyItem, label: String) {
        let balloon = layout.balloon(for: key)
        calloutView.show(balloon: balloon, label: label)
        bringSubviewToFront(calloutView)
        bringSubviewToFront(accentCalloutView)
    }

    private func scheduleBalloonDismiss(after delay: TimeInterval) {
        balloonDismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.calloutView.dismiss()
        }
        balloonDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func lingerFunctionKey(_ kind: KeyboardKeyKind) {
        guard kind.isFunction else { return }
        lingerWorkByKind[kind]?.cancel()
        lingeringKinds.insert(kind)
        invalidateKeys([kind])
        let work = DispatchWorkItem { [weak self] in
            self?.lingeringKinds.remove(kind)
            self?.lingerWorkByKind.removeValue(forKey: kind)
            self?.invalidateKeys([kind])
        }
        lingerWorkByKind[kind] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.functionLingerDuration, execute: work)
    }

    // MARK: - Trackpad Glyph Fade

    private func beginTrackpadVisuals() {
        isTrackpadVisualActive = true
        animateGlyphAlpha(to: 0)
        setNeedsDisplay()
    }

    private func endTrackpadVisuals() {
        isTrackpadVisualActive = false
        animateGlyphAlpha(to: 1)
        setNeedsDisplay()
    }

    private func animateGlyphAlpha(to target: CGFloat) {
        if UIAccessibility.isReduceMotionEnabled {
            glyphFadeLink?.invalidate()
            glyphFadeLink = nil
            glyphFadeAnim = nil
            glyphAlpha = target
            setNeedsDisplay()
            return
        }
        glyphFadeAnim = (from: glyphAlpha, to: target, start: CACurrentMediaTime())
        if glyphFadeLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(stepGlyphFade))
            link.add(to: .main, forMode: .common)
            glyphFadeLink = link
        }
    }

    @objc private func stepGlyphFade() {
        guard let anim = glyphFadeAnim else {
            glyphFadeLink?.invalidate()
            glyphFadeLink = nil
            return
        }
        let elapsed = CACurrentMediaTime() - anim.start
        let t = max(0, min(1, elapsed / Self.trackpadFadeDuration))
        let eased = t * (2 - t)
        glyphAlpha = anim.from + (anim.to - anim.from) * CGFloat(eased)
        if t >= 1 {
            glyphAlpha = anim.to
            glyphFadeAnim = nil
            glyphFadeLink?.invalidate()
            glyphFadeLink = nil
        }
        setNeedsDisplay()
    }

    private func applyCaseToSwipedWord(_ word: String, shift: KeyboardShiftState) -> String {
        switch shift {
        case .off: word
        case .shifted: word.prefix(1).uppercased() + word.dropFirst()
        case .capsLock: word.uppercased()
        }
    }

    // MARK: - Drawing

    override func draw(_ rect: CGRect) {
        KeyboardLatency.measure(.draw) {
            drawKeys(in: rect)
        }
        dirtyKeyKinds.removeAll(keepingCapacity: true)
    }

    private func drawKeys(in rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let delegate else { return }
        let model = delegate.currentModel
        let activePressed = pressedKinds.union(lingeringKinds)
        let capAlpha: CGFloat = isTrackpadVisualActive ? Self.trackpadKeycapAlpha : 1.0
        let clipped = !rect.isNull && !rect.isEmpty && !rect.equalTo(bounds)

        for item in layout.keys {
            if clipped && !item.frame.insetBy(dx: -4, dy: -6).intersects(rect) {
                continue
            }
            let isPressed = activePressed.contains(item.kind)
            drawKey(
                item,
                in: ctx,
                model: model,
                returnKeyType: delegate.currentReturnKeyType,
                returnEnabled: delegate.isReturnEnabled,
                spaceSubtitle: delegate.spaceBarSubtitle,
                isPressed: isPressed,
                keycapAlpha: capAlpha,
                glyphAlpha: glyphAlpha
            )
        }
    }

    private func drawKey(
        _ key: KeyboardKeyItem,
        in ctx: CGContext,
        model: FullKeyboardModel,
        returnKeyType: UIReturnKeyType,
        returnEnabled: Bool,
        spaceSubtitle: String,
        isPressed: Bool,
        keycapAlpha: CGFloat,
        glyphAlpha: CGFloat
    ) {
        let frame = key.frame
        let r = layout.cornerRadius

        let fill: UIColor
        var glyphColor = palette.keyText
        var textLabel: String?
        var symbolName: String?
        var symbolSize: CGFloat = 17
        var font = KeycapFont.letter

        switch key.kind {
        case .character(let raw):
            let shown = model.displayedLabel(for: raw)
            textLabel = shown
            fill = isPressed ? palette.keyHeldFill : palette.keyFill
            if key.isNumberRow {
                font = KeycapFont.numberRow
            } else {
                font = shown.count > 1 ? KeycapFont.letterWide : KeycapFont.letter
            }

        case .space:
            fill = isPressed ? palette.spaceHeldFill : palette.keyFill
            textLabel = spaceSubtitle
            glyphColor = palette.keyTextMuted
            font = KeycapFont.space

        case .shift:
            let active = model.shift != .off
            if model.shift == .capsLock {
                symbolName = "capslock.fill"
                fill = palette.shiftActiveFill
                glyphColor = palette.shiftActiveText
            } else if active {
                symbolName = "shift.fill"
                fill = palette.shiftActiveFill
                glyphColor = palette.shiftActiveText
            } else {
                symbolName = "shift"
                fill = isPressed ? palette.functionHeldFill : palette.functionFill
            }
            symbolSize = 16.5

        case .delete:
            symbolName = isPressed ? "delete.left.fill" : "delete.left"
            fill = isPressed ? palette.functionHeldFill : palette.functionFill
            symbolSize = 17

        case .pageToggle:
            textLabel = key.label
            fill = isPressed ? palette.functionHeldFill : palette.functionFill
            font = KeycapFont.page

        case .symbolsToggle:
            textLabel = key.label
            fill = isPressed ? palette.functionHeldFill : palette.functionFill
            font = KeycapFont.symbols

        case .globe:
            symbolName = "globe"
            fill = isPressed ? palette.functionHeldFill : palette.functionFill
            symbolSize = 17.5

        case .return:
            let isAction = returnKeyType != .default
            if isAction {
                if returnEnabled {
                    fill = isPressed ? palette.actionPressedFill : palette.actionFill
                    glyphColor = .white
                } else {
                    fill = palette.actionDisabledFill
                    glyphColor = palette.returnDisabledInk
                }
            } else {
                fill = isPressed ? palette.functionHeldFill : palette.functionFill
            }
            textLabel = FullKeyboardModel.returnKeyLabel(for: returnKeyType)
            font = isAction ? KeycapFont.returnAction : KeycapFont.returnRegular
        }

        let shadow: UIColor = (isPressed || isTrackpadVisualActive) ? .clear : palette.keyShadow
        ctx.fillKeycap(frame, fill: fill.withAlphaComponent(fill.cgColor.alpha * keycapAlpha), shadow: shadow, radius: r)

        guard glyphAlpha > 0.01 else { return }
        let finalInk = glyphColor.withAlphaComponent(glyphColor.cgColor.alpha * glyphAlpha)

        if let symbolName,
           let img = cachedSymbol(name: symbolName, size: symbolSize)?
            .withTintColor(finalInk, renderingMode: .alwaysOriginal) {
            let s = img.size
            img.draw(in: CGRect(
                x: frame.midX - s.width * 0.5,
                y: frame.midY - s.height * 0.5,
                width: s.width,
                height: s.height
            ))
        } else if let textLabel {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: finalInk,
            ]
            let ns = textLabel as NSString
            let size = ns.size(withAttributes: attrs)
            let yAdjust: CGFloat = key.kind.isCharacter ? -0.5 : 0
            ns.draw(
                in: CGRect(
                    x: frame.midX - size.width * 0.5,
                    y: frame.midY - size.height * 0.5 + yAdjust,
                    width: size.width,
                    height: size.height
                ),
                withAttributes: attrs
            )
        }
    }

    deinit {
        deleteRepeatTimer?.invalidate()
        glyphFadeLink?.invalidate()
    }
}
