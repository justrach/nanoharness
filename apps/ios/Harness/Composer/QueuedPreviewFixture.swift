#if DEBUG
import Observation
import UIKit

/// Opt-in preview reads for XCTest and screenshots, with BOTH -demo and
/// -queued-preview-fixture (#437). The Attachments editor reads its queued
/// images through this instead of the relay: each image's first read fails,
/// and a retry loads a synthetic image. Nothing else changes, and nothing is
/// injected into the editor's own state.
@MainActor
@Observable
final class QueuedPreviewFixture {
    static let active: QueuedPreviewFixture? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-demo"), arguments.contains("-queued-preview-fixture") else { return nil }
        return QueuedPreviewFixture()
    }()

    private enum Entry {
        case loading
        case failed
        case loaded(UIImage)
    }

    private var entries: [String: Entry] = [:]
    @ObservationIgnored private var attempts: [String: Int] = [:]

    func snapshot(path: String) -> AttachmentImageCache.Snapshot {
        switch entries[path] {
        case .loaded(let image)?: .loaded(name: (path as NSString).lastPathComponent, image: image)
        case .failed?: .error
        case .loading?, nil: .loading
        }
    }

    func load(path: String) {
        switch entries[path] {
        case .loading?, .loaded?: return
        case .failed?, nil: break
        }
        let attempt = attempts[path, default: 0]
        attempts[path] = attempt + 1
        entries[path] = .loading
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            self?.entries[path] = attempt == 0 ? .failed : .loaded(Self.image(seed: path))
        }
    }

    /// A made-up picture: two soft bands of colour.
    private static func image(seed: String) -> UIImage {
        let hue = CGFloat(seed.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % 360 }) / 360
        let size = CGSize(width: 128, height: 128)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor(hue: hue, saturation: 0.35, brightness: 0.85, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(hue: hue, saturation: 0.5, brightness: 0.6, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 80, width: 128, height: 48))
        }
    }
}
#endif
