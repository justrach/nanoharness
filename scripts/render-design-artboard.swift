#!/usr/bin/env swift
// Offline, non-activating WebKit capture. Usage: swift scripts/render-design-artboard.swift [fixture.html]
import AppKit
import WebKit
import Foundation

final class Navigation: NSObject, WKNavigationDelegate {
    var finished = false
    var failure: String?
    var blocked = 0
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failure = error.localizedDescription }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failure = error.localizedDescription }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.request.url?.absoluteString == "about:blank" { decisionHandler(.allow) }
        else { blocked += 1; decisionHandler(.cancel) }
    }
}
func awaitResult(_ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(15)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    return condition()
}
func fail(_ message: String) -> Never { fputs("error: \(message)\n", stderr); exit(1) }
let arguments = CommandLine.arguments
// Check the wide, initial Field Atlas screen in a packaged Nano capture. Ignore
// the toolbar and sidebar: chrome by itself is not a successful page render.
if arguments.count == 3, arguments[1] == "--verify-app-snapshot" {
    let url = URL(fileURLWithPath: arguments[2])
    guard let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data),
          rep.pixelsWide >= 800, rep.pixelsHigh >= 400 else { fail("invalid desktop snapshot") }
    var clay = 0, moss = 0
    for y in stride(from: rep.pixelsHigh / 5, to: rep.pixelsHigh * 4 / 5, by: 8) {
        for x in stride(from: rep.pixelsWide / 3, to: rep.pixelsWide * 19 / 20, by: 8) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
            if r > 0.55 && r > g + 0.25 && g > b + 0.07 { clay += 1 }
            if g < 0.52 && g > r + 0.055 && g > b + 0.055 { moss += 1 }
        }
    }
    guard clay >= 12 && moss >= 12 else { fail("artboard pixels missing from the packaged viewport") }
    print("Verified mounted Field Atlas in packaged screenshot (\(rep.pixelsWide) × \(rep.pixelsHigh) pixels)")
    exit(0)
}
if arguments.count > 2 { fail("usage: swift scripts/render-design-artboard.swift [fixture.html] | --verify-app-snapshot desktop.png") }
let fixture = arguments.count == 2 ? arguments[1] : "apps/nano/src/design_artboards.html"
guard let html = try? String(contentsOfFile: fixture, encoding: .utf8) else { fail("cannot read explicit local fixture: \(fixture)") }
let output = URL(fileURLWithPath: "target/design-preview", isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
// The CSP applies before any fixture content. No base URL or file read access is granted.
let policy = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'\">"
guard let head = html.range(of: "<head>", options: .caseInsensitive) else { fail("fixture needs a head element") }
let document = String(html[..<head.upperBound]) + policy + String(html[head.upperBound...])
let app = NSApplication.shared // Do not activate or create/order a window.
_ = app
for (label, width) in [("laptop", 1120), ("phone", 390)] {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 740), configuration: config)
    let nav = Navigation()
    view.navigationDelegate = nav
    view.loadHTMLString(document, baseURL: nil)
    guard awaitResult({ nav.finished || nav.failure != nil }) else { fail("WebKit load timed out") }
    if let error = nav.failure { fail("WebKit load failed: \(error)") }
    func js(_ script: String) -> Any? {
        var done = false; var value: Any?; var failure: Error?
        view.evaluateJavaScript(script) { result, error in value = result; failure = error; done = true }
        guard awaitResult({ done }) else { fail("JavaScript timed out") }
        if let error = failure { fail("JavaScript failed: \(error)") }
        return value
    }
    func capture(_ variant: String) {
        guard let metrics = js("JSON.stringify({viewport:innerWidth,document:document.documentElement.scrollWidth,body:document.body.scrollWidth})") as? String else { fail("missing viewport metrics") }
        guard let sizes = (try? JSONSerialization.jsonObject(with: Data(metrics.utf8))) as? [String: Int],
              sizes["viewport"] == width, sizes["document"] == width, sizes["body"] == width,
              nav.blocked == 0 else { fail("unexpected viewport, overflow or attempted navigation: \(metrics)") }
        var done = false; var image: NSImage?; var error: Error?
        view.takeSnapshot(with: nil) { image = $0; error = $1; done = true }
        guard awaitResult({ done }) else { fail("snapshot timed out") }
        guard error == nil, let image, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) else { fail("snapshot failed: \(String(describing: error))") }
        guard bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else { fail("empty image") }
        let first = bitmap.colorAt(x: 0, y: 0)
        var varied = false
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 8) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 8) {
                if bitmap.colorAt(x: x, y: y) != first { varied = true; break }
            }
            if varied { break }
        }
        guard varied else { fail("WebKit snapshot is solid; no valid rendered pixels") }
        let path = output.appendingPathComponent("\(label)-\(variant).png")
        do { try png.write(to: path) } catch { fail("cannot write image: \(error)") }
        print("engine=WKWebView snapshot file=\(path.path) pixels=\(bitmap.pixelsWide)x\(bitmap.pixelsHigh) metrics=\(metrics) blockedNavigations=\(nav.blocked)")
    }
    capture("initial")
    let switched = js("""
        (() => {
          const detail = document.querySelector('label[for="detail"]');
          if (!detail || !document.querySelector('.index-screen').getClientRects().length) return false;
          detail.click();
          return document.getElementById('detail').checked &&
            document.querySelector('.detail-screen').getClientRects().length > 0 &&
            document.querySelector('.index-screen').getClientRects().length === 0;
        })()
        """) as? Bool ?? false
    guard switched else { fail("switching to Detail didn't replace the Index artboard") }
    capture("detail")
}
