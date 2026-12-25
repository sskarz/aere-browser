//
//  VideoStatsLog.swift
//  Aere Browser
//
//  What the players of the open pages are doing, for the nightly's playback test (tools/bench/everyday.py): codec, picture size,
//  dropped frames. A page's own script could tell the test the same, but the test runs on real sites, which it can't change.
//  Only in Dev builds, and there only in the benchmark's copy (bundle id ending in ".bench") started with
//  `--bench-video-stats=<file>`; otherwise nothing runs. It writes no address beyond the host, and no title. The one thing it changes
//  in a page: with `--bench-video-best`, YouTube's player is asked for its highest quality, as a person picks it in the player's menu.
//

#if AERE_DEV
import Foundation
import WebKit

@MainActor
enum VideoStatsLog {
    static let argument = "--bench-video-stats="
    private static var timer: Timer?
    private static var log: FileHandle?
    private static var best = false

    /// Where to write, or nil: not asked for, or not the benchmark's copy.
    static func file(arguments: [String], bundleIdentifier: String) -> URL? {
        guard bundleIdentifier.hasSuffix(".bench"),
              let path = arguments.last(where: { $0.hasPrefix(argument) })?.dropFirst(argument.count), path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: String(path))
    }

    static func start(arguments: [String] = ProcessInfo.processInfo.arguments, tabs: @escaping @MainActor () -> [WebKitTab]) {
        guard let file = file(arguments: arguments, bundleIdentifier: AereBuildIdentity.current.bundleIdentifier),
              // The first line tells the test that this build can answer, even when no video ever plays.
              FileManager.default.createFile(atPath: file.path, contents: Data("{\"started\":true}\n".utf8),
                                             attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: file), (try? handle.seekToEnd()) != nil else { return }
        log = handle
        best = arguments.contains("--bench-video-best")
        timer = .scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { tabs().forEach(read) }
        }
    }

    private static func read(_ tab: WebKitTab) {
        guard let page = tab.webView, let host = page.url?.host() else { return }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { return read(tab, page, host, codecs: "") }
        // YouTube's player object exists only in the page's own world: this one value is read there, everything else isn't.
        page.evaluateJavaScript(best ? pickBest + codecs : codecs, in: nil, in: .page) { result in
            MainActor.assumeIsolated { read(tab, page, host, codecs: (try? result.get()) as? String ?? "") }
        }
    }

    private static func read(_ tab: WebKitTab, _ page: WKWebView, _ host: String, codecs: String) {
        page.callAsyncJavaScript(videos, arguments: ["codecs": codecs], in: nil, in: AerePageScript.world) { result in
            MainActor.assumeIsolated {
                let time = Date().timeIntervalSince1970
                for var line in (try? result.get()) as? [[String: Any]] ?? [] {
                    line["time"] = time
                    line["host"] = host
                    line["screenHz"] = page.shownWindow?.screen?.maximumFramesPerSecond ?? 0
                    line["front"] = page.shownWindow?.isVisible == true && !tab.isHostedInMiniplayer
                    line["fullScreen"] = tab.isInElementFullscreen
                    line["miniplayer"] = tab.isHostedInMiniplayer
                    guard JSONSerialization.isValidJSONObject(line),
                          let data = try? JSONSerialization.data(withJSONObject: line, options: .sortedKeys) else { continue }
                    try? log?.write(contentsOf: data + Data("\n".utf8))
                }
            }
        }
    }

    private static let codecs = "String(document.querySelector('#movie_player')?.getStatsForNerds?.()?.codecs ?? '')"
    /// The levels come best first. Asked again whenever the player has gone back to another one, as after an ad.
    private static let pickBest = """
        (() => {
          const player = document.querySelector('#movie_player'), top = player?.getAvailableQualityLevels?.()[0];
          if (top && top !== 'auto' && player.getPlaybackQuality?.() !== top) player.setPlaybackQualityRange?.(top, top);
        })();
        """

    /// Every video that has a picture. `hardware` is what macOS says about this codec and size, not a look at the decoder in use.
    /// `pageHz`: how often the page may draw, counted once for a second, the first time a video is seen (it costs some power).
    private static let videos = """
        const lines = [], playing = [...document.querySelectorAll('video')].filter(v => v.videoWidth && v.readyState >= 2);
        if (playing.length && !document.hidden) globalThis.aerePageHz ??= await new Promise(done => {
          let frames = 0;
          const from = performance.now(), count = () => {
            const ms = performance.now() - from;
            if (ms < 1000) { frames += 1; requestAnimationFrame(count); } else done(Math.round(1000 * frames / ms));
          };
          requestAnimationFrame(count);
          setTimeout(() => done(null), 3000);   // hidden meanwhile
        });
        for (const v of playing) {
          const q = v.getVideoPlaybackQuality(), box = v.getBoundingClientRect();
          const named = v.videoTracks?.[0]?.configuration?.codec || codecs;
          const codec = (/\\b(av01|vp0?9|avc[13]|hev1|hvc1)[\\w.]*/.exec(named)?.[0] ?? '').slice(0, 40);
          let hardware = null;
          if (codec) try {
            hardware = (await navigator.mediaCapabilities.decodingInfo({
              type: v.currentSrc.startsWith('blob:') ? 'media-source' : 'file',
              video: {contentType: `video/${codec.startsWith('vp') ? 'webm' : 'mp4'}; codecs="${codec}"`,
                      width: v.videoWidth, height: v.videoHeight, bitrate: 1e7, framerate: 60}})).powerEfficient;
          } catch {}
          lines.push({codec, hardware, pageHz: globalThis.aerePageHz ?? 0, width: v.videoWidth, height: v.videoHeight,
            shownWidth: Math.round(box.width * devicePixelRatio), shownHeight: Math.round(box.height * devicePixelRatio),
            at: v.currentTime, paused: v.paused, muted: v.muted || v.volume === 0, ad: !!v.closest('.ad-showing'),
            frames: q.totalVideoFrames, dropped: q.droppedVideoFrames});
        }
        return lines;
        """
}
#endif
