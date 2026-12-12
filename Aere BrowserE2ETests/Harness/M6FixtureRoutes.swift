import Foundation

/// M6 fixture routes (TEST_INFRA E14, E15, E20–E22): Air Traffic Control targets, content-blocking
/// resources, the Boost target page, the extension target page and the Easel clip target.
extension LocalHTTPFixtureServer {
    nonisolated func m6Response(for request: RecordedRequest, query: [String: String], token: Int) -> HTTPResponse? {
        switch request.path {
        // E20 — Air Traffic Control: plain pages whose titles say which rule should have caught them.
        case "/atc/work", "/atc/personal", "/docs/guide", "/ticket-4291":
            let titles = ["/atc/work": "ATC Work", "/atc/personal": "ATC Personal", "/docs/guide": "Docs Guide",
                          "/ticket-4291": "Ticket 4291"]
            let title = titles[request.path] ?? "ATC"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head>
            <body><h1>\(title)</h1><div id="load-token">\(token)</div></body></html>
            """)
        // E14 — content blocking. The page pulls a first-party script, an ad script, a tracking pixel, a custom
        // path (for user rules) and an analytics beacon, and has a cosmetic ad slot; when everything settled it
        // reports what ran and the slot's computed display, then retitles itself "... Done".
        case "/ad-tracker-page", "/ad-tracker-cross-origin":
            let base = request.path == "/ad-tracker-cross-origin" ? secondaryBaseURL.absoluteString : ""
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Ad Tracker Page</title></head>
            <body>
              <h1>Ad Tracker Page</h1>
              <div id="load-token">\(token)</div>
              <div class="ad-banner-slot" id="cosmetic-ad">SPONSORED-AD</div>
              <div id="block-report">pending</div>
              <div id="cosmetic-check"></div>
              <script src="/firstparty/app.js"></script>
              <script src="\(base)/ads/banner.js"></script>
              <script src="\(base)/custom/extra.js"></script>
              <img id="pixel" src="\(base)/trackers/pixel.gif" width="1" height="1">
              <script>
                window.addEventListener('load', () => {
                  fetch('\(base)/analytics/collect', { method: 'POST', body: 'event=view', mode: 'no-cors' })
                    .catch(() => {})
                    .finally(() => {
                      const ran = [window.firstPartyLoaded && 'first', window.adLoaded && 'ad', window.customLoaded && 'custom'];
                      document.getElementById('block-report').textContent = ran.filter(Boolean).join(',');
                      document.getElementById('cosmetic-check').textContent =
                        getComputedStyle(document.getElementById('cosmetic-ad')).display;
                      document.title = 'Ad Tracker Page Done';
                    });
                });
              </script>
            </body></html>
            """)
        case "/firstparty/app.js":
            return HTTPResponse(contentType: "text/javascript", body: Data("window.firstPartyLoaded = true;".utf8))
        case "/ads/banner.js":
            return HTTPResponse(contentType: "text/javascript", headers: ["Access-Control-Allow-Origin": "*"],
                                body: Data("window.adLoaded = true;".utf8))
        case "/custom/extra.js":
            return HTTPResponse(contentType: "text/javascript", headers: ["Access-Control-Allow-Origin": "*"],
                                body: Data("window.customLoaded = true;".utf8))
        case "/trackers/pixel.gif":
            return HTTPResponse(contentType: "image/gif", body: Self.onePixelGIF)
        case "/analytics/collect":
            return HTTPResponse(statusCode: 204, statusText: "No Content", contentType: "text/plain",
                                headers: ["Access-Control-Allow-Origin": "*"], body: Data())
        // E15 — the Boost target. The page world sets `window.pageSecret` (a Boost must not see it) and marks
        // that its own script ran; the marker, background probe and zap banner are what Boosts change.
        case "/boost-target":
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Touch-up Target</title>
            <style>#zap-me { padding: 24px; margin: 12px 0; background: #eee; font: 20px sans-serif; }</style></head>
            <body>
              <h1 id="boost-heading">Touch-up Target</h1>
              <div id="load-token">\(token)</div>
              <div id="boost-marker" data-boosted="no">Original Text</div>
              <div id="zap-me">ZAP-ME-BANNER</div>
              <div id="computed-bg">probe</div>
              <div id="secret-out">unset</div>
              <div id="page-script-ran">no</div>
              <script>
                window.pageSecret = "PAGE-ONLY";
                document.getElementById('page-script-ran').textContent = 'yes';
              </script>
            </body></html>
            """)
        // E21 — the extension target: a plain page a test extension's content script marks (data attributes on
        // <html> and an #ext-injected element) and whose title the popup reads back through tabs.query.
        case "/extension-target":
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Extension Target</title></head>
            <body><h1>Extension Target</h1><div id="load-token">\(token)</div></body></html>
            """)
        // E22 — Easel clip targets: two pages with distinct titles and a big coloured block for the snapshot.
        case "/easel-clip-target", "/easel-clip-other":
            let title = request.path == "/easel-clip-target" ? "Sketchbook Clip Target" : "Sketchbook Clip Other"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head>
            <body style="margin:0"><div style="height:220px;background:rgb(30,90,200);color:white;font:32px sans-serif;
            padding:24px">\(title)</div><div id="load-token">\(token)</div></body></html>
            """)

        default:
            return nil
        }
    }

    /// A 1×1 transparent GIF.
    nonisolated static let onePixelGIF = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!

    nonisolated static func m6Escaped(_ string: String) -> String {
        string.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
