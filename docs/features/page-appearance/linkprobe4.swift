// Part 4: the page script on real pages, without Aere. What WebKit's Adaptive Dark Mode makes of link and text colours. No visible window.
import AppKit
import WebKit
import ObjectiveC
setvbuf(stdout, nil, _IONBF, 0)
func setFeature(_ p: WKPreferences, _ key: String, _ v: Bool) -> Bool {
    let list = NSSelectorFromString("_features"), s = NSSelectorFromString("_setEnabled:forFeature:"); let c: AnyObject = WKPreferences.self
    guard c.responds(to: list), let all = c.perform(list)?.takeUnretainedValue() as? [NSObject],
          let f = all.first(where: { ($0.value(forKey: "key") as? String) == key }) else { return false }
    typealias F = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
    unsafeBitCast(p.method(for: s), to: F.self)(p, s, v, f); return true
}
final class Run: NSObject, WKNavigationDelegate {
    var done: (() -> Void)?
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { let d = done; done = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { d?() } }
}

// linkprobe4 <look.js> <folder>: the page script as Aere has it, on real pages, dark (with Adaptive Dark Mode) and light.
let script = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8), folder = CommandLine.arguments[2]
let pages: [(String, String, Bool, Double)] = [
    ("rfc-dark", "https://www.rfc-editor.org/rfc/rfc9110.html", true, 1000), ("hn-dark", "https://news.ycombinator.com/", true, 1000),
    ("steam-light", "https://store.steampowered.com/", false, 1300), ("steam-light-narrow", "https://store.steampowered.com/", false, 1000),
    ("discord-light", "https://discord.com/", false, 900), ("discord-light-down", "https://discord.com/", false, 900),
    ("netflix-light", "https://www.netflix.com/", false, 1200)]
@MainActor func main() async {
    for (name, address, dark, width) in pages {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .world(name: "aere")))
        _ = setFeature(config.preferences, "ColorFilterEnabled", true)
        _ = setFeature(config.preferences, "AXCustomColorModeEnabled", dark)
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 1000), configuration: config)
        let win = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: width, height: 1000), styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false; win.contentView = web; win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); win.orderBack(nil)
        let run = Run(); web.navigationDelegate = run
        let finished = Task { @MainActor in await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in run.done = { c.resume() }; web.load(URLRequest(url: URL(string: address)!)) } }
        // A page that never ends loading is looked at after 12 s.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await finished.value }
            group.addTask { try? await Task.sleep(for: .seconds(12)) }
            await group.next()
            let left = run.done; run.done = nil; left?()
        }
        if name.hasSuffix("down") { _ = try? await web.evaluateJavaScript("scrollTo(0, 2200); 0") }
        try? await Task.sleep(for: .seconds(4))
        let state = try? await web.evaluateJavaScript("JSON.stringify([__aereLook.target, __aereLook.mode, document.querySelectorAll('[data-aere-look]').length, document.querySelectorAll('[data-aere-look=ground]').length])", in: nil, contentWorld: .world(name: "aere"))
        guard let tiff = try? await web.takeSnapshot(configuration: nil).tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { print(name, "NO PICTURE"); continue }
        try? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).jpg"))
        print(name, state ?? "no answer")
        win.close()
    }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
DispatchQueue.main.asyncAfter(deadline: .now() + 160) { print("TIMEOUT"); exit(1) }
Task { @MainActor in await main() }
app.run()
