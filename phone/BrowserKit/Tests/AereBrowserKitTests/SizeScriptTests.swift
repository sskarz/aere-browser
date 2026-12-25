//
//  SizeScriptTests.swift
//  AereBrowserKitTests
//
//  What a page hears about its size, in a made-up window whose numbers go wrong the way WebKit's do on an iPhone Duo (measured 2026-12-25).
//  With a real page: tools/phone-pages.
//

#if canImport(JavaScriptCore)
import AereBrowserKit
import JavaScriptCore
import Testing

@Suite("Size script") struct SizeScriptTests {
    /// The widths the page heard with `resize`, or whatever `script` ends with.
    private func heard(_ script: String) throws -> [Double] {
        let context = try #require(JSContext())
        var problem: String?
        context.exceptionHandler = { _, error in problem = error?.toString() }
        context.evaluateScript(Self.screen)
        context.evaluateScript(PhoneSizeScript.source)
        let found = context.evaluateScript(script)?.toArray() as? [Double]
        #expect(problem == nil)
        return try #require(found)
    }

    @Test("The new width at the old zoom is kept from the page, the right one is said once") func wrongFirst() throws {
        #expect(try heard("ready(); wait(200); size(647, 667, .66); resize(); size(647, 980, .66); wait(2000); heard") == [980])
    }

    @Test("Who shows the page doesn't wait for it") func settles() throws {
        #expect(try heard("ready(); wait(200); size(647, 667, .66); resize(); size(647, 980, .66); aereSize.settle(); heard") == [980])
    }

    @Test("Folded, a page hears the last of many widths") func fold() throws {
        #expect(try heard("ready(); wait(200); for (let to = 162; to < 466; to += 30) { size(to, 980 + to, to / (980 + to)); resize(); wait(16); } size(466, 980, 466 / 980); resize(); wait(2000); heard") == [980])
    }

    @Test("A page made for phones hears WebKit's own at once, also beside a camera") func phonePage() throws {
        #expect(try heard("size(951, 951, 1, 951); ready(); wait(200); size(647, 647, 1, 647); resize(); size(850, 790, 1, 790); resize(); heard") == [647, 790])
    }

    @Test("What was kept while the page loads isn't lost") func loading() throws {
        #expect(try heard("size(647, 667, .66); resize(); ready(); size(647, 980, .66); wait(2000); heard") == [980])
    }

    @Test("A page that grows with every resize isn't told again") func growth() throws {
        #expect(try heard("addEventListener('resize', () => size(951, innerWidth + 16, 951 / (innerWidth + 16))); ready(); wait(200); innerHeight = 700; resize(); wait(3000); heard") == [980])
    }

    @Test("A part that got a wrong width while the page came is measured again") func mends() throws {
        #expect(try heard("size(647, 1440, .45); aereSize.watch(); size(951, 1440, .97); load(); wait(2000); heard") == [980])
    }

    @Test("What was cut off for that is as before, unless the page changed it") func puts() throws {
        #expect(try heard("cut['overflow-y'] = ['auto', '']; size(647, 1440, .45); aereSize.watch(); size(951, 1440, .97); load(); wait(2000); [Object.keys(cut).length, cut['overflow-y'][0] === 'auto' ? 1 : 0]") == [1, 1])
        #expect(try heard("addEventListener('resize', () => { cut['overflow-x'] = ['hidden', '']; }); size(647, 1440, .45); aereSize.watch(); size(951, 1440, .97); load(); wait(2000); [Object.keys(cut).length, cut['overflow-x'][0] === 'hidden' ? 1 : 0]") == [1, 1])
    }

    @Test("A page that is as wide by itself stays as it is") func staysWide() throws {
        #expect(try heard("size(951, 1440, .66); aereSize.watch(); resize(); heard.length = 0; load(); wait(3000); [heard.length, Object.keys(cut).length]") == [0, 0])
        #expect(try heard("load(); size(647, 1440, .45); aereSize.watch(); wait(3000); [heard.length, Object.keys(cut).length]") == [0, 0])
    }

    @Test("Numbers that never fit come in the end") func neverRight() throws {
        #expect(try heard("ready(); wait(200); size(647, 667, .66); resize(); wait(1000); heard.push(-1); wait(1000); heard") == [-1, 667])
    }

    @Test("After a pinch the page hears the size that stays") func pinch() throws {
        #expect(try heard("ready(); wait(200); fire('window', 'touchstart', { touches: [1, 2] }); size(951, 490, 951 / 490); resize(); wait(500); heard.push(-1); fire('window', 'touchend'); wait(500); heard") == [-1, 490])
    }

    @Test("Nothing goes on once the size stands still") func ends() throws {
        #expect(try heard("ready(); aereSize.watch(); wait(3000); [heard.length, frames.length]") == [0, 0])
    }

    private static let screen = #"""
    var clock = 0, jobs = [], frames = [], heard = [], hooks = { window: {}, document: {}, view: {} };
    const on = where => (name, each, options) => (hooks[where][name] ??= []).push({ each, isFirst: options === true || options?.capture === true });
    const fire = (where, name, more = {}) => {
      let isStopped = false;
      const event = { type: name, target: window, isTrusted: true, touches: [], stopImmediatePropagation() { isStopped = true; }, ...more };
      const all = hooks[where][name] ?? [];
      for (const { each } of [...all.filter(one => one.isFirst), ...all.filter(one => !one.isFirst)]) { if (isStopped) break; each(event); }
    };
    /** What is cut off, and that makes the page as wide as its view. */
    const cut = {}, style = {
      getPropertyValue: name => cut[name]?.[0] ?? "", getPropertyPriority: name => cut[name]?.[1] ?? "", removeProperty(name) { delete cut[name]; },
      setProperty(name, value, priority) { cut[name] = [value, priority]; if (value === "clip") size(951, 980, 951 / 980); },
    };
    var window = globalThis, document = { documentElement: { clientWidth: 980, clientHeight: 886, style }, body: { style }, compatMode: "CSS1Compat", readyState: "loading", hidden: false, addEventListener: on("document") };
    var innerWidth = 980, innerHeight = 603, outerWidth = 951, visualViewport = { width: 980, scale: 951 / 980, addEventListener: on("view") };
    var performance = { now: () => clock }, addEventListener = on("window"), Event = function (type) { this.type = type; }, dispatchEvent = event => fire("window", event.type, { isTrusted: false });
    var requestAnimationFrame = job => frames.push(job), setTimeout = (job, wait) => jobs.push({ job, at: clock + wait }), clearTimeout = id => { if (jobs[id - 1]) jobs[id - 1].job = null; };
    /** Time goes by, 16 ms for a frame. */
    function wait(time) {
      for (const end = clock + time; clock < end;) {
        clock += 16;
        for (const each of jobs) if (each.job && each.at <= clock) { const job = each.job; each.job = null; job(); }
        for (const job of frames.splice(0)) job(clock);
      }
    }
    /** The view is `outer` wide, the page `inner` and zoomed by `scale`. */
    function size(outer, inner, scale, client = 980, height = 886) {
      (outerWidth = outer, innerWidth = inner, innerHeight = height, visualViewport.width = inner, visualViewport.scale = scale);
      document.documentElement.clientWidth = client;
    }
    const resize = () => fire("window", "resize");
    function ready() { document.readyState = "complete"; fire("document", "DOMContentLoaded"); }
    function load() { ready(); fire("window", "load"); }
    addEventListener("resize", () => heard.push(innerWidth));
    """#
}
#endif
