// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import Foundation
import UIKit
import WebKit

/// In-keyboard microphone capture backed by a tiny, preloaded `WKWebView` attached to the
/// keyboard's host view (`alpha = 0.02`, `2x2`), granting WebKit media-capture permission via
/// `WKUIDelegate` and streaming 16-bit signed PCM chunks as they arrive.
@MainActor
final class KeyboardWebCapture: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    struct Capability: Equatable, Sendable {
        let hasGetUserMedia: Bool
        let hasAudioContext: Bool
    }

    enum Event: Sendable {
        case loaded
        case capability(Capability)
        case started(sampleRate: Double, bufferFrames: Double, device: String)
        case samples(Data, peak: Float)
        case stopped
        case failed(String)
        case processTerminated
    }

    var onEvent: ((Event) -> Void)?

    private let webView: WKWebView
    private var isLoaded = false
    private var startWhenLoaded = false
    private var voiceIsolation = true
    private var capturing = false
    private var stopWaiters: [() -> Void] = []
    private(set) var isTornDown = false
    private(set) var capability: Capability?

    init(host: UIView) {
        let controller = WKUserContentController()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: configuration)
        super.init()

        controller.add(WeakScriptMessageHandler(self), name: "cgAudio")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isUserInteractionEnabled = false
        webView.isAccessibilityElement = false
        webView.alpha = 0.02
        host.addSubview(webView)
        webView.loadHTMLString(Self.captureHTML, baseURL: URL(string: "https://keyboard.codegraff.local/"))
    }

    func attach(to host: UIView) {
        guard !isTornDown else { return }
        if webView.superview !== host {
            host.addSubview(webView)
        }
    }

    func detach() {
        startWhenLoaded = false
        webView.removeFromSuperview()
    }

    func start(voiceIsolation: Bool = true) {
        guard !isTornDown else { return }
        capturing = true
        self.voiceIsolation = voiceIsolation
        guard isLoaded else {
            startWhenLoaded = true
            return
        }
        webView.evaluateJavaScript("window.cgStart && window.cgStart(\(voiceIsolation ? "true" : "false"));", completionHandler: nil)
    }

    func stop(discardPendingBuffer: Bool = false) {
        startWhenLoaded = false
        guard !isTornDown else {
            didStop()
            return
        }
        webView.evaluateJavaScript("window.cgStop && window.cgStop(\(discardPendingBuffer ? "true" : "false"));", completionHandler: nil)
    }

    /// Waits for `cgStop` to flush and release the mic (or tears down after 350 ms if WebKit stalls).
    func afterStopped(_ completion: @escaping () -> Void) {
        guard capturing else {
            completion()
            return
        }
        stopWaiters.append(completion)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, !self.stopWaiters.isEmpty else { return }
            self.tearDown()
        }
    }

    func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        startWhenLoaded = false
        webView.evaluateJavaScript("window.cgStop && window.cgStop(true);", completionHandler: nil)
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "cgAudio")
        webView.removeFromSuperview()
        didStop()
        onEvent = nil
    }

    private func didStop() {
        capturing = false
        let waiters = stopWaiters
        stopWaiters.removeAll()
        waiters.forEach { $0() }
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isTornDown else { return }
        isLoaded = true
        onEvent?(.loaded)
        if startWhenLoaded {
            startWhenLoaded = false
            start(voiceIsolation: voiceIsolation)
        }
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isLoaded = false
        didStop()
        onEvent?(.processTerminated)
    }

    // MARK: - WKScriptMessageHandler

    nonisolated func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        let body = message.body as? [String: Any]
        Task { @MainActor [weak self] in
            self?.handleMessage(body)
        }
    }

    private func handleMessage(_ body: [String: Any]?) {
        guard !isTornDown, let body, let type = body["type"] as? String else { return }
        switch type {
        case "capability":
            let cap = Capability(
                hasGetUserMedia: (body["mic"] as? Bool) ?? false,
                hasAudioContext: (body["audio"] as? Bool) ?? false
            )
            capability = cap
            onEvent?(.capability(cap))
        case "started":
            let rate = (body["rate"] as? Double) ?? 16_000
            let frames = (body["frames"] as? Double) ?? 1024
            let device = (body["device"] as? String) ?? "Microphone"
            onEvent?(.started(sampleRate: rate, bufferFrames: frames, device: device))
        case "pcm":
            guard let encoded = body["data"] as? String,
                  let data = Data(base64Encoded: encoded) else { return }
            let peak = Float((body["peak"] as? Double) ?? 0)
            onEvent?(.samples(data, peak: peak))
        case "stopped":
            didStop()
            onEvent?(.stopped)
        case "error":
            let message = (body["message"] as? String) ?? "Microphone access denied."
            didStop()
            onEvent?(.failed(message))
        default:
            break
        }
    }

    // MARK: - Embedded Capture Page

    private static let captureHTML = """
    <!doctype html>
    <html>
    <head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>
    <body>
    <script>
    (function() {
      let ctx = null, stream = null, source = null, node = null;
      let running = false, generation = 0, revive = null;
      let flushed = null, stopping = null, mutedAt = 0;

      const post = (m) => {
        try { window.webkit.messageHandlers.cgAudio.postMessage(m); } catch (_) {}
      };

      post({
        type: "capability",
        mic: !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia),
        audio: typeof (window.AudioContext || window.webkitAudioContext) !== "undefined"
      });

      const release = (s, c) => {
        if (s) { try { s.getTracks().forEach((t) => t.stop()); } catch (_) {} }
        if (c) { try { c.close().catch(() => {}); } catch (_) {} }
      };

      function currentTrack() {
        return stream && stream.getAudioTracks ? stream.getAudioTracks()[0] : null;
      }

      function listenTrack(t) {
        if (!t) return;
        t.onmute = () => { if (t === currentTrack()) mutedAt = Date.now(); };
      }

      function heal() {
        if (!running || !ctx) return;
        if (ctx.state === "suspended") {
          ctx.resume().catch(() => {});
        }
      }

      window.cgStart = async function(voiceIsolation) {
        while (stopping) await stopping;
        if (running) return;
        running = true;
        const startGen = ++generation;
        const stale = () => startGen !== generation;

        if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
          running = false;
          post({ type: "error", message: "In-keyboard microphone API is unavailable (check Lockdown Mode)." });
          return;
        }

        const audioConstraints = voiceIsolation
          ? { channelCount: 1, echoCancellation: true, noiseSuppression: true, autoGainControl: false }
          : { channelCount: 1, echoCancellation: false, noiseSuppression: false, autoGainControl: false };

        let s = null, c = null;
        try {
          s = await navigator.mediaDevices.getUserMedia({ audio: audioConstraints });
          if (stale()) return release(s, null);

          const AC = window.AudioContext || window.webkitAudioContext;
          try { c = new AC({ sampleRate: 16000 }); } catch (_) { c = new AC(); }
          if (c.state === "suspended") await c.resume();
          if (stale()) return release(s, c);

          stream = s;
          ctx = c;
          mutedAt = Date.now();
          listenTrack(currentTrack());

          source = ctx.createMediaStreamSource(stream);
          const bufferFrames = ctx.sampleRate <= 24000 ? 1024 : 4096;
          node = ctx.createScriptProcessor(bufferFrames, 1, 1);
          node.onaudioprocess = (event) => {
            if (!running && !flushed) return;
            const input = event.inputBuffer.getChannelData(0);
            const pcm = new Int16Array(input.length);
            let peak = 0;
            for (let i = 0; i < input.length; i++) {
              const sample = Math.max(-1, Math.min(1, input[i]));
              const absSample = sample < 0 ? -sample : sample;
              if (absSample > peak) peak = absSample;
              pcm[i] = sample < 0 ? (sample * 0x8000) : (sample * 0x7fff);
            }
            const bytes = new Uint8Array(pcm.buffer);
            let binary = "";
            for (let i = 0; i < bytes.length; i += 0x8000) {
              binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
            }
            post({ type: "pcm", data: btoa(binary), peak: peak });
            if (flushed) flushed();
          };

          source.connect(node);
          node.connect(ctx.destination);
          revive = setInterval(heal, 250);

          const track = currentTrack();
          post({
            type: "started",
            rate: ctx.sampleRate || 16000,
            frames: bufferFrames,
            device: (track && track.label) || "Microphone"
          });
        } catch (error) {
          if (stale()) return release(s, c);
          running = false;
          if (s !== stream) release(s, c);
          const name = (error && error.name) ? error.name : "";
          const msg = (error && error.message) ? error.message : String(error || "Microphone unavailable");
          post({ type: "error", message: name ? (name + ": " + msg) : msg });
        }
      };

      window.cgStop = async function(discardBuffer) {
        generation++;
        const wasRunning = running;
        running = false;
        if (revive) { clearInterval(revive); revive = null; }
        if (flushed) flushed();

        let done = () => {};
        if (wasRunning) {
          stopping = new Promise((resolve) => { done = resolve; });
        }

        if (!discardBuffer && wasRunning && node && ctx && ctx.state === "running") {
          await new Promise((resolve) => {
            const timer = setTimeout(() => { if (flushed) flushed(); }, 250);
            flushed = () => {
              clearTimeout(timer);
              flushed = null;
              resolve();
            };
          });
        }

        try { if (node) node.disconnect(); if (source) source.disconnect(); } catch (_) {}
        release(stream, ctx);
        ctx = null;
        stream = null;
        source = null;
        node = null;
        post({ type: "stopped" });
        if (wasRunning) stopping = null;
        done();
      };
    })();
    </script>
    </body>
    </html>
    """
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
