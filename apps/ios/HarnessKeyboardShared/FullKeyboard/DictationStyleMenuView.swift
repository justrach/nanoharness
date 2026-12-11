import UIKit

/// Slide-out floating menu offering Dictation Styles, live Translation toggle/targets,
/// Keyboard Stats shortcut, and Open CodeGraff. Supports both continuous drag-and-release
/// selection and direct tapping once opened.
@MainActor
final class DictationStyleMenuView: UIView {
    enum Page {
        case main
        case languages
    }

    private struct Item {
        let title: String
        let symbol: String?
        let isChecked: Bool
        let isDividerBefore: Bool
        let keepsOpenOnSelect: Bool
        let action: () -> Void
    }

    var palette = FullKeyboardPalette(isDark: false) { didSet { rebuild() } }
    var currentStyle: DictationStyleChoice = .polished { didSet { if currentStyle != oldValue { rebuild() } } }
    var translateEnabled = false { didSet { if translateEnabled != oldValue { rebuild() } } }
    var translateTargetCode = "es" { didSet { if translateTargetCode != oldValue { rebuild() } } }
    var anchorFrame: CGRect = .zero { didSet { setNeedsLayout() } }

    var onSelectStyle: ((DictationStyleChoice) -> Void)?
    var onToggleTranslate: ((Bool) -> Void)?
    var onSelectTranslateTarget: ((String) -> Void)?
    var onOpenApp: (() -> Void)?
    var onHoverChanged: (() -> Void)?
    var onDismiss: (() -> Void)?

    private var page: Page = .main
    private let panel = UIView()
    private let scroller = UIScrollView()
    private var rowViews: [UIView] = []
    private var items: [Item] = []
    private var hoveredIndex: Int?
    private static let rowHeight: CGFloat = 36

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isHidden = true

        panel.layer.cornerRadius = 13
        panel.layer.cornerCurve = .continuous
        panel.layer.borderWidth = 0.5
        panel.layer.shadowOffset = CGSize(width: 0, height: 6)
        panel.layer.shadowRadius = 14
        panel.layer.shadowOpacity = 1
        addSubview(panel)

        scroller.showsVerticalScrollIndicator = false
        scroller.alwaysBounceVertical = false
        panel.addSubview(scroller)
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present(above anchor: CGRect, in containerSize: CGSize) {
        page = .main
        hoveredIndex = nil
        anchorFrame = anchor
        rebuild()
        frame = CGRect(origin: .zero, size: containerSize)
        isHidden = false
        setNeedsLayout()
    }

    func dismiss() {
        isHidden = true
        hoveredIndex = nil
        page = .main
    }

    func handleDrag(at pointInContainer: CGPoint) {
        let localInScroller = scroller.convert(pointInContainer, from: self)
        var nextHover: Int?
        if panel.frame.contains(pointInContainer) {
            for (idx, row) in rowViews.enumerated() where row.frame.contains(localInScroller) {
                nextHover = idx
                break
            }
        }
        if nextHover != hoveredIndex {
            hoveredIndex = nextHover
            updateRowHighlights()
            if nextHover != nil {
                onHoverChanged?()
            }
        }
    }

    func handleRelease(at pointInContainer: CGPoint) {
        handleDrag(at: pointInContainer)
        if let idx = hoveredIndex, items.indices.contains(idx) {
            let item = items[idx]
            item.action()
            if item.keepsOpenOnSelect {
                return
            }
        }
        dismiss()
        onDismiss?()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pt = touches.first?.location(in: self) else { return }
        if !panel.frame.contains(pt) {
            dismiss()
            onDismiss?()
            return
        }
        handleDrag(at: pt)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pt = touches.first?.location(in: self) else { return }
        handleDrag(at: pt)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pt = touches.first?.location(in: self) else { return }
        if !panel.frame.contains(pt) {
            dismiss()
            onDismiss?()
            return
        }
        handleRelease(at: pt)
    }

    private func rebuild() {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()
        items.removeAll()

        let target = TranslationTarget.find(code: translateTargetCode)

        switch page {
        case .main:
            for choice in DictationStyleChoice.allCases {
                items.append(Item(
                    title: choice.title,
                    symbol: nil,
                    isChecked: choice == currentStyle,
                    isDividerBefore: false,
                    keepsOpenOnSelect: false,
                    action: { [weak self] in self?.onSelectStyle?(choice) }
                ))
            }
            items.append(Item(
                title: translateEnabled ? "Translate to \(target.label): On" : "Translate to \(target.label)",
                symbol: "translate",
                isChecked: translateEnabled,
                isDividerBefore: true,
                keepsOpenOnSelect: false,
                action: { [weak self] in
                    guard let self else { return }
                    self.onToggleTranslate?(!self.translateEnabled)
                }
            ))
            items.append(Item(
                title: "Target: \(target.label) ›",
                symbol: "globe",
                isChecked: false,
                isDividerBefore: false,
                keepsOpenOnSelect: true,
                action: { [weak self] in
                    guard let self else { return }
                    self.page = .languages
                    self.hoveredIndex = nil
                    self.rebuild()
                    self.setNeedsLayout()
                }
            ))
            items.append(Item(
                title: "Open CodeGraff",
                symbol: "arrow.up.forward.app",
                isChecked: false,
                isDividerBefore: true,
                keepsOpenOnSelect: false,
                action: { [weak self] in self?.onOpenApp?() }
            ))

        case .languages:
            items.append(Item(
                title: "‹ Back",
                symbol: nil,
                isChecked: false,
                isDividerBefore: false,
                keepsOpenOnSelect: true,
                action: { [weak self] in
                    guard let self else { return }
                    self.page = .main
                    self.hoveredIndex = nil
                    self.rebuild()
                    self.setNeedsLayout()
                }
            ))
            for (idx, cand) in TranslationTarget.all.enumerated() {
                let active = translateEnabled && cand.code.caseInsensitiveCompare(translateTargetCode) == .orderedSame
                items.append(Item(
                    title: "\(cand.label) (\(cand.shortCode))",
                    symbol: nil,
                    isChecked: active,
                    isDividerBefore: idx == 0,
                    keepsOpenOnSelect: false,
                    action: { [weak self] in self?.onSelectTranslateTarget?(cand.code) }
                ))
            }
        }

        panel.backgroundColor = palette.popupBubbleFill
        panel.layer.borderColor = palette.stripDivider.cgColor
        panel.layer.shadowColor = palette.popupShadow.cgColor

        for item in items {
            let row = makeRow(item)
            scroller.addSubview(row)
            rowViews.append(row)
        }
        updateRowHighlights()
    }

    private func makeRow(_ item: Item) -> UIView {
        let row = UIView()
        row.layer.cornerRadius = 8
        row.layer.cornerCurve = .continuous

        if item.isChecked {
            let check = UIImageView(image: UIImage(
                systemName: "checkmark",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)
            ))
            check.tintColor = palette.keyText
            check.frame = CGRect(x: 10, y: 10, width: 16, height: 16)
            row.addSubview(check)
        } else if let symbol = item.symbol {
            let icon = UIImageView(image: UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
            ))
            icon.tintColor = palette.keyTextMuted
            icon.frame = CGRect(x: 10, y: 10, width: 16, height: 16)
            row.addSubview(icon)
        }

        let label = UILabel()
        label.text = item.title
        label.font = UIFont.systemFont(ofSize: 14, weight: item.isChecked ? .semibold : .regular)
        label.textColor = palette.keyText
        label.lineBreakMode = .byTruncatingTail
        label.frame = CGRect(x: 32, y: 4, width: 196, height: Self.rowHeight - 8)
        row.addSubview(label)

        if item.isDividerBefore {
            let div = UIView()
            div.tag = 999
            div.backgroundColor = palette.stripDivider
            div.frame = CGRect(x: 8, y: 0, width: 224, height: 0.5)
            row.addSubview(div)
        }
        return row
    }

    private func updateRowHighlights() {
        for (idx, row) in rowViews.enumerated() {
            let isHover = idx == hoveredIndex
            row.backgroundColor = isHover ? palette.actionFill : .clear
            for sub in row.subviews {
                if let label = sub as? UILabel {
                    label.textColor = isHover ? .white : palette.keyText
                } else if let img = sub as? UIImageView {
                    img.tintColor = isHover ? .white : (items[idx].isChecked ? palette.keyText : palette.keyTextMuted)
                }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width: CGFloat = 240
        let vPad: CGFloat = 6
        let hPad: CGFloat = 4
        let contentHeight = CGFloat(items.count) * Self.rowHeight + vPad * 2
        let maxPanelHeight = max(Self.rowHeight * 3, bounds.height - 12)
        let panelHeight = min(contentHeight, maxPanelHeight)

        let rightMargin: CGFloat = 8
        let x = max(rightMargin, min(anchorFrame.maxX - width, bounds.width - width - rightMargin))
        let desiredBottom = anchorFrame.maxY
        let y: CGFloat
        if desiredBottom + panelHeight <= bounds.height - 6 {
            y = max(4, desiredBottom - 4)
        } else {
            y = max(6, bounds.height - panelHeight - 6)
        }

        panel.frame = CGRect(x: x, y: y, width: width, height: panelHeight)
        scroller.frame = panel.bounds
        scroller.contentSize = CGSize(width: width, height: contentHeight)

        for (idx, row) in rowViews.enumerated() {
            row.frame = CGRect(
                x: hPad,
                y: vPad + CGFloat(idx) * Self.rowHeight,
                width: width - hPad * 2,
                height: Self.rowHeight
            )
            if let div = row.viewWithTag(999) {
                div.frame = CGRect(x: 8, y: 0, width: row.bounds.width - 16, height: 0.5)
            }
        }
    }
}
