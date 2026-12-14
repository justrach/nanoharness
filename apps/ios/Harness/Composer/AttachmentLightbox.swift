import SwiftUI

/// Bounded neighbours and zoom follow apps/parity/vectors/image-gallery.json.
struct ImageGalleryNavigation {
    let previous: Int?
    let next: Int?

    init(count: Int, at index: Int) {
        let valid = index >= 0 && index < count
        previous = valid && index > 0 ? index - 1 : nil
        next = valid && index + 1 < count ? index + 1 : nil
    }
}

enum ImageGalleryZoom {
    static let zoomStep: CGFloat = 1.5
    static let maximum: CGFloat = 4

    static func clampScale(_ scale: CGFloat, fit: CGFloat) -> CGFloat {
        max(fit, min(scale, maximum))
    }

    static func toggleScale(_ scale: CGFloat, fit: CGFloat) -> CGFloat {
        abs(scale - fit) < 0.001 && fit < 0.999 ? 1 : fit
    }
}

/// A snapshot of this message's already decoded pictures. Never consult a
/// different message or request a file to fill the gallery. Keep positions
/// independent of filenames, which can repeat in the same message.
struct AttachmentPreview: Identifiable {
    typealias Picture = (name: String, image: UIImage)
    let id = UUID()
    let pictures: [Picture]
    let start: Int

    /// Match TranscriptRowBuilder's identity. A single picture can occur in
    /// several distinct parts, each with a different pair of neighbours.
    static func generatedGroup(entryID: String, rowID: String,
                               images: [(id: String, reference: GeneratedImageReference)])
        -> (references: [GeneratedImageReference], index: Int)? {
        guard let index = images.firstIndex(where: { "\(entryID)#\($0.id)" == rowID }) else { return nil }
        return (images.map { $0.reference }, index)
    }

    init(name: String, image: UIImage) {
        pictures = [(name, image)]
        start = 0
    }

    init?<Item>(_ items: [Item], at index: Int, picture: (Item) -> Picture?) {
        guard items.indices.contains(index), let first = picture(items[index]) else { return nil }
        var loaded = items.prefix(index).compactMap(picture)
        start = loaded.count
        loaded.append(first)
        loaded.append(contentsOf: items.dropFirst(index + 1).compactMap(picture))
        pictures = loaded
    }

    @MainActor
    init?(deviceId: String, paths: [String], at index: Int) {
        self.init(paths, at: index) { path in
            guard case .loaded(let name, let image) = AttachmentImageCache.shared.snapshot(
                deviceId: deviceId, path: path
            ) else { return nil }
            return (name, image)
        }
    }
}

struct AttachmentLightbox: View {
    let preview: AttachmentPreview
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var saveOutcome: ImageSaveOutcome?
    @State private var saving = false

    init(preview: AttachmentPreview) {
        self.preview = preview
        _index = State(initialValue: preview.start)
    }

    private var current: AttachmentPreview.Picture { preview.pictures[index] }

    var body: some View {
        VStack(spacing: 0) {
            header
            GalleryCanvas(image: current.image, count: preview.pictures.count,
                          index: index, select: { index = $0 }, close: { dismiss() })
                .id(index)
                .overlay(alignment: .top) {
                    if let saveOutcome {
                        Text(saveOutcome.message)
                            .font(Theme.sans(13))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.85), in: Capsule())
                            .accessibilityIdentifier("image-save-outcome")
                            .allowsHitTesting(false)
                    }
                }
        }
        .buttonStyle(.plain)
        .background(.black.opacity(0.9), ignoresSafeAreaEdges: .all)
        .presentationBackground(.clear)
        .onChange(of: index) { saveOutcome = nil }
        .accessibilityAction(.escape) { dismiss() }
    }

    private var header: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(current.name)
                    .font(Theme.sans(14, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("image-title")
                if preview.pictures.count > 1 {
                    Text("\(index + 1) of \(preview.pictures.count)")
                        .font(Theme.sans(12))
                        .foregroundStyle(.white.opacity(0.75))
                        .accessibilityIdentifier("image-position")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                let selected = index
                let image = current.image
                saving = true
                Task {
                    let outcome = await saveImageToPhotos(image)
                    if index == selected { saveOutcome = outcome }
                    saving = false
                }
            } label: {
                if saving { ProgressView().tint(.white).frame(width: 44, height: 44) }
                else { actionIcon("square.and.arrow.down") }
            }
            .disabled(saving)
            .accessibilityLabel(saving ? "Saving…" : "Save")
            .accessibilityHint(current.name)
            .accessibilityIdentifier("image-save")
            ShareLink(item: Image(uiImage: current.image),
                      preview: SharePreview(current.name, image: Image(uiImage: current.image))) {
                actionIcon("square.and.arrow.up")
            }
            .id(index)
            .accessibilityLabel("Share")
            .accessibilityHint(current.name)
            .accessibilityIdentifier("image-share")
            Button { dismiss() } label: {
                actionIcon("xmark")
                    .background(.white.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("Close image preview")
            .keyboardShortcut(.cancelAction)
        }
        .foregroundStyle(.white)
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
    }

    private func actionIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 17, weight: .medium))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

/// A new canvas per selection resets both magnification and pan. At fit a
/// horizontal swipe changes pictures. While zoomed it pans this picture only.
private struct GalleryCanvas: View {
    let image: UIImage
    let count: Int
    let index: Int
    let select: (Int) -> Void
    let close: () -> Void

    @State private var scale: CGFloat?
    @State private var offset: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    private var navigation: ImageGalleryNavigation { .init(count: count, at: index) }

    var body: some View {
        GeometryReader { geometry in
            let area = CGSize(width: geometry.size.width, height: max(1, geometry.size.height - 64))
            let fit = min(1, max(1, area.width - 24) / max(1, image.size.width),
                          max(1, area.height - 16) / max(1, image.size.height))
            let current = ImageGalleryZoom.clampScale((scale ?? fit) * pinch, fit: fit)
            VStack(spacing: 0) {
                picture(scale: current, fit: fit, area: area)
                    .overlay { arrows }
                zoomBar(scale: current, fit: fit, area: area)
                    .frame(height: 64)
            }
            .onChange(of: area) { scale = nil; offset = .zero }
        }
    }

    private func picture(scale current: CGFloat, fit: CGFloat, area: CGSize) -> some View {
        let center = boundedOffset(drag, scale: current, area: area)
        return Color.clear
            .frame(width: area.width, height: area.height)
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: image.size.width * current, height: image.size.height * current)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .offset(center)
                    .accessibilityHidden(true)
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { setScale((scale ?? fit) * $0.magnification, fit: fit, area: area) })
            .simultaneousGesture(DragGesture(minimumDistance: 12)
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in
                    let delta = value.translation
                    if (scale ?? fit) > fit {
                        offset = boundedOffset(delta, scale: scale ?? fit, area: area)
                    } else if abs(delta.width) > max(44, abs(delta.height) * 1.5),
                              let target = delta.width < 0 ? navigation.next : navigation.previous {
                        select(target)
                    }
                })
            .onTapGesture(count: 2) {
                setScale(ImageGalleryZoom.toggleScale(current, fit: fit), fit: fit, area: area)
            }
            .onTapGesture(perform: close)
    }

    private func boundedOffset(_ translation: CGSize, scale: CGFloat, area: CGSize) -> CGSize {
        let x = max(0, (image.size.width * scale - area.width) / 2)
        let y = max(0, (image.size.height * scale - area.height) / 2)
        return CGSize(width: min(x, max(-x, offset.width + translation.width)),
                      height: min(y, max(-y, offset.height + translation.height)))
    }

    private func setScale(_ value: CGFloat, fit: CGFloat, area: CGSize) {
        let next = ImageGalleryZoom.clampScale(value, fit: fit)
        scale = next
        offset = boundedOffset(.zero, scale: next, area: area)
    }

    private var arrows: some View {
        HStack {
            if let previous = navigation.previous {
                arrow("arrow.left", label: "Previous image", target: previous)
                    .keyboardShortcut(.leftArrow, modifiers: [])
            }
            Spacer()
            if let next = navigation.next {
                arrow("arrow.right", label: "Next image", target: next)
                    .keyboardShortcut(.rightArrow, modifiers: [])
            }
        }
        .padding(.horizontal, 10)
    }

    private func arrow(_ icon: String, label: String, target: Int) -> some View {
        Button { select(target) } label: {
            actionIcon(icon)
                .background(Theme.surfaceRaised, in: Circle())
                .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
                .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
        }
        .accessibilityLabel(label)
    }

    private func zoomBar(scale: CGFloat, fit: CGFloat, area: CGSize) -> some View {
        let toggle = ImageGalleryZoom.toggleScale(scale, fit: fit)
        let percent = "\(Int((scale * 100).rounded()))%"
        return HStack(spacing: 0) {
            Button {
                setScale(scale / ImageGalleryZoom.zoomStep, fit: fit, area: area)
            } label: { actionIcon("minus") }
            .accessibilityLabel("Zoom out")
            .disabled(scale <= fit)
            Button {
                setScale(toggle, fit: fit, area: area)
            } label: {
                Text(percent)
                    .font(Theme.sans(14, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text)
                    .frame(minWidth: 64, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("image-zoom")
            .accessibilityLabel(scale > fit ? "Zoom to fit" : "Actual size")
            .accessibilityValue(percent)
            .disabled(toggle == scale)
            Button {
                setScale(scale * ImageGalleryZoom.zoomStep, fit: fit, area: area)
            } label: { actionIcon("plus") }
            .accessibilityLabel("Zoom in")
            .disabled(scale >= ImageGalleryZoom.maximum)
        }
        .background(Theme.surfaceRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
    }

    private func actionIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(Theme.text)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}
