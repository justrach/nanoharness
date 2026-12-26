import SwiftUI

/// The Duo composer keeps the same editor mounted when focus reveals the controls.
/// On the cover, let it take a full line above the toolbar without moving the chat.
struct ComposerInlineLayout: Layout {
    var editorIndex: Int
    var tokenIndex: Int?
    var isCover: Bool
    private let spacing: CGFloat = 12
    private let textInset: CGFloat = 12

    static func stacksEditor(width: CGFloat, hasToken: Bool, isCover: Bool) -> Bool {
        // Three 40 pt controls and four 12 pt gaps leave 140 pt for text
        // and 100 pt for a model name starting at 408 pt.
        isCover && hasToken && width < 408
    }

    static func flexibleWidths(available: CGFloat, hasToken: Bool) -> (editor: CGFloat, token: CGFloat) {
        let available = max(0, available)
        guard hasToken else { return (available, 0) }
        // Keep the usual 140pt editor when there is room, but allow narrow
        // panes to share what remains without claiming impossible minima.
        let editorMinimum = min(140, available - min(44, available / 2))
        let token = min(220, max(0, available - editorMinimum))
        return (available - token, token)
    }

    private func rows(_ width: CGFloat, subviews: Subviews) -> (widths: [CGFloat], stacked: Bool) {
        var widths = subviews.indices.map { index in
            index == editorIndex || index == tokenIndex ? 0 : subviews[index].sizeThatFits(.unspecified).width
        }
        let fixed = widths.reduce(0, +)
        if Self.stacksEditor(width: width, hasToken: tokenIndex != nil, isCover: isCover),
           let tokenIndex, widths.indices.contains(tokenIndex), widths.indices.contains(editorIndex) {
            widths[editorIndex] = max(0, width - 2 * textInset)
            widths[tokenIndex] = max(0, width - fixed - spacing * CGFloat(subviews.count - 2))
            return (widths, true)
        }
        let flexible = Self.flexibleWidths(available: width - fixed - spacing * CGFloat(max(0, subviews.count - 1)),
                                          hasToken: tokenIndex != nil)
        if widths.indices.contains(editorIndex) { widths[editorIndex] = flexible.editor }
        if let tokenIndex, widths.indices.contains(tokenIndex) { widths[tokenIndex] = flexible.token }
        return (widths, false)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(0, proposal.width ?? 352)
        let (widths, stacked) = rows(width, subviews: subviews)
        var editorHeight: CGFloat = 0
        var rowHeight: CGFloat = 0
        for index in subviews.indices {
            let height = subviews[index].sizeThatFits(.init(width: widths[index], height: nil)).height
            if stacked && index == editorIndex { editorHeight = height }
            else { rowHeight = max(rowHeight, height) }
        }
        return CGSize(width: width, height: editorHeight + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (widths, stacked) = rows(bounds.width, subviews: subviews)
        var rowY = bounds.midY
        if stacked {
            let editor = subviews[editorIndex]
            let size = ProposedViewSize(width: widths[editorIndex], height: nil)
            editor.place(at: CGPoint(x: bounds.minX + textInset, y: bounds.minY), anchor: .topLeading,
                         proposal: size)
            rowY += editor.sizeThatFits(size).height / 2
        }
        var x = bounds.minX
        for index in subviews.indices where !stacked || index != editorIndex {
            subviews[index].place(at: CGPoint(x: x, y: rowY), anchor: .leading,
                                 proposal: ProposedViewSize(width: widths[index], height: nil))
            x += widths[index] + spacing
        }
    }
}
