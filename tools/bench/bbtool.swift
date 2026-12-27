// Window, screenshot-reading and accessibility helper for tools/bench/browserbench.py (compiled by it at run time).
//
//   bbtool perm                                   → {"accessibility": bool, "screenCapture": bool}
//   bbtool windows                                → on-screen windows, front to back (id, pid, owner, title, layer,
//                                                   alpha, x, y, w, h; points, top-left origin)
//   bbtool frontmost                              → {"pid": frontmost app}
//   bbtool ocr <png>                              → recognized text lines with boxes (pixels, top-left origin)
//   bbtool setframe <pid> <match> <x> <y> <w> <h> → moves/resizes one window of <pid> (accessibility, window only)
//   bbtool raise <pid> <match>                    → raises that window (and makes it main) and makes the app frontmost
//   bbtool axtext <pid> <match>                   → the visible text of that window, in document order (first asks the
//                                                   app to build its web accessibility tree: Chrome and Zen/Firefox
//                                                   expose none to a client that has not asked)
//   bbtool ocrcrop <png> <x> <y> <w> <h> <scale>  → like ocr, on a pixel rectangle enlarged by <scale> (a second,
//                                                   independent read of a score; boxes are in the full image's pixels)
//   bbtool ocrcrop <png> <x> <y> <w> <h> <scale> contrast
//                                                 → the same with the crop turned grey, its levels stretched and
//                                                   inverted (dark text on white): reads Speedometer's grey "± 5.3"
//   bbtool close <pid> <match>                    → presses that window's close button
//   bbtool quit <pid>                             → presses the app's own "Quit" menu item (⌘Q)
//   bbtool axwindows <pid>                        → the app's accessibility windows (title, frame, main)
//   bbtool menu <pid> <menu> <item> [<key> <mods>] → presses <menu> ▸ <item> of the app's menu bar (title match,
//                                                   else the item whose key equivalent is <key> with <mods>, the
//                                                   kAXMenuItemCmdModifiers value: 0 = ⌘, 1 = ⇧⌘)
//   bbtool newprivate <pid>                       → Safari: presses File ▸ New Private Window (⇧⌘N) and returns the
//                                                   window that appeared, with its private markers (see chromeinfo)
//   bbtool seturl <pid> <match> <url> [return]    → Safari: sets that window's address field to <url> and confirms
//                                                   it (AXConfirm; with "return", a Return key event sent to the app)
//   bbtool chromeinfo <pid> <match>               → strings of the window's own chrome (titles, descriptions,
//                                                   placeholders, identifiers; web content is never entered) and
//                                                   those that say "Private"
//
//   bbtool key <combo>...                         → real key presses (HID tap), e.g. cmd+l return; prints postedAt
//   bbtool alternate <key1> <key2> <ms> <seconds> → one of the two keys every <ms>, in turn, from this one process
//                                                   (a new process per key costs more CPU than some browsers' switch)
//   bbtool type <text>                            → types the text (unicode key events, HID tap)
//   bbtool move|click <x> <y>                     → moves the pointer / clicks there (points, top-left origin)
//   bbtool scroll <x> <y> <px> <steps> <ms>       → pixel scroll stream over the point (positive = page down)
//   bbtool colorbox <png> <rrggbb> [tolerance]    → bounding box of that colour in the image (the page area of a
//                                                   solid-colour calibration page)
//   (key/type/move/click/scroll are only used by realworld.py, which drives real sites the way a person would)
//
// <match> is "title:<substring>" or "frame:<x>,<y>,<w>,<h>" (±3 pt). `ocr` returns lines grouped into rows (lines
// that overlap vertically by half the smaller height share a row), rows top to bottom, each row left to right, so
// "3880.05" stands before "@ 120fps" even when Vision puts the second box 1 px higher. Apart from the input
// commands above (realworld.py only), nothing here clicks into a page or changes a setting: the accessibility calls touch window frames, the close button, menu items (Quit,
// Safari's New Private Window / New Tab) and Safari's address field, and `axtext` reads text (browserbench.py
// only calls it after a benchmark has finished, because asking a WebKit page for its accessibility tree switches on
// accessibility in that page's process). None of it uses Apple Events, so no Automation permission is involved:
// accessibility (and, for `seturl ... return`, posting one key event to that app) is all it needs.
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Vision

func emit(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write("\n".data(using: .utf8)!)
}

func fail(_ message: String) -> Never {
    emit(["error": message])
    exit(1)
}

// MARK: - Accessibility

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func frame(of window: AXUIElement) -> CGRect? {
    guard let p = attribute(window, kAXPositionAttribute), let s = attribute(window, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &point)
    AXValueGetValue(s as! AXValue, .cgSize, &size)
    return CGRect(origin: point, size: size)
}

func findWindow(pid: pid_t, match: String) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 5)
    guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { fail("no accessible windows for pid \(pid)") }
    if match.hasPrefix("title:") {
        let needle = String(match.dropFirst(6))
        for w in windows {
            if let title = attribute(w, kAXTitleAttribute) as? String, title.contains(needle) { return w }
        }
    } else if match.hasPrefix("frame:") {
        let n = match.dropFirst(6).split(separator: ",").compactMap { Double($0) }
        guard n.count == 4 else { fail("bad frame match") }
        for w in windows {
            if let f = frame(of: w), abs(f.minX - n[0]) <= 3, abs(f.minY - n[1]) <= 3,
               abs(f.width - n[2]) <= 3, abs(f.height - n[3]) <= 3 { return w }
        }
    }
    fail("no window of pid \(pid) matches \(match)")
}

func setFrame(_ window: AXUIElement, _ rect: CGRect) -> CGRect? {
    var origin = rect.origin
    var size = rect.size
    let p = AXValueCreate(.cgPoint, &origin)!
    let s = AXValueCreate(.cgSize, &size)!
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
    return frame(of: window)
}

/// Text of a window's subtree in document order: static text values, plus titles/descriptions of headings,
/// links and buttons when they carry no static-text child. Bounded so a huge page can't hang the harness.
func collectText(_ root: AXUIElement) -> [String] {
    var out: [String] = []
    var visited = 0
    func walk(_ e: AXUIElement, depth: Int) {
        visited += 1
        if visited > 60000 || depth > 80 { return }
        let role = attribute(e, kAXRoleAttribute) as? String ?? ""
        if role == kAXStaticTextRole as String {
            if let v = attribute(e, kAXValueAttribute) as? String, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(v.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        if let children = attribute(e, kAXChildrenAttribute) as? [AXUIElement] {
            for c in children { walk(c, depth: depth + 1) }
        }
    }
    walk(root, depth: 0)
    return out
}

func pressQuit(pid: pid_t) -> Bool {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 5)
    guard let bar = attribute(app, kAXMenuBarAttribute),
          let menus = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement], menus.count > 1 else { return false }
    // The application menu is the first item after the Apple menu.
    guard let appMenus = attribute(menus[1], kAXChildrenAttribute) as? [AXUIElement], let menu = appMenus.first,
          let items = attribute(menu, kAXChildrenAttribute) as? [AXUIElement] else { return false }
    for item in items {
        let key = attribute(item, kAXMenuItemCmdCharAttribute) as? String
        let mods = (attribute(item, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue ?? -1
        if key?.uppercased() == "Q" && mods == 0 {  // 0 = ⌘ only
            return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        }
    }
    return false
}


// MARK: - OCR helpers

/// Rows: a line joins the row whose first (seed) line it overlaps vertically by at least half the smaller of the
/// two heights (the best such row); rows are ordered by their seed's top, lines in a row by x. Each line gets its
/// "row" index. (Sorting by (y, x) put "@ 120fps" at y 368 before "3880.05" at y 369; lesson in the bench doc.)
func groupedIntoRows(_ lines: [[String: Any]]) -> [[String: Any]] {
    func num(_ l: [String: Any], _ k: String) -> Double { l[k] as? Double ?? 0 }
    let byCentre = lines.sorted { num($0, "y") + num($0, "h") / 2 < num($1, "y") + num($1, "h") / 2 }
    var rows: [(seed: [String: Any], members: [[String: Any]])] = []
    for l in byCentre {
        var best = -1
        var bestOverlap = 0.0
        for (i, r) in rows.enumerated() {
            let top = max(num(l, "y"), num(r.seed, "y"))
            let bottom = min(num(l, "y") + num(l, "h"), num(r.seed, "y") + num(r.seed, "h"))
            let overlap = bottom - top
            if overlap >= 0.5 * min(num(l, "h"), num(r.seed, "h")) && overlap > bestOverlap {
                best = i; bestOverlap = overlap
            }
        }
        if best >= 0 { rows[best].members.append(l) } else { rows.append((l, [l])) }
    }
    rows.sort { num($0.seed, "y") < num($1.seed, "y") }
    var out: [[String: Any]] = []
    for (i, r) in rows.enumerated() {
        for var l in r.members.sorted(by: { num($0, "x") < num($1, "x") }) {
            l["row"] = i
            out.append(l)
        }
    }
    return out
}

/// Grey, levels stretched between the 2nd and 98th percentile of luminance, inverted when the crop is mostly dark
/// (light text on a dark page): dark text on white for Vision.
func stretched(_ image: CGImage) -> CGImage? {
    let w = image.width, h = image.height
    var px = [UInt8](repeating: 0, count: w * h)
    guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    var hist = [Int](repeating: 0, count: 256)
    for v in px { hist[Int(v)] += 1 }
    func percentile(_ p: Double) -> Int {
        var acc = 0
        for (v, n) in hist.enumerated() { acc += n; if Double(acc) >= p * Double(px.count) { return v } }
        return 255
    }
    let lo = percentile(0.02), hi = max(percentile(0.98), lo + 1)
    let median = percentile(0.5)
    let invert = median < 128
    for i in 0..<px.count {
        var v = (Double(Int(px[i]) - lo) / Double(hi - lo)) * 255
        v = min(255, max(0, v))
        px[i] = UInt8(invert ? 255 - v : v)
    }
    return ctx.makeImage()
}

// MARK: - Menus, windows and Safari's chrome

func children(_ e: AXUIElement) -> [AXUIElement] { attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

func menuItem(pid: pid_t, menu: String, item: String, key: String?, mods: Int?) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 5)
    guard let bar = attribute(app, kAXMenuBarAttribute) else { return nil }
    for top in children(bar as! AXUIElement) where (attribute(top, kAXTitleAttribute) as? String) == menu {
        for m in children(top) {
            let items = children(m)
            if let hit = items.first(where: { (attribute($0, kAXTitleAttribute) as? String) == item }) { return hit }
            if let key = key {
                if let hit = items.first(where: {
                    (attribute($0, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == key.uppercased() &&
                    (attribute($0, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue == (mods ?? 0)
                }) { return hit }
            }
        }
    }
    return nil
}

func press(_ e: AXUIElement) -> Bool { AXUIElementPerformAction(e, kAXPressAction as CFString) == .success }

func appWindows(_ pid: pid_t) -> [AXUIElement] {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 5)
    return attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
}

func describe(_ w: AXUIElement) -> [String: Any] {
    let f = frame(of: w) ?? .zero
    return ["title": attribute(w, kAXTitleAttribute) as? String ?? "", "x": f.minX, "y": f.minY, "w": f.width,
            "h": f.height, "main": (attribute(w, kAXMainAttribute) as? Bool) ?? false]
}

/// Walks a window's own chrome (toolbar, tab bar, buttons), never into a web area, calling `visit` on each element.
func walkChrome(_ root: AXUIElement, _ visit: (AXUIElement, String) -> Bool) {
    var visited = 0
    var stop = false
    func walk(_ e: AXUIElement, depth: Int) {
        visited += 1
        if stop || visited > 4000 || depth > 30 { return }
        let role = attribute(e, kAXRoleAttribute) as? String ?? ""
        if role == "AXWebArea" { return }
        if !visit(e, role) { stop = true; return }
        for c in children(e) { walk(c, depth: depth + 1) }
    }
    walk(root, depth: 0)
}

func chromeStrings(_ window: AXUIElement) -> [String] {
    var out: [String] = []
    if let t = attribute(window, kAXTitleAttribute) as? String, !t.isEmpty { out.append("title=" + t) }
    walkChrome(window) { e, role in
        for (key, label) in [(kAXTitleAttribute, "title"), (kAXDescriptionAttribute, "desc"), (kAXHelpAttribute, "help"),
                             ("AXPlaceholderValue", "placeholder"), (kAXIdentifierAttribute, "id"),
                             (kAXRoleDescriptionAttribute, "roledesc")] {
            if let v = attribute(e, key) as? String, !v.isEmpty { out.append("\(role).\(label)=" + v) }
        }
        if role != kAXTextFieldRole as String, let v = attribute(e, kAXValueAttribute) as? String, !v.isEmpty, v.count < 80 {
            out.append("\(role).value=" + v)
        }
        return out.count < 600
    }
    return out
}

func privateMarkers(_ strings: [String]) -> [String] {
    strings.filter { $0.range(of: "private", options: .caseInsensitive) != nil }
}

func addressField(_ window: AXUIElement) -> AXUIElement? {
    var byId: AXUIElement?
    var first: AXUIElement?
    walkChrome(window) { e, role in
        if role == kAXTextFieldRole as String || role == kAXComboBoxRole as String {
            if (attribute(e, kAXIdentifierAttribute) as? String) == "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD" {
                byId = e; return false
            }
            if first == nil { first = e }
        }
        return true
    }
    return byId ?? first
}

// MARK: - Keys (key, type)

/// With BB_FRONT_PID set (realworld.py sets it to the browser under test), every input event first checks that this
/// app is still the frontmost one, and the command stops if not: typed URLs and Return keys never land in another app.
func checkFront() {
    guard let want = ProcessInfo.processInfo.environment["BB_FRONT_PID"], let pid = Int32(want) else { return }
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
    if front != pid { fail("frontmost app is pid \(front), not \(pid): input stopped") }
    if let owner = systemDialogOwner { fail("a system dialog (\(owner)) is on screen: input stopped") }
}

/// A permission prompt takes the keyboard without becoming the frontmost app, so a Return key could answer it for the
/// person. Looked up once per command: cheap, and the same for every browser.
func dialogOnScreen() -> String? {
    let owners: Set<String> = ["UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent", "universalAccessAuthWarn"]
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { $0[kCGWindowOwnerName as String] as? String }.first { owners.contains($0) }
}
let systemDialogOwner = dialogOnScreen()

/// Sleeps, but lets the run loop turn: NSWorkspace learns from it which app is in front. (`run(until:)` alone returns at
/// once when nothing is attached to the loop.)
func wait(until date: Date) {
    while date.timeIntervalSinceNow > 0 {
        _ = RunLoop.current.run(mode: .default, before: Date())
        Thread.sleep(forTimeInterval: min(0.1, max(0, date.timeIntervalSinceNow)))
    }
}

func parseCombo(_ combo: String) -> (CGKeyCode, CGEventFlags)? {
    var flags: CGEventFlags = []
    var parts = combo.lowercased().split(separator: "+").map(String.init)
    if combo.hasSuffix("++") { parts = parts.filter { !$0.isEmpty } + ["plus"] }
    guard let keyName = parts.popLast() else { return nil }
    for m in parts {
        switch m {
        case "cmd": flags.insert(.maskCommand)
        case "shift": flags.insert(.maskShift)
        case "alt", "opt": flags.insert(.maskAlternate)
        case "ctrl": flags.insert(.maskControl)
        default: return nil
        }
    }
    let named: [String: CGKeyCode] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "esc": 53,
        "left": 123, "right": 124, "down": 125, "up": 126, "pageup": 116, "pagedown": 121, "home": 115, "end": 119,
        "equal": 24, "plus": 24, "minus": 27, "shift": 56, "period": 47, "comma": 43, "slash": 44, "[": 33, "]": 30]
    let letters: [Character: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26,
        "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46]
    if let c = named[keyName] { return (c, flags) }
    if keyName.count == 1, let c = letters[keyName.first!] { return (c, flags) }
    return nil
}

/// Posts one key press (down + up) through the HID tap; returns the wall time of the key down.
func postKey(_ code: CGKeyCode, _ flags: CGEventFlags) -> Double {
    let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
    let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
    down?.flags = flags
    up?.flags = flags
    checkFront()
    let at = Date().timeIntervalSince1970
    down?.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.02)
    up?.post(tap: .cghidEventTap)
    return at
}

// MARK: - Commands

let args = CommandLine.arguments
guard args.count >= 2 else { fail("usage: bbtool <command> …") }

switch args[1] {
case "perm":
    emit(["accessibility": AXIsProcessTrusted(), "screenCapture": CGPreflightScreenCaptureAccess()])

case "windows":
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    var result: [[String: Any]] = []
    for (i, w) in list.enumerated() {
        let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
        result.append([
            "order": i,
            "id": w[kCGWindowNumber as String] as? Int ?? 0,
            "pid": w[kCGWindowOwnerPID as String] as? Int ?? 0,
            "owner": w[kCGWindowOwnerName as String] as? String ?? "",
            "title": w[kCGWindowName as String] as? String ?? "",
            "layer": w[kCGWindowLayer as String] as? Int ?? 0,
            "alpha": w[kCGWindowAlpha as String] as? Double ?? 1,
            "x": b["X"] as? Double ?? 0, "y": b["Y"] as? Double ?? 0,
            "w": b["Width"] as? Double ?? 0, "h": b["Height"] as? Double ?? 0,
        ])
    }
    emit(result)

case "frontmost":
    emit(["pid": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0])

case "ocr", "ocrcrop":
    let contrast = args[1] == "ocrcrop" && args.count == 9 && args[8] == "contrast"
    guard args.count == (args[1] == "ocr" ? 3 : (contrast ? 9 : 8)), let image = NSImage(contentsOfFile: args[2]),
          var cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { fail("cannot read image") }
    var originX = 0.0, originY = 0.0, zoom = 1.0
    if args[1] == "ocrcrop" {
        guard let x = Double(args[3]), let y = Double(args[4]), let w = Double(args[5]), let h = Double(args[6]),
              let scale = Double(args[7]), scale >= 1, scale <= 4 else { fail("usage: ocrcrop <png> x y w h scale") }
        let rect = CGRect(x: max(0, x), y: max(0, y), width: w, height: h).intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard !rect.isEmpty, let part = cg.cropping(to: rect) else { fail("empty crop") }
        let outW = Int(Double(part.width) * scale), outH = Int(Double(part.height) * scale)
        guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fail("no context") }
        ctx.interpolationQuality = .high
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let big = ctx.makeImage() else { fail("no image") }
        cg = contrast ? (stretched(big) ?? big) : big
        originX = rect.minX; originY = rect.minY; zoom = scale
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US"]
    try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
    let W = Double(cg.width), H = Double(cg.height)
    var lines: [[String: Any]] = []
    for obs in request.results ?? [] {
        guard let top = obs.topCandidates(1).first else { continue }
        let r = obs.boundingBox
        lines.append(["text": top.string, "conf": Double(top.confidence),
                      "x": originX + r.minX * W / zoom, "y": originY + (1 - r.maxY) * H / zoom,
                      "w": r.width * W / zoom, "h": r.height * H / zoom])
    }
    emit(["width": W / zoom, "height": H / zoom, "lines": groupedIntoRows(lines)])

case "setframe":
    guard args.count == 8, let pid = pid_t(args[2]), let x = Double(args[4]), let y = Double(args[5]),
          let w = Double(args[6]), let h = Double(args[7]) else { fail("usage: setframe <pid> <match> x y w h") }
    let window = findWindow(pid: pid, match: args[3])
    guard let f = setFrame(window, CGRect(x: x, y: y, width: w, height: h)) else { fail("could not read the frame back") }
    emit(["x": f.minX, "y": f.minY, "w": f.width, "h": f.height])

case "raise":
    guard args.count == 4, let pid = pid_t(args[2]) else { fail("usage: raise <pid> <match>") }
    let window = findWindow(pid: pid, match: args[3])
    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    emit(["ok": true])

case "axtext":
    guard args.count == 4, let pid = pid_t(args[2]) else { fail("usage: axtext <pid> <match>") }
    // Chrome builds its web accessibility tree only for a client that asks (AXManualAccessibility); Firefox/Zen
    // use AXEnhancedUserInterface. Both are per-process attributes of the throwaway instance, not settings.
    let appElement = AXUIElementCreateApplication(pid)
    AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    if (NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "").hasPrefix("app.zen") {
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }
    Thread.sleep(forTimeInterval: 1.5)
    emit(["text": collectText(findWindow(pid: pid, match: args[3]))])

case "close":
    guard args.count == 4, let pid = pid_t(args[2]) else { fail("usage: close <pid> <match>") }
    let window = findWindow(pid: pid, match: args[3])
    guard let button = attribute(window, kAXCloseButtonAttribute) else { fail("no close button") }
    emit(["ok": AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success])

case "quit":
    guard args.count == 3, let pid = pid_t(args[2]) else { fail("usage: quit <pid>") }
    emit(["ok": pressQuit(pid: pid)])

case "axwindows":
    guard args.count == 3, let pid = pid_t(args[2]) else { fail("usage: axwindows <pid>") }
    emit(appWindows(pid).map(describe))

case "menu":
    guard args.count == 5 || args.count == 7, let pid = pid_t(args[2]) else { fail("usage: menu <pid> <menu> <item> [<key> <mods>]") }
    guard let item = menuItem(pid: pid, menu: args[3], item: args[4], key: args.count == 7 ? args[5] : nil,
                              mods: args.count == 7 ? Int(args[6]) : nil) else { fail("no menu item \(args[3]) > \(args[4])") }
    emit(["ok": press(item), "title": attribute(item, kAXTitleAttribute) as? String ?? ""])

case "newprivate":
    guard args.count == 3, let pid = pid_t(args[2]) else { fail("usage: newprivate <pid>") }
    let before = appWindows(pid)
    guard let item = menuItem(pid: pid, menu: "File", item: "New Private Window", key: "N", mods: 1) else {
        fail("Safari has no File > New Private Window menu item")
    }
    let itemTitle = attribute(item, kAXTitleAttribute) as? String ?? ""
    guard press(item) else { fail("pressing \(itemTitle) failed") }
    let end = Date().addingTimeInterval(10)
    while Date() < end {
        Thread.sleep(forTimeInterval: 0.3)
        let fresh = appWindows(pid).filter { w in !before.contains(where: { CFEqual($0, w) }) }
        if let w = fresh.first {
            Thread.sleep(forTimeInterval: 0.7)
            var d = describe(w)
            let strings = chromeStrings(w)
            d["menuItem"] = itemTitle
            d["markers"] = privateMarkers(strings)
            d["chromeCount"] = strings.count
            emit(d)
            exit(0)
        }
    }
    fail("no new window appeared after \(itemTitle)")

case "chromeinfo":
    guard args.count == 4, let pid = pid_t(args[2]) else { fail("usage: chromeinfo <pid> <match>") }
    let strings = chromeStrings(findWindow(pid: pid, match: args[3]))
    emit(["strings": strings, "markers": privateMarkers(strings)])

case "seturl":
    guard args.count == 5 || (args.count == 6 && args[5] == "return"), let pid = pid_t(args[2]) else {
        fail("usage: seturl <pid> <match> <url> [return]")
    }
    let window = findWindow(pid: pid, match: args[3])
    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    guard let field = addressField(window) else { fail("no address field in that window") }
    AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    let set = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, args[4] as CFString)
    var how = "AXConfirm"
    var ok = false
    if args.count == 6 {
        how = "return key"
        Thread.sleep(forTimeInterval: 0.2)
        for down in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: down)?.postToPid(pid)
        }
        ok = true
    } else {
        ok = AXUIElementPerformAction(field, kAXConfirmAction as CFString) == .success
    }
    emit(["ok": ok, "valueSet": set == .success, "how": how,
          "fieldId": attribute(field, kAXIdentifierAttribute) as? String ?? ""])

case "key":
    // key <combo>...: real key events through the HID event tap (what a keyboard sends), to the frontmost app.
    // combo = [cmd+][shift+][alt+][ctrl+]<key>; prints the wall time of the last key down.
    guard args.count >= 3 else { fail("usage: key <combo>...") }
    var postedAt = 0.0
    for combo in args[2...] {
        guard let (code, flags) = parseCombo(combo) else { fail("unknown key \(combo)") }
        postedAt = postKey(code, flags)
        Thread.sleep(forTimeInterval: 0.03)
    }
    emit(["ok": true, "postedAt": postedAt])

case "alternate":
    guard args.count == 6, let first = parseCombo(args[2]), let second = parseCombo(args[3]), let ms = Double(args[4]),
          ms >= 100, let seconds = Double(args[5]) else { fail("usage: alternate <key1> <key2> <ms> <seconds>") }
    var pressed = 0
    let began = Date()
    while Double(pressed) * ms / 1000 < seconds {
        wait(until: began.addingTimeInterval(Double(pressed) * ms / 1000))
        if pressed % 10 == 9, let owner = dialogOnScreen() { fail("a system dialog (\(owner)) is on screen: input stopped") }
        let (code, flags) = pressed % 2 == 0 ? first : second
        _ = postKey(code, flags)
        pressed += 1
    }
    wait(until: began.addingTimeInterval(seconds))
    emit(["ok": true, "pressed": pressed, "seconds": Date().timeIntervalSince(began)])

case "type":
    // type <text>: the text as typed characters (unicode key events through the HID tap), 15 ms apart.
    guard args.count == 3 else { fail("usage: type <text>") }
    // (2026-12-18) A character the US layout has gets its real key code (and Shift), like a person typing: Ardia's
    // command bar ignored unicode-only events on key code 0. Anything else is sent as a unicode event, as before.
    let plain: [Character: CGKeyCode] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
        "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
        "`": 50, " ": 49]
    let shifted: [Character: Character] = [":": ";", "?": "/", "&": "7", "%": "5", "+": "=", "#": "3", "~": "`",
        "_": "-", "!": "1", "@": "2", "$": "4", "^": "6", "*": "8", "(": "9", ")": "0", "\"": "'", "<": ",", ">": ".",
        "{": "[", "}": "]", "|": "\\"]
    for ch in args[2] {
        let utf16 = Array(String(ch).utf16)
        checkFront()
        var code: CGKeyCode = 0
        var shift = false
        if let c = plain[ch] { code = c }
        else if let base = shifted[ch], let c = plain[base] { code = c; shift = true }
        else if ch.isUppercase, let lower = Character(ch.lowercased()) as Character?, let c = plain[lower] { code = c; shift = true }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.flags = shift ? .maskShift : []
            e?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
            e?.post(tap: .cghidEventTap)
        }
        Thread.sleep(forTimeInterval: 0.015)
    }
    emit(["ok": true])

case "move", "click":
    // move|click <x> <y>: points, top-left origin of the main display (the window list's coordinates).
    guard args.count == 4, let x = Double(args[2]), let y = Double(args[3]) else { fail("usage: \(args[1]) <x> <y>") }
    let at = CGPoint(x: x, y: y)
    if args[1] == "click" { checkFront() }
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
    var postedAt = Date().timeIntervalSince1970
    if args[1] == "click" {
        Thread.sleep(forTimeInterval: 0.05)
        postedAt = Date().timeIntervalSince1970
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.06)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    emit(["ok": true, "postedAt": postedAt])

case "scroll":
    // scroll <x> <y> <pixels per step> <steps> <ms between steps>: smooth pixel scrolling (a trackpad-like stream)
    // over the point, through the HID tap. Positive pixels scroll the page DOWN.
    guard args.count == 7, let x = Double(args[2]), let y = Double(args[3]), let px = Int32(args[4]),
          let steps = Int(args[5]), let ms = Double(args[6]) else { fail("usage: scroll <x> <y> <px> <steps> <ms>") }
    let at = CGPoint(x: x, y: y)
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.05)
    for _ in 0..<max(steps, 0) {
        checkFront()
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -px, wheel2: 0, wheel3: 0)
        wheel?.flags = []       // else it carries the Command of the last tab key, and Ardia zooms the page
        wheel?.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: ms / 1000)
    }
    emit(["ok": true])

case "colorbox":
    // colorbox <png> <rrggbb> [tolerance]: bounding box (pixels) of the pixels of that colour: where a solid-colour
    // calibration page sits inside a window screenshot, i.e. the page area.
    guard args.count >= 4, let img = NSImage(contentsOfFile: args[2]),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
          let hex = UInt32(args[3], radix: 16) else { fail("usage: colorbox <png> <rrggbb> [tolerance]") }
    let tol = args.count >= 5 ? (Int(args[4]) ?? 12) : 12
    let want = [Int((hex >> 16) & 0xff), Int((hex >> 8) & 0xff), Int(hex & 0xff)]
    let w = cg.width, h = cg.height
    // drawn in sRGB (the page's #rrggbb is sRGB), so a P3 or profiled display's screenshot still matches
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          ctx.data != nil else { fail("no context") }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    let data = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
    var minX = w, minY = h, maxX = -1, maxY = -1, count = 0
    for yy in 0..<h {
        for xx in 0..<w {
            let i = (yy * w + xx) * 4
            if abs(Int(data[i]) - want[0]) <= tol && abs(Int(data[i + 1]) - want[1]) <= tol && abs(Int(data[i + 2]) - want[2]) <= tol {
                count += 1
                minX = min(minX, xx); maxX = max(maxX, xx); minY = min(minY, yy); maxY = max(maxY, yy)
            }
        }
    }
    if maxX < 0 { fail("no pixel of that colour") }
    emit(["x": minX, "y": minY, "w": maxX - minX + 1, "h": maxY - minY + 1, "pixels": count,
          "imageW": w, "imageH": h])

default:
    fail("unknown command \(args[1])")
}
