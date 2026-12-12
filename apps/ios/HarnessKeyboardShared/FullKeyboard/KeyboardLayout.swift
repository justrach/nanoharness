// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import CoreGraphics
import Foundation
import UIKit

nonisolated enum KeyboardKeyKind: Hashable, Sendable {
    case character(String)
    case shift
    case symbolsToggle
    case delete
    case pageToggle
    case globe
    case space
    case `return`

    var isCharacter: Bool {
        if case .character = self { return true }
        return false
    }

    var isFunction: Bool { !isCharacter }
}

nonisolated struct KeyboardKeyItem: Equatable, Sendable {
    let kind: KeyboardKeyKind
    let row: Int
    let frame: CGRect
    let hitFrame: CGRect
    let gapHitFrame: CGRect?
    let label: String
    let isNumberRow: Bool

    init(
        kind: KeyboardKeyKind,
        row: Int,
        frame: CGRect,
        hitFrame: CGRect,
        gapHitFrame: CGRect?,
        label: String,
        isNumberRow: Bool = false
    ) {
        self.kind = kind
        self.row = row
        self.frame = frame
        self.hitFrame = hitFrame
        self.gapHitFrame = gapHitFrame
        self.label = label
        self.isNumberRow = isNumberRow
    }

    var character: String? {
        if case .character(let ch) = kind { return ch }
        return nil
    }

    func contains(_ point: CGPoint) -> Bool {
        hitFrame.contains(point) || gapHitFrame?.contains(point) == true
    }
}

nonisolated struct KeyBalloonGeometry: Equatable, Sendable {
    static let bubbleHeight: CGFloat = 65
    static let neck: CGFloat = 3.5
    static let extraWidth: CGFloat = 23.33
    static let minimumBubbleHeight: CGFloat = 50

    let keyFrame: CGRect
    let bubbleFrame: CGRect

    var bounds: CGRect { bubbleFrame.union(keyFrame) }
}

nonisolated struct KeyboardPlaneLayout: Equatable, Sendable {
    let size: CGSize
    let stripFrame: CGRect
    let keysFrame: CGRect
    let oneHandedGutterFrame: CGRect?
    let handedness: KeyboardHandedness
    let keys: [KeyboardKeyItem]
    let letterCenters: [Character: CGPoint]
    let keyPitch: CGSize
    let cornerRadius: CGFloat
    let letterWidth: CGFloat

    // Match the measured phone screens, not the keyboard host: iOS centers the
    // extension in a narrower platter, and a wide iPad/phone host isn't a Duo.
    private nonisolated enum DuoPosture: Equatable, Sendable {
        case cover, unfoldedTall, unfoldedWide

        static func match(screenWidth: CGFloat, screenHeight: CGFloat, isPad: Bool) -> Self? {
            guard !isPad else { return nil }
            func matches(_ width: CGFloat, _ height: CGFloat) -> Bool {
                abs(screenWidth - width) <= 1 && abs(screenHeight - height) <= 1
            }
            if matches(466, 678) { return .cover }
            if matches(669, 951) { return .unfoldedTall }
            if matches(951, 669) { return .unfoldedWide }
            return nil
        }

        var screenInset: CGFloat {
            switch self {
            case .cover: 18.5
            case .unfoldedTall: 19
            case .unfoldedWide: 86
            }
        }
    }

    private nonisolated struct VerticalMetrics {
        let stripHeight: CGFloat
        let topPad: CGFloat
        let bottomPad: CGFloat
        let rowGap: CGFloat
        let keyHeight: CGFloat
        let numberRowHeight: CGFloat

        init(isCompactHeight: Bool, screenHeight: CGFloat, isPad: Bool, duo: DuoPosture?) {
            let isTall = screenHeight >= 900
            stripHeight = isCompactHeight ? 40 : 44
            numberRowHeight = isCompactHeight ? 30 : 34
            if let duo {
                // Hex's measurements of Apple's keyboard on the Duo. iOS already
                // leaves a band above the extension on the unfolded screen.
                switch duo {
                case .cover:
                    keyHeight = 45
                    rowGap = 11
                    bottomPad = 7
                    topPad = 8
                case .unfoldedTall:
                    keyHeight = 49.6
                    rowGap = 14.1
                    bottomPad = 3.3
                    topPad = 0
                case .unfoldedWide:
                    keyHeight = 41.7
                    rowGap = 13.4
                    bottomPad = 4
                    topPad = 0
                }
            } else if isPad {
                // Keep the existing iPad height and spacing for the four main rows.
                topPad = isCompactHeight ? 3 : 5
                bottomPad = isCompactHeight ? 4 : 6
                rowGap = isCompactHeight ? 6 : 9.5
                let baseHeight: CGFloat = isCompactHeight ? 214 : (isTall ? 278 : 268)
                keyHeight = (baseHeight - stripHeight - topPad - bottomPad - 3 * rowGap) / 4
            } else {
                topPad = 8
                bottomPad = isCompactHeight ? 4 : (isTall ? 7 : 0)
                rowGap = isCompactHeight ? 8 : 11
                keyHeight = isCompactHeight ? 32 : (isTall ? 45 : 43)
            }
        }

        var numberBandHeight: CGFloat { numberRowHeight + rowGap }

        func preferredHeight(showsNumberRow: Bool) -> CGFloat {
            stripHeight + topPad + 4 * keyHeight + 3 * rowGap + bottomPad
                + (showsNumberRow ? numberBandHeight : 0)
        }
    }

    static func preferredHeight(
        isCompactHeight: Bool,
        screenHeight: CGFloat,
        isPad: Bool,
        showsNumberRow: Bool,
        screenWidth: CGFloat = 0
    ) -> CGFloat {
        let duo = DuoPosture.match(screenWidth: screenWidth, screenHeight: screenHeight, isPad: isPad)
        return VerticalMetrics(
            isCompactHeight: isCompactHeight && duo == nil, screenHeight: screenHeight, isPad: isPad, duo: duo
        ).preferredHeight(showsNumberRow: showsNumberRow)
    }

    static func build(
        size: CGSize,
        page: KeyboardPage,
        needsInputModeSwitchKey: Bool,
        returnKeyType: UIReturnKeyType,
        isCompactHeight: Bool,
        showsNumberRow: Bool = false,
        showsCommaPeriodKeys: Bool = false,
        keyboardType: UIKeyboardType = .default,
        handedness: KeyboardHandedness = .standard,
        screenHeight: CGFloat = 0,
        isPad: Bool = false,
        screenWidth: CGFloat = 0
    ) -> KeyboardPlaneLayout {
        let duo = DuoPosture.match(screenWidth: screenWidth, screenHeight: screenHeight, isPad: isPad)
        // The Duo's wide posture uses its dedicated layout, not landscape phone sizing.
        let usesCompactHeight = isCompactHeight && duo == nil
        let metrics = VerticalMetrics(
            isCompactHeight: usesCompactHeight, screenHeight: screenHeight, isPad: isPad, duo: duo
        )
        let stripHeight = metrics.stripHeight
        let stripFrame = CGRect(x: 0, y: 0, width: size.width, height: stripHeight)
        let fullKeysHeight = max(0, size.height - stripHeight)

        let activeHandedness: KeyboardHandedness = (!usesCompactHeight && size.width >= 340) ? handedness : .standard
        let planeOriginX: CGFloat
        let planeWidth: CGFloat
        let oneHandedGutterFrame: CGRect?
        switch activeHandedness {
        case .standard:
            planeOriginX = 0
            planeWidth = size.width
            oneHandedGutterFrame = nil
        case .left:
            let dockWidth = min(312, max(276, floor(size.width * 0.81)))
            planeOriginX = 0
            planeWidth = dockWidth
            let gutterW = max(0, size.width - dockWidth)
            oneHandedGutterFrame = gutterW > 0 ? CGRect(x: dockWidth, y: stripHeight, width: gutterW, height: fullKeysHeight) : nil
        case .right:
            let dockWidth = min(312, max(276, floor(size.width * 0.81)))
            planeOriginX = max(0, size.width - dockWidth)
            planeWidth = dockWidth
            oneHandedGutterFrame = planeOriginX > 0 ? CGRect(x: 0, y: stripHeight, width: planeOriginX, height: fullKeysHeight) : nil
        }

        let keysFrame = CGRect(x: planeOriginX, y: stripHeight, width: planeWidth, height: fullKeysHeight)
        let planeMaxX = keysFrame.maxX

        let leftSpaceKey: String?
        let rightSpaceKey: String?
        if page == .letters {
            if keyboardType == .URL || keyboardType == .webSearch {
                leftSpaceKey = "/"
                rightSpaceKey = "."
            } else if keyboardType == .emailAddress {
                leftSpaceKey = "@"
                rightSpaceKey = "."
            } else if showsCommaPeriodKeys {
                leftSpaceKey = ","
                rightSpaceKey = "."
            } else {
                leftSpaceKey = nil
                rightSpaceKey = nil
            }
        } else {
            leftSpaceKey = nil
            rightSpaceKey = nil
        }

        let fullWidthDuo = activeHandedness == .standard ? duo : nil
        let preferredSideInset: CGFloat = usesCompactHeight ? 4 : (isPad ? 3 : 6.5)
        let hostInset = max(0, (screenWidth - size.width) / 2)
        let outerSideInset = fullWidthDuo.map { max(0, $0.screenInset - hostInset) }
            ?? min(preferredSideInset, planeWidth * 0.05)
        let preferredColGap: CGFloat = fullWidthDuo == .unfoldedTall ? 9
            : (isPad && (usesCompactHeight || planeWidth <= 320) ? 5 : 6)
        let availableWidth = planeWidth - outerSideInset * 2
        let cornerRadius: CGFloat = duo == .cover ? 9.8
            : (usesCompactHeight ? 6.5 : FullKeyboardPalette.cornerRadius)
        let colGap = min(preferredColGap, availableWidth / 20)
        let pitchX = (availableWidth + colGap) / 10
        let letterWidth = pitchX - colGap

        let rowGap = metrics.rowGap
        let numberBandHeight = showsNumberRow ? metrics.numberBandHeight : 0
        let lettersStartY = keysFrame.minY + metrics.topPad + numberBandHeight
        let availableLettersHeight = keysFrame.maxY - metrics.bottomPad - lettersStartY
        let rowHeight = max(0, (availableLettersHeight - rowGap * 3) / 4)
        let pitchY = rowHeight + rowGap

        let numberHitMaxY = lettersStartY - rowGap * 0.5

        let row0Chars: [String]
        let row1Chars: [String]
        let row2Chars: [String]
        switch page {
        case .letters:
            row0Chars = FullKeyboardModel.letterRows[0]
            row1Chars = FullKeyboardModel.letterRows[1]
            row2Chars = FullKeyboardModel.letterRows[2]
        case .numbers:
            row0Chars = FullKeyboardModel.numberRows[0]
            row1Chars = FullKeyboardModel.numberRows[1]
            row2Chars = FullKeyboardModel.numberRows[2]
        case .symbols:
            row0Chars = FullKeyboardModel.symbolRows[0]
            row1Chars = FullKeyboardModel.symbolRows[1]
            row2Chars = FullKeyboardModel.symbolRows[2]
        }

        func rowY(_ rowIndex: Int) -> CGFloat {
            lettersStartY + CGFloat(rowIndex) * pitchY
        }

        func hitY(_ rowIndex: Int) -> (minY: CGFloat, maxY: CGFloat) {
            let y = rowY(rowIndex)
            let top = rowIndex == 0 ? (showsNumberRow ? numberHitMaxY : keysFrame.minY) : (y - rowGap * 0.5)
            let bottom = rowIndex == 3 ? keysFrame.maxY : (y + rowHeight + rowGap * 0.5)
            return (top, bottom)
        }

        // The numbers page already has digits in row 0.
        let numberBandChars = page == .numbers ? FullKeyboardModel.symbolRows[0] : FullKeyboardModel.numberRows[0]
        let leftFuncKind: KeyboardKeyKind = page == .letters ? .shift : .symbolsToggle
        let leftFuncLabel = page == .letters ? "shift" : (page == .numbers ? "#+=" : "123")
        let pageToggleLabel = page == .letters ? "123" : "ABC"
        let returnLabel = FullKeyboardModel.returnKeyLabel(for: returnKeyType)
        var items: [KeyboardKeyItem] = []
        var centers: [Character: CGPoint] = [:]

        if fullWidthDuo == .unfoldedWide {
            // Hex's measured widths. Fit each half independently if the system
            // temporarily gives the extension a narrow host during a transition.
            let keyWidth: CGFloat = 46.3
            let keyGap: CGFloat = 10.7
            let modifierWidth: CGFloat = 63.3
            let keyPitch = keyWidth + keyGap
            let halfWidth = 5 * keyPitch - keyGap
            let stagger = keyPitch / 2
            let maxHalfHitWidth = max(halfWidth + stagger, modifierWidth + 4 * keyPitch) + keyGap / 2
            let centerGap = min(44, availableWidth * 0.2)
            let scale = min(1, (availableWidth - centerGap) / (2 * maxHalfHitWidth))
            let gap = keyGap * scale
            typealias Cap = (kind: KeyboardKeyKind, label: String, width: CGFloat)

            func characterCaps(_ chars: ArraySlice<String>) -> [Cap] {
                chars.map { (.character($0), $0, keyWidth) }
            }

            func appendHalf(_ caps: [Cap], row: Int, left: Bool, inset: CGFloat = 0) {
                let width = caps.reduce(CGFloat(0)) { $0 + $1.width } + CGFloat(caps.count - 1) * keyGap
                var x = left ? outerSideInset + inset * scale : size.width - outerSideInset - (inset + width) * scale
                let numberRow = row == -1
                let y = numberRow ? keysFrame.minY + metrics.topPad : rowY(row)
                let height = numberRow ? metrics.numberRowHeight : rowHeight
                let band = numberRow ? (minY: keysFrame.minY, maxY: numberHitMaxY) : hitY(row)
                let minY = min(band.minY, keysFrame.maxY)
                let hitHeight = max(0, min(band.maxY, keysFrame.maxY) - minY)
                for (index, cap) in caps.enumerated() {
                    let frame = CGRect(x: x, y: y, width: cap.width * scale, height: height)
                    let minX = left && index == 0 ? 0 : frame.minX - gap / 2
                    let maxX = !left && index == caps.count - 1 ? size.width : frame.maxX + gap / 2
                    let hit = CGRect(x: minX, y: minY, width: maxX - minX, height: hitHeight)
                    items.append(KeyboardKeyItem(
                        kind: cap.kind, row: row, frame: frame, hitFrame: hit,
                        gapHitFrame: nil, label: cap.label, isNumberRow: numberRow
                    ))
                    // The decoder has one center per letter; keep the first physical key
                    // (also returned by key(for:)), not a point in the empty middle.
                    if page == .letters, !numberRow, row < 3,
                       case let .character(ch) = cap.kind, let lower = ch.first, centers[lower] == nil {
                        centers[lower] = CGPoint(x: frame.midX, y: frame.midY)
                    }
                    x = frame.maxX + gap
                }
            }

            if showsNumberRow {
                appendHalf(characterCaps(numberBandChars.prefix(5)), row: -1, left: true)
                appendHalf(characterCaps(numberBandChars.suffix(5)), row: -1, left: false)
            }
            appendHalf(characterCaps(row0Chars.prefix(5)), row: 0, left: true)
            appendHalf(characterCaps(row0Chars.suffix(5)), row: 0, left: false)
            // Five per side on the home row, repeating G on the letters page.
            let homeInset = page == .letters ? stagger : 0
            appendHalf(characterCaps(row1Chars.prefix(5)), row: 1, left: true, inset: homeInset)
            appendHalf(characterCaps(row1Chars.suffix(5)), row: 1, left: false, inset: homeInset)
            let leftChars = (row2Chars.count + 1) / 2
            let rightChars = page == .letters ? leftChars : row2Chars.count - leftChars
            appendHalf([(leftFuncKind, leftFuncLabel, modifierWidth)] + characterCaps(row2Chars.prefix(leftChars)), row: 2, left: true)
            appendHalf(characterCaps(row2Chars.suffix(rightChars)) + [(.delete, "delete", modifierWidth)], row: 2, left: false)

            var left: [Cap] = [(.pageToggle, pageToggleLabel, 66.7)]
            if needsInputModeSwitchKey { left.append((.globe, "globe", 40.7)) }
            if let leftSpaceKey { left.append((.character(leftSpaceKey), leftSpaceKey, keyWidth)) }
            var right: [Cap] = []
            if let rightSpaceKey { right.append((.character(rightSpaceKey), rightSpaceKey, keyWidth)) }
            right.append((.return, returnLabel, 66))
            func space(after caps: [Cap]) -> Cap {
                let used = caps.reduce(CGFloat(0)) { $0 + $1.width + keyGap }
                return (.space, "CodeGraff", halfWidth - used)
            }
            appendHalf(left + [space(after: left)], row: 3, left: true)
            appendHalf([space(after: right)] + right, row: 3, left: false)

            return KeyboardPlaneLayout(
                size: size, stripFrame: stripFrame, keysFrame: keysFrame,
                oneHandedGutterFrame: nil, handedness: .standard, keys: items, letterCenters: centers,
                keyPitch: CGSize(width: max(1, keyPitch * scale), height: max(1, pitchY)),
                cornerRadius: cornerRadius, letterWidth: keyWidth * scale
            )
        }

        if showsNumberRow {
            let numY = keysFrame.minY + metrics.topPad
            for (idx, ch) in numberBandChars.enumerated() {
                let x = planeOriginX + outerSideInset + CGFloat(idx) * pitchX
                let frame = CGRect(x: x, y: numY, width: letterWidth, height: metrics.numberRowHeight)
                let hitMinX = idx == 0 ? planeOriginX : x - colGap * 0.5
                let hitMaxX = idx == numberBandChars.count - 1 ? planeMaxX : frame.maxX + colGap * 0.5
                let hit = CGRect(x: hitMinX, y: keysFrame.minY, width: hitMaxX - hitMinX, height: numberHitMaxY - keysFrame.minY)
                items.append(KeyboardKeyItem(kind: .character(ch), row: -1, frame: frame, hitFrame: hit, gapHitFrame: nil, label: ch, isNumberRow: true))
            }
        }

        // Row 0 (10 keys)
        let r0Y = rowY(0)
        let r0Hit = hitY(0)
        for (idx, ch) in row0Chars.enumerated() {
            let x = planeOriginX + outerSideInset + CGFloat(idx) * pitchX
            let frame = CGRect(x: x, y: r0Y, width: letterWidth, height: rowHeight)
            let hitMinX = idx == 0 ? planeOriginX : x - colGap * 0.5
            let hitMaxX = idx == row0Chars.count - 1 ? planeMaxX : frame.maxX + colGap * 0.5
            let hit = CGRect(x: hitMinX, y: r0Hit.minY, width: hitMaxX - hitMinX, height: r0Hit.maxY - r0Hit.minY)
            items.append(KeyboardKeyItem(kind: .character(ch), row: 0, frame: frame, hitFrame: hit, gapHitFrame: nil, label: ch))
            if page == .letters, let lower = ch.lowercased().first {
                centers[lower] = CGPoint(x: frame.midX, y: frame.midY)
            }
        }

        // Row 1 (9 centered on letters, 10 on numbers/symbols)
        let r1Y = rowY(1)
        let r1Hit = hitY(1)
        let r1Count = row1Chars.count
        let r1Width = page == .letters ? letterWidth : (availableWidth - colGap * CGFloat(r1Count - 1)) / CGFloat(r1Count)
        let r1Pitch = r1Width + colGap
        let r1TotalW = CGFloat(r1Count) * r1Width + CGFloat(r1Count - 1) * colGap
        let r1StartX = planeOriginX + (planeWidth - r1TotalW) * 0.5
        for (idx, ch) in row1Chars.enumerated() {
            let x = r1StartX + CGFloat(idx) * r1Pitch
            let frame = CGRect(x: x, y: r1Y, width: r1Width, height: rowHeight)
            let hitMinX = idx == 0 ? planeOriginX : x - colGap * 0.5
            let hitMaxX = idx == r1Count - 1 ? planeMaxX : frame.maxX + colGap * 0.5
            let hit = CGRect(x: hitMinX, y: r1Hit.minY, width: hitMaxX - hitMinX, height: r1Hit.maxY - r1Hit.minY)
            items.append(KeyboardKeyItem(kind: .character(ch), row: 1, frame: frame, hitFrame: hit, gapHitFrame: nil, label: ch))
            if page == .letters, let lower = ch.lowercased().first {
                centers[lower] = CGPoint(x: frame.midX, y: frame.midY)
            }
        }

        // Row 2 (Shift/Symbols + characters + Delete)
        let r2Y = rowY(2)
        let r2Hit = hitY(2)
        let preferredSideFuncW: CGFloat = isPad ? (planeWidth <= 320 ? 35 : (planeWidth <= 375 ? 40 : 44)) : 45
        let sideFuncW = min(preferredSideFuncW, 1.5 * pitchX - colGap)
        let r2CharCount = row2Chars.count
        let r2CharW: CGFloat
        if page == .letters {
            r2CharW = letterWidth
        } else {
            let extraInset = min(5, letterWidth * 0.5)
            let groupW = availableWidth - 2 * (sideFuncW + colGap + extraInset)
            r2CharW = (groupW - colGap * CGFloat(r2CharCount - 1)) / CGFloat(r2CharCount)
        }
        let r2GroupW = CGFloat(r2CharCount) * r2CharW + CGFloat(r2CharCount - 1) * colGap
        let r2InnerStartX = planeOriginX + (planeWidth - r2GroupW) * 0.5

        let leftFuncFrame = CGRect(x: planeOriginX + outerSideInset, y: r2Y, width: sideFuncW, height: rowHeight)
        let delFrame = CGRect(x: planeMaxX - outerSideInset - sideFuncW, y: r2Y, width: sideFuncW, height: rowHeight)
        let leftHitMaxX = (leftFuncFrame.maxX + r2InnerStartX) * 0.5
        let delHitX = (r2InnerStartX + r2GroupW + delFrame.minX) * 0.5
        let leftHit = CGRect(
            x: planeOriginX,
            y: r2Hit.minY,
            width: leftHitMaxX - planeOriginX,
            height: r2Hit.maxY - r2Hit.minY
        )
        items.append(KeyboardKeyItem(kind: leftFuncKind, row: 2, frame: leftFuncFrame, hitFrame: leftHit, gapHitFrame: nil, label: leftFuncLabel))

        for (idx, ch) in row2Chars.enumerated() {
            let x = r2InnerStartX + CGFloat(idx) * (r2CharW + colGap)
            let frame = CGRect(x: x, y: r2Y, width: r2CharW, height: rowHeight)
            let prevEdge = idx == 0 ? leftHitMaxX : (x - colGap * 0.5)
            let nextEdge = idx == r2CharCount - 1 ? delHitX : (frame.maxX + colGap * 0.5)
            let hit = CGRect(x: prevEdge, y: r2Hit.minY, width: nextEdge - prevEdge, height: r2Hit.maxY - r2Hit.minY)
            items.append(KeyboardKeyItem(kind: .character(ch), row: 2, frame: frame, hitFrame: hit, gapHitFrame: nil, label: ch))
            if page == .letters, let lower = ch.lowercased().first {
                centers[lower] = CGPoint(x: frame.midX, y: frame.midY)
            }
        }

        let delHit = CGRect(x: delHitX, y: r2Hit.minY, width: planeMaxX - delHitX, height: r2Hit.maxY - r2Hit.minY)
        items.append(KeyboardKeyItem(kind: .delete, row: 2, frame: delFrame, hitFrame: delHit, gapHitFrame: nil, label: "delete"))

        // Row 3 (123/ABC + optional Globe + optional Left Flank + Space + optional Right Flank + Return)
        let r3Y = rowY(3)
        let r3Hit = hitY(3)
        // Keep equal side groups around Space. The globe shares the left group;
        // optional punctuation consumes the same amount of space on either side.
        let sideGroupW = min(2.5 * pitchX - colGap, isPad ? 92 : .infinity)
        let pageToggleW = needsInputModeSwitchKey ? (sideGroupW - colGap) * 0.5 : sideGroupW
        let flankCount: CGFloat = (leftSpaceKey != nil ? 1 : 0) + (rightSpaceKey != nil ? 1 : 0)
        let punctKeyW = min(letterWidth, planeWidth <= 320 ? 28 : 32)
        let spaceW = availableWidth - 2 * (sideGroupW + colGap) - flankCount * (punctKeyW + colGap)

        var cursorX = planeOriginX + outerSideInset
        let pageToggleFrame = CGRect(x: cursorX, y: r3Y, width: pageToggleW, height: rowHeight)
        items.append(KeyboardKeyItem(
            kind: .pageToggle,
            row: 3,
            frame: pageToggleFrame,
            hitFrame: CGRect(x: planeOriginX, y: r3Hit.minY, width: (pageToggleFrame.maxX + colGap * 0.5) - planeOriginX, height: r3Hit.maxY - r3Hit.minY),
            gapHitFrame: nil,
            label: pageToggleLabel
        ))
        cursorX = pageToggleFrame.maxX + colGap

        if needsInputModeSwitchKey {
            let globeFrame = CGRect(x: cursorX, y: r3Y, width: pageToggleW, height: rowHeight)
            items.append(KeyboardKeyItem(
                kind: .globe,
                row: 3,
                frame: globeFrame,
                hitFrame: CGRect(x: globeFrame.minX - colGap * 0.5, y: r3Hit.minY, width: globeFrame.width + colGap, height: r3Hit.maxY - r3Hit.minY),
                gapHitFrame: nil,
                label: "globe"
            ))
            cursorX = globeFrame.maxX + colGap
        }

        if let leftSym = leftSpaceKey {
            let leftSymFrame = CGRect(x: cursorX, y: r3Y, width: punctKeyW, height: rowHeight)
            items.append(KeyboardKeyItem(
                kind: .character(leftSym),
                row: 3,
                frame: leftSymFrame,
                hitFrame: CGRect(x: leftSymFrame.minX - colGap * 0.5, y: r3Hit.minY, width: leftSymFrame.width + colGap, height: r3Hit.maxY - r3Hit.minY),
                gapHitFrame: nil,
                label: leftSym
            ))
            cursorX = leftSymFrame.maxX + colGap
        }

        let spaceFrame = CGRect(x: cursorX, y: r3Y, width: spaceW, height: rowHeight)
        let spaceGapBand = CGRect(x: spaceFrame.minX, y: r2Hit.maxY - rowGap * 0.35, width: spaceFrame.width, height: rowGap * 0.35)
        items.append(KeyboardKeyItem(
            kind: .space,
            row: 3,
            frame: spaceFrame,
            hitFrame: CGRect(x: spaceFrame.minX - colGap * 0.5, y: r3Hit.minY, width: spaceFrame.width + colGap, height: r3Hit.maxY - r3Hit.minY),
            gapHitFrame: spaceGapBand,
            label: "CodeGraff"
        ))
        cursorX = spaceFrame.maxX + colGap

        if let rightSym = rightSpaceKey {
            let rightSymFrame = CGRect(x: cursorX, y: r3Y, width: punctKeyW, height: rowHeight)
            items.append(KeyboardKeyItem(
                kind: .character(rightSym),
                row: 3,
                frame: rightSymFrame,
                hitFrame: CGRect(x: rightSymFrame.minX - colGap * 0.5, y: r3Hit.minY, width: rightSymFrame.width + colGap, height: r3Hit.maxY - r3Hit.minY),
                gapHitFrame: nil,
                label: rightSym
            ))
            cursorX = rightSymFrame.maxX + colGap
        }

        let returnFrame = CGRect(x: cursorX, y: r3Y, width: sideGroupW, height: rowHeight)
        items.append(KeyboardKeyItem(
            kind: .return,
            row: 3,
            frame: returnFrame,
            hitFrame: CGRect(x: returnFrame.minX - colGap * 0.5, y: r3Hit.minY, width: planeMaxX - (returnFrame.minX - colGap * 0.5), height: r3Hit.maxY - r3Hit.minY),
            gapHitFrame: nil,
            label: returnLabel
        ))

        return KeyboardPlaneLayout(
            size: size,
            stripFrame: stripFrame,
            keysFrame: keysFrame,
            oneHandedGutterFrame: oneHandedGutterFrame,
            handedness: activeHandedness,
            keys: items,
            letterCenters: centers,
            keyPitch: CGSize(width: max(1, pitchX), height: max(1, pitchY)),
            cornerRadius: cornerRadius,
            letterWidth: letterWidth
        )
    }

    func key(at point: CGPoint) -> KeyboardKeyItem? {
        for item in keys where item.takes(point) {
            return item
        }
        return nil
    }

    func key(for kind: KeyboardKeyKind) -> KeyboardKeyItem? {
        keys.first { $0.kind == kind }
    }

    func balloon(for key: KeyboardKeyItem) -> KeyBalloonGeometry {
        let f = key.frame
        let w = f.width + KeyBalloonGeometry.extraWidth
        var bx = f.midX - w * 0.5
        let edgePad: CGFloat = 3
        bx = max(edgePad, min(bx, max(edgePad, size.width - edgePad - w)))

        let idealBottom = f.minY - KeyBalloonGeometry.neck
        let topLimit: CGFloat = 2
        let maxHeight = max(KeyBalloonGeometry.minimumBubbleHeight, idealBottom - topLimit)
        let h = min(KeyBalloonGeometry.bubbleHeight, maxHeight)
        let by = max(topLimit, idealBottom - h)
        return KeyBalloonGeometry(
            keyFrame: f,
            bubbleFrame: CGRect(x: bx, y: by, width: w, height: h)
        )
    }
}

private extension KeyboardKeyItem {
    func takes(_ point: CGPoint) -> Bool {
        contains(point)
    }
}
