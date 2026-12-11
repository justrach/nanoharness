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

    static func build(
        size: CGSize,
        page: KeyboardPage,
        needsInputModeSwitchKey: Bool,
        returnKeyType: UIReturnKeyType,
        isCompactHeight: Bool,
        showsNumberRow: Bool = false,
        showsCommaPeriodKeys: Bool = false,
        keyboardType: UIKeyboardType = .default,
        handedness: KeyboardHandedness = .standard
    ) -> KeyboardPlaneLayout {
        let stripHeight: CGFloat = isCompactHeight ? 40 : 44
        let stripFrame = CGRect(x: 0, y: 0, width: size.width, height: stripHeight)
        let fullKeysHeight = max(0, size.height - stripHeight)

        let activeHandedness: KeyboardHandedness = (!isCompactHeight && size.width >= 340) ? handedness : .standard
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

        let hasNumberRow = showsNumberRow && page == .letters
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
        let hasFlanks = leftSpaceKey != nil || rightSpaceKey != nil

        let outerSideInset: CGFloat = isCompactHeight ? 4 : 3
        let colGap: CGFloat = isCompactHeight ? 5 : (planeWidth <= 320 ? 5 : 6)
        let rowGap: CGFloat = hasNumberRow ? (isCompactHeight ? 5 : 7.5) : (isCompactHeight ? 6 : 9.5)
        let topPad: CGFloat = isCompactHeight ? 3 : 5
        let bottomPad: CGFloat = isCompactHeight ? 4 : 6

        let availableWidth = max(120, planeWidth - outerSideInset * 2)
        let letterWidth = (availableWidth - colGap * 9) / 10
        let pitchX = letterWidth + colGap

        let numberRowHeight: CGFloat = hasNumberRow ? (isCompactHeight ? 30 : 34) : 0
        let numberBandHeight: CGFloat = hasNumberRow ? (numberRowHeight + rowGap) : 0
        let lettersStartY = keysFrame.minY + topPad + numberBandHeight
        let availableLettersHeight = max(80, keysFrame.maxY - bottomPad - lettersStartY)
        let rowHeight = max(26, (availableLettersHeight - rowGap * 3) / 4)
        let pitchY = rowHeight + rowGap

        let numberHitMaxY = keysFrame.minY + topPad + numberRowHeight + rowGap * 0.5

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
            let top = rowIndex == 0 ? (hasNumberRow ? numberHitMaxY : keysFrame.minY) : (y - rowGap * 0.5)
            let bottom = rowIndex == 3 ? keysFrame.maxY : (y + rowHeight + rowGap * 0.5)
            return (top, bottom)
        }

        var items: [KeyboardKeyItem] = []
        var centers: [Character: CGPoint] = [:]

        if hasNumberRow {
            let numY = keysFrame.minY + topPad
            let digits = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
            for (idx, ch) in digits.enumerated() {
                let x = planeOriginX + outerSideInset + CGFloat(idx) * pitchX
                let frame = CGRect(x: x, y: numY, width: letterWidth, height: numberRowHeight)
                let hitMinX = idx == 0 ? planeOriginX : x - colGap * 0.5
                let hitMaxX = idx == digits.count - 1 ? planeMaxX : frame.maxX + colGap * 0.5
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
        let sideFuncW: CGFloat = planeWidth <= 320 ? 35 : (planeWidth <= 375 ? 40 : 44)
        let r2CharTotalSpace = availableWidth - sideFuncW * 2 - colGap * 2
        let r2CharCount = row2Chars.count
        let r2CharW: CGFloat
        let r2InnerStartX: CGFloat
        let r2SideGap: CGFloat
        if page == .letters {
            r2CharW = letterWidth
            let groupW = CGFloat(r2CharCount) * r2CharW + CGFloat(r2CharCount - 1) * colGap
            r2InnerStartX = planeOriginX + (planeWidth - groupW) * 0.5
            r2SideGap = r2InnerStartX - planeOriginX - outerSideInset - sideFuncW
        } else {
            r2CharW = (r2CharTotalSpace - colGap * CGFloat(r2CharCount - 1) - 10) / CGFloat(r2CharCount)
            let groupW = CGFloat(r2CharCount) * r2CharW + CGFloat(r2CharCount - 1) * colGap
            r2InnerStartX = planeOriginX + (planeWidth - groupW) * 0.5
            r2SideGap = r2InnerStartX - planeOriginX - outerSideInset - sideFuncW
        }

        let leftFuncFrame = CGRect(x: planeOriginX + outerSideInset, y: r2Y, width: sideFuncW, height: rowHeight)
        let leftFuncKind: KeyboardKeyKind = page == .letters ? .shift : .symbolsToggle
        let leftFuncLabel = page == .letters ? "shift" : (page == .numbers ? "#+=" : "123")
        let leftHitMaxX = leftFuncFrame.maxX + max(colGap * 0.5, r2SideGap * 0.45)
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
            let prevEdge = idx == 0 ? leftHit.maxX : (x - colGap * 0.5)
            let nextEdge: CGFloat
            if idx == r2CharCount - 1 {
                nextEdge = planeMaxX - outerSideInset - sideFuncW - max(colGap * 0.5, r2SideGap * 0.45)
            } else {
                nextEdge = frame.maxX + colGap * 0.5
            }
            let hit = CGRect(x: prevEdge, y: r2Hit.minY, width: max(frame.width, nextEdge - prevEdge), height: r2Hit.maxY - r2Hit.minY)
            items.append(KeyboardKeyItem(kind: .character(ch), row: 2, frame: frame, hitFrame: hit, gapHitFrame: nil, label: ch))
            if page == .letters, let lower = ch.lowercased().first {
                centers[lower] = CGPoint(x: frame.midX, y: frame.midY)
            }
        }

        let delFrame = CGRect(x: planeMaxX - outerSideInset - sideFuncW, y: r2Y, width: sideFuncW, height: rowHeight)
        let delHitX = items.last?.hitFrame.maxX ?? (delFrame.minX - colGap * 0.5)
        let delHit = CGRect(x: delHitX, y: r2Hit.minY, width: planeMaxX - delHitX, height: r2Hit.maxY - r2Hit.minY)
        items.append(KeyboardKeyItem(kind: .delete, row: 2, frame: delFrame, hitFrame: delHit, gapHitFrame: nil, label: "delete"))

        // Row 3 (123/ABC + optional Globe + optional Left Flank + Space + optional Right Flank + Return)
        let r3Y = rowY(3)
        let r3Hit = hitY(3)
        let isNarrowDock = planeWidth <= 320
        let pageToggleW: CGFloat = needsInputModeSwitchKey ? (isNarrowDock ? 38 : 44) : (isNarrowDock ? 68 : 88)
        let globeW: CGFloat = needsInputModeSwitchKey ? (isNarrowDock ? 36 : 42) : 0
        let returnW: CGFloat
        if isNarrowDock {
            returnW = needsInputModeSwitchKey ? (hasFlanks ? 64 : 74) : (hasFlanks ? 68 : 78)
        } else {
            returnW = needsInputModeSwitchKey ? (hasFlanks ? 78 : 88) : (hasFlanks ? 82 : 92)
        }
        let flankCount: CGFloat = (leftSpaceKey != nil ? 1 : 0) + (rightSpaceKey != nil ? 1 : 0)
        let gapCount: CGFloat = (needsInputModeSwitchKey ? 3 : 2) + flankCount
        let punctKeyW: CGFloat = min(letterWidth, isNarrowDock ? 28 : 32)
        let punctTotalW: CGFloat = punctKeyW * flankCount
        let minSpaceW: CGFloat = isNarrowDock ? 62 : 76
        let spaceW = max(minSpaceW, availableWidth - pageToggleW - globeW - returnW - punctTotalW - gapCount * colGap)

        var cursorX = planeOriginX + outerSideInset
        let pageToggleFrame = CGRect(x: cursorX, y: r3Y, width: pageToggleW, height: rowHeight)
        let pageToggleLabel = page == .letters ? "123" : "ABC"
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
            let globeFrame = CGRect(x: cursorX, y: r3Y, width: globeW, height: rowHeight)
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

        let returnFrame = CGRect(x: cursorX, y: r3Y, width: max(56, planeMaxX - outerSideInset - cursorX), height: rowHeight)
        items.append(KeyboardKeyItem(
            kind: .return,
            row: 3,
            frame: returnFrame,
            hitFrame: CGRect(x: returnFrame.minX - colGap * 0.5, y: r3Hit.minY, width: planeMaxX - (returnFrame.minX - colGap * 0.5), height: r3Hit.maxY - r3Hit.minY),
            gapHitFrame: nil,
            label: FullKeyboardModel.returnKeyLabel(for: returnKeyType)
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
            cornerRadius: isCompactHeight ? 6.5 : FullKeyboardPalette.cornerRadius,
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
