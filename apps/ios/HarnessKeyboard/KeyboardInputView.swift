import SwiftUI
import UIKit

struct KeyboardInputView: View {
    @Binding var model: FullKeyboardModel
    let dictation: KeyboardLocalDictation
    let hasFullAccess: Bool
    let needsInputModeSwitchKey: Bool
    let returnKeyType: UIReturnKeyType

    let onInsertText: (String) -> Void
    let onDeleteBackward: () -> Void
    let onSpace: () -> Void
    let onReturn: () -> Void
    let onNextKeyboard: () -> Void

    @State private var deleteRepeatTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 6) {
            HexDictationBar(dictation: dictation, hasFullAccess: hasFullAccess)

            VStack(spacing: 8) {
                let rows = model.rows
                rowView(rows[0], horizontalPadding: 3)

                if model.page == .letters {
                    rowView(rows[1], horizontalPadding: 20)
                } else {
                    rowView(rows[1], horizontalPadding: 3)
                }

                thirdRow(rows[2])
                bottomRow
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 6)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func rowView(_ keys: [String], horizontalPadding: CGFloat) -> some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { key in
                characterKey(key)
            }
        }
        .padding(.horizontal, horizontalPadding)
    }

    private func thirdRow(_ keys: [String]) -> some View {
        HStack(spacing: 5) {
            if model.page == .letters {
                specialKey(width: 42, active: model.shift != .off) {
                    Image(systemName: model.shift == .capsLock ? "capslock.fill" : (model.shift == .shifted ? "shift.fill" : "shift"))
                        .font(.system(size: 16, weight: .medium))
                } action: {
                    model.tapShift(now: Date().timeIntervalSince1970)
                }
            } else {
                specialKey(width: 42, active: false) {
                    Text(model.page == .numbers ? "#+=" : "123")
                        .font(.system(size: 14, weight: .medium))
                } action: {
                    model.toggleSymbolsAndNumbers()
                }
            }

            ForEach(keys, id: \.self) { key in
                characterKey(key)
            }

            backspaceKey
        }
        .padding(.horizontal, 3)
    }

    private var bottomRow: some View {
        HStack(spacing: 5) {
            specialKey(width: needsInputModeSwitchKey ? 44 : 52, active: false) {
                Text(model.page == .letters ? "123" : "ABC")
                    .font(.system(size: 15, weight: .medium))
            } action: {
                model.toggleNumbersAndLetters()
            }

            if needsInputModeSwitchKey {
                specialKey(width: 40, active: false) {
                    Image(systemName: "globe")
                        .font(.system(size: 17))
                } action: {
                    onNextKeyboard()
                }
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSpace()
            } label: {
                Text("CodeGraff")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.18), radius: 0.5, y: 1)
            }
            .buttonStyle(.plain)

            specialKey(width: 78, active: returnKeyType != .default) {
                Text(FullKeyboardModel.returnKeyLabel(for: returnKeyType))
                    .font(.system(size: 15, weight: .medium))
            } action: {
                onReturn()
            }
        }
        .padding(.horizontal, 3)
    }

    private func characterKey(_ rawKey: String) -> some View {
        let label = model.displayedLabel(for: rawKey)
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onInsertText(label)
        } label: {
            Text(label)
                .font(.system(size: 21, weight: .regular))
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 6))
                .shadow(color: .black.opacity(0.18), radius: 0.5, y: 1)
        }
        .buttonStyle(.plain)
    }

    private var backspaceKey: some View {
        Image(systemName: "delete.left")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Color.primary)
            .frame(width: 42, height: 42)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(0.15), radius: 0.5, y: 1)
            .contentShape(Rectangle())
            .onTapGesture {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onDeleteBackward()
            }
            .onLongPressGesture(minimumDuration: 0.3, maximumDistance: 20, pressing: { pressing in
                if pressing {
                    startDeleteRepeat()
                } else {
                    deleteRepeatTask?.cancel()
                    deleteRepeatTask = nil
                }
            }, perform: {})
    }

    private func startDeleteRepeat() {
        deleteRepeatTask?.cancel()
        deleteRepeatTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            while !Task.isCancelled {
                onDeleteBackward()
                try? await Task.sleep(for: .milliseconds(75))
            }
        }
    }

    private func specialKey<Content: View>(
        width: CGFloat,
        active: Bool,
        @ViewBuilder content: () -> Content,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            content()
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: width, height: 42)
                .background(
                    active ? Color.accentColor : Color(uiColor: .tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .shadow(color: .black.opacity(0.15), radius: 0.5, y: 1)
        }
        .buttonStyle(.plain)
    }
}
