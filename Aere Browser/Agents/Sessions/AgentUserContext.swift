//
//  AgentUserContext.swift
//  Aere Browser
//
//  (2026-12-12) Shared rules for reading the USER's own context (the `browser`, `page` and `history` tools,
//  `AgentSession+UserContext.swift`). The logic is the Agent pane's old context chips' (`AgentPaneContext`, which the
//  pane is retiring), kept here so it outlives them:
//    - addresses: http(s) only, no user name / password / fragment; other tabs and history also lose their query;
//    - the selection is read in Aere's world, main frame only, and never while the focus is in a form field (an input,
//      textarea, select or contenteditable, also inside a shadow root): a selection there could be a typed password;
//    - every page read has a deadline (#1741: a page whose web process hangs never answers `callAsyncJavaScript`);
//    - private windows are never read (the callers only look at `AgentSessionManager.userBrowser()`, never private).
//

import Foundation

@MainActor
enum AgentUserContext {
    /// Caps (characters): a page's text, a selection; at most this many other tabs; history rows (default / most).
    static let maxPageTextCharacters = 40_000
    static let maxSelectionCharacters = 8_000
    static let maxTabs = 50
    static let defaultHistory = 20
    static let maxHistory = 50
    /// A history query longer than this is cut (it is only matched against titles and addresses).
    static let maxQueryCharacters = 200

    // MARK: Addresses and titles

    /// The address as it may be given to an agent: http(s) only, no user name / password, no fragment; `dropQuery` also
    /// removes the query (other tabs, history). Nil for any other scheme.
    nonisolated static func cleaned(_ url: URL?, dropQuery: Bool) -> String? {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        if dropQuery { parts.query = nil }
        return parts.url?.absoluteString
    }

    /// Page-made text on one line (titles).
    nonisolated static func line(_ text: String, limit: Int = 200) -> String { AgentAttentionCaption.singleLine(text, limit: limit) }

    // MARK: Deadline

    /// How long one page read may take (tests lower it).
    static var readDeadline: TimeInterval = 3
    /// Page reads that hit the deadline (tests).
    private(set) static var timedOutReads = 0

    @MainActor
    private final class Once {
        var done = false
    }

    /// `work`'s value, or nil when it takes longer than `readDeadline` (its late answer is dropped).
    static func withDeadline<T>(_ work: @escaping @MainActor () async -> T?) async -> T? {
        let once = Once()
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            Task { @MainActor in
                let value = await work()
                guard !once.done else { return }
                once.done = true
                continuation.resume(returning: value)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + readDeadline) {
                MainActor.assumeIsolated {
                    guard !once.done else { return }
                    once.done = true
                    timedOutReads += 1
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: Selection

    /// The page's selected text, from the aere world. Nil while the focus is in a form field (a selection there could
    /// be a typed password or address) or nothing is selected; main frame only.
    static let selectionScript = """
        let active = document.activeElement;
        // (#1742) A field inside a shadow root shows as its host here: look inside.
        while (active && active.shadowRoot && active.shadowRoot.activeElement) active = active.shadowRoot.activeElement;
        if (active) {
          const tag = (active.tagName || '').toLowerCase();
          if (tag === 'input' || tag === 'textarea' || tag === 'select' || active.isContentEditable) return null;
        }
        const sel = window.getSelection ? window.getSelection() : null;
        if (!sel || sel.isCollapsed) return null;
        for (let i = 0; i < sel.rangeCount; i++) {
          let node = sel.getRangeAt(i).commonAncestorContainer;
          if (node && node.nodeType !== 1) node = node.parentElement;
          if (node && node.closest && node.closest('input, textarea, select, [contenteditable=""], [contenteditable="true"]')) return null;
        }
        return String(sel.toString()).slice(0, 20000);
        """

    /// The selection of `tab` (nil: none, a field has the focus, or the page didn't answer in time), capped.
    static func selection(in tab: WebKitTab) async -> String? {
        guard tab.isLoaded, !tab.isClosed else { return nil }
        let value = await withDeadline { await tab.evaluateInAereWorld(selectionScript) as? String }
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return String(text.prefix(maxSelectionCharacters))
    }

    static func resetForTests() {
        timedOutReads = 0
        readDeadline = 3
    }
}
