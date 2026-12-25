import AppKit
import WebKit
import ObjectiveC

setvbuf(stdout, nil, _IONBF, 0)
let outDir = "/tmp/aere-look-probe/shots"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func names(_ cls: AnyClass, _ needle: [String]) -> [String] {
    var n: UInt32 = 0; var out: [String] = []
    for c in [cls, object_getClass(cls)!] {
        guard let list = class_copyMethodList(c, &n) else { continue }
        for i in 0..<Int(n) {
            let s = NSStringFromSelector(method_getName(list[i])); let l = s.lowercased()
            if needle.contains(where: { l.contains($0) }) { out.append(s) }
        }
        free(list)
    }
    return out.sorted()
}
func setBool(_ o: NSObject, _ sel: String, _ v: Bool) -> Bool {
    let s = NSSelectorFromString(sel); guard o.responds(to: s) else { return false }
    typealias F = @convention(c) (AnyObject, Selector, Bool) -> Void
    unsafeBitCast(o.method(for: s), to: F.self)(o, s, v); return true
}
func features() -> [NSObject] {
    let s = NSSelectorFromString("_features"); let c: AnyObject = WKPreferences.self
    guard c.responds(to: s) else { return [] }
    return c.perform(s)?.takeUnretainedValue() as? [NSObject] ?? []
}
func setFeature(_ p: WKPreferences, _ key: String, _ v: Bool) -> Bool {
    let s = NSSelectorFromString("_setEnabled:forFeature:")
    guard p.responds(to: s), let f = features().first(where: { ($0.value(forKey: "key") as? String) == key }) else { return false }
    typealias F = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
    unsafeBitCast(p.method(for: s), to: F.self)(p, s, v, f); return true
}

let body = """
<h1 id=t>Heading</h1><p>Text with <a href="#">a link</a> and <b style="color:#c00">red</b>.</p>
<div class=c>Card <input value=field> <button>native</button> <select><option>one</select></div>
<img id=photo width=60 height=60 src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='60' height='60'%3E%3Crect width='60' height='60' fill='black'/%3E%3C/svg%3E">
<canvas id=k width=60 height=60></canvas><script>k.getContext('2d').fillStyle='#fff';k.getContext('2d').fillRect(0,0,60,60)</script>
<iframe width=300 height=60 srcdoc="<body style='background:#fff;color:#222'>frame text"></iframe>
"""
func page(_ head: String, _ css: String) -> String {
    "<!doctype html><meta charset=utf8>\(head)<style>\(css) body{font:18px sans-serif;margin:20px}</style>\(body)"
}
let lightCSS = "body{background:#fff;color:#222}.c{background:#f5f5f5;border:1px solid #ccc;padding:12px}"
let darkCSS = "body{background:#121212;color:#e0e0e0}.c{background:#1e1e1e;border:1px solid #333;padding:12px}a{color:#8ab4f8}"
let pages: [(String, String)] = [
    ("light", page("", lightCSS)),
    ("bare", page("", "")),
    ("both", page("<meta name=color-scheme content='light dark'>", ":root{color-scheme:light dark}" + lightCSS + "@media(prefers-color-scheme:dark){\(darkCSS)}")),
    ("mediaonly", page("", lightCSS + "@media(prefers-color-scheme:dark){\(darkCSS)}")),
    ("darkonly", page("", darkCSS)),
    ("optout", page("<meta name=color-scheme content='light only'>", lightCSS)),
]

final class Run: NSObject, WKNavigationDelegate {
    var done: (() -> Void)?
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { let d = done; done = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { d?() } }
}
let filterCSS = "@media screen{:root{-apple-color-filter:apple-invert-lightness() contrast(1.25)}}"

@MainActor func make(filter: String?, dark: Bool) -> (NSWindow, WKWebView, Run) {
    let cfg = WKWebViewConfiguration(); cfg.websiteDataStore = .nonPersistent()
    if let filter {
        cfg.userContentController.addUserScript(WKUserScript(source: "const s=document.createElement('style');s.textContent=`\(filter)`;document.documentElement.append(s)", injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .world(name: "aere")))
    }
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 700, height: 480), configuration: cfg)
    let win = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 480), styleMask: .borderless, backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false; win.contentView = web; win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    win.orderBack(nil)
    _ = setBool(web, "_setWindowOcclusionDetectionEnabled:", false)
    let r = Run(); web.navigationDelegate = r
    return (win, web, r)
}
@MainActor func load(_ web: WKWebView, _ r: Run, _ html: String) async {
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in r.done = { c.resume() }; web.loadHTMLString(html, baseURL: URL(string: "https://probe.example/")) }
}
@MainActor func shot(_ web: WKWebView, _ name: String) async {
    let js = "JSON.stringify({dark:matchMedia('(prefers-color-scheme: dark)').matches,bg:getComputedStyle(document.body).backgroundColor,acf:getComputedStyle(document.documentElement).getPropertyValue('-apple-color-filter'),photo:(r=>[r.x+30,r.y+30])(photo.getBoundingClientRect()),canvas:(r=>[r.x+30,r.y+30])(k.getBoundingClientRect()),card:(r=>[r.right-10,r.y+6])(document.querySelector('.c').getBoundingClientRect()),frame:(r=>[r.right-20,r.bottom-12])(document.querySelector('iframe').getBoundingClientRect()),head:(r=>[r.x,r.y,r.width,r.height])(document.querySelector('h1').getBoundingClientRect())})"
    let info = (try? await web.evaluateJavaScript(js)) as? String ?? "{}"
    guard let img = try? await web.takeSnapshot(configuration: nil), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { print(name, "NO SNAPSHOT"); return }
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
    let scale = Double(rep.pixelsWide) / web.bounds.width
    func px(_ x: Double, _ y: Double) -> String {
        guard let c = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { return "-" }
        return String(format: "#%02x%02x%02x", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
    let d = (try? JSONSerialization.jsonObject(with: Data(info.utf8))) as? [String: Any] ?? [:]
    func at(_ k: String) -> String { guard let p = d[k] as? [Double] else { return "-" }; return px(p[0], p[1]) }
    // The text colour: the pixel in the heading furthest from the page's background.
    var text = "-"; var best = -1.0
    if let h = d["head"] as? [Double] {
        let bg = rep.colorAt(x: Int(5 * scale), y: Int(5 * scale))?.usingColorSpace(.sRGB)
        for y in stride(from: h[1], to: h[1] + h[3], by: 1) { for x in stride(from: h[0], to: h[0] + 120, by: 1) {
            if let c = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB), let bg {
                let e = abs(c.redComponent - bg.redComponent) + abs(c.greenComponent - bg.greenComponent) + abs(c.blueComponent - bg.blueComponent)
                if e > best { best = e; text = px(x, y) }
            } } }
    }
    print(name.padding(toLength: 34, withPad: " ", startingAt: 0), "page", px(5, 5), "text", text, "card", at("card"), "img", at("photo"), "canvas", at("canvas"), "frame", at("frame"), "| css bg", d["bg"] ?? "-", "mq-dark", d["dark"] ?? "-", "acf", d["acf"] ?? "-")
}

@MainActor func main() async {
    print("macOS", ProcessInfo.processInfo.operatingSystemVersionString, "WebKit", Bundle(for: WKWebView.self).infoDictionary?["CFBundleVersion"] ?? "?", Bundle(for: WKWebView.self).bundlePath)
    let needle = ["color", "dark", "appearance", "scheme"]
    for c in [WKPreferences.self, WKWebpagePreferences.self, WKWebViewConfiguration.self, WKWebView.self] as [AnyClass] { print("METHODS", c, names(c, needle)) }
    for f in features() { if let k = f.value(forKey: "key") as? String, needle.contains(where: { k.lowercased().contains($0) }) { print("FEATURE", k) } }

    // 1. No help at all: what each page looks like in a dark window.
    do { let (w, web, r) = make(filter: nil, dark: true); for (n, h) in pages { await load(web, r, h); await shot(web, "1-plain-dark-\(n)") }; w.close() }
    // 2. Adaptive Dark Mode on before loading, dark window.
    let (w2, web2, r2) = make(filter: nil, dark: true)
    print("AX switch set:", setBool(web2.configuration.preferences, "_setAXCustomColorModeEnabled:", true))
    for (n, h) in pages { await load(web2, r2, h); await shot(web2, "2-adaptive-dark-\(n)") }
    // 3. Live: off, then on again, no reload.
    await load(web2, r2, pages[0].1)
    _ = setBool(web2.configuration.preferences, "_setAXCustomColorModeEnabled:", false); try? await Task.sleep(for: .seconds(0.7)); await shot(web2, "3-live-off")
    _ = setBool(web2.configuration.preferences, "_setAXCustomColorModeEnabled:", true); try? await Task.sleep(for: .seconds(0.7)); await shot(web2, "3-live-on")
    // 4. A LIGHT window with the switch on (does it darken anyway? does a dark-only page turn light?)
    w2.appearance = NSAppearance(named: .aqua); try? await Task.sleep(for: .seconds(0.5))
    for (n, h) in pages where n == "light" || n == "darkonly" { await load(web2, r2, h); await shot(web2, "4-adaptive-lightwindow-\(n)") }
    // 5. Per-load off switch.
    w2.appearance = NSAppearance(named: .darkAqua)
    print("force-disable set:", setBool(web2.configuration.defaultWebpagePreferences, "_setForceDisableAXCustomColorMode:", true))
    await load(web2, r2, pages[0].1); await shot(web2, "5-force-disabled-light"); w2.close()
    // 6. The older colour filter: light page in a dark window, dark-only page in a light window.
    for (label, dark) in [("dark", true), ("light", false)] {
        let (w, web, r) = make(filter: filterCSS + (dark ? ":root{color-scheme:dark!important}" : ""), dark: dark)
        let p = web.configuration.preferences
        print("colour filter via feature list:", ["ColorFilterEnabled", "ColorFilter"].filter { setFeature(p, $0, true) }, "via setter:", p.responds(to: NSSelectorFromString("_setColorFilterEnabled:")))
        for (n, h) in pages where ["light", "bare", "darkonly"].contains(n) { await load(web, r, h); await shot(web, "6-filter-\(label)window-\(n)") }
        // Same with the setter when the feature list lacks it.
        if setBool(p, "_setColorFilterEnabled:", true) { await load(web, r, pages[dark ? 0 : 4].1); await shot(web, "6b-filter-setter-\(label)window") }
        w.close()
    }
    print("DONE"); exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
DispatchQueue.main.asyncAfter(deadline: .now() + 150) { print("TIMEOUT"); exit(1) }
Task { @MainActor in await main() }
app.run()
