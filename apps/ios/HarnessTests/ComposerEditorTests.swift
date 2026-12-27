import SwiftUI
import XCTest
@testable import Harness

@MainActor
final class ComposerEditorTests: XCTestCase {
    func testExpandedComposerReservesOneTouchTargetAndGrowsWithText() {
        func height(_ draft: String, size: DynamicTypeSize = .large) -> CGFloat {
            let shell = ComposerShell(draft: .constant(draft), sendEnabled: true, showStop: false,
                                      alwaysExpanded: true, onSend: {}) { EmptyView() }
                .environment(\.verticalSizeClass, .regular)
                .environment(\.dynamicTypeSize, size)
                .fixedSize(horizontal: false, vertical: true)
            let host = UIHostingController(rootView: shell)
            return host.sizeThatFits(in: CGSize(width: 390, height: 844)).height
        }
        // Two 12 pt insets, 8 pt above the toolbar and the 44 pt Send button.
        let chrome: CGFloat = 12 + 12 + 8 + 44
        let oneLine = height("Draft")
        XCTAssertEqual(oneLine - chrome, 44, accuracy: 1)
        let multiline = height("One\nTwo\nThree")
        XCTAssertGreaterThan(multiline, oneLine)
        XCTAssertGreaterThan(height("One\nTwo\nThree", size: .accessibility3), multiline)
    }

    /// The editor's original measurement, without any reuse between proposals.
    private func freshSize(_ view: UITextView, width: CGFloat, maxLines: Int) -> CGSize {
        let line = view.font?.lineHeight ?? 22
        let height = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(min(max(line, height), line * CGFloat(maxLines))))
    }

    func testRepeatedComposerMeasurementCost() {
        let editor = ComposerEditorController()
        let input = ComposerEditor.makeTextView(controller: editor)
        input.font = .systemFont(ofSize: 17)
        editor.apply(text: String(repeating: "Review the changes in this section. 你好 👋🏽\n", count: 40))
        let expected = freshSize(input, width: 280, maxLines: 6)
        XCTAssertEqual(input.composerSize(width: 280, maxLines: 6), expected)
        func sample(_ measure: () -> CGSize) -> Double {
            var height: CGFloat = 0
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<20 { height += measure().height }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            XCTAssertEqual(height, expected.height * 20)
            return Double(elapsed) / 20_000
        }
        var before: [Double] = [], after: [Double] = []
        for _ in 0..<9 {
            before.append(sample { freshSize(input, width: 280, maxLines: 6) })
            after.append(sample { input.composerSize(width: 280, maxLines: 6) })
        }
        let baseline = before.sorted()[4], current = after.sorted()[4]
        print("PERF repeated composer measurement, uncached \(baseline) µs, current \(current) µs")
        XCTAssertLessThan(current * 5, baseline)
    }

    func testComposerMeasurementTracksEqualLengthEditsAndClearing() {
        let editor = ComposerEditorController()
        let input = ComposerEditor.makeTextView(controller: editor)
        input.font = .systemFont(ofSize: 17)
        editor.apply(text: "one two")
        let single = input.composerSize(width: 280, maxLines: 6)
        editor.apply(text: "one\ntwo")
        let wrapped = input.composerSize(width: 280, maxLines: 6)
        XCTAssertGreaterThan(wrapped.height, single.height)
        XCTAssertEqual(wrapped, freshSize(input, width: 280, maxLines: 6))
        input.textStorage.replaceCharacters(in: NSRange(location: 3, length: 1), with: " ")
        XCTAssertEqual(input.composerSize(width: 280, maxLines: 6), single)
        editor.apply(text: "one\ntwo")
        XCTAssertEqual(input.composerSize(width: 280, maxLines: 6), wrapped)
        editor.apply(text: "")
        XCTAssertEqual(input.composerSize(width: 280, maxLines: 6), single)
    }

    func testComposerMeasurementTracksWidthLineCapAndDynamicType() {
        let editor = ComposerEditorController()
        let input = ComposerEditor.makeTextView(controller: editor)
        func font(_ category: UIContentSizeCategory) -> UIFont {
            UIFontMetrics(forTextStyle: .body).scaledFont(
                for: .systemFont(ofSize: 17), compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        }
        input.font = font(.large)
        editor.apply(text: String(repeating: "Plan this work. ", count: 6))
        let wide = input.composerSize(width: 340, maxLines: 12)
        XCTAssertEqual(wide, freshSize(input, width: 340, maxLines: 12))
        let narrow = input.composerSize(width: 120, maxLines: 12)
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertEqual(narrow, freshSize(input, width: 120, maxLines: 12))
        let capped = input.composerSize(width: 120, maxLines: 2)
        XCTAssertLessThan(capped.height, narrow.height)
        XCTAssertEqual(capped, freshSize(input, width: 120, maxLines: 2))
        XCTAssertEqual(input.composerSize(width: 340, maxLines: 12), wide)
        input.font = font(.accessibilityExtraLarge)
        let scaled = input.composerSize(width: 340, maxLines: 12)
        XCTAssertGreaterThan(scaled.height, wide.height)
        XCTAssertEqual(scaled, freshSize(input, width: 340, maxLines: 12))
    }

    func testComposerMeasurementFollowsMarkedTextBeforeCommit() async throws {
        let scene = try await TestWindowScene.connected()
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        let editor = ComposerEditorController()
        let input = ComposerEditor.makeTextView(controller: editor)
        input.frame = CGRect(x: 20, y: 100, width: 160, height: 140)
        input.font = .systemFont(ofSize: 17)
        host.view.addSubview(input)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        XCTAssertTrue(input.becomeFirstResponder())
        input.setMarkedText("你好", selectedRange: NSRange(location: 2, length: 0))
        let short = input.composerSize(width: 160, maxLines: 6)
        let prompt = String(repeating: "你好", count: 12)
        input.setMarkedText(prompt, selectedRange: NSRange(location: prompt.utf16.count, length: 0))
        let long = input.composerSize(width: 160, maxLines: 6)
        XCTAssertGreaterThan(long.height, short.height)
        XCTAssertEqual(long, freshSize(input, width: 160, maxLines: 6))
        XCTAssertNotNil(input.markedTextRange)
        editor.commit()
        XCTAssertNil(input.markedTextRange)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertEqual(input.text, prompt)
        XCTAssertEqual(input.composerSize(width: 160, maxLines: 6), freshSize(input, width: 160, maxLines: 6))
    }

    func testSendingMarkedTextClearsNativeStorageWithoutLosingFocusOrNextDraft() async throws {
        let scene = try await TestWindowScene.connected()
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        let input = UITextView(frame: CGRect(x: 20, y: 100, width: 300, height: 100))
        host.view.addSubview(input)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        let editor = ComposerEditorController()
        editor.view = input
        input.delegate = editor
        var draft = ""
        editor.textChanged = { draft = $0 }
        input.becomeFirstResponder()
        for prompt in ["hellp", "你好 👋🏽", "First line\nSecond line"] {
            input.setMarkedText(prompt, selectedRange: NSRange(location: prompt.utf16.count, length: 0))
            editor.commit()
            XCTAssertEqual(draft, prompt)
            XCTAssertNil(input.markedTextRange)
            draft = ""
            editor.apply(text: draft)
            XCTAssertEqual(input.text, "")
            XCTAssertTrue(input.isFirstResponder)
            // UIKit may deliver a queued change notification after clearing.
            editor.textViewDidChange(input)
            XCTAssertEqual(draft, "")
            input.insertText("Next draft")
            try? await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(draft, "Next draft")
            XCTAssertEqual(input.text, "Next draft")
            editor.apply(text: "")
        }
    }

    func testPastedImagesKeepTheirBytesAndStageAsAttachments() throws {
        let pasteboard = try XCTUnwrap(UIPasteboard(name: UIPasteboard.Name("composer-paste-test"),
                                                    create: true))
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let png = try XCTUnwrap(image.pngData())
        let jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        // A screenshot (PNG) and a Photos copy (JPEG) arrive as-is, one item each.
        pasteboard.items = [["public.png": png], ["public.jpeg": jpeg]]
        XCTAssertEqual(ComposerTextView.imageData(from: pasteboard), [png, jpeg])

        let (staged, failed) = StagedAttachment.stage(images: [png, jpeg, Data("not an image".utf8)])
        XCTAssertEqual(staged.map { ($0.name as NSString).pathExtension }, ["png", "jpg"])
        XCTAssertEqual(failed, 1)
        XCTAssertEqual(StagedAttachment.failureMessage(failed),
                       "One image couldn't be attached (unsupported or over 24 MB).")
        XCTAssertNil(StagedAttachment.failureMessage(0))
    }
}
