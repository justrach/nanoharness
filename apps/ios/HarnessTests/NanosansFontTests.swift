import UIKit
import XCTest
@testable import Harness

/// Verifies that the iOS bundle ships and resolves Nanosans across weights and
/// italics as the default interface typeface, while retaining Geist Mono for code.
final class NanosansFontTests: XCTestCase {
    func testDefaultInterfaceFamilyIsNanosansAndMonoStaysGeistMono() {
        XCTAssertEqual(Theme.fontSansName, "Nanosans")
        XCTAssertEqual(Theme.fontMonoName, "GeistMono-Regular")

        let mono = Theme.monoUI(15)
        XCTAssertEqual(mono.fontName, "GeistMono-Regular")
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
        XCTAssertEqual(codeFont?.fontName, "GeistMono-Regular")
    }
}
