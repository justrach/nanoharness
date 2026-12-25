import SwiftUI
import UIKit

/// A phone receives pixels, not a DOM. Tie notes to the exact frame that
/// was tapped, even if the host hot-reloads or the keyboard changes size.
struct PageReviewFrame {
    let image: UIImage
    let url: String
    let viewport: CGSize
    private let viewID: String

    init(image: UIImage, metadata: LocalhostFrame) {
        self.image = image
        url = metadata.url
        viewport = CGSize(width: metadata.width, height: metadata.height)
        viewID = metadata.viewId
    }

    func matches(_ frame: LocalhostFrame) -> Bool {
        !frame.loading && viewID == frame.viewId && url == frame.url &&
            viewport.width == frame.width && viewport.height == frame.height &&
            LocalhostPages.pageURL(url) != nil
    }

    @MainActor
    func marked(_ review: PageReview) -> PageReviewResult? {
        guard let address = LocalhostPages.pageURL(url),
              let text = review.feedback(url: address, viewport: viewport) else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0, size.width * size.height <= 16_000_000 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let data = UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
            let radius = max(10, min(48, 14 * size.width / viewport.width))
            for pin in review.pins where !pin.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let x = min(size.width - radius, max(radius, pin.point.x * size.width))
                let y = min(size.height - radius, max(radius, pin.point.y * size.height))
                let badge = UIBezierPath(ovalIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
                UIColor.systemOrange.setFill()
                badge.fill()
                UIColor.white.setStroke()
                badge.lineWidth = radius / 7
                badge.stroke()
                let label = NSAttributedString(string: String(pin.id), attributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: radius, weight: .bold),
                    .foregroundColor: UIColor.black
                ])
                let bounds = label.size()
                label.draw(at: CGPoint(x: x - bounds.width / 2, y: y - bounds.height / 2))
            }
        }
        guard let staged = StagedAttachment.stage(data: data) else { return nil }
        return PageReviewResult(image: staged, text: text)
    }
}

struct PageReviewResult {
    let image: StagedAttachment
    let text: String
}

struct PageReviewView: View {
    let frame: PageReviewFrame
    let cancel: () -> Void
    let add: (PageReviewResult) -> Bool
    @State private var review = PageReview()
    @State private var selected: Int?
    @State private var discard = false
    @State private var error: String?
    @FocusState private var writing: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel") {
                    if review.pins.isEmpty { cancel() } else { discard = true }
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("page-review-cancel")
                Spacer()
                Label("Snapshot", systemImage: "pause.circle")
                    .font(Theme.sans(14, weight: .medium))
                    .foregroundStyle(Theme.textMuted)
                Spacer()
                Button("Add to chat", action: stage)
                    .font(Theme.sans(16, weight: .semibold))
                    .frame(minHeight: 44)
                    .disabled(review.feedback(url: frame.url, viewport: frame.viewport) == nil)
                    .accessibilityIdentifier("page-review-add")
            }
            .padding(.horizontal, 16)
            Image(uiImage: frame.image)
                .resizable().scaledToFit()
                .overlay { pinSurface }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ink(0.05))
            if let error {
                Text(error).font(Theme.sans(14)).foregroundStyle(Theme.text).padding(10)
            }
            if let selected { editNote(selected) } else {
                Text(review.pins.count == 8 ? "Eight pins placed. Tap one to edit or delete it." : "Tap the snapshot to leave a note.")
                    .font(Theme.sans(14)).foregroundStyle(Theme.textMuted)
                    .padding(.horizontal, 14).frame(minHeight: 56)
            }
        }
        .foregroundStyle(Theme.text)
        .confirmationDialog("Discard this review?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard notes", role: .destructive, action: cancel)
            Button("Keep editing", role: .cancel) {}
        }
    }

    private var pinSurface: some View {
        GeometryReader { geo in
            Color.clear.contentShape(Rectangle())
                .onTapGesture { point in
                    finishNote()
                    if let id = review.add(at: point, in: geo.size) { edit(id) }
                }
                .accessibilityElement()
                .accessibilityLabel("Page snapshot")
                .accessibilityIdentifier("page-review-surface")
            ForEach(review.pins) { pin in
                Button {
                    if selected != pin.id { finishNote() }
                    edit(pin.id)
                } label: {
                    Text(String(pin.id)).font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.black).frame(width: 28, height: 28)
                        .background(.orange, in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: selected == pin.id ? 3 : 1.5))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pin \(pin.id): \(pin.note)")
                .accessibilityIdentifier("page-review-pin-\(pin.id)")
                .position(x: min(geo.size.width - 14, max(14, pin.point.x * geo.size.width)),
                          y: min(geo.size.height - 14, max(14, pin.point.y * geo.size.height)))
            }
        }
    }

    private func editNote(_ id: Int) -> some View {
        HStack(spacing: 8) {
            Button {
                review.remove(id: id)
                finishNote()
            } label: {
                Image(systemName: "trash").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Delete pin \(id)")
            .accessibilityIdentifier("page-review-delete")
            TextField("Note for pin \(id)", text: Binding(
                get: { review.pins.first(where: { $0.id == id })?.note ?? "" },
                set: { review.update(id: id, note: $0) }
            ))
            .focused($writing).submitLabel(.done).onSubmit(finishNote)
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(ink(0.06), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("page-review-note")
            Button("Done", action: finishNote).frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("page-review-done")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func edit(_ id: Int) {
        error = nil
        selected = id
        writing = true
    }

    private func finishNote() {
        if let selected, let pin = review.pins.first(where: { $0.id == selected }),
           pin.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            review.remove(id: selected)
        }
        writing = false
        selected = nil
    }

    private func stage() {
        finishNote()
        guard let result = frame.marked(review) else {
            error = "Couldn’t attach the snapshot. Try a smaller page."
            return
        }
        if !add(result) { error = "This chat can’t accept feedback right now. Your notes are still here." }
    }
}
