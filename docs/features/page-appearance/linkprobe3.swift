// Part 3: does a ground that can't be seen lift the words on it? What WebKit's Adaptive Dark Mode makes of link and text colours. No visible window.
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

let inks = ["#2222ee", "#0000ee", "#0000ff", "#0000cc", "#0000aa", "#000088", "#1a0dab", "#0645ad", "#0066cc", "#551a8b", "#8b0000", "#006400", "#cc0000", "#555555", "#999999"]
let words = inks.map { "<a href='x' style='color:\($0)'>words</a>" }.joined(separator: " ")
/// Bare; and inside blocks with a ground that can hardly be seen.
let small = "<!doctype html><meta charset=utf8><style>body{background:#fff}p,div{font:20px/30px Helvetica}</style><p>\(words)"
    + ["rgba(255,255,255,.004)", "rgba(255,255,255,.02)", "rgba(255,255,255,.3)", "#ffffff"].map { "<div style='background-color:\($0)'>\(words)</div>" }.joined()
    + "<div style='background-image:linear-gradient(#fff,#fff)'>\(words)</div><div style='background-color:rgba(0,0,0,.004)'>\(words)</div><div style='background-color:rgba(255,255,255,.004)'><section><p>\(words)</section></div>"
let variants: [(String, String)] = [("as it is", ""), ("body children 1 percent", "body>*{background-color:rgba(255,255,255,.01)}"), ("body children .004", "body>*{background-color:rgba(255,255,255,.004)}"), ("body children white", "body>*{background-color:#fff}")]
@MainActor func main() async {
    let size = NSRect(x: 0, y: 0, width: 1000, height: 1400)
    for (name, css) in variants {
        for rfc in [false, true] where rfc || css.isEmpty {
            let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
            if !css.isEmpty {
                config.userContentController.addUserScript(WKUserScript(source: "const s=new CSSStyleSheet();s.replaceSync('\(css)');document.adoptedStyleSheets=[s]", injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .world(name: "aere")))
            }
            let web = WKWebView(frame: size, configuration: config)
            let win = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false; win.contentView = web; win.appearance = NSAppearance(named: .darkAqua); win.orderBack(nil)
            let run = Run(); web.navigationDelegate = run
            _ = setFeature(web.configuration.preferences, "AXCustomColorModeEnabled", true)
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                run.done = { c.resume() }
                if rfc { web.load(URLRequest(url: URL(string: "https://www.rfc-editor.org/rfc/rfc9110.html")!)) } else { web.loadHTMLString(small, baseURL: URL(string: "https://probe.example/")) }
            }
            // Links on screen: where they are, their colour in the page's styles, the ground they stand on.
            let js = """
            JSON.stringify([getComputedStyle(document.documentElement).backgroundColor+' '+getComputedStyle(document.body).backgroundColor,
              [...document.querySelectorAll('a[href]')].map(a=>[a,a.getBoundingClientRect()]).filter(([a,r])=>r.width>30&&r.height>8&&r.top>0&&r.bottom<1390&&getComputedStyle(a).visibility==='visible').slice(0,\(rfc ? 9 : 200)).map(([a,r])=>{let e=a,g='none';while(e&&g==='none'){const b=getComputedStyle(e).backgroundColor;if(b!=='rgba(0, 0, 0, 0)')g=e.localName+' '+b;e=e.parentElement}return {x:r.x,y:r.y,w:r.width,h:r.height,c:getComputedStyle(a).color,g,t:a.textContent.slice(0,18)}})])
            """
            let text = (try? await web.evaluateJavaScript(js)) as? String ?? "[]"
            guard let tiff = try? await web.takeSnapshot(configuration: nil).tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let list = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any], list.count == 2, let links = list[1] as? [[String: Any]] else { print(name, "FAILED", text.prefix(200)); continue }
            let scale = Double(rep.pixelsWide) / size.width
            print("==", name, rfc ? "RFC 9110" : "small page", "root and body:", list[0])
            for link in links {
                let x = link["x"] as? Double ?? 0, y = link["y"] as? Double ?? 0, w = link["w"] as? Double ?? 0, h = link["h"] as? Double ?? 0
                // The ground: the most frequent colour; the ink: the colour furthest from it.
                var count: [UInt32: Int] = [:]
                for py in Int(y * scale)..<Int((y + h) * scale) { for px in Int(x * scale)..<Int((x + min(w, 150)) * scale) {
                    guard let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { continue }
                    count[UInt32(round(c.redComponent * 255)) << 16 | UInt32(round(c.greenComponent * 255)) << 8 | UInt32(round(c.blueComponent * 255)), default: 0] += 1
                } }
                let ground = count.max { $0.value < $1.value }?.key ?? 0
                func far(_ c: UInt32) -> Int { [16, 8, 0].reduce(0) { $0 + abs(Int(c >> UInt32($1) & 255) - Int(ground >> UInt32($1) & 255)) } }
                let ink = count.keys.max { far($0) < far($1) } ?? 0
                print(String(format: "#%06x on #%06x", ink, ground), "|", link["c"] ?? "", "|", link["g"] ?? "", "|", link["t"] ?? "")
            }
            win.close()
        }
    }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
DispatchQueue.main.asyncAfter(deadline: .now() + 90) { print("TIMEOUT"); exit(1) }
Task { @MainActor in await main() }
app.run()
