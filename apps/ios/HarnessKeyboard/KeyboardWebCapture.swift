import Foundation
import WebKit

/// In-keyboard audio capture helper for iOS 26+ using WKWebView `getUserMedia`
/// + WebAudio 16 kHz mono PCM -> WAV inside the App Group temporary directory.
/// Avoids opening the containing app when WebKit grants mic capture inside the extension.
@MainActor
final class KeyboardWebCapture: NSObject, WKScriptMessageHandler {
    enum CaptureError: Error, LocalizedError {
        case alreadyRecording
        case captureUnavailable(String)
        case invalidAudioData

        var errorDescription: String? {
            switch self {
            case .alreadyRecording: "Dictation capture is already running."
            case .captureUnavailable(let msg): msg
            case .invalidAudioData: "Captured audio was empty."
            }
        }
    }

    var onLevel: ((Double) -> Void)?
    private var webView: WKWebView?
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var stopContinuation: CheckedContinuation<URL, Error>?
    private var isRecording = false

    func start() async throws {
        guard !isRecording else { throw CaptureError.alreadyRecording }
        let wv = ensureWebView()
        let html = Self.captureHTML
        wv.loadHTMLString(html, baseURL: URL(string: "https://localhost"))

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.startContinuation = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3.5))
                if let pending = self?.startContinuation {
                    self?.startContinuation = nil
                    pending.resume(throwing: CaptureError.captureUnavailable("In-keyboard microphone unavailable"))
                }
            }
        }
        isRecording = true
    }

    func stop() async throws -> URL {
        guard isRecording, let webView else {
            throw CaptureError.invalidAudioData
        }
        isRecording = false
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            self.stopContinuation = cont
            webView.evaluateJavaScript("window.__stopCapture && window.__stopCapture();", completionHandler: nil)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                if let pending = self?.stopContinuation {
                    self?.stopContinuation = nil
                    pending.resume(throwing: CaptureError.invalidAudioData)
                }
            }
        }
    }

    func cancel() {
        isRecording = false
        if let pending = startContinuation {
            startContinuation = nil
            pending.resume(throwing: CancellationError())
        }
        if let pending = stopContinuation {
            stopContinuation = nil
            pending.resume(throwing: CancellationError())
        }
        webView?.evaluateJavaScript("window.__cancelCapture && window.__cancelCapture();", completionHandler: nil)
    }

    private func ensureWebView() -> WKWebView {
        if let webView { return webView }
        let controller = WKUserContentController()
        controller.add(self, name: "cgAudio")
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        wv.isHidden = true
        self.webView = wv
        return wv
    }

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
        guard let body, let event = body["event"] as? String else { return }
        switch event {
        case "ready":
            webView?.evaluateJavaScript("window.__startCapture && window.__startCapture();", completionHandler: nil)
        case "started":
            if let cont = startContinuation {
                startContinuation = nil
                cont.resume()
            }
        case "level":
            if let v = body["value"] as? Double {
                onLevel?(max(0, min(1, v)))
            }
        case "error":
            let msg = (body["message"] as? String) ?? "Microphone denied"
            isRecording = false
            if let cont = startContinuation {
                startContinuation = nil
                cont.resume(throwing: CaptureError.captureUnavailable(msg))
            }
            if let cont = stopContinuation {
                stopContinuation = nil
                cont.resume(throwing: CaptureError.captureUnavailable(msg))
            }
        case "wav":
            guard let b64 = body["data"] as? String,
                  let data = Data(base64Encoded: b64),
                  data.count > 44 else {
                if let cont = stopContinuation {
                    stopContinuation = nil
                    cont.resume(throwing: CaptureError.invalidAudioData)
                }
                return
            }
            let outURL = KeyboardAppGroup.tempAudioDirectory
                .appendingPathComponent("take-\(UUID().uuidString.lowercased()).wav")
            do {
                try data.write(to: outURL, options: .atomic)
                if let cont = stopContinuation {
                    stopContinuation = nil
                    cont.resume(returning: outURL)
                }
            } catch {
                if let cont = stopContinuation {
                    stopContinuation = nil
                    cont.resume(throwing: error)
                }
            }
        default:
            break
        }
    }

    private static let captureHTML = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head><body><script>
    (function() {
      const post = (obj) => { try { window.webkit.messageHandlers.cgAudio.postMessage(obj); } catch(_) {} };
      let stream = null, ctx = null, proc = null, src = null, chunks = [], inRate = 16000;
      window.__startCapture = async function() {
        try {
          if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
            post({ event: "error", message: "getUserMedia unavailable" });
            return;
          }
          stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true } });
          const AC = window.AudioContext || window.webkitAudioContext;
          ctx = new AC({ sampleRate: 16000 });
          if (ctx.state === "suspended") await ctx.resume();
          inRate = ctx.sampleRate || 16000;
          src = ctx.createMediaStreamSource(stream);
          proc = ctx.createScriptProcessor(2048, 1, 1);
          chunks = [];
          proc.onaudioprocess = function(e) {
            const buf = e.inputBuffer.getChannelData(0);
            chunks.push(new Float32Array(buf));
            let sum = 0;
            for (let i = 0; i < buf.length; i++) sum += buf[i] * buf[i];
            const rms = Math.sqrt(sum / Math.max(1, buf.length));
            const norm = Math.max(0, Math.min(1, (20 * Math.log10(Math.max(rms, 1e-6)) + 50) / 40));
            post({ event: "level", value: norm });
          };
          src.connect(proc);
          proc.connect(ctx.destination);
          post({ event: "started" });
        } catch (err) {
          post({ event: "error", message: String(err && err.message ? err.message : err) });
        }
      };
      function cleanup() {
        try { if (proc) proc.disconnect(); } catch(_) {}
        try { if (src) src.disconnect(); } catch(_) {}
        try { if (ctx) ctx.close(); } catch(_) {}
        try { if (stream) stream.getTracks().forEach(t => t.stop()); } catch(_) {}
        proc = null; src = null; ctx = null; stream = null;
      }
      window.__cancelCapture = function() { chunks = []; cleanup(); };
      window.__stopCapture = function() {
        const list = chunks; chunks = []; cleanup();
        let total = 0;
        for (const c of list) total += c.length;
        const merged = new Float32Array(total);
        let off = 0;
        for (const c of list) { merged.set(c, off); off += c.length; }
        const out = resampleTo16k(merged, inRate);
        const wav = encodeWav16(out, 16000);
        let bin = "";
        const bytes = new Uint8Array(wav);
        for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
        post({ event: "wav", data: btoa(bin) });
      };
      function resampleTo16k(samples, srcRate) {
        if (!samples.length || Math.abs(srcRate - 16000) < 1) return samples;
        const ratio = srcRate / 16000;
        const outLen = Math.max(1, Math.floor(samples.length / ratio));
        const res = new Float32Array(outLen);
        for (let i = 0; i < outLen; i++) {
          const p = i * ratio;
          const idx = Math.floor(p);
          const f = p - idx;
          const a = samples[Math.min(idx, samples.length - 1)];
          const b = samples[Math.min(idx + 1, samples.length - 1)];
          res[i] = a + (b - a) * f;
        }
        return res;
      }
      function encodeWav16(samples, rate) {
        const ab = new ArrayBuffer(44 + samples.length * 2);
        const v = new DataView(ab);
        const w = (o, s) => { for (let i = 0; i < s.length; i++) v.setUint8(o + i, s.charCodeAt(i)); };
        w(0, "RIFF"); v.setUint32(4, 36 + samples.length * 2, true);
        w(8, "WAVE"); w(12, "fmt "); v.setUint32(16, 16, true);
        v.setUint16(20, 1, true); v.setUint16(22, 1, true);
        v.setUint32(24, rate, true); v.setUint32(28, rate * 2, true);
        v.setUint16(32, 2, true); v.setUint16(34, 16, true);
        w(36, "data"); v.setUint32(40, samples.length * 2, true);
        let p = 44;
        for (let i = 0; i < samples.length; i++, p += 2) {
          const s = Math.max(-1, Math.min(1, samples[i]));
          v.setInt16(p, s < 0 ? s * 0x8000 : s * 0x7FFF, true);
        }
        return ab;
      }
      post({ event: "ready" });
    })();
    </script></body></html>
    """
}
