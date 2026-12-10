@testable import Aere_Browser
import AVFoundation
import AppKit
import Foundation
import XCTest

/// (Reading round 2026-12-10) Opt-in (`tools/e2e.sh --real-sites`): Listen to Page on real pages, with the recording
/// synthesizer (no sound). Read-only: one or two loads per site, no sign-ins, no forms, cookie banners never accepted.
/// Records the plan's size and its first sentences as `LISTEN-REAL` lines, and checks that the first sentences are the
/// article's (no menu, cookie or sign-in text). A second test renders one sentence with the real `AVSpeechSynthesizer`
/// into memory (`write(_:toBufferCallback:)`), never to the speakers.
@MainActor
final class RealListenToPageE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        ListenToPageFeature.install()
        ListenToPage.shared.resetForTests()
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (tools/e2e.sh --real-sites)")
        continueAfterFailure = true
    }

    override func tearDownWithError() throws {
        ListenToPage.shared.resetForTests()
        try super.tearDownWithError()
    }

    /// Words of page furniture that must not open what is read.
    private static let furniture = ["jump to content", "main menu", "navigation", "cookie", "sign in", "log in", "subscribe",
                                    "toggle", "skip to", "privacy", "accept", "search"]

    private func listen(to url: URL, label: String) async throws {
        let listen = ListenToPage.shared
        let synth = try XCTUnwrap(listen.recordingSynthesizer)
        let browser = try browser
        let tab = try browser.openTab(url: url)
        _ = await waitUntil(timeout: 25) { !tab.state.isLoading && tab.state.url != nil && !tab.state.title.isEmpty }
        if let failure = tab.state.navigationFailure {
            print("LISTEN-REAL \(label): skipped (\(failure.domain) \(failure.code))")
            return
        }
        try await Task.sleep(for: .seconds(2))  // late layout (web fonts, lazy blocks)
        let start = synth.spoken.count
        XCTAssertTrue(ListenToPage.perform(in: browser), "\(label): Listen starts")
        let spoke = await waitUntil(timeout: 20) { synth.spoken.count > start || listen.lastStopReason == .nothingToRead }
        guard spoke, let plan = listen.plan else {
            XCTFail("\(label): nothing was read (\(String(describing: listen.lastStopReason)))")
            return
        }
        let firsts = plan.sentences.prefix(3).map(\.text)
        let metrics = listen.lastStartMetrics
        print("LISTEN-REAL \(label): \(plan.sentences.count) sentences, \(plan.paragraphs.count) paragraphs, "
              + "\(plan.characterCount) chars, reader \(!plan.readerBlocks.isEmpty), language \(listen.language), "
              + "first utterance \(String(format: "%.0f", metrics?.totalMilliseconds ?? -1)) ms, main thread "
              + "\(String(format: "%.2f", metrics?.mainThreadMilliseconds ?? -1)) ms; first: \(firsts.map { String($0.prefix(90)) })")
        XCTAssertGreaterThanOrEqual(plan.sentences.count, 10, "\(label): a real article has more than a handful of sentences")
        XCTAssertLessThan(plan.sentences.count, 20_000, "\(label): sane size")
        for sentence in firsts {
            let lower = sentence.lowercased()
            for word in Self.furniture where lower.count < 60 && lower.contains(word) {
                XCTFail("\(label): first sentences look like page furniture: “\(sentence)”")
            }
        }
        // Read on for a few sentences: the queue advances one at a time.
        for _ in 0..<3 where listen.status == .playing { synth.finishCurrent() }
        XCTAssertLessThanOrEqual(synth.spoken.count - start, 4)
        listen.stop()
        browser.closeTab(id: tab.id)
    }

    func testRealArticlesAreReadWithoutFurniture() async throws {
        try await listen(to: XCTUnwrap(URL(string: "https://en.wikipedia.org/wiki/Lighthouse")), label: "wikipedia")
        try await listen(to: XCTUnwrap(URL(string: "https://developer.mozilla.org/en-US/docs/Web/API/SpeechSynthesis")),
                         label: "mdn")
        // A news article: the first story linked from NPR's text-only front page (two loads for this site).
        let browser = try browser
        let front = try browser.openTab(url: XCTUnwrap(URL(string: "https://text.npr.org/")))
        _ = await waitUntil(timeout: 25) { !front.state.isLoading && !front.state.title.isEmpty }
        let href = try await evaluateJavaScript("""
            (() => { const a = Array.from(document.querySelectorAll('a[href]')).find(l => /\\/nx-s1-|\\/\\d{4}\\/\\d{2}\\//.test(l.getAttribute('href')) || /^\\/[a-z0-9-]+$/.test(l.getAttribute('href')) && l.textContent.trim().split(' ').length > 4);
              return a ? new URL(a.getAttribute('href'), location.href).href : null; })()
            """, in: webView(of: front)) as? String
        browser.closeTab(id: front.id)
        guard let href, let url = URL(string: href) else {
            print("LISTEN-REAL npr: skipped (no story link found)")
            return
        }
        try await listen(to: url, label: "npr-article")
    }

    /// The real synthesizer, rendered into memory only: one English sentence gives audio frames.
    func testRealSynthesizerRendersToABufferNotTheSpeakers() async throws {
        let total = await Self.renderFrames("Listen to Page reads the article aloud.", rate: ListenSpeed.rate(for: 1))
        print("LISTEN-REAL synthesizer: \(total) frames rendered to memory")
        XCTAssertGreaterThan(total, 1_000)
    }

    /// Renders `text` with the real synthesizer into buffers (the callback runs off the main thread) and counts frames;
    /// gives up after 20 s.
    nonisolated static func renderFrames(_ text: String, rate: Float) async -> Int {
        let frames = FrameCounter()
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = rate
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = Once()
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                    if once.claim() { continuation.resume() }
                    return
                }
                frames.add(Int(pcm.frameLength))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if once.claim() { continuation.resume() } }
        }
        withExtendedLifetime(synthesizer) {}
        return frames.total
    }
}

nonisolated private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

nonisolated private final class FrameCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add(_ value: Int) { lock.lock(); count += value; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return count }
}
