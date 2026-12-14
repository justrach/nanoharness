import CoreText
import SwiftUI
import UIKit
import XCTest
@testable import Harness

/// Verifies that the iOS bundle ships and resolves Nanosans 0.0.4 across
/// weights and italics as the interface typeface, and Nanosans Mono for code.
final class NanosansFontTests: XCTestCase {
    func testDefaultInterfaceFamilyIsNanosansAndMonoIsNanosansMono() {
        XCTAssertEqual(Theme.fontSansName, "Nanosans")
        XCTAssertEqual(Theme.fontMonoName, "NanosansMono-Regular")

        let mono = Theme.monoUI(15)
        XCTAssertEqual(mono.fontName, "NanosansMono-Regular")
        XCTAssertEqual(mono.familyName, "Nanosans Mono")
    }

    func testRoleTableSetsInterfaceCodeAndNumbers() {
        XCTAssertEqual(Theme.face(.interface), TypeFace(family: "Nanosans"))
        XCTAssertEqual(Theme.face(.code), TypeFace(family: "Nanosans Mono", monospaced: true))
        // Changing numbers stay in the interface face with tabular figures, never mono.
        XCTAssertEqual(Theme.face(.numeric), TypeFace(family: "Nanosans", tabular: true))
        XCTAssertEqual(Theme.face(.numeric).family, Theme.face(.interface).family)
        XCTAssertEqual(Theme.monoUI(12).familyName, Theme.face(.code).family)
        XCTAssertEqual(Theme.sansUI(12).familyName, Theme.face(.interface).family)
    }

    func testBundledNanosansAndNanosansMonoMatchDesktopVersions() {
        for name in ["Nanosans-Regular", "Nanosans-BoldItalic", "NanosansMono-Regular", "NanosansMono-BoldItalic"] {
            guard let font = UIFont(name: name, size: 12) else { return XCTFail("\(name) is not bundled") }
            let version = CTFontCopyName(font as CTFont, kCTFontVersionNameKey) as String?
            XCTAssertEqual(version, name.hasPrefix("NanosansMono-") ? "Version 0.0.3" : "Version 0.0.4", name)
        }
        // Nothing selects Geist Mono any more, so it isn't bundled.
        XCTAssertNil(UIFont(name: "GeistMono-Regular", size: 12))
    }

    func testMonoResolvesEveryBundledNanosansMonoCut() {
        let weights: [(UIFont.Weight, Font.Weight, String)] = [
            (.regular, .regular, "NanosansMono-Regular"), (.medium, .medium, "NanosansMono-Medium"),
            (.semibold, .semibold, "NanosansMono-SemiBold"), (.bold, .bold, "NanosansMono-Bold"),
        ]
        for (weight, swiftWeight, name) in weights {
            let font = Theme.monoUI(13, weight: weight)
            XCTAssertEqual(font.fontName, name)
            XCTAssertEqual(font.familyName, "Nanosans Mono")
            XCTAssertEqual(Theme.monoName(swiftWeight), name)
        }
        for name in ["NanosansMono-Italic", "NanosansMono-MediumItalic", "NanosansMono-SemiBoldItalic", "NanosansMono-BoldItalic"] {
            let font = UIFont(name: name, size: 13)
            XCTAssertEqual(font?.fontName, name)
            XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.traitItalic) ?? false, name)
        }
    }

    func testTerminalCellIsTheMonoAdvance() {
        // Every Nanosans Mono character is 0.6 em, so the grid's cell is that
        // advance rounded up to a whole point.
        for size: CGFloat in [10, 12.5, 15] {
            let font = Theme.monoUI(size)
            let advance = ("W" as NSString).size(withAttributes: [.font: font]).width
            XCTAssertEqual(advance, size * 0.6, accuracy: 0.01)
            XCTAssertEqual(("i" as NSString).size(withAttributes: [.font: font]).width, advance, accuracy: 0.01)
            XCTAssertEqual(TerminalMetrics.cellWidth(for: font), max(6, ceil(size * 0.6)))
        }
        let metrics = TerminalMetrics(fontSize: 12.5)
        XCTAssertEqual(metrics.cellWidth, 8)
        XCTAssertEqual(metrics.font.fontName, "NanosansMono-Regular")
        XCTAssertEqual(metrics.boldFont.fontName, "NanosansMono-Bold")
    }

    func testSansUIResolvesAllBundledNanosansWeights() {
        let regular = Theme.sansUI(17, weight: .regular)
        let medium = Theme.sansUI(17, weight: .medium)
        let semibold = Theme.sansUI(17, weight: .semibold)
        let bold = Theme.sansUI(17, weight: .bold)

        XCTAssertEqual(regular.familyName, "Nanosans")
        XCTAssertEqual(regular.fontName, "Nanosans-Regular")
        XCTAssertEqual(medium.familyName, "Nanosans")
        XCTAssertEqual(medium.fontName, "Nanosans-Medium")
        XCTAssertEqual(semibold.familyName, "Nanosans")
        XCTAssertEqual(semibold.fontName, "Nanosans-SemiBold")
        XCTAssertEqual(bold.familyName, "Nanosans")
        XCTAssertEqual(bold.fontName, "Nanosans-Bold")
    }

    @MainActor
    func testWriteTypefaceAndSelectableMarkdownUseTrueNanosansItalics() {
        let face = WriteTypeface(serif: false, size: 18.5)
        let regularItalic = face.font(18.5, bold: false, italic: true)
        let boldItalic = face.font(18.5, bold: true, italic: true)

        XCTAssertEqual(regularItalic.fontName, "Nanosans-Italic")
        XCTAssertTrue(regularItalic.fontDescriptor.symbolicTraits.contains(.traitItalic))
        XCTAssertEqual(boldItalic.fontName, "Nanosans-SemiBoldItalic")
        XCTAssertTrue(boldItalic.fontDescriptor.symbolicTraits.contains(.traitItalic))

        let runs = [
            InlineRun(text: "plain ", style: .init()),
            InlineRun(text: "italic", style: .init(italic: true)),
            InlineRun(text: "bold", style: .init(bold: true)),
            InlineRun(text: "code", style: .init(code: true)),
        ]
        let attributed = runs.selectableAttributed()
        let plainFont = attributed.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        let italicFont = attributed.attribute(.font, at: 6, effectiveRange: nil) as? UIFont
        let boldFont = attributed.attribute(.font, at: 12, effectiveRange: nil) as? UIFont
        let codeFont = attributed.attribute(.font, at: 16, effectiveRange: nil) as? UIFont

        XCTAssertEqual(plainFont?.fontName, "Nanosans-Regular")
        XCTAssertEqual(italicFont?.fontName, "Nanosans-Italic")
        XCTAssertEqual(boldFont?.fontName, "Nanosans-SemiBold")
        XCTAssertEqual(codeFont?.fontName, "NanosansMono-Regular")
    }
}
