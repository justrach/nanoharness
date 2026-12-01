//! Tests' way to a settings control below the fold: scroll the page, as a
//! person would, until the text is on screen. Settings › Appearance opens on
//! Typography, so its theme rows start lower than one window.
const ui = @import("nanoui").ui;

/// Scrolls the settings page until `text` is drawn inside the window; leaves
/// it where it is when it already is, or when the page has no such text.
pub fn reveal(t: *ui.Tester, text: []const u8) void {
    var step: usize = 0;
    while (step < 40) : (step += 1) {
        const r = t.findText(text) orelse return;
        if (r.y >= 48 and r.y + r.h <= t.size.h - 16) return;
        t.scroll(t.size.w * 0.65, t.size.h * 0.5, if (r.y < 48) 160 else -160);
        t.settle(0.1);
    }
}
