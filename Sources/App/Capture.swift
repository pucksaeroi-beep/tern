import AppKit
import WebKit
import AVFoundation

// MARK: - Snapshots

enum Snap {
    /// The visible page, or just `rect` (view points) rendered `width` pixels wide — a sharp zoom, not an upscaled crop.
    static func visible(_ wv: WKWebView, fresh: Bool = true, rect: CGRect? = nil, width: CGFloat? = nil, done: @escaping (CGImage?) -> Void) {
        let c = WKSnapshotConfiguration()
        c.afterScreenUpdates = fresh
        if let r = rect { c.rect = r }
        if let w = width { c.snapshotWidth = NSNumber(value: Double(w)) }
        wv.takeSnapshot(with: c) { img, _ in done(img?.cg) }
    }

    /// Scrolls through the page and stitches the screens into one tall image (sticky headers are hidden after the first screen).
    static func fullPage(_ t: Tab, maxPoints: CGFloat = 24000, done: @escaping (CGImage?) -> Void) {
        let wv = t.ensureWebView()
        t.js("prepareCapture") { _ in t.js("pageMetrics") { r in
            guard case .success(let v) = r, let m = v as? [String: Any], let H0 = m["height"] as? Double, let V = m["view"] as? Double, V > 0 else { return done(nil) }
            let y0 = m["y"] as? Double ?? 0
            let H = min(H0, Double(maxPoints))
            var ys: [Double] = []
            var y = 0.0
            while y + V < H { ys.append(y); y += V }
            ys.append(max(0, H - V))
            var ctx: CGContext?
            var scale: CGFloat = 2
            func finish() {
                wv.evaluateJavaScript("window.__tern.hideFixed(false); scrollTo(0, \(y0))", in: nil, in: Web.shared.world) { _ in }
                done(ctx?.makeImage())
            }
            func shot(_ k: Int) {
                if k >= ys.count { return finish() }
                wv.evaluateJavaScript("scrollTo(0, \(ys[k])); \(k == 1 ? "window.__tern.hideFixed(true);" : "") scrollY", in: nil, in: Web.shared.world) { res in
                    let actual = (try? res.get() as? Double) ?? ys[k]
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        visible(wv) { img in
                            guard let img = img else { return finish() }
                            if ctx == nil {
                                scale = CGFloat(img.width) / CGFloat(wv.bounds.width)
                                if CGFloat(H) * scale > 32000 { scale = 32000 / CGFloat(H) }
                                ctx = CGContext(data: nil, width: Int(wv.bounds.width * scale), height: Int(CGFloat(H) * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                                ctx?.interpolationQuality = .high
                            }
                            guard let c = ctx else { return finish() }
                            let w = CGFloat(c.width), hImg = w * CGFloat(img.height) / CGFloat(img.width)
                            let top = CGFloat(actual) * scale
                            c.draw(img, in: CGRect(x: 0, y: CGFloat(c.height) - top - hImg, width: w, height: hImg))
                            shot(k + 1)
                        }
                    }
                }
            }
            shot(0)
        } }
    }

    static func scaled(_ img: CGImage, maxWidth: Int) -> CGImage {
        guard img.width > maxWidth else { return img }
        let w = maxWidth, h = Int(Double(img.height) * Double(maxWidth) / Double(img.width))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage() ?? img
    }

    static func jpeg(_ img: CGImage, quality: Double = 0.6) -> Data? {
        NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
    static func png(_ img: CGImage) -> Data? { NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) }
}

func stamp() -> String {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    return f.string(from: Date())
}

// MARK: - Recording

protocol Recording: AnyObject {
    var started: Date { get }
    var tab: Tab? { get }
    func stop(_ done: @escaping (URL?, Error?) -> Void)
}

/// Records one tab to H.264 video from WebKit snapshots (no Screen Recording permission needed; no sound).
/// With `scroll`, it scrolls the page from top to bottom at a steady speed and stops by itself.
final class TabRecorder: Recording {
    let started = Date()
    weak var tab: Tab?
    let out: URL
    let fps: Int
    let scroll: Bool
    var onAutoStop: ((URL?, Error?) -> Void)?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var size = CGSize.zero
    private var timer: Timer?
    private var busy = false
    private var stopped = false
    private var lastTime = CMTime.invalid
    private var frame = 0
    // scroll plan
    private var maxY = 0.0, step = 0.0, hold = 0

    init(tab: Tab, out: URL, fps: Int, scroll: Bool) {
        self.tab = tab; self.out = out; self.fps = max(10, min(60, fps)); self.scroll = scroll
    }

    func start(_ ready: @escaping (Error?) -> Void) {
        guard let t = tab, let wv = t.webView else { return ready(NSError(domain: "tern", code: 1, userInfo: [NSLocalizedDescriptionKey: "No page to record"])) }
        t.recording = true
        Snap.visible(wv) { [weak self] img in
            guard let self = self, let img = img else { return ready(NSError(domain: "tern", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not capture the page"])) }
            var w = img.width, h = img.height
            if w > 2560 { h = h * 2560 / w; w = 2560 }
            self.size = CGSize(width: w & ~1, height: h & ~1)
            do { try self.makeWriter() } catch { return ready(error) }
            if self.scroll {
                t.js("pageMetrics") { r in
                    let m = (try? r.get()) as? [String: Any] ?? [:]
                    self.maxY = max(0, (m["height"] as? Double ?? 0) - (m["view"] as? Double ?? 0))
                    self.step = 420.0 / Double(self.fps)        // ~420 pt per second
                    self.hold = self.fps                        // 1 s still at top and bottom
                    wv.evaluateJavaScript("scrollTo(0,0)", in: nil, in: Web.shared.world) { _ in self.scrollFrame(); ready(nil) }
                }
            } else {
                self.timer = Timer.scheduledTimer(withTimeInterval: 1.0 / Double(self.fps), repeats: true) { [weak self] _ in self?.liveFrame() }
                self.liveFrame()
                ready(nil)
            }
        }
    }

    private func makeWriter() throws {
        try? FileManager.default.removeItem(at: out)
        let w = try AVAssetWriter(outputURL: out, fileType: .mp4)
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                                       AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(size.width * size.height * 4), AVVideoExpectedSourceFrameRateKey: fps, AVVideoMaxKeyFrameIntervalKey: fps * 2]]
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        i.expectsMediaDataInRealTime = !scroll
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                                                                    kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)])
        w.add(i)
        guard w.startWriting() else { throw w.error ?? NSError(domain: "tern", code: 3) }
        w.startSession(atSourceTime: .zero)
        writer = w; input = i; adaptor = a
    }

    private func append(_ img: CGImage, at t: CMTime) {
        guard let a = adaptor, let i = input, i.isReadyForMoreMediaData, let pool = a.pixelBufferPool else { return }
        if lastTime.isValid && t <= lastTime { return }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let buf = pb else { return }
        CVPixelBufferLockBaseAddress(buf, [])
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buf), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buf),
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(origin: .zero, size: size))
            let s = min(size.width / CGFloat(img.width), size.height / CGFloat(img.height))
            let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }
        CVPixelBufferUnlockBaseAddress(buf, [])
        if a.append(buf, withPresentationTime: t) { lastTime = t }
    }

    private func liveFrame() {
        guard !busy, !stopped, let wv = tab?.webView else { return }
        busy = true
        Snap.visible(wv, fresh: false) { [weak self] img in
            guard let self = self else { return }
            self.busy = false
            guard !self.stopped, let img = img else { return }
            self.append(img, at: CMTime(seconds: Date().timeIntervalSince(self.started), preferredTimescale: 600))
        }
    }

    private func scrollFrame() {
        guard !stopped, let wv = tab?.webView else { return }
        let moving = frame - hold
        let y = min(maxY, max(0, Double(moving) * step))
        let movingFrames = Int((maxY / max(step, 1)).rounded(.up))
        if frame >= hold + movingFrames + hold || frame > fps * 180 {   // 1 s still at the end; 3 min cap
            return stop { [weak self] u, e in self?.onAutoStop?(u, e) }
        }
        wv.evaluateJavaScript("scrollTo(0, \(y))", in: nil, in: Web.shared.world) { [weak self] _ in
            guard let self = self else { return }
            Snap.visible(wv) { img in
                guard !self.stopped else { return }
                if let img = img {
                    var tries = 0
                    while !(self.input?.isReadyForMoreMediaData ?? true) && tries < 50 { Thread.sleep(forTimeInterval: 0.005); tries += 1 }
                    self.append(img, at: CMTime(value: CMTimeValue(self.frame), timescale: CMTimeScale(self.fps)))
                }
                self.frame += 1
                self.scrollFrame()
            }
        }
    }

    func stop(_ done: @escaping (URL?, Error?) -> Void) {
        if stopped { return }
        stopped = true
        timer?.invalidate()
        tab?.recording = false
        guard let w = writer, let i = input else { return done(nil, nil) }
        if !lastTime.isValid { w.cancelWriting(); return done(nil, NSError(domain: "tern", code: 4, userInfo: [NSLocalizedDescriptionKey: "Nothing was recorded"])) }
        i.markAsFinished()
        w.endSession(atSourceTime: CMTimeAdd(lastTime, CMTime(value: 1, timescale: CMTimeScale(fps))))
        w.finishWriting { [out] in DispatchQueue.main.async { done(w.status == .completed ? out : nil, w.error) } }
    }
}

/// Records the whole screen (or an area you pick) with macOS `screencapture -v`. Needs Screen Recording permission once.
final class ScreenRecorder: Recording {
    let started = Date()
    var tab: Tab? { nil }
    let out: URL
    private let proc = Process()
    private let input = Pipe()
    private var finished: ((URL?, Error?) -> Void)?
    var onExit: ((URL?, Error?) -> Void)?

    init(out: URL, area: Bool, clicks: Bool, mic: Bool) {
        self.out = out
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        var args = ["-v", "-x", "-C"]
        if clicks { args.append("-k") }
        if mic { args.append("-g") }
        if area { args = ["-i", "-v", "-Jvideo", "-x"] + (mic ? ["-g"] : []) }
        proc.arguments = args + [out.path]
        proc.standardInput = input
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
    }

    func start() throws {
        proc.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let ok = FileManager.default.fileExists(atPath: self.out.path)
                let err: Error? = ok ? nil : NSError(domain: "tern", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: Date().timeIntervalSince(self.started) < 3
                    ? "macOS did not allow screen recording. Turn on Tern in System Settings → Privacy & Security → Screen & System Audio Recording, then try again."
                    : "The recording was cancelled."])
                if let f = self.finished { self.finished = nil; f(ok ? self.out : nil, err) } else { self.onExit?(ok ? self.out : nil, err) }
            }
        }
        try proc.run()
    }

    func stop(_ done: @escaping (URL?, Error?) -> Void) {
        guard proc.isRunning else { return done(FileManager.default.fileExists(atPath: out.path) ? out : nil, nil) }
        finished = done
        input.fileHandleForWriting.write(Data("q\n".utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in if let p = self?.proc, p.isRunning { p.interrupt() } }
    }
}

// MARK: - Markdown export

enum Markdown {
    static func of(_ t: Tab, full: Bool, lean: Bool = false, done: @escaping (Result<String, Error>) -> Void) {
        t.whenLoaded(timeout: 15) { _ in
            t.js("markdown", ["full": full, "lean": lean], vendor: true) { r in
                switch r {
                case .failure(let e): done(.failure(e))
                case .success(let v):
                    let m = v as? [String: Any] ?? [:]
                    let md = m["markdown"] as? String ?? ""
                    let title = (m["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? t.displayTitle
                    let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]
                    var head = "---\ntitle: \"\(title.replacingOccurrences(of: "\"", with: "'"))\"\nsource: \(t.url?.absoluteString ?? "")\nsaved: \(f.string(from: Date()))\n"
                    if let by = m["byline"] as? String, !by.isEmpty { head += "author: \"\(by.replacingOccurrences(of: "\"", with: "'"))\"\n" }
                    done(.success(head + "---\n\n" + md + "\n"))
                }
            }
        }
    }

    static func fileName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t")
        let s = title.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String((s.isEmpty ? "Page" : s).prefix(90)) + ".md"
    }
}

// MARK: - Window actions

extension BrowserWindowController {
    @objc func showCaptureMenu(_ b: NSButton) {
        if recording != nil { return stopRecording() }
        let m = NSMenu()
        func add(_ t: String, _ s: Selector, _ img: String, _ key: String) {
            let i = m.addItem(withTitle: t, action: s, keyEquivalent: ""); i.target = self; i.image = sym(img, 13); i.toolTip = key
        }
        m.addItem(withTitle: "Screenshot", action: nil, keyEquivalent: "").isEnabled = false
        add("Visible Area", #selector(screenshotVisible), "camera.viewfinder", "⌥⌘4")
        add("Full Page (scrolling capture)", #selector(screenshotFullPage), "arrow.up.and.down.text.horizontal", "⌥⌘5")
        m.addItem(.separator())
        m.addItem(withTitle: "Video", action: nil, keyEquivalent: "").isEnabled = false
        add("Record This Tab", #selector(recordTab), "video", "⌥⌘6")
        add("Scroll Record (auto-scroll the page)", #selector(recordScroll), "arrow.down.to.line.compact", "⌥⌘7")
        add("Record Full Screen", #selector(recordScreen), "rectangle.dashed.badge.record", "⌥⌘8")
        add("Record Part of the Screen…", #selector(recordArea), "rectangle.dashed", "")
        m.addItem(.separator())
        add("Open Recordings Folder", #selector(openRecordings), "folder", "")
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }

    @objc func openRecordings() { NSWorkspace.shared.open(Store.shared.recordings) }

    private func saved(_ u: URL, _ what: String) {
        info("\(what) saved: \(u.lastPathComponent)", icon: "checkmark.circle", buttons: [("Show in Finder", { NSWorkspace.shared.activateFileViewerSelecting([u]) }), ("Open", { NSWorkspace.shared.open(u) })], autoHide: 12)
    }

    @objc func screenshotVisible() {
        guard let wv = current?.webView else { return }
        Snap.visible(wv) { [weak self] img in
            guard let self = self, let img = img, let d = Snap.png(img) else { return }
            let u = Store.shared.unique("Tern Screenshot \(stamp()).png", in: Store.shared.recordings)
            try? d.write(to: u)
            NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([NSImage(cgImage: img, size: .zero)])
            self.saved(u, "Screenshot (also copied)")
        }
    }

    @objc func screenshotFullPage() {
        guard let t = current else { return }
        info("Capturing the whole page…", icon: "arrow.up.and.down.text.horizontal", autoHide: 3)
        Snap.fullPage(t) { [weak self] img in
            guard let self = self else { return }
            guard let img = img, let d = Snap.png(img) else { return self.info("Could not capture this page.", icon: "exclamationmark.triangle") }
            let u = Store.shared.unique("Tern Full Page \(stamp()).png", in: Store.shared.recordings)
            try? d.write(to: u)
            self.saved(u, "Full-page screenshot (\(img.width)×\(img.height))")
        }
    }

    @objc func recordTab() { startTabRecording(scroll: false) }
    @objc func recordScroll() { startTabRecording(scroll: true) }

    private func startTabRecording(scroll: Bool) {
        guard recording == nil, let t = current, t.webView != nil else { return }
        let u = Store.shared.unique("Tern \(scroll ? "Scroll" : "Tab") \(stamp()).mp4", in: Store.shared.recordings)
        let r = TabRecorder(tab: t, out: u, fps: Store.shared.settings.recordFps, scroll: scroll)
        r.onAutoStop = { [weak self] url, err in self?.recordingEnded(url, err) }
        recording = r
        r.start { [weak self] e in
            guard let self = self else { return }
            if let e = e { self.recording = nil; return self.info("Could not record: \(e.localizedDescription)", icon: "exclamationmark.triangle") }
            self.startRecTimer()
            self.sidebar.reload()
        }
    }

    @objc func recordScreen() { startScreenRecording(area: false) }
    @objc func recordArea() { startScreenRecording(area: true) }

    private func startScreenRecording(area: Bool) {
        guard recording == nil else { return }
        let s = Store.shared.settings
        let u = Store.shared.unique("Tern Screen \(stamp()).mov", in: Store.shared.recordings)
        let r = ScreenRecorder(out: u, area: area, clicks: s.recordShowClicks, mic: s.recordMic)
        r.onExit = { [weak self] url, err in self?.recordingEnded(url, err) }
        do { try r.start() } catch { return info("Could not start screen recording: \(error.localizedDescription)", icon: "exclamationmark.triangle") }
        recording = r
        startRecTimer()
        if !area { info("Recording the screen. Click ■ in the toolbar (or press ⌥⌘8) to stop.", icon: "record.circle", autoHide: 5) }
    }

    private func startRecTimer() {
        recTimer?.invalidate()
        let tick = { [weak self] in
            guard let self = self, let r = self.recording else { return }
            let s = Int(Date().timeIntervalSince(r.started))
            self.toolbar.setRecording(String(format: "%d:%02d", s / 60, s % 60))
        }
        tick()
        recTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in tick() }
    }

    @objc func stopRecording() {
        guard let r = recording else { return }
        r.stop { [weak self] u, e in self?.recordingEnded(u, e) }
    }

    @objc func toggleScreenRecording() { if recording != nil { stopRecording() } else { recordScreen() } }

    func recordingEnded(_ u: URL?, _ e: Error?) {
        guard recording != nil else { return }
        recording = nil
        recTimer?.invalidate()
        toolbar.setRecording(nil)
        sidebar.reload()
        if let u = u { saved(u, "Recording") }
        else if let e = e {
            let perm = e.localizedDescription.contains("Privacy")
            info(e.localizedDescription, icon: "exclamationmark.triangle", buttons: perm ? [("Open Privacy Settings", {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            })] : [], autoHide: nil)
        }
    }
}
