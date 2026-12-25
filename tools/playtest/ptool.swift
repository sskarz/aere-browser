// Real-input helper for tools/playtest/pt (compiled by it on first use). It moves the real pointer and types on the
// real keyboard through CGEvent (the HID event tap), reads windows through the Accessibility API and takes
// screenshots, so an agent can play-test Aere the way a person does, with no computer-use screen prompt.
// It needs Accessibility (and Screen Recording for `shot`) for the app that runs it; `ptool perm` says what it has.
//
// Every command prints one JSON object. Input commands only ever reach the target app:
//   - the target is --pid P (or $AERE_PLAYTEST_PID); it must be a Dev Aere (bundle id com.sanskarthapa.Aere-Browser.dev…)
//     unless --any-app is given;
//   - before input the target is brought to the front, and the command refuses if it isn't frontmost;
//   - a pointer command also refuses if the point is covered by another app's window (--force skips this check only).
//
//   ptool perm                                  → {"accessibility", "postEvents", "screenCapture"}
//   ptool launch <app> [args…]                  → starts a NEW instance of <app> with args; {"pid", "bundleId"}
//   ptool quit [--kill]                         → asks the target to quit like ⌘Q (forced after 15 s); --kill forces
//   ptool alive                                 → {"alive": bool}
//   ptool front                                 → brings the target to the front; {"frontmost": bool}
//   ptool windows                               → the target's on-screen windows, front to back (id, title, x, y, w, h)
//   ptool tree [--depth N] [--window I]         → the target's accessibility tree as indented text (default depth 12)
//   ptool find <query> [--all]                  → elements matching <query> (see QUERIES); frames and centres
//   ptool wait <query> [--timeout S] [--gone]   → waits until an element matches (or, --gone, until none does)
//   ptool text [--window I]                     → the visible text of a window (static texts, in order)
//   ptool click <x> <y> | <query> [--index N] [--right] [--double] [--mods cmd,shift,opt,ctrl] [--force]
//   ptool move <x> <y> | <query>                → moves the pointer (hover)
//   ptool drag <x1> <y1> <x2> <y2> [--steps N] [--hold MS] [--mods …] [--force]
//   ptool scroll <dx> <dy> [--at x y] [--gesture] [--steps N]
//                                               → scroll wheel (pixels; dy < 0 scrolls content down). --gesture sends
//                                                 a trackpad-style phased scroll (began / changed… / ended)
//   ptool key <combo> [<combo>…]                → e.g. cmd+t, cmd+shift+], return, esc, down, f5, cmd+1
//   ptool type <text>                           → types text as keystrokes (Unicode, layout independent)
//   ptool press <query> [--index N]             → AXPress on an element (not real input; fallback only)
//   ptool close-banners                         → closes the notification banners on screen, with their own Close action
//                                                 (target: Notification Center, --pid P --any-app); {"closed": N}
//   ptool shot <path.png> [--window I | --screen] → screenshot of the target's front window (or whole screen)
//   ptool others                                → other running Aere copies (any flavor) that could take the front
//   ptool pointer                               → {"x", "y"} of the real pointer
//   ptool park                                  → moves the pointer to the top-left corner (out of tests' way)
//
// QUERIES: free text matches title, description, value, help, placeholder or identifier (case-insensitive,
// substring). Narrow with prefixes joined by spaces: role:AXButton, title:=Exact, id:foo, desc:bar, value:baz.
// Coordinates are global screen points, top-left origin (the same as accessibility frames and `windows`).
import AppKit
import Carbon
import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - Output

func emit(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write("\n".data(using: .utf8)!)
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    emit(["error": message])
    exit(code)
}

// MARK: - Arguments

var argv = Array(CommandLine.arguments.dropFirst())
guard !argv.isEmpty else { fail("usage: ptool <command> … (see the header of tools/playtest/ptool.swift)", code: 64) }
let command = argv.removeFirst()

/// Removes `--name` (and its value when `takesValue`) from argv; returns the value, "" for a bare flag, nil if absent.
/// Options are only looked for before a `--`, so `type -- --any-app` types the words.
func option(_ name: String, takesValue: Bool = true) -> String? {
    let end = argv.firstIndex(of: "--") ?? argv.endIndex
    guard let i = argv[..<end].firstIndex(of: name) else { return nil }
    if takesValue {
        guard argv.indices.contains(i + 1) else { fail("\(name) needs a value", code: 64) }
        let v = argv[i + 1]
        argv.removeSubrange(i...(i + 1))
        return v
    }
    argv.remove(at: i)
    return ""
}

func flag(_ name: String) -> Bool { option(name, takesValue: false) != nil }

/// The arguments left once options are taken, without the `--` that ended them.
func positional() -> [String] {
    var a = argv
    if let i = a.firstIndex(of: "--") { a.remove(at: i) }
    return a
}

let anyApp = flag("--any-app")
let pidOption = option("--pid")

func targetPID() -> pid_t {
    let raw = pidOption ?? ProcessInfo.processInfo.environment["AERE_PLAYTEST_PID"]
    guard let raw, let pid = pid_t(raw), pid > 0 else { fail("no target: pass --pid or set AERE_PLAYTEST_PID (tools/playtest/pt does)", code: 64) }
    guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { fail("pid \(pid) is not running", code: 3) }
    let bundle = app.bundleIdentifier ?? ""
    // tools/playtest/pt names its own copy exactly; otherwise only a play-test copy (…dev.playtest…), never the
    // person's Dev app or another thread's test host.
    let expected = ProcessInfo.processInfo.environment["AERE_PLAYTEST_BUNDLE"]
    let allowed = expected.map { bundle == $0 } ?? bundle.hasPrefix("com.sanskarthapa.Aere-Browser.dev.playtest")
    if !anyApp && !allowed {
        fail("pid \(pid) is \(bundle.isEmpty ? "not an app" : bundle), not the play-test copy\(expected.map { " (\($0))" } ?? ""); refusing (use --any-app on purpose)", code: 3)
    }
    return pid
}

// MARK: - Accessibility

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func string(_ element: AXUIElement, _ name: String) -> String? {
    guard let v = attribute(element, name) else { return nil }
    if let s = v as? String { return s.isEmpty ? nil : s }
    if let n = v as? NSNumber { return n.stringValue }
    return nil
}

func children(_ e: AXUIElement) -> [AXUIElement] { attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

func frame(of element: AXUIElement) -> CGRect? {
    guard let p = attribute(element, kAXPositionAttribute), let s = attribute(element, kAXSizeAttribute),
          CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &point)
    AXValueGetValue(s as! AXValue, .cgSize, &size)
    return CGRect(origin: point, size: size)
}

func appElement(_ pid: pid_t) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 5)
    return app
}

/// The app's windows in accessibility order (front first), plus open menus and sheets that AX lists as windows.
func axWindows(_ pid: pid_t) -> [AXUIElement] { attribute(appElement(pid), kAXWindowsAttribute) as? [AXUIElement] ?? [] }

func window(_ pid: pid_t, index: Int?) -> AXUIElement {
    let windows = axWindows(pid)
    guard !windows.isEmpty else { fail("the app has no accessible windows yet", code: 4) }
    let i = index ?? 0
    guard windows.indices.contains(i) else { fail("no window \(i) (the app has \(windows.count))", code: 4) }
    return windows[i]
}

struct Node {
    let element: AXUIElement
    let role: String
    let subrole: String?
    let title: String?
    let desc: String?
    let value: String?
    let help: String?
    let placeholder: String?
    let identifier: String?
    let frame: CGRect?
    let enabled: Bool
    let depth: Int

    init(_ e: AXUIElement, depth: Int) {
        element = e
        role = string(e, kAXRoleAttribute) ?? "?"
        subrole = string(e, kAXSubroleAttribute)
        title = string(e, kAXTitleAttribute)
        desc = string(e, kAXDescriptionAttribute)
        // Values of big text areas and web areas are pages of text: keep a short head only.
        value = string(e, kAXValueAttribute).map { $0.count > 160 ? String($0.prefix(157)) + "…" : $0 }
        help = string(e, kAXHelpAttribute)
        placeholder = string(e, kAXPlaceholderValueAttribute)
        identifier = string(e, kAXIdentifierAttribute)
        frame = ptoolFrame(e)   // (the global frame(of:) is shadowed by this property here)
        enabled = (attribute(e, kAXEnabledAttribute) as? Bool) ?? true
        self.depth = depth
    }

    var texts: [String] { [title, desc, value, help, placeholder, identifier].compactMap { $0 } }

    var json: [String: Any] {
        var o: [String: Any] = ["role": role, "enabled": enabled]
        if let subrole { o["subrole"] = subrole }
        if let title { o["title"] = title }
        if let desc { o["desc"] = desc }
        if let value { o["value"] = value }
        if let help { o["help"] = help }
        if let placeholder { o["placeholder"] = placeholder }
        if let identifier { o["id"] = identifier }
        if let f = frame {
            o["x"] = Int(f.minX.rounded()); o["y"] = Int(f.minY.rounded())
            o["w"] = Int(f.width.rounded()); o["h"] = Int(f.height.rounded())
            o["cx"] = Int(f.midX.rounded()); o["cy"] = Int(f.midY.rounded())
        }
        return o
    }

    var line: String {
        var parts = [role + (subrole.map { "/\($0)" } ?? "")]
        if let title { parts.append("\"\(title)\"") }
        if let desc { parts.append("desc=\"\(desc)\"") }
        if let value { parts.append("value=\"\(value.replacingOccurrences(of: "\n", with: "⏎"))\"") }
        if let placeholder { parts.append("placeholder=\"\(placeholder)\"") }
        if let help { parts.append("help=\"\(help)\"") }
        if let identifier { parts.append("id=\(identifier)") }
        if !enabled { parts.append("(disabled)") }
        if let f = frame { parts.append("[\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))]") }
        return String(repeating: "  ", count: depth) + parts.joined(separator: " ")
    }
}

func ptoolFrame(_ e: AXUIElement) -> CGRect? { frame(of: e) }

/// Depth-first walk, bounded so a huge page can't hang the tool. Web content (AXWebArea) is entered: pages are part of
/// what a person sees and clicks.
func walk(_ root: AXUIElement, maxDepth: Int, visit: (Node) -> Bool) {
    var visited = 0
    func go(_ e: AXUIElement, _ depth: Int) -> Bool {
        visited += 1
        if visited > 40000 { return false }
        let node = Node(e, depth: depth)
        guard visit(node) else { return false }
        guard depth < maxDepth else { return true }
        for c in children(e) where !go(c, depth + 1) { return false }
        return true
    }
    _ = go(root, 0)
}

struct Query {
    var free: [String] = []
    var role: String?
    var exactTitle: String?
    var id: String?
    var desc: String?
    var value: String?
    var title: String?

    init(_ raw: String) {
        for token in raw.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            if token.hasPrefix("role:") { role = String(token.dropFirst(5)) }
            else if token.hasPrefix("title:=") { exactTitle = String(token.dropFirst(7)) }
            else if token.hasPrefix("title:") { title = String(token.dropFirst(6)) }
            else if token.hasPrefix("id:") { id = String(token.dropFirst(3)) }
            else if token.hasPrefix("desc:") { desc = String(token.dropFirst(5)) }
            else if token.hasPrefix("value:") { value = String(token.dropFirst(6)) }
            else { free.append(token) }
        }
        // Free words are one phrase ("New Tab" matches "New Tab", not "New" anywhere and "Tab" anywhere).
        if !free.isEmpty { free = [free.joined(separator: " ")] }
        // `_` stands for a space inside prefixed values: title:=New_Tab.
        exactTitle = exactTitle?.replacingOccurrences(of: "_", with: " ")
        title = title?.replacingOccurrences(of: "_", with: " ")
        desc = desc?.replacingOccurrences(of: "_", with: " ")
        value = value?.replacingOccurrences(of: "_", with: " ")
    }

    func contains(_ hay: String?, _ needle: String) -> Bool {
        guard let hay else { return false }
        return hay.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    func matches(_ n: Node) -> Bool {
        if let role, n.role.caseInsensitiveCompare(role) != .orderedSame,
           n.subrole?.caseInsensitiveCompare(role) != .orderedSame { return false }
        if let exactTitle, n.title != exactTitle, n.desc != exactTitle { return false }
        if let title, !contains(n.title, title) { return false }
        if let id, !contains(n.identifier, id) { return false }
        if let desc, !contains(n.desc, desc) { return false }
        if let value, !contains(n.value, value) { return false }
        for f in free where !n.texts.contains(where: { contains($0, f) }) { return false }
        return true
    }
}

/// Elements matching `raw` in every window of the app (front window first), with a non-empty on-screen frame.
func search(_ pid: pid_t, _ raw: String, limit: Int = 200) -> [Node] {
    let query = Query(raw)
    var found: [Node] = []
    var roots = axWindows(pid)
    // The menu bar too, so `click "Settings…"` works once a menu is open.
    if let bar = attribute(appElement(pid), kAXMenuBarAttribute) { roots.append(bar as! AXUIElement) }
    for root in roots {
        walk(root, maxDepth: 60) { node in
            if query.matches(node), let f = node.frame, f.width > 0, f.height > 0 { found.append(node) }
            return found.count < limit
        }
        if found.count >= limit { break }
    }
    return found
}

func resolvePoint(_ pid: pid_t, _ args: [String], index: Int?) -> (CGPoint, [String: Any]?) {
    if args.count == 2, let x = Double(args[0]), let y = Double(args[1]) { return (CGPoint(x: x, y: y), nil) }
    let raw = args.joined(separator: " ")
    guard !raw.isEmpty else { fail("give x y or a query", code: 64) }
    let found = search(pid, raw)
    guard !found.isEmpty else { fail("nothing matches \"\(raw)\" (try `pt find` or `pt tree`)", code: 2) }
    let i = index ?? 0
    if index == nil, found.count > 1 {
        // Several matches without --index: prefer an exact title or description, else the first (front window first).
        if let exact = found.firstIndex(where: { $0.title?.caseInsensitiveCompare(raw) == .orderedSame
            || $0.desc?.caseInsensitiveCompare(raw) == .orderedSame }) {
            return (CGPoint(x: found[exact].frame!.midX, y: found[exact].frame!.midY), found[exact].json)
        }
    }
    guard found.indices.contains(i) else { fail("only \(found.count) match(es) for \"\(raw)\"", code: 2) }
    let f = found[i].frame!
    return (CGPoint(x: f.midX, y: f.midY), found[i].json)
}

// MARK: - Windows and focus

func cgWindows() -> [[String: Any]] {
    CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
}

func bounds(_ w: [String: Any]) -> CGRect {
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    return CGRect(x: b["X"] as? Double ?? 0, y: b["Y"] as? Double ?? 0, width: b["Width"] as? Double ?? 0,
                  height: b["Height"] as? Double ?? 0)
}

func windowsOf(_ pid: pid_t) -> [[String: Any]] {
    cgWindows().filter { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid
        && ($0[kCGWindowLayer as String] as? Int ?? 0) < 1000 && ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0 }
}

/// The owner of the front-most visible window under `point`, ignoring the window server's own overlays (cursor,
/// menu bar backdrop) and fully transparent windows.
func ownerAt(_ point: CGPoint) -> (pid: pid_t, name: String)? {
    for w in cgWindows() {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        if owner == "Window Server" { continue }
        if (w[kCGWindowAlpha as String] as? Double ?? 1) <= 0.01 { continue }
        guard bounds(w).contains(point) else { continue }
        let pid = pid_t(w[kCGWindowOwnerPID as String] as? Int ?? 0)
        // The Dock's window can span the whole screen (macOS 27.3): it takes clicks only where its tiles are.
        if owner == "Dock", !children(appElement(pid)).contains(where: { frame(of: $0)?.contains(point) ?? false }) { continue }
        return (pid, owner)
    }
    return nil
}

/// The app that receives keys now. Asked of the accessibility system each time: NSWorkspace's frontmostApplication is
/// only refreshed by a run loop, which this tool doesn't run, so it can be stale.
/// (isTerminated is refreshed by a run loop this tool doesn't run: ask the kernel.)
func processExists(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno != ESRCH }

func frontmostPID() -> pid_t {
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 2)
    if let focused = attribute(system, kAXFocusedApplicationAttribute) {
        var pid: pid_t = 0
        if AXUIElementGetPid(focused as! AXUIElement, &pid) == .success, pid > 0 { return pid }
    }
    return NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
}

func frontmostApp() -> NSRunningApplication? { NSRunningApplication(processIdentifier: frontmostPID()) }

@discardableResult
func bringToFront(_ pid: pid_t, timeout: TimeInterval = 3) -> Bool {
    if frontmostPID() == pid { return true }
    let app = appElement(pid)
    // Accessibility can make an app frontmost even when the caller is a background process (NSRunningApplication
    // activation may be refused by cooperative activation).
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    if let w = axWindows(pid).first {
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
    NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if frontmostPID() == pid { return true }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return frontmostPID() == pid
}

func requireFront(_ pid: pid_t) {
    focusTarget = 0
    defer { focusTarget = pid }
    guard bringToFront(pid) else {
        let other = frontmostApp()
        fail("could not bring the play-test app to the front (frontmost: \(other?.localizedName ?? "?") pid \(other?.processIdentifier ?? 0)); no input sent", code: 5)
    }
}

/// Refuses a pointer action at `point` unless the target owns the window there (or the point is in the menu bar
/// while the target is frontmost: its menus live there).
func requireOwns(_ pid: pid_t, _ point: CGPoint, force: Bool) {
    if force { return }
    // The target's own menu bar titles (not other apps' status items on the right).
    if frontmostPID() == pid, let bar = attribute(appElement(pid), kAXMenuBarAttribute),
       children(bar as! AXUIElement).contains(where: { frame(of: $0)?.contains(point) ?? false }) { return }
    // Another app's window on top (one that opened without taking the front): raise ours once and look again.
    if let o = ownerAt(point), o.pid != pid, let w = axWindows(pid).first(where: { frame(of: $0)?.contains(point) ?? false }) {
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        usleep(300000)
    }
    guard let owner = ownerAt(point) else { fail("nothing of the play-test app at (\(Int(point.x)), \(Int(point.y))); no input sent (--force to send anyway)", code: 6) }
    guard owner.pid == pid else {
        fail("(\(Int(point.x)), \(Int(point.y))) is covered by \(owner.name) (pid \(owner.pid)); no input sent (--force to send anyway)", code: 6)
    }
}

// MARK: - Real input (CGEvent, HID tap)

/// The app input is meant for; every event is preceded by a check that it is still frontmost, so input never lands
/// in another app that took the front mid-command (another thread's Dev Aere, a dialog).
var focusTarget: pid_t = 0
var eventsSent = 0
/// Set by pointer commands: checked again right before each press and release (a window can appear over the target
/// during the move).
var pointerForce = false

func guardPoint(_ p: CGPoint) {
    guard focusTarget != 0 else { return }
    requireOwns(focusTarget, p, force: pointerForce)
}

func guardFocus(_ what: String) {
    guard focusTarget != 0 else { return }
    if frontmostPID() != focusTarget {
        let other = frontmostApp()
        fail("the play-test app lost the front to \(other?.localizedName ?? "?") (pid \(other?.processIdentifier ?? 0), \(other?.bundleIdentifier ?? "?")) before \(what); stopped after \(eventsSent) event(s)", code: 5)
    }
}

let source = CGEventSource(stateID: .hidSystemState)

func post(_ e: CGEvent?, _ what: String = "an event") {
    guardFocus(what)
    e?.post(tap: .cghidEventTap)
    eventsSent += 1
}

func modifierFlags(_ raw: String?) -> CGEventFlags {
    var flags: CGEventFlags = []
    for m in (raw ?? "").lowercased().split(whereSeparator: { $0 == "," || $0 == "+" }) {
        switch m {
        case "cmd", "command", "⌘": flags.insert(.maskCommand)
        case "shift", "⇧": flags.insert(.maskShift)
        case "opt", "option", "alt", "⌥": flags.insert(.maskAlternate)
        case "ctrl", "control", "⌃": flags.insert(.maskControl)
        case "fn": flags.insert(.maskSecondaryFn)
        default: fail("unknown modifier '\(m)'", code: 64)
        }
    }
    return flags
}

func currentPointer() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

func moveMouse(to target: CGPoint, steps: Int = 12, button: CGMouseButton? = nil, flags: CGEventFlags = []) {
    let start = currentPointer()
    let n = max(1, steps)
    for i in 1...n {
        let t = Double(i) / Double(n)
        // Ease in-out, like a hand.
        let k = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        let p = CGPoint(x: start.x + (target.x - start.x) * k, y: start.y + (target.y - start.y) * k)
        let type: CGEventType = button == nil ? .mouseMoved : (button == .right ? .rightMouseDragged : .leftMouseDragged)
        let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button ?? .left)
        e?.flags = flags
        post(e)
        usleep(8000)
    }
}

func click(at p: CGPoint, right: Bool, count: Int, flags: CGEventFlags) {
    moveMouse(to: p)
    usleep(60000)
    let button: CGMouseButton = right ? .right : .left
    let down: CGEventType = right ? .rightMouseDown : .leftMouseDown
    let up: CGEventType = right ? .rightMouseUp : .leftMouseUp
    for n in 1...count {
        for type in [down, up] {
            guardPoint(p)
            let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
            e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            e?.flags = flags
            post(e)
            usleep(type == down ? 70000 : 0)
        }
        if n < count { usleep(90000) }
    }
}

/// US virtual key codes (kVK_*) for named keys and the characters of a US keyboard.
let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
    "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
    "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
    "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "esc": 53, "escape": 53,
    "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    "left": 123, "right": 124, "down": 125, "up": 126,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
    "f11": 103, "f12": 111, "plus": 24, "minus": 27, "equals": 24, "comma": 43, "period": 47, "slash": 44,
    "backslash": 42, "semicolon": 41, "quote": 39, "backtick": 50, "grave": 50, "leftbracket": 33, "rightbracket": 30,
]

func pressKey(_ combo: String) {
    // "cmd+shift+]" → modifiers + key; a lone "+" or "-" is the key itself.
    var parts = combo.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
    var keyName = parts.removeLast()
    if keyName.isEmpty, combo.hasSuffix("+") { keyName = "="; parts = parts.filter { !$0.isEmpty }; parts.append("shift") }
    let flags = modifierFlags(parts.joined(separator: ","))
    guard let code = keyCodes[keyName] else { fail("unknown key '\(keyName)' in '\(combo)'", code: 64) }
    // Modifier keys go down and up for real around the key, as a hand does (some paths read the live modifier
    // state, not the event's flags): ⌘ 55, ⇧ 56, ⌥ 58, ⌃ 59, fn 63.
    let modifierKeys: [(CGEventFlags, CGKeyCode)] = [(.maskCommand, 55), (.maskShift, 56), (.maskAlternate, 58),
                                                    (.maskControl, 59), (.maskSecondaryFn, 63)]
    var held: CGEventFlags = []
    var pressed: [(CGEventFlags, CGKeyCode)] = []
    for (mask, key) in modifierKeys where flags.contains(mask) {
        held.insert(mask)
        let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        e?.type = .flagsChanged
        e?.flags = held
        post(e, "'\(combo)'")
        pressed.append((mask, key))
        usleep(15000)
    }
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        e?.flags = flags
        post(e, "'\(combo)'")
        usleep(down ? 40000 : 30000)
    }
    for (mask, key) in pressed.reversed() {
        held.remove(mask)
        let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        e?.type = .flagsChanged
        e?.flags = held
        post(e, "'\(combo)'")
        usleep(15000)
    }
}

/// Character → (key code, needs ⇧, needs ⌥) for the keyboard layout in use, read from the layout itself
/// (UCKeyTranslate), so typing presses the same keys a person would on this Mac's layout.
let layoutKeys: [Character: (CGKeyCode, Bool, Bool)] = {
    var map: [Character: (CGKeyCode, Bool, Bool)] = [:]
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
          let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return map }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
        guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
        // Plain first, so a character reachable both ways uses the simplest keys.
        for (shift, option) in [(false, false), (true, false), (false, true), (true, true)] {
            let mods = UInt32(((shift ? shiftKey : 0) | (option ? optionKey : 0)) >> 8) & 0xFF
            for code in 0..<128 {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), mods, UInt32(LMGetKbdType()),
                                            OptionBits(1 << kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
                guard status == noErr, length == 1, let ch = String(utf16CodeUnits: chars, count: 1).first,
                      !ch.isNewline, ch != "\t", map[ch] == nil else { continue }
                // Skip the keypad (codes 65–92 hold its digits and operators; the main row comes first anyway).
                if (65...92).contains(code) { continue }
                map[ch] = (CGKeyCode(code), shift, option)
            }
        }
    }
    return map
}()

func typeText(_ text: String) {
    for ch in text {
        if ch == "\n" { pressKey("return"); continue }
        if ch == "\t" { pressKey("tab"); continue }
        if let (code, shift, option) = layoutKeys[ch] {
            // The real key, with real ⇧ / ⌥ around it: text fields that ignore synthetic Unicode-only events
            // (virtual key 0 + a Unicode string) still take these.
            var flags: CGEventFlags = []
            if shift { flags.insert(.maskShift) }
            if option { flags.insert(.maskAlternate) }
            var mods: [CGKeyCode] = []
            if shift { mods.append(56) }
            if option { mods.append(58) }
            var held: CGEventFlags = []
            for (key, mask) in zip(mods, [shift ? CGEventFlags.maskShift : .maskAlternate, .maskAlternate]) {
                held.insert(mask)
                let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
                e?.type = .flagsChanged; e?.flags = held
                post(e, "typing")
            }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
                e?.flags = flags
                post(e, "typing")
                usleep(down ? 12000 : 18000)
            }
            for key in mods.reversed() {
                held.remove(key == 56 ? .maskShift : .maskAlternate)
                let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
                e?.type = .flagsChanged; e?.flags = held
                post(e, "typing")
            }
        } else {
            // A character the layout has no key for (emoji, other scripts): a Unicode key event, as input methods send.
            let units = Array(String(ch).utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                post(e, "typing")
                usleep(down ? 12000 : 18000)
            }
        }
    }
}

/// The focused element's value, when it is a text control (to confirm typing landed).
func focusedTextValue() -> (role: String, value: String)? {
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 2)
    guard let focused = attribute(system, kAXFocusedUIElementAttribute) else { return nil }
    let e = focused as! AXUIElement
    let role = string(e, kAXRoleAttribute) ?? ""
    guard ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role) else { return nil }
    return (role, (attribute(e, kAXValueAttribute) as? String) ?? "")
}

func scroll(dx: Int32, dy: Int32, at point: CGPoint?, gesture: Bool, steps: Int) {
    if let point { moveMouse(to: point) }
    let n = max(1, steps)
    if gesture {
        // Trackpad-style: scroll phase began → changed … → ended (kCGScrollWheelEventScrollPhase: 1 began,
        // 2 changed, 4 ended), continuous (pixel) deltas.
        for i in 0...(n + 1) {
            let phase: Int64 = i == 0 ? 1 : (i == n + 1 ? 4 : 2)
            // The last changed step carries the remainder, so the whole distance is scrolled.
            let last = i == n
            let sx = (phase == 2) ? dx / Int32(n) + (last ? dx % Int32(n) : 0) : 0
            let sy = (phase == 2) ? dy / Int32(n) + (last ? dy % Int32(n) : 0) : 0
            let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: sy, wheel2: sx, wheel3: 0)
            e?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e?.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            post(e)
            usleep(16000)
        }
    } else {
        for i in 0..<n {
            let last = i == n - 1
            post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                         wheel1: dy / Int32(n) + (last ? dy % Int32(n) : 0),
                         wheel2: dx / Int32(n) + (last ? dx % Int32(n) : 0), wheel3: 0))
            usleep(16000)
        }
    }
}

// MARK: - Commands

/// Lets the app take the input in, then checks it still has the front (focus moving mid-command means some of the
/// input may have gone elsewhere: reported as a failure, never as success).
func waitSettled() {
    usleep(150000)
    guardFocus("the end of the command")
}

switch command {
case "perm":
    emit(["accessibility": AXIsProcessTrusted(), "postEvents": CGPreflightPostEventAccess(),
          "screenCapture": CGPreflightScreenCaptureAccess()])

case "launch":
    guard !argv.isEmpty else { fail("usage: ptool launch <app> [args…]", code: 64) }
    let url = URL(fileURLWithPath: argv.removeFirst())
    guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { fail("\(url.path) is not an app", code: 64) }
    let expected = ProcessInfo.processInfo.environment["AERE_PLAYTEST_BUNDLE"]
    if !anyApp && !(expected.map { id == $0 } ?? id.hasPrefix("com.sanskarthapa.Aere-Browser.dev.playtest")) {
        fail("\(id) is not the play-test copy; refusing to launch it", code: 3)
    }
    let config = NSWorkspace.OpenConfiguration()
    config.arguments = argv
    config.createsNewApplicationInstance = true
    // An app opened this way doesn't get the shell's environment; the agents' separate home (sign-in play-tests) and the
    // login shell pt made for them go along.
    let given = ProcessInfo.processInfo.environment
    if let home = given["AERE_PLAYTEST_AGENT_HOME"], home.hasPrefix("/tmp/") { config.environment["AERE_PLAYTEST_AGENT_HOME"] = home }
    if let shell = given["AERE_PLAYTEST_AGENT_SHELL"], shell.hasPrefix("/tmp/") { config.environment["SHELL"] = shell }
    config.activates = true
    config.addsToRecentItems = false
    final class Result: @unchecked Sendable { var app: NSRunningApplication?; var error: Error? }
    let done = DispatchSemaphore(value: 0)
    let result = Result()
    NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
        result.app = app; result.error = error; done.signal()
    }
    _ = done.wait(timeout: .now() + 60)
    guard let app = result.app else { fail("launch failed: \(result.error?.localizedDescription ?? "timed out")", code: 1) }
    emit(["pid": Int(app.processIdentifier), "bundleId": id])

case "alive":
    let raw = pidOption ?? ProcessInfo.processInfo.environment["AERE_PLAYTEST_PID"] ?? ""
    let app = pid_t(raw).flatMap { NSRunningApplication(processIdentifier: $0) }
    emit(["alive": app.map { !$0.isTerminated } ?? false])

case "quit":
    let pid = targetPID()
    let force = flag("--kill")
    guard let app = NSRunningApplication(processIdentifier: pid) else { emit(["quit": true]); exit(0) }
    if !force {
        // A normal quit (the same Apple Event as ⌘Q, so the app saves its session), forced only if it hangs.
        if !app.terminate() { _ = app.forceTerminate() }
        let deadline = Date().addingTimeInterval(15)
        while processExists(pid) && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
    }
    var forced = force
    if processExists(pid) { forced = true; kill(pid, SIGKILL); Thread.sleep(forTimeInterval: 0.5) }
    emit(["quit": !processExists(pid), "forced": forced])

case "front":
    let pid = targetPID()
    emit(["frontmost": bringToFront(pid)])

case "windows":
    let pid = targetPID()
    emit(["windows": windowsOf(pid).map { w -> [String: Any] in
        let b = bounds(w)
        return ["id": w[kCGWindowNumber as String] as? Int ?? 0, "title": w[kCGWindowName as String] as? String ?? "",
                "layer": w[kCGWindowLayer as String] as? Int ?? 0,
                "x": Int(b.minX), "y": Int(b.minY), "w": Int(b.width), "h": Int(b.height)]
    }])

case "tree":
    let pid = targetPID()
    let depth = option("--depth").flatMap(Int.init) ?? 12
    let w = window(pid, index: option("--window").flatMap(Int.init))
    var lines: [String] = []
    walk(w, maxDepth: depth) { node in
        lines.append(node.line)
        return lines.count < 4000
    }
    print(lines.joined(separator: "\n"))

case "find":
    let pid = targetPID()
    let all = flag("--all")
    let raw = positional().joined(separator: " ")
    guard !raw.isEmpty else { fail("usage: ptool find <query> [--all]", code: 64) }
    let found = search(pid, raw, limit: all ? 500 : 30)
    emit(["count": found.count, "matches": found.map(\.json)])

case "wait":
    let pid = targetPID()
    let timeout = option("--timeout").flatMap(Double.init) ?? 10
    let gone = flag("--gone")
    let raw = positional().joined(separator: " ")
    guard !raw.isEmpty else { fail("usage: ptool wait <query> [--timeout S] [--gone]", code: 64) }
    let start = Date()
    while true {
        let found = search(pid, raw, limit: 1)
        if gone ? found.isEmpty : !found.isEmpty {
            emit(["ok": true, "seconds": Date().timeIntervalSince(start), "match": found.first?.json ?? [:]])
            exit(0)
        }
        if Date().timeIntervalSince(start) > timeout {
            fail("timed out after \(Int(timeout)) s waiting for \(gone ? "no " : "")\"\(raw)\"", code: 2)
        }
        Thread.sleep(forTimeInterval: 0.2)
    }

case "text":
    let pid = targetPID()
    let w = window(pid, index: option("--window").flatMap(Int.init))
    var out: [String] = []
    walk(w, maxDepth: 80) { node in
        if node.role == kAXStaticTextRole as String, let v = node.value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
            out.append(v)
        } else if ["AXButton", "AXLink", "AXHeading", "AXMenuItem", "AXCheckBox", "AXRadioButton"].contains(node.role),
                  let t = node.title ?? node.desc {
            out.append("[\(t)]")
        } else if ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(node.role) {
            out.append("{\(node.value ?? node.placeholder ?? "")}")
        }
        return out.count < 5000
    }
    emit(["text": out])

case "click", "move":
    let pid = targetPID()
    let index = option("--index").flatMap(Int.init)
    let right = flag("--right")
    let double = flag("--double")
    let mods = modifierFlags(option("--mods"))
    let force = flag("--force")
    pointerForce = force
    requireFront(pid)
    let (point, element) = resolvePoint(pid, positional(), index: index)
    requireOwns(pid, point, force: force)
    if command == "move" {
        moveMouse(to: point)
    } else {
        click(at: point, right: right, count: double ? 2 : 1, flags: mods)
    }
    waitSettled()
    var out: [String: Any] = ["x": Int(point.x), "y": Int(point.y)]
    if let element { out["element"] = element }
    emit(out)

case "drag":
    let pid = targetPID()
    let steps = option("--steps").flatMap(Int.init) ?? 24
    let hold = option("--hold").flatMap(UInt32.init) ?? 150
    let mods = modifierFlags(option("--mods"))
    let force = flag("--force")
    let n = positional().compactMap(Double.init)
    guard n.count == 4 else { fail("usage: ptool drag x1 y1 x2 y2 [--steps N] [--hold MS] [--mods …]", code: 64) }
    let from = CGPoint(x: n[0], y: n[1]), to = CGPoint(x: n[2], y: n[3])
    requireFront(pid)
    pointerForce = force
    requireOwns(pid, from, force: force)
    requireOwns(pid, to, force: force)   // the drop point too
    moveMouse(to: from)
    guardPoint(from)
    usleep(60000)
    let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: from, mouseButton: .left)
    down?.flags = mods
    post(down)
    usleep(hold * 1000)   // a press-and-hold, so drag sources start their drag
    moveMouse(to: to, steps: steps, button: .left, flags: mods)
    usleep(120000)
    guardPoint(to)
    let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: to, mouseButton: .left)
    up?.flags = mods
    post(up)
    waitSettled()
    emit(["from": [Int(from.x), Int(from.y)], "to": [Int(to.x), Int(to.y)]])

case "scroll":
    let pid = targetPID()
    var at: CGPoint?
    if let i = argv.firstIndex(of: "--at") {
        guard argv.indices.contains(i + 2), let x = Double(argv[i + 1]), let y = Double(argv[i + 2]) else { fail("--at needs x y", code: 64) }
        at = CGPoint(x: x, y: y)
        argv.removeSubrange(i...(i + 2))
    }
    let gesture = flag("--gesture")
    let steps = option("--steps").flatMap(Int.init) ?? 10
    let force = flag("--force")
    let n = positional().compactMap(Int32.init)
    guard n.count == 2 else { fail("usage: ptool scroll dx dy [--at x y] [--gesture] [--steps N]", code: 64) }
    requireFront(pid)
    requireOwns(pid, at ?? currentPointer(), force: force)
    scroll(dx: n[0], dy: n[1], at: at, gesture: gesture, steps: steps)
    waitSettled()
    emit(["scrolled": [n[0], n[1]], "gesture": gesture])

case "key":
    let pid = targetPID()
    guard !argv.isEmpty else { fail("usage: ptool key <combo> [<combo>…]", code: 64) }
    requireFront(pid)
    for combo in argv {
        guard frontmostPID() == pid else { fail("the play-test app lost focus before '\(combo)'; stopped", code: 5) }
        pressKey(combo)
        usleep(60000)
    }
    waitSettled()
    emit(["keys": argv])

case "type":
    let pid = targetPID()
    let text = positional().joined(separator: " ")
    guard !text.isEmpty else { fail("usage: ptool type <text>", code: 64) }
    requireFront(pid)
    let before = focusedTextValue()
    typeText(text)
    waitSettled()
    var out: [String: Any] = ["typed": text.count]
    // Confirm it arrived when a text control has focus (web pages and custom views may not say; then "landed" is
    // absent, not true).
    if let after = focusedTextValue() {
        let landed = after.value.contains(text) || (before.map { after.value.count >= $0.value.count + text.count } ?? false)
        out["landed"] = landed
        out["field"] = ["role": after.role, "value": after.value.count > 200 ? String(after.value.suffix(200)) : after.value]
        if !landed { emit(out.merging(["error": "typed, but the focused \(after.role) doesn't show the text"]) { $1 }); exit(7) }
    }
    emit(out)

case "press":
    let pid = targetPID()
    let index = option("--index").flatMap(Int.init) ?? 0
    let raw = positional().joined(separator: " ")
    let found = search(pid, raw)
    guard found.indices.contains(index) else { fail("nothing matches \"\(raw)\" at index \(index)", code: 2) }
    let ok = AXUIElementPerformAction(found[index].element, kAXPressAction as CFString) == .success
    emit(["pressed": ok, "element": found[index].json])

case "close-banners":
    // While a banner shows, Notification Center has a window over the whole screen, so every pointer command is refused.
    var closed = 0
    func closeBanners(in e: AXUIElement) {
        guard (attribute(e, kAXSubroleAttribute) as? String)?.hasPrefix("AXNotificationCenter") == true else {
            children(e).forEach(closeBanners)
            return
        }
        var names: CFArray?
        AXUIElementCopyActionNames(e, &names)
        let close = (names as? [String])?.first { $0.hasPrefix("Name:Close") || $0.hasPrefix("Name:Clear") }
        if let close, AXUIElementPerformAction(e, close as CFString) == .success { closed += 1 }
    }
    axWindows(targetPID()).forEach(closeBanners)
    emit(["closed": closed])

case "shot":
    let pid = targetPID()
    let screen = flag("--screen")
    let windowIndex = argv.firstIndex(of: "--window").flatMap { argv.indices.contains($0 + 1) ? Int(argv[$0 + 1]) : nil } ?? 0
    guard let path = argv.first else { fail("usage: ptool shot <path.png> [--window I | --screen]", code: 64) }
    var args = ["-x", "-o", "-t", "png"]
    let single = argv.contains("--window")
    if !screen && !single {
        // Default: the screen region covering all of the app's windows (main window, panels, popovers, menus), as a
        // person sees it, including anything of another app's lying on top (which a person would see too).
        let all = windowsOf(pid).map(bounds).filter { $0.width > 4 && $0.height > 4 }
        guard let first = all.first else { fail("the app has no window on screen", code: 4) }
        let r = all.dropFirst().reduce(first) { $0.union($1) }
        args.append("-R\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))")
    } else if !screen {
        // Normal windows (layer 0) of the target, front to back; menus and popovers are separate windows, so use
        // --screen to catch an open menu.
        // (Prefer layer-0 windows; fall back to any window of the app's, biggest first, so a window on another
        // level is still caught rather than reported missing.)
        var wins = windowsOf(pid).filter { ($0[kCGWindowLayer as String] as? Int ?? 0) == 0 && bounds($0).width > 60 }
        if wins.isEmpty {
            wins = windowsOf(pid).filter { bounds($0).width > 60 }.sorted { bounds($0).width * bounds($0).height > bounds($1).width * bounds($1).height }
        }
        guard wins.indices.contains(windowIndex) else { fail("the app has \(wins.count) window(s) on screen", code: 4) }
        args.append("-l\(wins[windowIndex][kCGWindowNumber as String] as? Int ?? 0)")
    }
    args.append(path)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = args
    try? p.run()
    p.waitUntilExit()
    guard p.terminationStatus == 0, FileManager.default.fileExists(atPath: path) else { fail("screencapture failed (status \(p.terminationStatus))") }
    var out: [String: Any] = ["path": path]
    if let image = NSImage(contentsOfFile: path), let rep = image.representations.first {
        out["pixels"] = [rep.pixelsWide, rep.pixelsHigh]
    }
    emit(out)

case "others":
    // Other running Dev Aere copies (another thread's build, a test host): they can take the front mid-play-test.
    let mine = pidOption.flatMap(pid_t.init) ?? pid_t(ProcessInfo.processInfo.environment["AERE_PLAYTEST_PID"] ?? "") ?? 0
    let others = NSWorkspace.shared.runningApplications.filter {
        ($0.bundleIdentifier ?? "").hasPrefix("com.sanskarthapa.Aere-Browser") && $0.processIdentifier != mine && !$0.isTerminated
    }
    emit(["others": others.map { ["pid": Int($0.processIdentifier), "bundleId": $0.bundleIdentifier ?? "",
                                  "regular": $0.activationPolicy == .regular, "path": $0.bundleURL?.path ?? ""] }])

case "pointer":
    let p = currentPointer()
    emit(["x": Int(p.x), "y": Int(p.y)])

case "park":
    moveMouse(to: CGPoint(x: 4, y: 40), steps: 6)
    emit(["parked": true])

default:
    fail("unknown command '\(command)' (see the header of tools/playtest/ptool.swift)", code: 64)
}
