// What WebKit's Adaptive Dark Mode makes of link and text colours. No visible window.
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
let colours = ["#000000", "#222222", "#555555", "#767676", "#999999", "#cccccc", "#f8f8f8", "#ffffff",
               "#0000ee", "#2222ee", "#0000ff", "#0000cc", "#0000aa", "#000088", "#1a0dab", "#0645ad", "#0066cc", "#0969da", "#1a73e8", "#3366cc", "#4183c4", "#551a8b",
               "#5555ff", "#6666ff", "#8888ff", "#9e9eff", "#8ab4f8", "#a8c0ff", "#58a6ff",
               "#cc0000", "#ff0000", "#8b0000", "#006400", "#008000", "#00aa00", "#800080", "#a0522d", "#ff9900"]
let grounds = ["#ffffff", "#f3f3f3", "#1b2a4a"]
var html = "<!doctype html><meta charset=utf8><style>body{margin:0;background:#fff;color:#222}i{position:absolute;font:normal 30px/30px Menlo;height:30px}</style>"
for (g, ground) in grounds.enumerated() {
    html += "<div style='position:absolute;left:\(g * 200)px;top:0;width:200px;height:\(colours.count * 32 + 40)px;background:\(ground)'>"
    for (n, colour) in colours.enumerated() {
        html += "<i style='left:10px;top:\(n * 32)px'><a href=x style='color:\(colour);text-decoration:none'>████</a></i><i style='left:110px;top:\(n * 32)px;color:\(colour)'>████</i>"
    }
    html += "<i style='left:10px;top:\(colours.count * 32)px'><a href='https://never.example/\(g)' style='text-decoration:none'>████</a></i></div>"
}
final class Run: NSObject, WKNavigationDelegate {
    var done: (() -> Void)?
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { let d = done; done = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { d?() } }
}
@MainActor func main() async {
    let size = NSRect(x: 0, y: 0, width: 600, height: colours.count * 32 + 40)
    let web = WKWebView(frame: size, configuration: { let c = WKWebViewConfiguration(); c.websiteDataStore = .nonPersistent(); return c }())
    let win = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false; win.contentView = web; win.appearance = NSAppearance(named: .darkAqua); win.orderBack(nil)
    let run = Run(); web.navigationDelegate = run
    print("switch:", setFeature(web.configuration.preferences, "AXCustomColorModeEnabled", true))
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in run.done = { c.resume() }; web.loadHTMLString(html, baseURL: URL(string: "https://probe.example/")) }
    guard let tiff = try? await web.takeSnapshot(configuration: nil).tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { print("NO SNAPSHOT"); exit(1) }
    let scale = Double(rep.pixelsWide) / size.width
    func px(_ x: Int, _ y: Int) -> String {
        guard let c = rep.colorAt(x: Int(Double(x) * scale), y: Int(Double(y) * scale))?.usingColorSpace(.sRGB) else { return "-" }
        return String(format: "#%02x%02x%02x", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
    print("grounds", grounds, "->", grounds.indices.map { px($0 * 200 + 4, 10) })
    print("colour: link, words on each ground")
    for (n, colour) in (colours + ["unstyled link"]).enumerated() {
        print(colour, grounds.indices.map { px($0 * 200 + 40, n * 32 + 16) + " " + px($0 * 200 + 140, n * 32 + 16) }.joined(separator: " | "))
    }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("TIMEOUT"); exit(1) }
Task { @MainActor in await main() }
app.run()
