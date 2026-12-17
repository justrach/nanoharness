import XCTest
import SwiftUI
@testable import Harness

final class ThemeStoreTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "ThemeStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testBundledCatalogIsTheDesktopRegistry() {
        let catalog = ThemeCatalog.builtin
        XCTAssertEqual(catalog.families.count, 20)
        XCTAssertEqual(catalog.variants.count, 33)
        XCTAssertEqual(Set(catalog.variants.map(\.id)).count, 33, "variant ids are unique")
        XCTAssertNotNil(catalog.variant("opencodex-light"))
        XCTAssertNotNil(catalog.variant("opencodex-dark"))
        XCTAssertNotNil(catalog.variant("codegraff-dark"))
        XCTAssertNotNil(catalog.variant("harnesser-light"))
        XCTAssertNil(catalog.variant("graff-moon"))
        XCTAssertEqual(catalog.variant("codegraff-dark")?.name, "Codegraff Dark")
        XCTAssertEqual(catalog.variant("codegraff-dark")?.appearance, .dark)
    }

    func testHexColorsDecodeEveryCssLength() {
        XCTAssertEqual(HexColor("#fff")?.red, 1)
        XCTAssertEqual(HexColor("#0000")?.alpha, 0)
        XCTAssertEqual(HexColor("#16140f")?.alpha, 1)
        let wash = HexColor("#8b7cf638")
        XCTAssertEqual(wash?.red ?? 0, 0x8b / 255.0, accuracy: 1e-9)
        XCTAssertEqual(wash?.alpha ?? 0, 0x38 / 255.0, accuracy: 1e-9)
        XCTAssertNil(HexColor("8b7cf6"))
        XCTAssertNil(HexColor("#12345"))
    }

    func testNewInstallMatchesADesktopInstall() {
        let store = ThemeStore(defaults: freshDefaults())
        XCTAssertEqual(store.mode, .system)
        XCTAssertEqual(store.selectedId(for: .dark), "codegraff-dark")
        XCTAssertEqual(store.selectedId(for: .light), "codegraff-light")
        XCTAssertNil(store.preferredScheme, "System mode leaves the scheme to the device")
    }

    func testLaunchFollowsSystemCodegraffBackground() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let name = style == .light ? ThemeStore.defaultLight : ThemeStore.defaultDark
            let variant = try XCTUnwrap(ThemeCatalog.builtin.variant(name))
            let launch = try XCTUnwrap(UIColor(named: "LaunchBackground", in: .main, compatibleWith: traits))
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            XCTAssertTrue(launch.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a))
            XCTAssertEqual(Double(r), variant.colors.background.red, accuracy: 0.5 / 255, name)
            XCTAssertEqual(Double(g), variant.colors.background.green, accuracy: 0.5 / 255, name)
            XCTAssertEqual(Double(b), variant.colors.background.blue, accuracy: 0.5 / 255, name)
            XCTAssertEqual(a, 1)
        }
    }

    func testTerminalPaintUsesEveryDesktopANSISlot() throws {
        for variant in ThemeCatalog.builtin.variants {
            let palette = ThemePalette(variant)
            let slots = variant.terminal.ansi
            XCTAssertEqual(slots.count, 16, variant.id)
            for (index, color) in slots.enumerated() {
                let ansi = TerminalColor.ansi(UInt8(index))
                let indexed = TerminalColor.indexed(UInt8(index))
                XCTAssertEqual(ansi.resolvedUIColor(in: palette), UIColor(color.color), "\(variant.id) ANSI \(index)")
                XCTAssertEqual(indexed.resolvedUIColor(in: palette), UIColor(color.color), "\(variant.id) indexed \(index)")
            }
            // Programs can still request an explicit xterm color or true RGB.
            XCTAssertEqual(TerminalColor.indexed(196).resolvedUIColor(in: palette),
                           TerminalColor.rgb(255, 0, 0).resolvedUIColor(in: palette))
        }
    }

    func testCodegraffLightUsesDesktopContrastForInlineCode() throws {
        let variant = try XCTUnwrap(ThemeCatalog.builtin.variant("codegraff-light"))
        let palette = ThemePalette(variant)
        let ground = variant.colors.raised.overlaid(with: variant.accent.wash)
        XCTAssertEqual(palette.inlineCodeWash, variant.accent.wash.color)
        XCTAssertEqual(palette.accent, variant.accent.primary.color)
        XCTAssertGreaterThanOrEqual(Theme.contrastRatio(UIColor(palette.inlineCodeText), UIColor(ground.color)), 4.8)
        // Desktop takes the first passing 5% increment toward black.
        let base = variant.accent.primary
        XCTAssertEqual(palette.inlineCodeText, HexColor(red: base.red * 0.7, green: base.green * 0.7,
                                                      blue: base.blue * 0.7).color)
    }

    func testCodegraffDarkPaintsTintedWarmChips() {
        let codegraff = ThemeCatalog.builtin.variant("codegraff-dark")!
        XCTAssertEqual(codegraff.colors.background, HexColor("#000000")!)
        XCTAssertEqual(codegraff.colors.shell, HexColor("#100f0e")!)
        XCTAssertEqual(codegraff.colors.raised, HexColor("#1A1816")!)
        XCTAssertEqual(codegraff.colors.text, HexColor("#E6E1D8")!)
        XCTAssertEqual(codegraff.colors.textFaint, HexColor("#9E948A")!)
        XCTAssertNotEqual(codegraff.colors.textFaint, codegraff.colors.textMuted)
        XCTAssertEqual(codegraff.colors.textMuted, HexColor("#B4A99F")!)
        XCTAssertEqual(codegraff.accent.primary, HexColor("#ED8723")!)
        XCTAssertEqual(codegraff.accent.chip, HexColor("#F5D8BF")!)
        XCTAssertEqual(codegraff.accent.caret, HexColor("#F78B2C")!)
        XCTAssertNotEqual(codegraff.accent.caret, codegraff.accent.primary)
        XCTAssertEqual(codegraff.colors.danger, HexColor("#b98086")!)
        XCTAssertEqual(codegraff.colors.success, HexColor("#8ec3c5")!)
        let darkPal = ThemePalette(codegraff)
        let darkWash = codegraff.colors.raised.overlaid(with: codegraff.accent.primary.withAlpha(31.0 / 255.0))
        XCTAssertEqual(darkPal.inlineCodeText, codegraff.accent.chip!.color)
        XCTAssertEqual(darkPal.inlineCodeWash, darkWash.color)
        XCTAssertNotEqual(darkPal.inlineCodeText, codegraff.colors.text.color)
        XCTAssertNotEqual(darkPal.inlineCodeWash, codegraff.colors.raised.color)
        XCTAssertNotEqual(darkPal.inlineCodeWash, codegraff.accent.wash.color)
        XCTAssertGreaterThanOrEqual(
            Theme.contrastRatio(UIColor(darkPal.inlineCodeText), UIColor(darkPal.inlineCodeWash)),
            9.0)
        XCTAssertEqual(ThemeStore.defaultDark, "codegraff-dark")
    }

    func testSavedGraffMoonAliasesToCodegraffDark() {
        let defaults = freshDefaults()
        defaults.set("dark", forKey: "theme.mode")
        defaults.set("graff-moon", forKey: "theme.dark")
        let store = ThemeStore(defaults: defaults)
        XCTAssertEqual(store.active.id, "codegraff-dark")
        XCTAssertEqual(store.selectedId(for: .dark), "codegraff-dark")
        XCTAssertEqual(ThemeStore.canonicalId("graff-moon"), "codegraff-dark")

        store.applyDesktop(DesktopAppearance(mode: "dark", light: "codegraff-light", dark: "graff-moon"))
        XCTAssertEqual(store.active.id, "codegraff-dark")
        XCTAssertEqual(store.selectedId(for: .dark), "codegraff-dark")
    }

    func testPinnedModesResolveTheirVariantAndPersist() {
        let defaults = freshDefaults()
        let store = ThemeStore(defaults: defaults)
        store.setMode(.light)
        XCTAssertEqual(store.active.id, "codegraff-light")
        XCTAssertEqual(store.preferredScheme, .light)

        store.select(ThemeCatalog.builtin.variant("nord")!)
        XCTAssertEqual(store.mode, .dark, "picking a dark theme while pinned light shows it")
        XCTAssertEqual(store.active.id, "nord")

        let reopened = ThemeStore(defaults: defaults)
        XCTAssertEqual(reopened.mode, .dark)
        XCTAssertEqual(reopened.active.id, "nord")
        XCTAssertEqual(reopened.selectedId(for: .light), "codegraff-light")
    }

    /// A `preferences/appearance` row as the edge broadcasts it after the
    /// desktop's `setAppearance` (crates/doc/src/registry/appearance.rs).
    private func desktopRow(seq: UInt64, mode: String, light: String, dark: String, ms: Int64) throws -> RegistryRow {
        let clock = encodeHlc(ms: ms, counter: 0, device: "desktop")
        let json = """
        {"kind":"preferences","id":"appearance","seq":\(seq),"deleted":false,
         "fields":{"mode":"\(mode)","light":"\(light)","dark":"\(dark)"},
         "clocks":{"mode":"\(clock)","light":"\(clock)","dark":"\(clock)"}}
        """
        return try JSONDecoder().decode(RegistryRow.self, from: Data(json.utf8))
    }

    func testPhoneFollowsTheDesktopThroughTheRegistry() throws {
        let doc = RegistryDoc(deviceId: "ios-test")
        let store = ThemeStore(defaults: freshDefaults())
        store.applyDesktop(doc.desktopAppearance)
        XCTAssertNil(store.desktop)
        XCTAssertEqual(store.active.id, "codegraff-dark", "no desktop yet: the phone's defaults")

        doc.applyState(seq: 1, full: true, gcFloor: 0,
                       rows: [try desktopRow(seq: 1, mode: "dark", light: "github-light", dark: "nord", ms: 1000)])
        store.applyDesktop(doc.desktopAppearance)
        XCTAssertTrue(store.isMatchingDesktop)
        XCTAssertEqual(store.mode, .dark)
        XCTAssertEqual(store.active.id, "nord")

        // The desktop switches theme; the phone follows on the next rows frame.
        _ = doc.applyRows(seq: 2, rows: [try desktopRow(seq: 2, mode: "light", light: "github-light", dark: "nord", ms: 2000)])
        store.applyDesktop(doc.desktopAppearance)
        XCTAssertEqual(store.active.id, "github-light")
        XCTAssertEqual(store.preferredScheme, .light)
    }

    func testALocalChoiceStopsMatchingUntilMatchingIsTurnedBackOn() {
        let defaults = freshDefaults()
        let store = ThemeStore(defaults: defaults)
        store.applyDesktop(DesktopAppearance(mode: "dark", light: "github-light", dark: "nord"))
        XCTAssertEqual(store.active.id, "nord")

        store.select(ThemeCatalog.builtin.variant("dracula")!)
        XCTAssertFalse(store.followDesktop)
        XCTAssertEqual(store.active.id, "dracula")
        XCTAssertEqual(store.selectedId(for: .light), "github-light",
                       "detaching keeps the desktop's other choices instead of jumping")

        store.applyDesktop(DesktopAppearance(mode: "dark", light: "github-light", dark: "tokyo-night"))
        XCTAssertEqual(store.active.id, "dracula", "the phone's own choice sticks")
        XCTAssertFalse(ThemeStore(defaults: defaults).followDesktop, "and survives a relaunch")

        store.setFollowDesktop(true)
        XCTAssertEqual(store.active.id, "tokyo-night")
    }

    func testADesktopOnlyThemeFallsBackLikeTheDesktop() {
        let store = ThemeStore(defaults: freshDefaults())
        // An imported VS Code theme exists only on that desktop.
        store.applyDesktop(DesktopAppearance(mode: "dark", light: "codegraff-light", dark: "my-imported-theme"))
        XCTAssertEqual(store.active.id, "harnesser-dark")
    }

    func testUnknownOrMismatchedIdsFallBackLikeTheDesktop() {
        let defaults = freshDefaults()
        defaults.set("dark", forKey: "theme.mode")
        defaults.set("not-a-theme", forKey: "theme.dark")
        XCTAssertEqual(ThemeStore(defaults: defaults).active.id, "harnesser-dark")

        defaults.set("github-light", forKey: "theme.dark")
        XCTAssertEqual(ThemeStore(defaults: defaults).active.id, "harnesser-dark",
                       "a light variant can't fill the dark slot")
    }
}
