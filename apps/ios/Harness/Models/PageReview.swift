import Foundation

struct PageReview {
    struct Pin: Identifiable, Equatable {
        let id: Int
        let point: CGPoint
        var note: String

        static func == (lhs: Pin, rhs: Pin) -> Bool {
            lhs.id == rhs.id && lhs.point.x == rhs.point.x && lhs.point.y == rhs.point.y && lhs.note == rhs.note
        }
    }

    private(set) var pins: [Pin] = []

    private var nextID = 1

    private func valid(_ size: CGSize) -> Bool {
        size.width.isFinite && size.width > 0 && size.height.isFinite && size.height > 0
    }

    mutating func add(at point: CGPoint, in size: CGSize) -> Int? {
        guard pins.count < 8, valid(size),
              (0...size.width).contains(point.x), (0...size.height).contains(point.y) else { return nil }
        let normalized = CGPoint(x: point.x / size.width, y: point.y / size.height)
        let id = nextID
        nextID += 1
        pins.append(Pin(id: id, point: normalized, note: ""))
        return id
    }

    mutating func update(id: Int, note: String) {
        guard let index = pins.firstIndex(where: { $0.id == id }) else { return }
        pins[index].note = String(note.prefix(600))
    }

    mutating func remove(id: Int) {
        pins.removeAll { $0.id == id }
    }

    func feedback(url: String, viewport: CGSize) -> String? {
        guard valid(viewport), var page = URLComponents(string: url) else { return nil }
        page.query = nil
        page.fragment = nil
        guard let address = page.string, !address.isEmpty else { return nil }

        func pixels(_ value: CGFloat) -> String { String(format: "%.0f", Double(value.rounded())) }
        let notes = pins.compactMap { pin -> String? in
            let note = pin.note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !note.isEmpty else { return nil }
            let x = pixels(pin.point.x * viewport.width)
            let y = pixels(pin.point.y * viewport.height)
            return "Pin \(pin.id) (\(x), \(y)): \(note)"
        }
        guard !notes.isEmpty else { return nil }
        let size = "\(pixels(viewport.width)) × \(pixels(viewport.height)) CSS px"
        return "Design feedback for \(address)\nViewport: \(size)\n" + notes.joined(separator: "\n")
    }
}
