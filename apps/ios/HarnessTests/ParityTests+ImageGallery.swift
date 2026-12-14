import XCTest
import UIKit
@testable import Harness

private struct GalleryCases: Decodable {
    struct Navigation: Decodable {
        let count, at: Int
        let previous, next: Int?
    }
    struct Zoom: Decodable {
        let fit, scale, out, toggle, `in`: CGFloat
    }
    let navigation: [Navigation]
    let zoom: [Zoom]
}

extension ParityTests {
    func testImageGalleryKeepsLoadedNeighboursAndSelectedOccurrence() throws {
        let first = UIImage(), selected = UIImage(), last = UIImage()
        let images: [UIImage?] = [nil, first, nil, selected, last, nil]
        let preview = try XCTUnwrap(AttachmentPreview(images, at: 3) { image in
            image.map { ("同じ.png", $0) }
        })
        XCTAssertEqual(preview.start, 1)
        XCTAssertEqual(preview.pictures.map(\.name), Array(repeating: "同じ.png", count: 3))
        XCTAssertEqual(preview.pictures.map { ObjectIdentifier($0.image) },
                       [first, selected, last].map(ObjectIdentifier.init))
    }

    func testImageGalleryDoesNotSubstituteAnUnavailableSelection() {
        for index in [-1, 1, 3] {
            var requests: [Int] = []
            let preview = AttachmentPreview([0, 1, 2], at: index) { item in
                requests.append(item)
                return item == 1 ? nil : ("local.png", UIImage())
            }
            XCTAssertNil(preview)
            XCTAssertEqual(requests, index == 1 ? [1] : [])
        }
    }

    func testGeneratedImageGallerySelectsByPartWithinItsMessage() throws {
        let a = GeneratedImageReference(path: "/demo/one", name: "reply.png", mimeType: "image/png")
        let b = GeneratedImageReference(path: "/demo/two", name: "reply.png", mimeType: "image/png")
        let images = [("first", a), ("middle", b), ("last", a)]
        let group = try XCTUnwrap(AttachmentPreview.generatedGroup(
            entryID: "message", rowID: "message#last", images: images
        ))
        XCTAssertEqual(group.index, 2)
        XCTAssertEqual(group.references, [a, b, a])
        for rowID in ["other#last", "message#missing"] {
            XCTAssertNil(AttachmentPreview.generatedGroup(entryID: "message", rowID: rowID, images: images))
        }
    }

    func testImageGalleryNeighboursAndZoomLimits() throws {
        let apps = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: apps.appendingPathComponent("parity/vectors/image-gallery.json"))
        let cases = try JSONDecoder().decode(GalleryCases.self, from: data)
        for row in cases.navigation {
            let nav = ImageGalleryNavigation(count: row.count, at: row.at)
            XCTAssertEqual(nav.previous, row.previous, "\(row)")
            XCTAssertEqual(nav.next, row.next, "\(row)")
        }
        for row in cases.zoom {
            let step = ImageGalleryZoom.zoomStep
            XCTAssertEqual(ImageGalleryZoom.clampScale(row.scale / step, fit: row.fit), row.out,
                           accuracy: 1e-5, "\(row)")
            XCTAssertEqual(ImageGalleryZoom.toggleScale(row.scale, fit: row.fit), row.toggle,
                           accuracy: 1e-5, "\(row)")
            XCTAssertEqual(ImageGalleryZoom.clampScale(row.scale * step, fit: row.fit), row.in,
                           accuracy: 1e-5, "\(row)")
        }
    }
}
