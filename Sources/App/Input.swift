import AppKit
import WebKit

/// "Mouse & keyboard" mode: real mouse and key events sent straight to a tab's web view, as if a person used the trackpad and keyboard.
/// The page sees trusted events (isTrusted = true), so it works on canvas games, rich editors and inside iframes.
/// Nothing moves the user's real pointer, and no Accessibility permission is needed: the events go only to Tern's own view.
enum NativeInput {
    private static var number = 1000

    /// A point in the web view (points, top-left origin, like a screenshot) → window coordinates.
    static func windowPoint(_ wv: WKWebView, _ p: CGPoint) -> NSPoint {
        let y = wv.isFlipped ? p.y : wv.bounds.height - p.y
        return wv.convert(NSPoint(x: p.x, y: y), to: nil)
    }

    static func mods(_ names: [String]) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        for n in names {
            switch n.lowercased() {
            case "shift": f.insert(.shift)
            case "control", "ctrl": f.insert(.control)
            case "alt", "option", "opt": f.insert(.option)
            case "meta", "cmd", "command", "super": f.insert(.command)
            default: break
            }
        }
        return f
    }

    private static func mouse(_ wv: WKWebView, _ type: NSEvent.EventType, _ p: CGPoint, count: Int = 1, mods: NSEvent.ModifierFlags = []) {
        number += 1
        guard let e = NSEvent.mouseEvent(with: type, location: windowPoint(wv, p), modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: wv.window?.windowNumber ?? 0, context: nil, eventNumber: number, clickCount: count,
                                         pressure: type == .leftMouseUp || type == .mouseMoved ? 0 : 1) else { return }
        switch type {
        case .mouseMoved: wv.mouseMoved(with: e)
        case .leftMouseDown: wv.mouseDown(with: e)
        case .leftMouseUp: wv.mouseUp(with: e)
        case .leftMouseDragged: wv.mouseDragged(with: e)
        case .rightMouseDown: wv.rightMouseDown(with: e)
        case .rightMouseUp: wv.rightMouseUp(with: e)
        default: break
        }
    }

    /// Runs steps one after another with a short pause, like a hand would.
    private static func chain(_ steps: [() -> Void], gap: Double = 0.04, done: @escaping () -> Void) {
        guard let first = steps.first else { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: done) }
        first()
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) { chain(Array(steps.dropFirst()), gap: gap, done: done) }
    }

    static func move(_ wv: WKWebView, to p: CGPoint, done: @escaping () -> Void) {
        chain([{ mouse(wv, .mouseMoved, p) }], done: done)
    }

    static func click(_ wv: WKWebView, at p: CGPoint, count: Int = 1, right: Bool = false, mods: NSEvent.ModifierFlags = [], done: @escaping () -> Void) {
        var steps: [() -> Void] = [{ mouse(wv, .mouseMoved, p, mods: mods) }]
        for i in 1...max(1, min(3, count)) {
            if right { steps += [{ mouse(wv, .rightMouseDown, p, count: i, mods: mods) }, { mouse(wv, .rightMouseUp, p, count: i, mods: mods) }] }
            else { steps += [{ mouse(wv, .leftMouseDown, p, count: i, mods: mods) }, { mouse(wv, .leftMouseUp, p, count: i, mods: mods) }] }
        }
        chain(steps, done: done)
    }

    /// Clicks several points one after another in one go (tiles of a timed puzzle, a row of checkboxes).
    static func clicks(_ wv: WKWebView, at ps: [CGPoint], mods: NSEvent.ModifierFlags = [], done: @escaping () -> Void) {
        guard let p = ps.first else { return done() }
        click(wv, at: p, mods: mods) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { clicks(wv, at: Array(ps.dropFirst()), mods: mods, done: done) }
        }
    }

    /// Press and keep holding (press-and-hold buttons, "show answer while held", long-press menus). Call `release` after.
    static func hold(_ wv: WKWebView, at p: CGPoint, done: @escaping () -> Void) {
        chain([{ mouse(wv, .mouseMoved, p) }, { mouse(wv, .leftMouseDown, p) }], done: done)
    }
    static func release(_ wv: WKWebView, at p: CGPoint, done: @escaping () -> Void) {
        chain([{ mouse(wv, .leftMouseUp, p) }], done: done)
    }

    /// Press at `from`, move in small steps, release at `to` (sliders, canvas drawing, map panning, sortable lists).
    static func drag(_ wv: WKWebView, from a: CGPoint, to b: CGPoint, steps n: Int = 12, done: @escaping () -> Void) {
        var steps: [() -> Void] = [{ mouse(wv, .mouseMoved, a) }, { mouse(wv, .leftMouseDown, a) }]
        let k = max(2, min(60, n))
        for i in 1...k {
            let t = CGFloat(i) / CGFloat(k)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            steps.append { mouse(wv, .leftMouseDragged, p) }
        }
        steps.append { mouse(wv, .leftMouseUp, b) }
        chain(steps, gap: 0.025, done: done)
    }

    /// A trackpad-style wheel scroll at a point (pixels; positive dy = down the page).
    static func scroll(_ wv: WKWebView, at p: CGPoint, dx: Int, dy: Int, done: @escaping () -> Void) {
        guard let win = wv.window else { return done() }
        // An NSEvent made from a CGEvent has no window, so its locationInWindow is the CGEvent's location (flipped):
        // give it the point inside our window, which is where the web view looks.
        let wp = windowPoint(wv, p)
        let mainH = NSScreen.screens.first?.frame.height ?? 0
        // Several small ticks, so pages with smooth-scroll handlers see a gesture rather than a jump.
        let ticks = max(1, min(10, max(abs(dx), abs(dy)) / 120))
        var steps: [() -> Void] = [{ mouse(wv, .mouseMoved, p) }]
        for _ in 0..<ticks {
            steps.append {
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-dy / ticks), wheel2: Int32(-dx / ticks), wheel3: 0) else { return }
                cg.location = CGPoint(x: wp.x, y: mainH - wp.y)
                cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(win.windowNumber))
                if let e = NSEvent(cgEvent: cg) { wv.scrollWheel(with: e) }
            }
        }
        chain(steps, gap: 0.03, done: done)
    }

    // MARK: keyboard

    /// Key name → (macOS key code, characters). Single characters type themselves.
    static func keyInfo(_ name: String) -> (code: UInt16, chars: String)? {
        func fn(_ k: Int) -> String { String(Character(UnicodeScalar(UInt32(k))!)) }
        switch name.lowercased() {
        case "enter", "return": return (36, "\r")
        case "tab": return (48, "\t")
        case "escape", "esc": return (53, "\u{1b}")
        case "backspace": return (51, "\u{7f}")
        case "delete", "del": return (117, fn(NSDeleteFunctionKey))
        case "space", " ": return (49, " ")
        case "arrowup", "up": return (126, fn(NSUpArrowFunctionKey))
        case "arrowdown", "down": return (125, fn(NSDownArrowFunctionKey))
        case "arrowleft", "left": return (123, fn(NSLeftArrowFunctionKey))
        case "arrowright", "right": return (124, fn(NSRightArrowFunctionKey))
        case "home": return (115, fn(NSHomeFunctionKey))
        case "end": return (119, fn(NSEndFunctionKey))
        case "pageup": return (116, fn(NSPageUpFunctionKey))
        case "pagedown": return (121, fn(NSPageDownFunctionKey))
        default:
            if name.count == 1 { return (codes[name.lowercased()] ?? 0, name) }
            if name.lowercased().hasPrefix("f"), let n = Int(name.dropFirst()), (1...12).contains(n) {
                let fk: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
                return (fk[n - 1], fn(NSF1FunctionKey + n - 1))
            }
            return nil
        }
    }

    /// US layout key codes, so pages that read `event.code` (games: WASD) see the right key.
    private static let codes: [String: UInt16] = {
        let s = "asdfhgzxcv\u{0}bqweryt123465=97-80]ou[ip\u{0}lj'k;\\,/nm."
        var d: [String: UInt16] = [:]
        for (i, c) in s.enumerated() where c != "\u{0}" { d[String(c)] = UInt16(i) }
        return d
    }()

    private static func key(_ wv: WKWebView, _ type: NSEvent.EventType, code: UInt16, chars: String, mods: NSEvent.ModifierFlags) {
        let plain = mods.contains(.shift) ? chars : chars.lowercased()
        guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: wv.window?.windowNumber ?? 0, context: nil, characters: chars,
                                       charactersIgnoringModifiers: plain, isARepeat: false, keyCode: code) else { return }
        if type == .keyDown { wv.keyDown(with: e) } else { wv.keyUp(with: e) }
    }

    /// Give the page keyboard focus, the way clicking into it would.
    static func focus(_ wv: WKWebView) {
        if let w = wv.window, w.firstResponder !== wv { w.makeFirstResponder(wv) }
    }

    /// "Enter", "Shift+Tab", "Meta+a", "Control+ArrowLeft"…
    static func press(_ wv: WKWebView, _ combo: String, done: @escaping (Bool) -> Void) {
        var parts = combo.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if combo.hasSuffix("++") { parts = Array(parts.dropLast(2)) + ["+"] }
        let name = parts.last ?? ""
        guard let k = keyInfo(name.isEmpty ? "+" : name) else { return done(false) }
        let m = mods(Array(parts.dropLast()))
        focus(wv)
        chain([{ key(wv, .keyDown, code: k.code, chars: k.chars, mods: m) }, { key(wv, .keyUp, code: k.code, chars: k.chars, mods: m) }], gap: 0.03) { done(true) }
    }

    /// Types text key by key (so key listeners see each key); long text is inserted in one go, like a paste from an input method.
    static func type(_ wv: WKWebView, _ text: String, done: @escaping () -> Void) {
        focus(wv)
        if text.count > 200 {
            wv.insertText(text)
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: done)
        }
        var steps: [() -> Void] = []
        for ch in text {
            let s = String(ch)
            if !s.unicodeScalars.allSatisfy({ $0.isASCII }) { steps.append { wv.insertText(s) }; continue }   // Thai, emoji…: what an input method sends
            if s == "\n" || s == "\r\n" { let k = keyInfo("enter")!; steps += [{ key(wv, .keyDown, code: k.code, chars: k.chars, mods: []) }, { key(wv, .keyUp, code: k.code, chars: k.chars, mods: []) }]; continue }
            let code = codes[s.lowercased()] ?? (s == " " ? 49 : 0)
            let shift: NSEvent.ModifierFlags = s != s.lowercased() ? [.shift] : []
            steps += [{ key(wv, .keyDown, code: code, chars: s, mods: shift) }, { key(wv, .keyUp, code: code, chars: s, mods: shift) }]
        }
        chain(steps, gap: 0.008, done: done)
    }
}

extension Snap {
    /// A light grid every `step` pixels with x,y labels, so a model can read off coordinates for mouse_click.
    static func grid(_ img: CGImage, step: Int = 100) -> CGImage {
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)   // top-left origin, like the page
        let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
        let line = NSColor(calibratedRed: 1, green: 0.15, blue: 0.45, alpha: 0.45)
        line.setStroke()
        let p = NSBezierPath(); p.lineWidth = 1
        var x = step; while x < w { p.move(to: NSPoint(x: x, y: 0)); p.line(to: NSPoint(x: x, y: h)); x += step }
        var y = step; while y < h { p.move(to: NSPoint(x: 0, y: y)); p.line(to: NSPoint(x: w, y: y)); y += step }
        p.stroke()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white,
                                                     .backgroundColor: NSColor(calibratedRed: 0.85, green: 0.1, blue: 0.4, alpha: 0.85)]
        x = step; while x < w { ("\(x)" as NSString).draw(at: NSPoint(x: x + 2, y: 2), withAttributes: attrs); x += step }
        y = step; while y < h { ("\(y)" as NSString).draw(at: NSPoint(x: 2, y: y + 2), withAttributes: attrs); y += step }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage() ?? img
    }
}

/// Puts text into a web code editor (Monaco, CodeMirror, Ace) the way a person would: focus it, select all
/// (unless appending), and paste. A real paste keeps indentation and brackets as written, where typing would
/// be auto-indented and auto-closed. The user's clipboard is put back afterwards.
enum EditorPaste {
    /// A real ⌘V of `text` into the focused web view; the user's clipboard is put back once the page has taken it.
    static func pasteKeepingClipboard(_ wv: WKWebView, _ text: String, then: @escaping () -> Void) {
        let pb = NSPasteboard.general
        let saved = pb.pasteboardItems?.compactMap { item -> NSPasteboardItem? in
            let copy = NSPasteboardItem()
            for ty in item.types { if let d = item.data(forType: ty) { copy.setData(d, forType: ty) } }
            return copy
        } ?? []
        pb.clearContents(); pb.setString(text, forType: .string)
        NativeInput.focus(wv)
        NSApp.sendAction(#selector(NSText.paste(_:)), to: wv, from: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            pb.clearContents(); if !saved.isEmpty { pb.writeObjects(saved) }
            then()
        }
    }

    /// Rich-text boxes (Draft.js, Lexical, ProseMirror…): select what is there (or go to the end) and paste, so the app's own
    /// state gets the text — setting it from script only changes what is drawn. Falls back to script typing if the paste didn't land.
    static func rich(_ wv: WKWebView, _ t: Tab, ref: String, text: String, append: Bool, fallback: @escaping () -> Void, done: @escaping (String) -> Void) {
        t.js("prepareType", ["ref": ref, "append": append]) { _ in
            pasteKeepingClipboard(wv, text) {
                t.js("richText", ["ref": ref]) { r in
                    let squash = { (s: String) in s.replacingOccurrences(of: "\u{00a0}", with: " ").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
                    let now = squash((try? r.get()) as? String ?? "")
                    let want = String(squash(text).prefix(40))
                    if want.isEmpty || now.contains(want) { done("pasted the text into the rich-text box \(ref)") } else { fallback() }
                }
            }
        }
    }

    static func run(_ wv: WKWebView, _ t: Tab, ref: String, text: String, append: Bool, info: [String: Any], done: @escaping (String) -> Void) {
        let kind = info["kind"] as? String ?? "code"
        let paste = {
            pasteKeepingClipboard(wv, text) {
                t.js("editorText", ["ref": ref]) { r in
                    let now = ((try? r.get()) as? String ?? "").replacingOccurrences(of: "\u{00a0}", with: " ")
                    let first = text.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
                    if first.isEmpty || now.contains(first.prefix(40)) { done("pasted \(lines) line\(lines == 1 ? "" : "s") into the \(kind) editor \(ref)") }
                    else { done("pasted into the \(kind) editor \(ref), but its visible text doesn't show the first line yet — check with a screenshot") }
                }
            }
        }
        let afterFocus = {
            NativeInput.focus(wv)
            if append { NativeInput.press(wv, "Meta+ArrowDown") { _ in NativeInput.press(wv, "End") { _ in paste() } } }
            else { NativeInput.press(wv, "Meta+a") { _ in paste() } }
        }
        // Click into the editor when focusing it from script did not take.
        if info["focused"] as? Bool == true { afterFocus() }
        else if let x = info["x"] as? Double, let y = info["y"] as? Double {
            let k = Double(wv.bounds.width) / max(1, info["vw"] as? Double ?? Double(wv.bounds.width))
            NativeInput.click(wv, at: CGPoint(x: x * k, y: y * k)) { afterFocus() }
        } else { afterFocus() }
    }
}
